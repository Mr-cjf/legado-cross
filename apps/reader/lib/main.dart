import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart'
    show getApplicationSupportDirectory;

import 'app/app_runtime.dart';
import 'app/global_error_capture.dart';
import 'app/logging_bootstrap.dart';
import 'core/logging/log_event.dart';
import 'core/platform/network_type_probe.dart';
import 'core/services/app_services.dart';
import 'features/reader/application/agent_integration_controller.dart';
import 'features/reader/data/reader_cache_stats.dart';
import 'features/reader/data/reader_controller.dart';
import 'features/reader/data/reader_image_cache.dart';
import 'features/reader/data/reader_image_offline_store.dart';
import 'features/reader/data/reader_image_service.dart';
import 'features/reader/data/reader_storage.dart';
import 'features/reader/data/source_import_service.dart';
import 'features/reader/presentation/reader_shell.dart';
import 'features/reader/presentation/reader_theme.dart';
import 'features/reader/presentation/shelf_components.dart';
import 'services/agent_host/agent_host.dart' show AgentRuntimeManifest;
import 'services/app_update/app_update_manager.dart';
import 'services/app_update/app_update_scheduler.dart';
import 'services/app_update/app_update_service.dart';
import 'services/app_update/app_update_store.dart';
import 'services/keep_alive/keep_alive_bindings.dart';
import 'services/keep_alive/keep_alive_controller.dart';
import 'services/keep_alive/keep_alive_service.dart';
import 'services/reader_download/reader_download_bridge.dart';
import 'services/reader_download/legacy_book_download_migration.dart';
import 'services/reader_download/reader_download_manager.dart';
import 'services/reader_download/reader_download_store.dart';

/// 应用级导航键：书源人机验证宿主通过它在全局 Navigator 上弹出验证窗口。
///
/// 传给 [ReaderApp] 的 `MaterialApp`；`AppRuntime.create` 创建统一的人机验证
/// 宿主（Android / Windows / macOS / iOS）时复用同一 key（由下方接线传入）。
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

/// 映想 · legado-cross 本地阅读器入口。
///
/// 启动流程（不阻塞首帧）：
/// 1. [main] 在 [GlobalErrorCapture.runGuarded] 的 Zone 内完成
///    `WidgetsFlutterBinding.ensureInitialized()`、全局异常钩子安装与 [runApp]；
///    首帧前只把 [LoggingBootstrap.logger] 注入捕获器（事件进入早期内存缓存），
///    不读磁盘、不写文件；
/// 2. [runApp] 立即挂载 [BootstrapApp]（加载页），首帧后先由 [ReaderEntryLogging]
///    读取授权装配落盘并发出 `APP_STARTED`，再异步执行 [AppRuntime.create]
///    装配持久化（书源 / Cookie / 草案 / 令牌）与应用服务（统一 logger 注入
///    `AppServicesConfig.logger`）；装配失败时记录 `BOOT_FAILED`、展示固定错误码
///    `BOOT_FAILED` 的「启动失败」页（可重试），并关闭已创建的运行时；
/// 3. 创建阅读端本地存储（`path_provider` 文件存储，插件不可用时回退内存存储）与
///    [ReaderController]（[ReaderShell] 首帧后会调用 `load()` 恢复上次状态）；
/// 4. 交给 [_ReaderRoot]（退出时关闭运行时，并限时 flush/close 日志实例）；
///    [AgentIntegrationController.init] 在 [_ReaderRoot] 首帧后异步执行，
///    默认关闭时不监听任何端口。
void main() {
  final logging = readerEntryLogging;
  logging.capture.runGuarded(() {
    WidgetsFlutterBinding.ensureInitialized();
    logging.capture.install();
    runApp(BootstrapApp(logging: logging));
  });
}

/// 进程级入口日志装配：持有全局异常捕获器与日志引导，供 [main] 与启动壳共享。
final ReaderEntryLogging readerEntryLogging = ReaderEntryLogging();

