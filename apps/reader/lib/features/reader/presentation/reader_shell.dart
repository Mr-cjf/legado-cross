import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../../app/app_toast.dart';
import '../../../core/models/book_source.dart';
import '../../../core/contracts/source_http_client.dart';
import '../../../core/parser/parse_models.dart';
import '../../../core/parser/search_merger.dart';
import '../../../core/parser/source_dispatch.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../services/browser/browser_service.dart';
import '../../../services/app_update/app_update_manager.dart';
import '../../../services/app_update/app_update_scheduler.dart';
import '../../../services/keep_alive/keep_alive_controller.dart';
import '../../../services/reader_download/reader_download_manager.dart';
import '../../logs/presentation/logs_page_route.dart';
import '../application/agent_integration_controller.dart';
import '../data/reader_cache_stats.dart';
import '../data/reader_controller.dart';
import '../data/reader_image_service.dart';
import '../data/reader_models.dart';
import '../data/source_import_service.dart';
import 'add_source_dialog.dart';
import 'ai_assistant/ai_assistant_tab.dart';
import 'book_detail_page.dart';
import 'book_search_page.dart';
import 'book_sources_page.dart';
import 'browser/browser_tab.dart';
import 'discover_page.dart';
import 'image_reader_page.dart';
import 'reader_download_sheet.dart';
import 'reader_cache_management_page.dart';
import 'reader_page.dart';
import 'reader_theme.dart';
import 'settings_page.dart';
import 'settings_route.dart';
import 'shelf_components.dart';
import 'shelf_page.dart';
import 'sidebar_navigation.dart';

/// 应用根组件：全局书架主题 + 书架 / 发现 / 书源 / AI 助手 / 浏览器 / 阅读路由。
///
/// [controller] 与 [importService] 由调用方创建并持有；本组件不负责释放。
class ReaderApp extends StatelessWidget {
  const ReaderApp({
    super.key,
    required this.controller,
    required this.importService,
    this.agentController,
    this.navigatorKey,
    this.appUpdateManager,
    this.appUpdateScheduler,
    this.downloadManager,
    this.keepAliveController,
    this.imageService,
    this.browser,
    this.cookieStore,
  });

  final ReaderController controller;
  final SourceImportService importService;

  /// Agent 接入控制器；为 null 时不显示「Agent 接入」入口（保持兼容）。
  final AgentIntegrationController? agentController;

  /// 应用级导航键；供书源人机验证宿主在全局 Navigator 上弹出验证窗口。
  final GlobalKey<NavigatorState>? navigatorKey;

  /// 阅读 App 自身更新管理器；为 null 时不显示更新入口（保持兼容）。
  final AppUpdateManager? appUpdateManager;

  /// 阅读 App 自身更新调度器；应用恢复时通知它按需自动检查。
  final AppUpdateScheduler? appUpdateScheduler;

  /// 整本下载管理器；为 null 时不显示下载入口（保持兼容）。
  final ReaderDownloadManager? downloadManager;

  /// 后台保活控制器；为 null 时设置页「后台保活」分组显示未接入说明。
  final KeepAliveController? keepAliveController;

  /// 统一图片服务单例（离线固定层 → 可淘汰层 → 网络）；可注入便于测试。
  final ReaderImageService? imageService;

  /// 浏览器工具服务（「浏览器」tab 使用）；为 null 时浏览器页显示占位提示。
  final BrowserService? browser;

  /// App 侧 Cookie 存储（透传给「浏览器」tab 的页面控制器）；为 null 时浏览器页显示占位提示。
  final CookieStore? cookieStore;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '映想 · legado-cross',
      debugShowCheckedModeBanner: false,
      theme: buildShelfTheme(),
      navigatorKey: navigatorKey,
      // 全局 toast 浮层：书源脚本 `java.toast` / `java.longToast` 显示在应用
      // 根部，覆盖所有路由与对话框，且不拦截交互。
      builder: (context, child) =>
          AppToastHost(child: child ?? const SizedBox.shrink()),
      home: ReaderShell(
        controller: controller,
        importService: importService,
        agentController: agentController,
        appUpdateManager: appUpdateManager,
        appUpdateScheduler: appUpdateScheduler,
        downloadManager: downloadManager,
        keepAliveController: keepAliveController,
        imageService: imageService,
        browser: browser,
        cookieStore: cookieStore,
      ),
    );
  }
}

