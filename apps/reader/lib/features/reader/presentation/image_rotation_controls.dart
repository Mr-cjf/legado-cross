/// 漫画图片旋转控件：分体主键 + 方向菜单 + 角度徽标 + 语义播报。
///
/// 设计依据 `docs/design/modu-ui-handoff/comic-image-rotate/README.md` 与
/// `index.html`：
/// - 主键是 44px 最小热区的分体按钮，单击顺时针循环
///   `0° → 90° → 180° → 270° → 0°`；
/// - 主键旁边的箭头打开方向菜单：向左 90°、向右 90°、重置（已在 0° 时禁用）。
///   调用方提供 [ImageRotationControls.onApplyToChapter] 或
///   [ImageRotationControls.onSetAsGlobalDefault] 时追加对应菜单项与说明；
/// - 角度徽标常驻并给三位数预留宽度，图标、文字与徽标都不参与读屏；
/// - 主键语义为「旋转图片」，当前角度作为值，每次操作后由单个 `liveRegion`
///   礼貌播报「已旋转 90°」或「已重置为 0°」；
/// - [ImageRotationControls.mirror] 为真（右手模式）时镜像主键与箭头的位置，
///   顺时针 / 逆时针方向不反转；
/// - 手机宽度（`< 600`）下主键只留图标与角度徽标，360px 宽底栏单行 76px
///   放得下；
/// - [MediaQuery.disableAnimationsOf] 为真时徽标直切、菜单不播放动画。
///
/// 控件不持有业务状态：角度由 [ImageRotationControls.quarterTurns] 传入，
/// 操作只通过回调报告目标档位（0…3），由调用方写入自己的状态。
library;

import 'package:material_ui/material_ui.dart';

import 'image_rotation_state.dart';
import 'reader_theme.dart';

/// 主键与菜单箭头的最小触控边长（视觉规范 §12 的 44px 下限）。
const double kImageRotationTapTarget = kModuMinTapTarget;

/// 底栏里主键与箭头的高度。手机底栏单行 76px = 8 顶 + 48 + 20 底。
const double kImageRotationButtonHeight = 48;

/// 手机底栏放一行旋转控件所需的总高度（含上下留白）。
const double kImageRotationDockHeight = 76;

/// 旋转图标尺寸。
const double kImageRotationIconSize = 21;

/// 角度徽标字号。
const double kImageRotationBadgeFontSize = 12;

/// 角度徽标最小宽度：12px × 3.3em，给「270°」等三位数预留宽度。
const double kImageRotationBadgeWidth = 40;

/// 角度徽标切换的过渡时长（设计稿 200ms、easeOutCubic）。
const Duration kImageRotationTransitionDuration = Duration(milliseconds: 200);

/// 分体圆角。
const double _kRadius = 11;

/// 方向菜单的动作，不依赖业务状态。
enum _RotationMenuAction {
  counterClockwise,
  clockwise,
  reset,
  applyToChapter,
  setAsGlobalDefault,
}

/// 漫画图片的旋转控件：主键（顺时针循环）、方向菜单、角度徽标与语义播报。
///
/// 控件只根据 [quarterTurns] 渲染并使用回调报告用户想去的档位；单图 / 本章 /
/// 全局默认的优先级由 `ImageRotationState` 与调用方持有。
class ImageRotationControls extends StatefulWidget {
  const ImageRotationControls({
    super.key,
    required this.quarterTurns,
    required this.onQuarterTurnsChanged,
    this.enabled = true,
    this.mirror = false,
    this.compact,
    this.scopeDescription,
    this.imageCount,
    this.onApplyToChapter,
    this.onSetAsGlobalDefault,
    this.defaultAngleDegrees,
  });

  /// 当前图片的绝对角度档位（0…3 = 0°/90°/180°/270°）；越界值按四档归一化。
  final int quarterTurns;

  /// 用户操作后的目标档位（已归一化到 0…3）。
  ///
  /// 主键与「向右 90°」加一档，「向左 90°」减一档，「重置」为 0。控件不持有
  /// 角度，由调用方把新档位写回状态。
  final ValueChanged<int> onQuarterTurnsChanged;

  /// 当前图片是否可旋转。false 时整组降为 38% 透明度，主键与菜单都不可用。
  final bool enabled;

  /// 右手模式：镜像主键与箭头的位置（主键移到右侧）。旋转方向不反转。
  final bool mirror;

  /// 是否使用手机窄布局（主键只留图标与角度徽标）。缺省按宽度 `< 600`。
  final bool? compact;