/// 入口日志装配与生命周期（入口独占日志实例的启动/刷新/关闭权）。
///
/// - 构造时把 [LoggingBootstrap.logger] 注入 [GlobalErrorCapture.logger]：
///   首帧前的异常只经引导实例进入有界内存缓存，不读盘、不写文件；
/// - [startAfterFirstFrame] 首帧后调用且只执行一次：先 `start()` 恢复授权、
///   构建 sink 并回放早期缓存，再发出 `APP_STARTED`；
/// - [flushWithTimeout]（进入后台）与 [closeWithTimeout]（退出/卸载）限时执行，
///   超时或失败不阻塞退出、不向业务抛出；[closeWithTimeout] 幂等；
/// - 启动装配失败经 [recordBootFailure] 记录 `BOOT_FAILED`，不带原始异常文本。
class ReaderEntryLogging {
  ReaderEntryLogging({
    LoggingBootstrap? bootstrap,
    GlobalErrorCapture? capture,
    this.timeout = defaultTimeout,
  }) : bootstrap = bootstrap ?? LoggingBootstrap(),
       capture = capture ?? GlobalErrorCapture() {
    this.capture.logger = this.bootstrap.logger;
  }

  /// 退出/后台 flush 的默认限时。
  static const Duration defaultTimeout = Duration(seconds: 2);

  final LoggingBootstrap bootstrap;
  final GlobalErrorCapture capture;
  final Duration timeout;

  Future<void>? _firstFrameFuture;
  Future<void>? _closeFuture;

  /// 首帧后调用：读取授权、装配落盘并回放早期缓存，随后发出 `APP_STARTED`。
  ///
  /// 幂等：重复调用（含启动失败后的重试）共享同一结果，不重复启动或发出事件。
  Future<void> startAfterFirstFrame() =>
      _firstFrameFuture ??= _startAfterFirstFrame();

  Future<void> _startAfterFirstFrame() async {
    try {
      await bootstrap.start();
    } on Object {
      // 日志装配失败不得阻塞启动流程（随后按 OFF 行为丢弃事件）。
    }
    try {
      bootstrap.logger.emit(
        LogEvent.appStarted(platform: _currentLogPlatform()),
      );
    } on Object {
      // 日志失败不影响启动。
    }
  }

  /// 应用进入后台：限时刷新已入队事件，不关闭记录器（回到前台仍可记录）。
  Future<void> flushWithTimeout() => _bounded(bootstrap.flush);

  /// 退出/卸载：限时关闭日志实例（内部先 flush）；重复调用共享同一结果。
  Future<void> closeWithTimeout() =>
      _closeFuture ??= _bounded(bootstrap.close);

  Future<void> _bounded(Future<void> Function() action) async {
    try {
      await action().timeout(timeout);
    } on Object {
      // 超时或关闭失败不阻塞退出、不向业务抛出。
    }
  }

  /// 记录启动装配失败：`BOOT_FAILED` / `error` + 固定分类；不写异常文本/堆栈。
  void recordBootFailure(Object error) {
    try {
      capture.logger.emit(
        LogEvent.bootFailed(
          level: LogLevel.error,
          errorCategory: classifyErrorCategory(error),
          platform: _currentLogPlatform(),
        ),
      );
    } on Object {
      // 日志失败不影响错误页展示与重试。
    }
  }
}

/// 当前进程运行平台 → 日志契约枚举；无法识别时保守为 `unknown`。
LogPlatform _currentLogPlatform() {
  if (Platform.isAndroid) return LogPlatform.android;
  if (Platform.isIOS) return LogPlatform.ios;
  if (Platform.isWindows) return LogPlatform.windows;
  if (Platform.isMacOS) return LogPlatform.macos;
  if (Platform.isLinux) return LogPlatform.linux;
  return LogPlatform.unknown;
}

/// 启动装配壳：先展示加载页，首帧后异步装配运行时与控制器。
class BootstrapApp extends StatefulWidget {
  const BootstrapApp({super.key, required this.logging});

  /// 入口日志装配：启动壳与运行时装配共享同一 logger 实例。
  final ReaderEntryLogging logging;

  @override
  State<BootstrapApp> createState() => _BootstrapAppState();
}

