import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';

import '../../core/parser/parser_test_support.dart';
import 'debug_ws_test_support.dart';

/// 未配置 searchUrl 的书源：搜索时解析器抛 ruleMissing，被会话跳过。
BookSource brokenSource() => BookSource.fromJson(<String, dynamic>{
  'bookSourceUrl': 'https://example.test/broken',
  'bookSourceName': '坏源',
  'enabled': true,
});

/// 首个请求永久挂起、其余请求转发的 HTTP 客户端（模拟单书源超时）。
class _HangingFirstHttpClient implements SourceHttpClient {
  _HangingFirstHttpClient(this.inner);

  final FakeSourceHttpClient inner;
  int _calls = 0;

  @override
  Future<SourceResponse> send(SourceRequest request) {
    if (_calls++ == 0) return Completer<SourceResponse>().future;
    return inner.send(request);
  }

  @override
  void close() => inner.close();
}

/// 记录并发峰值的 HTTP 客户端。
class _ConcurrencyTrackingHttpClient implements SourceHttpClient {
  _ConcurrencyTrackingHttpClient(this.inner, this.delay);

  final FakeSourceHttpClient inner;
  final Duration delay;
  int _inFlight = 0;
  int maxInFlight = 0;

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    _inFlight++;
    if (_inFlight > maxInFlight) maxInFlight = _inFlight;
    try {
      await Future<void>.delayed(delay);
      return await inner.send(request);
    } finally {
      _inFlight--;
    }
  }

  @override
  void close() => inner.close();
}

/// 读取全部书源即抛异常的仓库（模拟外层异常）。
class _ThrowingGetAllRepository implements BookSourceRepository {
  @override
  Future<List<BookSource>> getAll() async => throw StateError('boom-secret');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 按列表原样返回全部书源的仓库（保留同址异名条目，不被地址去重折叠）。
class _StaticSourcesRepository implements BookSourceRepository {
  _StaticSourcesRepository(this._sources);

  final List<BookSource> _sources;

  @override
  Future<List<BookSource>> getAll() async => _sources;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('/searchBook', () {
    test('返回 SearchBook 数组 JSON 并 close 1000 Search finish；禁用/坏源被跳过', () async {
      final http = FakeSourceHttpClient(wsTestRoutes());
      final services = buildWsTestServices(
        httpClient: http,
        sources: <BookSource>[
          wsTestSource(),
          wsTestSource(url: wsTestSourceUrlB, name: '备用源'),
          wsTestSource(
            url: 'https://example.test/disabled',
            name: '禁用源',
            enabled: false,
          ),
          brokenSource(),
        ],
      );
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(
        server.port!,
        path: WsRoutes.searchBook,
      );
      client.sendJson(<String, Object?>{'key': 'abc'});
      await client.waitClosed();

      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, 'Search finish');
      expect(client.messages, hasLength(1));

      final decoded = (jsonDecode(client.messages.single) as List<dynamic>)
          .cast<Map<String, dynamic>>();
      // 2 个启用且可搜索的书源 × 每源 2 本。
      expect(decoded, hasLength(4));
      final first = decoded.first;
      expect(first.keys.toSet(), <String>{
        'name',
        'author',
        'bookUrl',
        'intro',
        'kind',
        'lastChapter',
        'updateTime',
        'coverUrl',
        'wordCount',
        'origin',
        'originName',
      });
      expect(first['name'], '示例书籍');
      expect(first['author'], '作者甲');
      expect(first['bookUrl'], 'https://example.test/book/1');
      expect(first['coverUrl'], 'https://example.test/cover.jpg');
      expect(first['origin'], wsTestSourceUrl);
      expect(first['originName'], '综合源');
      final second = decoded[2];
      expect(second['origin'], wsTestSourceUrlB);
      expect(second['originName'], '备用源');

      // 禁用源与坏源均未发起请求。
      expect(http.requests, hasLength(2));
      for (final request in http.requests) {
        expect(request.url, 'https://example.test/search?q=abc&page=1');
      }
    });

    test('同址异名书源：对外 origin 输出真实书源地址，不泄露内部键并保留 originName', () async {
      final sourceA = wsTestSource(name: '同址源A');
      final variantKey = BookSource.variantKey(sourceA.bookSourceUrl, '同址源B');
      final sourceB = sourceA.copyWith(
        sourceKey: variantKey,
        bookSourceName: '同址源B',
      );
      final services = buildWsTestServices(
        repository: _StaticSourcesRepository(<BookSource>[sourceA, sourceB]),
      );
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(
        server.port!,
        path: WsRoutes.searchBook,
      );
      client.sendJson(<String, Object?>{'key': 'abc'});
      await client.waitClosed();

      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, 'Search finish');
      final decoded = (jsonDecode(client.messages.single) as List<dynamic>)
          .cast<Map<String, dynamic>>();
      // 2 个同址书源 × 每源 2 本。
      expect(decoded, hasLength(4));
      expect(decoded.map((b) => b['origin']).toSet(), <Object?>{
        wsTestSourceUrl,
      });
      expect(decoded.map((b) => b['originName']).toSet(), <Object?>{
        '同址源A',
        '同址源B',
      });
      expect(client.messages.single, isNot(contains(variantKey)));
    });

