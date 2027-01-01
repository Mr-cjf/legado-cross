import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/rules.dart';
import 'package:legado_cross/core/parser/content_blocks.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/book_detail_page.dart';
import 'package:legado_cross/features/reader/presentation/image_reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_download_sheet.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/services/reader_download/reader_download_bridge.dart';
import 'package:legado_cross/services/reader_download/reader_download_manager.dart';
import 'package:legado_cross/services/reader_download/reader_download_store.dart';
import 'package:material_ui/material_ui.dart';

// 壳层下载接线回归：ReaderApp/ReaderShell 收到 ReaderDownloadManager 后，
// 文本阅读页顶栏、图文更多菜单与详情页（阅读内详情与书架详情两个调用点）
// 都能打开下载面板，并由真实管理器完成整本下载。离线，不触网。

const _textSourceUrl = 'https://one.example';
const _imageSourceUrl = 'https://pictures.example';
const _textSource = BookSource(
  bookSourceUrl: _textSourceUrl,
  bookSourceName: '松窗书房',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);
const _imageSource = BookSource(
  bookSourceUrl: _imageSourceUrl,
  bookSourceName: '海图书房',
  bookSourceType: 2,
);
const _textBook = BookshelfBook(
  id: 'wiring-text-book',
  title: '雾港来信',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: _textSourceUrl,
  sourceName: '松窗书房',
  bookUrl: '$_textSourceUrl/book/1',
);
const _imageBook = BookshelfBook(
  id: 'wiring-image-book',
  title: '海边画册',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: _imageSourceUrl,
  sourceName: '海图书房',
  bookUrl: '$_imageSourceUrl/book',
);
const _textChapters = <ChapterInfo>[
  ChapterInfo(title: '第一章 灯塔', url: 'chapter/1'),
  ChapterInfo(title: '第二章 退潮刻痕', url: 'chapter/2'),
  ChapterInfo(title: '第三章 雨灯', url: 'chapter/3'),
];
const _imageChapters = <ChapterInfo>[
  ChapterInfo(title: '第一话 海边', url: 'image/1'),
  ChapterInfo(title: '第二话 归航', url: 'image/2'),
];
const _textBodies = <String>[
  '松窗书房正文：开篇的灯塔在雾里明明灭灭，守夜人提着灯走上石阶。',
  '松窗书房正文：潮水退去后，灯塔下的刻痕显出一行小字。',
  '松窗书房正文：雨夜里，油灯的光在窗上晃成一团暖黄。',
];
const _imageBodies = <String>[
  '图文第一章：海边的灯塔在雾里亮起。',
  '图文第二章：归航的船缓缓靠岸。',
];

const ValueKey<String> _statusKey = ValueKey<String>('reader-download-status');
const ValueKey<String> _cachedKey = ValueKey<String>('reader-download-cached');
const ValueKey<String> _startKey = ValueKey<String>('reader-download-start');
const ValueKey<String> _detailDownloadKey = ValueKey<String>(
  'book-detail-download',
);

class _WiringContent extends ReaderContentRepository {
  _WiringContent(
    InMemoryReaderStorage storage,
    AppServices services, {
    required this.source,
    required this.chapters,
    required this.bodies,
  }) : super(storage: storage, services: services);

  final BookSource source;
  final List<ChapterInfo> chapters;
  final List<String> bodies;
  final Set<int> cached = <int>{};

  @override
  Future<BookSource?> findSource(String sourceUrl) async =>
      sourceUrl.trim() == source.bookSourceUrl ? source : null;

  @override
  Future<String> sourceNameFor(String sourceUrl) async =>
      source.bookSourceName;

  @override
  Future<BookInfo?> loadBookInfoFor(ContentBookRef ref) async => null;

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref, {String origin = 'user'}) async => chapters;

  @override
  Future<Set<int>> cachedChapterIndexes(String bookId) async =>
      Set<int>.of(cached);

  @override
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async {
    cached.add(index);
    final imageMode = source.bookSourceType == 2;
    return ChapterText(
      title: chapters[index].title,
      content: imageMode ? '' : bodies[index],
      fromCache: false,
      blocks: imageMode
          ? <ContentBlock>[
              ContentBlock(type: ContentBlock.typeText, text: bodies[index]),
            ]
          : const <ContentBlock>[],
    );
  }
}

class _WiringController extends ReaderController {
  _WiringController(
    InMemoryReaderStorage storage,
    AppServices services,
    this._repository,
  ) : super(
        storage: storage,
        services: services,
        progressSaveDebounce: const Duration(milliseconds: 1),
      );

  final _WiringContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

class _WiringHarness {
  _WiringHarness({required this.content, required this.manager});

