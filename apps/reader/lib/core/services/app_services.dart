import 'dart:io';

import '../../services/agent/source_draft_service.dart';
import '../../services/browser/browser_service.dart';
import '../contracts/book_source_repository.dart';
import '../contracts/book_source_validator.dart';
import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import '../contracts/source_web_view.dart';
import '../engine/dart_io_source_http_client.dart';
import '../engine/default_rule_engine.dart';
import '../engine/in_memory_cookie_store.dart';
import '../engine/in_memory_js_host_cache.dart';
import '../engine/isolate_js_evaluator.dart';
import '../engine/js_book_variable_store.dart';
import '../engine/js_disk_cache.dart';
import '../engine/js_evaluator.dart';
import '../engine/js_execution_evaluator.dart';
import '../engine/js_font_bridge.dart';
import '../engine/js_interpreter_evaluator.dart';
import '../engine/js_refresh_bridge.dart';
import '../engine/js_rule_variables.dart';
import '../engine/js_source_login_store.dart';
import '../engine/js_source_variable_store.dart';
import '../engine/source_rate_limiter.dart';
import '../engine/system_proxy_provider.dart';
import '../impl/default_book_source_validator.dart';
import '../impl/in_memory_book_source_repository.dart';
import '../logging/app_logger.dart';
import '../models/book_source.dart';
import '../parser/parser.dart';
import 'discover_catalog_cache.dart';
import 'http_log_store.dart';
import 'logging_source_http_client.dart';
import 'source_checker.dart';
import 'source_debugger.dart';
import 'source_diagnostic_store.dart';
import 'source_issue_queue.dart';

/// 默认 JS 求值器的执行位置。
enum JsEvaluationMode {
  /// 在宿主 isolate 内用纯 Dart 解释器求值（测试与工具的默认）。
  inProcess,

  /// 在独立 worker isolate 内求值，超时/取消可强制终止 worker（生产入口启用）。
  worker,
}

/// `java.getReadBookConfig(Map)` 的默认只读投影（与 `ReaderSettings` 的默认
/// 样式一致）。
///
/// core 层不依赖 features 设置层，因此默认值在此显式给出；设置层接入后应经
/// [createDefaultAppServices] 的 `readBookConfig` 传入真实投影（只含公开样式
/// 字段，不含凭据、令牌或存储路径）。
const Map<String, Object?> defaultJsReadBookConfig = <String, Object?>{
  'fontSize': 18.0,
  'lineHeight': 1.6,
  'paragraphSpacing': 0.5,
  'firstLineIndent': true,
  'align': 'justify',
  'fontFamily': 'serif',
  'pageMode': 'auto',
  'marginLevel': 1,
  'themeId': 'paper',
  'contentMaxWidth': 720.0,
  'indentPrefix': '\u3000\u3000',
};

/// `java.getThemeConfig(Map)` 的默认只读投影（与 `ReaderThemes.paper` 纸白
/// 主题一致；颜色为 `#RRGGBB` 文本，不含任何凭据或存储路径）。
const Map<String, Object?> defaultJsThemeConfig = <String, Object?>{
  'id': 'paper',
  'label': '纸白',
  'isDark': false,
  'background': '#F6F1E6',
  'surface': '#FCF8EF',
  'text': '#2C2721',
  'secondaryText': '#8A8071',
  'accent': '#9C4A2F',
  'onAccent': '#FFF7EC',
  'divider': '#E3DBC9',
  'swatch': '#F6F1E6',
};

/// `java.getThemeMode()` 的默认返回值（0，与 `JsReadConfigBridge` 的默认口径
/// 一致）。
const Object defaultJsThemeMode = 0;

