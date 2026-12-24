import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../data/reader_content_repository.dart';
import '../data/reader_controller.dart';
import '../data/reader_models.dart';
import '../data/reader_settings.dart';
import 'pagination.dart';
import 'reader_style_panel.dart';
import 'reader_theme.dart';
import 'reader_toc_panel.dart';

/// 阅读页：章节正文（翻页 / 连续滚动）、目录、样式设置、进度保存与恢复。
///
/// 三档响应式：
/// - <600 手机：单栏正文，目录与样式为底部弹层；
/// - 600–1023 平板：翻页模式下可双栏（内容宽度足够时自动启用），目录与样式为底部弹层；
/// - ≥1024 桌面：左侧目录侧栏 + 中间正文 + 右侧样式面板（可开关）。
///
/// 进度真源是「章节序号 + 章节内字符偏移」：翻页、滚动、改字号、切主题、
/// 调整窗口尺寸后都通过字符偏移保持位置；离开页面时立即落盘。
class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.book,
    required this.controller,
    this.onBack,
  });

  final BookshelfBook book;
  final ReaderController controller;

  /// 自定义返回动作；为空时使用 `Navigator.maybePop`。
  final VoidCallback? onBack;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> with WidgetsBindingObserver {
  // ---- 样式 ----
  late ReaderSettings _settings;

  // ---- 目录与章节 ----
  List<ChapterInfo>? _toc;
  bool _tocLoading = false;
  String? _tocError;
  String? _tocErrorDetail;
  bool _tocErrorCanRetry = true;

  ChapterText? _chapter;
  int _chapterIndex = 0;
  bool _chapterLoading = false;
  int? _jumpingIndex;
  String? _chapterError;
  String? _chapterErrorDetail;
  bool _chapterErrorCanRetry = true;
  int _chapterRequestId = 0;
  int? _failedIndex;
  int? _failedOffset;
  bool _failedToEnd = false;

  // ---- 分页 / 滚动 ----
  ChapterPagination? _pagination;
  String? _paginationKey;
  bool _paginationRebuildScheduled = false;
  int _pageIndex = 0;
  int _layoutColumns = 1;
  int _turnDirection = 1;

  /// 当前阅读位置（规范化正文字符偏移，翻页模式真源）。
  int _pendingOffset = 0;

  ReaderPageMode? _activeMode;

  late final ScrollController _scrollController;
  double _scrollFraction = 0;
  double _scrollRestoreFraction = 0;
  int _scrollCharOffset = 0;
  bool _scrollNeedRestore = false;
  late final ValueNotifier<double> _scrollFractionNotifier;

  // ---- 界面状态 ----
  bool _chromeVisible = true;
  bool? _tocSideOpen;
  bool? _styleSideOpen;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settings = widget.controller.settings;
    final progress = widget.controller.progressFor(widget.book);
    _chapterIndex = progress?.chapterIndex ?? 0;
    _pendingOffset = progress?.charOffset ?? 0;
    _scrollCharOffset = _pendingOffset;
    final length = progress?.chapterLength ?? 0;
    _scrollFraction = length > 0 ? (progress!.charOffset / length).clamp(0.0, 1.0).toDouble() : 0;
    _scrollRestoreFraction = _scrollFraction;
    _scrollFractionNotifier = ValueNotifier<double>(_scrollFraction);
    _scrollController = ScrollController();
    // 书架上的提示条不应跟进阅读页、遮住底栏的翻章按钮。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    });
    unawaited(_loadInitial());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _persistProgress(immediate: true);
    unawaited(widget.controller.flush());
    _scrollController.dispose();
    _scrollFractionNotifier.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive || state == AppLifecycleState.hidden) {
      _persistProgress(immediate: true);
    }
  }

  // -------------------------------------------------------------------------
  // 加载
  // -------------------------------------------------------------------------

  Future<void> _loadInitial() async {
    if (_tocLoading) return;
    setState(() {
      _tocLoading = true;
      _tocError = null;
      _tocErrorDetail = null;
      _tocErrorCanRetry = true;
    });
    try {
      final toc = await widget.controller.content.loadToc(widget.book);
      if (!mounted) return;
      if (toc.isEmpty) {
        setState(() {
          _toc = toc;
          _tocLoading = false;
          _tocError = '这本书的目录是空的，可以返回书架换一本，或检查书源规则。';
          _tocErrorCanRetry = false;
        });
        return;
      }
      final clampedIndex = _chapterIndex.clamp(0, toc.length - 1);
      setState(() {
        _toc = toc;
        _tocLoading = false;
        _tocError = null;
        _chapterIndex = clampedIndex;
      });
      unawaited(widget.controller.markActive(widget.book.id));
      await _loadChapter(clampedIndex, restoreOffset: _pendingOffset);
    } on ReaderLoadException catch (error) {
      if (!mounted) return;
      setState(() {
        _tocLoading = false;
        _tocError = error.message;
        _tocErrorDetail = error.detail;
        _tocErrorCanRetry = error.canRetry;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _tocLoading = false;
        _tocError = '目录加载失败，请稍后重试。';
        _tocErrorDetail = null;
        _tocErrorCanRetry = true;
      });
    }
  }

  Future<void> _loadChapter(int index, {int? restoreOffset, bool toEnd = false}) async {
    final toc = _toc;
    if (toc == null || toc.isEmpty) return;
    if (index < 0 || index >= toc.length) return;
    if (_chapterLoading && _jumpingIndex == index) return;

    final requestId = ++_chapterRequestId;
    setState(() {
      _chapterLoading = true;
      _jumpingIndex = index;
      _chapterError = null;
      _chapterErrorDetail = null;
      _chapterErrorCanRetry = true;
    });

    try {
      final text = await widget.controller.content.loadChapter(widget.book, index);
      if (!mounted || requestId != _chapterRequestId) return;
      final length = text.charLength;
      final target = (toEnd ? length : (restoreOffset ?? 0)).clamp(0, length).toInt();
      final fraction = length > 0 ? target / length : 0.0;
      setState(() {
        _chapterIndex = index;
        _chapter = text;
        _chapterLoading = false;
        _jumpingIndex = null;
        _chapterError = null;
        _pendingOffset = target;
        _pageIndex = 0;
        _pagination = null;
        _paginationKey = null;
        _scrollCharOffset = target;
        _scrollFraction = fraction;
        _scrollRestoreFraction = fraction;
        _scrollFractionNotifier.value = fraction;
        _scrollNeedRestore = true;
        _turnDirection = 1;
        _failedIndex = null;
        _failedOffset = null;
        _failedToEnd = false;
      });
      _persistProgress(immediate: true);
    } on ReaderLoadException catch (error) {
      if (!mounted || requestId != _chapterRequestId) return;
      _handleChapterFailure(
        error.message,
        detail: error.detail,
        canRetry: error.canRetry,
        index: index,
        restoreOffset: restoreOffset,
        toEnd: toEnd,
      );
    } catch (_) {
      if (!mounted || requestId != _chapterRequestId) return;
      _handleChapterFailure(
        '章节加载失败，请稍后重试。',
        canRetry: true,
        index: index,
        restoreOffset: restoreOffset,
        toEnd: toEnd,
      );
    }
  }

  void _handleChapterFailure(
    String message, {
    String? detail,
    required bool canRetry,
    required int index,
    int? restoreOffset,
    bool toEnd = false,
  }) {
    final hasContent = _chapter != null;
    setState(() {
      _chapterLoading = false;
      _jumpingIndex = null;
      if (!hasContent) {
        _chapterError = message;
        _chapterErrorDetail = detail;
        _chapterErrorCanRetry = canRetry;
        _failedIndex = index;
        _failedOffset = restoreOffset;
        _failedToEnd = toEnd;
      }
    });
    if (hasContent) {
      _showMessage(message);
    }
  }

  void _retryChapter() {
    final index = _failedIndex ?? _chapterIndex;
    _loadChapter(index, restoreOffset: _failedOffset, toEnd: _failedToEnd);
  }

  // -------------------------------------------------------------------------
  // 进度
  // -------------------------------------------------------------------------

  int get _currentCharOffset => _activeMode == ReaderPageMode.scroll ? _scrollCharOffset : _pendingOffset;

  void _persistProgress({bool immediate = false}) {
    final toc = _toc;
    final chapter = _chapter;
    if (toc == null || toc.isEmpty || chapter == null) return;
    final offset = _currentCharOffset.clamp(0, chapter.charLength).toInt();
    final progress = ReadingProgress(
      bookId: widget.book.id,
      chapterIndex: _chapterIndex,
      charOffset: offset,
      chapterLength: chapter.charLength,
      chapterCount: toc.length,
      updatedAt: DateTime.now(),
    );
    unawaited(widget.controller.saveProgress(progress, notify: false, immediate: immediate));
  }

  // -------------------------------------------------------------------------
  // 交互
  // -------------------------------------------------------------------------

  ReaderPageMode _resolvedModeFor(ReaderSettings settings, double windowWidth) {
    if (settings.pageMode != ReaderPageMode.auto) return settings.pageMode;
    return windowWidth >= 1024 ? ReaderPageMode.scroll : ReaderPageMode.paged;
  }

  /// 同步「排版模式」切换：翻页 ↔ 滚动时用字符偏移衔接阅读位置。
  void _syncMode(ReaderPageMode mode) {
    final previous = _activeMode;
    if (previous == mode) return;
    _activeMode = mode;
    final chapter = _chapter;
    if (chapter == null) return;
    if (mode == ReaderPageMode.scroll) {
      if (previous == ReaderPageMode.paged) {
        _scrollCharOffset = _pendingOffset;
        final length = chapter.charLength;
        _scrollFraction = length > 0 ? (_pendingOffset / length).clamp(0.0, 1.0).toDouble() : 0;
      }
      _scrollRestoreFraction = _scrollFraction;
      _scrollFractionNotifier.value = _scrollFraction;
      _scrollNeedRestore = true;
    } else {
      if (previous == ReaderPageMode.scroll) {
        _pendingOffset = _scrollCharOffset;
      }
      _pagination = null;
      _paginationKey = null;
    }
  }

  void _applySettings(ReaderSettings next) {
    if (next == _settings) return;
    setState(() {
      _settings = next;
    });
    unawaited(widget.controller.updateSettings(next));
  }

  void _toggleChrome() {
    setState(() {
      _chromeVisible = !_chromeVisible;
    });
  }

  void _turnPage(int delta) {
    final pagination = _pagination;
    if (pagination == null || _chapter == null || _chapterLoading) return;
    final step = _layoutColumns;
    final current = _pageIndex.clamp(0, pagination.pageCount - 1);
    final target = delta > 0 ? ((current ~/ step) + 1) * step : ((current ~/ step) - 1) * step;
    if (target >= 0 && target < pagination.pageCount) {
      setState(() {
        _turnDirection = delta;
        _pageIndex = target;
        _pendingOffset = pagination.offsetForPage(target);
      });
      _persistProgress();
      return;
    }
    if (delta > 0) {
      _jumpChapter(_chapterIndex + 1);
    } else {
      _jumpChapter(_chapterIndex - 1, toEnd: true);
    }
  }

  void _jumpChapter(int index, {bool toEnd = false}) {
    final toc = _toc;
    if (toc == null || toc.isEmpty || _chapterLoading) return;
    if (index < 0) {
      _showMessage('已经是第一章了。');
      return;
    }
    if (index >= toc.length) {
      _showMessage('已经是最后一章了。');
      return;
    }
    unawaited(_loadChapter(index, restoreOffset: toEnd ? null : 0, toEnd: toEnd));
  }

  void _prevChapter() {
    if (_chapterIndex <= 0) {
      _showMessage('已经是第一章了。');
      return;
    }
    _jumpChapter(_chapterIndex - 1);
  }

  void _nextChapter() {
    final toc = _toc;
    if (toc == null || toc.isEmpty) return;
    if (_chapterIndex >= toc.length - 1) {
      _showMessage('已经是最后一章了。');
      return;
    }
    _jumpChapter(_chapterIndex + 1);
  }

  void _handleBack() {
    _persistProgress(immediate: true);
    final onBack = widget.onBack;
    if (onBack != null) {
      onBack();
      return;
    }
    final navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop();
  }

  void _showMessage(String message) {
    if (!mounted) return;
    final palette = _settings.palette;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: TextStyle(
            fontSize: 13.5,
            color: palette.isDark ? palette.text : palette.onAccent,
            fontFamilyFallback: kShelfSansFallback,
          ),
        ),
        behavior: SnackBarBehavior.floating,
        backgroundColor: palette.isDark ? palette.surface : palette.text,
        elevation: 0,
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 18),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_activeMode != ReaderPageMode.paged) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.pageDown || key == LogicalKeyboardKey.space) {
      _turnPage(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.pageUp) {
      _turnPage(-1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _openToc() {
    final isDesktop = formFactorFor(MediaQuery.sizeOf(context).width).isExpanded;
    if (isDesktop) {
      setState(() {
        _tocSideOpen = !(_tocSideOpen ?? true);
      });
      return;
    }
    final palette = _settings.palette;
    final screenHeight = MediaQuery.sizeOf(context).height;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: palette.surface,
      barrierColor: palette.overlayScrim,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      constraints: BoxConstraints(maxWidth: 560, maxHeight: screenHeight * 0.76),
      builder: (sheetContext) {
        return SizedBox(
          height: screenHeight * 0.66,
          child: ReaderTocPanel(
            toc: _toc ?? const <ChapterInfo>[],
            currentIndex: _chapterIndex,
            palette: _settings.palette,
            bookTitle: widget.book.title,
            loading: _tocLoading,
            error: _tocError,
            jumpingIndex: _jumpingIndex,
            onClose: () => Navigator.of(sheetContext).pop(),
            onRetry: () {
              Navigator.of(sheetContext).pop();
              unawaited(_loadInitial());
            },
            onSelect: (index) {
              Navigator.of(sheetContext).pop();
              if (index != _chapterIndex || _chapter == null) {
                _jumpChapter(index);
              }
            },
          ),
        );
      },
    );
  }

  void _openStyle() {
    final isDesktop = formFactorFor(MediaQuery.sizeOf(context).width).isExpanded;
    if (isDesktop) {
      setState(() {
        _styleSideOpen = !(_styleSideOpen ?? false);
      });
      return;
    }
    final palette = _settings.palette;
    final screenHeight = MediaQuery.sizeOf(context).height;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: palette.surface,
      barrierColor: palette.overlayScrim,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      constraints: BoxConstraints(maxWidth: 620, maxHeight: screenHeight * 0.86),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return ConstrainedBox(
              constraints: BoxConstraints(maxHeight: math.min(screenHeight * 0.8, 600)),
              child: ReaderStylePanel(
                settings: _settings,
                onChanged: (next) {
                  _applySettings(next);
                  setSheetState(() {});
                },
                onClose: () => Navigator.of(sheetContext).pop(),
              ),
            );
          },
        );
      },
    );
  }

  // -------------------------------------------------------------------------
  // 滚动模式
  // -------------------------------------------------------------------------

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    if (metrics.maxScrollExtent <= 0) return false;
    final fraction = (metrics.pixels / metrics.maxScrollExtent).clamp(0.0, 1.0).toDouble();
    if ((fraction - _scrollFraction).abs() < 0.0002) return false;
    _scrollFraction = fraction;
    _scrollFractionNotifier.value = fraction;
    final length = _chapter?.charLength ?? 0;
    _scrollCharOffset = (fraction * length).round();
    _persistProgress();
    return false;
  }

  void _applyScrollRestore() {
    if (!mounted) return;
    final chapter = _chapter;
    if (chapter == null) return;
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.maxScrollExtent <= 0) {
      // 整章不足一屏：视为已读完整章。
      _scrollFraction = 1;
      _scrollFractionNotifier.value = 1;
      _scrollCharOffset = chapter.charLength;
      _persistProgress();
      return;
    }
    final target = (_scrollRestoreFraction.clamp(0.0, 1.0)) * position.maxScrollExtent;
    _scrollController.jumpTo(target);
  }

  // -------------------------------------------------------------------------
  // 构建
  // -------------------------------------------------------------------------

  String get _chapterTitle {
    final toc = _toc;
    if (toc != null && _chapterIndex >= 0 && _chapterIndex < toc.length) {
      return toc[_chapterIndex].title;
    }
    return _chapter?.title ?? '';
  }

  @override
  Widget build(BuildContext context) {
    final windowWidth = MediaQuery.sizeOf(context).width;
    final mode = _resolvedModeFor(_settings, windowWidth);
    _syncMode(mode);
    final palette = _settings.palette;
    final isDesktop = formFactorFor(windowWidth).isExpanded;

    return PopScope(
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) unawaited(widget.controller.flush());
      },
      child: Scaffold(
        backgroundColor: palette.background,
        resizeToAvoidBottomInset: false,
        body: Focus(
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final readerColumn = _buildReaderColumn(mode: mode, isDesktop: isDesktop);
              if (!isDesktop) return readerColumn;
              final showTocSide = _tocSideOpen ?? true;
              final showStyleSide = _styleSideOpen ?? false;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (showTocSide) ...<Widget>[
                    SizedBox(
                      width: 268,
                      child: _buildTocPanel(
                        onClose: () {
                          setState(() {
                            _tocSideOpen = false;
                          });
                        },
                      ),
                    ),
                    VerticalDivider(width: 1, thickness: 1, color: palette.divider),
                  ],
                  Expanded(child: readerColumn),
                  if (showStyleSide) ...<Widget>[
                    VerticalDivider(width: 1, thickness: 1, color: palette.divider),
                    SizedBox(
                      width: 316,
                      child: ReaderStylePanel(
                        settings: _settings,
                        onChanged: _applySettings,
                        onClose: () {
                          setState(() {
                            _styleSideOpen = false;
                          });
                        },
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildTocPanel({required VoidCallback onClose}) {
    return ReaderTocPanel(
      toc: _toc ?? const <ChapterInfo>[],
      currentIndex: _chapterIndex,
      palette: _settings.palette,
      bookTitle: widget.book.title,
      loading: _tocLoading,
      error: _tocError,
      jumpingIndex: _jumpingIndex,
      onClose: onClose,
      onRetry: _tocErrorCanRetry ? () => unawaited(_loadInitial()) : null,
      onSelect: (index) {
        if (_chapterLoading || (index == _chapterIndex && _chapter != null)) return;
        unawaited(_loadChapter(index, restoreOffset: 0));
      },
    );
  }

  Widget _buildReaderColumn({required ReaderPageMode mode, required bool isDesktop}) {
    final palette = _settings.palette;
    final chromeVisible = _chromeVisible || mode == ReaderPageMode.scroll;
    return Column(
      children: <Widget>[
        _ChromeRegion(visible: chromeVisible, child: _buildTopBar(palette, isDesktop: isDesktop)),
        Expanded(child: _buildBodyArea(mode: mode)),
        _ChromeRegion(visible: chromeVisible, child: _buildBottomBar(palette, mode)),
      ],
    );
  }

  Widget _buildTopBar(ReaderThemePalette palette, {required bool isDesktop}) {
    final chapterLabel = _chapterLoading ? '正在加载章节…' : _chapterTitle;
    return Material(
      color: palette.background,
      child: SafeArea(
        bottom: false,
        child: Container(
          height: 54,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: palette.divider.withValues(alpha: 0.75))),
          ),
          child: Row(
            children: <Widget>[
              _ChromeButton(
                icon: Icons.arrow_back_rounded,
                tooltip: '返回书架',
                palette: palette,
                onTap: _handleBack,
              ),
              const SizedBox(width: 2),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      widget.book.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.3,
                        color: palette.text,
                        fontFamilyFallback: kReaderSerifFallback,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      chapterLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: palette.secondaryText,
                        fontFamilyFallback: kShelfSansFallback,
                      ),
                    ),
                  ],
                ),
              ),
              _ChromeButton(
                icon: Icons.format_list_bulleted_rounded,
                tooltip: '目录',
                palette: palette,
                active: isDesktop && (_tocSideOpen ?? true),
                onTap: _openToc,
              ),
              _ChromeButton(
                icon: Icons.text_fields_rounded,
                tooltip: '样式设置',
                palette: palette,
                active: isDesktop && (_styleSideOpen ?? false),
                onTap: _openStyle,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomBar(ReaderThemePalette palette, ReaderPageMode mode) {
    final toc = _toc ?? const <ChapterInfo>[];
    final total = toc.length;
    final hasContent = _chapter != null;
    final chapterLabel = total > 0 ? '第 ${(_chapterIndex + 1).clamp(1, total)}/$total 章' : '';
    final canPrev = hasContent && !_chapterLoading && _chapterIndex > 0;
    final canNext = hasContent && !_chapterLoading && total > 0 && _chapterIndex < total - 1;
    // 目录尚未加载（total == 0）时没有章数可用，回退到已保存进度；
    // 连保存进度也没有则不显示百分比，避免把加载状态误显示为全书 0%。
    final savedProgress = total > 0 ? null : widget.controller.progressFor(widget.book);
    final double? savedFraction =
        savedProgress != null && savedProgress.chapterCount > 0 ? savedProgress.bookFraction : null;

    final Widget progress;
    if (mode == ReaderPageMode.scroll) {
      progress = ValueListenableBuilder<double>(
        valueListenable: _scrollFractionNotifier,
        builder: (context, fraction, _) {
          final double? bookFraction = total > 0
              ? ((_chapterIndex + fraction) / total).clamp(0.0, 1.0).toDouble()
              : savedFraction;
          final top = bookFraction != null ? '全书 ${percentLabel(bookFraction)}' : '';
          return _ProgressText(top: top, bottom: chapterLabel, palette: palette);
        },
      );
    } else {
      final pagination = _pagination;
      final columns = _layoutColumns;
      final pageCount = pagination?.pageCount ?? 0;
      final current = pageCount > 0 ? _pageIndex.clamp(0, pageCount - 1) : 0;
      final String pageLabel;
      if (pagination == null || pageCount == 0) {
        pageLabel = chapterLabel;
      } else if (columns == 2) {
        final first = (current ~/ 2) * 2;
        final last = math.min(first + 1, pageCount - 1);
        final pageText = first == last ? '第 ${first + 1}/$pageCount 页' : '第 ${first + 1}–${last + 1}/$pageCount 页';
        pageLabel = '$pageText · $chapterLabel';
      } else {
        pageLabel = '第 ${current + 1}/$pageCount 页 · $chapterLabel';
      }
      // 分页在布局阶段完成，首帧底栏可能还没有 _pagination；
      // 此时按当前章节与字符偏移估算全书进度，避免误显示 0%。
      final double? fraction;
      if (pagination != null && total > 0) {
        fraction = ((_chapterIndex + pagination.fractionForPage(current)) / total).clamp(0.0, 1.0).toDouble();
      } else if (total > 0) {
        final chapterLength = _chapter?.charLength ?? 0;
        final chapterFraction = chapterLength > 0
            ? (_pendingOffset / chapterLength).clamp(0.0, 1.0).toDouble()
            : 0.0;
        fraction = ((_chapterIndex + chapterFraction) / total).clamp(0.0, 1.0).toDouble();
      } else {
        fraction = savedFraction;
      }
      final top = fraction != null ? '全书 ${percentLabel(fraction)}' : '';
      progress = _ProgressText(top: top, bottom: pageLabel, palette: palette);
    }

    return Material(
      color: palette.background,
      child: SafeArea(
        top: false,
        child: Container(
          height: 54,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: palette.divider.withValues(alpha: 0.75))),
          ),
          child: Row(
            children: <Widget>[
              _ChapterStepButton(
                label: '上一章',
                icon: Icons.keyboard_double_arrow_left_rounded,
                palette: palette,
                enabled: canPrev,
                onTap: _prevChapter,
              ),
              Expanded(child: progress),
              _ChapterStepButton(
                label: '下一章',
                icon: Icons.keyboard_double_arrow_right_rounded,
                palette: palette,
                enabled: canNext,
                trailingIcon: true,
                onTap: _nextChapter,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBodyArea({required ReaderPageMode mode}) {
    final palette = _settings.palette;
    final toc = _toc;

    if (_tocError != null && (toc == null || toc.isEmpty)) {
      return _ReaderStatusView(
        palette: palette,
        icon: Icons.cloud_off_rounded,
        title: '目录加载失败',
        message: _tocError!,
        detail: _tocErrorDetail,
        onRetry: _tocErrorCanRetry ? () => unawaited(_loadInitial()) : null,
        onBack: _handleBack,
      );
    }
    if (toc == null) {
      return _ReaderStatusView(palette: palette, loading: true, message: '正在加载目录…');
    }

    final chapter = _chapter;
    if (chapter == null) {
      if (_chapterError != null) {
        return _ReaderStatusView(
          palette: palette,
          icon: Icons.menu_book_rounded,
          title: '章节加载失败',
          message: _chapterError!,
          detail: _chapterErrorDetail,
          onRetry: _chapterErrorCanRetry ? _retryChapter : null,
          onBack: _handleBack,
        );
      }
      return _ReaderStatusView(
        palette: palette,
        loading: true,
        message: _chapterLoading ? '正在加载章节…' : '准备中…',
      );
    }

    if (chapter.paragraphs.isEmpty) {
      return _ReaderStatusView(
        palette: palette,
        icon: Icons.article_rounded,
        title: '本章暂无正文',
        message: '可能是书源规则没有匹配到正文，可以尝试上一章或下一章。',
        onBack: null,
        onRetry: _chapterIndex < (toc.length - 1) ? _nextChapter : null,
        retryLabel: '下一章',
        showBack: false,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (mode == ReaderPageMode.scroll) {
          return _buildScrollLayout(constraints, chapter, palette);
        }
        return _buildPagedLayout(constraints, chapter, palette);
      },
    );
  }

  // ---- 翻页模式 ----

  /// 分页在布局阶段完成，不能直接 setState；调度一帧后重建，让底栏读到页码与真实进度。
  /// 用标志避免同一轮布局重复调度；重建后分页键已匹配，不会再进入分页分支，不会形成循环。
  void _schedulePaginationRebuild() {
    if (_paginationRebuildScheduled) return;
    _paginationRebuildScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _paginationRebuildScheduled = false;
      if (!mounted) return;
      setState(() {});
    });
  }

  Widget _buildPagedLayout(BoxConstraints constraints, ChapterText chapter, ReaderThemePalette palette) {
    final windowWidth = MediaQuery.sizeOf(context).width;
    final horizontalPadding = _settings.horizontalPadding(windowWidth);
    final availWidth = constraints.maxWidth;
    final availHeight = constraints.maxHeight;
    final rawContentWidth = math.min(availWidth - horizontalPadding * 2, ReaderSettings.contentMaxWidth);
    final contentWidth = math.max(160.0, rawContentWidth);
    final verticalPadding = availHeight < 280 ? 8.0 : 18.0;
    final contentHeight = math.max(80.0, availHeight - verticalPadding * 2);
    const columnGap = 36.0;
    final columns = contentWidth >= 660 ? 2 : 1;
    final pageWidth = columns == 2 ? (contentWidth - columnGap) / 2 : contentWidth;
    final pageHeight = contentHeight;

    final signature = readerLayoutSignature(settings: _settings, maxWidth: pageWidth, maxHeight: pageHeight, showTitle: true);
    final layoutKey = '${widget.book.id}|$_chapterIndex|$columns|$signature';

    if (_paginationKey != layoutKey || _pagination == null) {
      final pagination = paginateChapter(
        title: chapter.title,
        paragraphs: chapter.paragraphs,
        settings: _settings,
        maxWidth: pageWidth,
        maxHeight: pageHeight,
        showTitle: true,
      );
      _pagination = pagination;
      _paginationKey = layoutKey;
      _pageIndex = pagination.pageIndexForOffset(_pendingOffset);
      _pendingOffset = pagination.offsetForPage(_pageIndex);
      _schedulePaginationRebuild();
    }
    _layoutColumns = columns;
    final pagination = _pagination!;
    final current = _pageIndex.clamp(0, pagination.pageCount - 1);
    final spread = current ~/ columns;
    final firstPage = spread * columns;

    final spreadChildren = <Widget>[];
    for (var i = 0; i < columns; i++) {
      if (i > 0) spreadChildren.add(const SizedBox(width: columnGap));
      final index = firstPage + i;
      spreadChildren.add(
        SizedBox(
          width: pageWidth,
          height: pageHeight,
          child: index < pagination.pageCount
              ? _PageContent(slice: pagination.pages[index], settings: _settings)
              : const SizedBox.shrink(),
        ),
      );
    }

    final spreadKey = ValueKey<String>('paged-${widget.book.id}-$_chapterIndex-$firstPage-${layoutKey.hashCode}');

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) {
        final x = details.localPosition.dx;
        if (x < availWidth * 0.27) {
          _turnPage(-1);
        } else if (x > availWidth * 0.73) {
          _turnPage(1);
        } else {
          _toggleChrome();
        }
      },
      child: ClipRect(
        child: Center(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: verticalPadding),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 210),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: _pageTransition,
              child: KeyedSubtree(
                key: spreadKey,
                child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: spreadChildren),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _pageTransition(Widget child, Animation<double> animation) {
    final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
    final slide = Tween<Offset>(begin: Offset(0.045 * _turnDirection, 0), end: Offset.zero).animate(curved);
    return FadeTransition(opacity: animation, child: SlideTransition(position: slide, child: child));
  }

  // ---- 滚动模式 ----

  Widget _buildScrollLayout(BoxConstraints constraints, ChapterText chapter, ReaderThemePalette palette) {
    if (_scrollNeedRestore) {
      _scrollNeedRestore = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _applyScrollRestore());
    }
    final windowWidth = MediaQuery.sizeOf(context).width;
    final horizontalPadding = _settings.horizontalPadding(windowWidth);
    final bodyStyle = readerBodyTextStyle(_settings);
    final titleStyle = readerPageTitleStyle(_settings);
    final paragraphs = chapter.paragraphs;
    final toc = _toc ?? const <ChapterInfo>[];
    final paragraphGap = _settings.paragraphGapPixels();
    final align = _textAlignFor(_settings.align);
    final indent = _settings.firstLineIndent ? ReaderSettings.indentPrefix : '';
    final hasPrev = _chapterIndex > 0;
    final hasNext = _chapterIndex < toc.length - 1;

    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: MediaQuery.withNoTextScaling(
        child: SingleChildScrollView(
          controller: _scrollController,
          physics: const ClampingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(horizontalPadding, 18, horizontalPadding, 36),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: ReaderSettings.contentMaxWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(chapter.title, style: titleStyle, textAlign: TextAlign.start),
                  SizedBox(height: readerTitleGap(_settings)),
                  for (var i = 0; i < paragraphs.length; i++)
                    Padding(
                      padding: EdgeInsets.only(top: i == 0 ? 0 : paragraphGap),
                      child: Text('$indent${paragraphs[i]}', style: bodyStyle, textAlign: align),
                    ),
                  const SizedBox(height: 36),
                  if (hasPrev || hasNext)
                    Row(
                      children: <Widget>[
                        if (hasPrev)
                          Expanded(
                            child: _ChapterEndCard(
                              palette: palette,
                              label: '上一章',
                              title: toc[_chapterIndex - 1].title,
                              icon: Icons.chevron_left_rounded,
                              onTap: _prevChapter,
                            ),
                          ),
                        if (hasPrev && hasNext) const SizedBox(width: 12),
                        if (hasNext)
                          Expanded(
                            child: _ChapterEndCard(
                              palette: palette,
                              label: '下一章',
                              title: toc[_chapterIndex + 1].title,
                              icon: Icons.chevron_right_rounded,
                              trailingIcon: true,
                              onTap: _nextChapter,
                            ),
                          ),
                      ],
                    ),
                  if (!hasNext)
                    Padding(
                      padding: EdgeInsets.only(top: hasPrev ? 16 : 0),
                      child: Center(
                        child: Text(
                          '已读到最后一章 · 感谢阅读',
                          style: TextStyle(
                            fontSize: 13,
                            letterSpacing: 0.6,
                            color: palette.secondaryText,
                            fontFamilyFallback: kShelfSansFallback,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 私有组件
// ---------------------------------------------------------------------------

TextAlign _textAlignFor(ReaderAlign align) {
  return switch (align) {
    ReaderAlign.justify => TextAlign.justify,
    ReaderAlign.start => TextAlign.start,
    ReaderAlign.center => TextAlign.center,
  };
}

/// 顶栏 / 底栏的显隐过渡（保留占位，避免正文区域尺寸变化引起重新分页）。
class _ChromeRegion extends StatelessWidget {
  const _ChromeRegion({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: ReaderMotion.fast,
        curve: ReaderMotion.enter,
        child: child,
      ),
    );
  }
}

class _ChromeButton extends StatelessWidget {
  const _ChromeButton({
    required this.icon,
    required this.tooltip,
    required this.palette,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final ReaderThemePalette palette;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(icon, size: 22, color: active ? palette.accent : palette.text),
      style: IconButton.styleFrom(
        backgroundColor: active ? palette.accent.withValues(alpha: 0.14) : Colors.transparent,
        minimumSize: const Size(42, 42),
        padding: EdgeInsets.zero,
      ),
    );
  }
}

class _ChapterStepButton extends StatelessWidget {
  const _ChapterStepButton({
    required this.label,
    required this.icon,
    required this.palette,
    required this.enabled,
    required this.onTap,
    this.trailingIcon = false,
  });

  final String label;
  final IconData icon;
  final ReaderThemePalette palette;
  final bool enabled;
  final VoidCallback onTap;
  final bool trailingIcon;

  @override
  Widget build(BuildContext context) {
    final color = enabled ? palette.text : palette.secondaryText.withValues(alpha: 0.4);
    return TextButton(
      onPressed: enabled ? onTap : null,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        minimumSize: const Size(62, 40),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (!trailingIcon) ...<Widget>[
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 2),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: color,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
          if (trailingIcon) ...<Widget>[
            const SizedBox(width: 2),
            Icon(icon, size: 18, color: color),
          ],
        ],
      ),
    );
  }
}

class _ProgressText extends StatelessWidget {
  const _ProgressText({required this.top, required this.bottom, required this.palette});

  final String top;
  final String bottom;
  final ReaderThemePalette palette;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        Text(
          top,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: palette.text,
            fontFamilyFallback: kShelfSansFallback,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 1),
        Text(
          bottom,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 11,
            color: palette.secondaryText,
            fontFamilyFallback: kShelfSansFallback,
          ),
        ),
      ],
    );
  }
}

/// 单页正文：按分页块顺序排版，样式与测量时完全一致。
class _PageContent extends StatelessWidget {
  const _PageContent({required this.slice, required this.settings});

  final PageSlice slice;
  final ReaderSettings settings;

  @override
  Widget build(BuildContext context) {
    final bodyStyle = readerBodyTextStyle(settings);
    final titleStyle = readerPageTitleStyle(settings);
    final paragraphGap = settings.paragraphGapPixels();
    final titleGap = readerTitleGap(settings);
    final align = _textAlignFor(settings.align);

    final children = <Widget>[];
    for (var i = 0; i < slice.blocks.length; i++) {
      final block = slice.blocks[i];
      final top = i > 0 && !block.isTitle && block.isParagraphStart ? paragraphGap : 0.0;
      final bottom = block.isTitle ? titleGap : 0.0;
      children.add(
        Padding(
          padding: EdgeInsets.only(top: top, bottom: bottom),
          child: Text(
            block.text,
            style: block.isTitle ? titleStyle : bodyStyle,
            textAlign: block.isTitle ? TextAlign.start : align,
            softWrap: true,
          ),
        ),
      );
    }

    return ClipRect(
      child: MediaQuery.withNoTextScaling(
        child: SingleChildScrollView(
          primary: false,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        ),
      ),
    );
  }
}

/// 章末导航卡片（滚动模式）。
class _ChapterEndCard extends StatelessWidget {
  const _ChapterEndCard({
    required this.palette,
    required this.label,
    required this.title,
    required this.icon,
    required this.onTap,
    this.trailingIcon = false,
  });

  final ReaderThemePalette palette;
  final String label;
  final String title;
  final IconData icon;
  final VoidCallback onTap;
  final bool trailingIcon;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: palette.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: palette.divider),
          ),
          child: Row(
            children: <Widget>[
              if (!trailingIcon) ...<Widget>[
                Icon(icon, size: 20, color: palette.accent),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: trailingIcon ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                        color: palette.accent,
                        fontFamilyFallback: kShelfSansFallback,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: trailingIcon ? TextAlign.end : TextAlign.start,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                        fontFamilyFallback: kShelfSansFallback,
                      ),
                    ),
                  ],
                ),
              ),
              if (trailingIcon) ...<Widget>[
                const SizedBox(width: 4),
                Icon(icon, size: 20, color: palette.accent),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 加载中 / 加载失败 / 空状态。
class _ReaderStatusView extends StatelessWidget {
  const _ReaderStatusView({
    required this.palette,
    this.loading = false,
    this.icon,
    this.title,
    this.message,
    this.detail,
    this.onRetry,
    this.retryLabel = '重试',
    this.onBack,
    this.showBack = true,
  });

  final ReaderThemePalette palette;
  final bool loading;
  final IconData? icon;
  final String? title;
  final String? message;
  final String? detail;
  final VoidCallback? onRetry;
  final String retryLabel;
  final VoidCallback? onBack;
  final bool showBack;

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    if (loading) {
      children.add(
        SizedBox(
          width: 30,
          height: 30,
          child: CircularProgressIndicator(strokeWidth: 2.6, color: palette.accent),
        ),
      );
    } else {
      children.add(
        Container(
          width: 66,
          height: 66,
          decoration: BoxDecoration(
            color: palette.surface,
            shape: BoxShape.circle,
            border: Border.all(color: palette.divider),
          ),
          child: Icon(icon ?? Icons.menu_book_rounded, size: 28, color: palette.accent),
        ),
      );
    }
    if (title != null) {
      children.add(const SizedBox(height: 18));
      children.add(
        Text(
          title!,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
            color: palette.text,
            fontFamilyFallback: kReaderSerifFallback,
          ),
        ),
      );
    }
    if (message != null) {
      children.add(SizedBox(height: loading ? 14 : 8));
      children.add(
        Text(
          message!,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            height: 1.6,
            color: loading ? palette.secondaryText : palette.text.withValues(alpha: 0.86),
            fontFamilyFallback: kShelfSansFallback,
          ),
        ),
      );
    }
    if (!loading && detail != null && detail!.trim().isNotEmpty) {
      children.add(const SizedBox(height: 10));
      children.add(
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.divider),
          ),
          child: Text(
            detail!.trim(),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: palette.secondaryText,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
        ),
      );
    }
    if (onRetry != null || (onBack != null && showBack)) {
      children.add(const SizedBox(height: 20));
      children.add(
        Wrap(
          spacing: 10,
          runSpacing: 10,
          alignment: WrapAlignment.center,
          children: <Widget>[
            if (onRetry != null)
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: Text(retryLabel),
                style: FilledButton.styleFrom(
                  backgroundColor: palette.accent,
                  foregroundColor: palette.onAccent,
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, fontFamilyFallback: kShelfSansFallback),
                ),
              ),
            if (onBack != null && showBack)
              OutlinedButton.icon(
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_rounded, size: 17),
                label: const Text('返回书架'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: palette.text,
                  side: BorderSide(color: palette.divider),
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, fontFamilyFallback: kShelfSansFallback),
                ),
              ),
          ],
        ),
      );
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      ),
    );
  }
}
