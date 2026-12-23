import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../application/agent_integration_controller.dart';
import '../data/reader_controller.dart';
import '../data/reader_models.dart';
import '../data/source_import_service.dart';
import 'reader_page.dart';
import 'reader_theme.dart';
import 'shelf_components.dart';
import 'shelf_page.dart';

/// 应用根组件：全局书架主题 + 书架 / 阅读页切换。
///
/// [controller] 与 [importService] 由调用方创建并持有；本组件不负责释放。
class ReaderApp extends StatelessWidget {
  const ReaderApp({
    super.key,
    required this.controller,
    required this.importService,
    this.agentController,
  });

  final ReaderController controller;
  final SourceImportService importService;

  /// Agent 接入控制器；为 null 时不显示「Agent 接入」入口（保持兼容）。
  final AgentIntegrationController? agentController;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '墨读 · legado-cross',
      debugShowCheckedModeBanner: false,
      theme: buildShelfTheme(),
      home: ReaderShell(
        controller: controller,
        importService: importService,
        agentController: agentController,
      ),
    );
  }
}

/// 书架与阅读页的外壳。
///
/// - 首次进入先 `controller.load()` 恢复书架、进度、样式与上次阅读记录，
///   加载中或读取失败时显示 [ShelfSplash]；
/// - 加载完成后若存在「上次阅读的书籍」（重开应用场景），自动进入该书阅读页，
///   由 [ReaderPage] 按保存的进度回到上次的章节与位置；用户主动返回书架后不再自动恢复；
/// - 在书架页 [ShelfPage] 与阅读页 [ReaderPage] 之间交叉淡入淡出；
/// - 打开书籍（含「从头开始」重置进度）后进入阅读页，返回或系统返回键回到书架。
class ReaderShell extends StatefulWidget {
  const ReaderShell({
    super.key,
    required this.controller,
    required this.importService,
    this.agentController,
  });

  final ReaderController controller;
  final SourceImportService importService;
  final AgentIntegrationController? agentController;

  @override
  State<ReaderShell> createState() => _ReaderShellState();
}

class _ReaderShellState extends State<ReaderShell> {
  String? _readingBookId;
  bool _restoredLastSession = false;

  @override
  void initState() {
    super.initState();
    unawaited(_restoreLastSession());
  }

  /// 加载本地数据，并在存在上次阅读记录时自动重新打开该书。
  ///
  /// 仅尝试一次：用户从阅读页返回书架后不会再被拉回阅读页。
  Future<void> _restoreLastSession() async {
    final controller = widget.controller;
    await controller.load();
    if (!mounted || _restoredLastSession) return;
    _restoredLastSession = true;
    if (_readingBookId != null || controller.loadError != null) return;
    final last = controller.lastReadBook;
    if (last == null) return;
    setState(() => _readingBookId = last.id);
  }

  Future<void> _openBook(BookshelfBook book, {bool restart = false}) async {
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
    setState(() => _readingBookId = book.id);
  }

  void _closeBook() {
    if (_readingBookId == null) return;
    setState(() => _readingBookId = null);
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

        final readingId = _readingBookId;
        final readingBook = readingId == null
            ? null
            : controller.findBook(readingId);

        final Widget page;
        if (readingBook != null) {
          page = ReaderPage(
            key: ValueKey<String>('reader:${readingBook.id}'),
            book: readingBook,
            controller: controller,
            onBack: _closeBook,
          );
        } else {
          page = ShelfPage(
            key: const ValueKey<String>('shelf'),
            controller: controller,
            importService: widget.importService,
            onOpenBook: _openBook,
            agentController: widget.agentController,
          );
        }

        return PopScope(
          canPop: readingBook == null,
          onPopInvokedWithResult: (didPop, Object? result) {
            if (!didPop && readingBook != null) _closeBook();
          },
          child: AnimatedSwitcher(
            duration: ReaderMotion.medium,
            reverseDuration: ReaderMotion.fast,
            switchInCurve: ReaderMotion.enter,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, animation) =>
                FadeTransition(opacity: animation, child: child),
            layoutBuilder: (currentChild, previousChildren) => Stack(
              fit: StackFit.expand,
              children: [...previousChildren, ?currentChild],
            ),
            child: page,
          ),
        );
      },
    );
  }
}
