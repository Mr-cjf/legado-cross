import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/reader_models.dart';
import '../data/reader_settings.dart';
import 'reader_theme.dart';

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

  @override
  State<ReaderTocPanel> createState() => _ReaderTocPanelState();
}

class _ReaderTocPanelState extends State<ReaderTocPanel> {
  static const double _itemExtent = 52;

  late final ScrollController _controller;
  bool _initialJumpDone = false;

  @override
  void initState() {
    super.initState();
    _controller = ScrollController();
    // 首帧后把当前章节滚动到可视区中部附近。
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealCurrent(animate: false));
  }

  @override
  void didUpdateWidget(covariant ReaderTocPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _revealCurrent(animate: true));
    }
  }

  void _revealCurrent({required bool animate}) {
    if (!mounted || !_controller.hasClients || widget.toc.isEmpty) return;
    final position = _controller.position;
    final target = ((widget.currentIndex - 2).clamp(0, math.max(0, widget.toc.length - 1))) * _itemExtent;
    final clamped = target.clamp(position.minScrollExtent, position.maxScrollExtent).toDouble();
    if (!_initialJumpDone && !animate) {
      _initialJumpDone = true;
      _controller.jumpTo(clamped);
      return;
    }
    if ((position.pixels - clamped).abs() > _itemExtent * 0.5) {
      if (animate) {
        _controller.animateTo(clamped, duration: ReaderMotion.medium, curve: ReaderMotion.enter);
      } else {
        _controller.jumpTo(clamped);
      }
    }
  }

  @override
  void dispose() {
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
                  decoration: BoxDecoration(color: palette.accent, borderRadius: BorderRadius.circular(2)),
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
                    style: TextStyle(fontSize: 12.5, color: palette.secondaryText, fontFamilyFallback: kShelfSansFallback),
                  ),
                ),
                if (widget.onClose != null)
                  IconButton(
                    tooltip: '关闭目录',
                    onPressed: widget.onClose,
                    icon: Icon(Icons.close_rounded, size: 20, color: palette.secondaryText),
                    style: IconButton.styleFrom(
                      backgroundColor: palette.background,
                      minimumSize: const Size(36, 36),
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
    if (!hasToc && widget.loading) {
      return SizedBox(
        height: 180,
        child: Center(
          child: SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(strokeWidth: 2.4, color: palette.accent),
          ),
        ),
      );
    }
    if (!hasToc && widget.error != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 18, 24, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.cloud_off_rounded, size: 34, color: palette.secondaryText),
            const SizedBox(height: 10),
            Text(
              widget.error!,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, height: 1.55, color: palette.text, fontFamilyFallback: kShelfSansFallback),
            ),
            if (widget.onRetry != null) ...<Widget>[
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: widget.onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('重新加载目录'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: palette.accent,
                  side: BorderSide(color: palette.accent.withValues(alpha: 0.5)),
                  textStyle: TextStyle(fontFamilyFallback: kShelfSansFallback, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ],
        ),
      );
    }
    if (!hasToc) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 26, 24, 32),
        child: Text(
          '这本书还没有目录信息。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14, color: palette.secondaryText, fontFamilyFallback: kShelfSansFallback),
        ),
      );
    }
    return ListView.builder(
      controller: _controller,
      itemExtent: _itemExtent,
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 18),
      itemCount: widget.toc.length,
      itemBuilder: (context, index) => _buildItem(context, index, palette),
    );
  }

  Widget _buildItem(BuildContext context, int index, ReaderThemePalette palette) {
    final selected = index == widget.currentIndex;
    final jumping = index == widget.jumpingIndex;
    final chapter = widget.toc[index];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        color: selected ? palette.accent.withValues(alpha: 0.13) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => widget.onSelect(index),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 32,
                  child: Text(
                    (index + 1).toString().padLeft(2, '0'),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      height: 1,
                      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                      color: selected ? palette.accent : palette.secondaryText,
                      fontFamilyFallback: kShelfSansFallback,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    chapter.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? palette.accent : palette.text,
                      fontFamilyFallback: kShelfSansFallback,
                    ),
                  ),
                ),
                if (jumping) ...<Widget>[
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: palette.accent),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
