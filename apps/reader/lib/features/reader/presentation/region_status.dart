import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'reader_theme.dart';

enum RegionStatusKind { idle, loading, empty, error, cache }

/// 在区域顶部显示状态。保留的 [child] 会继续参与布局、交互与语义浏览。
class RegionStatus extends StatefulWidget {
  const RegionStatus({
    super.key,
    required this.kind,
    this.message,
    this.description,
    this.cacheNote,
    this.child,
    this.onAction,
    this.actionLabel,
    this.secondaryAction,
    this.actionNotice,
    this.onDismiss,
    this.showSpinner = true,
    this.returnFocusNode,
    this.fallbackFocusNode,
  }) : assert(kind != RegionStatusKind.cache || message != null),
       assert(
         kind != RegionStatusKind.empty ||
             onAction == null ||
             actionLabel != null,
       );

  final RegionStatusKind kind;
  final String? message;

  /// 空态或失败的补充说明。
  final String? description;

  /// 失败时显示实际使用的是哪份缓存，或当前无可用缓存。
  final String? cacheNote;
  final Widget? child;

  /// 空态操作或失败重试。由页面继续使用当前查询、分类或页码。
  final VoidCallback? onAction;
  final String? actionLabel;

  /// 与 [onAction] 按钮并排的附加操作（如「交给 DSH 诊断」），位于重试之后。
  final Widget? secondaryAction;

  /// 操作按钮下方的内联提示（如诊断排队引导）。
  final Widget? actionNotice;

  /// 传入时在缓存提示显示关闭按钮。页面负责移除提示或更新 [kind]。
  final VoidCallback? onDismiss;

  /// 详情等需要纯文字加载时可关闭圆环。
  final bool showSpinner;

  /// 状态操作消失时优先归还焦点的触发控件。
  final FocusNode? returnFocusNode;

  /// 触发控件已移除时，可提供仍在页面上的相邻控件或区域标题。
  final FocusNode? fallbackFocusNode;

  VoidCallback? get _action => switch (kind) {
    RegionStatusKind.empty || RegionStatusKind.error => onAction,
    RegionStatusKind.cache => onDismiss,
    RegionStatusKind.idle || RegionStatusKind.loading => null,
  };

  @override
  State<RegionStatus> createState() => _RegionStatusState();
}

class _RegionStatusState extends State<RegionStatus> {
  final _actionFocus = FocusNode(debugLabel: 'RegionStatus action');
  final _statusFocus = FocusNode(debugLabel: 'RegionStatus message');
  bool _focusReturnQueued = false;

  @override
  void didUpdateWidget(RegionStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    final switchesCacheLayout =
        (oldWidget.kind == RegionStatusKind.cache) !=
        (widget.kind == RegionStatusKind.cache);
    if (_actionFocus.hasPrimaryFocus &&
        (switchesCacheLayout || widget._action == null)) {
      _scheduleFocusReturn();
    }
  }