  /// 菜单顶部的范围说明，如「仅第 1 张 · 当前 90°」；打开菜单时由调用方锁定目标。
  final String? scopeDescription;

  /// 「应用到本章」说明里的章节图片数。
  final int? imageCount;

  /// 提供后菜单出现「应用到本章 · X°」；参数为当前绝对角度档位。
  final ValueChanged<int>? onApplyToChapter;

  /// 提供后菜单出现「设为全局默认 · X°」；参数为当前绝对角度档位。
  final ValueChanged<int>? onSetAsGlobalDefault;

  /// 「设为全局默认」说明里的当前默认角度（0/90/180/270）。
  final int? defaultAngleDegrees;

  @override
  State<ImageRotationControls> createState() => _ImageRotationControlsState();
}

class _ImageRotationControlsState extends State<ImageRotationControls> {
  String? _announcement;

  int get _quarterTurns => normalizeImageQuarterTurns(widget.quarterTurns);

  int get _degrees => imageRotationDegrees(_quarterTurns);

  void _rotateClockwise() =>
      _apply(rotateImageQuarterTurnsClockwise(_quarterTurns));

  void _rotateCounterClockwise() =>
      _apply(rotateImageQuarterTurnsCounterClockwise(_quarterTurns));

  void _apply(int target) {
    if (!widget.enabled) return;
    final normalized = normalizeImageQuarterTurns(target);
    setState(() => _announcement = _announcementFor(normalized));
    widget.onQuarterTurnsChanged(normalized);
  }

  /// 与交互稿一致：落到 0° 播报「已重置为 0°」，其余播报「已旋转 X°」。
  static String _announcementFor(int quarterTurns) {
    final degrees = imageRotationDegrees(quarterTurns);
    return degrees == 0 ? '已重置为 0°' : '已旋转 $degrees°';
  }