/// 书架、发现、书源、AI 助手、浏览器与阅读的外壳。
///
/// - 首次进入先 `controller.load()` 恢复书架、进度、样式与上次阅读记录，
///   加载中或读取失败时显示 [ShelfSplash]；
/// - 加载完成后若存在「上次阅读的书籍」（重开应用场景），自动进入该书阅读页，
///   由 [ReaderPage] 按保存的进度回到上次的章节与位置；用户主动返回书架后不再自动恢复；
/// - 首页用 `IndexedStack` 保留书架 / 发现 / 书源 / AI 助手 / 浏览器页面实例，切回时保留筛选、
///   展开、焦点与滚动位置；书架页沿用其自带导航，发现与书源页由壳层提供导航；
/// - 导航统一为可切换左右手的侧栏（手机 72px、平板 80px 图标栏、桌面 232px
///   图文侧栏），取消窄屏底部标签栏；书架页隐藏壳层导航，桌面与平板由书架自带
///   的侧栏承担，手机同一档位同样由书架侧栏承担，任一时刻只有一套侧栏；
/// - 详情、搜书、书源管理与阅读均为独立路由，各级返回按原路弹栈，由阅读页
///   自行处理试读退出确认与进度保存，壳层不重复弹窗或抢响应；
/// - 打开书籍（含「从头开始」重置进度）按真实书源类型分派文字或图文阅读页。
class ReaderShell extends StatefulWidget {
  const ReaderShell({
    super.key,
    required this.controller,
    required this.importService,
    this.agentController,
    this.appUpdateManager,
    this.appUpdateScheduler,
    this.downloadManager,
    this.keepAliveController,
    this.imageService,
    this.browser,
    this.cookieStore,
  });

  final ReaderController controller;
  final SourceImportService importService;
  final AgentIntegrationController? agentController;

  /// 阅读 App 自身更新管理器；为 null 时不显示更新入口（保持兼容）。
  final AppUpdateManager? appUpdateManager;

  /// 阅读 App 自身更新调度器；应用恢复时通知它按需自动检查。
  final AppUpdateScheduler? appUpdateScheduler;

  /// 整本下载管理器；为 null 时不显示下载入口（保持兼容）。
  final ReaderDownloadManager? downloadManager;

  /// 后台保活控制器；为 null 时设置页「后台保活」分组显示未接入说明。
  final KeepAliveController? keepAliveController;

  /// 统一图片服务单例；透传给阅读页与图文流。
  final ReaderImageService? imageService;

  /// 浏览器工具服务（「浏览器」tab，第 5 个主导航项）；为 null 时该页显示占位提示。
  final BrowserService? browser;

  /// App 侧 Cookie 存储（「浏览器」tab 的页面控制器注入用）；为 null 时该页显示占位提示。
  final CookieStore? cookieStore;

  @override
  State<ReaderShell> createState() => _ReaderShellState();
}

class _ReaderShellState extends State<ReaderShell> {
  static const int _shelfTab = 0;
  static const int _discoverTab = 1;
  static const int _sourcesTab = 2;
  static const int _assistantTab = 3;
  static const int _browserTab = 4;

  final ValueNotifier<int> _manageRevision = ValueNotifier<int>(0);
  final Set<int> _visitedTabs = <int>{_shelfTab};

  /// 壳层侧栏的抽屉开关：非书架页顶栏菜单按钮调用 [ModuSidebarController.open]。
  final ModuSidebarController _sidebarController = ModuSidebarController();

  int _tab = _shelfTab;
  int _sourcesRevision = 0;
  int _discoverJumpRevision = 0;
  String? _discoverInitialSourceUrl;
  bool _restoredLastSession = false;

  @override
  void initState() {
    super.initState();
    unawaited(_restoreLastSession());
  }

  @override
  void dispose() {
    _sidebarController.dispose();
    _manageRevision.dispose();
    super.dispose();
  }

  /// 加载本地数据，并在存在上次阅读记录时自动重新打开该书。
  ///
  /// 仅尝试一次：用户从阅读页返回书架后不会再被拉回阅读页。
  Future<void> _restoreLastSession() async {
    final controller = widget.controller;
    await controller.load();
    if (!mounted || _restoredLastSession) return;
    _restoredLastSession = true;
    if (controller.loadError != null) return;
    final last = controller.lastReadBook;
    if (last == null) return;
    // 等待首帧完成后再推入阅读路由，避免在初始化阶段访问 Navigator。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.controller.loadError != null) return;
      final current = widget.controller.lastReadBook;
      if (current == null || current.id != last.id) return;
      unawaited(_openReader(current));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // -------------------------------------------------------------------------
  // 首页导航与书源/导入回调
  // -------------------------------------------------------------------------

  void _selectTab(int tab) {
    if (!mounted) return;
    // 选中任意导航项（含当前项）先收起移动档抽屉；桌面常驻侧栏不参与。
    _closeDrawerIfOpen();
    if (_tab == tab && _visitedTabs.contains(tab)) return;
    setState(() {
      _tab = tab;
      _visitedTabs.add(tab);
    });
  }

  /// 当前视口是否为移动悬浮抽屉档（手机 / 平板）；桌面 `W ≥ 1200` 保持常驻侧栏。
  bool _drawerOverlayActive() =>
      sidebarTierFor(MediaQuery.sizeOf(context).width) != SidebarTier.desktop;

  /// 收起已打开的移动档抽屉；返回是否处理了本次收起（系统返回分流用）。
  bool _closeDrawerIfOpen() {
    if (!mounted || !_drawerOverlayActive() || !_sidebarController.isOpen) {
      return false;
    }
    _sidebarController.close();
    return true;
  }

  /// 非书架页顶栏菜单按钮：展开导航抽屉（桌面为展开常驻侧栏）。
  void _openNavigationDrawer() {
    if (!mounted) return;
    _sidebarController.open();
  }

  /// 书源列表变化（编辑、开关、删除等）：通知发现页按需重读本地书源。
  void _notifySourcesChanged() {
    if (!mounted) return;
    setState(() => _sourcesRevision++);
  }

  /// 书源实际写库成功（导入或管理页保存）后刷新发现与书源管理页。
  void _notifySourcesCommitted() {
    if (!mounted) return;
    _manageRevision.value++;
    _notifySourcesChanged();
  }

  Future<void> _importSources(BuildContext context) async {
    await showAddSourceDialog(
      context,
      controller: widget.controller,
      importService: widget.importService,
      onSourcesCommitted: _notifySourcesCommitted,
      onDiscoverSource: _handleDiscoverSource,
    );
  }

  /// 从书源管理页「去逛逛」或导入对话框的发现入口进入发现页。
  void _handleDiscoverSource(BookSource source) {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.popUntil((route) => route.isFirst);
    }
    if (!mounted) return;
    _closeDrawerIfOpen();
    setState(() {
      _discoverInitialSourceUrl = source.sourceKey;
      _discoverJumpRevision++;
      _visitedTabs.add(_discoverTab);
      _tab = _discoverTab;
    });
  }

