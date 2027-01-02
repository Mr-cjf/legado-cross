import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/widgets.dart' show GlobalKey, NavigatorState;
import 'package:path_provider/path_provider.dart';

import '../core/contracts/rule_engine.dart';
import '../core/contracts/source_web_view.dart';
import '../core/engine/dart_io_source_http_client.dart';
import '../core/engine/js_book_variable_store.dart';
import '../core/engine/js_disk_cache.dart';
import '../core/engine/js_source_login_store.dart';
import '../core/engine/js_source_variable_store.dart';
import '../core/engine/system_proxy_provider.dart';
import '../core/impl/default_book_source_validator.dart';
import '../core/logging/app_logger.dart';
import '../core/logging/log_event.dart';
import '../core/platform/platform_capabilities.dart';
import '../core/platform/platform_id.dart';
import '../core/persistence/atomic_json_store.dart';
import '../core/persistence/file_book_source_repository.dart';
import '../core/persistence/file_cookie_store.dart';
import '../core/services/app_services.dart';
import '../core/services/discover_catalog_cache.dart';
import '../core/services/main_thread_stall_monitor.dart';
import '../services/agent/source_draft_service.dart';
import '../services/agent_host/agent_host.dart';
import '../services/agent_host/agent_process_launcher.dart';
import '../services/agent_host/android_embedded_runtime_backend.dart';
import '../services/agent_host/android_node_launcher.dart';
import '../services/agent_host/android_npm_dsh_packages.dart';
import '../services/agent_host/file_agent_host_config_store.dart';
import '../services/agent_host/file_agent_session_store.dart';
import '../services/agent_host/file_model_credentials_store.dart';
import '../services/agent_host/runtime_installer_impl.dart';
import '../services/agent_host/runtime_locator_impl.dart';
import '../services/agent_host/web_agent_host.dart';
import '../services/agent_host/windows_runtime_update_backend.dart';
import '../services/browser/browser_service.dart';
import '../services/debug_ws/debug_ws.dart';
import '../services/mcp/mcp.dart';
import 'agent_credentials.dart';
import 'android_source_web_view.dart';
import 'app_toast.dart';
import 'embedded_agent_host.dart';
import 'inappwebview_source_browser_await_host.dart';
import 'service_host.dart';

/// 运行时装配目标平台（默认按当前进程判断；仅测试注入）。
enum AppRuntimePlatform { android, windowsX64, other }

/// 应用运行时：把持久化（书源 / Cookie / 草案 / 令牌）、应用服务与本地服务宿主
/// 装配成一个可关闭的整体。
///
/// 数据目录为 `<dataDirectory ?? 应用支持目录>/agent_store/`，每个持久化文件独占
/// 一个 [AtomicJsonStore]：
/// - `sources.v1.json`（书源）；
/// - `cookies.v1.json`（Cookie）；
/// - `drafts.v1.json`（书源草案）；
/// - `tokens.v1.json`（Agent 访问令牌）；
/// - `discover_catalog.v1.json`（发现分类目录缓存）；
/// - `ip_affinity.v1.json`（书源 HTTP 的成功 IP 亲和缓存，仅影响拨号排序）；
/// - `agent_host/`（内嵌 Agent 的配置、模型凭证、会话索引与运行时目录，见
///   [AgentHostLayout]）。
///
/// 打开失败（权限、损坏 envelope 等）直接上抛，由调用方展示错误，不做静默内存降级。
/// [host] 只构造不启动：端口监听需由用户显式开启，且必须携带令牌。
class AppRuntime {
  AppRuntime._(
    this._directory,
    this._services,
    this._draftService,
    this._credentials,
    this._host,
    this._cookieStore,
    this._jsDiskCache,
    this._jsSourceVariableStore,
    this._jsSourceLoginStore,
    this._jsBookVariableStore,
    this._discoverCatalogCache,
    this._discoverCatalogStore,
    this._sourcesStore,
    this._draftsStore,
    this._cookiesStore,
    this._activity,
    this._agentHostLayout,
    this._agentHostConfigStore,
    this._modelCredentialsStore,
    this._agentSessionStore,
    this._runtimeInstaller,
    this._runtimeLocator,
    this._runtimeManifest,
    this._embeddedAgentHost,
    this._mainThreadStallMonitor,
  );

  /// 数据目录名（位于应用支持目录下）。
  static const String directoryName = 'agent_store';