  final _WiringContent content;
  final ReaderDownloadManager manager;
}

Future<InMemoryReaderStorage> _seedShelf(
  AppServices services,
  BookshelfBook book,
) async {
  final storage = InMemoryReaderStorage();
  final setup = ReaderController(
    storage: storage,
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  await setup.load();
  expect(await setup.addBook(book), isTrue);
  await setup.flush();
  setup.dispose();
  return storage;
}

Future<_WiringHarness> _pumpShell(
  WidgetTester tester, {
  required BookSource source,
  required BookshelfBook book,
  required List<ChapterInfo> chapters,
  required List<String> bodies,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);

  final services = createDefaultAppServices(initialSources: <BookSource>[
    source,
  ]);
  final storage = await _seedShelf(services, book);
  final content = _WiringContent(
    storage,
    services,
    source: source,
    chapters: chapters,
    bodies: bodies,
  );
  final controller = _WiringController(storage, services, content);
  addTearDown(controller.dispose);
  final manager = ReaderDownloadManager(
    content: content,
    store: ReaderDownloadStore(storage: storage),
    bridge: ReaderDownloadBridge(platform: TargetPlatform.linux),
  );
  addTearDown(manager.dispose);
  controller.downloadRunning = manager.isDownloading;
  content.isDownloadingBook = manager.isDownloading;

  await tester.pumpWidget(
    ReaderApp(
      controller: controller,
      importService: SourceImportService(services),
      downloadManager: manager,
    ),
  );
  await tester.pumpAndSettle();
  return _WiringHarness(content: content, manager: manager);
}

Future<void> _closeSheet(WidgetTester tester) async {
  expect(find.byType(ReaderDownloadSheet), findsOneWidget);
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(find.byType(ReaderDownloadSheet), findsNothing);
}

Future<void> _openBookFromShelf(WidgetTester tester, String title) async {
  // 壳层会按上次阅读记录自动恢复到阅读页；已在阅读页时无需再从书架点开。
  if (find.byType(ReaderPage).evaluate().isNotEmpty) return;
  final entry = find.text(title);
  expect(entry, findsWidgets, reason: '书架应显示书籍「$title」');
  await tester.tap(entry.first);
  await tester.pumpAndSettle();
}

Future<void> _returnToShelf(WidgetTester tester) async {
  if (find.byType(ReaderPage).evaluate().isEmpty) return;
  await tester.tap(find.byTooltip('返回书架'));
  await tester.pumpAndSettle();
  expect(find.byType(ReaderPage), findsNothing, reason: '应回到书架');
}

void main() {
  testWidgets('文本阅读页与阅读内详情：下载面板可打开并完成整本下载', (tester) async {
    final harness = await _pumpShell(
      tester,
      source: _textSource,
      book: _textBook,
      chapters: _textChapters,
      bodies: _textBodies,
    );
    await _openBookFromShelf(tester, _textBook.title);
    expect(find.byTooltip('目录'), findsOneWidget, reason: '应进入文本阅读页');

    // 1) 文本模式顶栏下载按钮 → 下载面板。
    final download = find.byTooltip('下载整本');
    expect(
      download,
      findsOneWidget,
      reason: '壳层应通过 onDownload 给 ReaderPage 提供下载入口',
    );
    await tester.tap(download);
    await tester.pumpAndSettle();
    expect(find.byType(ReaderDownloadSheet), findsOneWidget);
    expect(find.text('整本下载'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '未开始');

    // 2) 面板内开始下载：进度与状态实时刷新到完成。
    await tester.tap(find.byKey(_startKey));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '下载完成');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 3/3 章');
    expect(harness.content.cached, <int>{0, 1, 2});
    await _closeSheet(tester);

    // 3) 阅读内详情（_pushReaderDetail）：详情页「下载整本」打开同一本书的面板。
    await tester.tap(find.byTooltip('查看书籍详情'));
    await tester.pumpAndSettle();
    expect(find.byType(BookDetailPage), findsOneWidget);
    final detailDownload = find.byKey(_detailDownloadKey);
    expect(
      detailDownload,
      findsOneWidget,
      reason: '壳层应通过 onDownload 给阅读内详情页提供下载入口',
    );
    await tester.tap(detailDownload);
    await tester.pumpAndSettle();
    expect(find.byType(ReaderDownloadSheet), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '下载完成');
    await _closeSheet(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('书架详情入口：详情页下载按钮打开下载面板', (tester) async {
    await _pumpShell(
      tester,
      source: _textSource,
      book: _textBook,
      chapters: _textChapters,
      bodies: _textBodies,
    );
    await _returnToShelf(tester);

    await tester.tap(find.byTooltip('书籍操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看详情'));
    await tester.pumpAndSettle();
    expect(find.byType(BookDetailPage), findsOneWidget);

    final detailDownload = find.byKey(_detailDownloadKey);
    expect(
      detailDownload,
      findsOneWidget,
      reason: '壳层应通过 onDownload 给书架详情页提供下载入口',
    );
    await tester.tap(detailDownload);
    await tester.pumpAndSettle();
    expect(find.byType(ReaderDownloadSheet), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '未开始');
    await _closeSheet(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图文阅读页：更多菜单「下载」接通下载面板并完成下载', (tester) async {
    await _pumpShell(
      tester,
      source: _imageSource,
      book: _imageBook,
      chapters: _imageChapters,
      bodies: _imageBodies,
    );
    await _openBookFromShelf(tester, _imageBook.title);
    expect(
      find.byType(ImageReaderPage),
      findsOneWidget,
      reason: '图文来源应先进入 ImageReaderPage 再转发到 ReaderPage',
    );

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('下载'), findsOneWidget);
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderDownloadSheet), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '未开始');

    await tester.tap(find.byKey(_startKey));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_statusKey)).data, '下载完成');
    expect(tester.widget<Text>(find.byKey(_cachedKey)).data, '已缓存 2/2 章');
    await _closeSheet(tester);
    expect(tester.takeException(), isNull);
  });
}