  Future<void> _openSourcesFromShelf() async {
    _selectTab(_sourcesTab);
  }

  /// 打开统一设置路由（settings-module）：注入现有控制器与回调，进入前先收起抽屉。
  Future<void> _openSettings({
    SettingsGroupId? group,
    SettingsEntrySource source = SettingsEntrySource.sidebar,
    String? triggerLabel,
  }) async {
    if (!mounted) return;
    final controller = widget.controller;
    _closeDrawerIfOpen();
    // 缓存占用摘要（设置页「阅读下载与缓存」分区的缓存管理入口；U-46 迁移后
    // 旧「书源与数据」入口不再渲染）。
    final cacheLabel = await _loadCacheLabel();
    if (!mounted) return;
    return openSettingsRoute(
      context,
      config: SettingsRouteConfig(
        settings: controller.settings,
        onSettingsChanged: (next) => unawaited(controller.updateSettings(next)),
        // 设置页路由不随壳层重建：直接监听控制器并读取最新设置，保证设置项
        // （如预加载章数、夜间模式）改完即在页内显示新值。
        settingsListenable: controller,
        settingsReader: () => controller.settings,
        agentController: widget.agentController,
        appUpdateManager: widget.appUpdateManager,
        keepAliveController: widget.keepAliveController,
        cacheLabel: cacheLabel,
        // 管理页返回后入口行重读摘要：清理可淘汰缓存后摘要不再停留旧占用。
        cacheLabelReader: _loadCacheLabel,
        onOpenCache: widget.downloadManager == null
            ? null
            : _openCacheManagement,
        // 设置页「书源与数据」缺省打开的书源管理页同样接入登录脚本求值器与
        // 登录态存储，避免从设置入口进入时登录菜单必然报「未接入脚本执行能力」。
        jsEvaluator: widget.importService.services.parser.jsEvaluator,
        loginStore: widget.importService.services.loginStore,
        onOpenLogs: _openLogs,
      ),
      group: group,
      source: source,
      triggerLabel: triggerLabel,
      hand: controller.settings.sidebarHand,
    );
  }

  /// 打开「日志与诊断」页：注入统一 logger（生产为本地日志引导）、当前应用
  /// 版本与平台能力位；数据读取、导出与清空由 [LogsPageRoute] 接线。
  Future<void> _openLogs() {
    return openLogsPage(
      context,
      logger: widget.controller.content.services?.logger,
      appVersion: widget.appUpdateManager?.currentVersion?.toString(),
      capabilities: PlatformCapabilities.current,
    );
  }

  /// 读取缓存占用摘要：未注入下载管理器时为 null（不显示缓存入口），读取失败显示
  /// 「读取失败」。
  Future<String?> _loadCacheLabel() async {
    final manager = widget.downloadManager;
    if (manager == null) return null;
    try {
      final stats = await manager.cacheStats();
      return formatReaderCacheBytes(stats.totalBytes);
    } catch (_) {
      return '读取失败';
    }
  }

