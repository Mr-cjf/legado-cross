import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/presentation/image_rotation_controls.dart';
import 'package:legado_cross/features/reader/presentation/image_rotation_state.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

const _mainKey = ValueKey<String>('image-rotation-main');
const _optionsKey = ValueKey<String>('image-rotation-options');
const _badgeKey = ValueKey<String>('image-rotation-badge');
const _liveRegionKey = ValueKey<String>('image-rotation-live-region');

/// 测试宿主：替调用方持有角度档位并记录每次回调，模拟控件回写状态。
class _RotationHarness extends StatefulWidget {
  const _RotationHarness({
    super.key,
    this.initialQuarterTurns = 0,
    this.mirror = false,
    this.enabled = true,
    this.compact,
    required this.changed,
  });

  final int initialQuarterTurns;
  final bool mirror;
  final bool enabled;
  final bool? compact;
  final List<int> changed;

  @override
  State<_RotationHarness> createState() => _RotationHarnessState();
}

class _RotationHarnessState extends State<_RotationHarness> {
  int _quarterTurns = 0;

  @override
  void initState() {
    super.initState();
    _quarterTurns = widget.initialQuarterTurns;
  }

  @override
  Widget build(BuildContext context) {
    return ImageRotationControls(
      quarterTurns: _quarterTurns,
      enabled: widget.enabled,
      mirror: widget.mirror,
      compact: widget.compact,
      onQuarterTurnsChanged: (value) {
        widget.changed.add(value);
        setState(() => _quarterTurns = value);
      },
    );
  }
}

Future<void> _pumpControls(
  WidgetTester tester,
  Widget controls, {
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: Scaffold(body: Center(child: controls)),
    ),
  );
}

/// 读屏节点中是否存在与该文本完全相同的独立语义标签。
bool _hasStandaloneSemanticsLabel(String label) => find.semantics
    .byPredicate((node) => node.label == label)
    .evaluate()
    .isNotEmpty;