  void _scheduleFocusReturn({bool dismissing = false}) {
    if (_focusReturnQueued) return;
    _focusReturnQueued = true;

    final route = ModalRoute.of(context);
    final previousFocus = FocusManager.instance.primaryFocus;
    final returnFocus = widget.returnFocusNode;
    final fallbackFocus = widget.fallbackFocusNode;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusReturnQueued = false;
      if (route != null && !route.isCurrent) return;

      final currentFocus = FocusManager.instance.primaryFocus;
      if (!dismissing &&
          currentFocus?.context?.mounted == true &&
          currentFocus is! FocusScopeNode &&
          currentFocus != previousFocus &&
          currentFocus != _actionFocus) {
        return;
      }

      for (final node in [
        returnFocus,
        fallbackFocus,
        if (mounted) _statusFocus,
      ]) {
        if (node != null &&
            node.context?.mounted == true &&
            node.parent != null &&
            node.canRequestFocus) {
          node.requestFocus();
          return;
        }
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _dismissCache() {
    _scheduleFocusReturn(dismissing: true);
    widget.onDismiss?.call();
  }

  @override
  void dispose() {
    _actionFocus.dispose();
    _statusFocus.dispose();
    super.dispose();
  }

  Widget _announcement(String label, Widget visible) => Semantics(
    container: true,
    liveRegion: true,
    label: label,
    child: Focus(
      focusNode: _statusFocus,
      skipTraversal: true,
      child: ExcludeSemantics(child: visible),
    ),
  );

  Widget _loading(BuildContext context, ModuPalette palette) {
    final message = widget.message ?? '加载中…';
    final compact = (MediaQuery.maybeSizeOf(context)?.width ?? 600) < 600;
    return Padding(
      padding: EdgeInsets.only(bottom: compact ? 10 : 14),
      child: _announcement(
        message,
        Row(
          children: [
            if (widget.showSpinner) ...[
              if (MediaQuery.disableAnimationsOf(context))
                CustomPaint(
                  size: const Size.square(16),
                  painter: _RingPainter(palette.line, palette.green),
                )
              else
                _SpinningRing(track: palette.line, arc: palette.green),
              SizedBox(width: compact ? 6 : 8),
            ],
            Flexible(
              child: Text(
                message,
                style: TextStyle(
                  color: palette.text,
                  fontSize: compact ? 11 : 12,
                  fontFamily: kShelfSansFallback.first,
                  fontFamilyFallback: kShelfSansFallback,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _messageBlock(ModuPalette palette) {
    final failed = widget.kind == RegionStatusKind.error;
    final message = widget.message ?? (failed ? '加载失败' : '暂无结果');
    final details = [
      widget.description,
      if (failed) widget.cacheNote,
    ].whereType<String>().where((text) => text.trim().isNotEmpty);
    final action = widget.onAction;
    final actionLabel = widget.actionLabel ?? '重试';
    final bodyStyle = TextStyle(
      color: palette.text,
      fontSize: 12,
      height: 1.6,
      fontFamily: kShelfSansFallback.first,
      fontFamilyFallback: kShelfSansFallback,
    );
    final titleStyle = TextStyle(
      color: palette.ink,
      fontSize: 21,
      fontFamily: kReaderSerifFallback.first,
      fontFamilyFallback: kReaderSerifFallback,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 65),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _announcement(
            [message, ...details].join('\n'),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(message, textAlign: TextAlign.center, style: titleStyle),
                for (final detail in details)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      detail,
                      textAlign: TextAlign.center,
                      style: bodyStyle,
                    ),
                  ),
              ],
            ),
          ),
          if (action != null || widget.secondaryAction != null) ...[
            const SizedBox(height: 20),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (action != null)
                  ModuAction(
                    focusNode: _actionFocus,
                    label: actionLabel,
                    onPressed: action,
                    outlined: true,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 8,
                      ),
                      child: Align(
                        widthFactor: 1,
                        heightFactor: 1,
                        child: Text(
                          actionLabel,
                          textAlign: TextAlign.center,
                          style: titleStyle.copyWith(
                            color: palette.green,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
                ?widget.secondaryAction,
              ],
            ),
          ],
          if (widget.actionNotice != null)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Center(child: widget.actionNotice),
            ),
        ],
      ),
    );
  }

  Widget _cacheNotice(ModuPalette palette) {
    final message = widget.message!;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: _announcement(
                message,
                Text(
                  message,
                  style: TextStyle(
                    color: palette.text,
                    fontSize: 12,
                    fontFamily: kShelfSansFallback.first,
                    fontFamilyFallback: kShelfSansFallback,
                  ),
                ),
              ),
            ),
            if (widget.onDismiss != null)
              ModuAction(
                focusNode: _actionFocus,
                label: '关闭缓存提示',
                onPressed: _dismissCache,
                child: Center(
                  child: Icon(
                    Icons.close_rounded,
                    size: 17,
                    color: palette.green,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final status = switch (widget.kind) {
      RegionStatusKind.idle => const SizedBox.shrink(),
      RegionStatusKind.loading => _loading(context, palette),
      RegionStatusKind.empty ||
      RegionStatusKind.error => _messageBlock(palette),
      RegionStatusKind.cache => _cacheNotice(palette),
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        status,
        if (widget.child != null)
          Opacity(
            opacity: widget.kind == RegionStatusKind.loading ? 0.65 : 1,
            child: widget.child,
          ),
      ],
    );
  }
}

class _SpinningRing extends StatefulWidget {
  const _SpinningRing({required this.track, required this.arc});

  final Color track;
  final Color arc;

  @override
  State<_SpinningRing> createState() => _SpinningRingState();
}

class _SpinningRingState extends State<_SpinningRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _controller,
    child: CustomPaint(
      size: const Size.square(16),
      painter: _RingPainter(widget.track, widget.arc),
    ),
  );
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.track, this.arc);

  final Color track;
  final Color arc;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - 1;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = track;
    canvas.drawCircle(center, radius, paint);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -3 * math.pi / 4,
      math.pi / 2,
      false,
      paint..color = arc,
    );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      track != oldDelegate.track || arc != oldDelegate.arc;
}