  /// 打开缓存管理页：只清理可淘汰图片缓存（固定保留 / 按书清理本期不做）。
  Future<void> _openCacheManagement() async {
    final manager = widget.downloadManager;
    if (manager == null || !mounted) return;
    final imageService = widget.imageService;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ReaderCacheManagementPage(
          statsReader: manager.cacheStats,
          settingsReader: () => widget.controller.settings,
          clearEvictable: imageService?.evictableCache.clear,
        ),
      ),
    );
  }

  /// 读取缓存占用快照（注入给书架页的缓存入口）。
  Future<ReaderCacheStats> _readCacheStats() {
    return widget.downloadManager!.cacheStats();
  }

  // -------------------------------------------------------------------------
  // 书架 / 发现 / 书源页面
  // -------------------------------------------------------------------------

  Widget _buildShelfTab(ReaderController controller) {
    return ShelfPage(
      key: const ValueKey<String>('shelf'),
      controller: controller,
      importService: widget.importService,
      agentController: widget.agentController,
      appUpdateManager: widget.appUpdateManager,
      appUpdateScheduler: widget.appUpdateScheduler,
      keepAliveController: widget.keepAliveController,
      isActive: _tab == _shelfTab,
      onOpenBook: _openShelfBook,
      onOpenDiscover: () => _selectTab(_discoverTab),
      onOpenSearch: () => unawaited(_pushSearchRoute()),
      onOpenSources: _openSourcesFromShelf,
      onOpenAssistant: () => _selectTab(_assistantTab),
      onOpenDetail: _openShelfDetail,
      onImportSources: _importSources,
      cacheStatsReader: widget.downloadManager == null ? null : _readCacheStats,
      clearEvictableCache: widget.imageService?.evictableCache.clear,
    );
  }

  Widget _buildDiscoverTab(ReaderController controller) {
    final services = widget.importService.services;
    return DiscoverPage(
      key: const ValueKey<String>('discover'),
      repository: services.repository,
      parser: services.parser,
      initialSourceUrl: _discoverInitialSourceUrl,
      discoverJumpRevision: _discoverJumpRevision,
      sourcesRevision: _sourcesRevision,
      staticExternalSources: services.staticExternalSources,
      catalogCache: services.discoverCatalogCache,
      onOpenBook: _openDiscoverBook,
      onManageSources: () => _selectTab(_sourcesTab),
      onOpenMenu: _openNavigationDrawer,
      onSearchSource: (source) =>
          unawaited(_pushSearchRoute(initialSourceUrl: source.sourceKey)),
      isInShelf: _isInShelf,
    );
  }

  Widget _buildSourcesTab(ReaderController controller) {
    final services = widget.importService.services;
    return ValueListenableBuilder<int>(
      valueListenable: _manageRevision,
      builder: (context, revision, _) => BookSourcesPage(
        key: const ValueKey<String>('sources'),
        repository: services.repository,
        validator: services.validator,
        onImport: _importSources,
        onSearchSource: (source) =>
            unawaited(_pushSearchRoute(initialSourceUrl: source.sourceKey)),
        onDiscoverSource: _handleDiscoverSource,
        onSourcesChanged: _notifySourcesChanged,
        onOpenMenu: _openNavigationDrawer,
        refreshRevision: revision,
        staticExternalSources: services.staticExternalSources,
        jsEvaluator: services.parser.jsEvaluator,
        loginStore: services.loginStore,
      ),
    );
  }

  Widget _buildAssistantTab() {
    return AiAssistantTab(
      key: const ValueKey<String>('assistant'),
      agentController: widget.agentController,
      onOpenSettings: () => unawaited(
        _openSettings(
          group: SettingsGroupId.agent,
          source: SettingsEntrySource.assistant,
          triggerLabel: '设置',
        ),
      ),
      onOpenModelSettings: () => unawaited(
        _openSettings(
          group: SettingsGroupId.agent,
          source: SettingsEntrySource.assistant,
          triggerLabel: '模型设置',
        ),
      ),
    );
  }

  /// 第 5 个主导航页「浏览器」（设计稿：browser-source-generation）。
  ///
  /// 浏览器服务或 Cookie 存储未注入（例如测试或非宿主装配）时显示占位提示，
  /// 不创建页面控制器、不触碰 WebView 插件。
  Widget _buildBrowserTab() {
    final browser = widget.browser;
    final cookieStore = widget.cookieStore;
    if (browser == null || cookieStore == null) {
      return const _BrowserShellNotice();
    }
    return BrowserTab(
      key: const ValueKey<String>('browser'),
      browser: browser,
      cookieStore: cookieStore,
    );
  }

  bool _isInShelf(SearchBook book, BookSource source) {
    // 书源身份使用 sourceKey（旧书源即 bookSourceUrl）。
    final sourceUrl = source.sourceKey.trim();
    final bookUrl = book.bookUrl.trim();
    if (sourceUrl.isEmpty || bookUrl.isEmpty) return false;
    return widget.controller.books.any(
      (item) =>
          item.isNetwork &&
          item.sourceUrl.trim() == sourceUrl &&
          item.bookUrl.trim() == bookUrl,
    );
  }

  // -------------------------------------------------------------------------
  // 路由：搜书 / 书源管理 / 详情 / 阅读
  // -------------------------------------------------------------------------

  Future<void> _pushSearchRoute({
    String? initialSourceUrl,
    NavigatorState? navigator,
  }) {
    final nav = navigator ?? Navigator.of(context);
    return nav.push<void>(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/search'),
        builder: (routeContext) => BookSearchPage(
          controller: widget.controller,
          importService: widget.importService,
          initialSourceUrl: initialSourceUrl,
          staticExternalSources:
              widget.importService.services.staticExternalSources,
          onOpenDetail: _openSearchDetail,
          onOpenDiscover: () => _leaveToTab(nav, _discoverTab),
          onOpenSources: () => _pushSourcesRoute(nav),
        ),
      ),
    );
  }

  /// 从搜书 / 书源管理返回首页指定标签页，保留首页各页实例状态。
  void _leaveToTab(NavigatorState navigator, int tab) {
    if (navigator.mounted) {
      navigator.popUntil((route) => route.isFirst);
    }
    _selectTab(tab);
  }

  Future<void> _pushSourcesRoute(NavigatorState navigator) {
    return navigator.push<void>(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/sources'),
        builder: (routeContext) => _ShellSourcesRoute(
          importService: widget.importService,
          revision: _manageRevision,
          onBack: () => _popNavigator(navigator),
          onImport: _importSources,
          onSourcesChanged: _notifySourcesChanged,
          onSourcesCommitted: _notifySourcesCommitted,
          onSearchSource: (source) => unawaited(
            _pushSearchRoute(
              navigator: navigator,
              initialSourceUrl: source.sourceKey,
            ),
          ),
          onDiscoverSource: _handleDiscoverSource,
        ),
      ),
    );
  }

  /// 搜书结果分组进入详情：主条目 + 全部候选来源，返回文案为「返回搜书结果」。
  void _openSearchDetail(SearchBookGroup group) {
    unawaited(
      _pushDetail(
        searchBook: group.primary,
        candidates: group.entries,
        fromSearch: true,
      ),
    );
  }

  /// 发现页条目进入详情：按来源书源补全条目的 origin / originName。
  void _openDiscoverBook(SearchBook book, BookSource source) {
    final searchBook = SearchBook(
      name: book.name,
      author: book.author,
      bookUrl: book.bookUrl,
      intro: book.intro,
      kind: book.kind,
      lastChapter: book.lastChapter,
      updateTime: book.updateTime,
      coverUrl: book.coverUrl,
      wordCount: book.wordCount,
      origin: source.sourceKey,
      originName: source.bookSourceName,
    );
    unawaited(_pushDetail(searchBook: searchBook));
  }

  void _openShelfDetail(BookshelfBook book, {required bool openSourcePicker}) {
    unawaited(_pushDetail(shelfBook: book, openSourcePicker: openSourcePicker));
  }

  /// 整本下载入口回调；未注入管理器时为 null，各页面据此隐藏下载入口。
  ValueChanged<BookshelfBook>? get _downloadCallback =>
      widget.downloadManager == null ? null : _openDownloadSheet;

  /// 打开整本下载面板（底部弹层）；面板自身监听管理器刷新进度。
  ///
  /// 传入当前设置快照与下载范围保存回调：面板内切换「正文+图片 / 仅正文」时
  /// 写回 `ReaderSettings.downloadIncludeImages` 并持久化（与设置分区共用同一
  /// 字段）；面板只读本次打开时的快照，切换由面板内部即时反映。
  void _openDownloadSheet(BookshelfBook book) {
    final manager = widget.downloadManager;
    if (manager == null || !mounted) return;
    final controller = widget.controller;
    unawaited(
      showReaderDownloadSheet(
        context,
        manager: manager,
        book: book,
        settings: controller.settings,
        onDownloadIncludeImagesChanged: (value) {
          if (controller.settings.downloadIncludeImages == value) return;
          unawaited(
            controller.updateSettings(
              controller.settings.copyWith(downloadIncludeImages: value),
            ),
          );
        },
      ),
    );
  }

  Future<void> _pushDetail({
    SearchBook? searchBook,
    BookshelfBook? shelfBook,
    List<SearchBook> candidates = const <SearchBook>[],
    bool openSourcePicker = false,
    bool fromSearch = false,
  }) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/detail'),
        builder: (routeContext) => BookDetailPage(
          controller: widget.controller,
          importService: widget.importService,
          searchBook: searchBook,
          shelfBook: shelfBook,
          candidates: candidates,
          openSourcePicker: openSourcePicker,
          fromSearch: fromSearch,
          backLabel: fromSearch ? '返回搜书结果' : '返回',
          onOpenBook: (target, {chapterIndex, chapter}) {
            unawaited(_openReader(target, initialChapterIndex: chapterIndex));
          },
          onDownload: _downloadCallback,
        ),
      ),
    );
  }

  Future<void> _openShelfBook(
    BookshelfBook book, {
    bool restart = false,
  }) async {
    if (restart) {
      // 「从头开始」：把进度重置到第一章开头，阅读页初始化时会读取到新进度。
      final existing = widget.controller.progressFor(book);
      await widget.controller.saveProgress(
        ReadingProgress(
          bookId: book.id,
          chapterIndex: 0,
          charOffset: 0,
          chapterLength: 0,
          chapterCount: existing?.chapterCount ?? 0,
          updatedAt: DateTime.now(),
        ),
        notify: false,
        immediate: true,
      );
    }
    if (!mounted) return;
    await _openReader(book);
  }

  /// 按真实书源类型选择文字或图文阅读器后推入阅读路由。
  Future<void> _openReader(
    BookshelfBook book, {
    int? initialChapterIndex,
  }) async {
    final controller = widget.controller;
    final trial = controller.trialSession;
    final current =
        controller.findBook(book.id) ??
        (trial != null && trial.bookId == book.id ? trial.book : book);
    SourceReadingKind kind;
    try {
      kind = await controller.readingKindFor(current);
    } catch (_) {
      kind = SourceReadingKind.text;
    }
    if (!mounted) return;
    final navigator = Navigator.of(context);
    unawaited(
      _pushReaderRoute(
        navigator,
        book: current,
        kind: kind,
        initialChapterIndex: initialChapterIndex,
      ),
    );
  }

  Future<void> _pushReaderRoute(
    NavigatorState navigator, {
    required BookshelfBook book,
    required SourceReadingKind kind,
    int? initialChapterIndex,
  }) {
    final readerKey = GlobalKey<_ReaderRouteState>();
    void instructChapter(int chapterIndex) {
      readerKey.currentState?.applyChapterInstruction(chapterIndex);
    }

    return navigator.push<void>(
      MaterialPageRoute<void>(
        settings: RouteSettings(name: '/reader/${book.id}'),
        builder: (routeContext) => _ReaderRoute(
          key: readerKey,
          book: book,
          controller: widget.controller,
          initialKind: kind,
          initialChapterIndex: initialChapterIndex,
          onExit: () => _popNavigator(navigator),
          onOpenDetails: (current) => unawaited(
            _pushReaderDetail(
              navigator,
              current,
              picker: false,
              onChapterSelected: instructChapter,
            ),
          ),
          onSwitchSource: (current) => unawaited(
            _pushReaderDetail(
              navigator,
              current,
              picker: true,
              onChapterSelected: instructChapter,
            ),
          ),
          onDownload: _downloadCallback,
          imageService: widget.imageService,
        ),
      ),
    );
  }

  /// 阅读页内打开详情（或指定书源的换源面板）；确认阅读后弹回同一阅读路由。
  Future<void> _pushReaderDetail(
    NavigatorState navigator,
    BookshelfBook book, {
    required bool picker,
    ValueChanged<int>? onChapterSelected,
  }) {
    return navigator.push<void>(
      MaterialPageRoute<void>(
        settings: RouteSettings(name: '/detail/${book.id}'),
        builder: (routeContext) => BookDetailPage(
          controller: widget.controller,
          importService: widget.importService,
          shelfBook: book,
          openSourcePicker: picker,
          onBack: () => _popNavigator(navigator),
          onOpenBook: (target, {chapterIndex, chapter}) {
            if (chapterIndex != null) onChapterSelected?.call(chapterIndex);
            _popNavigator(navigator);
          },
          onDownload: _downloadCallback,
        ),
      ),
    );
  }

  void _popNavigator(NavigatorState navigator) {
    if (navigator.mounted && navigator.canPop()) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final controller = widget.controller;
        if (!controller.isLoaded) {
          return const ShelfSplash();
        }
        if (controller.loadError != null) {
          return Scaffold(
            backgroundColor: ShelfPalette.bgDeep,
            body: ShelfSplash(loadError: controller.loadError),
          );
        }

        final palette = ModuPalette.of(context);
        final onShelf = _tab == _shelfTab;
        final hand = controller.settings.sidebarHand;

        // 五页始终处在同一个 IndexedStack 槽位；改变导航形态、左右手或断点时只
        // 调整侧栏宽度与正文让位，不替换 IndexedStack 的父链，保留各页实例状态。
        final content = IndexedStack(
          index: _tab,
          children: [
            _buildShelfTab(controller),
            if (_visitedTabs.contains(_discoverTab))
              _buildDiscoverTab(controller)
            else
              const SizedBox.shrink(),
            if (_visitedTabs.contains(_sourcesTab))
              _buildSourcesTab(controller)
            else
              const SizedBox.shrink(),
            if (_visitedTabs.contains(_assistantTab))
              _buildAssistantTab()
            else
              const SizedBox.shrink(),
            if (_visitedTabs.contains(_browserTab))
              _buildBrowserTab()
            else
              const SizedBox.shrink(),
          ],
        );
        return PopScope(
          canPop: onShelf,
          onPopInvokedWithResult: (didPop, Object? result) {
            if (didPop) return;
            // 系统返回：抽屉打开时先收起抽屉，不既关抽屉又切 tab。
            if (_closeDrawerIfOpen()) return;
            if (_tab != _shelfTab) _selectTab(_shelfTab);
          },
          child: Scaffold(
            backgroundColor: palette.paper,
            body: ModuSidebarFrame(
              hand: hand,
              controller: _sidebarController,
              sidebarVisible: !onShelf,
              sidebarBuilder: (context, slot) => _ShellSidebar(
                tab: _tab,
                slot: slot,
                onSelect: (tab) {
                  _selectTab(tab);
                  // 手机与平板侧栏展开为覆盖层：选择入口后收起（设计稿点击规则）。
                  if (slot.tier != SidebarTier.desktop && slot.expanded) {
                    slot.collapse();
                  }
                },
                onOpenSettings: () => unawaited(
                  _openSettings(triggerLabel: '设置'),
                ),
              ),
              child: content,
            ),
          ),
        );
      },
    );
  }
}