class _BootstrapAppState extends State<BootstrapApp> {
  bool _loading = true;
  Object? _error;
  AppRuntime? _runtime;
  ReaderController? _readerController;
  SourceImportService? _importService;
  AgentIntegrationController? _agentController;
  AppUpdateRuntime? _appUpdateRuntime;
  KeepAliveController? _keepAliveController;
  ReaderDownloadManager? _downloadManager;
  ReaderDownloadStore? _downloadStore;
  ReaderImageService? _imageService;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_startLoggingThenBootstrap());
    });
  }

  /// 首帧后：先恢复日志授权并发 `APP_STARTED`，再装配运行时；重试只重跑装配。
  Future<void> _startLoggingThenBootstrap() async {
    await widget.logging.startAfterFirstFrame();
    if (!mounted) return;
    await _bootstrap();
  }

  @override
  void dispose() {
    // 入口独占日志实例的关闭权：启动壳卸载时兜底限时关闭（幂等）。
    unawaited(widget.logging.closeWithTimeout());
    super.dispose();
  }

  Future<void> _bootstrap() async {
    if (!mounted) return;
    if (!_loading || _error != null) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    AppRuntime? runtime;
    AppUpdateRuntime? appUpdateRuntime;
    KeepAliveController? keepAliveController;
    ReaderDownloadManager? downloadManager;
    ReaderDownloadStore? downloadStoreRef;
    try {
      // Android 使用随 APK 的内嵌运行时，不加载 Windows 运行时清单。
      final manifest = Platform.isAndroid ? null : await _loadRuntimeManifest();
      runtime = await AppRuntime.create(
        runtimeManifest: manifest,
        // 人机验证宿主通过这个 key 在全局 Navigator 上弹出验证窗口。
        navigatorKey: appNavigatorKey,
        // 生产装配显式启用 worker 求值：书源 JS 超时/取消可强制终止 worker
        // isolate，不阻塞主 isolate；测试不传配置即保持 inProcess。
        // 统一 logger 由入口日志装配注入，运行时与装配链共享同一实例。
        config: AppServicesConfig(
          jsEvaluationMode: JsEvaluationMode.worker,
          logger: widget.logging.bootstrap.logger,
        ),
      );
      final storage = await FileReaderStorage.createDefault();
      final controller = ReaderController(
        storage: storage,
        services: runtime.services,
        // 仅 WiFi 预加载门控：Android 走 legado/network_type 原生通道，
        // 其它平台与检测失败一律放行（fail-open）。
        isWifiOrUnknown: const NetworkTypeProbe().isWifiOrUnknown,
      );
      // 统一图片服务（全应用单例）：可淘汰层上限取设置 imageCacheMaxBytes
      // （默认 512 MiB）+ 按 bookHash 作用域固定的离线层（配额取设置
      // imagePinnedMaxBytes，默认 1 GiB）。
      final imageCache = ReaderImageCache(
        maxBytes: controller.settings.imageCacheMaxBytes,
      );
      final offlineStore = ReaderImageOfflineStore(
        maxBytes: controller.settings.imagePinnedMaxBytes,
      );
      final imageService = ReaderImageService(
        evictableCache: imageCache,
        offlineStore: offlineStore,
      );
      // 缓存上限热生效：设置加载完成与每次更新（updateSettings 会 notify）
      // 后同步到两个缓存层。可淘汰层调低上限时立即按新上限淘汰最旧文件；
      // 离线固定层只影响之后的 pin 判定，已有离线图不删除。
      void syncCacheLimits() {
        final settings = controller.settings;
        if (imageCache.maxBytes != settings.imageCacheMaxBytes) {
          imageCache.maxBytes = settings.imageCacheMaxBytes;
          unawaited(imageCache.trimToLimit());
        }
        if (offlineStore.maxBytes != settings.imagePinnedMaxBytes) {
          offlineStore.maxBytes = settings.imagePinnedMaxBytes;
        }
      }

      controller.addListener(syncCacheLimits);
      // 图片预取接入：正文预取成功后按 preloadImageCount 低优先级预取章节
      // 图片到可淘汰层（ReaderContentRepository 默认不预取，需在此接线）。
      controller.content.imageService = imageService;
      // 整本下载管理器（全应用单例）：与阅读器共用同一存储与内容仓库，
      // 图片走统一的离线固定层；设置实时读取（含图开关 / 图片并发数）。
      final downloadStore = ReaderDownloadStore(storage: storage);
      final manager = ReaderDownloadManager(
        content: controller.content,
        store: downloadStore,
        bridge: ReaderDownloadBridge(),
        imageService: imageService,
        settingsOf: () => controller.settings,
        // 缓存占用统计（供缓存管理页）：与图片服务、存储共用同一实例。
        cacheStats: ReaderCacheStatsService(
          imageCache: imageCache,
          offlineStore: offlineStore,
          storage: storage,
        ),
      );
      controller.downloadRunning = manager.isDownloading;
      controller.content.isDownloadingBook = manager.isDownloading;
      downloadManager = manager;
      downloadStoreRef = downloadStore;
      final importService = SourceImportService(runtime.services);
      final agentController = AgentIntegrationController(
        host: ServiceHostAgentHost(runtime.host),
        credentials: runtime.credentials,
        draftService: runtime.draftService,
        repository: runtime.services.repository,
        storage: storage,
        onSourcesChanged: controller.reloadShelf,
        embeddedAgentHost: runtime.embeddedAgentHost,
        runtimeManifest: runtime.runtimeManifest,
        runtimeLocator: runtime.runtimeLocator,
        runtimeInstaller: runtime.runtimeInstaller,
        agentSessionStore: runtime.agentSessionStore,
        agentHostConfigStore: runtime.agentHostConfigStore,
        modelCredentialsStore: runtime.modelCredentialsStore,
        agentHostLayout: runtime.agentHostLayout,
      );
      // 后台保活控制器：原生服务按平台选择，手动开关复用阅读端本地存储。
      final keepAlive = KeepAliveController(
        service: createKeepAliveService(),
        storage: storage,
      );
      keepAliveController = keepAlive;
      appUpdateRuntime = await AppUpdateRuntime.create();
      if (!mounted) {
        appUpdateRuntime?.dispose();
        keepAlive.dispose();
        downloadManager.dispose();
        agentController.dispose();
        controller.dispose();
        await _closeQuietly(runtime);
        return;
      }
      setState(() {
        _runtime = runtime;
        _readerController = controller;
        _importService = importService;
        _agentController = agentController;
        _appUpdateRuntime = appUpdateRuntime;
        _keepAliveController = keepAlive;
        _downloadManager = downloadManager;
        _downloadStore = downloadStoreRef;
        _imageService = imageService;
        _loading = false;
        _error = null;
      });
      // 恢复保活开关与原生状态不阻塞首帧。
      unawaited(_loadKeepAlive(keepAlive));
    } catch (error, stack) {
      debugPrint('启动失败: $error\n$stack');
      // 启动装配失败：经捕获器现有 logger 记录 BOOT_FAILED（固定分类，不带文本）。
      widget.logging.recordBootFailure(error);
      appUpdateRuntime?.dispose();
      keepAliveController?.dispose();
      downloadManager?.dispose();
      // runtime 已创建但后续步骤失败：先关闭已建运行时，避免泄漏。
      if (runtime != null) {
        await _closeQuietly(runtime);
      }
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error;
          _appUpdateRuntime = null;
          _keepAliveController = null;
        });
      }
    }
  }

  /// 启动后恢复后台保活状态；任何失败只记录，不影响应用启动。
  static Future<void> _loadKeepAlive(KeepAliveController controller) async {
    try {
      await controller.load();
    } catch (error, stack) {
      debugPrint('恢复后台保活状态失败: $error\n$stack');
    }
  }

  /// 读取打包的内嵌 Agent 运行时清单（仅桌面平台调用；Android 不加载）。
  ///
  /// 缺失或解析失败时返回 null（应用仍可启动；内嵌模式会提示缺少运行时清单）。
  static Future<AgentRuntimeManifest?> _loadRuntimeManifest() async {
    try {
      final text = await rootBundle.loadString(
        'assets/dsh/runtime-manifest.json',
      );
      return AgentRuntimeManifest.parse(text);
    } catch (error, stack) {
      debugPrint('读取内嵌 Agent 运行时清单失败: $error\n$stack');
      return null;
    }
  }

  static Future<void> _closeQuietly(AppRuntime runtime) async {
    try {
      await runtime.close();
    } catch (error, stack) {
      debugPrint('关闭运行时失败: $error\n$stack');
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) {
      return StartupFailureApp(onRetry: _bootstrap);
    }
    final runtime = _runtime;
    final controller = _readerController;
    final importService = _importService;
    final agentController = _agentController;
    if (runtime == null ||
        controller == null ||
        importService == null ||
        agentController == null) {
      return MaterialApp(
        title: '映想 · legado-cross',
        debugShowCheckedModeBanner: false,
        theme: buildShelfTheme(),
        home: const Scaffold(
          backgroundColor: ShelfPalette.bgDeep,
          body: ShelfSplash(),
        ),
      );
    }
    return _ReaderRoot(
      runtime: runtime,
      controller: controller,
      downloadManager: _downloadManager,
      downloadStore: _downloadStore,
      agentController: agentController,
      appUpdateRuntime: _appUpdateRuntime,
      keepAliveController: _keepAliveController,
      logging: widget.logging,
      child: ReaderApp(
        controller: controller,
        importService: importService,
        agentController: agentController,
        navigatorKey: appNavigatorKey,
        appUpdateManager: _appUpdateRuntime?.manager,
        appUpdateScheduler: _appUpdateRuntime?.scheduler,
        downloadManager: _downloadManager,
        keepAliveController: _keepAliveController,
        imageService: _imageService,
        // 「浏览器」tab（主导航第 5 项）：运行时装配的浏览器工具服务与 App 侧 Cookie 存储。
        browser: runtime.services.browser,
        cookieStore: runtime.services.cookieStore,
      ),
    );
  }
}