    test('全部书源失败：返回空数组并 close 1000 Search finish', () async {
      final services = buildWsTestServices(
        sources: <BookSource>[brokenSource()],
      );
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(
        server.port!,
        path: WsRoutes.searchBook,
      );
      client.sendJson(<String, Object?>{'key': 'abc'});
      await client.waitClosed();

      expect(client.messages, <String>['[]']);
      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, 'Search finish');
    });

    test('缺少 key：提示后以 1000 Search finish 结束', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      for (final payload in <Map<String, Object?>>[
        <String, Object?>{},
        <String, Object?>{'key': '  '},
        <String, Object?>{'key': null},
      ]) {
        final client = await openWsClient(
          server.port!,
          path: WsRoutes.searchBook,
        );
        client.sendJson(payload);
        await client.waitClosed();
        expect(client.messages, <String>['The input content cannot be empty']);
        expect(client.closeCode, WebSocketStatus.normalClosure);
        expect(client.closeReason, 'Search finish');
      }
    });

    test('首消息非 JSON：1008 认证数据格式错误', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(
        server.port!,
        path: WsRoutes.searchBook,
      );
      client.sendText('not-json');
      await client.waitClosed();
      expect(client.messages, isEmpty);
      expect(client.closeCode, WebSocketStatus.policyViolation);
      expect(client.closeReason, '认证数据格式错误');
    });

    test('首消息超时：1008 认证超时', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(
        services,
        authTimeout: const Duration(milliseconds: 200),
      );

      final client = await openWsClient(
        server.port!,
        path: WsRoutes.searchBook,
      );
      await client.waitClosed(const Duration(seconds: 3));
      expect(client.messages, isEmpty);
      expect(client.closeCode, WebSocketStatus.policyViolation);
      expect(client.closeReason, '认证超时');
    });

    test('单书源超时/失败不中断整体：其他书源结果照常返回', () async {
      final http = _HangingFirstHttpClient(
        FakeSourceHttpClient(wsTestRoutes()),
      );
      final services = buildWsTestServices(
        httpClient: http,
        sources: <BookSource>[
          wsTestSource(),
          wsTestSource(url: wsTestSourceUrlB, name: '备用源'),
        ],
      );
      addTearDown(services.close);
      final server = await startTestServer(
        services,
        searchSourceTimeout: const Duration(milliseconds: 200),
      );

      final client = await openWsClient(
        server.port!,
        path: WsRoutes.searchBook,
      );
      client.sendJson(<String, Object?>{'key': 'abc'});
      await client.waitClosed();

      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, 'Search finish');
      final decoded = (jsonDecode(client.messages.single) as List<dynamic>)
          .cast<Map<String, dynamic>>();
      // 首个书源超时被跳过，仅保留第二个书源的 2 条结果。
      expect(decoded, hasLength(2));
      expect(decoded.every((b) => b['origin'] == wsTestSourceUrlB), isTrue);
    });

    test('多书源搜索并发受限（不超过 searchConcurrency）', () async {
      final http = _ConcurrencyTrackingHttpClient(
        FakeSourceHttpClient(wsTestRoutes()),
        const Duration(milliseconds: 30),
      );
      final services = buildWsTestServices(
        httpClient: http,
        sources: <BookSource>[
          for (var i = 0; i < 6; i++)
            wsTestSource(url: 'https://example.test/source/$i', name: '源$i'),
        ],
      );
      addTearDown(services.close);
      final server = await startTestServer(services, searchConcurrency: 2);

      final client = await openWsClient(
        server.port!,
        path: WsRoutes.searchBook,
      );
      client.sendJson(<String, Object?>{'key': 'abc'});
      await client.waitClosed();

      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, 'Search finish');
      final decoded = jsonDecode(client.messages.single) as List<dynamic>;
      expect(decoded, hasLength(12));
      expect(http.maxInFlight, lessThanOrEqualTo(2));
      expect(http.maxInFlight, 2);
    });

    test('外层异常（仓库读取失败）：以 1011 非正常关闭，不泄露细节', () async {
      final services = buildWsTestServices(
        repository: _ThrowingGetAllRepository(),
      );
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(
        server.port!,
        path: WsRoutes.searchBook,
      );
      client.sendJson(<String, Object?>{'key': 'abc'});
      await client.waitClosed();

      expect(client.messages, isEmpty);
      expect(client.closeCode, WebSocketStatus.internalServerError);
      expect(client.closeReason, '搜索失败');
      expect(client.closeReason, isNot(contains('boom')));
    });
  });

  group('/rssSourceDebug', () {
    test('缺少 tag：提示后以 1000 调试结束', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(
        server.port!,
        path: WsRoutes.rssSourceDebug,
      );
      client.sendJson(<String, Object?>{'key': 'abc'});
      await client.waitClosed();
      expect(client.messages, <String>['The input content cannot be empty']);
      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, '调试结束');
    });

    test('带 tag：核心层暂无订阅源仓库，返回订阅源不存在并以 1000 调试结束', () async {
      final services = buildWsTestServices();
      addTearDown(services.close);
      final server = await startTestServer(services);

      final client = await openWsClient(
        server.port!,
        path: WsRoutes.rssSourceDebug,
      );
      client.sendJson(<String, Object?>{
        'key': 'abc',
        'tag': 'https://example.test/rss',
      });
      await client.waitClosed();
      expect(client.messages, <String>['订阅源不存在']);
      expect(client.closeCode, WebSocketStatus.normalClosure);
      expect(client.closeReason, '调试结束');
    });
  });
}
