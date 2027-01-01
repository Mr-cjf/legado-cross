/// 侧边栏与左右手模式的共用部件：断点档位、尺寸、镜像方向、导航入口、
/// 收展按钮、设置入口与布局主体。
///
/// 规范：`docs/design/modu-ui-handoff/visual-spec.md` §4「响应式与导航统一口径」、
/// §12.1 动效、§13 无障碍、§16.2；设计稿：
/// `docs/design/modu-ui-handoff/sidebar-navigation/README.md`。
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show DragStartBehavior, PointerDownEvent, PointerEvent, PointerMoveEvent;
import 'package:flutter/services.dart' show LogicalKeyboardKey;

import 'package:material_ui/material_ui.dart';

import '../data/reader_settings.dart';
import 'reader_theme.dart';

/// 侧栏三档形态，与规范 §4 的 `W` 断点一致。
enum SidebarTier {
  /// 手机 `W ≤599`：72px 图标栏，可展开到 232px（正文平移 32px 后被覆盖）。
  phone,

  /// 平板 `600 ≤ W ≤1199`：80px 图标栏，可展开到 232px（正文让出 152px）。
  tablet,

  /// 桌面 `W ≥1200`：232px 图文侧栏，可收起到 80px。
  desktop,
}

/// 按布局视口宽度判定侧栏档位（不新增断点，沿用决议 D6 的三档）。
SidebarTier sidebarTierFor(double width) {
  if (width < 600) return SidebarTier.phone;
  if (width < 1200) return SidebarTier.tablet;
  return SidebarTier.desktop;
}

/// 收起态侧栏宽度：手机 72px、平板 80px。
const double kSidebarPhoneRailWidth = 72;
const double kSidebarRailWidth = 80;

/// 展开态侧栏宽度（三档一致）。
const double kSidebarExpandedWidth = 232;

/// 手机展开时正文保留原宽、向内平移的距离。
const double kSidebarPhoneRevealShift = 32;

/// 侧栏导航入口高度与入口间距（规范 §16.2：入口高 48px、热区 ≥44px）。
const double kSidebarEntryHeight = 48;
const double kSidebarEntryGap = 6;

/// 侧栏动效（规范 §12.1）：选中槽滑动 220ms、收展 260ms，
/// 共用 `cubic-bezier(.22,.8,.28,1)`。
const Duration kSidebarSlotMotion = Duration(milliseconds: 220);
const Duration kSidebarRevealMotion = Duration(milliseconds: 260);
const Curve kSidebarMotionCurve = Cubic(0.22, 0.8, 0.28, 1);

/// 各档位首次进入的形态：桌面默认展开，手机与平板默认收起（规范 §4）。
bool defaultSidebarExpanded(SidebarTier tier) => tier == SidebarTier.desktop;

/// 指定档位与收展状态下的侧栏宽度。
double sidebarWidthFor(SidebarTier tier, {required bool expanded}) {
  if (expanded) return kSidebarExpandedWidth;
  return tier == SidebarTier.phone ? kSidebarPhoneRailWidth : kSidebarRailWidth;
}

/// 左右手镜像方向。
///
/// 右手时整套位置对调；文字阅读方向、图标语义与条目顺序不随换边改变。
extension SidebarHandDirection on SidebarHand {
  /// 右手模式贴屏幕右缘。
  bool get isRight => this == SidebarHand.right;

  /// 朝屏幕中间（正文一侧）的方向符号：左手 +1（向右），右手 −1（向左）。
  ///
  /// 同时用于正文退让的平移方向、滑动展开的手势判定与收展箭头方向。
  double get inwardSign => isRight ? -1 : 1;

  /// 屏幕边缘侧的内边距（展开 22px、收起 10px），右手时与正文侧对调。
  EdgeInsets expandedPadding({required double top, required double bottom}) =>
      EdgeInsets.fromLTRB(isRight ? 16 : 22, top, isRight ? 22 : 16, bottom);

  /// 收起态（图标栏）内边距：两侧各 10px。
  EdgeInsets railPadding({required double top, required double bottom}) =>
      EdgeInsets.fromLTRB(10, top, 10, bottom);
}

/// 侧栏底面：主题侧栏底色 + 朝正文一侧的 1px 分隔线（随左右手镜像）。
class SidebarSurface extends StatelessWidget {
  const SidebarSurface({super.key, required this.hand, required this.child});

  final SidebarHand hand;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return ColoredBox(
      color: palette.sidebar,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: hand.isRight
              ? Border(left: BorderSide(color: palette.line))
              : Border(right: BorderSide(color: palette.line)),
        ),
        child: child,
      ),
    );
  }
}

/// 一条侧栏导航入口的数据描述。
class SidebarNavEntry {
  const SidebarNavEntry({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selectedIcon,
    this.selected = false,
    this.key,
  });

  final IconData icon;
  final IconData? selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Key? key;
}

