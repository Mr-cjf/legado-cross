import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/reader_models.dart';
import '../data/reader_settings.dart';
import 'reader_theme.dart';
import 'region_status.dart';

/// 章节目录面板：高亮当前章节，点击跳转；含加载中、加载失败与空目录状态。
class ReaderTocPanel extends StatefulWidget {
  const ReaderTocPanel({
    super.key,
    required this.toc,
    required this.currentIndex,
    required this.palette,
    required this.onSelect,
    this.bookTitle,
    this.onClose,
    this.loading = false,
    this.error,
    this.onRetry,
    this.jumpingIndex,
    this.bookmarks = const <int>{},
    this.errorFooter,
    this.onRefresh,
  });

  final List<ChapterInfo> toc;
  final int currentIndex;
  final ReaderThemePalette palette;
  final ValueChanged<int> onSelect;
  final String? bookTitle;
  final VoidCallback? onClose;

  /// 目录正在加载（且当前 [toc] 为空）。
  final bool loading;

  /// 目录加载失败的提示文案。
  final String? error;
  final VoidCallback? onRetry;

  /// 正在加载正文的章节序号（显示行内进度圈）。
  final int? jumpingIndex;
  final Set<int> bookmarks;

  /// 目录加载失败时追加在重试按钮下方的补充内容（如来源操作日志入口）。
  final Widget? errorFooter;

  /// 下拉刷新回调：非空时目录支持下拉强制重拉（绕过缓存），并显示刷新指示器。
  final Future<void> Function()? onRefresh;

  @override
  State<ReaderTocPanel> createState() => _ReaderTocPanelState();
}

class _ReaderTocPanelState extends State<ReaderTocPanel> {
  static const double _itemExtent = 55;

  late final ScrollController _controller;
  final _closeFocus = FocusNode(debugLabel: '关闭目录');
  bool _initialJumpDone = false;

