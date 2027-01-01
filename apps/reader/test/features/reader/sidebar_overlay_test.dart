import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/sidebar_navigation.dart';
import 'package:material_ui/material_ui.dart';

/// 记录 ModuSidebarFrame 传给 sidebarBuilder 的当前槽位状态。
class _SlotState {
  double progress = 0;
  bool expanded = false;
  bool dragging = false;
  double width = 0;
  SidebarTier? tier;
  VoidCallback? expand;
  VoidCallback? collapse;
  VoidCallback? toggle;

  void record(SidebarSlotInfo slot) {
    progress = slot.progress;
    expanded = slot.expanded;
    dragging = slot.dragging;
    width = slot.width;
    tier = slot.tier;
    expand = slot.expand;
    collapse = slot.collapse;
    toggle = slot.toggle;
  }
}

/// 正文点击计数：验证背景 inert 与遮罩只隔离不关闭。
class _BodyTaps {
  int count = 0;
}

Widget _buildFrame({
  required _SlotState state,
  required _BodyTaps bodyTaps,
  SidebarHand hand = SidebarHand.left,
  bool disableAnimations = false,
  bool sidebarVisible = true,
  ModuSidebarController? controller,
}) {
  final frame = ModuSidebarFrame(
    hand: hand,
    sidebarVisible: sidebarVisible,
    controller: controller,
    sidebarBuilder: (context, slot) {
      state.record(slot);
      return SizedBox.expand(
        child: ColoredBox(
          color: const Color(0xFFEFEFEF),
          child: Stack(
            children: [
              const Center(
                child: Text(
                  '抽屉正文',
                  key: ValueKey<String>('drawer-content'),
                ),
              ),
              // 设计稿的固定「收起」入口：点按即收起抽屉。
              Align(
                alignment: Alignment.bottomLeft,
                child: TextButton(
                  key: const ValueKey<String>('drawer-collapse'),
                  onPressed: slot.collapse,
                  child: const Text('收起'),
                ),
              ),
            ],
          ),
        ),
      );
    },
    child: GestureDetector(
      key: const ValueKey<String>('body'),
      behavior: HitTestBehavior.opaque,
      onTap: () => bodyTaps.count++,
      child: const ColoredBox(
        color: Color(0xFFFFFFFF),
        child: SizedBox.expand(),
      ),
    ),
  );
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Builder(
      builder: (context) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: disableAnimations
              ? media.copyWith(disableAnimations: true)
              : media,
          child: Scaffold(body: frame),
        );
      },
    ),
  );
}