  void _handleMenuAction(_RotationMenuAction action) {
    if (action == _RotationMenuAction.counterClockwise) {
      _rotateCounterClockwise();
    } else if (action == _RotationMenuAction.clockwise) {
      _rotateClockwise();
    } else if (action == _RotationMenuAction.reset) {
      _apply(0);
    } else if (action == _RotationMenuAction.applyToChapter) {
      widget.onApplyToChapter?.call(_quarterTurns);
    } else {
      widget.onSetAsGlobalDefault?.call(_quarterTurns);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final compact = widget.compact ?? MediaQuery.sizeOf(context).width < 600;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final transition = reduceMotion
        ? Duration.zero
        : kImageRotationTransitionDuration;
    final radius = BorderRadius.circular(_kRadius);

    final mainButton = _buildMainButton(
      palette: palette,
      compact: compact,
      transition: transition,
    );
    final menuButton = _buildMenuButton(
      palette: palette,
      reduceMotion: reduceMotion,
    );
    final divider = SizedBox(
      width: 1,
      height: 22,
      child: ColoredBox(color: palette.onGreen.withValues(alpha: 0.35)),
    );
    final children = widget.mirror
        ? <Widget>[menuButton, divider, mainButton]
        : <Widget>[mainButton, divider, menuButton];

    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        Opacity(
          opacity: widget.enabled ? 1 : 0.38,
          child: DecoratedBox(
            decoration: BoxDecoration(color: palette.green, borderRadius: radius),
            child: Row(mainAxisSize: MainAxisSize.min, children: children),
          ),
        ),
        if (_announcement case final message?)
          Positioned(
            left: 0,
            top: 0,
            child: Semantics(
              key: const ValueKey<String>('image-rotation-live-region'),
              container: true,
              liveRegion: true,
              label: message,
              child: const SizedBox(width: 1, height: 1),
            ),
          ),
      ],
    );
  }

  Widget _buildMainButton({
    required ModuPalette palette,
    required bool compact,
    required Duration transition,
  }) {
    final icon = Icon(
      Icons.rotate_90_degrees_cw_outlined,
      size: kImageRotationIconSize,
      color: palette.onGreen,
    );
    final badge = _AngleBadge(
      badgeKey: const ValueKey<String>('image-rotation-badge'),
      degrees: _degrees,
      palette: palette,
      duration: transition,
    );
    final Widget content;
    if (compact) {
      content = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[icon, const SizedBox(height: 1), badge],
        ),
      );
    } else {
      content = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 13),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            icon,
            const SizedBox(width: 6),
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.4,
              child: Text(
                '旋转',
                maxLines: 1,
                style: TextStyle(
                  color: palette.onGreen,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                  fontFamilyFallback: kShelfSansFallback,
                ),
              ),
            ),
            const SizedBox(width: 6),
            badge,
          ],
        ),
      );
    }

    return _RotationPressable(
      semanticsKey: const ValueKey<String>('image-rotation-main'),
      label: '旋转图片',
      value: '当前 $_degrees°',
      hint: widget.enabled ? '向右 90°' : '当前图片不可用',
      tooltip: widget.enabled ? '旋转图片，向右 90°' : '旋转图片（当前不可用）',
      onTap: widget.enabled ? _rotateClockwise : null,
      borderRadius: widget.mirror
          ? const BorderRadius.horizontal(right: Radius.circular(_kRadius))
          : const BorderRadius.horizontal(left: Radius.circular(_kRadius)),
      hoverColor: palette.onGreen.withValues(alpha: 0.12),
      child: content,
    );
  }

  Widget _buildMenuButton({
    required ModuPalette palette,
    required bool reduceMotion,
  }) {
    return Material(
      type: MaterialType.transparency,
      child: PopupMenuButton<_RotationMenuAction>(
        key: const ValueKey<String>('image-rotation-options'),
        tooltip: '旋转选项',
        enabled: widget.enabled,
        padding: EdgeInsets.zero,
        borderRadius: widget.mirror
            ? const BorderRadius.horizontal(left: Radius.circular(_kRadius))
            : const BorderRadius.horizontal(right: Radius.circular(_kRadius)),
        color: palette.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shadowColor: palette.shadow.color,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
        ),
        constraints: const BoxConstraints(minWidth: 200, maxWidth: 364),
        popUpAnimationStyle: reduceMotion ? AnimationStyle.noAnimation : null,
        onSelected: _handleMenuAction,
        itemBuilder: (context) => _buildMenuItems(palette),
        child: SizedBox(
          width: kImageRotationTapTarget,
          height: kImageRotationButtonHeight,
          child: Center(
            child: Icon(
              Icons.expand_more_rounded,
              size: 17,
              color: palette.onGreen,
            ),
          ),
        ),
      ),
    );
  }

  List<PopupMenuEntry<_RotationMenuAction>> _buildMenuItems(
    ModuPalette palette,
  ) {
    final degrees = _degrees;
    final enabled = widget.enabled;
    final itemStyle = TextStyle(
      color: palette.text,
      fontSize: 14,
      height: 1.4,
      fontFamilyFallback: kShelfSansFallback,
    );
    final noteStyle = TextStyle(
      color: palette.muted,
      fontSize: 12,
      height: 1.4,
      fontFamilyFallback: kShelfSansFallback,
    );

    PopupMenuItem<_RotationMenuAction> entry({
      required _RotationMenuAction value,
      required String label,
      required IconData icon,
      bool itemEnabled = true,
    }) {
      final active = enabled && itemEnabled;
      return PopupMenuItem<_RotationMenuAction>(
        value: value,
        enabled: active,
        height: kImageRotationTapTarget,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 18, color: active ? palette.green : palette.muted),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: itemStyle.copyWith(
                  color: active ? palette.text : palette.muted,
                ),
              ),
            ),
          ],
        ),
      );
    }

    PopupMenuItem<_RotationMenuAction> note(String text) {
      return PopupMenuItem<_RotationMenuAction>(
        enabled: false,
        height: 34,
        child: Text(text, style: noteStyle),
      );
    }

    return <PopupMenuEntry<_RotationMenuAction>>[
      if (widget.scopeDescription case final scope?
          when scope.trim().isNotEmpty)
        note(scope),
      entry(
        value: _RotationMenuAction.counterClockwise,
        label: '向左 90°',
        icon: Icons.rotate_90_degrees_ccw_outlined,
      ),
      entry(
        value: _RotationMenuAction.clockwise,
        label: '向右 90°',
        icon: Icons.rotate_90_degrees_cw_outlined,
      ),
      entry(
        value: _RotationMenuAction.reset,
        label: '重置',
        icon: Icons.restore_rounded,
        itemEnabled: degrees != 0,
      ),
      if (widget.onApplyToChapter != null) ...<PopupMenuEntry<_RotationMenuAction>>[
        const PopupMenuDivider(height: 8),
        entry(
          value: _RotationMenuAction.applyToChapter,
          label: '应用到本章 · $degrees°',
          icon: Icons.photo_library_outlined,
        ),
        note(
          widget.imageCount == null
              ? '本章图片将统一为当前角度，仅本次阅读有效。'
              : '本章 ${widget.imageCount} 张图片将统一为当前角度，仅本次阅读有效。',
        ),
      ],
      if (widget.onSetAsGlobalDefault != null) ...<PopupMenuEntry<_RotationMenuAction>>[
        const PopupMenuDivider(height: 8),
        entry(
          value: _RotationMenuAction.setAsGlobalDefault,
          label: '设为全局默认 · $degrees°',
          icon: Icons.bookmark_added_outlined,
        ),
        note('当前默认 ${widget.defaultAngleDegrees ?? 0}°。保存在此设备，下次打开时生效。'),
      ],
    ];
  }
}

