import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/presentation/app_update_progress_button.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

const _downloadKey = ValueKey<String>('app-update-download-button');

Future<void> _pumpButton(
  WidgetTester tester, {
  AppUpdateProgressButtonPhase phase = AppUpdateProgressButtonPhase.ready,
  double progress = 0,
  VoidCallback? onPressed,
  FocusNode? focusNode,
  bool disableAnimations = false,
  double maxWidth = 300,
  double textScale = 1,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(
            disableAnimations: disableAnimations,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Wrap(
                children: [
                  AppUpdateProgressButton(
                    phase: phase,
                    progress: progress,
                    onPressed: onPressed,
                    focusNode: focusNode,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

double _fillRatio(WidgetTester tester) {
  final button = tester.getRect(find.byKey(_downloadKey));
  final fill = tester.getRect(find.byKey(AppUpdateProgressButton.fillKey));
  expect(fill.left, closeTo(button.left, 0.01));
  return fill.width / button.width;
}

Finder _buttonMaterial() {
  return find.descendant(
    of: find.byType(FilledButton),
    matching: find.byType(Material),
  );
}

/// 相对亮度对比度（WCAG 2.1），用于确认填充与文字的分色。
double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  testWidgets('点击后下载、校验和完成保持同宽，进度从左向右填充', (tester) async {
    var presses = 0;
    void press() => presses++;

    final button = find.byKey(_downloadKey);
    await _pumpButton(tester, onPressed: press);
    final width = tester.getSize(button).width;
    expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
    expect(find.text('下载更新'), findsOneWidget);
    expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    await tester.tap(button);
    expect(presses, 1);

    for (final (phase, progress, label) in [
      (AppUpdateProgressButtonPhase.downloading, 0.0, '0%'),
      (AppUpdateProgressButtonPhase.downloading, 0.5, '50%'),
      (AppUpdateProgressButtonPhase.downloading, 1.0, '100%'),
      (AppUpdateProgressButtonPhase.verifying, 1.0, '校验中'),
      (AppUpdateProgressButtonPhase.completed, 1.0, '下载完成'),
    ]) {
      await _pumpButton(
        tester,
        phase: phase,
        progress: progress,
        onPressed: press,
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(button).width, width);
      expect(_fillRatio(tester), closeTo(progress, 0.001));
      expect(find.text(label), findsOneWidget);
      expect(
        find.byIcon(Icons.check_rounded),
        phase == AppUpdateProgressButtonPhase.completed
            ? findsOneWidget
            : findsNothing,
      );
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.tap(button);
      expect(presses, 1);
    }
  });

  testWidgets('原生按钮向读屏提供下载进度，禁用时没有点击操作', (tester) async {
    final button = find.byType(FilledButton);
    await _pumpButton(tester);
    expect(
      tester.getSemantics(button).flagsCollection.isEnabled,
      Tristate.isFalse,
    );
    await _pumpButton(
      tester,
      phase: AppUpdateProgressButtonPhase.downloading,
      progress: 0.42,
    );
    await tester.pumpAndSettle();
    final semantics = tester.getSemantics(button);
    expect(semantics.flagsCollection.isButton, isTrue);
    expect(semantics.flagsCollection.isEnabled, Tristate.isFalse);
    expect(
      semantics.getSemanticsData().hasAction(SemanticsAction.tap),
      isFalse,
    );
    expect(semantics.label, '正在下载');
    expect(semantics.value, '42%');
  });

  testWidgets('Tab 显示焦点描边，Enter 和空格都能触发下载', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    var presses = 0;
    await _pumpButton(tester, focusNode: focus, onPressed: () => presses++);
    final material = find.descendant(
      of: find.byType(FilledButton),
      matching: find.byType(Material),
    );
    BorderSide border() =>
        (tester.widget<Material>(material).shape! as OutlinedBorder).side;

    expect(focus.hasFocus, isFalse);
    expect(border(), BorderSide.none);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(border().width, greaterThanOrEqualTo(2));
    expect(border().color, ShelfPalette.accent);
    expect(
      tester.widget<Material>(material).color,
      ShelfPalette.surfaceHighest,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(presses, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(presses, 2);
  });

  testWidgets('180ms 内百分比随填充平滑变化，重开时直接显示已有进度', (tester) async {
    const phase = AppUpdateProgressButtonPhase.downloading;
    await _pumpButton(tester, phase: phase, progress: 0.2);
    expect(_fillRatio(tester), closeTo(0.2, 0.001));
    await _pumpButton(tester, phase: phase, progress: 0.8);
    await tester.pump(const Duration(milliseconds: 90));
    final ratio = _fillRatio(tester);
    expect(ratio, allOf(greaterThan(0.2), lessThan(0.8)));
    final percentage = find.text('${(ratio * 100).round()}%');
    expect(percentage, findsOneWidget);
    expect(
      tester.getCenter(percentage).dx,
      closeTo(tester.getCenter(find.byKey(_downloadKey)).dx, 0.01),
    );
    // 读屏播报目标进度（80%），不随补间中间值每帧变化。
    final semantics = tester.getSemantics(find.byType(FilledButton));
    expect(semantics.label, '正在下载');
    expect(semantics.value, '80%');
    await tester.pump(const Duration(milliseconds: 90));
    expect(_fillRatio(tester), closeTo(0.8, 0.001));
    expect(find.text('80%'), findsOneWidget);
  });

  testWidgets('减少动画立即切换进度，保留校验和完成反馈', (tester) async {
    for (final (phase, progress, label) in [
      (AppUpdateProgressButtonPhase.downloading, 0.0, '0%'),
      (AppUpdateProgressButtonPhase.downloading, 0.42, '42%'),
      (AppUpdateProgressButtonPhase.verifying, 1.0, '校验中'),
      (AppUpdateProgressButtonPhase.completed, 1.0, '下载完成'),
    ]) {
      await _pumpButton(
        tester,
        phase: phase,
        progress: progress,
        disableAnimations: true,
      );
      expect(find.text(label), findsOneWidget);
      expect(_fillRatio(tester), closeTo(progress, 0.001));
    }
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  });

  testWidgets('各阶段都用 8px 圆角与 44px 高度，填充层按圆角裁剪', (tester) async {
    for (final (phase, progress) in [
      (AppUpdateProgressButtonPhase.ready, 0.0),
      (AppUpdateProgressButtonPhase.downloading, 0.24),
      (AppUpdateProgressButtonPhase.downloading, 0.5),
      (AppUpdateProgressButtonPhase.downloading, 0.99),
      (AppUpdateProgressButtonPhase.verifying, 1.0),
      (AppUpdateProgressButtonPhase.completed, 1.0),
    ]) {
      await _pumpButton(tester, phase: phase, progress: progress);
      await tester.pumpAndSettle();

      final material = _buttonMaterial();
      final shape =
          tester.widget<Material>(material).shape! as RoundedRectangleBorder;
      expect(
        shape.borderRadius,
        BorderRadius.circular(8),
        reason: 'phase=${phase.name}',
      );
      // 可见按钮 44px 高，含热区不小于 44px。
      expect(tester.getSize(material).height, 44);
      expect(
        tester.getSize(find.byKey(_downloadKey)).height,
        greaterThanOrEqualTo(44),
      );
      // FilledButton 默认 Clip.none，不裁剪会露出直角色块。
      expect(
        tester.widget<Material>(material).clipBehavior,
        Clip.antiAlias,
        reason: 'phase=${phase.name}',
      );

      final fill = find.byKey(AppUpdateProgressButton.fillKey);
      if (phase == AppUpdateProgressButtonPhase.ready) {
        expect(fill, findsNothing);
        continue;
      }
      final clip = tester.widget<ClipRRect>(
        find.byKey(AppUpdateProgressButton.clipKey),
      );
      expect(clip.borderRadius, BorderRadius.circular(8));
      expect(
        find.descendant(
          of: find.byKey(AppUpdateProgressButton.clipKey),
          matching: fill,
        ),
        findsOneWidget,
      );
      expect(
        tester.widget<ColoredBox>(fill).color,
        phase == AppUpdateProgressButtonPhase.completed
            ? ShelfPalette.celadon
            : ShelfPalette.accent,
      );
    }
  });

  testWidgets('填充侧与未填充侧的文字分色都达到 AA 对比度', (tester) async {
    await _pumpButton(
      tester,
      phase: AppUpdateProgressButtonPhase.downloading,
      progress: 0.5,
    );
    await tester.pumpAndSettle();

    // 下载中由 ShaderMask 按填充分界线切换两侧前景色。
    expect(
      tester.widget<ShaderMask>(find.byType(ShaderMask)).blendMode,
      BlendMode.srcIn,
    );
    expect(
      _contrast(ShelfPalette.onAccent, ShelfPalette.accent),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      _contrast(ShelfPalette.text, ShelfPalette.surfaceHighest),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      _contrast(ShelfPalette.onAccent, ShelfPalette.celadon),
      greaterThanOrEqualTo(4.5),
    );
  });

  testWidgets('取消后立刻重新开始，不沿用上一次下载的进度', (tester) async {
    const phase = AppUpdateProgressButtonPhase.downloading;
    await _pumpButton(tester, phase: phase, progress: 0.8);
    await _pumpButton(tester, onPressed: () {});
    await tester.tap(find.byKey(_downloadKey));
    await _pumpButton(tester, phase: phase, progress: 0);
    expect(_fillRatio(tester), 0);
    expect(find.text('0%'), findsOneWidget);
  });

  testWidgets('窄容器和两倍字号下各阶段仍同宽且无溢出', (tester) async {
    for (final phase in AppUpdateProgressButtonPhase.values) {
      await _pumpButton(
        tester,
        phase: phase,
        progress: 0.5,
        maxWidth: 132,
        textScale: 2,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byKey(_downloadKey)).width, 132);
    }
  });
}