/// 阅读 App 自身更新运行时：更新管理器 + 自动检查调度器。
///
/// 仅 Android / Windows 有更新服务；其它平台或创建失败（应用支持目录不可用、
/// 平台通道缺失等）返回 null，书架不显示更新入口，应用其余功能照常启动。
class AppUpdateRuntime {
  AppUpdateRuntime._(this.manager, this.scheduler);

  static Future<AppUpdateRuntime?> create() async {
    try {
      final service = createAppUpdateService();
      if (service == null) return null;
      final supportDir = await getApplicationSupportDirectory();
      final store = AppUpdateStore(supportDir: supportDir);
      late final AppUpdateManager manager;
      manager = AppUpdateManager(
        service: service,
        store: store,
        // Windows 用服务的外链通道打开下载页；Android 走管理器默认的系统外链。
        openReleasePageHandler: service.platform == AppUpdatePlatform.windows
            ? (uri) async {
                final release = manager.release;
                if (release == null) return;
                await service.openDownload(release);
              }
            : null,
      );
      return AppUpdateRuntime._(manager, AppUpdateScheduler(manager: manager));
    } catch (error, stack) {
      debugPrint('创建应用更新运行时失败: $error\n$stack');
      return null;
    }
  }

  final AppUpdateManager manager;
  final AppUpdateScheduler scheduler;

