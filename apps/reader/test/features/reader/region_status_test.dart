import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/region_status.dart';
import 'package:material_ui/material_ui.dart';

Future<void> _pumpHost(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(body: child),
    ),
  );
}

Finder _action(String label) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label == label,
);

Finder _inRegion(Type type) =>
    find.descendant(of: find.byType(RegionStatus), matching: find.byType(type));

void _expectLiveMessage(String message) {
  expect(find.semantics.byLabel(message), findsOne);
  expect(
    find.semantics.byPredicate((node) => node.flagsCollection.isLiveRegion),
    findsOne,
  );
}

void main() {
  testWidgets('区域加载保留结果并由一个节点播报', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpHost(
      tester,
      const RegionStatus(kind: RegionStatusKind.loading, child: Text('上次结果')),
    );

    expect(find.text('加载中…'), findsOneWidget);
    expect(find.text('上次结果'), findsOneWidget);
    expect(tester.widget<Opacity>(_inRegion(Opacity)).opacity, 0.65);
    expect(tester.getSize(_inRegion(CustomPaint)), const Size.square(16));
    _expectLiveMessage('加载中…');
    expect(find.semantics.byLabel('上次结果'), findsOne);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  testWidgets('减少动效时保留静止圆环与可读状态文字', (tester) async {
    final reduceMotion = ValueNotifier(false);
    addTearDown(reduceMotion.dispose);
    await _pumpHost(
      tester,
      ValueListenableBuilder<bool>(
        valueListenable: reduceMotion,
        builder: (context, reduced, _) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: const RegionStatus(kind: RegionStatusKind.loading),
        ),
      ),
    );

    await tester.pump();
    final rotating = _inRegion(RotationTransition);
    final turns = tester.widget<RotationTransition>(rotating).turns;
    final before = turns.value;
    await tester.pump(const Duration(milliseconds: 200));
    expect(turns.value, isNot(before));

    reduceMotion.value = true;
    await tester.pumpAndSettle();
    expect(rotating, findsNothing);
    expect(tester.getSize(_inRegion(CustomPaint)), const Size.square(16));
    expect(find.text('加载中…'), findsOneWidget);
  });

  testWidgets('详情目录可使用纯文字加载提示', (tester) async {
    await _pumpHost(
      tester,
      const RegionStatus(
        kind: RegionStatusKind.loading,
        message: '正在加载目录…',
        showSpinner: false,
      ),
    );
    expect(find.text('正在加载目录…'), findsOneWidget);
    expect(_inRegion(CustomPaint), findsNothing);
  });

  testWidgets('空态显示说明与可操作的清除筛选入口', (tester) async {
    final semantics = tester.ensureSemantics();
    var cleared = false;
    await _pumpHost(
      tester,
      RegionStatus(
        kind: RegionStatusKind.empty,
        message: '这一格，暂时留白',
        description: '当前筛选没有匹配的书',
        actionLabel: '清除书单筛选',
        onAction: () => cleared = true,
      ),
    );

    expect(find.text('当前筛选没有匹配的书'), findsOneWidget);
    _expectLiveMessage('这一格，暂时留白\n当前筛选没有匹配的书');
    await tester.tap(_action('清除书单筛选'));
    expect(cleared, isTrue);
    semantics.dispose();
  });

  testWidgets('失败时保留缓存内容并重试当前结果', (tester) async {
    final semantics = tester.ensureSemantics();
    var retries = 0;
    await _pumpHost(
      tester,
      RegionStatus(
        kind: RegionStatusKind.error,
        description: '暂时无法连接书源',
        cacheNote: '仍显示第 2 页缓存',
        onAction: () => retries += 1,
        child: const Text('第 2 页缓存书目'),
      ),
    );

    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('仍显示第 2 页缓存'), findsOneWidget);
    expect(find.text('第 2 页缓存书目'), findsOneWidget);
    expect(tester.widget<Opacity>(_inRegion(Opacity)).opacity, 1);
    _expectLiveMessage('加载失败\n暂时无法连接书源\n仍显示第 2 页缓存');
    final retry = _action('重试');
    final size = tester.getSize(retry);
    expect(size.width, greaterThanOrEqualTo(44));
    expect(size.height, greaterThanOrEqualTo(44));
    await tester.tap(retry);
    expect(retries, 1);
    semantics.dispose();
  });

  testWidgets('区域重建时保留可用焦点，操作移除后归还触发点', (tester) async {
    final kind = ValueNotifier(RegionStatusKind.error);
    final trigger = FocusNode();
    addTearDown(kind.dispose);
    addTearDown(trigger.dispose);
    await _pumpHost(
      tester,
      Column(
        children: [
          TextButton(
            focusNode: trigger,
            onPressed: () {},
            child: const Text('选择分类'),
          ),
          ValueListenableBuilder<RegionStatusKind>(
            valueListenable: kind,
            builder: (context, current, _) => RegionStatus(
              kind: current,
              returnFocusNode: trigger,
              actionLabel: current == RegionStatusKind.empty ? '清除筛选' : null,
              onAction: switch (current) {
                RegionStatusKind.error =>
                  () => kind.value = RegionStatusKind.empty,
                RegionStatusKind.empty =>
                  () => kind.value = RegionStatusKind.idle,
                _ => null,
              },
            ),
          ),
        ],
      ),
    );

    final actionFocus = tester.widget<ModuAction>(_action('重试')).focusNode!;
    actionFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(_action('清除筛选'), findsOneWidget);
    expect(actionFocus.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(_action('清除筛选'), findsNothing);
    expect(trigger.hasPrimaryFocus, isTrue);
  });

  for (final removeTrigger in [false, true]) {
    testWidgets(removeTrigger ? '缓存关闭后原触发点消失时聚焦相邻入口' : '缓存关闭后聚焦原触发点', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final trigger = FocusNode();
      final fallback = FocusNode();
      addTearDown(trigger.dispose);
      addTearDown(fallback.dispose);
      var showCache = false;
      var triggerRemoved = false;
      await _pumpHost(
        tester,
        StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              if (!triggerRemoved)
                ModuAction(
                  key: const Key('cache-trigger'),
                  focusNode: trigger,
                  label: '查看结果来源',
                  onPressed: () => setState(() {
                    showCache = true;
                    triggerRemoved = removeTrigger;
                  }),
                  child: const Text('查看结果来源'),
                ),
              ModuAction(
                key: const Key('adjacent-action'),
                focusNode: fallback,
                label: '搜书',
                onPressed: () {},
                child: const Text('搜书'),
              ),
              if (showCache)
                RegionStatus(
                  kind: RegionStatusKind.cache,
                  message: '当前使用上次成功加载的书单',
                  returnFocusNode: trigger,
                  fallbackFocusNode: fallback,
                  onDismiss: () => setState(() => showCache = false),
                ),
            ],
          ),
        ),
      );
      await tester.tap(_action('查看结果来源'));
      await tester.pump();
      _expectLiveMessage('当前使用上次成功加载的书单');

      final close = _action('关闭缓存提示');
      final target = tester.getRect(close);
      final icon = tester.getRect(find.byIcon(Icons.close_rounded));
      expect(target.width, greaterThanOrEqualTo(44));
      expect(target.height, greaterThanOrEqualTo(44));
      expect(icon.width, 17);

      fallback.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        tester.widget<ModuAction>(close).focusNode!.hasPrimaryFocus,
        isTrue,
      );

      if (removeTrigger) {
        final edge = target.topLeft + const Offset(1, 1);
        expect(icon.contains(edge), isFalse);
        await tester.tapAt(edge);
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      }
      await tester.pumpAndSettle();

      expect(find.text('当前使用上次成功加载的书单'), findsNothing);
      expect(close, findsNothing);
      expect((removeTrigger ? fallback : trigger).hasPrimaryFocus, isTrue);
      semantics.dispose();
    });
  }
}
