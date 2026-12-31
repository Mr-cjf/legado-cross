import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

const Size _phoneSize = Size(390, 844);
const ValueKey<String> _revealKey = ValueKey<String>('reader-theme-reveal');

String _opening(DemoBook book) {
  final paragraph = book.chapters.first.paragraphs.first;
  return paragraph.length > 10 ? paragraph.substring(0, 10) : paragraph;
}

/// 以手机尺寸直接挂载阅读页（日间），返回正文开头用于取样颜色。
Future<String> _pumpReader(
  WidgetTester tester, {
  bool reduceMotion = false,
  ValueNotifier<Size>? hostSize,
}) async {
  tester.view.physicalSize = _phoneSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final controller = ReaderController(
    storage: InMemoryReaderStorage(),
    services: createDefaultAppServices(),
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  addTearDown(controller.dispose);
  await controller.load();
  await controller.addDemoBooks(now: DateTime(2026, 1, 1));
  final book = controller.books.first;
  final opening = _opening(findDemoBook(book.id)!);
  final reader = ReaderPage(book: book, controller: controller);

  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
      home: hostSize == null
          ? reader
          : ValueListenableBuilder<Size>(
              valueListenable: hostSize,
              builder: (context, size, child) => Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: size.width,
                  height: size.height,
                  child: child,
                ),
              ),
              child: reader,
            ),
    ),
  );
  await tester.pumpAndSettle();
  return opening;
}

Color? _bodyColor(WidgetTester tester, String opening) =>
    tester.widget<Text>(find.textContaining(opening).first).style?.color;