/// 阅读路由：监听控制器解析当前书架/试读书，按真实书源类型分派阅读器。
class _ReaderRoute extends StatefulWidget {
  const _ReaderRoute({
    super.key,
    required this.book,
    required this.controller,
    required this.initialKind,
    required this.onExit,
    required this.onOpenDetails,
    required this.onSwitchSource,
    this.onDownload,
    this.imageService,
    this.initialChapterIndex,
  });

  final BookshelfBook book;
  final ReaderController controller;
  final SourceReadingKind initialKind;
  final int? initialChapterIndex;
  final VoidCallback onExit;
  final ValueChanged<BookshelfBook> onOpenDetails;
  final ValueChanged<BookshelfBook> onSwitchSource;
  final ValueChanged<BookshelfBook>? onDownload;
  final ReaderImageService? imageService;

  @override
  State<_ReaderRoute> createState() => _ReaderRouteState();
}

class _ReaderRouteState extends State<_ReaderRoute> {
  late BookshelfBook _book;
  late SourceReadingKind _kind;
  late String _signature;
  late int? _initialChapterIndex;
  int _chapterRequestId = 0;

  @override
  void initState() {
    super.initState();
    _book = _resolveBook();
    _kind = widget.initialKind;
    _signature = _signatureOf(_book);
    _initialChapterIndex = widget.initialChapterIndex;
    widget.controller.addListener(_handleControllerChanged);
  }

