import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/contracts/source_web_view.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/engine/source_rate_limiter.dart';
import 'package:legado_cross/core/impl/in_memory_book_source_repository.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';
import 'package:legado_cross/core/parser/verify_search_keywords.dart';
import 'package:legado_cross/core/services/services.dart';

import '../parser/parser_test_support.dart';

BookSource _fullSource({String url = testSourceUrl, String name = '综合源'}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': url,
    'bookSourceName': name,
    'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
    'ruleSearch': <String, dynamic>{
      'bookList': '.result',
      'name': 'h3@text',
      'author': '.author@text',
      'intro': '.intro@text',
      'bookUrl': 'h3@href',
      'coverUrl': 'img@src',
    },
    'exploreUrl': '[{"title":"玄幻","url":"/list/{{page}}.html"}]',
    'ruleExplore': <String, dynamic>{
      'bookList': '.item',
      'name': '.name@text',
      'bookUrl': '.link@href',
    },
    'ruleBookInfo': <String, dynamic>{
      'init': '.info',
      'name': 'h1@text',
      'author': '.author@text',
      'intro': '#intro@text',
      'coverUrl': 'img@src',
      'tocUrl': 'a.toc@href',
    },
    'ruleToc': <String, dynamic>{
      'chapterList': 'li.chapter',
      'chapterName': 'a@text',
      'chapterUrl': 'a@href',
    },
    'ruleContent': <String, dynamic>{
      'content': '#content@html',
      'title': 'h1@text',
    },
  });
}

RuleHandler _handler([Map<String, Object> overrides = const {}]) =>
    keyedRules(<String, Object>{
      '.result': <String>['item-1', 'item-2'],
      'h3@text': '示例书籍',
      '.author@text': '作者甲',
      'h3@href': '/book/1',
      'img@src': '/cover.jpg',
      '.item': <String>['item-1'],
      '.name@text': '发现书籍',
      '.link@href': '/book/2',
      '.info': 'detail-container',
      'h1@text': '详情书籍',
      '#intro@text': '这是一段简介',
      'a.toc@href': '/toc',
      'li.chapter': <String>['c1', 'c2'],
      'a@text': '第一章 起点',
      'a@href': '/chap/1',
      '#content@html': '这是正文内容。',
      ...overrides,
    });

Map<String, Object> _routes() => <String, Object>{
  'https://example.test/search?q=abc&page=1':
      '<html><body>search</body></html>',
  'https://example.test/list/1.html': '<html><body>explore</body></html>',
  'https://example.test/book/1': '<html><body>detail</body></html>',
  'https://example.test/toc': '<html><body>toc</body></html>',
  'https://example.test/chap/1': '<html><body>chapter</body></html>',
};

SourceDebugger _debuggerFor(
  SourceHttpClient client, {
  Duration timeout = const Duration(seconds: 5),
  Iterable<BookSource>? sources,
  SourceRateLimiter? rateLimiter,
}) {
  final repository = InMemoryBookSourceRepository(
    initialSources: sources ?? <BookSource>[_fullSource()],
  );
  final parser = SourceParser(
    ruleEngine: FakeRuleEngine(_handler()),
    httpClient: client,
    rateLimiter: rateLimiter,
  );
  return SourceDebugger(
    repository: repository,
    parser: parser,
    defaultTimeout: timeout,
  );
}

Future<void> _waitUntil(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue, reason: '等待条件超时');
}

/// 浏览器人机验证 fake 宿主：记录弹窗次数并按需返回 Cookie 头。
class _FakeAwaitHost implements SourceBrowserAwaitHost {
  _FakeAwaitHost({this.cookieHeader});

  final String? cookieHeader;
  int openCalls = 0;

  @override
  bool get supportsBrowserAwait => true;

  @override
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  ) async {
    openCalls++;
    return SourceBrowserAwaitResult(cookieHeader: cookieHeader);
  }

  @override
  void cancelBrowserAwait() {}
}

/// 可手动放行的 HTTP 客户端，用于互斥与超时测试。
class _GatedHttpClient implements SourceHttpClient {
  _GatedHttpClient(this.inner);

  final FakeSourceHttpClient inner;
  final Completer<void> gate = Completer<void>();

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    await gate.future;
    return inner.send(request);
  }

  @override
  void close() => inner.close();
}

/// 请求完成后触发回调的 HTTP 客户端（用于在阶段间触发取消）。
class _CallbackHttpClient implements SourceHttpClient {
  _CallbackHttpClient(this.inner, this.onRequest);

  final FakeSourceHttpClient inner;
  final void Function(String url) onRequest;

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    final response = await inner.send(request);
    onRequest(request.url);
    return response;
  }

  @override
  void close() => inner.close();
}

