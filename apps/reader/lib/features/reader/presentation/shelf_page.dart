import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../services/agent_host/agent_host.dart' show AgentMode;
import '../../../services/app_update/app_update_service.dart';
import '../application/agent_integration_controller.dart';
import '../data/reader_controller.dart';
import '../data/reader_models.dart';
import '../data/source_import_service.dart';
import 'add_source_dialog.dart';
import 'agent_integration_panel.dart';
import 'app_update_dialog.dart';
import 'embedded_agent_gate.dart';
import 'reader_theme.dart';
import 'shelf_components.dart';

/// 打开书籍回调；[restart] 为 true 表示从第一章开头重新阅读。
typedef OpenBookCallback = void Function(BookshelfBook book, {bool restart});

/// 书架页：书籍网格、空状态引导、演示书籍与添加书源入口。
///
/// - <600：单栏，顶部品牌行 + 标题 + 操作按钮 + 筛选条 + 两列自适应网格；
/// - 600–1023：单栏，三到五列网格；
/// - ≥1024：左侧固定侧栏（品牌、分组筛选、添加入口、离线提示）+ 右侧主区。
///
/// 数据全部来自 [ReaderController]（通过 ListenableBuilder 订阅刷新），
/// 本页只负责展示与触发动作。
class ShelfPage extends StatefulWidget {
  const ShelfPage({
    super.key,
    required this.controller,
    required this.importService,
    required this.onOpenBook,
    this.agentController,
    this.appUpdateService,
  });

  final ReaderController controller;
  final SourceImportService importService;
  final OpenBookCallback onOpenBook;

  /// Agent 接入控制器；为 null 时不显示 Agent 接入入口。
  final AgentIntegrationController? agentController;

  /// 阅读 App 自身更新服务；为 null 时由 [createAppUpdateService] 按平台解析，
  /// 解析结果为 null（非 Android / Windows）则不显示更新入口。
  final AppUpdateService? appUpdateService;

  @override
  State<ShelfPage> createState() => _ShelfPageState();
}

class _ShelfPageState extends State<ShelfPage> with WidgetsBindingObserver {
  ShelfFilter _filter = ShelfFilter.all;
  bool _busy = false;

  /// 离线可读章节数（null 表示尚未统计完成）。
  int? _offlineChapters;

  /// 上一次的书架签名，用于只在书架变化时刷新离线统计。
  String? _shelfSignature;

  /// 当前平台可用的应用更新服务；不支持的平台为 null。
  AppUpdateService? _appUpdateService;