  /// JS 磁盘缓存子目录名（位于数据目录下）。
  static const String jsDiskCacheDirectoryName = 'js_cache';

  /// 书源变量持久存储子目录名（位于数据目录下）。
  static const String jsSourceVariableDirectoryName = 'js_source_variables';

  /// 书源登录态持久存储子目录名（位于数据目录下）。
  static const String jsSourceLoginDirectoryName = 'js_source_login';

  /// 书级变量持久存储子目录名（位于数据目录下）。
  static const String jsBookVariableDirectoryName = 'js_book_variables';

  /// 成功 IP 亲和缓存文件名（位于数据目录下）。
  static const String ipAffinityCacheFileName = 'ip_affinity.v1.json';

  final Directory _directory;
  final AppServices _services;
  final SourceDraftService _draftService;
  final AgentCredentialsStore _credentials;
  final ServiceHost _host;
  final FileCookieStore _cookieStore;
  final JsDiskCache _jsDiskCache;
  final JsSourceVariableStore _jsSourceVariableStore;
  final JsSourceLoginStore _jsSourceLoginStore;
  final JsBookVariableStore _jsBookVariableStore;
  final DiscoverCatalogCache _discoverCatalogCache;
  final AtomicJsonStore _discoverCatalogStore;
  final AtomicJsonStore _sourcesStore;
  final AtomicJsonStore _draftsStore;
  final AtomicJsonStore _cookiesStore;
  final McpActivityTracker _activity;
  final AgentHostLayout _agentHostLayout;
  final FileAgentHostConfigStore _agentHostConfigStore;
  final FileModelCredentialsStore _modelCredentialsStore;
  final FileAgentSessionStore _agentSessionStore;
  final AgentRuntimeInstaller? _runtimeInstaller;
  final AgentRuntimeLocator? _runtimeLocator;
  final AgentRuntimeManifest? _runtimeManifest;
  final EmbeddedAgentHost _embeddedAgentHost;
  final MainThreadStallMonitor _mainThreadStallMonitor;
  Future<void>? _closeFuture;

  /// 应用服务（含 [draftService]）。
  AppServices get services => _services;

  /// 书源草案服务。
  SourceDraftService get draftService => _draftService;

  /// Agent 访问令牌存储。
  AgentCredentialsStore get credentials => _credentials;

  /// 本地服务宿主（已构造，未启动）。
  ServiceHost get host => _host;

  /// 书源 JS 磁盘缓存（由本运行时负责打开与关闭）。
  JsDiskCache get jsDiskCache => _jsDiskCache;

  /// 书源变量持久存储（由本运行时负责 flush）。
  JsSourceVariableStore get jsSourceVariableStore => _jsSourceVariableStore;

  /// 书源登录态持久存储（由本运行时负责 flush）。
  JsSourceLoginStore get jsSourceLoginStore => _jsSourceLoginStore;

  /// 书级变量持久存储（由本运行时负责 flush）。
  JsBookVariableStore get jsBookVariableStore => _jsBookVariableStore;

  /// 发现目录缓存（本地优先展示，按需联网刷新）。
  DiscoverCatalogCache get discoverCatalogCache => _discoverCatalogCache;

  /// MCP 活动跟踪器（与服务宿主共享同一实例）。
  McpActivityTracker get activity => _activity;

  /// 数据目录绝对路径。
  String get dataDirectory => _directory.path;

  /// 内嵌 Agent 私有目录布局（`<数据目录>/agent_host`）。
  AgentHostLayout get agentHostLayout => _agentHostLayout;

  /// 内嵌 Agent 模型配置存储。
  AgentHostConfigStore get agentHostConfigStore => _agentHostConfigStore;

  /// 模型 API Key 存储（与配置分离）。
  ModelCredentialsStore get modelCredentialsStore => _modelCredentialsStore;

  /// 内嵌 Agent 会话存储。
  AgentSessionStore get agentSessionStore => _agentSessionStore;

  /// 内嵌 Agent 运行时安装器；未提供运行时清单时为 null。
  AgentRuntimeInstaller? get runtimeInstaller => _runtimeInstaller;

  /// 内嵌 Agent 运行时定位器；未提供运行时清单时为 null。
  AgentRuntimeLocator? get runtimeLocator => _runtimeLocator;