void main() {
  group('parseDebugKey', () {
    test('识别 5 种 key 形态', () {
      final search = parseDebugKey(' 斗破苍穹 ');
      expect(search.kind, DebugKeyKind.search);
      expect(search.value, '斗破苍穹');

      final explore = parseDebugKey(
        '玄幻::https://example.test/list/{{page}}.html',
      );
      expect(explore.kind, DebugKeyKind.explore);
      expect(explore.value, '玄幻');
      expect(explore.exploreUrl, 'https://example.test/list/{{page}}.html');

      final info = parseDebugKey('https://example.test/book/1');
      expect(info.kind, DebugKeyKind.bookInfo);
      expect(info.value, 'https://example.test/book/1');

      final toc = parseDebugKey('++https://example.test/toc');
      expect(toc.kind, DebugKeyKind.toc);
      expect(toc.value, 'https://example.test/toc');

      final content = parseDebugKey('--https://example.test/chap/1');
      expect(content.kind, DebugKeyKind.content);
      expect(content.value, 'https://example.test/chap/1');
    });

    test('空 key / 缺少 URL 抛 FormatException', () {
      expect(() => parseDebugKey('   '), throwsA(isA<FormatException>()));
      expect(() => parseDebugKey('++'), throwsA(isA<FormatException>()));
      expect(() => parseDebugKey('--'), throwsA(isA<FormatException>()));
      expect(() => parseDebugKey('玄幻::'), throwsA(isA<FormatException>()));
    });
  });

  group('SourceDebugger', () {
    test('关键词搜索调试：逐行耗时日志 + state 1000，不发送中间态', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      final events = await debugger
          .debug(bookSourceUrl: testSourceUrl, key: 'abc')
          .toList();

      final logLines = events
          .where((e) => e.isLog)
          .map((e) => e.text!)
          .toList();
      expect(logLines, isNotEmpty);
      for (final line in logLines) {
        expect(line, matches(RegExp(r'^\[\+\d+ms\] ')));
      }
      expect(logLines.join('\n'), contains('示例书籍'));
      expect(logLines.join('\n'), contains('结果数量: 2'));

      final states = events
          .where((e) => e.state != null)
          .map((e) => e.state)
          .toList();
      expect(states, <int>[SourceDebugger.stateDone]);
      expect(events.last.isTerminal, isTrue);
      expect(events.last.timedOut, isFalse);
      expect(
        http.requests.single.url,
        'https://example.test/search?q=abc&page=1',
      );
      expect(debugger.isBusy, isFalse);
    });

    test('发现调试：名称::发现URL', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      final result = await debugger.run(
        bookSourceUrl: testSourceUrl,
        key: '玄幻::https://example.test/list/{{page}}.html',
      );
      expect(result.state, SourceDebugger.stateDone);
      expect(result.isSuccess, isTrue);
      expect(result.timedOut, isFalse);
      expect(result.text, contains('发现书籍'));
      expect(http.requests.single.url, 'https://example.test/list/1.html');
    });

    test('详情页 URL 调试：依次解析详情、目录、首章正文', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      final result = await debugger.run(
        bookSourceUrl: testSourceUrl,
        key: 'https://example.test/book/1',
      );
      expect(result.state, SourceDebugger.stateDone);
      final text = result.text;
      expect(text, contains('详情书籍'));
      expect(text, contains('这是一段简介'));
      expect(text, contains('章节数量: 2'));
      expect(text, contains('第一章 起点'));
      expect(text, contains('正文字数: ${'这是正文内容。'.length}'));
      expect(text, contains('这是正文内容。'));
      expect(http.requests.map((r) => r.url).toList(), <String>[
        'https://example.test/book/1',
        'https://example.test/toc',
        'https://example.test/chap/1',
      ]);
    });

    test('++目录URL 调试', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      final result = await debugger.run(
        bookSourceUrl: testSourceUrl,
        key: '++https://example.test/toc',
      );
      expect(result.state, SourceDebugger.stateDone);
      expect(result.text, contains('第一章 起点'));
      expect(result.text, contains('最后一章'));
      expect(http.requests.single.url, 'https://example.test/toc');
    });

    test('--正文URL 调试', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      final result = await debugger.run(
        bookSourceUrl: testSourceUrl,
        key: '--https://example.test/chap/1',
      );
      expect(result.state, SourceDebugger.stateDone);
      final text = result.text;
      expect(text, contains('章节标题: 详情书籍'));
      expect(text, contains('这是正文内容。'));
      expect(http.requests.single.url, 'https://example.test/chap/1');
    });

    test('书源不存在时以 state -1 结束', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      final result = await debugger.run(
        bookSourceUrl: 'https://missing.test',
        key: 'abc',
      );
      expect(result.state, SourceDebugger.stateError);
      expect(result.timedOut, isFalse);
      expect(result.text, contains('书源不存在'));
      expect(debugger.isBusy, isFalse);
    });

    test('解析失败（404）时输出错误日志并以 state -1 结束', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      final result = await debugger.run(
        bookSourceUrl: testSourceUrl,
        key: 'https://example.test/not-found',
      );
      expect(result.state, SourceDebugger.stateError);
      expect(result.timedOut, isFalse);
      expect(result.text, contains('调试失败'));
      expect(debugger.isBusy, isFalse);
    });

    test('风控失败（403）时调试日志包含诊断码与原因码', () async {
      const searchUrl = 'https://example.test/search?q=abc&page=1';
      final http = FakeSourceHttpClient(<String, Object>{
        searchUrl: const SourceResponse(
          url: searchUrl,
          statusCode: 403,
          body: '<html>forbidden</html>',
        ),
      });
      final debugger = _debuggerFor(http);
      final result = await debugger.run(
        bookSourceUrl: testSourceUrl,
        key: 'abc',
      );

      expect(result.state, SourceDebugger.stateError);
      expect(result.text, contains('调试失败: HTTP 状态码 403'));
      expect(result.text, contains('诊断码: E_RISK_CONTROL'));
      expect(result.text, contains('原因: risk_control'));
    });

    test('调试通道互斥：占用时返回“调试通道占用中，请稍后重试”', () async {
      final gated = _GatedHttpClient(FakeSourceHttpClient(_routes()));
      final debugger = _debuggerFor(gated);

      final stream = debugger.debug(bookSourceUrl: testSourceUrl, key: 'abc');
      expect(debugger.isBusy, isTrue);
      expect(
        () => debugger.debug(bookSourceUrl: testSourceUrl, key: 'abc'),
        throwsA(
          isA<DebugChannelBusyException>().having(
            (e) => e.toString(),
            'message',
            '调试通道占用中，请稍后重试',
          ),
        ),
      );
      expect(debugChannelBusyMessage, '调试通道占用中，请稍后重试');

      final done = stream.toList();
      gated.gate.complete();
      final events = await done;
      expect(events.last.state, SourceDebugger.stateDone);
      expect(debugger.isBusy, isFalse);

      final second = await debugger.run(
        bookSourceUrl: testSourceUrl,
        key: 'abc',
      );
      expect(second.state, SourceDebugger.stateDone);
    });

    test('调试超时：输出超时提示并以 state -1 结束，释放通道', () async {
      final gated = _GatedHttpClient(FakeSourceHttpClient(_routes()));
      final debugger = _debuggerFor(gated, timeout: const Duration(seconds: 1));
      final events = await debugger
          .debug(
            bookSourceUrl: testSourceUrl,
            key: 'abc',
            timeout: const Duration(seconds: 1),
          )
          .toList();

      expect(events.last.state, SourceDebugger.stateError);
      expect(events.last.timedOut, isTrue);
      final text = events.where((e) => e.isLog).map((e) => e.text!).join('\n');
      expect(text, contains('[调试超时 1s，以上为已收到的部分日志]'));
      expect(debugger.isBusy, isFalse);

      gated.gate.complete();
    });
  });

  group('SourceDebugger.verifyCandidate', () {
    test('透传 parser 的 browserAwaitHost 与 cookieStore：候选验证命中挑战页会弹窗', () async {
      const searchUrl = 'https://example.test/search?q=abc&page=1';
      final http = FakeSourceHttpClient(
        _routes()
          ..[searchUrl] = const SourceResponse(
            url: searchUrl,
            statusCode: 200,
            body:
                '<html><head><title>Just a moment...</title></head>'
                '<body>checking</body></html>',
          ),
      );
      final host = _FakeAwaitHost(cookieHeader: 'cf_clearance=ok');
      final store = InMemoryCookieStore();
      final debugger = SourceDebugger(
        repository: InMemoryBookSourceRepository(
          initialSources: <BookSource>[_fullSource()],
        ),
        parser: SourceParser(
          ruleEngine: FakeRuleEngine(_handler()),
          httpClient: http,
          browserAwaitHost: host,
          cookieStore: store,
          challengeRetryDelay: Duration.zero,
        ),
        defaultTimeout: const Duration(seconds: 5),
      );

      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
      );

      // 搜索命中挑战页：弹窗 1 次（重试仍挑战即停，不循环），Cookie 写回
      // 传给候选 parser 的 CookieStore。
      expect(host.openCalls, 1);
      expect(store.getCookieHeader(searchUrl), 'cf_clearance=ok');
      final searchStage = verification.stages.first;
      expect(searchStage.stage, SourceDebugger.verifyStageSearch);
      expect(searchStage.ok, isFalse);
      expect(searchStage.message, contains('诊断码: E_RISK_CONTROL'));
      expect(searchStage.message, contains('原因: challenge'));
    });

    test('完整链成功：search → bookInfo → toc → content，只读不写库', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
      );

      expect(verification.verified, isTrue);
      expect(verification.stages.map((s) => s.stage).toList(), <String>[
        'search',
        'bookInfo',
        'toc',
        'content',
      ]);
      expect(verification.stages.every((s) => s.ok), isTrue);
      expect(
        verification.stages.map((s) => s.message).join('\n'),
        contains('示例书籍'),
      );
      expect(http.requests.map((r) => r.url).toList(), <String>[
        'https://example.test/search?q=abc&page=1',
        'https://example.test/book/1',
        'https://example.test/toc',
        'https://example.test/chap/1',
      ]);
      expect(
        (await debugger.repository.getAll()).map((s) => s.bookSourceUrl),
        <String>[testSourceUrl],
      );
      expect(debugger.isBusy, isFalse);
    });

    test('候选书源 enabledCookieJar=false 沿调试路径传入请求', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      final candidate = _fullSource().copyWith(enabledCookieJar: false);

      final verification = await debugger.verifyCandidate(
        candidate,
        searchKeyword: 'abc',
      );

      expect(verification.verified, isTrue);
      expect(
        http.requests.every((request) => request.enabledCookieJar == false),
        isTrue,
      );
    });

    test('候选书源 enabledCookieJar=true 沿调试路径传入请求', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      final candidate = _fullSource().copyWith(enabledCookieJar: true);

      final verification = await debugger.verifyCandidate(
        candidate,
        searchKeyword: 'abc',
      );

      expect(verification.verified, isTrue);
      expect(
        http.requests.every((request) => request.enabledCookieJar),
        isTrue,
      );
    });

    test('调试会话透传书源 enabledCookieJar=false', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(
        http,
        sources: <BookSource>[_fullSource().copyWith(enabledCookieJar: false)],
      );

      final result = await debugger.run(
        bookSourceUrl: testSourceUrl,
        key: 'abc',
      );

      expect(result.state, SourceDebugger.stateDone);
      expect(http.requests, isNotEmpty);
      expect(
        http.requests.every((request) => request.enabledCookieJar == false),
        isTrue,
      );
    });

    test('默认搜索关键词来自词表；注入 randomInt 后可复现并记录在搜索阶段文案', () async {
      const picked = '看';
      final encoded = Uri.encodeQueryComponent(picked);
      final searchUrl = 'https://example.test/search?q=$encoded&page=1';
      final routes = _routes()
        ..[searchUrl] = '<html><body>search</body></html>';
      final http = FakeSourceHttpClient(routes);
      final debugger = _debuggerFor(http);
      int? seenMax;
      final verification = await debugger.verifyCandidate(
        _fullSource(),
        randomInt: (max) {
          seenMax = max;
          return kVerifySearchKeywords.indexOf(picked);
        },
      );

      expect(seenMax, kVerifySearchKeywords.length);
      expect(verification.verified, isTrue);
      expect(http.requests.first.url, searchUrl);
      final searchStage = verification.stages.firstWhere(
        (stage) => stage.stage == SourceDebugger.verifyStageSearch,
      );
      expect(searchStage.ok, isTrue);
      expect(searchStage.message, contains('搜索关键词：$picked'));
    });

    test('显式 searchKeyword 优先，不触发随机选词', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      var randomCalled = false;
      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
        randomInt: (max) {
          randomCalled = true;
          return 0;
        },
      );

      expect(randomCalled, isFalse);
      expect(verification.verified, isTrue);
      expect(
        http.requests.first.url,
        'https://example.test/search?q=abc&page=1',
      );
    });

    test('verifyCandidate 复用 parser 限速器：按 concurrentRate 等待后放行', () async {
      final http = FakeSourceHttpClient(_routes());
      var now = DateTime.utc(2026, 1, 1, 12);
      final scheduled = <Duration>[];
      final pending = <void Function()>[];
      var autoRelease = false;
      final limiter = SourceRateLimiter(
        now: () => now,
        schedule: (duration, callback) {
          scheduled.add(duration);
          void release() {
            now = now.add(duration);
            callback();
          }

          if (autoRelease) {
            release();
          } else {
            pending.add(release);
          }
        },
      );
      final debugger = _debuggerFor(http, rateLimiter: limiter);
      final candidate = _fullSource().copyWith(concurrentRate: '1000');

      final pendingVerification = debugger.verifyCandidate(
        candidate,
        searchKeyword: 'abc',
      );
      await _waitUntil(() => scheduled.isNotEmpty);

      // 首次请求立即放行；第二次请求预约到 1000ms 之后，放行前不发出。
      expect(http.requests, hasLength(1));
      expect(scheduled.single, const Duration(milliseconds: 1000));
      expect(pending, hasLength(1));

      autoRelease = true;
      for (final release in pending) {
        release();
      }
      pending.clear();

      final verification = await pendingVerification;
      expect(verification.verified, isTrue);
      expect(http.requests, hasLength(4));
      expect(
        scheduled.every((d) => d == const Duration(milliseconds: 1000)),
        isTrue,
      );
    });

    test('候选验证搜索阶段文案包含风控诊断码与关键词', () async {
      const searchUrl = 'https://example.test/search?q=abc&page=1';
      final http = FakeSourceHttpClient(
        _routes()
          ..[searchUrl] = const SourceResponse(
            url: searchUrl,
            statusCode: 429,
            body: '<html>too many requests</html>',
          ),
      );
      final debugger = _debuggerFor(http);

      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
      );

      final searchStage = verification.stages.first;
      expect(searchStage.stage, SourceDebugger.verifyStageSearch);
      expect(searchStage.ok, isFalse);
      expect(searchStage.message, contains('诊断码: E_RISK_CONTROL'));
      expect(searchStage.message, contains('原因: risk_control'));
      expect(searchStage.message, contains('搜索关键词：abc'));
    });

    test('搜索无结果时回落探索分类，explore 不算必需阶段', () async {
      final http = FakeSourceHttpClient(
        _routes()..['https://example.test/book/2'] = '<html>detail2</html>',
      );
      final debugger = SourceDebugger(
        repository: InMemoryBookSourceRepository(
          initialSources: <BookSource>[_fullSource()],
        ),
        parser: SourceParser(
          ruleEngine: FakeRuleEngine(
            _handler(<String, Object>{'.result': <String>[]}),
          ),
          httpClient: http,
        ),
        defaultTimeout: const Duration(seconds: 5),
      );

      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
      );

      expect(verification.verified, isTrue);
      final byStage = {
        for (final stage in verification.stages) stage.stage: stage,
      };
      expect(byStage['search']!.ok, isFalse);
      expect(byStage['explore']!.ok, isTrue);
      expect(byStage['explore']!.message, contains('发现回落成功'));
      expect(byStage['bookInfo']!.ok, isTrue);
      expect(byStage['toc']!.ok, isTrue);
      expect(byStage['content']!.ok, isTrue);
      expect(
        http.requests.map((r) => r.url).toList(),
        containsAll(<String>[
          'https://example.test/list/1.html',
          'https://example.test/book/2',
        ]),
      );
    });

    test('目录为空：toc 失败，content 跳过，整体 verified=false', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = SourceDebugger(
        repository: InMemoryBookSourceRepository(
          initialSources: <BookSource>[_fullSource()],
        ),
        parser: SourceParser(
          ruleEngine: FakeRuleEngine(
            _handler(<String, Object>{'li.chapter': <String>[]}),
          ),
          httpClient: http,
        ),
      );
      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
      );

      expect(verification.verified, isFalse);
      final byStage = {
        for (final stage in verification.stages) stage.stage: stage,
      };
      expect(byStage['search']!.ok, isTrue);
      expect(byStage['toc']!.ok, isFalse);
      expect(byStage['content']!.ok, isFalse);
      expect(byStage['content']!.message, contains('跳过'));
      expect(http.requests.every((r) => !r.url.contains('/chap/')), isTrue);
    });

    test('正文为空：ParserException 被捕获为 content 失败，不抛出', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = SourceDebugger(
        repository: InMemoryBookSourceRepository(
          initialSources: <BookSource>[_fullSource()],
        ),
        parser: SourceParser(
          ruleEngine: FakeRuleEngine(
            _handler(<String, Object>{'#content@html': ''}),
          ),
          httpClient: http,
        ),
      );
      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
      );

      expect(verification.verified, isFalse);
      final content = verification.stages.last;
      expect(content.stage, 'content');
      expect(content.ok, isFalse);
      expect(content.message, isNotEmpty);
    });

    test('正文为短错误文案时判定失败', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = SourceDebugger(
        repository: InMemoryBookSourceRepository(
          initialSources: <BookSource>[_fullSource()],
        ),
        parser: SourceParser(
          ruleEngine: FakeRuleEngine(
            _handler(<String, Object>{'#content@html': '404 Not Found'}),
          ),
          httpClient: http,
        ),
      );
      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
      );

      expect(verification.verified, isFalse);
      final content = verification.stages.last;
      expect(content.ok, isFalse);
      expect(content.message, contains('错误文案'));
    });

    test('搜索抛异常（网络异常）：不抛出，后续阶段标记跳过', () async {
      final source = BookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': testSourceUrl,
        'bookSourceName': '仅搜索源',
        'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
        'ruleSearch': <String, dynamic>{
          'bookList': '.result',
          'name': 'h3@text',
          'bookUrl': 'h3@href',
        },
      });
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': Exception('network down'),
      });
      final debugger = SourceDebugger(
        repository: InMemoryBookSourceRepository(),
        parser: SourceParser(
          ruleEngine: FakeRuleEngine(_handler()),
          httpClient: http,
        ),
      );
      final verification = await debugger.verifyCandidate(
        source,
        searchKeyword: 'abc',
      );

      expect(verification.verified, isFalse);
      expect(verification.stages.map((s) => s.stage).toList(), <String>[
        'search',
        'bookInfo',
        'toc',
        'content',
      ]);
      expect(verification.stages.first.ok, isFalse);
      expect(verification.stages.first.message, contains('network down'));
      expect(verification.stages.skip(1).every((s) => !s.ok), isTrue);
    });

    test('错误消息脱敏：URL 中的 token 不进入 message', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = SourceDebugger(
        repository: InMemoryBookSourceRepository(
          initialSources: <BookSource>[_fullSource()],
        ),
        parser: SourceParser(
          ruleEngine: FakeRuleEngine(
            _handler(<String, Object>{'h3@href': '/book/1?token=secret123'}),
          ),
          httpClient: http,
        ),
      );
      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
      );

      expect(verification.verified, isFalse);
      final info = verification.stages.firstWhere((s) => s.stage == 'bookInfo');
      expect(info.ok, isFalse);
      expect(info.message, isNot(contains('secret123')));
      expect(info.message, contains('***'));
    });

    test('超时：记录超时失败阶段并返回 verified=false，不抛出', () async {
      final gated = _GatedHttpClient(FakeSourceHttpClient(_routes()));
      final debugger = _debuggerFor(gated);
      final verification = await debugger.verifyCandidate(
        _fullSource(),
        timeout: const Duration(milliseconds: 100),
        searchKeyword: 'abc',
      );

      expect(verification.verified, isFalse);
      expect(verification.stages.first.stage, 'search');
      expect(verification.stages.first.ok, isFalse);
      expect(verification.stages.first.message, contains('超时'));
      gated.gate.complete();
    });

    test('取消：search 完成后 isCancelled 为 true 则中止后续阶段并抛 VerificationCancelledException', () async {
      var cancelled = false;
      final inner = FakeSourceHttpClient(_routes());
      final http = _CallbackHttpClient(inner, (url) {
        if (url.contains('/search')) cancelled = true;
      });
      final debugger = _debuggerFor(http);

      await expectLater(
        debugger.verifyCandidate(
          _fullSource(),
          searchKeyword: 'abc',
          isCancelled: () => cancelled,
        ),
        throwsA(isA<VerificationCancelledException>()),
      );
      // 只执行了搜索阶段，详情/目录/正文未发起。
      expect(inner.requests.map((request) => request.url).toList(), <String>[
        'https://example.test/search?q=abc&page=1',
      ]);

      // 进入前已取消：不发起任何请求。
      final untouched = FakeSourceHttpClient(_routes());
      final debugger2 = _debuggerFor(untouched);
      await expectLater(
        debugger2.verifyCandidate(
          _fullSource(),
          searchKeyword: 'abc',
          isCancelled: () => true,
        ),
        throwsA(isA<VerificationCancelledException>()),
      );
      expect(untouched.requests, isEmpty);
    });

    test('参数错误（maxPages <= 0）抛 ArgumentError', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);
      await expectLater(
        debugger.verifyCandidate(_fullSource(), maxPages: 0),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('CandidateVerification JSON 往返', () {
      final verification = CandidateVerification(
        verified: true,
        stages: const <VerificationStage>[
          VerificationStage(stage: 'toc', ok: true, message: '目录解析成功'),
        ],
        checkedAt: DateTime.utc(2026, 12, 23, 10),
      );
      final restored = CandidateVerification.fromJson(verification.toJson());
      expect(restored.verified, isTrue);
      expect(restored.stages.single.stage, 'toc');
      expect(restored.checkedAt, verification.checkedAt);
      expect(
        () => CandidateVerification.fromJson(<String, dynamic>{
          'verified': 'yes',
          'stages': <Object>[],
          'checkedAt': '2026-12-23T10:00:00Z',
        }),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('SourceDebugger 严格验证与定向复验', () {
    test('严格模式：四段全部通过，正文校验首章与末章两个不同章节 URL', () async {
      final http = FakeSourceHttpClient(_twoChapterRoutes());
      final debugger = _debuggerWithHandler(http, _twoChapterHandler());

      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
        strict: true,
      );

      expect(verification.verified, isTrue);
      expect(verification.strict, isTrue);
      expect(verification.recheck, isNull);
      expect(verification.stages.map((s) => s.stage).toList(), <String>[
        'search',
        'bookInfo',
        'toc',
        'content',
      ]);
      expect(verification.stages.every((s) => s.ok), isTrue);
      final content = verification.stages.last;
      expect(content.message, contains('严格模式正文解析成功'));
      expect(content.message, contains('校验 2 章'));
      expect(http.requests.map((r) => r.url).toList(), <String>[
        'https://example.test/search?q=abc&page=1',
        'https://example.test/book/1',
        'https://example.test/toc',
        'https://example.test/chap/1',
        'https://example.test/chap/2',
      ]);
    });

    test('严格模式不接受 explore 回落替代 search 阶段（宽松模式仍允许）', () async {
      Map<String, Object> routes() => _twoChapterRoutes()
        ..['https://example.test/book/2'] = '<html><body>detail2</body></html>';

      // 宽松模式：搜索无结果，explore 回落成功 → verified=true。
      final looseDebugger = _debuggerWithHandler(
        FakeSourceHttpClient(routes()),
        _exploreFallbackHandler(),
      );
      final loose = await looseDebugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
      );
      expect(loose.verified, isTrue);
      expect(loose.strict, isFalse);
      final looseByStage = {for (final s in loose.stages) s.stage: s};
      expect(looseByStage['search']!.ok, isFalse);
      expect(looseByStage['explore']!.ok, isTrue);
      expect(looseByStage['explore']!.message, isNot(contains('严格模式')));

      // 严格模式：同一场景回落仍执行（用于后续阶段诊断），但 search 不通过
      // 即整体判 verified=false，不接受 explore 替代 search。
      final strictDebugger = _debuggerWithHandler(
        FakeSourceHttpClient(routes()),
        _exploreFallbackHandler(),
      );
      final strict = await strictDebugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
        strict: true,
      );
      expect(strict.verified, isFalse);
      expect(strict.strict, isTrue);
      final byStage = {for (final s in strict.stages) s.stage: s};
      expect(byStage['search']!.ok, isFalse);
      expect(byStage['explore']!.ok, isTrue);
      expect(byStage['explore']!.message, contains('严格模式不接受发现回落'));
      expect(byStage['bookInfo']!.ok, isTrue);
      expect(byStage['toc']!.ok, isTrue);
      expect(byStage['content']!.ok, isTrue);
    });

    test('严格模式不接受仅首章：章节 URL 去重后不足两章时 content 失败且不发正文请求', () async {
      // 默认夹具两章都解析出同一章节 URL（/chap/1），去重后仅 1 个可用章节。
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);

      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
        strict: true,
      );

      expect(verification.verified, isFalse);
      expect(verification.strict, isTrue);
      final byStage = {for (final s in verification.stages) s.stage: s};
      expect(byStage['search']!.ok, isTrue);
      expect(byStage['bookInfo']!.ok, isTrue);
      expect(byStage['toc']!.ok, isTrue);
      final content = byStage['content']!;
      expect(content.ok, isFalse);
      expect(content.message, contains('严格模式要求至少校验 2 个不同章节 URL 的正文'));
      expect(content.message, contains('仅 1 个'));
      expect(http.requests.every((r) => !r.url.contains('/chap/')), isTrue);
    });

    test('严格模式正文多章校验：末章正文疑似错误文案时 content 失败', () async {
      final http = FakeSourceHttpClient(_twoChapterRoutes());
      final debugger = _debuggerWithHandler(
        http,
        _twoChapterHandler(secondChapterContent: '404 Not Found'),
      );

      final verification = await debugger.verifyCandidate(
        _fullSource(),
        searchKeyword: 'abc',
        strict: true,
      );

      expect(verification.verified, isFalse);
      final content = verification.stages.last;
      expect(content.stage, 'content');
      expect(content.ok, isFalse);
      expect(content.message, contains('严格模式正文校验失败'));
      expect(content.message, contains('疑似错误文案'));
      expect(
        http.requests.map((r) => r.url).toList(),
        containsAll(<String>[
          'https://example.test/chap/1',
          'https://example.test/chap/2',
        ]),
      );
    });

    test('定向复验 search：原搜索词样本复验通过，只发起搜索请求', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);

      final result = await debugger.recheckFailedStage(
        _fullSource(),
        failedStage: SourceDebugger.verifyStageSearch,
        sample: const VerifySample(searchKeyword: 'abc'),
      );

      expect(result.verified, isTrue);
      expect(result.stages.single.stage, SourceDebugger.verifyStageSearch);
      expect(result.stages.single.ok, isTrue);
      final recheck = result.recheck!;
      expect(recheck.stage, SourceDebugger.verifyStageSearch);
      expect(recheck.status, RecheckStatus.passed);
      expect(recheck.ok, isTrue);
      expect(recheck.unverifiable, isFalse);
      expect(recheck.sample.searchKeyword, 'abc');
      expect(recheck.message, contains('定向复验 search 通过'));
      expect(http.requests.map((r) => r.url).toList(), <String>[
        'https://example.test/search?q=abc&page=1',
      ]);
    });

    test('定向复验 content：原章节 URL 样本复验通过，只发起该章节请求', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);

      final result = await debugger.recheckFailedStage(
        _fullSource(),
        failedStage: SourceDebugger.verifyStageContent,
        sample: const VerifySample(chapterUrl: 'https://example.test/chap/1'),
      );

      expect(result.verified, isTrue);
      expect(result.stages.single.stage, SourceDebugger.verifyStageContent);
      expect(result.stages.single.ok, isTrue);
      expect(result.recheck!.status, RecheckStatus.passed);
      expect(result.recheck!.message, contains('定向复验 content 通过'));
      expect(http.requests.map((r) => r.url).toList(), <String>[
        'https://example.test/chap/1',
      ]);
    });

    test('定向复验 toc：仅提供原书键时先解析出目录地址再复验目录', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);

      final result = await debugger.recheckFailedStage(
        _fullSource(),
        failedStage: SourceDebugger.verifyStageToc,
        sample: const VerifySample(bookUrl: 'https://example.test/book/1'),
      );

      expect(result.verified, isTrue);
      expect(result.recheck!.status, RecheckStatus.passed);
      expect(result.recheck!.message, contains('定向复验 toc 通过'));
      expect(http.requests.map((r) => r.url).toList(), <String>[
        'https://example.test/book/1',
        'https://example.test/toc',
      ]);
    });

    test('定向复验：样本缺失或阶段未知时明确标注 unverifiable，不发请求', () async {
      final untouched = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(untouched);

      final missingSample = await debugger.recheckFailedStage(
        _fullSource(),
        failedStage: SourceDebugger.verifyStageContent,
        sample: VerifySample.empty,
      );
      expect(missingSample.verified, isFalse);
      expect(missingSample.stages.single.ok, isFalse);
      final missingRecheck = missingSample.recheck!;
      expect(missingRecheck.status, RecheckStatus.unverifiable);
      expect(missingRecheck.ok, isFalse);
      expect(missingRecheck.unverifiable, isTrue);
      expect(missingRecheck.message, startsWith('unverifiable：'));
      expect(missingRecheck.message, contains('content'));

      final unknownStage = await debugger.recheckFailedStage(
        _fullSource(),
        failedStage: 'unknownStage',
        sample: const VerifySample(bookUrl: 'https://example.test/book/1'),
      );
      expect(unknownStage.verified, isFalse);
      expect(unknownStage.recheck!.status, RecheckStatus.unverifiable);
      expect(unknownStage.recheck!.message, contains('未知的失败阶段'));
      expect(untouched.requests, isEmpty);
    });

    test('定向复验：原样本可复验但场景仍失败时状态为 failed，不向上抛出', () async {
      final http = FakeSourceHttpClient(_twoChapterRoutes());
      final debugger = _debuggerWithHandler(
        http,
        _twoChapterHandler(secondChapterContent: '404 Not Found'),
      );

      final result = await debugger.recheckFailedStage(
        _fullSource(),
        failedStage: SourceDebugger.verifyStageContent,
        sample: const VerifySample(chapterUrl: 'https://example.test/chap/2'),
      );

      expect(result.verified, isFalse);
      expect(result.stages.single.ok, isFalse);
      final recheck = result.recheck!;
      expect(recheck.status, RecheckStatus.failed);
      expect(recheck.unverifiable, isFalse);
      expect(recheck.message, contains('定向复验 content 失败'));
      expect(recheck.message, contains('疑似错误文案'));
    });

    test(
      'verifyCandidate 严格模式 + 定向复验通过后整体 verified=true，recheck 记录结果',
      () async {
        final http = FakeSourceHttpClient(_twoChapterRoutes());
        final debugger = _debuggerWithHandler(http, _twoChapterHandler());

        final verified = await debugger.verifyCandidate(
          _fullSource(),
          searchKeyword: 'abc',
          strict: true,
          recheckStage: SourceDebugger.verifyStageContent,
          recheckSample: const VerifySample(
            chapterUrl: 'https://example.test/chap/2',
          ),
        );

        expect(verified.verified, isTrue);
        expect(verified.strict, isTrue);
        final recheck = verified.recheck!;
        expect(recheck.stage, SourceDebugger.verifyStageContent);
        expect(recheck.status, RecheckStatus.passed);
        expect(recheck.ok, isTrue);
        expect(verified.stages.map((s) => s.stage).toList(), <String>[
          'search',
          'bookInfo',
          'toc',
          'content',
        ]);
        // 严格正文校验（首章 + 末章）与定向复验（原章节）各请求一次 /chap/2。
        expect(
          http.requests
              .where((r) => r.url == 'https://example.test/chap/2')
              .length,
          2,
        );
      },
    );

    test(
      'verifyCandidate 严格模式四段通过但定向复验 unverifiable → verified=false 并标注',
      () async {
        final http = FakeSourceHttpClient(_twoChapterRoutes());
        final debugger = _debuggerWithHandler(http, _twoChapterHandler());

        final result = await debugger.verifyCandidate(
          _fullSource(),
          searchKeyword: 'abc',
          strict: true,
          recheckStage: SourceDebugger.verifyStageContent,
          recheckSample: VerifySample.empty,
        );

        expect(result.verified, isFalse);
        expect(result.strict, isTrue);
        expect(result.stages.every((s) => s.ok), isTrue);
        final recheck = result.recheck!;
        expect(recheck.status, RecheckStatus.unverifiable);
        expect(recheck.unverifiable, isTrue);
        expect(recheck.message, startsWith('unverifiable：'));
      },
    );

    test('verifyStrict 严格模式四段通过但定向复验失败 → verified=false', () async {
      final http = FakeSourceHttpClient(_twoChapterRoutes());
      final debugger = _debuggerWithHandler(http, _twoChapterHandler());

      final result = await debugger.verifyStrict(
        _fullSource(),
        searchKeyword: 'abc',
        recheckStage: SourceDebugger.verifyStageSearch,
        recheckSample: const VerifySample(searchKeyword: 'missing'),
      );

      expect(result.strict, isTrue);
      expect(
        result.stages.where((s) => s.stage != 'explore').every((s) => s.ok),
        isTrue,
      );
      expect(result.recheck!.status, RecheckStatus.failed);
      expect(result.recheck!.message, contains('定向复验 search 失败'));
      expect(result.verified, isFalse);
    });

    test('定向复验参数校验：maxPages<=0 / 已取消 / verifyCandidate 复验参数不成对', () async {
      final http = FakeSourceHttpClient(_routes());
      final debugger = _debuggerFor(http);

      await expectLater(
        debugger.recheckFailedStage(
          _fullSource(),
          failedStage: SourceDebugger.verifyStageContent,
          sample: const VerifySample(chapterUrl: 'https://example.test/chap/1'),
          maxPages: 0,
        ),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        debugger.recheckFailedStage(
          _fullSource(),
          failedStage: SourceDebugger.verifyStageContent,
          sample: const VerifySample(chapterUrl: 'https://example.test/chap/1'),
          isCancelled: () => true,
        ),
        throwsA(isA<VerificationCancelledException>()),
      );
      await expectLater(
        debugger.verifyCandidate(
          _fullSource(),
          searchKeyword: 'abc',
          recheckStage: SourceDebugger.verifyStageContent,
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(http.requests, isEmpty);
    });

    test('CandidateVerification 严格/定向复验 JSON 往返与旧数据兼容', () {
      final verification = CandidateVerification(
        verified: false,
        stages: const <VerificationStage>[
          VerificationStage(stage: 'content', ok: false, message: '正文解析失败'),
        ],
        checkedAt: DateTime.utc(2026, 12, 23, 10),
        strict: true,
        recheck: const VerificationRecheck(
          stage: 'content',
          status: RecheckStatus.unverifiable,
          message: 'unverifiable：content 阶段原章节 URL 样本缺失，无法定向复验',
          sample: VerifySample(),
        ),
      );
      final restored = CandidateVerification.fromJson(verification.toJson());
      expect(restored.verified, isFalse);
      expect(restored.strict, isTrue);
      final recheck = restored.recheck!;
      expect(recheck.stage, 'content');
      expect(recheck.status, RecheckStatus.unverifiable);
      expect(recheck.unverifiable, isTrue);
      expect(recheck.ok, isFalse);
      expect(recheck.message, verification.recheck!.message);

      // 旧数据不含 strict / recheck 字段：解析为宽松模式、无定向复验。
      final legacy = CandidateVerification.fromJson(<String, dynamic>{
        'verified': true,
        'stages': <Object>[],
        'checkedAt': '2026-12-23T10:00:00Z',
      });
      expect(legacy.strict, isFalse);
      expect(legacy.recheck, isNull);

      // 新字段类型非法时抛 FormatException。
      expect(
        () => CandidateVerification.fromJson(<String, dynamic>{
          'verified': true,
          'stages': <Object>[],
          'checkedAt': '2026-12-23T10:00:00Z',
          'strict': 'yes',
        }),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => CandidateVerification.fromJson(<String, dynamic>{
          'verified': true,
          'stages': <Object>[],
          'checkedAt': '2026-12-23T10:00:00Z',
          'recheck': 'bad',
        }),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => VerificationRecheck.fromJson(<String, dynamic>{
          'stage': 'content',
          'status': 'unknown',
          'message': 'x',
        }),
        throwsA(isA<FormatException>()),
      );
    });
  });
}

