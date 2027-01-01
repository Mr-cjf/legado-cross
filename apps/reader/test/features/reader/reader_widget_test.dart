import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/features/reader/presentation/reader_style_panel.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/reader_toc_panel.dart';
import 'package:legado_cross/features/reader/presentation/shelf_components.dart';
import 'package:material_ui/material_ui.dart';

const Size _phoneSize = Size(390, 844);
const Size _desktopSize = Size(1280, 800);

/// 取某章首段的前 10 个字，用于在阅读页正文中做部分匹配。
String _opening(DemoBook book, int chapterIndex) {
  final paragraph = book.chapters[chapterIndex].paragraphs.first;
  return paragraph.length > 10 ? paragraph.substring(0, 10) : paragraph;
}

bool? _paperSelected(WidgetTester tester, String label) {
  final option = find.ancestor(
    of: find.descendant(of: find.byType(ReaderStylePanel), matching: find.text(label)),
    matching: find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.selected != null,
    ),
  );
  expect(option, findsOneWidget, reason: '每个纸张选项应有选中态语义：$label');
  return tester.widget<Semantics>(option).properties.selected;
}

/// 正文段落样式（分页与滚动模式都以带样式的 Text 渲染正文）。
TextStyle _bodyTextStyle(WidgetTester tester, String opening) {
  return tester.widget<Text>(find.textContaining(opening).first).style!;
}

/// 以亮色主题直接挂载阅读页，不依赖壳层当前主题。
Future<void> _pumpStandaloneReader(
  WidgetTester tester, {
  required ReaderController controller,
  required BookshelfBook book,
}) async {
  await tester.pumpWidget(MaterialApp(
    theme: buildModuTheme(),
    home: ReaderPage(book: book, controller: controller),
  ));
  await tester.pumpAndSettle();
}

