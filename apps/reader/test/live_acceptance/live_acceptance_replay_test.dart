// record / replay 双轨验收的离线测试。
//
// 全部数据都是**合成 HTML**（不联网、不入库真实抓取内容）：
// - 验证 [ReplaySourceHttpClient] 命中 / 未命中 / close / 忽略 _meta；
// - 验证 [RecordingSourceHttpClient] 落盘前脱敏（移除 set-cookie 等）；
// - 用 replay 客户端 + 真实 DefaultRuleEngine 跑通
//   explore → exploreBooks → search → bookInfo → toc → content 全链路；
// - 验证 run.dart 的 --replay 接线（不发起任何网络请求）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import '../../tool/live_acceptance/replay.dart' as replay;
import '../../tool/live_acceptance/run.dart' as harness;

const String _base = 'https://replay.example.test';

/// 合成发现页：1 条分类链接（1 本书）。
const String _listHtml =
    '<html><body><div class="item">'
    '<a class="name" href="/book/1">示例书籍</a>'
    '<img src="/cover/1.jpg">'
    '</div></body></html>';

/// 合成搜索页：1 条结果。
const String _searchHtml =
    '<html><body><div class="item">'
    '<a class="name" href="/book/1">示例书籍</a>'
    '<img src="/cover/1.jpg">'
    '</div></body></html>';

/// 合成详情页。
const String _bookHtml =
    '<html><body><div class="info">'
    '<h1>示例书籍</h1>'
    '<img src="/cover/1.jpg">'
    '<a class="toc" href="/toc/1">目录</a>'
    '</div></body></html>';

/// 合成目录页：1 章。
const String _tocHtml =
    '<html><body><ul>'
    '<li class="chapter"><a href="/chapter/1">第1话</a></li>'
    '</ul></body></html>';

/// 合成正文页：2 张图片（纯图漫画章节）。
const String _chapterHtml =
    '<html><body><div class="cartoon">'
    '<img data-original="/img/1.jpg">'
    '<img data-original="/img/2.jpg">'
    '</div></body></html>';

/// 合成书源（与 Icu 的真实规则形态一致：静态选择器 + imageStyle FULL）。
BookSource _syntheticSource() {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': _base,
    'bookSourceName': '回放合成源',
    'bookSourceType': 0,
    'exploreUrl': '[{"title":"漫画","url":"/list/{{page}}.html"}]',
    'searchUrl': '/search/{{key}}/{{page}}',
    'ruleExplore': <String, dynamic>{
      'bookList': '.item',
      'name': '.name@text',
      'bookUrl': 'a@href',
      'coverUrl': 'img@src',
    },
    'ruleSearch': <String, dynamic>{
      'bookList': '.item',
      'name': '.name@text',
      'bookUrl': 'a@href',
      'coverUrl': 'img@src',
    },
    'ruleBookInfo': <String, dynamic>{
      'init': '.info',
      'name': 'h1@text',
      'coverUrl': 'img@src',
      'tocUrl': 'a.toc@href',
    },
    'ruleToc': <String, dynamic>{
      'chapterList': 'li.chapter',
      'chapterName': 'a@text',
      'chapterUrl': 'a@href',
    },
    'ruleContent': <String, dynamic>{
      'content': '.cartoon@html',
      'imageStyle': 'FULL',
    },
  });
}

/// 合成 fixture：每个 URL 一条响应（含 `_meta` 元数据）。
Map<String, Object?> _fixtureMap() {
  return <String, Object?>{
    '_meta': <String, Object?>{'version': 1, 'note': '合成夹具，非真实抓取'},
    '$_base/list/1.html': <String, Object?>{
      'statusCode': 200,
      'headers': <String, String>{'content-type': 'text/html; charset=utf-8'},
      'body': _listHtml,
    },
    '$_base/search/%E7%A4%BA%E4%BE%8B/1': <String, Object?>{
      'statusCode': 200,
      'headers': <String, String>{'content-type': 'text/html; charset=utf-8'},
      'body': _searchHtml,
    },
    '$_base/book/1': <String, Object?>{
      'statusCode': 200,
      'headers': <String, String>{'content-type': 'text/html; charset=utf-8'},
      'body': _bookHtml,
    },
    '$_base/toc/1': <String, Object?>{
      'statusCode': 200,
      'headers': <String, String>{'content-type': 'text/html; charset=utf-8'},
      'body': _tocHtml,
    },
    '$_base/chapter/1': <String, Object?>{
      'statusCode': 200,
      'headers': <String, String>{'content-type': 'text/html; charset=utf-8'},
      'body': _chapterHtml,
    },
  };
}

