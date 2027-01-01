import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/pagination.dart';
import 'package:legado_cross/features/reader/presentation/reader_style_panel.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('排版设置模型', () {
    test('行高上限 2.4、步进 0.05，兼容读取 2.40 并收敛越界值', () {
      expect(ReaderSettings.minLineHeight, 1.2);
      expect(ReaderSettings.maxLineHeight, 2.4);
      expect(ReaderSettings.lineHeightStep, 0.05);

      const atMax = ReaderSettings(lineHeight: 2.4);
      expect(atMax.lineHeight, 2.4);
      expect(atMax.copyWith(lineHeight: 2.35).lineHeight, closeTo(2.35, 1e-9));
      expect(atMax.copyWith(lineHeight: 9).lineHeight, 2.4);

      final parsed = ReaderSettings.fromJson(<String, dynamic>{
        'fontSize': 20,
        'lineHeight': '2.40',
      });
      expect(parsed.lineHeight, 2.4);
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'lineHeight': 5}).lineHeight,
        2.4,
      );
    });

    test('字体字族默认书宋，书宋/黑体序列化与相等性完整', () {
      expect(ReaderSettings.defaults.fontFamily, ReaderFontFamily.serif);
      expect(ReaderFontFamily.values.map((v) => v.label), ['书宋', '黑体']);

      final legacy = ReaderSettings.fromJson(<String, dynamic>{
        'fontSize': 18,
        'lineHeight': 1.6,
      });
      expect(legacy.fontFamily, ReaderFontFamily.serif);

      const sans = ReaderSettings(fontFamily: ReaderFontFamily.sans);
      expect(sans, isNot(const ReaderSettings()));
      expect(sans.hashCode, isNot(const ReaderSettings().hashCode));
      expect(sans.toJson()['fontFamily'], 'sans');
      expect(ReaderSettings.fromJson(sans.toJson()), sans);
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'fontFamily': '未知'})
            .fontFamily,
        ReaderFontFamily.serif,
      );
      expect(
        sans.copyWith(fontFamily: ReaderFontFamily.serif),
        const ReaderSettings(),
      );
    });

    test('映想新会话默认 20/1.95 与 kModuReaderDefaults 同源', () {
      expect(ReaderSettings.moduDefaults.fontSize, 20);
      expect(ReaderSettings.moduDefaults.lineHeight, closeTo(1.95, 1e-9));
      expect(kModuReaderDefaults, ReaderSettings.moduDefaults);
      expect(ReaderSettings.defaults.fontSize, 18);
      expect(ReaderSettings.defaults.lineHeight, 1.6);
    });
  });

  group('控制器读取设置兼容', () {
    ReaderController makeController(ReaderStorage storage) =>
        ReaderController(storage: storage, progressSaveDebounce: Duration.zero);

    test('新会话无保存设置直接得到 20/1.95', () async {
      final controller = makeController(InMemoryReaderStorage());
      addTearDown(controller.dispose);
      expect(controller.settings, ReaderSettings.moduDefaults);

      await controller.load();

      expect(controller.loadError, isNull);
      expect(controller.settings.fontSize, 20);
      expect(controller.settings.lineHeight, closeTo(1.95, 1e-9));
      expect(controller.settings.fontFamily, ReaderFontFamily.serif);
    });

    test('已持久化旧默认 18 严格保留，不因值等于旧默认被重置', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        ReaderController.settingsKey,
        jsonEncode(<String, dynamic>{
          'fontSize': 18,
          'lineHeight': 1.6,
          'paragraphSpacing': 0.5,
          'firstLineIndent': true,
          'align': 'justify',
          'themeId': 'paper',
          'pageMode': 'auto',
          'marginLevel': 1,
        }),
      );
      final controller = makeController(storage);
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.loadError, isNull);
      expect(controller.settings, ReaderSettings.defaults);
      expect(controller.settings.fontSize, 18);
      expect(controller.settings.fontFamily, ReaderFontFamily.serif);
    });

    test('已持久化的用户设置（含 18 与自定义值）严格保留', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        ReaderController.settingsKey,
        jsonEncode(<String, dynamic>{
          'fontSize': 18,
          'lineHeight': 1.85,
          'paragraphSpacing': 0.9,
          'firstLineIndent': false,
          'align': 'start',
          'themeId': 'green',
          'pageMode': 'paged',
          'marginLevel': 3,
        }),
      );
      final controller = makeController(storage);
      addTearDown(controller.dispose);

      await controller.load();

      final settings = controller.settings;
      expect(controller.loadError, isNull);
      expect(settings.fontSize, 18);
      expect(settings.lineHeight, closeTo(1.85, 1e-9));
      expect(settings.paragraphSpacing, closeTo(0.9, 1e-9));
      expect(settings.firstLineIndent, isFalse);
      expect(settings.align, ReaderAlign.start);
      expect(settings.themeId, ReaderThemeId.green);
      expect(settings.pageMode, ReaderPageMode.paged);
      expect(settings.marginLevel, 3);
      expect(settings.fontFamily, ReaderFontFamily.serif);
    });

    test('历史部分设置沿用字段级兼容回退，不报错不回退已知字段', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(
        ReaderController.settingsKey,
        jsonEncode(<String, dynamic>{'fontSize': 22, 'themeId': 'green'}),
      );
      final controller = makeController(storage);
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.loadError, isNull);
      final settings = controller.settings;
      expect(settings.fontSize, 22);
      expect(settings.themeId, ReaderThemeId.green);
      expect(settings.lineHeight, 1.6);
      expect(settings.paragraphSpacing, 0.5);
      expect(settings.firstLineIndent, isTrue);
      expect(settings.align, ReaderAlign.justify);
      expect(settings.pageMode, ReaderPageMode.auto);
      expect(settings.marginLevel, 1);
      expect(settings.fontFamily, ReaderFontFamily.serif);
      expect(settings.pageTurnAnimation, ReaderPageTurnAnimation.cover);
    });

    test('新格式（黑体、2.40 行高）持久化后原样恢复', () async {
      final storage = InMemoryReaderStorage();
      final stored = ReaderSettings.moduDefaults.copyWith(
        fontSize: 24,
        lineHeight: 2.4,
        fontFamily: ReaderFontFamily.sans,
      );
      await storage.writeString(
        ReaderController.settingsKey,
        jsonEncode(stored.toJson()),
      );
      final controller = makeController(storage);
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.loadError, isNull);
      expect(controller.settings.fontSize, 24);
      expect(controller.settings.lineHeight, 2.4);
      expect(controller.settings.fontFamily, ReaderFontFamily.sans);
    });

    test('损坏的设置数据回退默认且不报错', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(ReaderController.settingsKey, '{损坏的数据');
      final controller = makeController(storage);
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.loadError, isNull);
      expect(controller.settings, ReaderSettings.defaults);
    });
  });

  group('样式面板与统一文本样式', () {
    testWidgets('行距滑块覆盖 1.40–2.40 步进 0.05，可切换书宋/黑体', (tester) async {
      var current = ReaderSettings.moduDefaults;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildModuTheme(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SingleChildScrollView(
                child: ReaderStylePanel(
                  settings: current,
                  palette: current.palette,
                  onChanged: (next) => setState(() => current = next),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('行距'), findsOneWidget);
      expect(find.text('字体'), findsOneWidget);
      expect(find.text('书宋'), findsOneWidget);
      expect(find.text('黑体'), findsOneWidget);

      final sliders = tester.widgetList<Slider>(find.byType(Slider)).toList();
      expect(sliders.length, greaterThanOrEqualTo(2));
      final lineHeightSlider = sliders.first;
      expect(lineHeightSlider.min, 1.4);
      expect(lineHeightSlider.max, 2.4);
      expect(lineHeightSlider.divisions, 20);
      expect(lineHeightSlider.value, closeTo(1.95, 1e-9));

      lineHeightSlider.onChanged!(2.35);
      await tester.pumpAndSettle();
      expect(current.lineHeight, closeTo(2.35, 1e-9));
      expect(find.text('2.35'), findsOneWidget);

      final fontSelector = tester.widget<SegmentedButton<ReaderFontFamily>>(
        find.byType(SegmentedButton<ReaderFontFamily>),
      );
      expect(fontSelector.selected, <ReaderFontFamily>{ReaderFontFamily.serif});

      await tester.ensureVisible(find.text('黑体'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('黑体'));
      await tester.pumpAndSettle();

      expect(current.fontFamily, ReaderFontFamily.sans);
      expect(
        tester
            .widget<SegmentedButton<ReaderFontFamily>>(
              find.byType(SegmentedButton<ReaderFontFamily>),
            )
            .selected,
        <ReaderFontFamily>{ReaderFontFamily.sans},
      );
    });

    testWidgets('旧行距 1.25 显示真实值、滑块安全 clamp，改无关属性保留，主动拖动才切入新范围', (tester) async {
      var current = const ReaderSettings(fontSize: 18, lineHeight: 1.25);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildModuTheme(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SingleChildScrollView(
                child: ReaderStylePanel(
                  settings: current,
                  palette: current.palette,
                  onChanged: (next) => setState(() => current = next),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1.25'), findsOneWidget);
      final lineHeightSlider = tester
          .widgetList<Slider>(find.byType(Slider))
          .first;
      expect(lineHeightSlider.min, 1.4);
      expect(lineHeightSlider.max, 2.4);
      expect(lineHeightSlider.value, 1.4);

      await tester.ensureVisible(find.text('黑体'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('黑体'));
      await tester.pumpAndSettle();
      expect(current.fontFamily, ReaderFontFamily.sans);
      expect(current.lineHeight, closeTo(1.25, 1e-9));
      expect(find.text('1.25'), findsOneWidget);

      await tester.ensureVisible(find.byTooltip('增大字号'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('增大字号'));
      await tester.pumpAndSettle();
      expect(current.fontSize, 19);
      expect(current.lineHeight, closeTo(1.25, 1e-9));

      tester.widgetList<Slider>(find.byType(Slider)).first.onChanged!(1.4);
      await tester.pumpAndSettle();
      expect(current.lineHeight, closeTo(1.4, 1e-9));
      expect(find.text('1.40'), findsOneWidget);
      expect(
        tester.widgetList<Slider>(find.byType(Slider)).first.value,
        closeTo(1.4, 1e-9),
      );
    });

    testWidgets('翻页动画三选项、默认选中覆盖、点选写回设置', (tester) async {
      var current = ReaderSettings.moduDefaults;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildModuTheme(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SingleChildScrollView(
                child: ReaderStylePanel(
                  settings: current,
                  palette: current.palette,
                  onChanged: (next) => setState(() => current = next),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('翻页动画'), findsOneWidget);
      expect(find.text('滑淡'), findsOneWidget);
      expect(find.text('覆盖'), findsOneWidget);
      expect(find.text('无动画'), findsOneWidget);

      SegmentedButton<ReaderPageTurnAnimation> selector() =>
          tester.widget<SegmentedButton<ReaderPageTurnAnimation>>(
            find.byType(SegmentedButton<ReaderPageTurnAnimation>),
          );
      expect(selector().selected, <ReaderPageTurnAnimation>{
        ReaderPageTurnAnimation.cover,
      });
      expect(selector().segments.map((s) => s.value), [
        ReaderPageTurnAnimation.slideFade,
        ReaderPageTurnAnimation.cover,
        ReaderPageTurnAnimation.none,
      ]);

      await tester.ensureVisible(find.text('无动画'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('无动画'));
      await tester.pumpAndSettle();
      expect(current.pageTurnAnimation, ReaderPageTurnAnimation.none);
      expect(selector().selected, <ReaderPageTurnAnimation>{
        ReaderPageTurnAnimation.none,
      });

      await tester.ensureVisible(find.text('滑淡'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('滑淡'));
      await tester.pumpAndSettle();
      expect(current.pageTurnAnimation, ReaderPageTurnAnimation.slideFade);
      expect(selector().selected, <ReaderPageTurnAnimation>{
        ReaderPageTurnAnimation.slideFade,
      });

      await tester.ensureVisible(find.text('覆盖'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('覆盖'));
      await tester.pumpAndSettle();
      expect(current.pageTurnAnimation, ReaderPageTurnAnimation.cover);
      expect(selector().selected, <ReaderPageTurnAnimation>{
        ReaderPageTurnAnimation.cover,
      });
    });

    test('正文样式按字族切换回退，绘制与分页签名一致响应字族与 2.40 行高', () {
      const serif = ReaderSettings(fontSize: 20, lineHeight: 2.4);
      const sans = ReaderSettings(
        fontSize: 20,
        lineHeight: 2.4,
        fontFamily: ReaderFontFamily.sans,
      );

      final sansBody = readerBodyTextStyle(sans);
      expect(sansBody.fontSize, 20);
      expect(sansBody.height, 2.4);
      // 主字族必须显式给出：渲染的 Text 会合并 DefaultTextStyle，字族留空就会
      // 换成应用主题的 PingFang SC，与分页测量的字族不一致 → 断行不同 → 页底裁字。
      expect(sansBody.fontFamily, kShelfSansFallback.first);
      expect(sansBody.fontFamilyFallback, kShelfSansFallback);
      expect(sansBody.inherit, isFalse, reason: '正文样式不得依赖环境默认文字样式');

      final sansPaperBody = readerBodyTextStyle(sans, paper: ReaderPaper.white);
      expect(sansPaperBody.fontFamily, kShelfSansFallback.first);
      expect(sansPaperBody.fontFamilyFallback, kShelfSansFallback);

      final serifPaperBody = readerBodyTextStyle(
        serif,
        paper: ReaderPaper.white,
      );
      expect(serifPaperBody.fontFamily, kReaderSerifFallback.first);
      expect(serifPaperBody.fontFamilyFallback, kReaderSerifFallback);

      final sansTitle = readerPageTitleStyle(sans, paper: ReaderPaper.white);
      expect(sansTitle.fontFamily, kReaderSerifFallback.first);
      expect(sansTitle.fontFamilyFallback, kReaderSerifFallback);

      String signature(ReaderSettings settings) => readerLayoutSignature(
        settings: settings,
        maxWidth: 360,
        maxHeight: 640,
        showTitle: true,
      );
      expect(signature(sans), isNot(signature(serif)));
      // 亚像素尺寸变化必须改变签名，否则旧分页会配上新页高。
      expect(
        readerLayoutSignature(
          settings: sans,
          maxWidth: 360,
          maxHeight: 640.4,
          showTitle: true,
        ),
        isNot(signature(sans)),
        reason: '页高出现亚像素变化就必须重新分页',
      );
      expect(
        readerLayoutSignature(
          settings: sans,
          maxWidth: 360.4,
          maxHeight: 640,
          showTitle: true,
        ),
        isNot(signature(sans)),
        reason: '页宽出现亚像素变化就必须重新分页',
      );

      final pagination = paginateChapter(
        title: '黑体排版章节',
        paragraphs: const <String>['第一段正文。', '第二段正文。'],
        settings: sans,
        maxWidth: 360,
        maxHeight: 640,
      );
      expect(pagination.pages, isNotEmpty);
      // maxHeight 记的是渲染页框高度，页底安全余量只体现在「放得下的内容」更少。
      expect(pagination.maxHeight, 640);
      expect(readerPageBottomSafety(sans), greaterThan(0));
    });
  });
}
