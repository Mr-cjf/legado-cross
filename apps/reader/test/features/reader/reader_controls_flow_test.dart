import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/reader_toc_panel.dart';
import 'package:material_ui/material_ui.dart';

const Size _phoneSize = Size(390, 844);
const Size _desktopSize = Size(1280, 800);
final RegExp _pagedLabelPattern = RegExp(
  r'^第 (\d+)/(\d+) 页 · 第 (\d+)/(\d+) 章$',
);

String _opening(DemoBook book, int chapterIndex) {
  final paragraph = book.chapters[chapterIndex].paragraphs.first;
  return paragraph.length > 10 ? paragraph.substring(0, 10) : paragraph;
}

void _useSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

/// 预置书架与第一本演示书；[chapterIndex] 非空时写入该章章首进度。
Future<InMemoryReaderStorage> _seedShelf({int? chapterIndex}) async {
  final storage = InMemoryReaderStorage();
  final setup = ReaderController(
    storage: storage,
    services: createDefaultAppServices(),
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  await setup.load();
  await setup.addDemoBooks(now: DateTime(2026, 1, 1));
  final book = setup.books.firstWhere(
    (candidate) => candidate.id == demoBooks.first.id,
  );
  if (chapterIndex != null) {
    final total = findDemoBook(book.id)!.chapters.length;
    await setup.saveProgress(
      ReadingProgress(
        bookId: book.id,
        chapterIndex: chapterIndex,
        charOffset: 0,
        chapterLength: 0,
        chapterCount: total,
        updatedAt: DateTime(2026, 1, 1, 12),
      ),
      immediate: true,
    );
  }
  await setup.flush();
  setup.dispose();
  return storage;
}

Future<(ReaderController, BookshelfBook)> _loadFirstDemo(
  WidgetTester tester,
) async {
  final storage = await _seedShelf();
  final controller = ReaderController(
    storage: storage,
    services: createDefaultAppServices(),
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  addTearDown(controller.dispose);
  await controller.load();
  final book = controller.books.firstWhere(
    (candidate) => candidate.id == demoBooks.first.id,
  );
  return (controller, book);
}

Future<void> _pumpStandaloneReader(
  WidgetTester tester, {
  required ReaderController controller,
  required BookshelfBook book,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: ReaderPage(book: book, controller: controller),
    ),
  );
  await tester.pumpAndSettle();
}

Future<ReaderController> _pumpReaderApp(
  WidgetTester tester, {
  required InMemoryReaderStorage storage,
}) async {
  _useSurface(tester, _phoneSize);
  final services = createDefaultAppServices();
  final controller = ReaderController(
    storage: storage,
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    ReaderApp(
      controller: controller,
      importService: SourceImportService(services),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

/// 阅读页内接收方向键的真实 FocusNode（debugLabel 为「阅读正文」）。
FocusNode _readerFocusNode(WidgetTester tester) {
  return tester
      .widget<Focus>(
        find.byWidgetPredicate(
          (widget) => widget is Focus && widget.focusNode?.debugLabel == '阅读正文',
        ),
      )
      .focusNode!;
}

Future<void> _pressKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

/// 分页模式底栏的「第 x/y 页 · 第 a/b 章」标签文本。
String _pagedLabel(WidgetTester tester) {
  final matches = tester
      .widgetList<Text>(
        find.descendant(
          of: find.byType(ReaderPage),
          matching: find.byType(Text),
        ),
      )
      .map((text) => text.data ?? '')
      .where((value) => _pagedLabelPattern.hasMatch(value))
      .toList();
  expect(matches, isNotEmpty, reason: '分页模式底栏应显示「第 x/y 页 · 第 a/b 章」');
  return matches.first;
}

/// 返回 (当前页, 总页数, 当前章序号 0 起, 总章数)。
(int, int, int, int) _parsePagedLabel(String label) {
  final match = _pagedLabelPattern.firstMatch(label)!;
  return (
    int.parse(match.group(1)!),
    int.parse(match.group(2)!),
    int.parse(match.group(3)!) - 1,
    int.parse(match.group(4)!),
  );
}

double _scrollOffset(WidgetTester tester) {
  final scrollable = find.descendant(
    of: find.byType(SingleChildScrollView),
    matching: find.byType(Scrollable),
  );
  expect(scrollable, findsOneWidget, reason: '文字滚动阅读应只有一个正文滚动区');
  return tester.state<ScrollableState>(scrollable).position.pixels;
}

void main() {
  testWidgets('手机分页：方向键逐页翻页、在章末进入下一章并可回章', (tester) async {
    _useSurface(tester, _phoneSize);
    final (controller, book) = await _loadFirstDemo(tester);
    final demoBook = findDemoBook(book.id)!;
    final totalChapters = demoBook.chapters.length;
    await _pumpStandaloneReader(tester, controller: controller, book: book);

    // 默认 390 宽使用分页模式：底栏显示页码与章数。
    final initial = _parsePagedLabel(_pagedLabel(tester));
    expect(initial.$1, 1);
    expect(initial.$3, 0);
    expect(initial.$4, totalChapters);
    expect(
      find.textContaining(_opening(demoBook, 0), findRichText: true),
      findsWidgets,
    );

    final readerFocus = _readerFocusNode(tester);
    expect(
      readerFocus.hasPrimaryFocus,
      isTrue,
      reason: '进入阅读页后焦点应落在阅读正文，方向键应可直接使用',
    );

    final totalPages = initial.$2;
    expect(totalPages, greaterThan(1), reason: '演示书首章在手机分页下应超过一页以验证页内翻页');

    // 右方向键翻页：仍在第 1 章第 2 页。
    await _pressKey(tester, LogicalKeyboardKey.arrowRight);
    var current = _parsePagedLabel(_pagedLabel(tester));
    expect(current.$1, 2, reason: '右方向键应先翻到章内第 2 页');
    expect(current.$3, 0, reason: '章内仍有下一页时不应提前跳章');

    // 左方向键回到第 1 章第 1 页。
    await _pressKey(tester, LogicalKeyboardKey.arrowLeft);
    current = _parsePagedLabel(_pagedLabel(tester));
    expect(current.$1, 1);
    expect(current.$3, 0);
    expect(
      find.textContaining(_opening(demoBook, 0), findRichText: true),
      findsWidgets,
    );

    // 持续按右方向键直到章末：翻完本章末页后进入第 2 章第 1 页。
    var pressed = 0;
    while (current.$3 == 0 && pressed < totalPages + 4) {
      await _pressKey(tester, LogicalKeyboardKey.arrowRight);
      current = _parsePagedLabel(_pagedLabel(tester));
      pressed++;
    }
    expect(pressed, lessThan(totalPages + 4), reason: '右方向键应能翻完本章并进入下一章');
    expect(current.$3, 1, reason: '章末继续右方向键应进入第 2 章');
    expect(current.$1, 1, reason: '进入下一章应停在第 1 页');
    expect(
      find.textContaining(_opening(demoBook, 1), findRichText: true),
      findsWidgets,
    );
    expect(
      controller.progressFor(book)?.chapterIndex,
      1,
      reason: '翻章后应保存当前章节进度',
    );

    // 在第 2 章第 1 页按左方向键：回到第 1 章最后一页。
    await _pressKey(tester, LogicalKeyboardKey.arrowLeft);
    current = _parsePagedLabel(_pagedLabel(tester));
    expect(current.$3, 0, reason: '上一章应回到第 1 章');
    expect(current.$1, current.$2, reason: '从下一章回退应停在上一章最后一页');
    expect(controller.progressFor(book)?.chapterIndex, 0);

    // 继续按左方向键翻回第 1 章第 1 页。
    pressed = 0;
    while (current.$1 > 1 && pressed < totalPages + 4) {
      await _pressKey(tester, LogicalKeyboardKey.arrowLeft);
      current = _parsePagedLabel(_pagedLabel(tester));
      pressed++;
    }
    expect(current.$1, 1, reason: '左方向键应能翻回第 1 章第 1 页');
    expect(current.$3, 0);

    // 已在第一章第 1 页再按左方向键：不越界，并提示已在第一章。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(find.text('已经是第一章了。'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('桌面滚动模式：左右方向键翻章，上下方向键滚动正文', (tester) async {
    _useSurface(tester, _desktopSize);
    final (controller, book) = await _loadFirstDemo(tester);
    final demoBook = findDemoBook(book.id)!;
    final totalChapters = demoBook.chapters.length;
    await _pumpStandaloneReader(tester, controller: controller, book: book);

    expect(find.byType(ReaderTocPanel), findsOneWidget, reason: '桌面宽度显示目录侧栏');
    final sliderFinder = find.descendant(
      of: find.byType(ReaderPage),
      matching: find.byType(Slider),
    );
    expect(sliderFinder, findsOneWidget, reason: '滚动模式底栏同样提供章节进度滑块');
    expect(tester.widget<Slider>(sliderFinder).value, 0);
    expect(find.textContaining('第 1/$totalChapters 章'), findsWidgets);
    expect(find.textContaining('全书 0%'), findsWidgets);
    expect(find.textContaining(_opening(demoBook, 0)), findsWidgets);
    expect(_scrollOffset(tester), 0);

    final readerFocus = _readerFocusNode(tester);
    expect(
      readerFocus.hasPrimaryFocus,
      isTrue,
      reason: '桌面进入阅读页后焦点应落在阅读正文，方向键应可直接使用',
    );

    // 右方向键：滚动模式直接翻到下一章。
    await _pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(find.textContaining('第 2/$totalChapters 章'), findsWidgets);
    expect(find.textContaining(_opening(demoBook, 1)), findsWidgets);
    expect(
      tester.widget<Slider>(sliderFinder).value,
      1,
      reason: '翻章后章节滑块应同步到第 2 章',
    );
    expect(controller.progressFor(book)?.chapterIndex, 1);

    // 左方向键：回到上一章章首。
    await _pressKey(tester, LogicalKeyboardKey.arrowLeft);
    expect(find.textContaining('第 1/$totalChapters 章'), findsWidgets);
    expect(find.textContaining(_opening(demoBook, 0)), findsWidgets);
    expect(tester.widget<Slider>(sliderFinder).value, 0);
    expect(controller.progressFor(book)?.chapterIndex, 0);
    expect(_scrollOffset(tester), 0);

    // 下方向键：正文向下滚动 48 逻辑像素；上方向键回到顶部。
    await _pressKey(tester, LogicalKeyboardKey.arrowDown);
    expect(_scrollOffset(tester), 48.0, reason: '下方向键应向下滚动一小步');

    await _pressKey(tester, LogicalKeyboardKey.arrowUp);
    expect(_scrollOffset(tester), 0, reason: '上方向键应滚回顶部');
  });

  testWidgets('手机分页：拖动章节进度条跳章并保存进度', (tester) async {
    _useSurface(tester, _phoneSize);
    final (controller, book) = await _loadFirstDemo(tester);
    final demoBook = findDemoBook(book.id)!;
    final totalChapters = demoBook.chapters.length;
    await _pumpStandaloneReader(tester, controller: controller, book: book);

    final sliderFinder = find.descendant(
      of: find.byType(ReaderPage),
      matching: find.byType(Slider),
    );
    expect(sliderFinder, findsOneWidget, reason: '分页模式底栏应有章节进度滑块');
    expect(tester.widget<Slider>(sliderFinder).value, 0);
    expect(find.textContaining('第 1/$totalChapters 章'), findsWidgets);
    expect(
      find.textContaining(_opening(demoBook, 0), findRichText: true),
      findsWidgets,
    );

    final rect = tester.getRect(sliderFinder);
    // 拖动滑块到最右端：跳到最后一章。
    await tester.dragFrom(
      Offset(rect.left + 16, rect.center.dy),
      Offset(rect.width - 12, 0),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(sliderFinder).value, totalChapters - 1.0);
    expect(
      find.textContaining('第 $totalChapters/$totalChapters 章'),
      findsWidgets,
    );
    expect(
      find.textContaining(
        _opening(demoBook, totalChapters - 1),
        findRichText: true,
      ),
      findsWidgets,
    );
    expect(
      controller.progressFor(book)?.chapterIndex,
      totalChapters - 1,
      reason: '拖动到最后一章后应保存对应章节进度',
    );

    // 拖动滑块到最左端：跳回第一章。
    await tester.dragFrom(
      Offset(rect.right - 16, rect.center.dy),
      Offset(-(rect.width - 12), 0),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(sliderFinder).value, 0);
    expect(find.textContaining('第 1/$totalChapters 章'), findsWidgets);
    expect(
      find.textContaining(_opening(demoBook, 0), findRichText: true),
      findsWidgets,
    );
    expect(
      controller.progressFor(book)?.chapterIndex,
      0,
      reason: '拖动回第一章后应保存第一章进度',
    );
  });

  testWidgets('已在架：阅读页不显示加入入口，阅读并返回书架后书架仍只一条且进度保留', (tester) async {
    final storage = await _seedShelf(chapterIndex: 1);
    final controller = await _pumpReaderApp(tester, storage: storage);
    final demoBook = findDemoBook(demoBooks.first.id)!;
    final totalChapters = demoBook.chapters.length;
    final bookId = demoBooks.first.id;

    // 自动恢复到上次阅读的第 2 章。
    expect(find.textContaining('第 2/$totalChapters 章'), findsWidgets);
    final shelfCountBefore = controller.books.length;
    expect(shelfCountBefore, demoBooks.length);
    expect(controller.isInShelf(bookId), isTrue);
    expect(controller.isTrialBook(bookId), isFalse);
    expect(controller.books.where((entry) => entry.id == bookId).length, 1);

    // 已在架书籍的阅读页不提供「加入书架」入口。
    expect(find.byTooltip('加入书架'), findsNothing, reason: '已在架书籍不应再出现加入书架入口');
    expect(find.text('加入书架'), findsNothing);

    // 实际阅读到第 3 章后返回书架：不产生重复条目，进度保持第 3 章。
    await tester.tap(find.text('下一章'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 3/$totalChapters 章'), findsWidgets);
    expect(
      find.textContaining(_opening(demoBook, 2), findRichText: true),
      findsWidgets,
    );

    await tester.tap(find.byTooltip('返回书架'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('目录'), findsNothing, reason: '应已离开阅读页回到书架');
    expect(
      controller.books.length,
      shelfCountBefore,
      reason: '阅读并返回后书架不应多出重复条目',
    );
    expect(controller.books.where((entry) => entry.id == bookId).length, 1);
    expect(controller.isInShelf(bookId), isTrue);
    expect(controller.isTrialBook(bookId), isFalse);
    expect(
      controller.progressForId(bookId)?.chapterIndex,
      2,
      reason: '返回书架后进度应保留在第 3 章',
    );
  });

  testWidgets('文字试读：系统返回选「再读一会儿」保留位置，点返回暂不加入清除试读且书架进度书签不落库', (tester) async {
    _useSurface(tester, _phoneSize);
    final storage = InMemoryReaderStorage();
    final controller = ReaderController(
      storage: storage,
      services: createDefaultAppServices(),
      progressSaveDebounce: const Duration(milliseconds: 1),
    );
    addTearDown(controller.dispose);
    await controller.load();
    final storageBefore = storage.snapshot;

    // 既有本地假数据（演示书）作为未入架试读书。
    final demoBook = findDemoBook(demoBooks.first.id)!;
    final totalChapters = demoBook.chapters.length;
    final trialBook = demoBook.toShelfBook(now: DateTime(2026, 1, 1));
    final trialId = trialBook.id;
    expect(controller.books, isEmpty);
    expect(
      controller.startTrial(
        trialBook,
        chapterIndex: 0,
        chapterCount: totalChapters,
      ),
      isNotNull,
      reason: '未入架的演示书应能开始内存试读',
    );
    expect(controller.isTrialBook(trialId), isTrue);
    expect(controller.isInShelf(trialId), isFalse);

    // 原入口页：模拟壳层阅读路由，真实 push 不带 onBack 的 ReaderPage，退出由阅读页自行 pop 回入口。
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: Builder(
          builder: (entryContext) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () {
                  Navigator.of(entryContext).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          ReaderPage(book: trialBook, controller: controller),
                    ),
                  );
                },
                child: const Text('打开试读入口'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing, reason: '打开前应停在原入口页');
    await tester.tap(find.text('打开试读入口'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(find.byTooltip('返回来处'), findsOneWidget, reason: '试读页退出按钮文案应为「返回来处」');

    // 初始在第 1 章第 1 页。
    final initial = _parsePagedLabel(_pagedLabel(tester));
    expect(initial.$1, 1);
    expect(initial.$3, 0);
    expect(initial.$4, totalChapters);
    expect(
      find.textContaining(_opening(demoBook, 0), findRichText: true),
      findsWidgets,
    );

    // 操作到非初始位置：翻到第 2 章，并在该章有多页时再翻到第 2 页。
    await tester.tap(find.text('下一章'));
    await tester.pumpAndSettle();
    var current = _parsePagedLabel(_pagedLabel(tester));
    expect(current.$3, 1, reason: '点「下一章」应进入第 2 章');
    expect(
      find.textContaining(_opening(demoBook, 1), findRichText: true),
      findsWidgets,
    );
    expect(
      controller.trialSession?.progress.chapterIndex,
      1,
      reason: '试读进度应随翻章更新到第 2 章',
    );
    if (current.$2 > 1) {
      await _pressKey(tester, LogicalKeyboardKey.arrowRight);
      current = _parsePagedLabel(_pagedLabel(tester));
      expect(current.$3, 1, reason: '章内翻页不应提前跳章');
      expect(current.$1, 2, reason: '右方向键应翻到第 2 章第 2 页');
    }
    // 在非初始位置加一个临时书签。
    await tester.tap(find.byTooltip('添加本章书签'));
    await tester.pumpAndSettle();
    expect(controller.bookmarksFor(trialId), [1], reason: '试读书签应只记录在试读会话内存中');
    final beforeBack = _parsePagedLabel(_pagedLabel(tester));
    expect(beforeBack.$3, 1);

    // 系统返回 → 确认弹窗 → 再读一会儿：没有退出，试读位置与试读会话保留。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('把这本书留在书架？'), findsOneWidget);
    expect(find.text('再读一会儿'), findsOneWidget);
    expect(find.text('暂不加入，返回'), findsOneWidget);
    expect(find.text('加入并返回'), findsOneWidget, reason: '文字试读应允许加入书架');
    await tester.tap(find.text('再读一会儿'));
    await tester.pumpAndSettle();
    expect(find.text('把这本书留在书架？'), findsNothing);
    expect(
      find.byType(ReaderPage),
      findsOneWidget,
      reason: '选「再读一会儿」应留在阅读页，不退出',
    );
    expect(find.text('打开试读入口'), findsNothing, reason: '选「再读一会儿」不应退回原入口');
    final afterStay = _parsePagedLabel(_pagedLabel(tester));
    expect(afterStay, beforeBack, reason: '选「再读一会儿」应保留试读位置（章与页不变）');
    expect(afterStay.$3, 1);
    expect(
      find.textContaining('第 2/$totalChapters 章'),
      findsWidgets,
      reason: '选「再读一会儿」后仍停在第 2 章',
    );
    expect(controller.trialSession?.bookId, trialId, reason: '试读会话不应被清除');
    expect(controller.isTrialBook(trialId), isTrue);
    expect(controller.isInShelf(trialId), isFalse);
    expect(controller.progressForId(trialId)?.chapterIndex, beforeBack.$3);
    if (beforeBack.$1 > 1) {
      expect(
        controller.progressForId(trialId)?.charOffset,
        greaterThan(0),
        reason: '试读进度应保留非章首的字符偏移',
      );
    }
    expect(controller.bookmarksFor(trialId), [1], reason: '再读一会儿后试读临时书签仍在');

    // 点返回 → 暂不加入，返回：回到原入口，试读清除，书架与进度/书签不落库。
    await tester.tap(find.byTooltip('返回来处'));
    await tester.pumpAndSettle();
    expect(find.text('把这本书留在书架？'), findsOneWidget);
    await tester.tap(find.text('暂不加入，返回'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing, reason: '放弃试读后应离开阅读页');
    expect(find.text('打开试读入口'), findsOneWidget, reason: '放弃试读后应回到原入口页');
    expect(controller.trialSession, isNull, reason: '放弃后试读会话应清除');
    expect(controller.isTrialBook(trialId), isFalse);
    expect(controller.isInShelf(trialId), isFalse, reason: '暂不加入不得入架');
    expect(controller.books, isEmpty, reason: '书架不应出现试读条目');
    expect(controller.progressForId(trialId), isNull, reason: '放弃后不应留试读进度');
    expect(controller.bookmarksFor(trialId), isEmpty, reason: '放弃后不应留试读书签');
    expect(controller.lastReadBook, isNull, reason: '放弃后不应记录上次阅读');
    // 退出时 flush 会写入空书架、默认设置、空书签与空上次阅读；试读数据不得出现在任何键中。
    expect(
      storage.snapshot.keys,
      isNot(contains(ReaderController.progressKey)),
      reason: '试读进度不应落库',
    );
    expect(
      storage.snapshot[ReaderController.shelfKey],
      '[]',
      reason: '书架不应写入试读书',
    );
    expect(
      storage.snapshot[ReaderController.bookmarksKey],
      '{}',
      reason: '试读书签不应落库',
    );
    expect(
      storage.snapshot[ReaderController.lastBookKey],
      '',
      reason: '上次阅读不应记录试读书',
    );
    expect(
      storage.snapshot.values.where((value) => value.contains(trialId)),
      isEmpty,
      reason: '存储中不应出现试读书的任何记录',
    );
    expect(storageBefore, isEmpty, reason: '试读开始前存储应为空');

    // 重开控制器读取同一存储：仍无试读书、无进度与书签残留。
    final reopened = ReaderController(
      storage: storage,
      services: createDefaultAppServices(),
      progressSaveDebounce: const Duration(milliseconds: 1),
    );
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.books, isEmpty);
    expect(reopened.isTrialBook(trialId), isFalse);
    expect(reopened.progressForId(trialId), isNull);
    expect(reopened.bookmarksFor(trialId), isEmpty);
    expect(reopened.lastReadBook, isNull);
  });
}
