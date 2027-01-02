import 'dart:async';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../core/models/book_source.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../services/app_update/app_update_manager.dart';
import '../../../services/app_update/app_update_scheduler.dart';
import '../../../services/keep_alive/keep_alive_controller.dart';
import '../../logs/presentation/logs_page_route.dart';
import '../application/agent_integration_controller.dart';
import '../data/reader_controller.dart';
import '../data/reader_models.dart';
import '../data/source_import_service.dart';
import 'add_source_dialog.dart';
import 'book_cover.dart';
import 'reader_cache_management_page.dart';
import 'reader_theme.dart';
import 'region_status.dart';
import 'settings_page.dart' show SettingsEntrySource, SettingsGroupId;
import 'settings_route.dart';
import 'shelf_components.dart';
import 'sidebar_navigation.dart';
import 'source_log_sheet.dart';

/// 打开书籍回调；[restart] 为 true 表示从第一章开头重新阅读。
typedef OpenBookCallback = void Function(BookshelfBook book, {bool restart});

typedef ShelfOpenDetailCallback = void Function(
  BookshelfBook book, {
  required bool openSourcePicker,
});

/// 书源管理返回后重新读取书源名称和分组。
typedef ShelfOpenSourcesCallback = FutureOr<void> Function();

/// 书架页，支持按阅读状态、书源分组和本地书目文字筛选。
class ShelfPage extends StatefulWidget {
  const ShelfPage({
    super.key,
    required this.controller,
    required this.importService,
    required this.onOpenBook,
    this.agentController,
    this.appUpdateManager,
    this.appUpdateScheduler,
    this.keepAliveController,
    this.cacheStatsReader,
    this.clearEvictableCache,
    this.onOpenDiscover,
    this.onOpenSearch,
    this.onOpenSources,
    this.onOpenAssistant,
    this.onOpenDetail,
    this.onImportSources,
    this.isActive = true,
  });

  /// 当前 tab 是否处于激活状态（壳层 IndexedStack 的当前子页）。
  ///
  /// 隐藏时保留本页查找状态，但不拦截系统返回、不抢键盘焦点与快捷键。
  final bool isActive;

  final ReaderController controller;
  final SourceImportService importService;
  final OpenBookCallback onOpenBook;
  final VoidCallback? onOpenDiscover;
  final VoidCallback? onOpenSearch;
  final ShelfOpenSourcesCallback? onOpenSources;

  /// 打开「AI 助手」标签页的回调；为 null 时手机底栏与桌面侧栏不显示该入口。
  final VoidCallback? onOpenAssistant;
  final ShelfOpenDetailCallback? onOpenDetail;

  /// 打开「添加书源」入口的回调；由壳层注入时负责弹出添加书源对话框、
  /// 切换到目标源发现页并同步刷新。未注入时保留书架本地导入弹窗行为。
  /// 与 [onOpenSources]（去书源管理）不是同一语义。
  final Future<void> Function(BuildContext context)? onImportSources;

  /// Agent 接入控制器；为 null 时不显示 Agent 接入入口。
  final AgentIntegrationController? agentController;

  /// 阅读 App 自身更新管理器；为 null 时不显示更新入口（测试可不注入）。
  final AppUpdateManager? appUpdateManager;

  /// 更新调度器；应用恢复时通知它检查是否到点自动检查（测试可不注入）。
  final AppUpdateScheduler? appUpdateScheduler;

  /// 后台保活控制器；为 null 时设置页「后台保活」分组显示未接入说明。
  final KeepAliveController? keepAliveController;

  /// 缓存占用读取回调（壳层注入 `ReaderDownloadManager.cacheStats`）；
  /// 为 null 时不显示缓存管理入口（保持既有组装与测试不变）。
  final ReaderCacheStatsReader? cacheStatsReader;

  /// 清理可淘汰图片缓存（壳层注入 `ReaderImageCache.clear`）；为 null 时清理按钮禁用。
  final Future<void> Function()? clearEvictableCache;

  @override
  State<ShelfPage> createState() => _ShelfPageState();
}

class _ShelfPageState extends State<ShelfPage> with WidgetsBindingObserver {
  ShelfFilter _filter = ShelfFilter.all;
  String? _sourceGroup;
  Map<String, BookSource> _sources = const {};
  int _sourceRequest = 0;
  final _shelfSearch = TextEditingController();
  final _shelfSearchFocus = FocusNode(debugLabel: '书架内查找');
  final _shelfSearchButtonFocus = FocusNode(debugLabel: '书架内查找入口');
  final _shelfMenuFocus = FocusNode(debugLabel: '书架顶栏菜单入口');
  bool _showShelfSearch = false;
  bool _listLayout = false;
  bool _busy = false;