Future<ReaderController> _pumpReader(
  WidgetTester tester, {
  Size size = _phoneSize,
  InMemoryReaderStorage? storage,
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final resolvedStorage = storage ?? InMemoryReaderStorage();
  final services = createDefaultAppServices();
  final controller = ReaderController(
    storage: resolvedStorage,
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    ReaderApp(controller: controller, importService: SourceImportService(services)),
  );
  if (settle) {
    await tester.pumpAndSettle();
  }
  return controller;
}

Future<void> _openFirstDemoBook(WidgetTester tester) async {
  final first = demoBooks.first;
  final titleFinder = find.text(first.title);
  expect(titleFinder, findsWidgets, reason: '应能在书架上看到第一本演示书籍');
  await tester.tap(titleFinder.first);
  await tester.pumpAndSettle();
  expect(find.byTooltip('目录'), findsOneWidget, reason: '应进入阅读页');
}

Future<ReaderController> _joinDemosAndOpenFirst(
  WidgetTester tester, {
  Size size = _phoneSize,
}) async {
  final controller = await _pumpReader(tester, size: size);
  await tester.tap(find.text('加入演示书籍').first);
  await tester.pumpAndSettle();
  expect(controller.books, isNotEmpty);
  await _openFirstDemoBook(tester);
  return controller;
}

/// 预置书架与第 2 章的阅读进度，模拟「上次读到一半」。
Future<InMemoryReaderStorage> _seedHalfwayThroughFirstDemo() async {
  final storage = InMemoryReaderStorage();
  final services = createDefaultAppServices();
  final setup = ReaderController(
    storage: storage,
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  await setup.load();
  await setup.addDemoBooks(now: DateTime(2026, 1, 1));
  final book = setup.books.firstWhere(
    (candidate) => candidate.id == demoBooks.first.id,
    orElse: () => setup.books.first,
  );
  final total = findDemoBook(book.id)!.chapters.length;
  await setup.saveProgress(
    ReadingProgress(
      bookId: book.id,
      chapterIndex: 1,
      charOffset: 0,
      chapterLength: 0,
      chapterCount: total,
      updatedAt: DateTime(2026, 1, 1, 12),
    ),
    immediate: true,
  );
  await setup.flush();
  setup.dispose();
  return storage;
}

/// 预置书架与第 5/5 章的阅读进度（第 5 章开头，全书 80%），对应截图书架进度。
Future<InMemoryReaderStorage> _seedLastChapterOfFirstDemo() async {
  final storage = InMemoryReaderStorage();
  final services = createDefaultAppServices();
  final setup = ReaderController(
    storage: storage,
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  await setup.load();
  await setup.addDemoBooks(now: DateTime(2026, 1, 1));
  final book = setup.books.firstWhere(
    (candidate) => candidate.id == demoBooks.first.id,
    orElse: () => setup.books.first,
  );
  final total = findDemoBook(book.id)!.chapters.length;
  await setup.saveProgress(
    ReadingProgress(
      bookId: book.id,
      chapterIndex: total - 1,
      charOffset: 0,
      chapterLength: 0,
      chapterCount: total,
      updatedAt: DateTime(2026, 1, 1, 12),
    ),
    immediate: true,
  );
  await setup.flush();
  setup.dispose();
  return storage;
}

void main() {
  testWidgets('手机空书架：显示引导，加入演示书籍后可进入阅读页', (tester) async {
    final controller = await _pumpReader(tester);

    // 手机档导航在悬浮抽屉里：抽屉宽 min(64vw, 240)，默认收起在屏外，正文满宽。
    expect(find.byType(ShelfSidebar), findsOneWidget, reason: '手机档导航在悬浮抽屉里');
    expect(
      tester.getSize(find.byType(ShelfSidebar)).width,
      240,
      reason: '抽屉宽取 min(64vw, 240)：390 宽视口下封顶 240',
    );
    expect(
      tester.getRect(find.byType(ShelfSidebar)).left,
      -240,
      reason: '抽屉默认收起，整体在屏幕左侧之外',
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('shelf-workspace'))).width,
      390,
      reason: '移动档抽屉零占位，正文保持满宽',
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('shelf-workspace'))).left,
      0,
      reason: '正文从屏幕左缘开始，不被收起抽屉占位',
    );
    expect(find.text('你的书架还是空的'), findsOneWidget);
    expect(find.text('加入演示书籍'), findsWidgets);

    await tester.tap(find.text('加入演示书籍').first);
    await tester.pumpAndSettle();

    expect(controller.books.length, demoBooks.length);
    expect(find.text('你的书架还是空的'), findsNothing);
    expect(find.text(demoBooks.first.title), findsWidgets);

    await _openFirstDemoBook(tester);

    final first = demoBooks.first;
    expect(find.byTooltip('样式设置'), findsOneWidget);
    expect(find.text('上一章'), findsOneWidget);
    expect(find.text('下一章'), findsOneWidget);
    expect(find.textContaining('第 1/${first.chapters.length} 章'), findsWidgets);
    expect(find.textContaining(_opening(first, 0), findRichText: true), findsWidgets);
  });

  testWidgets('阅读页：上一章 / 下一章切换并更新进度显示', (tester) async {
    await _joinDemosAndOpenFirst(tester);
    final first = demoBooks.first;
    final total = first.chapters.length;

    await tester.tap(find.text('下一章'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 2/$total 章'), findsWidgets);
    expect(find.textContaining(_opening(first, 1), findRichText: true), findsWidgets);

    await tester.tap(find.text('上一章'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 1/$total 章'), findsWidgets);
    expect(find.textContaining(_opening(first, 0), findRichText: true), findsWidgets);
  });

  testWidgets('样式设置：亮色模式纸张切换夜读、保留会话记忆并调整字号', (tester) async {
    final storage = await _seedHalfwayThroughFirstDemo();
    final controller = ReaderController(
      storage: storage,
      services: createDefaultAppServices(),
      progressSaveDebounce: const Duration(milliseconds: 1),
    );
    addTearDown(controller.dispose);
    await controller.load();
    final book = controller.lastReadBook!;
    final opening = _opening(findDemoBook(book.id)!, 1);
    final fontSizeBefore = controller.settings.fontSize;
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    Future<void> pumpReaderPage() async {
      await tester.pumpWidget(MaterialApp(
        theme: buildModuTheme(),
        home: ReaderPage(book: book, controller: controller),
      ));
      await tester.pumpAndSettle();
    }

    Color? bodyColor() => tester.widget<Text>(
          find.textContaining(opening).first,
        ).style?.color;
    Color? pageBackground() => tester.widget<Scaffold>(
          find.descendant(of: find.byType(ReaderPage), matching: find.byType(Scaffold)),
        ).backgroundColor;

    await pumpReaderPage();
    expect(bodyColor(), ReaderPaper.white.ink, reason: '亮色模式默认使用纸白纸张');
    expect(pageBackground(), ReaderPaper.white.background);

    await tester.tap(find.byTooltip('样式设置'));
    await tester.pumpAndSettle();
    expect(find.text('亮色模式纸张'), findsOneWidget);
    expect(find.text('暗色模式纸张'), findsNothing);
    expect(find.text('阅读主题'), findsNothing);
    expect(find.text('字号'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ReaderStylePanel),
        matching: find.text('${fontSizeBefore.round()}'),
      ),
      findsOneWidget,
    );
    expect(_paperSelected(tester, '纸白'), isTrue);
    expect(_paperSelected(tester, '夜读'), isFalse);

    await tester.tap(find.descendant(
      of: find.byType(ReaderStylePanel),
      matching: find.text('夜读'),
    ));
    await tester.pumpAndSettle();
    expect(_paperSelected(tester, '夜读'), isTrue, reason: '夜读选项应处于选中态');
    expect(_paperSelected(tester, '纸白'), isFalse);
    expect(bodyColor(), ReaderPaper.night.ink, reason: '夜读纸张应改变正文墨色');
    expect(pageBackground(), ReaderPaper.night.background, reason: '夜读纸张应改变页面背景');
    expect(controller.settings.themeId, isNot(ReaderThemeId.night), reason: '不再写旧 settings.themeId');

    await tester.ensureVisible(find.byTooltip('增大字号'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('增大字号'));
    await tester.pumpAndSettle();
    expect(controller.settings.fontSize, fontSizeBefore + 1);
    expect(
      find.descendant(
        of: find.byType(ReaderStylePanel),
        matching: find.text('${fontSizeBefore.round() + 1}'),
      ),
      findsOneWidget,
    );

    // 会话记忆：重新进入同一本书仍保留夜读纸张与字号，不依赖旧 themeId。
    await tester.ensureVisible(find.byTooltip('关闭样式设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭样式设置'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderStylePanel), findsNothing);
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpAndSettle();
    await pumpReaderPage();
    expect(bodyColor(), ReaderPaper.night.ink, reason: '重进后正文仍为夜读纸张');
    expect(pageBackground(), ReaderPaper.night.background, reason: '重进后页面背景仍为夜读纸张');
    expect(controller.settings.fontSize, fontSizeBefore + 1);
    await tester.tap(find.byTooltip('样式设置'));
    await tester.pumpAndSettle();
    expect(find.text('亮色模式纸张'), findsOneWidget);
    expect(_paperSelected(tester, '夜读'), isTrue);
    expect(_paperSelected(tester, '纸白'), isFalse);
  });

  testWidgets('样式设置：新会话无历史设置默认字号 20，增大到 21 并同步到正文', (tester) async {
    final storage = await _seedHalfwayThroughFirstDemo();
    // 预置流程会回写一次默认设置；移除后模拟从未保存过设置的新会话。
    await storage.remove(ReaderController.settingsKey);
    expect(
      storage.snapshot.containsKey(ReaderController.settingsKey),
      isFalse,
      reason: '新会话不应预置任何历史设置',
    );
    final controller = ReaderController(
      storage: storage,
      services: createDefaultAppServices(),
      progressSaveDebounce: const Duration(milliseconds: 1),
    );
    addTearDown(controller.dispose);
    await controller.load();
    final book = controller.lastReadBook!;
    final opening = _opening(findDemoBook(book.id)!, 1);
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    expect(
      controller.settings.fontSize,
      kModuReaderDefaults.fontSize,
      reason: '新会话未保存设置时应采用映想默认字号 20',
    );
    await _pumpStandaloneReader(tester, controller: controller, book: book);
    expect(
      _bodyTextStyle(tester, opening).fontSize,
      kModuReaderDefaults.fontSize,
      reason: '实际正文初始字号应为 20',
    );

    await tester.tap(find.byTooltip('样式设置'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(ReaderStylePanel), matching: find.text('20')),
      findsOneWidget,
      reason: '样式面板应显示初始字号 20',
    );

    await tester.ensureVisible(find.byTooltip('增大字号'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('增大字号'));
    await tester.pumpAndSettle();

    expect(controller.settings.fontSize, kModuReaderDefaults.fontSize + 1);
    expect(
      find.descendant(of: find.byType(ReaderStylePanel), matching: find.text('21')),
      findsOneWidget,
      reason: '样式面板应显示增大后的字号 21',
    );
    expect(
      _bodyTextStyle(tester, opening).fontSize,
      kModuReaderDefaults.fontSize + 1,
      reason: '实际正文应随字号同步到 21',
    );
  });

  testWidgets('样式设置：已保存完整旧默认且字号 18 的用户保留 18，增大到 19', (tester) async {
    final storage = await _seedHalfwayThroughFirstDemo();
    await storage.writeString(
      ReaderController.settingsKey,
      jsonEncode(<String, Object>{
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
    final controller = ReaderController(
      storage: storage,
      services: createDefaultAppServices(),
      progressSaveDebounce: const Duration(milliseconds: 1),
    );
    addTearDown(controller.dispose);
    await controller.load();
    final book = controller.lastReadBook!;
    final opening = _opening(findDemoBook(book.id)!, 1);
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    expect(controller.settings.fontSize, 18.0, reason: '已保存的用户字号 18 不应被新默认覆盖');
    await _pumpStandaloneReader(tester, controller: controller, book: book);
    expect(
      _bodyTextStyle(tester, opening).fontSize,
      18.0,
      reason: '已保存用户设置时实际正文应保留 18',
    );

    await tester.tap(find.byTooltip('样式设置'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(ReaderStylePanel), matching: find.text('18')),
      findsOneWidget,
      reason: '样式面板应显示已保存的字号 18',
    );

    await tester.ensureVisible(find.byTooltip('增大字号'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('增大字号'));
    await tester.pumpAndSettle();
    expect(controller.settings.fontSize, 19.0);
    expect(_bodyTextStyle(tester, opening).fontSize, 19.0);
  });

  testWidgets('样式设置：面板未关闭直接卸载阅读页不抛停用组件或释放后 setState 异常', (tester) async {
    final storage = await _seedHalfwayThroughFirstDemo();
    final controller = ReaderController(
      storage: storage,
      services: createDefaultAppServices(),
      progressSaveDebounce: const Duration(milliseconds: 1),
    );
    addTearDown(controller.dispose);
    await controller.load();
    final book = controller.lastReadBook!;
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await _pumpStandaloneReader(tester, controller: controller, book: book);
    await tester.tap(find.byTooltip('样式设置'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderStylePanel), findsOneWidget);

    // 不先关闭面板，直接替换整棵树卸载 ReaderPage。
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpAndSettle();
    expect(
      tester.takeException(),
      isNull,
      reason: '卸载阅读页时面板不应再访问已停用组件上下文或已释放的 State',
    );
    expect(find.byType(ReaderStylePanel), findsNothing);

    // 再次进入同一本书仍正常，无遗留异常。
    await _pumpStandaloneReader(tester, controller: controller, book: book);
    expect(tester.takeException(), isNull);
    expect(
      find.textContaining(_opening(findDemoBook(book.id)!, 1)),
      findsWidgets,
    );
  });

  testWidgets('目录面板：展示章节列表并跳转到第二章', (tester) async {
    await _joinDemosAndOpenFirst(tester);
    final first = demoBooks.first;
    final total = first.chapters.length;

    await tester.tap(find.byTooltip('目录'));
    await tester.pumpAndSettle();
    expect(find.text('共 $total 章 · 第 1 章'), findsOneWidget);

    await tester.tap(find.text(first.chapters[1].title));
    await tester.pumpAndSettle();

    expect(find.textContaining('第 2/$total 章'), findsWidgets);
    expect(find.textContaining(_opening(first, 1), findRichText: true), findsWidgets);
  });

  testWidgets('添加书源：空输入与非法内容给出友好提示', (tester) async {
    final controller = await _pumpReader(tester);

    await tester.tap(find.text('添加书源').first);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);

    await tester.tap(find.text('导入书源'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请先粘贴书源'), findsWidgets);

    await tester.enterText(find.byType(TextField).first, '这不是书源 JSON');
    await tester.tap(find.text('导入书源'));
    await tester.pumpAndSettle();
    expect(find.textContaining('书源格式不正确'), findsWidgets);
    expect(controller.books, isEmpty);
    expect(find.byType(Dialog), findsOneWidget, reason: '失败后对话框保持打开以便修改');
  });

  testWidgets('桌面宽度：书架显示侧栏，阅读页显示目录侧栏', (tester) async {
    final controller = await _pumpReader(tester, size: _desktopSize);

    expect(find.byType(ShelfSidebar), findsOneWidget);
    expect(
      tester.getSize(find.byType(ShelfSidebar)).width,
      232,
      reason: '桌面常驻侧栏展开宽 232',
    );
    expect(find.text('书架藏书'), findsOneWidget);
    expect(find.text('你的书架还是空的'), findsOneWidget);

    await tester.tap(find.text('加入演示书籍').first);
    await tester.pumpAndSettle();
    expect(controller.books.length, demoBooks.length);
    await _openFirstDemoBook(tester);

    expect(find.byType(ReaderTocPanel), findsOneWidget);
    expect(find.byType(ReaderStylePanel), findsNothing);
    expect(find.text('共 ${demoBooks.first.chapters.length} 章 · 第 1 章'), findsOneWidget);

    await tester.tap(find.byTooltip('样式设置'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderStylePanel), findsOneWidget);
  });

  testWidgets('重开应用：自动恢复上次阅读的书籍与章节，返回后不再自动跳转', (tester) async {
    final storage = await _seedHalfwayThroughFirstDemo();

    final controller = await _pumpReader(tester, storage: storage);
    final demoBook = findDemoBook(controller.lastReadBook!.id)!;
    final total = demoBook.chapters.length;

    expect(find.byTooltip('目录'), findsOneWidget, reason: '应自动进入上次阅读的书籍');
    expect(find.textContaining('第 2/$total 章'), findsWidgets);
    expect(find.textContaining(_opening(demoBook, 1), findRichText: true), findsWidgets);

    await tester.tap(find.byTooltip('返回书架'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('目录'), findsNothing);
    expect(find.text(demoBook.title), findsWidgets);
    expect(find.text('继续阅读'), findsWidgets);
  });

  testWidgets('第 5/5 章 80% 进度：加载与分页前逐帧不显示全书 0%，分页后显示全书 80%', (tester) async {
    final storage = await _seedLastChapterOfFirstDemo();
    await _pumpReader(tester, storage: storage, settle: false);
    final total = demoBooks.first.chapters.length;
    expect(total, 5);

    // 逐帧推进：目录加载中、章节加载中、分页完成前都不能把进度误显示成 0%。
    var sawChapter = false;
    var sawPageLabel = false;
    for (var frame = 0; frame < 60; frame++) {
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.textContaining('全书 0%'), findsNothing, reason: '第 $frame 帧不应显示全书 0%');
      if (!sawChapter && find.textContaining('第 5/5 章').evaluate().isNotEmpty) {
        sawChapter = true;
        expect(find.textContaining('全书 80%'), findsWidgets, reason: '分页前应回退显示已保存进度 80%');
      }
      if (sawChapter && find.textContaining('页 · 第 5/5 章').evaluate().isNotEmpty) {
        sawPageLabel = true;
        break;
      }
    }
    expect(sawChapter, isTrue, reason: '应进入第 5/5 章的阅读页');
    expect(sawPageLabel, isTrue, reason: '分页完成后应调度重建，底栏带出页码');
    await tester.pumpAndSettle();

    expect(find.textContaining('第 5/5 章'), findsWidgets);
    expect(find.textContaining('全书 80%'), findsWidgets);
    expect(find.textContaining('全书 0%'), findsNothing, reason: '分页完成后也不应显示全书 0%');
    expect(find.textContaining('页 · 第 5/5 章'), findsWidgets, reason: '分页完成后底栏应带出页码');

    await tester.tap(find.byTooltip('返回书架'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 5 章 · 全书 80%'), findsWidgets);
  });

  testWidgets('目录未加载（total == 0）：回退已保存进度 80%，不显示全书 0%', (tester) async {
    final storage = await _seedLastChapterOfFirstDemo();
    final services = createDefaultAppServices();
    final controller = ReaderController(
      storage: storage,
      services: services,
      progressSaveDebounce: const Duration(milliseconds: 1),
    );
    addTearDown(controller.dispose);
    await controller.load();
    final book = controller.lastReadBook!;
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(home: ReaderPage(book: book, controller: controller)));
    // 首帧目录尚未加载（total == 0），底栏回退到已保存进度而不是 0%。
    expect(find.textContaining('第 5/5 章'), findsNothing, reason: '目录未加载时不应显示章节计数');
    expect(find.textContaining('全书 0%'), findsNothing, reason: '目录加载中不应误显示全书 0%');
    expect(find.textContaining('全书 80%'), findsWidgets, reason: '目录加载中应回退到已保存进度 80%');

    await tester.pumpAndSettle();
    expect(find.textContaining('第 5/5 章'), findsWidgets);
    expect(find.textContaining('全书 80%'), findsWidgets);
    expect(find.textContaining('全书 0%'), findsNothing);
  });

  testWidgets('继续阅读卡片「从头开始」：进度重置回第一章', (tester) async {
    final storage = await _seedHalfwayThroughFirstDemo();
    final controller = await _pumpReader(tester, storage: storage);
    final demoBook = findDemoBook(controller.lastReadBook!.id)!;
    final total = demoBook.chapters.length;

    // 先退出自动恢复打开的阅读页，回到书架上的「继续阅读」卡片。
    await tester.tap(find.byTooltip('返回书架'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('从头开始'));
    await tester.pumpAndSettle();

    expect(find.textContaining('第 1/$total 章'), findsWidgets);
    expect(find.textContaining(_opening(demoBook, 0), findRichText: true), findsWidgets);
  });
}
