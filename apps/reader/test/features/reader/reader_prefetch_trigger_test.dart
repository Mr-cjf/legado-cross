/// 阅读页预加载触发验证（S2）：读当前章成功后后台触发预加载。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

/// 磁盘缓存命中替身：章节正文直接从缓存返回（`fromCache: true`），不触网。
class _CachedContent extends ReaderContentRepository {
  _CachedContent(ReaderStorage storage) : super(storage: storage);

  static const List<String> titles = <String>['第一章 潮声', '第二章 旧信'];

  final List<int> loaded = <int>[];

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref, {String origin = 'user'}) async => [
    for (var index = 0; index < titles.length; index++)
      ChapterInfo(title: titles[index], url: 'https://text.test/c/$index'),
  ];

  @override
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async {
    loaded.add(index);
    return ChapterText(
      title: titles[index],
      content: '缓存正文：第 ${index + 1} 章从磁盘缓存读出。',
      fromCache: true,
    );
  }
}

/// 记录预加载调用的控制器替身：不真正预取，只记录阅读页触发了几次。
class _RecordingController extends ReaderController {
  _RecordingController({
    required super.storage,
    super.progressSaveDebounce,
  });

  final List<({String bookId, int chapterIndex})> prefetchCalls =
      <({String bookId, int chapterIndex})>[];

  /// 为 true 时预加载永不完成：验证阅读页不阻塞正文渲染。
  bool blockPrefetch = false;

  @override
  Future<void> prefetchAfter(BookshelfBook book, int chapterIndex) {
    prefetchCalls.add((bookId: book.id, chapterIndex: chapterIndex));
    if (blockPrefetch) return Completer<void>().future;
    return Future<void>.value();
  }
}

/// 正文来自 [_CachedContent]（磁盘缓存命中）的控制器替身。
class _CachedController extends _RecordingController {
  _CachedController({required super.storage, required this._repository});

  final _CachedContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

/// 取某章首段的前 10 个字，用于在阅读页正文中做部分匹配。
String _opening(DemoBook book, int chapterIndex) {
  final paragraph = book.chapters[chapterIndex].paragraphs.first;
  return paragraph.length > 10 ? paragraph.substring(0, 10) : paragraph;
}

Future<({_RecordingController controller, BookshelfBook book})> _pumpReaderPage(
  WidgetTester tester, {
  bool blockPrefetch = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);

  final storage = InMemoryReaderStorage();
  final setup = ReaderController(
    storage: storage,
    progressSaveDebounce: Duration.zero,
  );
  await setup.load();
  await setup.addDemoBooks(now: DateTime(2026, 1, 1));
  final book = setup.books.firstWhere(
    (candidate) => candidate.id == demoBooks.first.id,
    orElse: () => setup.books.first,
  );
  setup.dispose();

  final controller = _RecordingController(
    storage: storage,
    progressSaveDebounce: Duration.zero,
  );
  addTearDown(controller.dispose);
  controller.blockPrefetch = blockPrefetch;
  await controller.load();

  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: ReaderPage(book: book, controller: controller),
    ),
  );
  await tester.pumpAndSettle();
  return (controller: controller, book: book);
}

const _cachedBook = BookshelfBook(
  id: 'prefetch-cache-book',
  title: '雾港来信',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: 'https://text.test',
  sourceName: '松窗书房',
  bookUrl: 'https://text.test/book/1',
);

void main() {
  testWidgets('章节加载成功后触发一次预加载，传入书籍与当前章序号', (tester) async {
    final result = await _pumpReaderPage(tester);

    expect(find.byTooltip('目录'), findsOneWidget, reason: '应进入阅读页');
    expect(result.controller.prefetchCalls, <({String bookId, int chapterIndex})>[
      (bookId: result.book.id, chapterIndex: 0),
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预加载未完成时不阻塞正文渲染', (tester) async {
    final result = await _pumpReaderPage(tester, blockPrefetch: true);
    final demo = findDemoBook(result.book.id)!;

    expect(result.controller.prefetchCalls, hasLength(1));
    expect(
      find.textContaining(_opening(demo, 0)),
      findsWidgets,
      reason: '后台预加载尚未完成时正文仍应正常渲染',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('磁盘缓存命中后仍触发预加载', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    final storage = InMemoryReaderStorage();
    final content = _CachedContent(storage);
    final controller = _CachedController(
      storage: storage,
      repository: content,
    );
    addTearDown(controller.dispose);
    await controller.load();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: ReaderPage(book: _cachedBook, controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining('缓存正文：第 1 章'),
      findsOneWidget,
      reason: '当前章正文应命中磁盘缓存渲染出来',
    );
    expect(content.loaded, <int>[0]);
    expect(
      controller.prefetchCalls,
      <({String bookId, int chapterIndex})>[
        (bookId: _cachedBook.id, chapterIndex: 0),
      ],
      reason: '缓存命中不等于后续章节已缓存，仍应触发预加载',
    );
    expect(tester.takeException(), isNull);
  });
}
