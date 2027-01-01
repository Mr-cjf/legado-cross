import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/book_detail_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

// 下载入口回归：文本模式顶栏在注入 onDownload 时显示下载按钮（窄屏不挤没标题
// 且不溢出），未注入时隐藏；详情页在注入 onDownload 时显示「下载整本」按钮。
// 全部离线，内容由演示书或测试替身提供。

const _chapters = <ChapterInfo>[
  ChapterInfo(title: '第一章 灯塔', url: 'chapter/1'),
  ChapterInfo(title: '第二章 退潮刻痕', url: 'chapter/2'),
];

const _detailBook = BookshelfBook(
  id: 'download-entry-book',
  title: '雾港来信',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: 'https://one.example',
  sourceName: '松窗书房',
  bookUrl: 'https://one.example/book/1',
);

class _EntryContent extends ReaderContentRepository {
  _EntryContent(ReaderStorage storage) : super(storage: storage);

  @override
  Future<BookInfo?> loadBookInfoFor(ContentBookRef ref) async => null;

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref, {String origin = 'user'}) async => _chapters;

  @override
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async =>
      ChapterText(
        title: _chapters[index].title,
        content: '第 ${index + 1} 章正文：潮声一层层推上岸，把旧木牌打得发亮。',
        fromCache: true,
      );

  @override
  Future<String> sourceNameFor(String sourceUrl) async => '松窗书房';
}

class _EntryController extends ReaderController {
  _EntryController(ReaderStorage storage, this._repository)
    : super(
        storage: storage,
        progressSaveDebounce: const Duration(milliseconds: 1),
      );

  final _EntryContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

Future<(ReaderController, BookshelfBook)> _pumpReader(
  WidgetTester tester, {
  required Size size,
  ValueChanged<BookshelfBook>? onDownload,
  VoidCallback? onOpenDetails,
  VoidCallback? onSwitchSource,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);

  final services = createDefaultAppServices();
  final controller = ReaderController(
    storage: InMemoryReaderStorage(),
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  addTearDown(controller.dispose);
  await controller.load();
  await controller.addDemoBooks(now: DateTime(2026, 1, 1));
  final book = controller.books.first;

  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: ReaderPage(
        book: book,
        controller: controller,
        onDownload: onDownload,
        onOpenDetails: onOpenDetails == null ? null : (_) => onOpenDetails(),
        onSwitchSource: onSwitchSource == null ? null : (_) => onSwitchSource(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (controller, book);
}

Finder _topBarTitle(String title) => find.descendant(
  of: find.byKey(const ValueKey<String>('reader-top-chrome')),
  matching: find.text(title),
);

void main() {
  testWidgets('文本模式顶栏：注入 onDownload 显示下载按钮并回传当前书籍', (tester) async {
    final downloads = <BookshelfBook>[];
    final (_, book) = await _pumpReader(
      tester,
      size: const Size(390, 844),
      onDownload: downloads.add,
      onOpenDetails: () {},
      onSwitchSource: () {},
    );

    final download = find.byTooltip('下载整本');
    expect(download, findsOneWidget);
    expect(_topBarTitle(book.title), findsOneWidget);
    expect(
      tester.getSize(_topBarTitle(book.title)).width,
      greaterThanOrEqualTo(44),
      reason: '顶栏按钮加下载入口后仍应给书名保留可读宽度',
    );
    expect(tester.takeException(), isNull);

    await tester.tap(download);
    await tester.pump();
    expect(downloads, hasLength(1));
    expect(downloads.single.id, book.id);
    expect(downloads.single.title, book.title);
  });

  testWidgets('320 宽窄屏：顶栏含下载入口不溢出且标题仍可见可点', (tester) async {
    final downloads = <BookshelfBook>[];
    final (_, book) = await _pumpReader(
      tester,
      size: const Size(320, 720),
      onDownload: downloads.add,
      onOpenDetails: () {},
      onSwitchSource: () {},
    );

    expect(tester.takeException(), isNull, reason: '窄屏顶栏不应溢出');
    final title = _topBarTitle(book.title);
    expect(title, findsOneWidget);
    expect(
      tester.getSize(title).width,
      greaterThanOrEqualTo(40),
      reason: '窄屏下标题不应被挤没',
    );
    final download = find.byTooltip('下载整本');
    expect(download, findsOneWidget);
    await tester.tap(download);
    await tester.pump();
    expect(downloads, hasLength(1));
    expect(downloads.single.id, book.id);
  });

  testWidgets('未注入 onDownload 时不显示下载按钮', (tester) async {
    await _pumpReader(tester, size: const Size(390, 844));
    expect(find.byTooltip('下载整本'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情页：注入 onDownload 显示「下载整本」并回调当前书籍', (tester) async {
    final storage = InMemoryReaderStorage();
    final controller = _EntryController(storage, _EntryContent(storage));
    addTearDown(controller.dispose);
    await controller.load();
    final downloads = <BookshelfBook>[];

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: BookDetailPage(
          controller: controller,
          onOpenBook: (_, {chapterIndex, chapter}) {},
          shelfBook: _detailBook,
          onDownload: downloads.add,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final download = find.text('下载整本');
    expect(download, findsOneWidget);
    await tester.tap(download);
    await tester.pump();
    expect(downloads, hasLength(1));
    expect(downloads.single.id, _detailBook.id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情页：未注入 onDownload 时不显示「下载整本」', (tester) async {
    final storage = InMemoryReaderStorage();
    final controller = _EntryController(storage, _EntryContent(storage));
    addTearDown(controller.dispose);
    await controller.load();

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: BookDetailPage(
          controller: controller,
          onOpenBook: (_, {chapterIndex, chapter}) {},
          shelfBook: _detailBook,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('下载整本'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