  @override
  void initState() {
    super.initState();
    _controller = ScrollController();
    // 首帧后把当前章节滚动到可视区中部附近。
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _revealCurrent(animate: false),
    );
  }

  @override
  void didUpdateWidget(covariant ReaderTocPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex ||
        (oldWidget.toc.isEmpty && widget.toc.isNotEmpty)) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _revealCurrent(animate: oldWidget.toc.isNotEmpty),
      );
    }
  }

  void _revealCurrent({required bool animate}) {
    if (!mounted || !_controller.hasClients || widget.toc.isEmpty) return;
    final position = _controller.position;
    final target =
        ((widget.currentIndex - 2).clamp(
          0,
          math.max(0, widget.toc.length - 1),
        )) *
        _itemExtent;
    final clamped = target
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if (!_initialJumpDone && !animate) {
      _initialJumpDone = true;
      _controller.jumpTo(clamped);
      return;
    }
    if ((position.pixels - clamped).abs() > _itemExtent * 0.5) {
      if (animate && !MediaQuery.disableAnimationsOf(context)) {
        _controller.animateTo(
          clamped,
          duration: ReaderMotion.medium,
          curve: ReaderMotion.enter,
        );
      } else {
        _controller.jumpTo(clamped);
      }
    }
  }

  @override
  void dispose() {
    _closeFocus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final hasToc = widget.toc.isNotEmpty;
    return Material(
      color: palette.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
            child: Row(
              children: <Widget>[
                Container(
                  width: 4,
                  height: 18,
                  decoration: BoxDecoration(
                    color: palette.accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '目录',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: palette.text,
                    fontFamilyFallback: kShelfSansFallback,
                    letterSpacing: 0.4,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    hasToc
                        ? '共 ${widget.toc.length} 章 · 第 ${(widget.currentIndex + 1).clamp(1, widget.toc.length)} 章'
                        : (widget.bookTitle ?? ''),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: palette.secondaryText,
                      fontFamilyFallback: kShelfSansFallback,
                    ),
                  ),
                ),
                if (widget.onClose != null)
                  IconButton(
                    tooltip: '关闭目录',
                    focusNode: _closeFocus,
                    onPressed: widget.onClose,
                    icon: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: palette.secondaryText,
                    ),
                    style: IconButton.styleFrom(
                      backgroundColor: palette.background,
                      minimumSize: const Size.square(kModuMinTapTarget),
                      padding: EdgeInsets.zero,
                    ),
                  ),
              ],
            ),
          ),
          Flexible(child: _buildBody(palette, hasToc)),
        ],
      ),
    );
  }

  Widget _buildBody(ReaderThemePalette palette, bool hasToc) {
    if (!hasToc) {
      final kind = widget.loading
          ? RegionStatusKind.loading
          : widget.error != null
          ? RegionStatusKind.error
          : RegionStatusKind.empty;
      return _wrapRefresh(
        palette,
        SingleChildScrollView(
          physics: _refreshPhysics,
          padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 12),
          child: RegionStatus(
            kind: kind,
            message: switch (kind) {
              RegionStatusKind.loading => '正在加载目录…',
              RegionStatusKind.error => '目录加载失败',
              _ => '这本书还没有目录信息。',
            },
            description: widget.error,
            onAction: widget.onRetry,
            actionLabel: '重新加载目录',
            fallbackFocusNode: _closeFocus,
            child: widget.errorFooter == null
                ? null
                : Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Center(child: widget.errorFooter),
                  ),
          ),
        ),
      );
    }
    final urlCounts = <String, int>{};
    for (final chapter in widget.toc) {
      final url = chapter.url;
      if (url.trim().isNotEmpty) {
        urlCounts.update(url, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    final keys = <Key>[
      for (var index = 0; index < widget.toc.length; index++)
        if (urlCounts[widget.toc[index].url] == 1)
          ValueKey<String>(widget.toc[index].url)
        else
          ValueKey<int>(index),
    ];
    final indexes = {
      for (var index = 0; index < keys.length; index++) keys[index]: index,
    };
    return _wrapRefresh(
      palette,
      ListView.builder(
        controller: _controller,
        physics: _refreshPhysics,
        itemExtent: _itemExtent,
        padding: const EdgeInsets.fromLTRB(17, 12, 17, 24),
        itemCount: widget.toc.length,
        findChildIndexCallback: (key) => indexes[key],
        itemBuilder: (context, index) =>
            _buildItem(context, index, palette, keys[index]),
      ),
    );
  }

  /// 开启下拉刷新时必须允许「内容不足一屏」也能拖动，否则章节太少就拉不动。
  ScrollPhysics? get _refreshPhysics => widget.onRefresh == null
      ? null
      : const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics());

  /// 用下拉刷新包住目录内容；未提供 [ReaderTocPanel.onRefresh] 时保持原样。
  Widget _wrapRefresh(ReaderThemePalette palette, Widget child) {
    final onRefresh = widget.onRefresh;
    if (onRefresh == null) return child;
    return RefreshIndicator(
      key: const ValueKey('reader-toc-refresh'),
      onRefresh: onRefresh,
      color: palette.accent,
      backgroundColor: palette.surface,
      child: child,
    );
  }

  Widget _buildItem(
    BuildContext context,
    int index,
    ReaderThemePalette palette,
    Key key,
  ) {
    final colors = ModuPalette.of(context);
    final selected = index == widget.currentIndex;
    final jumping = index == widget.jumpingIndex;
    final chapter = widget.toc[index];
    return Padding(
      key: key,
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        color: selected ? colors.greenSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: Semantics(
          selected: selected,
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: jumping ? null : () => widget.onSelect(index),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 24,
                    child: Text(
                      (index + 1).toString().padLeft(2, '0'),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: selected ? colors.green : palette.secondaryText,
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      chapter.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selected ? colors.green : palette.text,
                        fontFamilyFallback: kShelfSansFallback,
                      ),
                    ),
                  ),
                  if (widget.bookmarks.contains(index))
                    Icon(
                      Icons.bookmark_rounded,
                      size: 16,
                      color: colors.green,
                      semanticLabel: '已加书签',
                    ),
                  if (jumping) ...<Widget>[
                    const SizedBox(width: 8),
                    Text(
                      '加载中…',
                      style: TextStyle(
                        fontSize: 11,
                        color: palette.secondaryText,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