/// 应用服务装配配置。
class AppServicesConfig {
  const AppServicesConfig({
    this.httpLogCapacity = 200,
    this.httpLogRecording = true,
    this.maxPages = 20,
    this.debugTimeout = const Duration(seconds: 120),
    this.checkerMaxUrls = 50,
    this.checkerSearchKeyword = '',
    this.checkerPerSourceTimeout = const Duration(seconds: 20),
    this.jsEvaluationMode = JsEvaluationMode.inProcess,
    this.logger = NoopLogger.instance,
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

  /// 书源校验搜索关键词（空串表示装配时从校验词表随机取词）。
  final String checkerSearchKeyword;

  /// 单书源校验超时。
  final Duration checkerPerSourceTimeout;

  /// 默认 JS 求值器的执行位置。
  ///
  /// 默认 [JsEvaluationMode.inProcess]，保证测试与 FakeAsync 不被 worker
  /// isolate 干扰；生产启动路径（`main.dart`）显式传 [JsEvaluationMode.worker]。
  final JsEvaluationMode jsEvaluationMode;

  /// 统一日志记录器（结构化事件入口）；默认 [NoopLogger.instance]，不记录事件。
  ///
  /// 生命周期归装配入口所有，本配置只负责透传，不关闭该记录器。
  final AppLogger logger;
}

/// 公共应用服务聚合器（供 MCP Server、调试 WS Server、阅读器共用）。
///
/// 资源所有权：注入到 [parser] 的 [SourceWebView] 实例归本服务所有，由
/// [close] 统一释放；调用方交出后不得再持有或重复关闭。
class AppServices {
  AppServices({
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
    this.ruleVariables,
    this.loginStore,
    this.staticExternalSources = false,
    this.discoverCatalogCache,
    this.browser,
    this.logger = NoopLogger.instance,
    SourceDiagnosticStore? diagnosticStore,
    SourceIssueQueue? sourceIssueQueue,
  }) : diagnosticStore =
           diagnosticStore ?? SourceDiagnosticStore(logger: logger),
       sourceIssueQueue = sourceIssueQueue ?? SourceIssueQueue();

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

  /// 默认 JS 求值器使用的 `rule.*` 规则变量存储（仅默认求值器路径创建）。
  ///
  /// 由本服务托管生命周期，[close] 时随其他资源一起关闭；传入自定义
  /// `jsEvaluator` 时为 null，不影响其自身的变量存储。
  final JsRuleVariables? ruleVariables;

  /// 书源登录态存储（与默认 JS 求值器共用同一实例）。
  ///
  /// 供界面层读取登录态以便在书源登录后刷新展示；未注入时为 null。
  final JsSourceLoginStore? loginStore;

  /// 是否对保留域名 `.invalid` 的静态外部源启用静态外部源语义。
  ///
  /// 默认关闭，保持普通存储与测试使用的 fake 服务原行为；真实客户端
  /// `AppRuntime.create` 显式传入 `true`。
  final bool staticExternalSources;

  /// 发现目录（exploreUrl 解析结果）持久化缓存；未注入时不缓存。
  final DiscoverCatalogCache? discoverCatalogCache;

  /// 浏览器工具服务（Phase 0）；由宿主（如 `AppRuntime`）注入，未注入时为 null。
  ///
  /// 页面控制器由 UI 层在浏览器页创建后通过 [BrowserService.attachController]
  /// 接入；本服务在 [close] 中释放它。
  final BrowserService? browser;

  /// 书源使用期诊断存储（内存环形，按源限量）。
  ///
  /// 未显式注入时使用新的 [SourceDiagnosticStore]；[withHostServices] 复制时
  /// 透传同一实例。仅内存结构，[close] 无需释放。
  final SourceDiagnosticStore diagnosticStore;

  /// 书源问题待办队列（M2，内存，用户主动提交、DSH 认领）。
  ///
  /// 未显式注入时使用新的 [SourceIssueQueue]；[withHostServices] 复制时
  /// 透传同一实例；[createDefaultAppServices] 支持注入。仅内存结构，
  /// [close] 无需释放。
  final SourceIssueQueue sourceIssueQueue;

  /// 统一日志记录器（结构化事件入口）。
  ///
  /// 默认 [NoopLogger.instance]；由装配入口注入，[withHostServices] 原样保留
  /// 同一实例。生命周期归装配入口并独占关闭权，[close] 不关闭该记录器，避免
  /// 与入口重复关闭。
  final AppLogger logger;

  /// 所拥有的书源 WebView 实例（与 [parser] 共享同一实例，由 [close] 释放）。
  SourceWebView? get webView => parser.webView;

  // 仅默认装配登记自建求值器；外部注入的求值器仍由调用方管理。
  void Function()? _closeOwnedJsEvaluator;
  bool _closed = false;

  /// 先停止自建 JS 求值器，再释放浏览器服务、WebView、规则变量与底层 HTTP 资源。
  ///
  /// 幂等：重复调用不会重复关闭求值器及其余资源。
  /// 即使 JS 或 WebView 关闭抛错，仍会继续释放其余资源。
  void close() {
    if (_closed) return;
    _closed = true;
    try {
      _closeOwnedJsEvaluator?.call();
    } finally {
      try {
        browser?.dispose();
      } finally {
        try {
          webView?.close();
        } finally {
          try {
            ruleVariables?.close();
          } finally {
            httpClient.close();
          }
        }
      }
    }
  }

  /// 以当前装配为模板，复制出承载宿主专属服务的副本。
  ///
  /// 宿主（如 `AppRuntime`）在默认装配之后需追加自有的 [SourceDraftService]
  /// 与 [DiscoverCatalogCache]；这些字段为 final，不能事后写入，故返回新实例。
  /// 副本与原实例共享全部底层资源（parser / httpClient / 规则变量与自建 JS
  /// 求值器），默认装配登记的求值器关闭句柄也随副本继承，因此副本的 [close]
  /// 会连同自建求值器一起关闭，不会漏掉 worker isolate 与其接收端口。
  ///
  /// 调用方应丢弃原实例，只持有并关闭返回的副本（两者共享同一批资源，不应
  /// 重复关闭）。
  AppServices withHostServices({
    SourceDraftService? draftService,
    DiscoverCatalogCache? discoverCatalogCache,
    bool? staticExternalSources,
    BrowserService? browser,
    SourceDiagnosticStore? diagnosticStore,
    SourceIssueQueue? sourceIssueQueue,
  }) {
    final host = AppServices(
      repository: repository,
      validator: validator,
      ruleEngine: ruleEngine,
      cookieStore: cookieStore,
      httpLogStore: httpLogStore,
      httpClient: httpClient,
      parser: parser,
      debugger: debugger,
      checker: checker,
      draftService: draftService ?? this.draftService,
      ruleVariables: ruleVariables,
      loginStore: loginStore,
      staticExternalSources:
          staticExternalSources ?? this.staticExternalSources,
      discoverCatalogCache: discoverCatalogCache ?? this.discoverCatalogCache,
      browser: browser ?? this.browser,
      logger: logger,
      diagnosticStore: diagnosticStore ?? this.diagnosticStore,
      sourceIssueQueue: sourceIssueQueue ?? this.sourceIssueQueue,
    );
    host._closeOwnedJsEvaluator = _closeOwnedJsEvaluator;
    return host;
  }
}

/// 创建默认装配的应用服务。
///
/// - 未注入 [innerHttpClient] 时使用 [DartIoSourceHttpClient]（绑定 [cookieStore]）；
///   其系统代理提供者取 [SystemProxyProvider] 默认的 Noop 读取器（恒 unsupported，
///   不读环境变量、不起子进程），默认装配因此在任意宿主上都行为一致；真实平台
///   代理读取由装配根 `AppRuntime.create` 按能力矩阵显式注入；
/// - 未注入 [httpLogStore] 时按 [config] 创建内存日志存储；
/// - 未注入 [repository] 时创建内存仓库并载入 [initialSources]；
/// - 未注入 [jsEvaluator] 时创建默认求值器：按
///   [AppServicesConfig.jsEvaluationMode] 选择 [JsInterpreterEvaluator]
///   （`inProcess`，默认）或 [IsolateJsEvaluator]（`worker`），两者注入相同
///   依赖；并按需默认实例化 [diskCache] / [variableStore]（见下），并把带
///   日志装饰的 [httpClient] 以 `httpClient` 注入求值器的异步 HTTP 宿主
///   （`java.ajax` / `java.connect` 等），与解析层共用同一传输、Cookie 与
///   HTTP 日志链路；
/// - [webView] 原样传给 [SourceParser]；未注入时为 null，`ruleContent.webJs`
///   保持「能力未接入」诊断。实例所有权随注入转交（由持有该 parser 的
///   [AppServices] 在 `close()` 中释放一次），调用方不得另行关闭。
///
/// [diskCache] 与 [variableStore] 仅用于默认 JS 求值器；传入自定义
/// [jsEvaluator] 时保持原样，不由本函数覆盖或管理其缓存、变量存储、登录态
/// 存储与 HTTP 宿主。
/// 未显式传入时提供进程内默认实例：默认 [diskCache] 指向系统临时目录下的
/// 固定子目录但不调用 `open()`（仅内存镜像，不读写磁盘）；默认
/// [variableStore] 使用无落盘回调的存储（仅进程内）。需要跨重启持久化的
/// 宿主（如 `AppRuntime`）应显式构造并注入，同时自行负责 flush/close。
/// 默认 [loginStore] 同样使用无落盘回调的存储（仅进程内）；默认
/// [bookVariableStore] 也是如此（`book.putVariable` 只在本次求值的内存
/// 映射内生效，跨重启持久化需宿主显式注入目录存储并自行 flush/close）。
/// 默认路径另创建一份 [JsRuleVariables] 作为求值器的 `ruleVariables`
/// 命名参数传入，并由返回的 [AppServices] 托管、在 [AppServices.close]
/// 中关闭；传入自定义 [jsEvaluator] 时不创建、不注入。
/// 默认创建的求值器同样由服务关闭；外部注入的求值器不转交所有权。
///
/// 宿主桥只读投影与回调参数（P2）同样只用于默认求值器，inProcess 与 worker
/// 两条路径注入同一组值：`jsLocalDirectories` 未传入时默认取应用缓存目录
/// （`Directory.systemTemp`）下的 `legado_cross_js_files` 子目录（不放开任意
/// 文件访问，也不自动创建该目录）；`readBookConfig` / `themeConfig` /
/// `themeMode` 未传入时分别取 [defaultJsReadBookConfig] /
/// [defaultJsThemeConfig] / [defaultJsThemeMode]（与 `ReaderSettings` 默认
/// 样式、纸白主题一致；真实设置投影由设置层传入）；`deviceId` 默认空串（不
/// 伪造设备标识）；`fontLayer`、`onCopyText`、`onStartBrowserDp`、
/// `refreshHost`、`onReGetBook`、`onRefreshTocUrl` 默认 null，对应桥保持关闭态
/// （`E_CAPABILITY_UNSUPPORTED`）。worker 模式下 `fontLayer` 不跨 isolate 代理
/// （见 [IsolateJsEvaluator.fontLayer]）。
AppServices createDefaultAppServices({
  AppServicesConfig config = const AppServicesConfig(),
  Iterable<BookSource> initialSources = const <BookSource>[],
  SourceHttpClient? innerHttpClient,
  BookSourceRepository? repository,
  BookSourceValidator? validator,
  RuleEngine? ruleEngine,
  JsEvaluator? jsEvaluator,
  JsDiskCache? diskCache,
  JsSourceVariableStore? variableStore,
  JsSourceLoginStore? loginStore,
  JsBookVariableStore? bookVariableStore,
  CookieStore? cookieStore,
  HttpLogStore? httpLogStore,
  SourceWebView? webView,
  SourceBrowserAwaitHost? browserAwaitHost,
  SourceBrowserUiHost? browserUiHost,
  List<String>? jsLocalDirectories,
  JsFontLayer? fontLayer,
  Map<String, Object?>? readBookConfig,
  Map<String, Object?>? themeConfig,
  Object? themeMode,
  String deviceId = '',
  void Function(String text)? onCopyText,
  void Function(String url, String? title)? onStartBrowserDp,
  JsRefreshHost? refreshHost,
  void Function()? onReGetBook,
  void Function()? onRefreshTocUrl,
  void Function(String message, {bool? long})? onToast,
  bool staticExternalSources = false,
  SourceDiagnosticStore? diagnosticStore,
  SourceIssueQueue? sourceIssueQueue,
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
      DartIoSourceHttpClient(
        cookieStore: effectiveCookieStore,
        // 默认兜底为 [SystemProxyProvider] 的 Noop 读取器（恒 unsupported，不读
        // 环境变量/不起进程），保证默认装配与测试不受宿主环境影响；真实平台
        // 代理读取由装配根（`AppRuntime.create`）按能力矩阵显式注入。
        systemProxyProvider: SystemProxyProvider(),
      );
  final httpClient = LoggingSourceHttpClient(
    inner: inner,
    logStore: effectiveLogStore,
    logger: config.logger,
  );
  // 默认 JS 求值器与 HTTP 客户端共享同一个 CookieStore，供书源 `@js` 里的
  // `cookie.*` 桥读写同一份 Cookie。
  //
  // 同一个求值器实例同时注入 [DefaultRuleEngine] 与 [SourceParser]，因此一次
  // 装配内的规则 JS 与 header/bodyJs 脚本共享同一份 `cache.*`（`jsHostCache`）
  // 与同一个 CookieStore；`cache.*` 按内部 `sourceKey` 分区隔离，不跨书源串数据。
  // 注入自定义 [jsEvaluator] 时由其自行决定缓存与 Cookie 存储，这里不覆盖。
  final effectiveJsHostCache = InMemoryJsHostCache();
  // 浏览器人机验证宿主：显式注入的宿主优先；未注入时若 webView 同时实现
  // SourceBrowserAwaitHost（Android 的 AndroidSourceWebView 即如此）则复用。
  // 同一实例同时下发给解析层（挑战页自动验证闭环）与默认 JS 求值器
  // （`java.startBrowserAwait`），两条路径共用同一个宿主。
  final SourceBrowserAwaitHost? effectiveBrowserAwaitHost =
      browserAwaitHost ??
      (webView is SourceBrowserAwaitHost
          ? webView as SourceBrowserAwaitHost
          : null);
  // 默认实例化路径：未注入时仅构造进程内可用的实例，不主动读写磁盘。
  // 持久化实例（目录 + open/flush）由宿主（如 AppRuntime）显式创建并注入，
  // 生命周期也由宿主管理。
  final effectiveDiskCache =
      diskCache ??
      JsDiskCache(
        directory: Directory(
          '${Directory.systemTemp.path}'
          '${Platform.pathSeparator}legado_cross_js_cache',
        ),
      );
  final effectiveVariableStore =
      variableStore ?? JsSourceVariableStore(save: (_) async {});
  final effectiveLoginStore =
      loginStore ?? JsSourceLoginStore(save: (_) async {});
  final effectiveBookVariableStore =
      bookVariableStore ?? JsBookVariableStore(save: (_) async {});
  // 仅默认求值器路径创建并托管规则变量存储；自定义 evaluator 不注入、
  // 不共享，避免影响其自身行为。
  final effectiveRuleVariables = jsEvaluator == null ? JsRuleVariables() : null;
  // 宿主桥新参数的默认值（见 `JsInterpreterEvaluator` 的对应字段）：
  // - 本地文件 / 解压桥白名单根目录默认取应用缓存目录（`Directory.systemTemp`
  //   在移动端即应用缓存目录）下的固定子目录，不放开任意文件访问；目录本身
  //   不自动创建（不存在时读 / 写按文件不存在拒绝，宿主可传入自己的目录或
  //   启动时创建该目录）。
  // - 只读配置桥默认用与 `ReaderSettings` 默认样式 / 纸白主题一致的投影；
  //   真实设置投影由设置层经参数传入（core 层不依赖 features）。
  // - 回调类能力（copyText / startBrowserDp / refreshHost / reGetBook /
  //   refreshTocUrl）与字体层默认 null：桥保持关闭态
  //   （`E_CAPABILITY_UNSUPPORTED`），不伪造复制 / 打开 / 刷新 / 字体成功。
  final effectiveJsLocalDirectories =
      jsLocalDirectories ??
      <String>[
        '${Directory.systemTemp.path}'
            '${Platform.pathSeparator}legado_cross_js_files',
      ];
  final effectiveReadBookConfig = readBookConfig ?? defaultJsReadBookConfig;
  final effectiveThemeConfig = themeConfig ?? defaultJsThemeConfig;
  final effectiveThemeMode = themeMode ?? defaultJsThemeMode;
  // 默认求值器按配置选择执行位置：inProcess 走纯 Dart 解释器，worker 走独立
  // worker isolate（超时/取消可强制终止）。两者构造依赖完全一致，装配点只切
  // 换执行位置。
  //
  // 异步 HTTP 宿主复用同一个带日志装饰的客户端，Cookie 与日志链路一致；
  // 与解析层共享同一 WebView 适配器，不重复创建，生命周期仍归本服务；
  // 动态发现脚本（exploreUrl）常用 java.toast / java.longToast 与
  // org.jsoup.Jsoup：默认装配开启 no-op toast 桥与 Jsoup 桥，避免书源脚本
  // 调用即抛 ReferenceError。
  JsEvaluator buildDefaultJsEvaluator() => switch (config.jsEvaluationMode) {
    JsEvaluationMode.inProcess => JsInterpreterEvaluator(
      cookieStore: effectiveCookieStore,
      jsHostCache: effectiveJsHostCache,
      diskCache: effectiveDiskCache,
      variableStore: effectiveVariableStore,
      loginStore: effectiveLoginStore,
      bookVariableStore: effectiveBookVariableStore,
      ruleVariables: effectiveRuleVariables,
      httpClient: httpClient,
      webView: webView,
      browserAwaitHost: effectiveBrowserAwaitHost,
      browserUiHost: browserUiHost,
      jsLocalDirectories: effectiveJsLocalDirectories,
      fontLayer: fontLayer,
      readBookConfig: effectiveReadBookConfig,
      themeConfig: effectiveThemeConfig,
      themeMode: effectiveThemeMode,
      deviceId: deviceId,
      onCopyText: onCopyText,
      onStartBrowserDp: onStartBrowserDp,
      refreshHost: refreshHost,
      onReGetBook: onReGetBook,
      onRefreshTocUrl: onRefreshTocUrl,
      onToast: onToast,
      enableToast: true,
      enableJsoup: true,
    ),
    JsEvaluationMode.worker => IsolateJsEvaluator(
      cookieStore: effectiveCookieStore,
      jsHostCache: effectiveJsHostCache,
      diskCache: effectiveDiskCache,
      variableStore: effectiveVariableStore,
      loginStore: effectiveLoginStore,
      bookVariableStore: effectiveBookVariableStore,
      ruleVariables: effectiveRuleVariables,
      httpClient: httpClient,
      webView: webView,
      browserAwaitHost: effectiveBrowserAwaitHost,
      browserUiHost: browserUiHost,
      jsLocalDirectories: effectiveJsLocalDirectories,
      fontLayer: fontLayer,
      readBookConfig: effectiveReadBookConfig,
      themeConfig: effectiveThemeConfig,
      themeMode: effectiveThemeMode,
      deviceId: deviceId,
      onCopyText: onCopyText,
      onStartBrowserDp: onStartBrowserDp,
      refreshHost: refreshHost,
      onReGetBook: onReGetBook,
      onRefreshTocUrl: onRefreshTocUrl,
      onToast: onToast,
      enableToast: true,
      enableJsoup: true,
    ),
  };
  final effectiveJsEvaluator = jsEvaluator ?? buildDefaultJsEvaluator();
  final effectiveRuleEngine =
      ruleEngine ?? DefaultRuleEngine(jsEvaluator: effectiveJsEvaluator);
  final effectiveValidator = validator ?? const DefaultBookSourceValidator();
  final rateLimiter = SourceRateLimiter();
  final parser = SourceParser(
    ruleEngine: effectiveRuleEngine,
    httpClient: httpClient,
    rateLimiter: rateLimiter,
    jsEvaluator: effectiveJsEvaluator,
    webView: webView,
    maxPages: config.maxPages,
    // 挑战页自动人机验证：显式注入的宿主优先；未注入时若 webView 同时实现
    // SourceBrowserAwaitHost（Android 的 AndroidSourceWebView 即如此）则复用，
    // 现装配零改动即生效。
    browserAwaitHost: effectiveBrowserAwaitHost,
    // 验证完成后回写的 Cookie 与 HTTP / JS 桥共用同一 CookieStore。
    cookieStore: effectiveCookieStore,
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
  final services = AppServices(
    repository: effectiveRepository,
    validator: effectiveValidator,
    ruleEngine: effectiveRuleEngine,
    cookieStore: effectiveCookieStore,
    httpLogStore: effectiveLogStore,
    httpClient: httpClient,
    parser: parser,
    debugger: debugger,
    checker: checker,
    ruleVariables: effectiveRuleVariables,
    loginStore: effectiveLoginStore,
    staticExternalSources: staticExternalSources,
    logger: config.logger,
    diagnosticStore: diagnosticStore,
    sourceIssueQueue: sourceIssueQueue,
  );
  if (jsEvaluator == null && effectiveJsEvaluator is JsExecutionEvaluator) {
    // 引擎与 parser 共用同一个实例，只登记一次关闭回调。
    services._closeOwnedJsEvaluator = effectiveJsEvaluator.close;
  }
  return services;
}
