import '../../services/agent/source_draft_service.dart';
import '../contracts/book_source_repository.dart';
import '../contracts/book_source_validator.dart';
import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import '../engine/dart_io_source_http_client.dart';
import '../engine/default_rule_engine.dart';
import '../engine/in_memory_cookie_store.dart';
import '../engine/in_memory_js_host_cache.dart';
import '../engine/js_evaluator.dart';
import '../engine/js_interpreter_evaluator.dart';
import '../engine/source_rate_limiter.dart';
import '../impl/default_book_source_validator.dart';
import '../impl/in_memory_book_source_repository.dart';
import '../models/book_source.dart';
import '../parser/parser.dart';
import 'http_log_store.dart';
import 'logging_source_http_client.dart';
import 'source_checker.dart';
import 'source_debugger.dart';

/// 应用服务装配配置。
class AppServicesConfig {
  const AppServicesConfig({
    this.httpLogCapacity = 200,
    this.httpLogRecording = true,
    this.maxPages = 20,
    this.debugTimeout = const Duration(seconds: 120),
    this.checkerMaxUrls = 50,
    this.checkerSearchKeyword = '我的',
    this.checkerPerSourceTimeout = const Duration(seconds: 20),
  });

  /// HTTP 日志容量上限。
  final int httpLogCapacity;

  /// HTTP 日志记录开关初始值。
  final bool httpLogRecording;

  /// 目录 / 正文分页最大页数。
  final int maxPages;

  /// 调试默认超时。
  final Duration debugTimeout;

  /// 单次书源校验最大地址数。
  final int checkerMaxUrls;

  /// 书源校验搜索关键词。
  final String checkerSearchKeyword;

  /// 单书源校验超时。
  final Duration checkerPerSourceTimeout;
}

/// 公共应用服务聚合器（供 MCP Server、调试 WS Server、阅读器共用）。
class AppServices {
  const AppServices({
    required this.repository,
    required this.validator,
    required this.ruleEngine,
    required this.cookieStore,
    required this.httpLogStore,
    required this.httpClient,
    required this.parser,
    required this.debugger,
    required this.checker,
    this.draftService,
    this.staticExternalSources = false,
  });

  final BookSourceRepository repository;
  final BookSourceValidator validator;
  final RuleEngine ruleEngine;
  final CookieStore cookieStore;
  final HttpLogStore httpLogStore;

  /// 带日志装饰的 HTTP 客户端（[LoggingSourceHttpClient]）。
  final SourceHttpClient httpClient;
  final SourceParser parser;
  final SourceDebugger debugger;
  final SourceChecker checker;

  /// 书源草案服务；由需要持久化草案的宿主（如 `AppRuntime`）注入。
  final SourceDraftService? draftService;

  /// 是否对保留域名 `.invalid` 的静态外部源启用静态外部源语义。
  ///
  /// 默认关闭，保持普通存储与测试使用的 fake 服务原行为；真实客户端
  /// `AppRuntime.create` 显式传入 `true`。
  final bool staticExternalSources;

  /// 释放底层 HTTP 资源。
  void close() => httpClient.close();
}

/// 创建默认装配的应用服务。
///
/// - 未注入 [innerHttpClient] 时使用 [DartIoSourceHttpClient]（绑定 [cookieStore]）；
/// - 未注入 [httpLogStore] 时按 [config] 创建内存日志存储；
/// - 未注入 [repository] 时创建内存仓库并载入 [initialSources]。
AppServices createDefaultAppServices({
  AppServicesConfig config = const AppServicesConfig(),
  Iterable<BookSource> initialSources = const <BookSource>[],
  SourceHttpClient? innerHttpClient,
  BookSourceRepository? repository,
  BookSourceValidator? validator,
  RuleEngine? ruleEngine,
  JsEvaluator? jsEvaluator,
  CookieStore? cookieStore,
  HttpLogStore? httpLogStore,
  bool staticExternalSources = false,
}) {
  final effectiveCookieStore = cookieStore ?? InMemoryCookieStore();
  final effectiveLogStore =
      httpLogStore ??
      HttpLogStore(
        maxEntries: config.httpLogCapacity,
        recording: config.httpLogRecording,
      );
  final inner =
      innerHttpClient ??
      DartIoSourceHttpClient(cookieStore: effectiveCookieStore);
  final httpClient = LoggingSourceHttpClient(
    inner: inner,
    logStore: effectiveLogStore,
  );
  // 默认 JS 求值器与 HTTP 客户端共享同一个 CookieStore，供书源 `@js` 里的
  // `cookie.*` 桥读写同一份 Cookie。
  //
  // 同一个求值器实例同时注入 [DefaultRuleEngine] 与 [SourceParser]，因此一次
  // 装配内的规则 JS 与 header/bodyJs 脚本共享同一份 `cache.*`（`jsHostCache`）
  // 与同一个 CookieStore；`cache.*` 按内部 `sourceKey` 分区隔离，不跨书源串数据。
  // 注入自定义 [jsEvaluator] 时由其自行决定缓存与 Cookie 存储，这里不覆盖。
  final effectiveJsHostCache = InMemoryJsHostCache();
  final effectiveJsEvaluator =
      jsEvaluator ??
      JsInterpreterEvaluator(
        cookieStore: effectiveCookieStore,
        jsHostCache: effectiveJsHostCache,
      );
  final effectiveRuleEngine =
      ruleEngine ?? DefaultRuleEngine(jsEvaluator: effectiveJsEvaluator);
  final effectiveValidator = validator ?? const DefaultBookSourceValidator();
  final rateLimiter = SourceRateLimiter();
  final parser = SourceParser(
    ruleEngine: effectiveRuleEngine,
    httpClient: httpClient,
    rateLimiter: rateLimiter,
    jsEvaluator: effectiveJsEvaluator,
    maxPages: config.maxPages,
  );
  final effectiveRepository =
      repository ??
      InMemoryBookSourceRepository(
        validator: effectiveValidator,
        initialSources: initialSources,
      );
  final debugger = SourceDebugger(
    repository: effectiveRepository,
    parser: parser,
    defaultTimeout: config.debugTimeout,
  );
  final checker = SourceChecker(
    repository: effectiveRepository,
    parser: parser,
    maxUrls: config.checkerMaxUrls,
    searchKeyword: config.checkerSearchKeyword,
    perSourceTimeout: config.checkerPerSourceTimeout,
  );
  return AppServices(
    repository: effectiveRepository,
    validator: effectiveValidator,
    ruleEngine: effectiveRuleEngine,
    cookieStore: effectiveCookieStore,
    httpLogStore: effectiveLogStore,
    httpClient: httpClient,
    parser: parser,
    debugger: debugger,
    checker: checker,
    staticExternalSources: staticExternalSources,
  );
}