  /// 书架本地操作日志：只记录书源快照读取，不发起网络请求。
  ///
  /// 统一日志记录器取自装配后的服务。
  late final SourceOperationLog _log = SourceOperationLog(
    logger: widget.importService.services.logger,
  );

  /// 注入的导入书源回调是否正在进行，防止连点重复弹出。
  bool _importingSources = false;

  /// 离线可读章节数（null 表示尚未统计完成）。
  int? _offlineChapters;

  /// 上一次的书架签名，用于只在书架变化时刷新离线统计。
  String? _shelfSignature;

  /// 书架悬浮抽屉控制器：顶栏菜单按钮与抽屉内「收起」共用。
  final ModuSidebarController _sidebarController = ModuSidebarController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_onControllerChanged);
    _shelfSignature = _signatureOf(widget.controller.books);
    unawaited(_refreshOfflineCount());
    unawaited(_refreshSources());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 应用从后台恢复时刷新一次草案：Agent 可能在后台创建/调试了草案。
    if (state == AppLifecycleState.resumed) {
      unawaited(widget.agentController?.refreshDrafts());
      unawaited(_refreshSources());
      widget.appUpdateScheduler?.onAppResumed();
    }
  }

  @override
  void didUpdateWidget(covariant ShelfPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _shelfSignature = _signatureOf(widget.controller.books);
      unawaited(_refreshOfflineCount());
    }
    if (oldWidget.importService != widget.importService) {
      _sources = const {};
      unawaited(_refreshSources());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_onControllerChanged);
    _shelfSearch.dispose();
    _shelfSearchFocus.dispose();
    _shelfSearchButtonFocus.dispose();
    _shelfMenuFocus.dispose();
    _log.dispose();
    _sidebarController.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // 数据刷新
  // -------------------------------------------------------------------------

  static String _signatureOf(List<BookshelfBook> books) =>
      books.map((book) => '${book.id}|${book.sourceUrl}').join('\n');

  void _onControllerChanged() {
    final signature = _signatureOf(widget.controller.books);
    if (signature == _shelfSignature) return;
    _shelfSignature = signature;
    unawaited(_refreshOfflineCount());
    unawaited(_refreshSources());
  }

  Future<void> _refreshOfflineCount() async {
    final controller = widget.controller;
    final signature = _shelfSignature;
    try {
      final count = await controller.offlineChapterCount();
      if (!mounted ||
          controller != widget.controller ||
          signature != _shelfSignature ||
          count == _offlineChapters) {
        return;
      }
      setState(() => _offlineChapters = count);
    } catch (_) {
      // 离线统计只用于展示，读取失败时保持原值即可。
    }
  }

  Future<void> _refreshSources() async {
    final request = ++_sourceRequest;
    try {
      final sources = await _log.run(
        '书源读取',
        () => widget.importService.services.repository.getAll(),
      );
      if (!mounted || request != _sourceRequest) return;
      setState(
        () => _sources = {
          for (final source in sources) source.sourceKey.trim(): source,
        },
      );
    } catch (_) {
      // 书源库暂时不可读时先展示书架快照；失败类别已由本地操作日志记录。
    }
  }

  Set<String> _groupsOf(BookSource? source) => {
    ...splitBookSourceGroups(source?.bookSourceGroup),
  };

  String _sourceNameOf(BookshelfBook book) {
    // book.sourceUrl 为来源键 sourceKey（旧书源即 bookSourceUrl）。
    final source = _sources[book.sourceUrl.trim()];
    final name = source?.bookSourceName.trim();
    if (name != null && name.isNotEmpty) return name;
    if (book.sourceName.trim().isNotEmpty) return book.sourceName.trim();
    // 仅真实 bookSourceUrl 可辨认时展示网址；内部键缺失时展示缺源文案。
    return sourceFallbackLabel(source?.bookSourceUrl, book.sourceUrl);
  }

  bool _matchesShelfQuery(BookshelfBook book, String query) =>
      query.isEmpty ||
      [
        book.title,
        book.author,
        _sourceNameOf(book),
      ].any((text) => text.toLowerCase().contains(query));

  // -------------------------------------------------------------------------
  // 动作
  // -------------------------------------------------------------------------

  void _showSnack(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: const TextStyle(color: ShelfPalette.text, fontSize: 13.5),
        ),
        backgroundColor: ShelfPalette.surfaceHighest,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  void _onFilterChanged(ShelfFilter filter) {
    if (_filter == filter) return;
    setState(() => _filter = filter);
  }

  void _clearFilters() {
    setState(() {
      _filter = ShelfFilter.all;
      _sourceGroup = null;
      _shelfSearch.clear();
    });
    _shelfSearchButtonFocus.requestFocus();
  }

  Future<void> _onOpenSources() async {
    final open = widget.onOpenSources;
    if (open == null) return;
    try {
      await open();
      if (mounted) await _refreshSources();
    } catch (_) {
      if (mounted) _showSnack('无法打开书源管理，请重试。');
    }
  }

  /// 收起移动档悬浮抽屉（桌面常驻侧栏不参与，避免把展开侧栏收成图标栏）。
  void _closeDrawerIfOverlay() {
    if (!mounted) return;
    if (MediaQuery.sizeOf(context).width < 1200) _sidebarController.close();
  }

  /// 打开统一设置路由：快捷入口直达指定分组，[source] 决定关闭后的返回去向。
  Future<void> _openSettingsRoute({
    SettingsGroupId? group,
    SettingsEntrySource source = SettingsEntrySource.shelf,
  }) async {
    _closeDrawerIfOverlay();
    final controller = widget.controller;
    final cacheLabel = await _loadCacheLabel();
    if (!mounted) return;
    await openSettingsRoute(
      context,
      config: SettingsRouteConfig(
        settings: controller.settings,
        onSettingsChanged: (next) => unawaited(controller.updateSettings(next)),
        // 设置页路由不随书架重建：直接监听控制器并读取最新设置，保证预加载
        // 章数、夜间模式等改完即在页内显示新值（与壳层入口保持一致）。
        settingsListenable: controller,
        settingsReader: () => controller.settings,
        agentController: widget.agentController,
        appUpdateManager: widget.appUpdateManager,
        keepAliveController: widget.keepAliveController,
        cacheLabel: cacheLabel,
        // 管理页返回后入口行重读摘要：清理可淘汰缓存后摘要不再停留旧占用。
        cacheLabelReader: _loadCacheLabel,
        onOpenCache: widget.cacheStatsReader == null
            ? null
            : _openCacheManagement,
        onOpenLogs: _openLogs,
      ),
      group: group,
      source: source,
      hand: controller.settings.sidebarHand,
    );
  }

  /// 打开「日志与诊断」页：与壳层入口同一接线（统一 logger、当前版本、能力位）。
  Future<void> _openLogs() {
    return openLogsPage(
      context,
      logger: widget.controller.content.services?.logger,
      appVersion: widget.appUpdateManager?.currentVersion?.toString(),
      capabilities: PlatformCapabilities.current,
    );
  }

  /// 读取缓存占用摘要：未注入统计回调时为 null，读取失败显示「读取失败」。
  Future<String?> _loadCacheLabel() async {
    final reader = widget.cacheStatsReader;
    if (reader == null) return null;
    try {
      final stats = await reader();
      return formatReaderCacheBytes(stats.totalBytes);
    } catch (_) {
      return '读取失败';
    }
  }

  /// 打开缓存管理页：只清理可淘汰图片缓存（固定保留 / 按书清理本期不做）。
  Future<void> _openCacheManagement() async {
    final reader = widget.cacheStatsReader;
    if (reader == null || !mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ReaderCacheManagementPage(
          statsReader: reader,
          settingsReader: () => widget.controller.settings,
          clearEvictable: widget.clearEvictableCache,
        ),
      ),
    );
  }

  /// 点击应用更新入口：进入统一设置「应用更新」组。
  Future<void> _onCheckAppUpdate() async {
    await _openSettingsRoute(group: SettingsGroupId.appUpdate);
  }

  /// 更新入口的视觉状态：角标、下载进度与一行状态说明。
  ({bool badge, double? progress, String? status}) _appUpdateEntryState(
    AppUpdateManager manager,
  ) {
    switch (manager.phase) {
      case AppUpdateManagerPhase.idle:
      case AppUpdateManagerPhase.upToDate:
      case AppUpdateManagerPhase.cancelled:
        return (badge: false, progress: null, status: null);
      case AppUpdateManagerPhase.checking:
        return (badge: false, progress: null, status: '正在检查更新…');
      case AppUpdateManagerPhase.available:
        return (badge: true, progress: null, status: '发现新版本');
      case AppUpdateManagerPhase.downloading:
        final percent = (manager.progress * 100).round().clamp(0, 100);
        return (
          badge: false,
          progress: manager.progress,
          status: '正在下载 $percent%',
        );
      case AppUpdateManagerPhase.verifying:
        return (badge: false, progress: 1, status: '正在校验更新…');
      case AppUpdateManagerPhase.readyToInstall:
        return (badge: true, progress: null, status: '下载完成，可安装');
      case AppUpdateManagerPhase.installing:
        return (badge: false, progress: null, status: '正在打开安装器…');
      case AppUpdateManagerPhase.permissionRequired:
        return (badge: false, progress: null, status: '需要安装权限');
      case AppUpdateManagerPhase.installerOpened:
        return (badge: false, progress: null, status: '已交给系统安装');
      case AppUpdateManagerPhase.restarting:
        return (badge: false, progress: null, status: '正在重启应用…');
      case AppUpdateManagerPhase.retryWaiting:
        final attempt = manager.retryCount < 1 ? 1 : manager.retryCount;
        return (
          badge: false,
          progress: null,
          status: '第 $attempt/${manager.maxRetries} 次重试',
        );
      case AppUpdateManagerPhase.failed:
        return (badge: true, progress: null, status: '更新失败，点击重试');
      case AppUpdateManagerPhase.openingReleasePage:
        return (badge: false, progress: null, status: '正在打开下载页面…');
      case AppUpdateManagerPhase.releasePageOpened:
        return (badge: false, progress: null, status: '已打开下载页面');
    }
  }

  Future<void> _onAddDemo() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final added = await widget.controller.addDemoBooks();
      if (!mounted) return;
      _showSnack(added > 0 ? '已加入 $added 本演示书籍，断网也能读。' : '演示书籍已经在书架上了，直接点开读吧。');
    } catch (_) {
      if (!mounted) return;
      _showSnack('加入演示书籍时出了点问题，请稍后重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _onAddSource() async {
    if (_busy || _importingSources) return;
    final importSources = widget.onImportSources;
    if (importSources != null) {
      _importingSources = true;
      try {
        await importSources(context);
      } finally {
        _importingSources = false;
      }
      if (!mounted) return;
      unawaited(_refreshSources());
      return;
    }
    final added = await showAddSourceDialog(
      context,
      controller: widget.controller,
      importService: widget.importService,
    );
    if (!mounted) return;
    unawaited(_refreshSources());
    if (added > 0) {
      _showSnack('已加入 $added 本书到书架，点开就能读。');
    }
  }

  Future<void> _onOpenAgent() async {
    if (widget.agentController == null) return;
    await _openSettingsRoute(group: SettingsGroupId.agent);
  }

  Future<void> _onRemove(BookshelfBook book) async {
    if (!await confirmShelfBookRemoval(context, book) || !mounted) return;
    try {
      await widget.controller.removeBook(book.id);
      if (!mounted) return;
      _showSnack('已从书架移除《${book.title}》。');
    } catch (_) {
      if (!mounted) return;
      _showSnack('移除时出了点问题，请稍后重试。');
    }
  }

  // -------------------------------------------------------------------------
  // 构建
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ExcludeFocus(
      excluding: !widget.isActive,
      child: ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[
          widget.controller,
          if (widget.agentController != null) widget.agentController!,
          if (widget.appUpdateManager != null) widget.appUpdateManager!,
        ]),
        builder: (context, _) {
          final palette = ModuPalette.of(context);
          final openSearch = widget.onOpenSearch;
          final isApple = Theme.of(context).platform == TargetPlatform.macOS;
          return CallbackShortcuts(
            bindings: {
              if (widget.isActive && openSearch != null)
                SingleActivator(
                  LogicalKeyboardKey.keyK,
                  control: !isApple,
                  meta: isApple,
                  includeRepeats: false,
                ): _onOpenSearchShortcut,
              if (widget.isActive && _showShelfSearch)
                const SingleActivator(
                  LogicalKeyboardKey.escape,
                  includeRepeats: false,
                ): _toggleShelfSearch,
            },
            child: Scaffold(
              backgroundColor: palette.paper,
              body: SafeArea(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final width = constraints.maxWidth;
                    final compact = width < 600;
                    if (compact && _showShelfSearch) {
                      return PopScope<void>(
                        canPop: !widget.isActive,
                        onPopInvokedWithResult: (didPop, _) {
                          if (!didPop && widget.isActive) _toggleShelfSearch();
                        },
                        child: _buildMobileShelfSearch(width),
                      );
                    }
                    final desktop = width >= 1200;
                    final formFactor = compact
                        ? ReaderFormFactor.compact
                        : desktop
                        ? ReaderFormFactor.expanded
                        : ReaderFormFactor.medium;
                    final short = !compact && constraints.maxHeight <= 560;
                    final controller = widget.controller;
                    final hand = controller.settings.sidebarHand;
                    final updateManager = widget.appUpdateManager;
                    final updateState = updateManager == null
                        ? null
                        : _appUpdateEntryState(updateManager);
                    // 书架自带导航：任一时刻只出现这一套侧栏（手机 72px、平板
                    // 80px 图标栏、桌面 232px 图文侧栏），取消手机底部标签栏。
                    return ModuSidebarFrame(
                      hand: hand,
                      controller: _sidebarController,
                      returnFocusNode: _shelfMenuFocus,
                      sidebarBuilder: (context, slot) => ShelfSidebar(
                        controller: controller,
                        filter: _filter,
                        onFilterChanged: (filter) {
                          _closeDrawerIfOverlay();
                          _onFilterChanged(filter);
                        },
                        onAddDemo: _onAddDemo,
                        onAddSource: _onAddSource,
                        busy: _busy,
                        offlineChapters: _offlineChapters,
                        agentController: widget.agentController,
                        onOpenAgent: _onOpenAgent,
                        onOpenAgentSettings: () => unawaited(
                          _openSettingsRoute(
                            group: SettingsGroupId.agent,
                            source: SettingsEntrySource.sidebar,
                          ),
                        ),
                        onCheckAppUpdate: desktop && updateManager != null
                            ? _onCheckAppUpdate
                            : null,
                        appUpdateBadge: updateState?.badge ?? false,
                        appUpdateProgress: updateState?.progress,
                        appUpdateStatus: updateState?.status,
                        rail: !slot.expanded,
                        phoneRail: slot.tier == SidebarTier.phone,
                        compactHeight: short,
                        hand: hand,
                        onToggleExpanded: slot.toggle,
                        onCollapseDrawer: slot.collapse,
                        overlayDrawer: slot.tier != SidebarTier.desktop,
                        onOpenSettings: () => unawaited(
                          _openSettingsRoute(
                            source: SettingsEntrySource.sidebar,
                          ),
                        ),
                        onOpenDiscover: widget.onOpenDiscover == null
                            ? null
                            : () {
                                _closeDrawerIfOverlay();
                                widget.onOpenDiscover!();
                              },
                        onOpenSources: widget.onOpenSources == null
                            ? null
                            : () {
                                _closeDrawerIfOverlay();
                                unawaited(_onOpenSources());
                              },
                        onOpenAssistant: widget.onOpenAssistant == null
                            ? null
                            : () {
                                _closeDrawerIfOverlay();
                                widget.onOpenAssistant!();
                              },
                      ),
                      child: LayoutBuilder(
                        key: const ValueKey('shelf-workspace'),
                        builder: (context, workspace) => _buildWorkspace(
                          formFactor,
                          width,
                          workspace.maxWidth,
                          short,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildWorkspace(
    ReaderFormFactor formFactor,
    double viewportWidth,
    double workspaceWidth,
    bool short,
  ) {
    final controller = widget.controller;
    final continueBook = controller.continueReadingBook;
    final progress = continueBook == null
        ? null
        : controller.progressFor(continueBook);
    final query = _shelfSearch.text.trim().toLowerCase();
    final visibleBooks = controller.booksFor(_filter).where((book) {
      final group = _sourceGroup;
      if (group != null) {
        if (book.isDemo) return false;
        final groups = _groupsOf(_sources[book.sourceUrl.trim()]);
        if (group.isEmpty ? groups.isNotEmpty : !groups.contains(group)) {
          return false;
        }
      }
      return _matchesShelfQuery(book, query);
    }).toList();
    final horizontal = switch (formFactor) {
      ReaderFormFactor.compact => viewportWidth < 360 ? 16.0 : 20.0,
      ReaderFormFactor.medium => 30.0,
      ReaderFormFactor.expanded =>
        (viewportWidth * 0.038).clamp(28.0, 64.0).toDouble(),
    };
    final continued =
        _filter == ShelfFilter.all && _sourceGroup == null && query.isEmpty;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1416),
        child: CustomScrollView(
          key: const PageStorageKey('shelf-scroll'),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: horizontal),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeader(
                      formFactor,
                      viewportWidth,
                      workspaceWidth,
                      short,
                    ),
                    if (!formFactor.isExpanded &&
                        widget.agentController != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: AgentEntryButton(
                          controller: widget.agentController!,
                          onPressed: _onOpenAgent,
                        ),
                      ),
                    if (continued &&
                        continueBook != null &&
                        progress?.hasStarted == true)
                      ShelfContinueCard(
                        book: continueBook,
                        progress: progress!,
                        onContinue: () => widget.onOpenBook(continueBook),
                        onRestart: () =>
                            widget.onOpenBook(continueBook, restart: true),
                        formFactor: formFactor,
                        minHeight: short
                            ? 136
                            : formFactor.isCompact
                            ? 171
                            : workspaceWidth <= 780
                            ? 208
                            : 224,
                        showProgress: viewportWidth >= 360,
                      ),
                    if (controller.hasBooks)
                      _buildToolbar(viewportWidth >= 360, visibleBooks.length),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 24),
              sliver: _buildBooks(
                formFactor,
                workspaceWidth,
                viewportWidth,
                visibleBooks,
                query,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(
    ReaderFormFactor formFactor,
    double viewportWidth,
    double workspaceWidth,
    bool short,
  ) {
    final controller = widget.controller;
    final palette = ModuPalette.of(context);
    final hand = controller.settings.sidebarHand;
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 18.2;
    final compact = formFactor.isCompact;
    // 移动档（手机 / 平板）顶栏菜单按钮：悬浮抽屉的辅助呼出入口。
    final menu = formFactor.isExpanded
        ? null
        : _ShelfMenuButton(
            controller: _sidebarController,
            focusNode: _shelfMenuFocus,
          );
    final searchIconOnly = compact
        ? viewportWidth < 360 || largeText
        : workspaceWidth <= 600 || largeText;
    final search = widget.onOpenSearch;
    final updateManager = widget.appUpdateManager;
    final updateState = updateManager == null
        ? null
        : _appUpdateEntryState(updateManager);
    final shortcutHint = Theme.of(context).platform == TargetPlatform.macOS
        ? '⌘ K'
        : 'Ctrl K';
    // 规范只在桌面 ≥1200 常规高度显示 Ctrl K 提示；平板、紧凑横屏、手机与图标模式不显示。
    final showShortcutHint = formFactor.isExpanded && !short && !searchIconOnly;
    final minHeight = short
        ? 64.0
        : compact
        ? 72.0
        : formFactor.isMedium
        ? 112.0
        : 121.0;

    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Row(
        children: [
          if (menu != null && !hand.isRight) ...[
            menu,
            const SizedBox(width: 8),
          ],
          if (compact) ...[const ShelfLogo(size: 26), const SizedBox(width: 8)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    compact && search != null ? '映想' : '我的书架',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: palette.ink,
                      fontSize: compact
                          ? 20
                          : short
                          ? 25
                          : 28,
                    ),
                  ),
                ),
                if (!compact && !short && controller.hasBooks)
                  Text(
                    '共 ${controller.books.length} 本',
                    style: TextStyle(color: palette.muted),
                  ),
              ],
            ),
          ),
          if (search != null)
            if (searchIconOnly)
              IconButton(
                tooltip: '搜书',
                onPressed: search,
                icon: const Icon(Icons.search_rounded),
              )
            else
              OutlinedButton.icon(
                onPressed: search,
                icon: const Icon(Icons.search_rounded, size: 18),
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('搜书'),
                    if (showShortcutHint) ...[
                      const SizedBox(width: 8),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(color: palette.line),
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          child: Opacity(
                            opacity: 0.65,
                            child: Text(
                              shortcutHint,
                              style: TextStyle(
                                color: palette.muted,
                                fontSize: 10,
                                fontWeight: FontWeight.w500,
                                height: 1.2,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          if (controller.hasBooks || search != null)
            IconButton(
              tooltip: '添加书源',
              onPressed: _busy ? null : _onAddSource,
              icon: const Icon(Icons.add_link_rounded),
            ),
          SourceLogButton(log: _log, compact: true),
          if (!formFactor.isExpanded && updateManager != null)
            AppUpdateEntryButton(
              iconOnly:
                  viewportWidth < 340 ||
                  largeText ||
                  (compact && search != null),
              onPressed: _onCheckAppUpdate,
              badge: updateState?.badge ?? false,
              progress: updateState?.progress,
              status: updateState?.status,
            ),
          if (formFactor.isMedium && widget.agentController != null)
            AgentStatusDot(
              controller: widget.agentController!,
              onTap: _onOpenAgent,
            ),
          if (menu != null && hand.isRight) ...[
            const SizedBox(width: 8),
            menu,
          ],
        ],
      ),
    );
  }

  /// 外部搜书快捷键（桌面 Ctrl+K，macOS ⌘+K）。
  ///
  /// 文本框聚焦（含书架内查找）时让给输入；当前路由被弹窗或后续页面覆盖时
  /// 不触发，避免在隐藏页上误打开搜书。重复按键由 `includeRepeats: false` 过滤。
  void _onOpenSearchShortcut() {
    final openSearch = widget.onOpenSearch;
    if (openSearch == null || !mounted || !widget.isActive) return;
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (_shelfSearchFocus.hasFocus ||
        (focusContext != null &&
            (focusContext.widget is EditableText ||
                focusContext.findAncestorWidgetOfExactType<EditableText>() !=
                    null))) {
      return;
    }
    openSearch();
  }

  void _toggleShelfSearch() {
    if (!widget.isActive) return;
    setState(() {
      _showShelfSearch = !_showShelfSearch;
      if (!_showShelfSearch) _shelfSearch.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isActive) return;
      final node = _showShelfSearch
          ? _shelfSearchFocus
          : _shelfSearchButtonFocus;
      if (node.context != null) node.requestFocus();
    });
  }

  Widget _buildShelfSearchField() => TextField(
    controller: _shelfSearch,
    focusNode: _shelfSearchFocus,
    textInputAction: TextInputAction.search,
    onChanged: (_) => setState(() {}),
    decoration: const InputDecoration(labelText: '在已收藏书籍中查找'),
  );

  Widget _buildMobileShelfSearch(double width) {
    final query = _shelfSearch.text.trim().toLowerCase();
    final matches = widget.controller.books
        .where((book) => _matchesShelfQuery(book, query))
        .toList();
    final openSearch = widget.onOpenSearch;
    final openDetail = widget.onOpenDetail;
    final palette = ModuPalette.of(context);
    final count = '${matches.length} 本书';
    return Padding(
      key: const ValueKey('shelf-mobile-search'),
      padding: EdgeInsets.symmetric(horizontal: width < 360 ? 16 : 20),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Expanded(child: _buildShelfSearchField()),
                IconButton(
                  tooltip: '关闭书架内查找',
                  onPressed: _toggleShelfSearch,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          Expanded(
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: Semantics(
                    liveRegion: matches.isNotEmpty,
                    child: Text(count, style: TextStyle(color: palette.muted)),
                  ),
                ),
                if (matches.isEmpty)
                  SliverToBoxAdapter(
                    child: RegionStatus(
                      kind: RegionStatusKind.empty,
                      message: '书架里还没有这本书',
                      description: '试试别的书名或作者。',
                      actionLabel: '去搜书',
                      onAction: openSearch,
                      returnFocusNode: _shelfSearchFocus,
                    ),
                  )
                else
                  SliverList.builder(
                    itemCount: matches.length,
                    itemBuilder: (context, index) {
                      final book = matches[index];
                      return ModuAction(
                        key: ValueKey(book.id),
                        label:
                            '${openDetail == null ? '阅读' : '查看'}《${book.title}》',
                        onPressed: () {
                          if (openDetail == null) {
                            widget.onOpenBook(book);
                          } else {
                            openDetail(book, openSourcePicker: false);
                          }
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            children: [
                              BookCover(
                                title: book.title,
                                width: 39,
                                height: 56,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      book.title,
                                      style: TextStyle(
                                        color: palette.ink,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (book.author.isNotEmpty)
                                      Text(book.author),
                                  ],
                                ),
                              ),
                              const Icon(Icons.chevron_right_rounded),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar(bool showCounts, int visibleCount) {
    final controller = widget.controller;
    final palette = ModuPalette.of(context);
    final groups = {
      for (final source in _sources.values) ..._groupsOf(source),
    }.toList()..sort();
    String label(String? group) => switch (group) {
      null => '全部分组',
      '' => '未分组',
      _ => group,
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ShelfFilterBar(
                value: _filter,
                countFor: controller.countFor,
                onChanged: _onFilterChanged,
                showCounts: showCounts,
              ),
              if (groups.isNotEmpty ||
                  _sourceGroup != null ||
                  controller.books.any((book) => book.isNetwork))
                PopupMenuButton<({String? group})>(
                  tooltip: '按书源分组筛选',
                  initialValue: (group: _sourceGroup),
                  popUpAnimationStyle: MediaQuery.disableAnimationsOf(context)
                      ? AnimationStyle.noAnimation
                      : null,
                  onSelected: (selection) =>
                      setState(() => _sourceGroup = selection.group),
                  itemBuilder: (context) => [
                    for (final group in <String?>[null, '', ...groups])
                      PopupMenuItem(
                        value: (group: group),
                        height: kModuMinTapTarget,
                        child: Text(label(group)),
                      ),
                  ],
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: kModuMinTapTarget,
                      maxWidth: 200,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              label(_sourceGroup),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const Icon(Icons.expand_more_rounded, size: 18),
                        ],
                      ),
                    ),
                  ),
                ),
              IconButton(
                focusNode: _shelfSearchButtonFocus,
                tooltip: _showShelfSearch ? '关闭书架内查找' : '书架内查找',
                onPressed: _toggleShelfSearch,
                icon: Icon(
                  _showShelfSearch ? Icons.close_rounded : Icons.search_rounded,
                ),
              ),
              IconButton(
                tooltip: _listLayout ? '切换网格视图' : '切换列表视图',
                icon: Icon(
                  _listLayout
                      ? Icons.grid_view_rounded
                      : Icons.view_list_rounded,
                ),
                onPressed: () => setState(() => _listLayout = !_listLayout),
              ),
            ],
          ),
          if (_showShelfSearch) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _buildShelfSearchField(),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                key: const ValueKey('shelf-search-count'),
                liveRegion: visibleCount > 0,
                child: Text(
                  '$visibleCount 本书',
                  style: TextStyle(color: palette.muted),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBooks(
    ReaderFormFactor formFactor,
    double workspaceWidth,
    double viewportWidth,
    List<BookshelfBook> visibleBooks,
    String query,
  ) {
    final controller = widget.controller;
    if (!controller.hasBooks) {
      return SliverToBoxAdapter(
        child: ShelfEmptyState(
          onAddDemo: _onAddDemo,
          onAddSource: _onAddSource,
          onOpenSearch: widget.onOpenSearch,
          busy: _busy,
        ),
      );
    }
    if (visibleBooks.isEmpty) {
      return SliverToBoxAdapter(
        child: RegionStatus(
          kind: RegionStatusKind.empty,
          message: '当前筛选没有书籍',
          description: '换个筛选，或回到全部书籍。',
          actionLabel: '清除筛选',
          onAction: _clearFilters,
          returnFocusNode: _showShelfSearch
              ? _shelfSearchFocus
              : _shelfSearchButtonFocus,
          child: query.isNotEmpty && widget.onOpenSearch != null
              ? Center(
                  child: OutlinedButton(
                    onPressed: widget.onOpenSearch,
                    child: const Text('去搜书'),
                  ),
                )
              : null,
        ),
      );
    }
    final openDetail = widget.onOpenDetail;
    final delegate = SliverChildBuilderDelegate((context, index) {
      final book = visibleBooks[index];
      return ShelfBookCard(
        key: ValueKey(book.id),
        book: book,
        progress: controller.progressFor(book),
        sourceName: book.isNetwork ? _sourceNameOf(book) : null,
        listLayout: _listLayout,
        onTap: () => widget.onOpenBook(book),
        onRemove: () => _onRemove(book),
        onDetail: openDetail == null
            ? null
            : () => openDetail(book, openSourcePicker: false),
        onSwitchSource: openDetail == null || !book.isNetwork
            ? null
            : () => openDetail(book, openSourcePicker: true),
        formFactor: formFactor,
      );
    }, childCount: visibleBooks.length);
    if (_listLayout) return SliverList(delegate: delegate);

    final columns = switch (workspaceWidth) {
      >= 1320 => 7,
      <= 600 => 3,
      <= 780 => 4,
      <= 930 => 5,
      _ => 6,
    };
    final spacing = formFactor.isCompact
        ? 16.0
        : (viewportWidth * 0.026).clamp(22.0, 37.0).toDouble();
    final textScaler = MediaQuery.textScalerOf(context);
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final tileWidth =
            (constraints.crossAxisExtent - spacing * (columns - 1)) / columns;
        return SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: ShelfBookCard.tileExtentFor(
              tileWidth,
              compact: formFactor.isCompact,
              textScaler: textScaler,
            ),
            crossAxisSpacing: spacing,
            mainAxisSpacing: formFactor.isCompact ? 20 : 31,
          ),
          delegate: delegate,
        );
      },
    );
  }
}

/// 书架顶栏菜单按钮（移动档）：点击立即展开悬浮导航抽屉。
///
/// 与抽屉底部「收起」共用同一个 [ModuSidebarController]；
/// 左手模式靠左（顶栏开头），右手模式镜像到顶栏末尾。
class _ShelfMenuButton extends StatelessWidget {
  const _ShelfMenuButton({required this.controller, this.focusNode});

  final ModuSidebarController controller;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Tooltip(
      message: '打开导航菜单',
      excludeFromSemantics: true,
      child: ModuAction(
        key: const ValueKey<String>('shelf-menu-button'),
        label: '打开导航菜单',
        onPressed: controller.open,
        focusNode: focusNode,
        child: SizedBox(
          width: kModuMinTapTarget,
          height: kModuMinTapTarget,
          child: Center(
            child: Icon(Icons.menu_rounded, size: 22, color: palette.green),
          ),
        ),
      ),
    );
  }
}