  /// 详情页显式选章后回到同一阅读路由：更新初始章并递增请求号，
  /// 同一章重复选择也会让阅读器回到该章章首。
  void applyChapterInstruction(int chapterIndex) {
    if (!mounted) return;
    setState(() {
      _initialChapterIndex = chapterIndex;
      _chapterRequestId++;
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleControllerChanged);
    super.dispose();
  }

  BookshelfBook _resolveBook() {
    final shelf = widget.controller.findBook(widget.book.id);
    if (shelf != null) return shelf;
    final trial = widget.controller.trialSession;
    if (trial != null && trial.bookId == widget.book.id) return trial.book;
    return widget.book;
  }

  String _signatureOf(BookshelfBook book) => [
    book.id,
    book.sourceUrl,
    book.sourceName,
    book.bookUrl,
    book.tocUrl,
  ].join('|');

  void _handleControllerChanged() {
    if (!mounted) return;
    final next = _resolveBook();
    final nextSignature = _signatureOf(next);
    if (nextSignature != _signature) {
      _signature = nextSignature;
      setState(() => _book = next);
      unawaited(_resolveKind(next));
      return;
    }
    if (!identical(next, _book)) {
      setState(() => _book = next);
    }
  }

  /// 换源后按新来源重新判定阅读形态；过期的异步结果直接丢弃。
  Future<void> _resolveKind(BookshelfBook book) async {
    final signature = _signature;
    SourceReadingKind kind;
    try {
      kind = await widget.controller.readingKindFor(book);
    } catch (_) {
      kind = SourceReadingKind.text;
    }
    if (!mounted || signature != _signature) return;
    if (kind != _kind) setState(() => _kind = kind);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (_kind == SourceReadingKind.image) {
      return ImageReaderPage(
        key: ValueKey<String>('reader:${_book.id}'),
        book: _book,
        controller: controller,
        initialChapterIndex: _initialChapterIndex,
        chapterRequestId: _chapterRequestId,
        onBack: widget.onExit,
        onOpenDetails: widget.onOpenDetails,
        onSwitchSource: widget.onSwitchSource,
        onDownload: widget.onDownload,
        imageService: widget.imageService,
      );
    }
    return ReaderPage(
      key: ValueKey<String>('reader:${_book.id}'),
      book: _book,
      controller: controller,
      readingKind: _kind,
      initialChapterIndex: _initialChapterIndex,
      chapterRequestId: _chapterRequestId,
      onBack: widget.onExit,
      onOpenDetails: widget.onOpenDetails,
      onSwitchSource: widget.onSwitchSource,
      onDownload: widget.onDownload,
      imageService: widget.imageService,
    );
  }
}

/// 发现 / 书源 / AI 助手 / 浏览器标签页的侧栏：手机 72px、平板 80px 图标栏，
/// 桌面 232px 图文侧栏，随左右手模式镜像整套位置。
class _ShellSidebar extends StatelessWidget {
  const _ShellSidebar({
    required this.tab,
    required this.slot,
    required this.onSelect,
    required this.onOpenSettings,
  });