  /// 内嵌 Agent 运行时清单；未提供时为 null。
  AgentRuntimeManifest? get runtimeManifest => _runtimeManifest;

  /// 身份稳定的内嵌 Agent 宿主代理（由 [close] 优先关闭）。
  EmbeddedAgentHost get embeddedAgentHost => _embeddedAgentHost;

  /// 主线程停顿监测（[create] 装配时已启动，随 [close] 释放）。
  MainThreadStallMonitor get mainThreadStallMonitor => _mainThreadStallMonitor;

  /// 内嵌宿主的统一装配入口（Android 与桌面分支共用）：统一创建
  /// [WebAgentHost]（官方 dsh Web UI 宿主）。[sessionStore]、[layout] 与
  /// [memoryOnlySessions] 保留以兼容既有测试注入签名；[WebAgentHost] 自行
  /// 管理会话与启动配置。
  @visibleForTesting
  static AgentHostFactory embeddedHostFactory({
    required AgentSessionStore sessionStore,
    required AgentHostLayout layout,
    AgentProcessLauncher? launcher,
    bool memoryOnlySessions = false,
  }) {
    return () => WebAgentHost(launcher: launcher);
  }

  /// 装配运行时。
  ///
  /// [dataDirectory] 为空时使用 `path_provider` 的应用支持目录。
  /// [runtimeManifest] 为内嵌 Agent 运行时清单；为 null 时仍装配存储与代理宿主，
  /// 但不创建运行时定位器/安装器（内嵌模式会提示缺少清单）。
  ///
  /// 平台差异：
  /// - 内嵌 dsh 运行时装配门禁读能力矩阵 `embeddedAgentRuntime`（能力可用才
  ///   装配平台专属后端）；
  /// - Android：无论清单如何，[runtimeInstaller] 为 null，[runtimeLocator] 为
  ///   [AndroidEmbeddedRuntimeBackend]（随 APK 的 Node 与本地 npm 包，不依赖
  ///   本机伴侣或配对），内嵌宿主经 [AndroidNodeLauncher] 启动 [WebAgentHost]
  ///   （不下载/执行任何桌面 runtime 二进制）；
  /// - Windows x64 且有清单：把 [DefaultAgentRuntimeLocator] 包装为
  ///   [WindowsRuntimeUpdateBackend]；无清单维持原样（定位器/安装器为 null）；
  /// - 其它平台维持既有 manifest 逻辑。
  ///
  /// 书源 WebView 渲染门禁读能力矩阵 `sourceWebView`：能力可用（当前仅
  /// Android）且实现自检（[AndroidSourceWebView.isSupported]）通过时注入现有
  /// [AndroidSourceWebView]；其它平台不注入（`ruleContent.webJs` 保持「能力
  /// 未接入」诊断）。
  ///
  /// 浏览器人机验证（挑战页自动恢复与 JS 桥 `java.startBrowserAwait`）统一走
  /// 注入的 InAppWebView 宿主：宿主自行按平台声明 `supportsBrowserAwait`
  /// （Android / Windows / macOS / iOS 支持，Linux 不支持），平台不支持时
  /// 两条路径都给出固定的能力不可用诊断而不弹窗。[navigatorKey] 用于在
  /// 全局 Navigator 上弹出验证窗口；为 null 时宿主无法弹出窗口（判为不支持）。
  ///
  /// [config] 默认使用进程内 JS 求值（[AppServicesConfig.jsEvaluationMode] 为
  /// `inProcess`）：测试不传配置即保持 inProcess，不受 worker isolate 与
  /// FakeAsync 干扰；生产入口 `main.dart` 显式传入 worker 模式。
  ///
  /// [stallMonitorFactory] 仅测试注入：用运行时构造的 `onStall` 回调创建
  /// [MainThreadStallMonitor]（默认使用真实心跳与阈值）；便于在测试中以受控
  /// 时钟验证 `UI_STALL` 接线。统一 logger 来自 [config]（[AppServicesConfig.logger]），
  /// 生命周期归装配入口并独占关闭权，本运行时关闭时不关闭它。
  static Future<AppRuntime> create({
    String? dataDirectory,
    AppServicesConfig config = const AppServicesConfig(),
    AgentRuntimeManifest? runtimeManifest,
    GlobalKey<NavigatorState>? navigatorKey,
    @visibleForTesting AppRuntimePlatform? platformOverride,
    @visibleForTesting
    MainThreadStallMonitor Function(MainThreadStallCallback onStall)?
    stallMonitorFactory,
  }) async {
    final base = dataDirectory ?? (await getApplicationSupportDirectory()).path;
    final directory = Directory(_join(base, directoryName));
    final sourcesStore = AtomicJsonStore(
      _join(directory.path, 'sources.v1.json'),
    );
    final cookiesStore = AtomicJsonStore(
      _join(directory.path, 'cookies.v1.json'),
    );
    final draftsStore = AtomicJsonStore(
      _join(directory.path, 'drafts.v1.json'),
    );
    final tokensStore = AtomicJsonStore(
      _join(directory.path, AgentCredentialsStore.fileName),
    );
    final discoverCatalogStore = AtomicJsonStore(
      _join(directory.path, 'discover_catalog.v1.json'),
    );
    final discoverCatalogCache = DiscoverCatalogCache(discoverCatalogStore);

    final credentials = await AgentCredentialsStore.open(tokensStore);
    final repository = await FileBookSourceRepository.open(sourcesStore);
    final validator = const DefaultBookSourceValidator();
    final cookieStore = await FileCookieStore.open(cookiesStore);

    // 书源 JS 磁盘缓存与书源变量存储都限定在既有数据目录的子目录内，
    // 不读写数据目录之外的路径。
    final jsDiskCache = JsDiskCache(
      directory: Directory(_join(directory.path, jsDiskCacheDirectoryName)),
      onError: reportStorageDiagnostic,
    );
    try {
      await jsDiskCache.open();
    } catch (_) {
      // open 内部已把 I/O 失败降级为脱敏 E_STORAGE 诊断；此处兜底防止
      // 意外异常阻断应用启动，缓存仍可继续在内存中使用。只补发脱敏诊断，
      // 不输出可能含路径的原始异常。
      reportStorageDiagnostic(RuleDiagnosticCode.storage, 'open');
    }
    JsSourceVariableStore jsSourceVariableStore;
    try {
      jsSourceVariableStore = await loadJsSourceVariableStoreFromDirectory(
        _join(directory.path, jsSourceVariableDirectoryName),
        onError: reportStorageDiagnostic,
      );
    } catch (_) {
      // 加载失败降级为进程内变量存储，不阻断启动；只补发脱敏诊断，
      // 不输出可能含路径的原始异常。
      reportStorageDiagnostic(RuleDiagnosticCode.storage, 'open');
      jsSourceVariableStore = JsSourceVariableStore(
        save: (_) async {},
        onError: reportStorageDiagnostic,
      );
    }
    JsSourceLoginStore jsSourceLoginStore;
    try {
      jsSourceLoginStore = await loadJsSourceLoginStoreFromDirectory(
        _join(directory.path, jsSourceLoginDirectoryName),
        onError: reportStorageDiagnostic,
      );
    } catch (_) {
      // 加载失败降级为进程内登录态存储，不阻断启动；只补发脱敏诊断，
      // 不输出可能含路径的原始异常。
      reportStorageDiagnostic(RuleDiagnosticCode.storage, 'open');
      jsSourceLoginStore = JsSourceLoginStore(
        save: (_) async {},
        onError: reportStorageDiagnostic,
      );
    }
    JsBookVariableStore jsBookVariableStore;
    try {
      jsBookVariableStore = await loadJsBookVariableStoreFromDirectory(
        _join(directory.path, jsBookVariableDirectoryName),
        onError: reportStorageDiagnostic,
      );
    } catch (_) {
      // 加载失败降级为进程内书级变量存储，不阻断启动；只补发脱敏诊断，
      // 不输出可能含路径的原始异常。
      reportStorageDiagnostic(RuleDiagnosticCode.storage, 'open');
      jsBookVariableStore = JsBookVariableStore(
        save: (_) async {},
        onError: reportStorageDiagnostic,
      );
    }

    final targetPlatform = platformOverride ?? _detectPlatform();
    // 平台能力门禁统一读能力矩阵：生产路径直接读 [PlatformCapabilities.current]
    // （dart:io `Platform` 归一化，见设计 §2.2）；测试注入 [platformOverride] 时
    // 按注入的装配目标平台取对应矩阵，保持逐平台等价的注入语义（`other` 保守
    // 落到 [PlatformId.unknown]）。
    final capabilities = platformOverride == null
        ? PlatformCapabilities.current
        : _capabilitiesFor(targetPlatform);
    // 书源 WebView 渲染适配器：门禁读能力矩阵（当前仅 Android 可用），且实现
    // 自检（[AndroidSourceWebView.isSupported]）通过才注入；其它平台保持未注入，
    // 普通书源与既有解析路径不受影响。
    SourceWebView? sourceWebView;
    if (capabilities.sourceWebView.isAvailable) {
      final androidWebView = AndroidSourceWebView();
      if (androidWebView.isSupported) {
        sourceWebView = androidWebView;
      }
    }
    // 统一浏览器人机验证宿主：挑战页自动恢复与 JS 桥 `java.startBrowserAwait`
    // 共用同一实例；平台是否支持由宿主自己的 `supportsBrowserAwait` 声明。
    final browserAwaitHost = InAppWebViewSourceBrowserAwaitHost(
      navigatorKey: navigatorKey,
    );
    final seeded = createDefaultAppServices(
      config: config,
      innerHttpClient: DartIoSourceHttpClient(
        cookieStore: cookieStore,
        defaultUserAgent: DartIoSourceHttpClient.defaultUserAgentValue,
        affinityCacheFile: _join(directory.path, ipAffinityCacheFileName),
        // 系统代理读取器按上面已解析的能力矩阵选择（含 [platformOverride]
        // 注入；不支持平台为 Noop，不访问通道/进程）。
        systemProxyProvider: SystemProxyProvider(
          reader: createSystemProxyReader(capabilities),
        ),
      ),
      repository: repository,
      validator: validator,
      cookieStore: cookieStore,
      diskCache: jsDiskCache,
      variableStore: jsSourceVariableStore,
      loginStore: jsSourceLoginStore,
      bookVariableStore: jsBookVariableStore,
      webView: sourceWebView,
      browserAwaitHost: browserAwaitHost,
      browserUiHost: browserAwaitHost,
      // 书源脚本 `java.toast` / `java.longToast`（发现 / 搜索 / 正文 / 登录脚本）
      // 接到应用根部全局 toast 浮层；worker 模式经 RPC 透传同一回调。
      onToast: AppToast.show,
      staticExternalSources: true,
    );
    final draftService = await SourceDraftService.open(
      store: draftsStore,
      repository: repository,
      debugger: seeded.debugger,
      searchKeyword: config.checkerSearchKeyword,
    );
    // 浏览器工具服务（Phase 0）：由运行时创建并注入，供 MCP 浏览器工具使用；
    // 页面控制器由 UI 层在浏览器页创建后通过 attachController 接入；同一 WebView
    // 控制器（实现 BrowserCookieSyncAdapter）用 attachCookieSync 接入 Cookie 同步。
    // 生命周期由 AppServices.close（经 ServiceHost.close）统一释放。
    final browser = BrowserService();
    // 默认装配已登记自建 JS 求值器的关闭句柄与规则变量；追加宿主专属的草案
    // 服务与发现目录缓存时须经 [AppServices.withHostServices] 复制，不能另建
    // 新实例，否则会丢掉这两项（生产 worker 模式下泄漏 worker isolate 与其
    // 接收端口，`rule.*` 规则变量也不再共享给默认求值器）。
    final services = seeded.withHostServices(
      draftService: draftService,
      discoverCatalogCache: discoverCatalogCache,
      browser: browser,
    );
    final activity = McpActivityTracker();
    final host = ServiceHost(
      services: services,
      mcpConfig: McpServerConfig(token: credentials.current.mcpToken),
      debugWsConfig: DebugWsConfig(
        accessToken: credentials.current.wsToken,
        tokenRequired: true,
      ),
      activity: activity,
    );

    final agentHostLayout = AgentHostLayout(
      _join(directory.path, 'agent_host'),
    );
    final agentHostConfigStore = FileAgentHostConfigStore(
      store: AtomicJsonStore(agentHostLayout.configFile),
      legacyStore: AtomicJsonStore(agentHostLayout.legacyConfigFile),
    );
    final modelCredentialsStore = FileModelCredentialsStore(
      store: AtomicJsonStore(agentHostLayout.modelCredentialsFile),
    );
    final agentSessionStore = FileAgentSessionStore(layout: agentHostLayout);
    final AgentRuntimeInstaller? runtimeInstaller;
    final AgentRuntimeLocator? runtimeLocator;
    final EmbeddedAgentHost embeddedAgentHost;
    // 内嵌 dsh 运行时装配门禁读能力矩阵 `embeddedAgentRuntime`；Android 与
    // Windows x64 的能力可用，具体后端仍由装配目标平台（构造分支）决定。
    if (capabilities.embeddedAgentRuntime.isAvailable &&
        targetPlatform == AppRuntimePlatform.android) {
      runtimeInstaller = null;
      runtimeLocator = AndroidEmbeddedRuntimeBackend(
        layout: agentHostLayout,
        packages: AndroidNpmDshPackages(layout: agentHostLayout),
      );
      embeddedAgentHost = EmbeddedAgentHost(
        hostFactory: embeddedHostFactory(
          sessionStore: agentSessionStore,
          layout: agentHostLayout,
          launcher: AndroidNodeLauncher(layout: agentHostLayout),
          // Android 内嵌 sdk-minimal 会话仅存于 dsh 进程内存，不跨进程持久化。
          memoryOnlySessions: true,
        ),
      );
    } else {
      if (runtimeManifest == null) {
        runtimeInstaller = null;
        runtimeLocator = null;
      } else {
        final installer = DefaultAgentRuntimeInstaller(
          layout: agentHostLayout,
          manifest: runtimeManifest,
        );
        final fallback = DefaultAgentRuntimeLocator(
          manifest: runtimeManifest,
          installer: installer,
        );
        runtimeInstaller = installer;
        runtimeLocator =
            capabilities.embeddedAgentRuntime.isAvailable &&
                targetPlatform == AppRuntimePlatform.windowsX64
            ? WindowsRuntimeUpdateBackend(
                layout: agentHostLayout,
                baseline: runtimeManifest,
                installer: installer,
                fallback: fallback,
              )
            : fallback;
      }
      embeddedAgentHost = EmbeddedAgentHost(
        hostFactory: embeddedHostFactory(
          sessionStore: agentSessionStore,
          layout: agentHostLayout,
        ),
      );
    }

    // 主线程停顿监测：装配完成即启动，随 [close] 释放。默认 500ms 心跳，
    // 相邻心跳间隔严格大于 1000ms 判定为主线程停顿（任意 30 秒内最多 20 条）；
    // 停顿经 onStall 写入统一日志 `UI_STALL`（固定 warn/performance，字段按契约）。
    void onMainThreadStall(int stallMs) =>
        _emitUiStall(services.logger, stallMs, targetPlatform);
    final mainThreadStallMonitor = stallMonitorFactory != null
        ? stallMonitorFactory(onMainThreadStall)
        : MainThreadStallMonitor(onStall: onMainThreadStall);
    mainThreadStallMonitor.start();

    return AppRuntime._(
      directory,
      services,
      draftService,
      credentials,
      host,
      cookieStore,
      jsDiskCache,
      jsSourceVariableStore,
      jsSourceLoginStore,
      jsBookVariableStore,
      discoverCatalogCache,
      discoverCatalogStore,
      sourcesStore,
      draftsStore,
      cookiesStore,
      activity,
      agentHostLayout,
      agentHostConfigStore,
      modelCredentialsStore,
      agentSessionStore,
      runtimeInstaller,
      runtimeLocator,
      runtimeManifest,
      embeddedAgentHost,
      mainThreadStallMonitor,
    );
  }

