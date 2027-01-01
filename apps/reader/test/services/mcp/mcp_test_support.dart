/// MCP 测试支撑：测试服务装配、规则集与 HTTP 测试客户端（仅本地回环，不发真实外网请求）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/core/persistence/file_book_source_repository.dart';
import 'package:legado_cross/core/persistence/file_cookie_store.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/services/agent/source_draft_service.dart';
import 'package:legado_cross/services/browser/browser_service.dart';

import '../../core/parser/parser_test_support.dart';

/// 与 [searchSource] 默认 ruleSearch 一致的搜索结果规则集。
Map<String, Object> mcpSearchRules() => <String, Object>{
  '.result': many(<String>['item-1', 'item-2']),
  'h3@text': one('示例书籍'),
  '.author@text': one('测试作者'),
  '.intro@text': one('简介'),
  '.kind@text': one('玄幻'),
  '.latest@text': one('第一章'),
  '.time@text': one('2024-01-01'),
  'h3@href': one('https://example.test/book/1'),
  'img@src': one('https://example.test/cover.jpg'),
  '.count@text': one('1000'),
};

/// 关键词 `abc` 的搜索地址（[searchSource] 默认模板 + checkerSearchKeyword=abc）。
const String mcpTestSearchUrl = 'https://example.test/search?q=abc&page=1';

/// 测试默认的校验配置：关键词 abc、单源超时 2s（避免测试长时间等待）。
const AppServicesConfig mcpTestServicesConfig = AppServicesConfig(
  checkerSearchKeyword: 'abc',
  checkerPerSourceTimeout: Duration(seconds: 2),
);

/// 构造测试服务：内存仓库 + fake HTTP 客户端 + fake 规则引擎。
AppServices buildMcpTestServices({
  List<BookSource> initialSources = const <BookSource>[],
  Map<String, Object>? routes,
  Map<String, Object>? rules,
  AppServicesConfig config = mcpTestServicesConfig,
  SourceHttpClient? innerHttpClient,
  CookieStore? cookieStore,
  BrowserService? browser,
}) {
  final services = createDefaultAppServices(
    config: config,
    initialSources: initialSources,
    innerHttpClient:
        innerHttpClient ??
        FakeSourceHttpClient(
          routes ?? <String, Object>{mcpTestSearchUrl: '<html></html>'},
        ),
    ruleEngine: FakeRuleEngine(keyedRules(rules ?? mcpSearchRules())),
    cookieStore: cookieStore,
  );
  if (browser == null) return services;
  // 与生产装配一致：经 withHostServices 复制并注入浏览器服务，保留自建 JS
  // 求值器的关闭句柄；调用方只持有并关闭返回的副本。
  return services.withHostServices(browser: browser);
}

/// 带草案服务的测试装配：临时目录 + FileBookSourceRepository + SourceDraftService。
class McpDraftTestHarness {
  McpDraftTestHarness._(
    this.directory,
    this.services,
    this.draftService,
    this.repository,
    this.draftsStore,
    this.sourcesStore,
  );

  final Directory directory;
  final AppServices services;
  final SourceDraftService draftService;
  final FileBookSourceRepository repository;
  final AtomicJsonStore draftsStore;
  final AtomicJsonStore sourcesStore;

  File get draftsFile =>
      File('${directory.path}${Platform.pathSeparator}drafts.v1.json');

