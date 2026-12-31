/// 侧边栏与左右手模式的共用部件：断点档位、尺寸、镜像方向、导航入口、
/// 收展按钮、设置入口与布局主体。
///
/// 规范：`docs/design/modu-ui-handoff/visual-spec.md` §4「响应式与导航统一口径」、
/// §12.1 动效、§13 无障碍、§16.2；设计稿：
/// `docs/design/modu-ui-handoff/sidebar-navigation/README.md`。
library;

import 'dart:math' as math;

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
      EdgeInsets.fromLTRB(
        isRight ? 16 : 22,
        top,
        isRight ? 22 : 16,
        bottom,
      );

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

/// 侧栏布局主体：按档位决定侧栏宽度与正文退让方式，随左右手镜像整套位置。
///
/// - 手机：正文保留原宽（扣除 72px 图标栏），展开时向内平移 32px，余下区域由
///   232px 侧栏覆盖；遮罩期间正文不可操作，点遮罩收起。
/// - 平板 / 桌面：正文实际让出侧栏宽度（收起 / 展开分别为 72·80 / 232px）。
/// - 跨断点时使用新宽度的初始形态；正文子树保持同一位置，页面实例与滚动不重建。
class ModuSidebarFrame extends StatefulWidget {
  const ModuSidebarFrame({
    super.key,
    required this.hand,
    required this.sidebarBuilder,
    required this.child,
    this.sidebarVisible = true,
  });

  /// 当前手别。
  final SidebarHand hand;

  /// 侧栏内容构建器；未启用导航时不会被调用。
  final SidebarSlotBuilder sidebarBuilder;

  /// 正文。
  final Widget child;

  /// 该页是否使用壳层 / 书架侧栏（书架页隐藏壳层导航时传 false）。
  final bool sidebarVisible;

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
  });

  final SidebarHand hand;
  final SidebarTier tier;
  final bool expanded;
  final double width;

  /// 展开侧栏。
  final VoidCallback expand;

  /// 收起侧栏。
  final VoidCallback collapse;

  /// 切换展开 / 收起。
  final VoidCallback toggle;
}

typedef SidebarSlotBuilder =
    Widget Function(BuildContext context, SidebarSlotInfo slot);

class _ModuSidebarFrameState extends State<ModuSidebarFrame> {
  SidebarTier? _tier;
  bool _expanded = false;
  Offset? _dragStart;
  Offset? _dragLast;

  void _setExpanded(bool value) {
    if (_expanded == value) return;
    setState(() => _expanded = value);
  }

  void _onDragStart(DragStartDetails details) {
    _dragStart = details.globalPosition;
    _dragLast = details.globalPosition;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    _dragLast = details.globalPosition;
  }

  /// 滑动收展：横移超过 36px 且大于纵移的 1.5 倍才响应（规范 §4）。
  void _onDragEnd(DragEndDetails details) {
    final start = _dragStart;
    final last = _dragLast;
    _dragStart = null;
    _dragLast = null;
    if (start == null || last == null) return;
    final delta = last - start;
    final inward = delta.dx * widget.hand.inwardSign;
    if (inward.abs() > math.max(36, 1.5 * delta.dy.abs())) {
      _setExpanded(inward > 0);
    }
  }

  @override
  void dispose() {
    _dragStart = null;
    _dragLast = null;
    super.dispose();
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
        }
        final hand = widget.hand;
        final onRight = hand.isRight;
        final expanded = _expanded;
        final visible = widget.sidebarVisible;
        final sidebarWidth = visible
            ? sidebarWidthFor(tier, expanded: expanded)
            : 0.0;
        // 手机展开时正文保留原宽，只平移 32px，余下区域由侧栏覆盖。
        final phoneOverlay = visible && tier == SidebarTier.phone && expanded;
        final reserved = phoneOverlay ? kSidebarPhoneRailWidth : sidebarWidth;
        final shift = phoneOverlay ? kSidebarPhoneRevealShift * hand.inwardSign : 0.0;
        final reduceMotion = MediaQuery.disableAnimationsOf(context);
        final revealDuration = reduceMotion
            ? Duration.zero
            : kSidebarRevealMotion;
        final slot = SidebarSlotInfo(
          hand: hand,
          tier: tier,
          expanded: expanded,
          width: sidebarWidth,
          expand: () => _setExpanded(true),
          collapse: () => _setExpanded(false),
          toggle: () => _setExpanded(!expanded),
        );

        // 三个子节点顺序固定，正文始终在第一个位置，跨断点与换边都不重建页面实例。
        return CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            if (phoneOverlay)
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  _setExpanded(false),
          },
          child: Stack(
            children: [
              AnimatedPositioned(
                duration: revealDuration,
                curve: kSidebarMotionCurve,
                left: onRight ? 0 : reserved,
                right: onRight ? reserved : 0,
                top: 0,
                bottom: 0,
                child: Transform.translate(
                  offset: Offset(shift, 0),
                  child: IgnorePointer(
                    ignoring: phoneOverlay,
                    child: widget.child,
                  ),
                ),
              ),
              // 遮罩：仅手机上展开时可见，点按收起；其余档位不拦截。
              Positioned.fill(
                child: IgnorePointer(
                  ignoring: !phoneOverlay,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _setExpanded(false),
                    child: AnimatedOpacity(
                      duration: revealDuration,
                      opacity: phoneOverlay ? 1 : 0,
                      child: const ColoredBox(color: Color(0x3D101B16)),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: onRight ? null : 0,
                right: onRight ? 0 : null,
                top: 0,
                bottom: 0,
                  child: AnimatedContainer(
                    duration: revealDuration,
                    curve: kSidebarMotionCurve,
                    width: sidebarWidth,
                    // 收展动画期间侧栏按目标宽度排版、只改变可见范围：
                    // 避免 80↔232 的中间宽度把品牌行等固定宽内容挤出溢出。
                    child: visible
                        ? ClipRect(
                            child: OverflowBox(
                              alignment: onRight
                                  ? Alignment.centerRight
                                  : Alignment.centerLeft,
                              minWidth: sidebarWidth,
                              maxWidth: sidebarWidth,
                              child: GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onHorizontalDragStart: _onDragStart,
                                onHorizontalDragUpdate: _onDragUpdate,
                                onHorizontalDragEnd: _onDragEnd,
                                child: widget.sidebarBuilder(context, slot),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
              ),
            ],
          ),
        );
      },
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
  const _SidebarHandDialog({required this.initialHand, required this.onChanged});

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
          Wrap(spacing: 8, children: [option(SidebarHand.left), option(SidebarHand.right)]),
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