  /// 关闭运行时：先关闭内嵌 Agent 宿主代理，再停止本地服务并释放 [services]，
  /// 落盘 Cookie、JS 磁盘缓存与书源变量，最后关闭各持久层。
  ///
  /// 统一 logger 的生命周期归装配入口（入口独占关闭权），本方法不关闭它。
  ///
  /// 幂等：重复调用返回同一个 Future。各步骤的错误被收集，最后抛出首个错误。
  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    Object? firstError;
    StackTrace? firstStack;

    Future<void> attempt(Future<void> Function() action) async {
      try {
        await action();
      } catch (error, stack) {
        firstError ??= error;
        firstStack ??= stack;
      }
    }

    // 先停掉主线程停顿监测，避免关闭过程中继续打点。
    await attempt(() async {
      _mainThreadStallMonitor.dispose();
    });

    // 先关闭内嵌 Agent（其可能依赖本地服务/配置/会话存储），再关闭其余组件。
    await attempt(_embeddedAgentHost.close);
    await attempt(_host.close);
    await attempt(_cookieStore.flush);
    await attempt(_draftService.close);
    await attempt(_jsDiskCache.close);
    await attempt(_jsSourceVariableStore.flush);
    await attempt(_jsSourceLoginStore.flush);
    await attempt(_jsBookVariableStore.flush);
    await attempt(_discoverCatalogStore.close);
    await attempt(_agentHostConfigStore.close);
    await attempt(_modelCredentialsStore.close);
    await attempt(_agentSessionStore.close);
    await attempt(_sourcesStore.close);
    await attempt(_draftsStore.close);
    await attempt(_cookiesStore.close);
    await attempt(_credentials.close);

    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack!);
    }
  }

  static String _join(String base, String child) =>
      '$base${Platform.pathSeparator}$child';

  /// 存储失败共用的脱敏诊断回调：只输出受控错误码与成员名，不含路径、
  /// 书源值等敏感信息；供 JS 磁盘缓存与书源变量存储的加载/持久化失败
  /// 诊断注入使用（[code] 取自 [RuleDiagnosticCode]，[member] 为受控成员名
  /// `open` / `persist`）。
  @visibleForTesting
  static void reportStorageDiagnostic(String code, String member) {
    debugPrint('[js-storage] $code ($member)');
  }

  /// 主线程停顿写入统一日志：`UI_STALL`（固定 `warn`/`performance`），
  /// 字段按契约只带必填 `durationMs` 与可选的 `platform`（运行期未知版本时
  /// 按契约省略 `appVersion`）。日志内部失败不得影响业务。
  static void _emitUiStall(
    AppLogger logger,
    int stallMs,
    AppRuntimePlatform platform,
  ) {
    try {
      logger.emit(
        LogEvent.uiStall(
          durationMs: stallMs,
          platform: _logPlatformFor(platform),
        ),
      );
    } on Object {
      // 日志内部失败不得影响停顿监测或业务。
    }
  }

  /// 装配目标平台 → 日志契约的运行平台枚举。
  ///
  /// `other`（`platformOverride` 注入或非 Android/Windows 平台）按进程真实
  /// 平台判断；无法识别时保守为 `unknown`（不猜测 HarmonyOS 等无 dart:io 标识的平台）。
  static LogPlatform _logPlatformFor(AppRuntimePlatform platform) {
    return switch (platform) {
      AppRuntimePlatform.android => LogPlatform.android,
      AppRuntimePlatform.windowsX64 => LogPlatform.windows,
      AppRuntimePlatform.other => _currentLogPlatform(),
    };
  }

  static LogPlatform _currentLogPlatform() {
    if (Platform.isAndroid) return LogPlatform.android;
    if (Platform.isIOS) return LogPlatform.ios;
    if (Platform.isWindows) return LogPlatform.windows;
    if (Platform.isMacOS) return LogPlatform.macos;
    if (Platform.isLinux) return LogPlatform.linux;
    return LogPlatform.unknown;
  }

  static AppRuntimePlatform _detectPlatform() {
    if (Platform.isAndroid) return AppRuntimePlatform.android;
    if (Platform.isWindows && _isX64Process) {
      return AppRuntimePlatform.windowsX64;
    }
    return AppRuntimePlatform.other;
  }

  /// 测试注入的装配目标平台 → 对应能力矩阵。
  ///
  /// 生产路径不使用本方法（直接用 [PlatformCapabilities.current]）；
  /// [AppRuntimePlatform.other] 是装配分支而非平台枚举，注入时保守落到
  /// [PlatformId.unknown]（全部能力不可用），保持既有测试「其它平台不装配
  /// 平台专属能力」的断言语义。
  static PlatformCapabilities _capabilitiesFor(AppRuntimePlatform platform) {
    return switch (platform) {
      AppRuntimePlatform.android => PlatformCapabilities.forPlatform(
        PlatformId.android,
      ),
      AppRuntimePlatform.windowsX64 => PlatformCapabilities.forPlatform(
        PlatformId.windows,
      ),
      AppRuntimePlatform.other => PlatformCapabilities.forPlatform(
        PlatformId.unknown,
      ),
    };
  }

  static bool get _isX64Process {
    final version = Platform.version.toLowerCase();
    return !version.contains('arm64') && !version.contains('aarch64');
  }
}