void main() {
  test('ReaderMotion：主题揭示专用常量且原有三档保持原值', () {
    expect(ReaderMotion.themeReveal, const Duration(milliseconds: 550));
    expect(ReaderMotion.themeRevealCurve, const Cubic(0.38, 0, 0.22, 1));
    expect(ReaderMotion.fast, const Duration(milliseconds: 180));
    expect(ReaderMotion.medium, const Duration(milliseconds: 320));
    expect(ReaderMotion.slow, const Duration(milliseconds: 520));
  });

  testWidgets('夜间主题按钮：以按钮中心圆形揭示新主题，结束后释放旧画面', (tester) async {
    final opening = await _pumpReader(tester);
    expect(_bodyColor(tester, opening), ReaderPaper.white.ink, reason: '初始为日间纸白');

    final night = find.byTooltip('切换阅读夜间主题');
    final center = tester.getCenter(night);
    await tester.tap(night);
    await tester.pump(); // 抓取旧画面
    await tester.pump(); // 应用夜读主题并显示旧画面遮罩

    expect(
      _bodyColor(tester, opening),
      ReaderPaper.night.ink,
      reason: '揭示期间新主题已经生效',
    );
    final reveal = find.byKey(_revealKey);
    expect(reveal, findsOneWidget, reason: '圆形之外应保留旧画面快照');

    // 过中段：圆心已露出新主题，最远角仍由旧画面覆盖。
    await tester.pump(const Duration(milliseconds: 275));
    final clipper = tester.widget<ClipPath>(reveal).clipper!;
    final clip = clipper.getClip(_phoneSize);
    expect(
      clip.contains(center),
      isFalse,
      reason: '圆心周围应已被裁开，露出新主题',
    );
    expect(
      clip.contains(Offset(_phoneSize.width - 1, _phoneSize.height - 1)),
      isTrue,
      reason: '半径未到最远角，旧画面仍应保留在角落',
    );

    await tester.pumpAndSettle();
    expect(
      find.byKey(_revealKey),
      findsNothing,
      reason: '覆盖完成后旧画面与遮罩应释放，无残留',
    );
    expect(_bodyColor(tester, opening), ReaderPaper.night.ink, reason: '最终为夜读主题');
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动效：夜间主题直接切换，不播放圆形揭示', (tester) async {
    final opening = await _pumpReader(tester, reduceMotion: true);
    expect(_bodyColor(tester, opening), ReaderPaper.white.ink);

    await tester.tap(find.byTooltip('切换阅读夜间主题'));
    await tester.pump();
    expect(
      _bodyColor(tester, opening),
      ReaderPaper.night.ink,
      reason: '减少动效时立即切换主题',
    );
    expect(find.byKey(_revealKey), findsNothing, reason: '不应出现揭示遮罩');

    await tester.pumpAndSettle();
    expect(find.byKey(_revealKey), findsNothing);
    expect(_bodyColor(tester, opening), ReaderPaper.night.ink);
    expect(tester.takeException(), isNull);
  });

  testWidgets('快速连点：接管进行中的揭示并回到起始主题，不抛异常', (tester) async {
    final opening = await _pumpReader(tester);
    final night = find.byTooltip('切换阅读夜间主题');

    await tester.tap(night);
    await tester.pump();
    await tester.pump();
    expect(_bodyColor(tester, opening), ReaderPaper.night.ink);
    expect(find.byKey(_revealKey), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(night);
    await tester.pump();
    await tester.pump();

    expect(
      _bodyColor(tester, opening),
      ReaderPaper.white.ink,
      reason: '两次点击回到起始主题',
    );
    expect(
      find.byKey(_revealKey),
      findsOneWidget,
      reason: '第二次点击由新的揭示接管旧画面',
    );
    expect(tester.takeException(), isNull);

    await tester.pumpAndSettle();
    expect(find.byKey(_revealKey), findsNothing);
    expect(_bodyColor(tester, opening), ReaderPaper.white.ink);
    expect(tester.takeException(), isNull);
  });

  testWidgets('揭示遮罩不拦截点击与语义：动画中仍可再次切换', (tester) async {
    await _pumpReader(tester);
    final night = find.byTooltip('切换阅读夜间主题');

    await tester.tap(night);
    await tester.pump();
    await tester.pump();
    final reveal = find.byKey(_revealKey);
    expect(reveal, findsOneWidget);

    final ignorePointer = find.ancestor(
      of: reveal,
      matching: find.byType(IgnorePointer),
    );
    expect(ignorePointer, findsWidgets, reason: '揭示遮罩必须忽略指针');
    final excludeSemantics = find.ancestor(
      of: reveal,
      matching: find.byType(ExcludeSemantics),
    );
    expect(
      excludeSemantics,
      findsWidgets,
      reason: '旧画面不得重复出现在无障碍树',
    );

    await tester.pumpAndSettle();
  });

  testWidgets('揭示进行中改变视口尺寸：安全结束并直接落到目标亮度，无残留', (tester) async {
    final opening = await _pumpReader(tester);
    final night = find.byTooltip('切换阅读夜间主题');
    expect(_bodyColor(tester, opening), ReaderPaper.white.ink, reason: '初始为日间纸白');

    await tester.tap(night);
    await tester.pump(); // 抓取旧画面
    await tester.pump(); // 应用夜读主题并显示旧画面遮罩
    expect(find.byKey(_revealKey), findsOneWidget, reason: '揭示过渡已开始');
    expect(_bodyColor(tester, opening), ReaderPaper.night.ink);

    // 揭示中途旋转 / 调整窗口：新布局尺寸与原遮罩几何不一致。
    tester.view.physicalSize = const Size(844, 390);
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(_revealKey),
      findsNothing,
      reason: '尺寸变化后应结束揭示，不残留旧画面遮罩',
    );
    expect(
      _bodyColor(tester, opening),
      ReaderPaper.night.ink,
      reason: '直接落到目标夜读主题',
    );
    expect(tester.takeException(), isNull);

    await tester.pumpAndSettle();
    expect(find.byKey(_revealKey), findsNothing);
    expect(_bodyColor(tester, opening), ReaderPaper.night.ink);
    expect(tester.takeException(), isNull);

    // 揭示已结束且不拦截交互：可以继续切换回日间并正常播放揭示。
    await tester.tap(find.byTooltip('切换阅读夜间主题'));
    await tester.pump();
    await tester.pump();
    expect(_bodyColor(tester, opening), ReaderPaper.white.ink);
    await tester.pumpAndSettle();
    expect(find.byKey(_revealKey), findsNothing);
    expect(_bodyColor(tester, opening), ReaderPaper.white.ink);
    expect(tester.takeException(), isNull);
  });

  testWidgets('揭示进行中仅宿主布局尺寸变化（视口不变）：安全结束并落到目标亮度', (tester) async {
    final hostSize = ValueNotifier<Size>(_phoneSize);
    addTearDown(hostSize.dispose);
    final opening = await _pumpReader(tester, hostSize: hostSize);
    final night = find.byTooltip('切换阅读夜间主题');

    await tester.tap(night);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(_revealKey), findsOneWidget, reason: '揭示过渡已开始');
    expect(_bodyColor(tester, opening), ReaderPaper.night.ink);

    // 只改变宿主布局约束（分栏、内嵌窗口等），MediaQuery 视口尺寸保持不变。
    hostSize.value = const Size(390, 720);
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(_revealKey),
      findsNothing,
      reason: '宿主尺寸变化后应结束揭示，不残留旧画面遮罩',
    );
    expect(
      _bodyColor(tester, opening),
      ReaderPaper.night.ink,
      reason: '直接落到目标夜读主题',
    );
    expect(tester.takeException(), isNull);

    await tester.pumpAndSettle();
    expect(find.byKey(_revealKey), findsNothing);
    expect(_bodyColor(tester, opening), ReaderPaper.night.ink);
    expect(tester.takeException(), isNull);

    // 揭示已结束且不拦截交互：可以正常切回日间并播放揭示。
    await tester.tap(find.byTooltip('切换阅读夜间主题'));
    await tester.pump();
    await tester.pump();
    expect(_bodyColor(tester, opening), ReaderPaper.white.ink);
    await tester.pumpAndSettle();
    expect(find.byKey(_revealKey), findsNothing);
    expect(_bodyColor(tester, opening), ReaderPaper.white.ink);
    expect(tester.takeException(), isNull);
  });

  testWidgets('揭示抓图阶段改变视口尺寸：作废旧快照并落到目标亮度', (tester) async {
    final opening = await _pumpReader(tester);
    final night = find.byTooltip('切换阅读夜间主题');

    await tester.tap(night);
    // 抓图尚未完成时旋转 / 调整窗口。
    tester.view.physicalSize = const Size(844, 390);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.byKey(_revealKey), findsNothing, reason: '不残留旧画面遮罩');
    expect(
      _bodyColor(tester, opening),
      ReaderPaper.night.ink,
      reason: '直接落到目标夜读主题',
    );
    expect(tester.takeException(), isNull);
  });
}