  /// 更新对话框是否已打开，用于防止连点重复弹出。
  bool _appUpdateDialogOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_onControllerChanged);
    _shelfSignature = _signatureOf(widget.controller.books);
    _appUpdateService = _resolveAppUpdateService();
    unawaited(_refreshOfflineCount());
  }

  AppUpdateService? _resolveAppUpdateService() {
    final injected = widget.appUpdateService;
    if (injected != null) return injected;
    try {
      return createAppUpdateService();
    } catch (_) {
      // 平台通道不可用时静默隐藏入口，不影响书架其余功能。
      return null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 应用从后台恢复时刷新一次草案：Agent 可能在后台创建/调试了草案。
    if (state == AppLifecycleState.resumed) {
      unawaited(widget.agentController?.refreshDrafts());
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
    if (oldWidget.appUpdateService != widget.appUpdateService) {
      setState(() => _appUpdateService = _resolveAppUpdateService());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // 数据刷新
  // -------------------------------------------------------------------------

  static String _signatureOf(List<BookshelfBook> books) =>
      books.map((book) => book.id).join('|');

  void _onControllerChanged() {
    final signature = _signatureOf(widget.controller.books);
    if (signature == _shelfSignature) return;
    _shelfSignature = signature;
    unawaited(_refreshOfflineCount());
  }

  Future<void> _refreshOfflineCount() async {
    try {
      final count = await widget.controller.offlineChapterCount();
      if (!mounted || count == _offlineChapters) return;
      setState(() => _offlineChapters = count);
    } catch (_) {
      // 离线统计只用于展示，读取失败时保持原值即可。
    }
  }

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

  /// 点击应用更新入口：立即开始检查并弹出更新对话框（防连点重复弹出）。
  Future<void> _onCheckAppUpdate() async {
    final service = _appUpdateService;
    if (service == null || _appUpdateDialogOpen) return;
    _appUpdateDialogOpen = true;
    try {
      await showAppUpdateDialog(context, service: service);
    } finally {
      _appUpdateDialogOpen = false;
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
    if (_busy) return;
    final added = await showAddSourceDialog(
      context,
      controller: widget.controller,
      importService: widget.importService,
    );
    if (!mounted) return;
    if (added > 0) {
      _showSnack('已加入 $added 本书到书架，点开就能读。');
    }
  }

  Future<void> _onOpenAgent() async {
    final agent = widget.agentController;
    if (agent == null) return;
    final width = MediaQuery.sizeOf(context).width;
    await showAgentIntegrationPanel(
      context,
      controller: agent,
      formFactor: formFactorFor(width),
    );
  }

  /// 打开内嵌 dsh 会话页（仅内嵌模式下显示入口）。
  Future<void> _onOpenEmbeddedAgent() async {
    final agent = widget.agentController;
    if (agent == null) return;
    final chat = agent.ensureChatController();
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (routeContext) => Scaffold(
          backgroundColor: ShelfPalette.bg,
          body: SafeArea(
            child: EmbeddedAgentGate(
              chatController: chat,
              integrationController: agent,
              onBack: () => Navigator.of(routeContext).pop(),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _onRemove(BookshelfBook book) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(
            '移除《${book.title}》？',
            style: const TextStyle(
              color: ShelfPalette.text,
              fontFamilyFallback: kReaderSerifFallback,
              fontSize: 19,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
          ),
          content: Text(
            book.isDemo
                ? '会从书架移除这本书，同时清除它的阅读进度与本地缓存。'
                : '会从书架移除这本书，同时清除它的阅读进度与本地章节缓存。书源仍会保留。',
            style: const TextStyle(
              color: ShelfPalette.muted,
              fontSize: 13.5,
              height: 1.6,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: TextButton.styleFrom(foregroundColor: ShelfPalette.danger),
              child: const Text('移除'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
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
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        widget.controller,
        if (widget.agentController != null) widget.agentController!,
      ]),
      builder: (context, _) {
        final width = MediaQuery.sizeOf(context).width;
        final formFactor = formFactorFor(width);
        final visibleBooks = widget.controller.booksFor(_filter);
        return Scaffold(
          backgroundColor: ShelfPalette.bgDeep,
          body: ShelfBackdrop(
            child: SafeArea(
              child: formFactor.isExpanded
                  ? _buildExpandedBody(formFactor, visibleBooks)
                  : _buildSingleColumnBody(formFactor, visibleBooks),
            ),
          ),
        );
      },
    );
  }

  /// ≥1024 桌面：左侧栏 + 右侧滚动主区。
  Widget _buildExpandedBody(
    ReaderFormFactor formFactor,
    List<BookshelfBook> visibleBooks,
  ) {
    final controller = widget.controller;
    final continueBook = controller.continueReadingBook;
    final canContinue =
        continueBook != null &&
        controller.books.any((book) => book.id == continueBook.id);
    final progress = canContinue ? controller.progressFor(continueBook) : null;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ShelfSidebar(
          controller: controller,
          filter: _filter,
          onFilterChanged: _onFilterChanged,
          onAddDemo: _onAddDemo,
          onAddSource: _onAddSource,
          busy: _busy,
          offlineChapters: _offlineChapters,
          agentController: widget.agentController,
          onOpenAgent: _onOpenAgent,
          onCheckAppUpdate: _appUpdateService == null
              ? null
              : _onCheckAppUpdate,
        ),
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1240),
              child: CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(child: _buildExpandedHeader()),
                  if (canContinue && progress != null && progress.hasStarted)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(32, 0, 32, 24),
                      sliver: SliverToBoxAdapter(
                        child: ShelfContinueCard(
                          book: continueBook,
                          progress: progress,
                          onContinue: () => widget.onOpenBook(continueBook),
                          onRestart: () =>
                              widget.onOpenBook(continueBook, restart: true),
                          formFactor: formFactor,
                        ),
                      ),
                    ),
                  ..._buildContentSlivers(formFactor, visibleBooks),
                  const SliverToBoxAdapter(child: SizedBox(height: 40)),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildExpandedHeader() {
    final controller = widget.controller;
    final total = controller.books.length;
    final reading = controller.countFor(ShelfFilter.reading);
    final finished = controller.countFor(ShelfFilter.finished);

    final (String title, String subtitle) = switch (_filter) {
      ShelfFilter.all => (
        '我的书架',
        total == 0
            ? '书架还空着，先加入一本演示书籍，离线也能读。'
            : '共 $total 本 · 在读 $reading 本 · 已读完 $finished 本 · 书与进度只保存在本机',
      ),
      ShelfFilter.reading => (
        '正在读',
        reading == 0
            ? '还没有在读的书，去「全部书籍」里挑一本开始吧。'
            : '共 $reading 本在读，点开任意一本继续上次的位置。',
      ),
      ShelfFilter.finished => (
        '已读完',
        finished == 0 ? '读完一本书后，它会出现在这里。' : '共 $finished 本已读完，随时可以重新翻开。',
      ),
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 30, 32, 22),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: ShelfPalette.text,
                    fontFamilyFallback: kReaderSerifFallback,
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    height: 1.2,
                    letterSpacing: 1.0,
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: ShelfPalette.muted,
                  ),
                ),
              ],
            ),
          ),
          if (widget.agentController?.mode == AgentMode.embedded) ...[
            const SizedBox(width: 12),
            OutlinedButton.icon(
              key: const ValueKey<String>(
                'shelf-embedded-agent-button-desktop',
              ),
              onPressed: _onOpenEmbeddedAgent,
              icon: const Icon(Icons.smart_toy_outlined, size: 18),
              label: const Text('AI 助手'),
            ),
          ],
        ],
      ),
    );
  }

  /// <1024 手机与平板：单栏滚动。
  /// 手机 / 平板品牌行尾部：阅读 App 更新入口（极窄屏或大字号时收成图标），
  /// 平板档再加上 dsh 的 Agent 状态点，顺序为「更新入口、Agent 状态」。
  Widget? _buildShelfTrailing(ReaderFormFactor formFactor) {
    final service = _appUpdateService;
    final showAgentDot = formFactor.isMedium && widget.agentController != null;
    if (service == null && !showAgentDot) return null;
    final media = MediaQuery.of(context);
    final textScale = media.textScaler.scale(14) / 14;
    final iconOnly = media.size.width < 340 || textScale > 1.3;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (service != null)
          AppUpdateEntryButton(
            iconOnly: iconOnly,
            onPressed: _onCheckAppUpdate,
          ),
        if (service != null && showAgentDot) const SizedBox(width: 6),
        if (showAgentDot)
          AgentStatusDot(
            controller: widget.agentController!,
            onTap: _onOpenAgent,
          ),
      ],
    );
  }

  Widget _buildSingleColumnBody(
    ReaderFormFactor formFactor,
    List<BookshelfBook> visibleBooks,
  ) {
    final controller = widget.controller;
    final horizontal = formFactor.isCompact ? 16.0 : 24.0;
    final continueBook = controller.continueReadingBook;
    final canContinue =
        continueBook != null &&
        controller.books.any((book) => book.id == continueBook.id);
    final progress = canContinue ? controller.progressFor(continueBook) : null;
    final total = controller.books.length;
    final reading = controller.countFor(ShelfFilter.reading);
    final finished = controller.countFor(ShelfFilter.finished);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1240),
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(horizontal, 14, horizontal, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ShelfBrandRow(trailing: _buildShelfTrailing(formFactor)),
                    const SizedBox(height: 22),
                    const Text(
                      '我的书架',
                      style: TextStyle(
                        color: ShelfPalette.text,
                        fontFamilyFallback: kReaderSerifFallback,
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        height: 1.2,
                        letterSpacing: 1.0,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      total == 0
                          ? '书架还空着，先加入一本演示书籍，离线也能读。'
                          : '共 $total 本 · 在读 $reading 本 · 已读完 $finished 本',
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.5,
                        color: ShelfPalette.muted,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        FilledButton.icon(
                          onPressed: _busy ? null : _onAddDemo,
                          icon: _busy
                              ? const _ButtonSpinner()
                              : const Icon(
                                  Icons.auto_stories_rounded,
                                  size: 18,
                                ),
                          label: Text(_busy ? '正在添加…' : '加入演示书籍'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _onAddSource,
                          icon: const Icon(Icons.add_link_rounded, size: 18),
                          label: const Text('添加书源'),
                        ),
                        if (widget.agentController != null)
                          AgentEntryButton(
                            controller: widget.agentController!,
                            onPressed: _onOpenAgent,
                          ),
                        if (widget.agentController?.mode == AgentMode.embedded)
                          OutlinedButton.icon(
                            key: const ValueKey<String>(
                              'shelf-embedded-agent-button',
                            ),
                            onPressed: _onOpenEmbeddedAgent,
                            icon: const Icon(
                              Icons.smart_toy_outlined,
                              size: 18,
                            ),
                            label: const Text('AI 助手'),
                          ),
                      ],
                    ),
                    if (canContinue &&
                        progress != null &&
                        progress.hasStarted) ...[
                      const SizedBox(height: 18),
                      ShelfContinueCard(
                        book: continueBook,
                        progress: progress,
                        onContinue: () => widget.onOpenBook(continueBook),
                        onRestart: () =>
                            widget.onOpenBook(continueBook, restart: true),
                        formFactor: formFactor,
                      ),
                    ],
                    const SizedBox(height: 16),
                    ShelfFilterBar(
                      value: _filter,
                      countFor: controller.countFor,
                      onChanged: _onFilterChanged,
                    ),
                  ],
                ),
              ),
            ),
            ..._buildContentSlivers(formFactor, visibleBooks),
            const SliverToBoxAdapter(child: SizedBox(height: 40)),
          ],
        ),
      ),
    );
  }

  /// 网格 / 空状态 / 筛选空状态。
  List<Widget> _buildContentSlivers(
    ReaderFormFactor formFactor,
    List<BookshelfBook> visibleBooks,
  ) {
    final controller = widget.controller;
    final horizontal = formFactor.isCompact
        ? 16.0
        : (formFactor.isMedium ? 24.0 : 32.0);

    if (!controller.hasBooks) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(horizontal, 10, horizontal, 0),
            child: ShelfEmptyState(
              onAddDemo: _onAddDemo,
              onAddSource: _onAddSource,
              busy: _busy,
            ),
          ),
        ),
      ];
    }

    if (visibleBooks.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(horizontal, 10, horizontal, 0),
            child: ShelfFilteredEmptyState(
              filter: _filter,
              onShowAll: () => _onFilterChanged(ShelfFilter.all),
            ),
          ),
        ),
      ];
    }

    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(horizontal, 6, horizontal, 0),
        sliver: SliverLayoutBuilder(
          builder: (context, constraints) {
            final spacing = formFactor.isCompact ? 14.0 : 18.0;
            final target = formFactor.isCompact ? 140.0 : 160.0;
            final available = constraints.crossAxisExtent;
            final minColumns = formFactor.isCompact ? 2 : 3;
            final maxColumns = formFactor.isCompact
                ? 4
                : (formFactor.isMedium ? 5 : 6);
            final columns = (available / target)
                .floor()
                .clamp(minColumns, maxColumns)
                .toInt();
            final tileWidth = (available - spacing * (columns - 1)) / columns;
            final textBlock = formFactor.isCompact ? 82.0 : 88.0;
            final tileHeight = tileWidth * 4 / 3 + textBlock;

            return SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisExtent: tileHeight,
                crossAxisSpacing: spacing,
                mainAxisSpacing: spacing + 6,
              ),
              delegate: SliverChildBuilderDelegate((context, index) {
                final book = visibleBooks[index];
                return MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.15,
                  child: ShelfBookCard(
                    book: book,
                    progress: controller.progressFor(book),
                    onTap: () => widget.onOpenBook(book),
                    onRemove: () => _onRemove(book),
                    formFactor: formFactor,
                  ),
                );
              }, childCount: visibleBooks.length),
            );
          },
        ),
      ),
    ];
  }
}

/// 按钮内的加载小圆圈（琥珀按钮上用深色前景）。
class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: 16,
      height: 16,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        color: ShelfPalette.onAccent,
      ),
    );
  }
}