/// 12px 角度徽标：常驻显示绝对角度，给三位数预留宽度，切换时淡入淡出。
class _AngleBadge extends StatelessWidget {
  const _AngleBadge({
    required this.badgeKey,
    required this.degrees,
    required this.palette,
    required this.duration,
  });

  final Key badgeKey;
  final int degrees;
  final ModuPalette palette;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.4,
      child: ConstrainedBox(
        key: badgeKey,
        constraints: const BoxConstraints(
          minWidth: kImageRotationBadgeWidth,
          minHeight: 17,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.onGreen,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
            child: Center(
              widthFactor: 1,
              child: AnimatedSwitcher(
                duration: duration,
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeOutCubic,
                child: Text(
                  '$degrees°',
                  key: ValueKey<int>(degrees),
                  maxLines: 1,
                  softWrap: false,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: palette.green,
                    fontSize: kImageRotationBadgeFontSize,
                    fontWeight: FontWeight.w600,
                    height: 15 / 12,
                    fontFamilyFallback: kShelfSansFallback,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 满足 44px 触控下限、焦点环、悬停高亮与读屏语义的按钮外壳。
///
/// 语义节点由 [Semantics] 单独提供，视觉子内容（图标、文字、徽标）全部排除，
/// 因此不会被读屏重复朗读。
class _RotationPressable extends StatefulWidget {
  const _RotationPressable({
    required this.semanticsKey,
    required this.label,
    required this.onTap,
    required this.child,
    required this.borderRadius,
    required this.hoverColor,
    this.value,
    this.hint,
    this.tooltip,
  });

  final Key semanticsKey;
  final String label;
  final String? value;
  final String? hint;
  final String? tooltip;
  final VoidCallback? onTap;
  final Widget child;
  final BorderRadius borderRadius;
  final Color hoverColor;

  @override
  State<_RotationPressable> createState() => _RotationPressableState();
}

class _RotationPressableState extends State<_RotationPressable> {
  bool _showFocus = false;
  bool _showHover = false;

  void _activate() => widget.onTap?.call();

  Object? _activateOnIntent(Intent intent) {
    _activate();
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final enabled = widget.onTap != null;

    return Semantics(
      key: widget.semanticsKey,
      container: true,
      button: true,
      enabled: enabled,
      label: widget.label,
      value: widget.value,
      hint: widget.hint,
      onTap: widget.onTap,
      child: ExcludeSemantics(
        child: Tooltip(
          message: widget.tooltip ?? widget.label,
          excludeFromSemantics: true,
          waitDuration: const Duration(milliseconds: 450),
          child: FocusableActionDetector(
            enabled: enabled,
            mouseCursor: enabled
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            actions: <Type, Action<Intent>>{
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: _activateOnIntent,
              ),
              ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
                onInvoke: _activateOnIntent,
              ),
            },
            onShowFocusHighlight: (show) =>
                setState(() => _showFocus = show),
            onShowHoverHighlight: (show) =>
                setState(() => _showHover = show),
            child: GestureDetector(
              excludeFromSemantics: true,
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              child: Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  ClipRRect(
                    borderRadius: widget.borderRadius,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: enabled && _showHover
                            ? widget.hoverColor
                            : Colors.transparent,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: kImageRotationTapTarget,
                          minHeight: kImageRotationButtonHeight,
                        ),
                        child: widget.child,
                      ),
                    ),
                  ),
                  if (_showFocus)
                    Positioned.fill(
                      left: -(kModuFocusOffset + kModuFocusWidth),
                      top: -(kModuFocusOffset + kModuFocusWidth),
                      right: -(kModuFocusOffset + kModuFocusWidth),
                      bottom: -(kModuFocusOffset + kModuFocusWidth),
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: palette.accent,
                              width: kModuFocusWidth,
                            ),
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
