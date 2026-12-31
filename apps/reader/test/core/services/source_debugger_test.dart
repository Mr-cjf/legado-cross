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
      expect(http.requests.single.url, 'https://example.test/search?q=abc&page=1');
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
      expect(
        verification.stages.map((s) => s.stage).toList(),
        <String>['search', 'bookInfo', 'toc', 'content'],
      );
      expect(verification.stages.every((s) => s.ok), isTrue);
      expect(verification.stages.map((s) => s.message).join('\n'), contains('示例书籍'));
      expect(
        http.requests.map((r) => r.url).toList(),
        <String>[
          'https://example.test/search?q=abc&page=1',
          'https://example.test/book/1',
          'https://example.test/toc',
          'https://example.test/chap/1',
        ],
      );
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
        sources: <BookSource>[
          _fullSource().copyWith(enabledCookieJar: false),
        ],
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
}