Future<_SlotState> _pumpFrame(
  WidgetTester tester, {
  Size size = const Size(400, 800),
  SidebarHand hand = SidebarHand.left,
  bool disableAnimations = false,
  bool sidebarVisible = true,
  ModuSidebarController? controller,
  _BodyTaps? bodyTaps,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final state = _SlotState();
  final taps = bodyTaps ?? _BodyTaps();
  await tester.pumpWidget(
    _buildFrame(
      state: state,
      bodyTaps: taps,
      hand: hand,
      disableAnimations: disableAnimations,
      sidebarVisible: sidebarVisible,
      controller: controller,
    ),
  );
  await tester.pumpAndSettle();
  return state;
}

Finder _byKey(String key) => find.byKey(ValueKey<String>(key));

void main() {
  group('sidebar overlay drawer', () {
    testWidgets('手机：正文满宽零占位，抽屉默认收起，抽屉宽 min(64vw,240)', (
      tester,
    ) async {
      final taps = _BodyTaps();
      final state = await _pumpFrame(tester, bodyTaps: taps);
      expect(state.tier, SidebarTier.phone);
      expect(state.expanded, isFalse);
      expect(state.progress, 0);
      expect(state.width, 240); // min(0.64 * 400, 240)
      expect(tester.getRect(_byKey('body')).width, 400);
      expect(tester.getRect(_byKey('body')).left, 0);
      // 收起态无边缘把手、抽屉在屏外、遮罩不拦截正文点击。
      expect(_byKey('sidebar-edge-handle'), findsNothing);
      expect(tester.getRect(_byKey('sidebar-drawer')).left, -240);
      await tester.tapAt(const Offset(200, 400));
      expect(taps.count, 1);
    });

    testWidgets('平板：同样零占位且抽屉宽度封顶 240', (tester) async {
      final state = await _pumpFrame(tester, size: const Size(800, 1000));
      expect(state.tier, SidebarTier.tablet);
      expect(state.width, 240); // min(0.64 * 800, 240)
      expect(tester.getRect(_byKey('body')).width, 800);
      expect(tester.getRect(_byKey('body')).left, 0);
      expect(state.progress, 0);
    });

    testWidgets('顶栏菜单按钮打开，遮罩点按不关闭，Esc 关闭并复位', (tester) async {
      final taps = _BodyTaps();
      final controller = ModuSidebarController();
      addTearDown(controller.dispose);
      final state = await _pumpFrame(
        tester,
        bodyTaps: taps,
        controller: controller,
      );
      expect(_byKey('sidebar-edge-handle'), findsNothing);
      controller.open();
      await tester.pumpAndSettle();
      expect(state.expanded, isTrue);
      expect(state.progress, 1);
      expect(tester.getRect(_byKey('sidebar-drawer')).left, 0);
      expect(tester.getRect(_byKey('sidebar-drawer')).width, 240);
      // 展开时焦点进入抽屉（role="dialog" 等效落点）。
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'ModuSidebarDrawer');
      // 点遮罩不关闭，也不触发底下的控件。
      await tester.tapAt(const Offset(360, 400));
      await tester.pumpAndSettle();
      expect(state.expanded, isTrue);
      expect(state.progress, 1);
      expect(taps.count, 0);
      // Esc 收起。
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(state.expanded, isFalse);
      expect(state.progress, 0);
      // 收起后正文恢复可点。
      await tester.tapAt(const Offset(200, 400));
      expect(taps.count, 1);
    });

    testWidgets('左手：内容区向右横滑跟手，位移 ≥36px 完成打开', (tester) async {
      final state = await _pumpFrame(tester);
      final gesture = await tester.startGesture(const Offset(200, 300));
      await gesture.moveBy(const Offset(80, 0));
      await tester.pump();
      expect(state.dragging, isTrue);
      expect(state.progress, greaterThan(0.15));
      expect(state.progress, lessThan(1));
      expect(tester.getRect(_byKey('sidebar-drawer')).left, greaterThan(-240));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state.expanded, isTrue);
      expect(state.progress, 1);
    });

    testWidgets('位移不足 36px 且速度不足：取消回弹到收起', (tester) async {
      final state = await _pumpFrame(tester);
      final gesture = await tester.startGesture(const Offset(200, 300));
      await gesture.moveBy(const Offset(24, 0));
      await tester.pump();
      expect(state.progress, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 300));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state.expanded, isFalse);
      expect(state.progress, 0);
    });

    testWidgets('速度 ≥0.35px/ms 判定：短距离快速滑开', (tester) async {
      final state = await _pumpFrame(tester);
      await tester.flingFrom(const Offset(200, 300), const Offset(30, 0), 900);
      await tester.pumpAndSettle();
      expect(state.expanded, isTrue);
      expect(state.progress, 1);
    });

    testWidgets('横移未超过纵移 1.5 倍：不接管手势', (tester) async {
      final state = await _pumpFrame(tester);
      final gesture = await tester.startGesture(const Offset(200, 300));
      await gesture.moveBy(const Offset(30, 60));
      await tester.pump();
      expect(state.progress, 0);
      expect(state.dragging, isFalse);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state.expanded, isFalse);
      expect(state.progress, 0);
    });

    testWidgets('右手：向左横滑打开右侧抽屉，反向滑动不打开', (tester) async {
      final state = await _pumpFrame(tester, hand: SidebarHand.right);
      // 收起态不显示边缘把手，呼出只靠横滑与顶栏菜单。
      expect(_byKey('sidebar-edge-handle'), findsNothing);
      // 朝外（向右）滑动不打开。
      var gesture = await tester.startGesture(const Offset(200, 300));
      await gesture.moveBy(const Offset(80, 0));
      await tester.pump();
      expect(state.progress, 0);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state.expanded, isFalse);
      // 朝内（向左）滑动打开。
      gesture = await tester.startGesture(const Offset(200, 300));
      await gesture.moveBy(const Offset(-80, 0));
      await tester.pump();
      expect(state.progress, greaterThan(0.15));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state.expanded, isTrue);
      final drawer = tester.getRect(_byKey('sidebar-drawer'));
      expect(drawer.right, 400);
      expect(drawer.left, 160);
      expect(drawer.width, 240);
    });

    testWidgets('抽屉内反向滑动关闭', (tester) async {
      final controller = ModuSidebarController();
      addTearDown(controller.dispose);
      final state = await _pumpFrame(tester, controller: controller);
      controller.open();
      await tester.pumpAndSettle();
      expect(state.progress, 1);
      final gesture = await tester.startGesture(const Offset(200, 500));
      await gesture.moveBy(const Offset(-80, 0));
      await tester.pump();
      expect(state.progress, lessThan(1));
      expect(state.progress, greaterThan(0));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state.expanded, isFalse);
      expect(state.progress, 0);
    });

    testWidgets('桌面 ≥1200：常驻 232px 侧栏，无遮罩与把手', (tester) async {
      final taps = _BodyTaps();
      final state = await _pumpFrame(
        tester,
        size: const Size(1400, 900),
        bodyTaps: taps,
      );
      expect(state.tier, SidebarTier.desktop);
      expect(state.expanded, isTrue);
      expect(state.progress, 1);
      expect(state.width, kSidebarExpandedWidth);
      expect(tester.getRect(_byKey('body')).left, kSidebarExpandedWidth);
      expect(_byKey('sidebar-veil'), findsNothing);
      expect(_byKey('sidebar-edge-handle'), findsNothing);
      // 桌面不拦截正文点击。
      await tester.tapAt(const Offset(800, 400));
      expect(taps.count, 1);
    });

    testWidgets('公开开关接口 controller 可打开 / 关闭并读取进度', (tester) async {
      final controller = ModuSidebarController();
      addTearDown(controller.dispose);
      final state = await _pumpFrame(tester, controller: controller);
      expect(controller.isAttached, isTrue);
      expect(controller.isOpen, isFalse);
      expect(controller.progress, 0);
      controller.open();
      await tester.pumpAndSettle();
      expect(state.expanded, isTrue);
      expect(state.progress, 1);
      expect(controller.isOpen, isTrue);
      expect(controller.progress, 1);
      controller.close();
      await tester.pumpAndSettle();
      expect(state.progress, 0);
      expect(controller.isOpen, isFalse);
      controller.toggle();
      await tester.pumpAndSettle();
      expect(state.progress, 1);
    });

    testWidgets('减少动效：点击开合直接到位，无过渡帧', (tester) async {
      final controller = ModuSidebarController();
      addTearDown(controller.dispose);
      final state = await _pumpFrame(
        tester,
        disableAnimations: true,
        controller: controller,
      );
      controller.open();
      await tester.pump();
      expect(state.expanded, isTrue);
      expect(state.progress, 1);
      // 点遮罩不关闭（见「顶栏菜单按钮打开，遮罩点按不关闭」用例），
      // 关闭走抽屉内固定「收起」入口；减少动效时同样一帧到位。
      await tester.tap(_byKey('drawer-collapse'));
      await tester.pump();
      expect(state.expanded, isFalse);
      expect(state.progress, 0);
    });

    testWidgets('顶栏菜单按钮呼出：收起后焦点归还菜单按钮，且不出现边缘把手', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 800);
      addTearDown(tester.view.reset);
      final controller = ModuSidebarController();
      addTearDown(controller.dispose);
      final menuFocus = FocusNode(debugLabel: '顶栏菜单入口');
      addTearDown(menuFocus.dispose);
      final state = _SlotState();
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            body: Column(
              children: [
                ModuAction(
                  key: const ValueKey<String>('menu-button'),
                  label: '打开导航菜单',
                  focusNode: menuFocus,
                  onPressed: controller.open,
                  child: const Icon(Icons.menu_rounded),
                ),
                Expanded(
                  child: ModuSidebarFrame(
                    hand: SidebarHand.left,
                    controller: controller,
                    sidebarBuilder: (context, slot) {
                      state.record(slot);
                      return Center(
                        child: TextButton(
                          key: const ValueKey<String>('drawer-collapse'),
                          onPressed: slot.collapse,
                          child: const Text('收起'),
                        ),
                      );
                    },
                    child: const ColoredBox(
                      color: Color(0xFFFFFFFF),
                      child: SizedBox.expand(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_byKey('sidebar-edge-handle'), findsNothing);
      await tester.tap(_byKey('menu-button'));
      await tester.pumpAndSettle();
      expect(state.expanded, isTrue);
      await tester.tap(_byKey('drawer-collapse'));
      await tester.pumpAndSettle();
      expect(state.expanded, isFalse);
      expect(FocusManager.instance.primaryFocus, menuFocus);
    });
  });
}