  /// 停止调度器并释放管理器；已排队的持久化写入由管理器自行完成。
  void dispose() {
    scheduler.dispose();
    manager.dispose();
  }
}

/// 正式退出编排：先同步封锁启动，再等待所有者关闭运行时；重复请求共享结果。
/// 注入关闭函数使测试无需启动进程即可覆盖关窗期间的在途任务。
class ReaderRuntimeShutdown {
  ReaderRuntimeShutdown({required this.closeRuntime, this.agentController});

  final Future<void> Function() closeRuntime;
  final AgentIntegrationController? agentController;
  Future<void>? _closeFuture;

  Future<void> close() {
    agentController?.prepareForShutdown();
    return _closeFuture ??= _close();
  }

  Future<void> _close() async {
    try {
      await closeRuntime();
    } catch (error, stack) {
      debugPrint('关闭运行时失败: $error\n$stack');
    }
  }
}

/// 应用根：持有 [AppRuntime]，在系统退出请求或 dispose 时关闭运行时。
class _ReaderRoot extends StatefulWidget {
  const _ReaderRoot({
    required this.runtime,
    this.controller,
    this.downloadManager,
    this.downloadStore,
    required this.child,
    this.agentController,
    this.appUpdateRuntime,
    this.keepAliveController,
    required this.logging,
  });