replay.ReplaySourceHttpClient _client() =>
    replay.ReplaySourceHttpClient.fromJsonString(
      jsonEncode(_fixtureMap()),
      fixturePath: 'memory://synthetic-fixture.json',
    );

void main() {
  group('ReplaySourceHttpClient', () {
    test('命中 URL 返回 fixture 中的状态码 / 响应头 / 正文，并忽略 _meta', () async {
      final client = _client();
      expect(client.entryCount, 5, reason: '_meta 不应计入条目');

      final response = await client.send(
        const SourceRequest(url: '$_base/book/1'),
      );

      expect(response.statusCode, 200);
      expect(response.body, _bookHtml);
      expect(response.url, '$_base/book/1');
      expect(response.header('Content-Type'), contains('text/html'));
      expect(response.contentType, contains('text/html'));
      expect(client.requestedUrls, <String>['$_base/book/1']);
      expect(client.missedUrls, isEmpty);

      client.close();
      expect(client.closed, isTrue);
    });

    test('未命中 URL 抛明确错误（含 URL 与 fixture 规模），不静默返回空响应', () async {
      final client = _client();

      await expectLater(
        client.send(const SourceRequest(url: '$_base/missing/page')),
        throwsA(
          isA<replay.ReplayMissException>()
              .having((e) => e.url, 'url', '$_base/missing/page')
              .having((e) => e.availableCount, 'availableCount', 5)
              .having((e) => e.toString(), 'message', contains('回放未命中 URL')),
        ),
      );
      expect(client.missedUrls, <String>['$_base/missing/page']);
    });

    test('非对象 fixture / 非对象条目在加载时报 FormatException', () {
      expect(
        () => replay.ReplaySourceHttpClient.fromJsonString('[]'),
        throwsFormatException,
      );
      expect(
        () => replay.ReplaySourceHttpClient.fromJsonString('{"$_base/x": 1}'),
        throwsFormatException,
      );
    });

    test('回放未命中不被判定为可重试的网络错误（重试不会自愈）', () {
      final miss = replay.ReplayMissException(
        '$_base/x',
        availableCount: 1,
      );
      final wrapped = ParserException(
        kind: ParserErrorKind.http,
        phase: 'search',
        message: 'HTTP 请求异常: $miss',
        cause: miss,
      );
      expect(harness.isNetworkError(wrapped), isFalse);
    });
  });

  group('RecordingSourceHttpClient', () {
    test('记录响应并脱敏：移除 set-cookie / cookie / authorization 等敏感头', () async {
      final inner = _StubHttpClient(
        const SourceResponse(
          url: '$_base/book/1',
          statusCode: 200,
          body: _bookHtml,
          headers: <String, String>{
            'Content-Type': 'text/html; charset=utf-8',
            'Set-Cookie': 'sid=secret-cookie; Path=/',
            'Cookie': 'sid=secret-cookie',
            'Authorization': 'Bearer secret-token',
          },
          setCookieHeaders: <String>['sid=secret-cookie; Path=/'],
        ),
      );
      final recorder = replay.RecordingSourceHttpClient(inner);

      await recorder.send(const SourceRequest(url: '$_base/book/1'));

      final entry = recorder.entries['$_base/book/1']!;
      expect(entry.statusCode, 200);
      expect(entry.body, _bookHtml);
      expect(entry.headers.keys.map((k) => k.toLowerCase()), <String>[
        'content-type',
      ]);
      final json = recorder.toFixtureJson();
      expect(json, isNot(contains('secret-cookie')));
      expect(json, isNot(contains('secret-token')));
      expect(json, isNot(contains('set-cookie')));
      expect(json, contains('_meta'));

      // 录制的 fixture 可被回放客户端原样读回。
      final replayed = replay.ReplaySourceHttpClient.fromJsonString(json);
      final response = await replayed.send(
        const SourceRequest(url: '$_base/book/1'),
      );
      expect(response.body, _bookHtml);
      expect(response.statusCode, 200);

      recorder.close();
      expect(inner.closed, isTrue);
    });

    test('writeFixture 落盘后可被 fromFile 读回', () async {
      final dir = Directory.systemTemp.createTempSync('replay_fixture_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}${Platform.pathSeparator}fixture.json';
      final inner = _StubHttpClient(
        const SourceResponse(
          url: '$_base/book/1',
          statusCode: 200,
          body: _bookHtml,
        ),
      );
      final recorder = replay.RecordingSourceHttpClient(inner);
      await recorder.send(const SourceRequest(url: '$_base/book/1'));
      await recorder.writeFixture(path);

      final loaded = await replay.ReplaySourceHttpClient.fromFile(path);
      expect(loaded.entryCount, 1);
      expect(loaded.fixturePath, path);
      expect(
        (await loaded.send(const SourceRequest(url: '$_base/book/1'))).body,
        _bookHtml,
      );
    });
  });

  group('回放驱动核心解析链路（合成 HTML）', () {
    test('explore → exploreBooks → search → bookInfo → toc → content 全部跑通', () async {
      final source = _syntheticSource();
      final http = _client();
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );

      final categories = await parser.parseExploreUrlAsync(source);
      expect(categories, hasLength(1));
      final category = categories.single;
      expect(category.title, '漫画');

      final exploreBooks = await parser.exploreBooks(source, category);
      expect(exploreBooks, hasLength(1));
      expect(exploreBooks.first.name, '示例书籍');
      expect(exploreBooks.first.bookUrl, '$_base/book/1');

      final results = await parser.search(source, '示例');
      expect(results, hasLength(1));
      expect(results.first.bookUrl, '$_base/book/1');
      expect(results.first.coverUrl, '$_base/cover/1.jpg');

      final info = await parser.bookInfo(source, results.first.bookUrl);
      expect(info.name, '示例书籍');
      expect(info.coverUrl, '$_base/cover/1.jpg');
      expect(info.tocUrl, '$_base/toc/1');

      final toc = await parser.toc(source, info.tocUrl);
      expect(toc.chapters, hasLength(1));
      expect(toc.chapters.first.title, '第1话');
      expect(toc.chapters.first.url, '$_base/chapter/1');

      final content = await parser.content(source, toc.chapters.first.url);
      final imageBlocks = content.blocks.where((b) => b.isImage).length;
      expect(imageBlocks, 2, reason: '合成漫画章节应解析出 2 个图片块');
      expect(content.blocks.map((b) => b.src).toList(), <String>[
        '$_base/img/1.jpg',
        '$_base/img/2.jpg',
      ]);

      // 全程只走 fixture，无未命中。
      expect(http.missedUrls, isEmpty);
      expect(http.requestedUrls, <String>[
        '$_base/list/1.html',
        '$_base/search/%E7%A4%BA%E4%BE%8B/1',
        '$_base/book/1',
        '$_base/toc/1',
        '$_base/chapter/1',
      ]);
    });

    test('runAcceptance(--replay) 走离线 fixture，不发起网络且无 ReplayMiss', () async {
      final dir = Directory.systemTemp.createTempSync('replay_acceptance_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final sourcePath = '${dir.path}${Platform.pathSeparator}source.json';
      await File(sourcePath).writeAsString(
        jsonEncode(<String, Object?>{
          'bookSourceUrl': _base,
          'bookSourceName': '回放合成源',
          'bookSourceType': 0,
          'exploreUrl': '[{"title":"漫画","url":"/list/{{page}}.html"}]',
          'searchUrl': '/search/{{key}}/{{page}}',
          'ruleExplore': <String, Object?>{
            'bookList': '.item',
            'name': '.name@text',
            'bookUrl': 'a@href',
          },
          'ruleSearch': <String, Object?>{
            'bookList': '.item',
            'name': '.name@text',
            'bookUrl': 'a@href',
            'coverUrl': 'img@src',
          },
          'ruleBookInfo': <String, Object?>{
            'init': '.info',
            'name': 'h1@text',
            'coverUrl': 'img@src',
            'tocUrl': 'a.toc@href',
          },
          'ruleToc': <String, Object?>{
            'chapterList': 'li.chapter',
            'chapterName': 'a@text',
            'chapterUrl': 'a@href',
          },
          'ruleContent': <String, Object?>{
            'content': '.cartoon@html',
            'imageStyle': 'FULL',
          },
        }),
      );
      final fixturePath = '${dir.path}${Platform.pathSeparator}fixture.json';
      await File(fixturePath).writeAsString(jsonEncode(_fixtureMap()));

      final summary = await harness.runAcceptance(
        harness.parseArgs(<String>[
          '--source',
          sourcePath,
          '--replay',
          fixturePath,
          // fixture 的搜索键是「示例」，与默认关键词「绿帽」不同。
          '--keyword',
          '示例',
          '--data-dir',
          '${dir.path}${Platform.pathSeparator}data',
          '--max-attempts',
          '1',
          '--timeout-ms',
          '5000',
        ]),
      );

      final values = summary['values'] as Map<String, Object?>;
      expect(values['mode'], 'replay');
      expect(values['replayFixture'], fixturePath);
      expect(values['replayEntryCount'], 5);
      expect(values['replayMissedUrls'], isNull, reason: '不应出现未命中 URL');
      expect(values['replayRequests'], 5);
      expect(values['exploreCategories'], 1);
      expect(values['exploreBooks'], 1);
      expect(values['searchResults'], 1);
      expect(values['bookInfoName'], '示例书籍');
      expect(values['tocChapters'], 1);
      expect(values['contentImageBlocks'], 2);

      // 合成 fixture 达不到真实站点阈值，因此 ok=false —— 但每一步都成功
      // 解析（无 error / 无 ReplayMiss），说明离线回放链路本身是通的。
      final steps = (summary['steps'] as List<Object?>)
          .cast<Map<String, Object?>>();
      for (final step in steps) {
        expect(
          step['error'],
          isNull,
          reason: '${step['step']} 不应出现解析/传输错误：${step['error']}',
        );
      }
      expect(summary['ok'], isFalse);
      final failures = (summary['failures'] as List<Object?>).cast<String>();
      expect(failures.every((f) => !f.contains('ReplayMiss')), isTrue);
    });

    test('--replay 指向缺失文件时明确报错（ok=false + failures 可读）', () async {
      final dir = Directory.systemTemp.createTempSync('replay_missing_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final sourcePath = '${dir.path}${Platform.pathSeparator}source.json';
      await File(sourcePath).writeAsString(
        jsonEncode(<String, Object?>{
          'bookSourceUrl': _base,
          'bookSourceName': '回放合成源',
        }),
      );

      final summary = await harness.runAcceptance(
        harness.parseArgs(<String>[
          '--source',
          sourcePath,
          '--replay',
          '${dir.path}${Platform.pathSeparator}missing.json',
        ]),
      );

      expect(summary['ok'], isFalse);
      final failures = (summary['failures'] as List<Object?>).cast<String>();
      expect(
        failures.any((f) => f.contains('读取回放 fixture 失败')),
        isTrue,
        reason: 'failures=$failures',
      );
    });
  });

  group('CLI 参数', () {
    test('--record / --replay 解析与互斥校验', () {
      final args = harness.parseArgs(<String>[
        '--source',
        '/tmp/source.json',
        '--record',
        '/tmp/fixture.json',
      ]);
      expect(args.recordPath, '/tmp/fixture.json');
      expect(args.replayPath, isNull);

      expect(
        () => harness.parseArgs(<String>[
          '--record',
          '/tmp/a.json',
          '--replay',
          '/tmp/b.json',
        ]),
        throwsFormatException,
      );
    });
  });
}

/// 固定返回一条响应的 fake 客户端（用于录制器测试）。
class _StubHttpClient implements SourceHttpClient {
  _StubHttpClient(this.response);

  final SourceResponse response;
  bool closed = false;

  @override
  Future<SourceResponse> send(SourceRequest request) async => response;

  @override
  void close() {
    closed = true;
  }
}