/// 两章不同 URL 的路由：在默认夹具上补充第二章正文页。
Map<String, Object> _twoChapterRoutes() =>
    _routes()
      ..['https://example.test/chap/2'] = '<html><body>chapter2</body></html>';

/// 两章不同 URL 的规则 handler：`a@href` 按章节条目返回 /chap/1 或 /chap/2，
/// `#content@html` 按正文页面返回不同文本（默认第二章正常，可注入异常文本）。
RuleHandler _twoChapterHandler({String secondChapterContent = '第二章正文。'}) {
  final base = _handler();
  return (request) {
    if (request.rule == 'a@href') {
      return one('${request.content}'.contains('c2') ? '/chap/2' : '/chap/1');
    }
    if (request.rule == '#content@html') {
      final body = '${request.content}';
      return one(body.contains('chapter2') ? secondChapterContent : '这是正文内容。');
    }
    return base(request);
  };
}

/// search 无结果（触发 explore 回落）的两章 handler。
RuleHandler _exploreFallbackHandler() {
  final base = _twoChapterHandler();
  return (request) {
    if (request.rule == '.result') return many(const <String>[]);
    return base(request);
  };
}

SourceDebugger _debuggerWithHandler(
  SourceHttpClient client,
  RuleHandler handler, {
  Duration timeout = const Duration(seconds: 5),
}) {
  return SourceDebugger(
    repository: InMemoryBookSourceRepository(
      initialSources: <BookSource>[_fullSource()],
    ),
    parser: SourceParser(
      ruleEngine: FakeRuleEngine(handler),
      httpClient: client,
    ),
    defaultTimeout: timeout,
  );
}