  final int tab;
  final SidebarSlotInfo slot;
  final ValueChanged<int> onSelect;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final hand = slot.hand;
    final expanded = slot.expanded;
    final phone = slot.tier == SidebarTier.phone;
    final padding = expanded
        ? hand.expandedPadding(top: phone ? 12 : 22, bottom: phone ? 12 : 14)
        : hand.railPadding(top: phone ? 12 : 22, bottom: phone ? 12 : 14);
    final entries = <SidebarNavEntry>[
      SidebarNavEntry(
        key: const ValueKey<String>('shell-nav-shelf'),
        icon: Icons.local_library_outlined,
        selectedIcon: Icons.local_library,
        label: '书架',
        selected: tab == 0,
        onTap: () => onSelect(0),
      ),
      SidebarNavEntry(
        key: const ValueKey<String>('shell-nav-discover'),
        icon: Icons.explore_outlined,
        selectedIcon: Icons.explore,
        label: '发现',
        selected: tab == 1,
        onTap: () => onSelect(1),
      ),
      SidebarNavEntry(
        key: const ValueKey<String>('shell-nav-sources'),
        icon: Icons.source_outlined,
        selectedIcon: Icons.source,
        label: '书源',
        selected: tab == 2,
        onTap: () => onSelect(2),
      ),
      SidebarNavEntry(
        key: const ValueKey<String>('shell-nav-assistant'),
        icon: Icons.smart_toy_outlined,
        selectedIcon: Icons.smart_toy,
        label: 'AI 助手',
        selected: tab == 3,
        onTap: () => onSelect(3),
      ),
      SidebarNavEntry(
        key: const ValueKey<String>('shell-nav-browser'),
        icon: Icons.public_outlined,
        selectedIcon: Icons.public,
        label: '浏览器',
        selected: tab == 4,
        onTap: () => onSelect(4),
      ),
    ];
    final foldIcon = expanded != hand.isRight
        ? Icons.keyboard_double_arrow_left_rounded
        : Icons.keyboard_double_arrow_right_rounded;
    final foldLabel = expanded ? '收起侧边栏' : '展开侧边栏';
    return SidebarSurface(
      hand: hand,
      child: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                primary: false,
                padding: padding,
                child: SidebarNavGroup(
                  entries: entries,
                  expanded: expanded,
                  hand: hand,
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                padding.left,
                0,
                padding.right,
                padding.bottom,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SidebarActionButton(
                    key: const ValueKey<String>('shell-sidebar-settings'),
                    icon: Icons.settings_outlined,
                    label: '设置',
                    semanticLabel: '打开设置',
                    expanded: expanded,
                    hand: hand,
                    onTap: onOpenSettings,
                  ),
                  const SizedBox(height: kSidebarEntryGap),
                  if (slot.tier == SidebarTier.desktop)
                    SidebarActionButton(
                      key: const ValueKey<String>('shell-sidebar-fold'),
                      icon: foldIcon,
                      label: foldLabel,
                      expanded: expanded,
                      hand: hand,
                      filled: true,
                      onTap: slot.toggle,
                    )
                  else
                    // 移动档抽屉底部固定「收起」（拇指可达、列表滚动时留在原位）。
                    SidebarActionButton(
                      key: const ValueKey<String>('shell-sidebar-collapse'),
                      icon: hand.isRight
                          ? Icons.keyboard_double_arrow_right_rounded
                          : Icons.keyboard_double_arrow_left_rounded,
                      label: '收起',
                      semanticLabel: '收起导航',
                      expanded: expanded,
                      hand: hand,
                      filled: true,
                      onTap: slot.collapse,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「浏览器」页在浏览器服务 / Cookie 存储未注入时的占位提示。
///
/// 样式沿用 AI 助手未接入提示（安全区、可滚动、窄屏与大字兼容）。
class _BrowserShellNotice extends StatelessWidget {
  const _BrowserShellNotice();

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return SizedBox.expand(
      key: const ValueKey<String>('browser-shell-no-service'),
      child: ColoredBox(
        color: palette.paper,
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.public_outlined,
                      size: 40,
                      color: palette.muted,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      '浏览器暂不可用',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: palette.ink,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '当前没有接入浏览器服务，无法打开内嵌网页。',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: palette.muted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 从搜书页进入的书源管理独立路由（带返回顶栏，返回后由搜书页刷新范围）。
class _ShellSourcesRoute extends StatelessWidget {
  const _ShellSourcesRoute({
    required this.importService,
    required this.revision,
    required this.onBack,
    required this.onImport,
    required this.onSourcesChanged,
    required this.onSourcesCommitted,
    required this.onSearchSource,
    required this.onDiscoverSource,
  });

  final SourceImportService importService;
  final ValueListenable<int> revision;
  final VoidCallback onBack;
  final Future<void> Function(BuildContext context) onImport;
  final VoidCallback onSourcesChanged;
  final VoidCallback onSourcesCommitted;
  final ValueChanged<BookSource> onSearchSource;
  final ValueChanged<BookSource> onDiscoverSource;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final services = importService.services;
    return Scaffold(
      backgroundColor: palette.paper,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 16, 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '返回',
                    icon: const Icon(Icons.arrow_back_rounded),
                    color: palette.ink,
                    onPressed: onBack,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      '书源管理',
                      style: TextStyle(
                        color: palette.ink,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ValueListenableBuilder<int>(
                valueListenable: revision,
                builder: (context, value, _) => BookSourcesPage(
                  repository: services.repository,
                  validator: services.validator,
                  onImport: onImport,
                  onSearchSource: onSearchSource,
                  onDiscoverSource: onDiscoverSource,
                  onSourcesChanged: onSourcesChanged,
                  refreshRevision: value,
                  staticExternalSources: services.staticExternalSources,
                  jsEvaluator: services.parser.jsEvaluator,
                  loginStore: services.loginStore,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