  final AppRuntime runtime;

  /// 阅读器状态控制器：用于启动后恢复整本下载状态（不会重复加载）。
  final ReaderController? controller;

  /// 整本下载管理器（随本节点释放）。
  final ReaderDownloadManager? downloadManager;

  /// 整本下载状态存储：启动时用于迁移旧版 `book_downloads.json`。
  final ReaderDownloadStore? downloadStore;
  final AgentIntegrationController? agentController;
  final AppUpdateRuntime? appUpdateRuntime;
  final KeepAliveController? keepAliveController;

  /// 入口日志装配：退出/暂停时限时 flush/close（入口独占关闭权，幂等）。
  final ReaderEntryLogging logging;
  final Widget child;

  @override
  State<_ReaderRoot> createState() => _ReaderRootState();
}

class _ReaderRootState extends State<_ReaderRoot> {
  late final AppLifecycleListener _lifecycle;
  late final ReaderRuntimeShutdown _shutdown;
  KeepAliveBindings? _keepAliveBindings;

  @override
  void initState() {
    super.initState();
    _shutdown = ReaderRuntimeShutdown(
      closeRuntime: widget.runtime.close,
      agentController: widget.agentController,
    );
    _keepAliveBindings = _buildKeepAliveBindings();
    _lifecycle = AppLifecycleListener(
      onExitRequested: _handleExitRequested,
      onResume: _handleResume,
      onPause: _handlePause,
    );
    // 首帧后再初始化 Agent 接入（读取开关、必要时启动本地服务、刷新草案），
    // 不阻塞启动；初始化前控制器保持默认状态（enabled=false、草案为空）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_initAgent());
      unawaited(_initAppUpdate());
      _keepAliveBindings?.attach();
      unawaited(_initDownload());
    });
  }

  /// 建立后台保活租约绑定：应用更新、Agent 安装与 Agent 宿主运行期活动。
  KeepAliveBindings? _buildKeepAliveBindings() {
    final controller = widget.keepAliveController;
    if (controller == null) return null;
    final manager = widget.appUpdateRuntime?.manager;
    final agent = widget.agentController;
    final sources = <KeepAliveLeaseSource>[
      if (manager != null)
        KeepAliveLeaseSource(
          lease: 'app_update',
          listenable: manager,
          isActive: () =>
              manager.isBusy ||
              (manager.isRetryWaiting && manager.hasDownloadedRelease),
        ),
      if (agent != null) ...<KeepAliveLeaseSource>[
        KeepAliveLeaseSource(
          lease: 'agent_install',
          listenable: agent,
          isActive: () => agent.installingRuntime || agent.updateBusy,
        ),
        KeepAliveLeaseSource(
          lease: 'agent_host',
          listenable: agent,
          isActive: () =>
              agent.embeddedReady || agent.mcpRunning || agent.debugWsRunning,
        ),
      ],
    ];
    if (sources.isEmpty) return null;
    return KeepAliveBindings(controller: controller, sources: sources);
  }

  Future<void> _initAgent() async {
    final controller = widget.agentController;
    if (controller == null || !mounted || controller.initialized) return;
    try {
      await controller.init();
    } catch (error, stack) {
      debugPrint('初始化 Agent 接入失败: $error\n$stack');
    }
  }

  /// 首帧后异步恢复更新状态并启动自动检查（延迟首检 + 24h 周期）。
  Future<void> _initAppUpdate() async {
    final runtime = widget.appUpdateRuntime;
    if (runtime == null || !mounted) return;
    try {
      await runtime.manager.initialize();
      if (!mounted) return;
      runtime.scheduler.start();
    } catch (error, stack) {
      debugPrint('初始化应用更新失败: $error\n$stack');
    }
  }

  /// 首帧后异步恢复整本下载状态：上次退出时仍在运行的任务降级为暂停，
  /// 等用户手动继续（不自动联网抓取）。
  Future<void> _initDownload() async {
    final manager = widget.downloadManager;
    final controller = widget.controller;
    if (manager == null || controller == null || !mounted) return;
    try {
      await _migrateLegacyDownloads();
      await controller.load();
      if (!mounted) return;
      await manager.restore(controller.books);
    } catch (error, stack) {
      debugPrint('恢复整本下载状态失败: $error\n$stack');
    }
  }

  /// 一次性迁移旧版阅读页内置下载器留下的 `book_downloads.json`；失败不阻塞
  /// 启动，也不影响随后的下载状态恢复。
  Future<void> _migrateLegacyDownloads() async {
    final store = widget.downloadStore;
    if (store == null) return;
    try {
      final supportDir = await getApplicationSupportDirectory();
      final result = await migrateLegacyBookDownloads(
        supportDir: supportDir,
        store: store,
      );
      if (result.migrated.isNotEmpty || result.skipped.isNotEmpty) {
        debugPrint(
          '旧版下载记录迁移：新增 ${result.migrated.length} 本，'
          '跳过 ${result.skipped.length} 本，失败 ${result.failed.length} 本',
        );
      }
    } catch (error, stack) {
      debugPrint('迁移旧版下载记录失败: $error\n$stack');
    }
  }

  /// 应用回到前台：通知调度器按需自动检查（内部有 24h 节流与忙碌跳过）。
  void _handleResume() {
    widget.appUpdateRuntime?.scheduler.onAppResumed();
    unawaited(_refreshKeepAlive());
  }

  /// 回到前台时先查原生状态再对齐启停，避免本地状态过期。
  Future<void> _refreshKeepAlive() async {
    final controller = widget.keepAliveController;
    if (controller == null) return;
    await controller.refreshStatus();
    await controller.reconcile();
  }

  /// 应用进入后台：限时 flush 已入队日志事件（不关闭记录器）。
  void _handlePause() {
    unawaited(widget.logging.flushWithTimeout());
  }

  Future<AppExitResponse> _handleExitRequested() async {
    // 退出前先释放运行期租约，再 await 对齐一次启停，确保原生保活服务
    // 收到 stop 而不是随进程一起被回收。
    _keepAliveBindings?.detach();
    final keepAlive = widget.keepAliveController;
    if (keepAlive != null) {
      try {
        // 退出路径不能被原生通道阻塞：超时后继续关闭运行时。
        await keepAlive
            .reconcile()
            .timeout(const Duration(seconds: 2), onTimeout: () {});
      } catch (error, stack) {
        debugPrint('退出前同步后台保活失败: $error\n$stack');
      }
    }
    await _shutdown.close();
    await widget.logging.closeWithTimeout();
    return AppExitResponse.exit;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(_shutdown.close());
    _keepAliveBindings?.detach();
    unawaited(widget.logging.closeWithTimeout());
    widget.agentController?.dispose();
    widget.appUpdateRuntime?.dispose();
    widget.downloadManager?.dispose();
    widget.keepAliveController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 启动失败页回显的固定错误码（契约 6.5：不回显原始异常文本、堆栈或路径）。
const String startupFailureCode = 'BOOT_FAILED';

/// 启动失败页：只展示固定错误码与清理说明，提供重新装配的重试按钮。
class StartupFailureApp extends StatefulWidget {
  const StartupFailureApp({super.key, required this.onRetry});

  final Future<void> Function() onRetry;

  @override
  State<StartupFailureApp> createState() => _StartupFailureAppState();
}

class _StartupFailureAppState extends State<StartupFailureApp> {
  bool _retrying = false;

  Future<void> _retry() async {
    if (_retrying) return;
    setState(() => _retrying = true);
    try {
      await widget.onRetry();
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '启动失败',
      home: Scaffold(
        appBar: AppBar(title: const Text('启动失败')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Text('本地数据或服务初始化失败，请检查存储权限后重试。'),
                const SizedBox(height: 12),
                const Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: <Widget>[
                    Text('错误码'),
                    SelectableText(startupFailureCode),
                  ],
                ),
                const SizedBox(height: 12),
                const Text('已清理本次启动创建的运行时资源。书架、下载和设置均已保留。'),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _retrying ? null : _retry,
                  child: Text(_retrying ? '正在重试…' : '重试'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
