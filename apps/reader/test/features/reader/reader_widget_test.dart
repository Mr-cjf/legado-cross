import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/features/reader/presentation/reader_style_panel.dart';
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

Future<ReaderController> _pumpReader(
  WidgetTester tester, {
  Size size = _phoneSize,
  InMemoryReaderStorage? storage,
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
  await tester.pumpAndSettle();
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

void main() {
  testWidgets('手机空书架：显示引导，加入演示书籍后可进入阅读页', (tester) async {
    final controller = await _pumpReader(tester);

    expect(find.byType(ShelfSidebar), findsNothing, reason: '手机档不显示侧栏');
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

  testWidgets('样式设置：切换夜间主题并调整字号', (tester) async {
    final controller = await _joinDemosAndOpenFirst(tester);

    await tester.tap(find.byTooltip('样式设置'));
    await tester.pumpAndSettle();
    expect(find.text('阅读主题'), findsOneWidget);
    expect(find.text('字号'), findsOneWidget);

    await tester.tap(find.text('夜间'));
    await tester.pumpAndSettle();
    expect(controller.settings.themeId, ReaderThemeId.night);

    await tester.tap(find.byTooltip('增大字号'));
    await tester.pumpAndSettle();
    expect(controller.settings.fontSize, ReaderSettings.defaultFontSize + 1);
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