  Future<void> dispose() async {
    try {
      await draftService.flush();
    } catch (_) {
      // 已关闭或注入失败场景忽略。
    }
    services.close();
    try {
      await draftsStore.close();
    } catch (_) {}
    try {
      await sourcesStore.close();
    } catch (_) {}
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

/// 构造带草案服务的测试装配（临时目录，用完须调用 [McpDraftTestHarness.dispose]）。
Future<McpDraftTestHarness> buildMcpDraftTestServices({
  List<BookSource> initialSources = const <BookSource>[],
  Map<String, Object>? routes,
  Map<String, Object>? rules,
  AppServicesConfig config = mcpTestServicesConfig,
  SourceHttpClient? innerHttpClient,
  CookieStore? cookieStore,
}) async {
  final directory = await Directory.systemTemp.createTemp('legado_mcp_draft_');
  final sep = Platform.pathSeparator;
  final sourcesStore = AtomicJsonStore(
    '${directory.path}${sep}sources.v1.json',
  );
  final draftsStore = AtomicJsonStore('${directory.path}${sep}drafts.v1.json');
  final repository = await FileBookSourceRepository.open(sourcesStore);
  for (final source in initialSources) {
    await repository.save(source);
  }
  final seeded = createDefaultAppServices(
    config: config,
    repository: repository,
    innerHttpClient:
        innerHttpClient ??
        FakeSourceHttpClient(
          routes ?? <String, Object>{mcpTestSearchUrl: '<html></html>'},
        ),
    ruleEngine: FakeRuleEngine(keyedRules(rules ?? mcpSearchRules())),
    cookieStore: cookieStore,
  );
  final draftService = await SourceDraftService.open(
    store: draftsStore,
    repository: repository,
    debugger: seeded.debugger,
    searchKeyword: config.checkerSearchKeyword,
  );
  final services = AppServices(
    repository: seeded.repository,
    validator: seeded.validator,
    ruleEngine: seeded.ruleEngine,
    cookieStore: seeded.cookieStore,
    httpLogStore: seeded.httpLogStore,
    httpClient: seeded.httpClient,
    parser: seeded.parser,
    debugger: seeded.debugger,
    checker: seeded.checker,
    draftService: draftService,
  );
  return McpDraftTestHarness._(
    directory,
    services,
    draftService,
    repository,
    draftsStore,
    sourcesStore,
  );
}

/// 可注入 flush 行为的 Cookie 存储：用于验证 set_cookie / clear_cookies 等待落盘与失败报错。
class FakePersistableCookieStore implements PersistableCookieStore {
  FakePersistableCookieStore({this.failFlush = false});

  final InMemoryCookieStore _delegate = InMemoryCookieStore();

  /// 为 true 时 [flush] 抛错。
  bool failFlush;

  int flushCount = 0;

  @override
  String? getCookieHeader(String url) => _delegate.getCookieHeader(url);

  @override
  void saveFromResponse(String url, List<String> setCookieHeaders) =>
      _delegate.saveFromResponse(url, setCookieHeaders);

  @override
  void clear(String url) => _delegate.clear(url);

  @override
  List<StoredCookie> snapshot() => _delegate.snapshot();

  @override
  Future<void> flush() async {
    flushCount += 1;
    if (failFlush) {
      throw const FileSystemException('注入 flush 失败');
    }
  }
}

/// 候选验证用规则集（搜索 → 详情 → 目录 → 正文全链路）。
Map<String, Object> mcpVerifyRules() => <String, Object>{
  '.result': many(<String>['item-1', 'item-2']),
  'h3@text': one('示例书籍'),
  '.author@text': one('作者甲'),
  'h3@href': one('/book/1'),
  'img@src': one('/cover.jpg'),
  '.item': many(<String>['item-1']),
  '.name@text': one('发现书籍'),
  '.link@href': one('/book/2'),
  '.info': one('detail-container'),
  'h1@text': one('详情书籍'),
  '#intro@text': one('这是一段简介'),
  'a.toc@href': one('/toc'),
  'li.chapter': many(<String>['c1', 'c2']),
  'a@text': one('第一章 起点'),
  'a@href': one('/chap/1'),
  '#content@html': one('这是正文内容。'),
};

/// 候选验证用的测试书源 URL。
const String mcpVerifyCandidateUrl = 'https://example.test';

/// 候选验证用 HTTP 路由（匹配 [mcpVerifyRules] 与 [mcpVerifyCandidate]）。
Map<String, Object> mcpVerifyRoutes() => <String, Object>{
  'https://example.test/search?q=abc&page=1':
      '<html><body>search</body></html>',
  'https://example.test/list/1.html': '<html><body>explore</body></html>',
  'https://example.test/book/1': '<html><body>detail</body></html>',
  'https://example.test/toc': '<html><body>toc</body></html>',
  'https://example.test/chap/1': '<html><body>chapter</body></html>',
};

/// 可完整通过候选验证的测试候选书源。
BookSource mcpVerifyCandidate() => BookSource.fromJson(<String, dynamic>{
  'bookSourceUrl': mcpVerifyCandidateUrl,
  'bookSourceName': '候选源',
  'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
  'ruleSearch': <String, dynamic>{
    'bookList': '.result',
    'name': 'h3@text',
    'author': '.author@text',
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

/// 带放行闸门的 fake HTTP 客户端：用于制造“调试进行中”状态。
class GatedSourceHttpClient implements SourceHttpClient {
  GatedSourceHttpClient(this.routes);

  final Map<String, Object> routes;
  final Completer<void> gate = Completer<void>();
  final List<SourceRequest> requests = <SourceRequest>[];
  bool closed = false;

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    requests.add(request);
    await gate.future;
    final entry = routes[request.url];
    if (entry == null) {
      return SourceResponse(
        url: request.url,
        statusCode: 404,
        body: 'not found',
      );
    }
    return SourceResponse(
      url: request.url,
      statusCode: 200,
      body: entry as String,
    );
  }

  @override
  void close() {
    closed = true;
  }
}

/// MCP 服务端集成测试响应。
class McpTestResponse {
  McpTestResponse(this.statusCode, this.headers, this.body);

  final int statusCode;
  final HttpHeaders headers;
  final String body;

  String? header(String name) => headers.value(name);

  Map<String, dynamic> get json =>
      Map<String, dynamic>.from(jsonDecode(body) as Map);
}

/// 极简 HTTP 客户端（dart:io HttpClient），只访问本地回环地址。
class McpTestHttpClient {
  McpTestHttpClient(this.port);

  final int port;
  final HttpClient _client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 10);

  /// 发送任意请求。
  Future<McpTestResponse> send(
    String method,
    String path, {
    Map<String, String> headers = const <String, String>{},
    List<MapEntry<String, String>> addedHeaders =
        const <MapEntry<String, String>>[],
    String? body,
  }) {
    return sendBytes(
      method,
      path,
      headers: headers,
      addedHeaders: addedHeaders,
      body: body == null ? null : utf8.encode(body),
    );
  }

  /// 发送任意字节请求体（用于非法 UTF-8 等场景）。
  Future<McpTestResponse> sendBytes(
    String method,
    String path, {
    Map<String, String> headers = const <String, String>{},
    List<MapEntry<String, String>> addedHeaders =
        const <MapEntry<String, String>>[],
    List<int>? body,
  }) async {
    final request = await _client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    request.followRedirects = false;
    final hasContentType = headers.keys.any(
      (key) => key.toLowerCase() == 'content-type',
    );
    headers.forEach(request.headers.set);
    for (final header in addedHeaders) {
      request.headers.add(header.key, header.value);
    }
    if (body != null) {
      if (!hasContentType) request.headers.contentType = ContentType.json;
      request.contentLength = body.length;
      request.add(body);
    }
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    return McpTestResponse(response.statusCode, response.headers, text);
  }

  /// 发送 JSON-RPC 消息（POST `/mcp`）。
  Future<McpTestResponse> postRpc(
    Object? message, {
    String? token,
    String? sessionId,
    Map<String, String> extraHeaders = const <String, String>{},
    List<MapEntry<String, String>> addedHeaders =
        const <MapEntry<String, String>>[],
  }) {
    return send(
      'POST',
      '/mcp',
      headers: <String, String>{
        'content-type': 'application/json',
        'X-Legado-Token': ?token,
        'Mcp-Session-Id': ?sessionId,
        ...extraHeaders,
      },
      addedHeaders: addedHeaders,
      body: jsonEncode(message),
    );
  }

  /// 发送原始请求体（用于解析错误测试）。
  Future<McpTestResponse> postRaw(
    String body, {
    String? token,
    String? sessionId,
    Map<String, String> headers = const <String, String>{},
  }) {
    return send(
      'POST',
      '/mcp',
      headers: <String, String>{
        'content-type': 'application/json',
        'X-Legado-Token': ?token,
        'Mcp-Session-Id': ?sessionId,
        ...headers,
      },
      body: body,
    );
  }

  void close() => _client.close(force: true);
}