void main() {
  testWidgets('主键顺时针四档循环 0° → 90° → 180° → 270° → 0°，角度徽标同步', (tester) async {
    final changed = <int>[];
    await _pumpControls(tester, _RotationHarness(changed: changed));

    expect(find.text('0°'), findsOneWidget);
    expect(find.text('旋转'), findsNothing, reason: '手机宽度默认紧凑，只留图标与徽标');
    final mainSize = tester.getSize(find.byKey(_mainKey));
    expect(mainSize.width, greaterThanOrEqualTo(kImageRotationTapTarget));
    expect(mainSize.height, greaterThanOrEqualTo(kImageRotationButtonHeight));

    for (final expected in const <int>[1, 2, 3, 0]) {
      await tester.tap(find.byKey(_mainKey));
      await tester.pump();
      final degrees = imageRotationDegrees(expected);
      expect(find.text('$degrees°'), findsOneWidget);
      expect(changed.last, expected);
    }
    expect(changed, <int>[1, 2, 3, 0]);
    expect(find.text('0°'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('方向菜单：向左/向右 90° 与重置，0° 时重置禁用', (tester) async {
    final changed = <int>[];
    await _pumpControls(
      tester,
      _RotationHarness(initialQuarterTurns: 1, changed: changed),
    );
    expect(find.text('90°'), findsOneWidget);

    await tester.tap(find.byKey(_optionsKey));
    await tester.pumpAndSettle();
    expect(find.text('向左 90°'), findsOneWidget);
    expect(find.text('向右 90°'), findsOneWidget);
    expect(find.text('重置'), findsOneWidget);

    await tester.tap(find.text('向左 90°'));
    await tester.pumpAndSettle();
    expect(changed, <int>[0]);
    expect(find.text('0°'), findsOneWidget);
    expect(find.text('向左 90°'), findsNothing, reason: '选中后关闭菜单');

    // 0° 时重置禁用：点击不回调、不关闭菜单。
    await tester.tap(find.byKey(_optionsKey));
    await tester.pumpAndSettle();
    final resetItem = tester.widget<PopupMenuItem<dynamic>>(
      find.ancestor(
        of: find.text('重置'),
        matching: find.byWidgetPredicate((widget) => widget is PopupMenuItem),
      ),
    );
    expect(resetItem.enabled, isFalse);
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    expect(changed, <int>[0], reason: '0° 时重置不触发回调');
    expect(find.text('重置'), findsOneWidget, reason: '禁用项不关闭菜单');

    await tester.tap(find.text('向右 90°'));
    await tester.pumpAndSettle();
    expect(changed, <int>[0, 1]);
    expect(find.text('90°'), findsOneWidget);

    // 90° 时重置可用：回到 0°。
    await tester.tap(find.byKey(_optionsKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    expect(changed, <int>[0, 1, 0]);
    expect(find.text('0°'), findsOneWidget);
  });

  testWidgets('角度徽标常驻显示当前角度，给三位数预留最小宽度', (tester) async {
    final changed = <int>[];
    await _pumpControls(
      tester,
      _RotationHarness(initialQuarterTurns: 3, changed: changed),
    );
    final badge = find.byKey(_badgeKey);
    expect(badge, findsOneWidget);
    expect(
      tester.getSize(badge).width,
      greaterThanOrEqualTo(kImageRotationBadgeWidth),
    );
    expect(find.descendant(of: badge, matching: find.text('270°')), findsOneWidget);

    // 270° → 0°：徽标切换后仍保留下限宽度。
    await tester.tap(find.byKey(_mainKey));
    await tester.pump();
    expect(find.descendant(of: badge, matching: find.text('0°')), findsOneWidget);
    expect(
      tester.getSize(badge).width,
      greaterThanOrEqualTo(kImageRotationBadgeWidth),
    );
    expect(find.descendant(of: badge, matching: find.text('270°')), findsNothing);
  });

  testWidgets('主键语义与 liveRegion 播报：旋转与重置', (tester) async {
    final handle = tester.ensureSemantics();
    final changed = <int>[];
    await _pumpControls(tester, _RotationHarness(changed: changed));

    expect(find.byKey(_liveRegionKey), findsNothing, reason: '操作前没有播报节点');

    final mainNode = tester.getSemantics(find.byKey(_mainKey));
    expect(mainNode.label, '旋转图片');
    expect(mainNode.value, '当前 0°');
    expect(mainNode.hint, '向右 90°');
    expect(mainNode.flagsCollection.isButton, isTrue);
    expect(mainNode.flagsCollection.isEnabled, Tristate.isTrue);
    expect(
      mainNode.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
    );
    expect(
      _hasStandaloneSemanticsLabel('0°'),
      isFalse,
      reason: '角度徽标不参与读屏，只作为主键的 value 播报',
    );

    await tester.tap(find.byKey(_mainKey));
    await tester.pump();
    final liveAfterRotate = tester.getSemantics(find.byKey(_liveRegionKey));
    expect(liveAfterRotate.label, '已旋转 90°');
    expect(liveAfterRotate.flagsCollection.isLiveRegion, isTrue);
    expect(
      _hasStandaloneSemanticsLabel('90°'),
      isFalse,
      reason: '图标与徽标文本不进入语义树',
    );

    await tester.tap(find.byKey(_mainKey));
    await tester.pump();
    expect(
      tester.getSemantics(find.byKey(_liveRegionKey)).label,
      '已旋转 180°',
    );

    await tester.tap(find.byKey(_optionsKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    expect(changed, <int>[1, 2, 0]);
    expect(
      tester.getSemantics(find.byKey(_liveRegionKey)).label,
      '已重置为 0°',
    );
    handle.dispose();
  });

  testWidgets('左右手镜像：调换主键与箭头位置，顺时针/逆时针方向不反转', (tester) async {
    final changed = <int>[];
    await _pumpControls(tester, _RotationHarness(changed: changed));
    final normalMain = tester.getRect(find.byKey(_mainKey));
    final normalOptions = tester.getRect(find.byKey(_optionsKey));
    expect(
      normalMain.right,
      lessThanOrEqualTo(normalOptions.left),
      reason: '默认布局主键在左、箭头在右',
    );

    await _pumpControls(
      tester,
      _RotationHarness(
        key: const ValueKey<String>('rotation-mirror-host'),
        mirror: true,
        changed: changed,
      ),
    );
    final mirroredMain = tester.getRect(find.byKey(_mainKey));
    final mirroredOptions = tester.getRect(find.byKey(_optionsKey));
    expect(
      mirroredOptions.right,
      lessThanOrEqualTo(mirroredMain.left),
      reason: '右手模式箭头在主键左侧',
    );
    expect(mirroredMain.width, normalMain.width);
    expect(mirroredOptions.width, normalOptions.width);

    await tester.tap(find.byKey(_mainKey));
    await tester.pump();
    expect(changed, <int>[1], reason: '镜像只调换位置，不反转顺时针方向');
    expect(find.text('90°'), findsOneWidget);

    await tester.tap(find.byKey(_optionsKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('向左 90°'));
    await tester.pumpAndSettle();
    expect(changed, <int>[1, 0], reason: '镜像下「向左 90°」仍逆时针一档');
    expect(find.text('0°'), findsOneWidget);
  });

  testWidgets('360px 宽底栏单行容纳旋转控件，不溢出', (tester) async {
    final changed = <int>[];
    await _pumpControls(
      tester,
      _RotationHarness(initialQuarterTurns: 3, changed: changed),
      size: const Size(360, kImageRotationDockHeight),
    );
    expect(tester.takeException(), isNull);

    final rect = tester.getRect(find.byType(ImageRotationControls));
    expect(rect.width, lessThanOrEqualTo(360));
    expect(
      rect.height,
      lessThanOrEqualTo(kImageRotationButtonHeight),
      reason: '单行高度不超过 48px 按钮，76px 底栏放得下',
    );
    expect(find.text('旋转'), findsNothing, reason: '360px 宽走紧凑布局，只留图标与徽标');
    expect(find.text('270°'), findsOneWidget);

    final mainRect = tester.getRect(find.byKey(_mainKey));
    final optionsRect = tester.getRect(find.byKey(_optionsKey));
    expect(mainRect.top, closeTo(optionsRect.top, 0.01));
    expect(mainRect.bottom, closeTo(optionsRect.bottom, 0.01));
    expect(mainRect.width, greaterThanOrEqualTo(kImageRotationTapTarget));
    expect(optionsRect.width, greaterThanOrEqualTo(kImageRotationTapTarget));
    expect(mainRect.height, greaterThanOrEqualTo(kImageRotationButtonHeight));
  });

  testWidgets('宽屏显示“旋转”文字，compact 参数可强制紧凑', (tester) async {
    final changed = <int>[];
    await _pumpControls(
      tester,
      _RotationHarness(changed: changed),
      size: const Size(800, 600),
    );
    expect(find.text('旋转'), findsOneWidget);
    expect(find.text('0°'), findsOneWidget);

    await _pumpControls(
      tester,
      _RotationHarness(
        key: const ValueKey<String>('rotation-compact-host'),
        compact: true,
        changed: changed,
      ),
      size: const Size(800, 600),
    );
    expect(
      find.text('旋转'),
      findsNothing,
      reason: 'compact: true 时即使宽屏也只留图标与徽标',
    );
    expect(find.text('0°'), findsOneWidget);
  });

  testWidgets('禁用时主键与菜单不可用，语义报告禁用且整组降透明度', (tester) async {
    final handle = tester.ensureSemantics();
    final changed = <int>[];
    await _pumpControls(
      tester,
      _RotationHarness(enabled: false, changed: changed),
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Opacity && widget.opacity == 0.38,
      ),
      findsOneWidget,
    );

    final mainNode = tester.getSemantics(find.byKey(_mainKey));
    expect(mainNode.label, '旋转图片');
    expect(mainNode.value, '当前 0°');
    expect(mainNode.hint, '当前图片不可用');
    expect(mainNode.flagsCollection.isButton, isTrue);
    expect(mainNode.flagsCollection.isEnabled, Tristate.isFalse);
    expect(mainNode.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);

    await tester.tap(find.byKey(_mainKey), warnIfMissed: false);
    await tester.pump();
    expect(changed, isEmpty, reason: '禁用时主键不触发回调');
    expect(find.byKey(_liveRegionKey), findsNothing, reason: '禁用时不产生播报');

    await tester.tap(find.byKey(_optionsKey), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('向左 90°'), findsNothing, reason: '禁用时菜单不可用');
    expect(changed, isEmpty);
    handle.dispose();
  });
}