/// 侧栏一级导航入口：48px 高、≥44px 热区、图标与文字随左右手镜像。
class SidebarNavTile extends StatelessWidget {
  const SidebarNavTile({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.expanded,
    required this.hand,
    required this.onTap,
    this.selectedIcon,
  });

  final IconData icon;
  final IconData? selectedIcon;
  final String label;
  final bool selected;
  final bool expanded;
  final SidebarHand hand;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final color = selected ? palette.green : palette.text;
    final glyph = ExcludeSemantics(
      child: Icon(
        selected ? (selectedIcon ?? icon) : icon,
        size: expanded ? 21 : 22,
        color: color,
      ),
    );
    final Widget content;
    if (expanded) {
      final labelText = Expanded(
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: hand.isRight ? TextAlign.end : TextAlign.start,
          style: TextStyle(
            color: color,
            fontSize: 14,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      );
      final children = <Widget>[glyph, const SizedBox(width: 12), labelText];
      // 右手时整套位置对调：图标与文字顺序镜像，文字阅读方向保持原样。
      content = Row(
        mainAxisAlignment: MainAxisAlignment.start,
        children: hand.isRight ? children.reversed.toList() : children,
      );
    } else {
      content = Center(child: glyph);
    }
    return Semantics(
      selected: selected,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: ModuAction(
          label: label,
          onPressed: onTap,
          child: SizedBox(
            height: kSidebarEntryHeight,
            child: Padding(
              padding: expanded
                  ? EdgeInsets.only(
                      left: hand.isRight ? 12 : 14,
                      right: hand.isRight ? 14 : 12,
                    )
                  : EdgeInsets.zero,
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}

/// 侧栏导航组：选中槽共用一个（凹槽跟随），220ms 滑到当前入口。
class SidebarNavGroup extends StatelessWidget {
  const SidebarNavGroup({
    super.key,
    required this.entries,
    required this.expanded,
    required this.hand,
  });

  final List<SidebarNavEntry> entries;
  final bool expanded;
  final SidebarHand hand;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();
    final palette = ModuPalette.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final selectedIndex = entries.indexWhere((entry) => entry.selected);
    final totalHeight =
        entries.length * kSidebarEntryHeight +
        (entries.length - 1) * kSidebarEntryGap;
    final slotTop = selectedIndex < 0
        ? 0.0
        : selectedIndex * (kSidebarEntryHeight + kSidebarEntryGap);
    return SizedBox(
      height: totalHeight,
      child: Stack(
        children: [
          // 凹槽跟随：共用一个选中槽，220ms 滑到当前入口。
          // 注意：AnimatedPositioned 必须是 Stack 的直接子节点，装饰层放在其内部。
          AnimatedPositioned(
            duration: reduceMotion ? Duration.zero : kSidebarSlotMotion,
            curve: kSidebarMotionCurve,
            left: 0,
            right: 0,
            top: slotTop,
            height: kSidebarEntryHeight,
            child: ExcludeSemantics(
              child: IgnorePointer(
                child: Opacity(
                  opacity: selectedIndex < 0 ? 0 : 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: palette.greenSoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Align(
                      alignment: hand.isRight
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      // 选中态指示条 3×22px，靠向正文一侧。
                      child: SizedBox(
                        width: 3,
                        height: 22,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: palette.green,
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Column(
            children: [
              for (var index = 0; index < entries.length; index++)
                Padding(
                  padding: EdgeInsets.only(
                    top: index == 0 ? 0 : kSidebarEntryGap,
                  ),
                  child: SidebarNavTile(
                    key: entries[index].key,
                    icon: entries[index].icon,
                    selectedIcon: entries[index].selectedIcon,
                    label: entries[index].label,
                    selected: entries[index].selected,
                    expanded: expanded,
                    hand: hand,
                    onTap: entries[index].onTap,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 侧栏底部操作键（收展键、导航设置等）：图文模式带文案，图标栏只留图标与提示。
class SidebarActionButton extends StatelessWidget {
  const SidebarActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.expanded,
    required this.hand,
    required this.onTap,
    this.filled = false,
    this.mirrorIcon = false,
    this.semanticLabel,
  });

  /// 绿色主键（收展键）：`--green` 底 + `--on-green` 字。
  final bool filled;

  /// 图标随左右手镜像（收展方向箭头反转）。
  final bool mirrorIcon;

  final IconData icon;
  final String label;
  final bool expanded;
  final SidebarHand hand;
  final VoidCallback onTap;

  /// 读屏与 tooltip 使用的完整名称（默认取 [label]）。
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final foreground = filled ? palette.onGreen : palette.text;
    final name = semanticLabel ?? label;
    final glyph = ExcludeSemantics(
      child: Transform.flip(
        flipX: mirrorIcon && hand.isRight,
        child: Icon(icon, size: 20, color: foreground),
      ),
    );
    final Widget content;
    if (expanded) {
      final labelText = Expanded(
        child: Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: hand.isRight ? TextAlign.end : TextAlign.start,
          style: TextStyle(
            color: foreground,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      final children = <Widget>[glyph, const SizedBox(width: 12), labelText];
      content = Row(
        mainAxisAlignment: MainAxisAlignment.start,
        children: hand.isRight ? children.reversed.toList() : children,
      );
    } else {
      content = Center(child: glyph);
    }
    return Tooltip(
      message: name,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: name,
        child: ModuAction(
          label: name,
          onPressed: onTap,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: filled ? palette.green : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: SizedBox(
              height: kSidebarEntryHeight,
              child: Padding(
                padding: expanded
                    ? EdgeInsets.only(
                        left: hand.isRight ? 12 : 14,
                        right: hand.isRight ? 14 : 12,
                      )
                    : EdgeInsets.zero,
                child: content,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 悬浮抽屉（设计稿 `docs/design/modu-ui-handoff/sidebar-overlay/README.md`）：
/// 手机与平板把导航叠加在正文之上，三态都占 0px；桌面保持常驻侧栏。
///
/// 抽屉宽度 `min(84vw, 320px)`，内侧圆角 18px。
const double kSidebarDrawerWidthFactor = 0.84;
const double kSidebarDrawerMaxWidth = 320;
const double kSidebarDrawerRadius = 18;

/// 跟手接管阈值：横移必须大于纵移的 1.5 倍才接管，先过滤 5px 抖动。
const double kSidebarDrawerDirectionRatio = 1.5;
const double kSidebarDrawerJitter = 5;

/// 松手判定：沿开合方向位移 ≥36px 或速度 ≥0.35px/ms 即完成动作，否则回弹。
const double kSidebarDrawerCommitDistance = 36;
const double kSidebarDrawerCommitVelocity = 0.35;

/// 遮罩色 `#10251c55`：保留背景清晰度，只隔离背景。
const Color kSidebarDrawerVeil = Color(0x5510251C);

/// 边缘把手：约 20×56px 胶囊、44×56px 热区、中心位于高度 58%。
const double kSidebarHandleWidth = 20;
const double kSidebarHandleHitWidth = 44;
const double kSidebarHandleHeight = 56;
const double kSidebarHandleHeightFraction = 0.58;

/// 移动档悬浮抽屉宽度：`min(84vw, 320px)`。
double sidebarDrawerWidthFor(double viewportWidth) =>
    math.min(viewportWidth * kSidebarDrawerWidthFactor, kSidebarDrawerMaxWidth);

/// 侧栏布局主体。
///
/// - 手机 / 平板：悬浮抽屉，占 0px，正文保持满宽；按进度 0..1 平移整套抽屉，
///   遮罩随进度变深，拖动或展开期间背景 `inert`（点击与语义都隔离）。
/// - 桌面：常驻侧栏（展开 232px / 收起 80px），正文让位，无遮罩、把手与边缘手势。
/// - 跨断点时使用新宽度的初始形态；正文子树保持同一位置，页面实例与滚动不重建。
class ModuSidebarFrame extends StatefulWidget {
  const ModuSidebarFrame({
    super.key,
    required this.hand,
    required this.sidebarBuilder,
    required this.child,
    this.sidebarVisible = true,
    this.controller,
  });

  /// 当前手别；整套位置与开合方向随之镜像。
  final SidebarHand hand;

  /// 侧栏内容构建器；未启用导航时不会被调用。
  final SidebarSlotBuilder sidebarBuilder;

  /// 正文。
  final Widget child;

  /// 该页是否使用壳层 / 书架侧栏（书架页隐藏壳层导航时传 false）。
  final bool sidebarVisible;

  /// 公开开关接口（可选）：外层传入同一实例即可打开 / 收起抽屉并读取进度。
  final ModuSidebarController? controller;

  @override
  State<ModuSidebarFrame> createState() => _ModuSidebarFrameState();
}

/// 侧栏内容构建器收到的当前槽位信息。
class SidebarSlotInfo {
  const SidebarSlotInfo({
    required this.hand,
    required this.tier,
    required this.expanded,
    required this.width,
    required this.expand,
    required this.collapse,
    required this.toggle,
    this.progress = 0,
    this.dragging = false,
  });

  final SidebarHand hand;
  final SidebarTier tier;

  /// 是否处于展开形态（拖动中按跟手进度折算）。
  final bool expanded;

  /// 当前侧栏宽度：移动档为抽屉宽度，桌面为收起 / 展开宽度，未启用导航为 0。
  final double width;

  /// 悬浮抽屉进度：0 收起、1 展开；桌面常驻为 1 / 0。
  final double progress;

  /// 是否处于跟手拖动中（与 [expand] / [collapse] 的目标状态分开）。
  final bool dragging;

  /// 展开侧栏。
  final VoidCallback expand;

  /// 收起侧栏。
  final VoidCallback collapse;

  /// 切换展开 / 收起。
  final VoidCallback toggle;
}

typedef SidebarSlotBuilder = Widget Function(
  BuildContext context,
  SidebarSlotInfo slot,
);

/// 悬浮抽屉的公开开关接口（供外层页面调用）。
///
/// 外层把同一个实例传给 [ModuSidebarFrame.controller] 即可：
/// 顶栏菜单 ≡ 调用 [open]，选中断言 / 返回键调用 [close]，
/// 需要跟手或动画进度时读取 [progress]（0..1）。
class ModuSidebarController extends ChangeNotifier {
  _ModuSidebarFrameState? _state;

  /// 是否已挂到 [ModuSidebarFrame]。
  bool get isAttached => _state != null;

  /// 目标是否为展开。
  bool get isOpen => _state?._expanded ?? false;

  /// 是否处于跟手拖动中。
  bool get isDragging => _state?._dragActive ?? false;

  /// 当前抽屉进度：0 收起、1 展开。
  double get progress => _state?._progressValue ?? 0;

  /// 展开抽屉（阅读页的菜单按钮 / 边缘把手 / 横滑等效入口）。
  void open() => _state?._openDrawer();

  /// 收起抽屉（抽屉内固定「收起」、选中导航项、Esc、返回键）。
  void close() => _state?._closeDrawer();

  /// 切换展开 / 收起。
  void toggle() {
    final state = _state;
    if (state == null) return;
    if (state._expanded) {
      state._closeDrawer();
    } else {
      state._openDrawer();
    }
  }

  void _attach(_ModuSidebarFrameState state) {
    _state = state;
  }

  void _detach(_ModuSidebarFrameState state) {
    if (identical(_state, state)) _state = null;
  }

  void _notify() => notifyListeners();
}

class _ModuSidebarFrameState extends State<ModuSidebarFrame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _reveal = AnimationController(
    vsync: this,
    duration: kSidebarRevealMotion,
  )..addListener(_onRevealTick);

  SidebarTier? _tier;
  bool _expanded = false;
  bool _suppressTick = false;

  bool _dragActive = false;
  double _dragStartProgress = 0;
  bool _dragStartExpanded = false;
  Offset? _dragStart;
  Offset? _dragLast;
  double _drawerWidth = kSidebarDrawerMaxWidth;

  /// 最近一次按下指针与原始位置。
  ///
  /// 水平拖动识别器在接管瞬间只把水平分量写进 [DragUpdateDetails.globalPosition]，
  /// 纵移会被丢弃；用原始指针位置算完整的横纵位移，才能判断 1.5 倍方向阈值。
  int? _pointerId;
  Offset? _pointerPosition;

  /// 按最近约 80ms 的原始指针采样估速（设计稿：速度 ≥0.35px/ms 判定）。
  ///
  /// 手势识别器自带的 [DragEndDetails.velocity] 会先按自身的最小 fling 距离
  /// 过滤，30px 内的短距离快滑会被判成非 fling 而归零；这里直接按原始指针
  /// 事件的时间戳估速，未达自带的 fling 门槛时仍能按设计稿判定。
  static const Duration _pointerVelocityWindow = Duration(milliseconds: 80);
  final List<({Duration time, Offset position})> _pointerSamples =
      <({Duration time, Offset position})>[];

  Offset? _desktopDragStart;
  Offset? _desktopDragLast;

  final FocusScopeNode _drawerScope = FocusScopeNode(
    debugLabel: 'ModuSidebarDrawer',
  );
  FocusNode? _returnFocus;

  bool get _overlay => _tier != null && _tier != SidebarTier.desktop;

  double get _progressValue => _overlay ? _reveal.value : (_expanded ? 1 : 0);

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
  }

  @override
  void didUpdateWidget(ModuSidebarFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    _reveal.dispose();
    _drawerScope.dispose();
    super.dispose();
  }

  void _onRevealTick() {
    if (_suppressTick) return;
    if (mounted) setState(() {});
  }

  bool get _reduceMotion =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// 点击开合或松手收敛：260ms 动画；减少动效时直接到位。
  void _animateTo(double target) {
    if (_reduceMotion) {
      _reveal.stop();
      _reveal.value = target;
      return;
    }
    _reveal.animateTo(
      target,
      duration: kSidebarRevealMotion,
      curve: kSidebarMotionCurve,
    );
  }

  void _openDrawer() {
    if (!mounted) return;
    if (!_overlay) {
      if (_expanded) return;
      setState(() => _expanded = true);
      widget.controller?._notify();
      return;
    }
    final wasExpanded = _expanded;
    if (wasExpanded && _reveal.value == 1) return;
    if (!wasExpanded) _captureReturnFocus();
    _expanded = true;
    _animateTo(1);
    if (!wasExpanded) {
      _requestDrawerFocus();
      widget.controller?._notify();
    }
  }

  void _closeDrawer() {
    if (!mounted) return;
    if (!_overlay) {
      if (!_expanded) return;
      setState(() => _expanded = false);
      widget.controller?._notify();
      return;
    }
    final wasExpanded = _expanded;
    if (!wasExpanded && _reveal.value == 0) return;
    _expanded = false;
    _animateTo(0);
    if (wasExpanded) {
      _restoreFocus();
      widget.controller?._notify();
    }
  }

  void _captureReturnFocus() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null || identical(primary, _drawerScope)) return;
    _returnFocus = primary;
  }

  /// 展开时焦点进入抽屉（`role="dialog"` 的等效落点），Tab 在抽屉内循环。
  void _requestDrawerFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_expanded) return;
      if (!_drawerScope.hasFocus) _drawerScope.requestFocus();
    });
  }

  /// 关闭后归还焦点到打开前的触发控件（横滑 / 拖动打开时归还把手）。
  void _restoreFocus() {
    final previous = _returnFocus;
    _returnFocus = null;
    if (previous == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _expanded) return;
      if (previous.context == null) return;
      previous.requestFocus();
    });
  }

  void _clearDrag() {
    _dragStart = null;
    _dragLast = null;
    _dragActive = false;
    _pointerSamples.clear();
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointerId = event.pointer;
    _pointerPosition = event.position;
    _pointerSamples.clear();
    _recordPointerSample(event);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointerId) return;
    _pointerPosition = event.position;
    _recordPointerSample(event);
  }

  void _onPointerEnd(PointerEvent event) {
    if (event.pointer != _pointerId) return;
    _pointerId = null;
    _pointerPosition = null;
  }

  void _recordPointerSample(PointerEvent event) {
    _pointerSamples.add((time: event.timeStamp, position: event.position));
    final newest = event.timeStamp;
    _pointerSamples.removeWhere(
      (sample) => newest - sample.time > _pointerVelocityWindow,
    );
    if (_pointerSamples.length > 32) {
      _pointerSamples.removeRange(0, _pointerSamples.length - 32);
    }
  }

  /// 沿开合方向的指针速度（px/ms）；采样不足或时间戳无跨度时返回 null。
  double? _estimatePointerVelocity() {
    if (_pointerSamples.length < 2) return null;
    final first = _pointerSamples.first;
    final last = _pointerSamples.last;
    final dtMs = (last.time - first.time).inMicroseconds / 1000;
    if (dtMs <= 0) return null;
    return (last.position.dx - first.position.dx) *
        widget.hand.inwardSign /
        dtMs;
  }

  /// 把原始指针位置跟踪挂在手势子树上（比手势识别器更深的命中层先收到事件）。
  Widget _trackPointer(Widget child) => Listener(
    onPointerDown: _onPointerDown,
    onPointerMove: _onPointerMove,
    onPointerUp: _onPointerEnd,
    onPointerCancel: _onPointerEnd,
    child: child,
  );

  // ---- 悬浮抽屉跟手手势（内容区任意位置起手 + 抽屉内反向滑动共用）----

  void _onDragStart(DragStartDetails details) {
    if (!_overlay) return;
    _reveal.stop();
    _dragStart = details.globalPosition;
    _dragLast = details.globalPosition;
    _dragStartProgress = _reveal.value;
    _dragStartExpanded = _expanded;
    _dragActive = false;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_overlay) return;
    final start = _dragStart;
    if (start == null) return;
    final position = _pointerPosition ?? details.globalPosition;
    _dragLast = position;
    final delta = position - start;
    if (!_dragActive) {
      // 先过滤 5px 抖动；横移必须大于纵移的 1.5 倍才接管。
      if (delta.distance < kSidebarDrawerJitter) return;
      if (delta.dx.abs() <= delta.dy.abs() * kSidebarDrawerDirectionRatio) {
        return;
      }
      _dragActive = true;
      // 接管瞬间刷新一次：背景 inert 与 slot.dragging 都在 build 里读取。
      setState(() {});
    }
    final width = _drawerWidth;
    if (width <= 0) return;
    final inward = delta.dx * widget.hand.inwardSign;
    _reveal.value = (_dragStartProgress + inward / width).clamp(0.0, 1.0);
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_overlay) return;
    final start = _dragStart;
    final last = _dragLast;
    final wasActive = _dragActive;
    final startExpanded = _dragStartExpanded;
    final sign = widget.hand.inwardSign;
    // 沿开合方向的位移与速度（px/ms）；速度按手势识别器最近 80–100ms 采样估算。
    final displacement =
        ((last ?? start ?? Offset.zero).dx - (start ?? Offset.zero).dx) * sign;
    final velocity =
        _estimatePointerVelocity() ??
        details.velocity.pixelsPerSecond.dx * sign / 1000;
    _clearDrag();
    if (start == null) {
      if (mounted) setState(() {});
      return;
    }
    bool? target;
    if (wasActive) {
      if (velocity >= kSidebarDrawerCommitVelocity) {
        target = true;
      } else if (velocity <= -kSidebarDrawerCommitVelocity) {
        target = false;
      } else if (displacement >= kSidebarDrawerCommitDistance) {
        target = true;
      } else if (displacement <= -kSidebarDrawerCommitDistance) {
        target = false;
      }
    }
    // 未达阈值、未接管或方向不成立：回弹到拖动前的状态。
    if (target ?? startExpanded) {
      _openDrawer();
    } else {
      _closeDrawer();
    }
    // 清除 _dragActive 后必须重建：否则回弹到原态（开合函数提前返回）时
    // 背景会一直停留在 inert，后续手势与点击都进不来。
    if (mounted) setState(() {});
  }

  void _onDragCancel() {
    if (!_overlay) return;
    if (_dragStart == null) {
      _clearDrag();
      if (mounted) setState(() {});
      return;
    }
    final startExpanded = _dragStartExpanded;
    _clearDrag();
    // 指针取消或失去捕获时恢复原态。
    if (startExpanded) {
      _openDrawer();
    } else {
      _closeDrawer();
    }
    if (mounted) setState(() {});
  }

  // ---- 桌面常驻侧栏的收展拖动（沿用规范 §4 的 36px / 1.5 倍判定）----

  void _onDesktopDragStart(DragStartDetails details) {
    _desktopDragStart = details.globalPosition;
    _desktopDragLast = details.globalPosition;
  }

  void _onDesktopDragUpdate(DragUpdateDetails details) {
    _desktopDragLast = details.globalPosition;
  }

  void _onDesktopDragEnd(DragEndDetails details) {
    final start = _desktopDragStart;
    final last = _desktopDragLast;
    _desktopDragStart = null;
    _desktopDragLast = null;
    if (start == null || last == null) return;
    final delta = last - start;
    final inward = delta.dx * widget.hand.inwardSign;
    if (inward.abs() > math.max(36, 1.5 * delta.dy.abs())) {
      if (inward > 0) {
        _openDrawer();
      } else {
        _closeDrawer();
      }
    }
  }

  void _onDesktopDragCancel() {
    _desktopDragStart = null;
    _desktopDragLast = null;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportWidth = constraints.maxWidth;
        final tier = sidebarTierFor(viewportWidth);
        if (tier != _tier) {
          // 跨断点：使用新宽度的初始形态（手机 / 平板收起、桌面展开）。
          _tier = tier;
          _expanded = defaultSidebarExpanded(tier);
          _clearDrag();
          _desktopDragStart = null;
          _desktopDragLast = null;
          _suppressTick = true;
          _reveal.stop();
          _reveal.value = 0;
          _suppressTick = false;
        }
        final hand = widget.hand;
        final onRight = hand.isRight;
        final visible = widget.sidebarVisible;
        final overlay = tier != SidebarTier.desktop;
        final expanded = _expanded;
        final progress = overlay ? _reveal.value : (expanded ? 1.0 : 0.0);
        final drawerWidth = sidebarDrawerWidthFor(viewportWidth);
        _drawerWidth = drawerWidth;
        final closedFraction = (1 - progress).clamp(0.0, 1.0);
        final sidebarWidth = visible
            ? (overlay
                  ? drawerWidth
                  : sidebarWidthFor(tier, expanded: expanded))
            : 0.0;
        // 展开时 Tab / Shift+Tab 在抽屉内循环；桌面不锁焦点。
        _drawerScope.traversalEdgeBehavior = overlay
            ? TraversalEdgeBehavior.closedLoop
            : TraversalEdgeBehavior.parentScope;
        final reduceMotion =
            MediaQuery.maybeDisableAnimationsOf(context) ?? false;
        final revealDuration = reduceMotion
            ? Duration.zero
            : kSidebarRevealMotion;
        // 手机与平板零占位：正文满宽、不平移；桌面按侧栏宽度让位。
        final reserved = overlay ? 0.0 : sidebarWidth;
        final overlayVisible = overlay && visible;
        // 展开或拖动中背景置 inert（点击与语义都隔离）；回弹或取消时复位。
        final inert = overlayVisible && (_dragActive || progress > 0);
        final slot = SidebarSlotInfo(
          hand: hand,
          tier: tier,
          expanded: overlay ? (_expanded || progress > 0) : expanded,
          width: sidebarWidth,
          expand: _openDrawer,
          collapse: _closeDrawer,
          toggle: _toggleDrawer,
          progress: progress,
          dragging: overlayVisible && _dragActive,
        );

        // 四个子节点顺序固定，正文始终在第一个位置，跨断点与换边都不重建页面实例。
        return CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            if (overlayVisible && (expanded || progress > 0))
              const SingleActivator(LogicalKeyboardKey.escape): _closeDrawer,
          },
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              AnimatedPositioned(
                duration: overlay ? Duration.zero : revealDuration,
                curve: kSidebarMotionCurve,
                left: onRight ? 0 : reserved,
                right: onRight ? reserved : 0,
                top: 0,
                bottom: 0,
                child: IgnorePointer(
                  ignoring: inert,
                  child: ExcludeSemantics(
                    excluding: inert,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      dragStartBehavior: DragStartBehavior.down,
                      onHorizontalDragStart: overlayVisible
                          ? _onDragStart
                          : null,
                      onHorizontalDragUpdate: overlayVisible
                          ? _onDragUpdate
                          : null,
                      onHorizontalDragEnd: overlayVisible ? _onDragEnd : null,
                      onHorizontalDragCancel: overlayVisible
                          ? _onDragCancel
                          : null,
                      child: _trackPointer(widget.child),
                    ),
                  ),
                ),
              ),
              // 遮罩：仅移动档；点按或滑动都不关闭，只隔离背景，随进度变深。
              Positioned.fill(
                child: Offstage(
                  offstage: !overlayVisible,
                  child: IgnorePointer(
                    ignoring: progress <= 0,
                    child: GestureDetector(
                      key: const ValueKey<String>('sidebar-veil'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        // 点遮罩不关闭，保持展开。
                      },
                      child: Opacity(
                        opacity: progress,
                        child: const ColoredBox(color: kSidebarDrawerVeil),
                      ),
                    ),
                  ),
                ),
              ),
              // 抽屉（移动档，按进度平移、内侧 18px 圆角）/ 常驻侧栏（桌面）。
              Positioned(
                left: onRight ? null : 0,
                right: onRight ? 0 : null,
                top: 0,
                bottom: 0,
                child: AnimatedContainer(
                  duration: overlay ? Duration.zero : revealDuration,
                  curve: kSidebarMotionCurve,
                  width: sidebarWidth,
                  child: visible
                      ? BlockSemantics(
                          blocking: inert,
                          child: Transform.translate(
                            offset: Offset(
                              overlay
                                  ? -closedFraction *
                                        drawerWidth *
                                        hand.inwardSign
                                  : 0,
                              0,
                            ),
                            child: ClipRRect(
                              borderRadius: overlay
                                  ? BorderRadius.horizontal(
                                      left: onRight
                                          ? Radius.circular(
                                              kSidebarDrawerRadius,
                                            )
                                          : Radius.zero,
                                      right: onRight
                                          ? Radius.zero
                                          : Radius.circular(
                                              kSidebarDrawerRadius,
                                            ),
                                    )
                                  : BorderRadius.zero,
                              // 收展动画期间侧栏按目标宽度排版、只改变可见范围：
                              // 避免 80↔232 的中间宽度把品牌行等固定宽内容挤出溢出。
                              child: OverflowBox(
                                alignment: onRight
                                    ? Alignment.centerRight
                                    : Alignment.centerLeft,
                                minWidth: sidebarWidth,
                                maxWidth: sidebarWidth,
                                child: Semantics(
                                  container: true,
                                  explicitChildNodes: true,
                                  scopesRoute: overlayVisible && progress > 0,
                                  namesRoute: overlayVisible && progress > 0,
                                  label: '导航菜单',
                                  child: FocusScope(
                                    node: _drawerScope,
                                    child: GestureDetector(
                                      key: const ValueKey<String>(
                                        'sidebar-drawer',
                                      ),
                                      behavior: HitTestBehavior.translucent,
                                      dragStartBehavior: DragStartBehavior.down,
                                      onHorizontalDragStart: overlay
                                          ? _onDragStart
                                          : _onDesktopDragStart,
                                      onHorizontalDragUpdate: overlay
                                          ? _onDragUpdate
                                          : _onDesktopDragUpdate,
                                      onHorizontalDragEnd: overlay
                                          ? _onDragEnd
                                          : _onDesktopDragEnd,
                                      onHorizontalDragCancel: overlay
                                          ? _onDragCancel
                                          : _onDesktopDragCancel,
                                      child: _trackPointer(
                                        widget.sidebarBuilder(context, slot),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
              // 边缘把手：仅移动档收起时显示，点击直接展开，或按住向内拖动。
              Positioned(
                left: onRight ? null : 0,
                right: onRight ? 0 : null,
                top: math.max(
                  0.0,
                  constraints.maxHeight * kSidebarHandleHeightFraction -
                      kSidebarHandleHeight / 2,
                ),
                child: Offstage(
                  offstage: !overlayVisible,
                  child: IgnorePointer(
                    ignoring: progress > 0,
                    child: Opacity(
                      opacity: closedFraction,
                      child: _SidebarEdgeHandle(
                        hand: hand,
                        onTap: _openDrawer,
                        onDragStart: _onDragStart,
                        onDragUpdate: _onDragUpdate,
                        onDragEnd: _onDragEnd,
                        onDragCancel: _onDragCancel,
                        onPointerDown: _onPointerDown,
                        onPointerMove: _onPointerMove,
                        onPointerEnd: _onPointerEnd,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _toggleDrawer() {
    if (_expanded) {
      _closeDrawer();
    } else {
      _openDrawer();
    }
  }
}

/// 边缘把手：约 20×56px 圆角胶囊，44×56px 热区，中心位于高度 58%。
class _SidebarEdgeHandle extends StatelessWidget {
  const _SidebarEdgeHandle({
    required this.hand,
    required this.onTap,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onDragCancel,
    required this.onPointerDown,
    required this.onPointerMove,
    required this.onPointerEnd,
  });

  final SidebarHand hand;
  final VoidCallback onTap;
  final GestureDragStartCallback onDragStart;
  final GestureDragUpdateCallback onDragUpdate;
  final GestureDragEndCallback onDragEnd;
  final GestureDragCancelCallback onDragCancel;
  final PointerDownEventListener onPointerDown;
  final PointerMoveEventListener onPointerMove;
  final void Function(PointerEvent event) onPointerEnd;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final onRight = hand.isRight;
    return Semantics(
      button: true,
      label: '打开导航',
      child: GestureDetector(
        key: const ValueKey<String>('sidebar-edge-handle'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onTap: onTap,
        onHorizontalDragStart: onDragStart,
        onHorizontalDragUpdate: onDragUpdate,
        onHorizontalDragEnd: onDragEnd,
        onHorizontalDragCancel: onDragCancel,
        child: Listener(
          onPointerDown: onPointerDown,
          onPointerMove: onPointerMove,
          onPointerUp: onPointerEnd,
          onPointerCancel: onPointerEnd,
          child: SizedBox(
            width: kSidebarHandleHitWidth,
            height: kSidebarHandleHeight,
            child: Align(
              alignment: onRight ? Alignment.centerRight : Alignment.centerLeft,
              child: ExcludeSemantics(
                child: Container(
                  width: kSidebarHandleWidth,
                  height: kSidebarHandleHeight,
                  decoration: BoxDecoration(
                    color: palette.green,
                    borderRadius: onRight
                        ? const BorderRadius.horizontal(
                            left: Radius.circular(kSidebarHandleWidth),
                          )
                        : const BorderRadius.horizontal(
                            right: Radius.circular(kSidebarHandleWidth),
                          ),
                  ),
                  child: Icon(
                    onRight ? Icons.chevron_left : Icons.chevron_right,
                    size: 16,
                    color: palette.onGreen,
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

/// 「导航设置」轻量面板：一对互斥的「左手 / 右手」选项，与设计稿一致。
Future<void> showSidebarHandDialog(
  BuildContext context, {
  required SidebarHand hand,
  required ValueChanged<SidebarHand> onChanged,
}) {
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  return showDialog<void>(
    context: context,
    animationStyle: reduceMotion ? AnimationStyle.noAnimation : null,
    builder: (dialogContext) =>
        _SidebarHandDialog(initialHand: hand, onChanged: onChanged),
  );
}

class _SidebarHandDialog extends StatefulWidget {
  const _SidebarHandDialog({
    required this.initialHand,
    required this.onChanged,
  });

  final SidebarHand initialHand;
  final ValueChanged<SidebarHand> onChanged;

  @override
  State<_SidebarHandDialog> createState() => _SidebarHandDialogState();
}

class _SidebarHandDialogState extends State<_SidebarHandDialog> {
  late SidebarHand _hand = widget.initialHand;

  void _select(SidebarHand hand) {
    if (_hand == hand) return;
    setState(() => _hand = hand);
    widget.onChanged(hand);
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final theme = Theme.of(context);
    Widget option(SidebarHand hand) {
      final selected = _hand == hand;
      return Semantics(
        selected: selected,
        button: true,
        child: OutlinedButton(
          key: ValueKey<String>('sidebar-hand-${hand.name}'),
          onPressed: () => _select(hand),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(70, kModuMinTapTarget),
            backgroundColor: selected ? palette.green : palette.surface,
            foregroundColor: selected ? palette.onGreen : palette.text,
            side: BorderSide(color: palette.line),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
            animationDuration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : null,
          ),
          child: Text(hand.label),
        ),
      );
    }

    return AlertDialog(
      backgroundColor: palette.surface,
      title: Semantics(
        header: true,
        child: Text('导航设置', style: theme.textTheme.titleLarge),
      ),
      scrollable: true,
      content: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '侧边栏位置',
                  style: TextStyle(
                    color: palette.ink,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '选择惯用手，侧边栏会移到对应的一侧。',
                  style: TextStyle(color: palette.muted, fontSize: 13),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Wrap(
            spacing: 8,
            children: [option(SidebarHand.left), option(SidebarHand.right)],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('完成'),
        ),
      ],
    );
  }
}
