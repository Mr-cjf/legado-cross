/// 调试 WebSocket 测试支撑：内存仓库 + stub HTTP + 临时端口服务端 + WS 客户端。
///
/// 全部 HTTP 请求均由 [FakeSourceHttpClient] 应答，不访问真实外网。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';

import '../../core/parser/parser_test_support.dart';

/// 测试用书源地址（与 [testSourceUrl] 一致）。
const String wsTestSourceUrl = testSourceUrl;

/// 备用书源地址（重连 / 多书源搜索场景）。
const String wsTestSourceUrlB = 'https://example.test/source/beta';

/// 测试访问令牌。
const String wsTestToken = 'test-token';

/// 测试书源：覆盖搜索 / 发现 / 详情 / 目录 / 正文规则。
BookSource wsTestSource({
  String url = wsTestSourceUrl,
  String name = '综合源',
  bool enabled = true,
}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': url,
    'bookSourceName': name,
    'enabled': enabled,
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

RuleHandler wsTestRules() => keyedRules(<String, Object>{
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
});

Map<String, Object> wsTestRoutes() => <String, Object>{
  'https://example.test/search?q=abc&page=1':
      '<html><body>search</body></html>',
  'https://example.test/list/1.html': '<html><body>explore</body></html>',
  'https://example.test/book/1': '<html><body>detail</body></html>',
  'https://example.test/toc': '<html><body>toc</body></html>',
  'https://example.test/chap/1': '<html><body>chapter</body></html>',
};

/// 可手动放行的 HTTP 客户端，用于占用 / 超时 / 断线测试。
class GatedHttpClient implements SourceHttpClient {
  GatedHttpClient(this.inner);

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

/// 使用内存仓库 + stub HTTP + fake 规则引擎装配应用服务。
AppServices buildWsTestServices({
  SourceHttpClient? httpClient,
  Duration debugTimeout = const Duration(seconds: 5),
  Iterable<BookSource>? sources,
  BookSourceRepository? repository,
}) {
  final client = httpClient ?? FakeSourceHttpClient(wsTestRoutes());
  return createDefaultAppServices(
    config: AppServicesConfig(debugTimeout: debugTimeout, httpLogCapacity: 20),
    initialSources: sources ?? <BookSource>[wsTestSource()],
    innerHttpClient: client,
    ruleEngine: FakeRuleEngine(wsTestRules()),
    repository: repository,
  );
}

/// 以临时端口（port=0）启动服务，测试结束自动停止。
Future<DebugWsServer> startTestServer(
  AppServices services, {
  String? accessToken = wsTestToken,
  bool tokenRequired = true,
  Duration authTimeout = const Duration(seconds: 5),
  Duration heartbeatInterval = const Duration(seconds: 30),
  List<String> extraAllowedHosts = const <String>[],
  int maxMessageBytes = 65536,
  int maxConnections = 16,
  int searchConcurrency = 4,
  Duration searchSourceTimeout = const Duration(seconds: 20),
}) async {
  final server = DebugWsServer(
    services: services,
    config: DebugWsConfig(
      port: 0,
      accessToken: accessToken,
      tokenRequired: tokenRequired,
      authTimeout: authTimeout,
      heartbeatInterval: heartbeatInterval,
      extraAllowedHosts: extraAllowedHosts,
      maxMessageBytes: maxMessageBytes,
      maxConnections: maxConnections,
      searchConcurrency: searchConcurrency,
      searchSourceTimeout: searchSourceTimeout,
    ),
  );
  await server.start();
  addTearDown(server.stop);
  return server;
}

/// 连接调试 WebSocket；默认携带合法的 `legado, legado.token.<token>` 协议头。
Future<WebSocket> connectWs(
  int port, {
  String path = WsRoutes.bookSourceDebug,
  String token = wsTestToken,
  bool tokenRequired = true,
  List<String>? protocols,
}) {
  final uri = Uri.parse('ws://127.0.0.1:$port$path');
  return WebSocket.connect(
    uri.toString(),
    protocols:
        protocols ??
        (tokenRequired
            ? <String>[wsLegadoProtocol, buildWsTokenProtocol(token)!]
            : const <String>[wsLegadoProtocol]),
  );
}

/// 连接并附加消息收集器。
Future<WsClient> openWsClient(
  int port, {
  String path = WsRoutes.bookSourceDebug,
  String token = wsTestToken,
  bool tokenRequired = true,
  List<String>? protocols,
}) async {
  final socket = await connectWs(
    port,
    path: path,
    token: token,
    tokenRequired: tokenRequired,
    protocols: protocols,
  );
  return WsClient.attach(socket);
}

/// 收集文本消息并等待关闭的测试客户端。
class WsClient {
  WsClient._(this.socket) {
    socket.listen(
      (dynamic data) {
        messages.add(data is String ? data : '<binary>');
      },
      onDone: _markClosed,
      onError: (Object _) => _markClosed(),
      cancelOnError: false,
    );
  }

  static WsClient attach(WebSocket socket) => WsClient._(socket);

  final WebSocket socket;
  final List<String> messages = <String>[];
  final Completer<void> _closed = Completer<void>();

  Future<void> get closed => _closed.future;

  int? get closeCode => socket.closeCode;
  String? get closeReason => socket.closeReason;

  void _markClosed() {
    if (!_closed.isCompleted) _closed.complete();
  }

  void sendText(String text) => socket.add(text);

  void sendJson(Map<String, Object?> value) => socket.add(jsonEncode(value));

  Future<void> waitClosed([
    Duration timeout = const Duration(seconds: 5),
  ]) async {
    await _closed.future.timeout(
      timeout,
      onTimeout: () => fail('等待 WebSocket 关闭超时（${timeout.inMilliseconds}ms）'),
    );
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> close() => socket.close();
}

/// 轮询等待条件成立；超时则测试失败。
Future<void> waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  String reason = '条件',
}) async {
  final stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed > timeout) {
      fail('等待$reason超时（${timeout.inMilliseconds}ms）');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// 发送原始 HTTP 请求（用于检查握手拒绝的状态码、响应头与正文）。
Future<({int statusCode, String body, HttpHeaders headers})> rawHttpRequest(
  int port, {
  String method = 'GET',
  String path = '/',
  Map<String, String> headers = const <String, String>{},
  List<MapEntry<String, String>> addedHeaders =
      const <MapEntry<String, String>>[],
}) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    for (final header in addedHeaders) {
      request.headers.add(header.key, header.value);
    }
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return (
      statusCode: response.statusCode,
      body: text,
      headers: response.headers,
    );
  } finally {
    client.close(force: true);
  }
}

/// 构造带 WebSocket 升级头的请求头（用于原始 HTTP 握手校验测试）。
Map<String, String> wsUpgradeHeaders({String? protocols}) =>
    <String, String>{
      'connection': 'Upgrade',
      'upgrade': 'websocket',
      'sec-websocket-version': '13',
      'sec-websocket-key': 'dGhlIHNhbXBsZSBub25jZQ==',
      'sec-websocket-protocol': ?protocols,
    };
