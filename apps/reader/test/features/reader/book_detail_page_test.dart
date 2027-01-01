import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/rules.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/parser/parser_exception.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/book_detail_page.dart';
import 'package:legado_cross/features/reader/presentation/book_result_row.dart';
import 'package:legado_cross/features/reader/presentation/book_cover.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/region_status.dart';
import 'package:material_ui/material_ui.dart';

const _first = SearchBook(
  name: '雾港来信',
  author: '',
  bookUrl: 'https://one.example/book/1',
  origin: 'https://one.example',
  originName: '松窗书房',
);
const _second = SearchBook(
  name: '雾港来信',
  author: '',
  bookUrl: 'https://two.example/novel/23',
  origin: 'https://two.example',
  originName: '白鹭书屋',
);
const _chapters = [
  ChapterInfo(title: '第一章 灯塔', url: 'chapter/1'),
  ChapterInfo(title: '第二章 退潮刻痕', url: 'chapter/2'),
  ChapterInfo(title: '第三章 雨灯', url: 'chapter/3'),
];

BookshelfBook _saved(SearchBook entry, {String? id}) => BookshelfBook(
  id: id ?? BookshelfBook.networkId(entry.origin, entry.bookUrl),
  title: entry.name,
  author: entry.author,
  origin: BookOrigin.network,
  sourceUrl: entry.origin,
  sourceName: entry.originName,
  bookUrl: entry.bookUrl,
);

class _DetailContent extends ReaderContentRepository {
  _DetailContent(
    ReaderStorage storage, {
    this.info,
    this.directory,
    super.services,
  }) : super(storage: storage);

  final Future<BookInfo?> Function(ContentBookRef)? info;
  final Future<List<ChapterInfo>> Function(ContentBookRef)? directory;
  final directories = <ContentBookRef>[];

  /// 按发生顺序记录详情加载、目录加载与清缓存，供下拉刷新用例核对顺序。
  final events = <String>[];
  final clearedBooks = <String>[];

  @override
  Future<BookInfo?> loadBookInfoFor(ContentBookRef ref) async {
    events.add('info');
    final load = info;
    return load == null ? null : await load(ref);
  }

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref, {String origin = 'user'}) async {
    events.add('directory');
    directories.add(ref);
    final load = directory;
    return load == null ? _chapters : await load(ref);
  }

  @override
  Future<void> clearBookCache(String bookId) async {
    events.add('clear');
    clearedBooks.add(bookId);
    await super.clearBookCache(bookId);
  }

  @override
  Future<String> sourceNameFor(String sourceUrl) async => switch (sourceUrl) {
    'https://one.example' => _first.originName,
    'https://two.example' => _second.originName,
    _ => '',
  };
}

class _DetailController extends ReaderController {
  _DetailController(ReaderStorage storage, this._repository)
    : super(storage: storage);

  final _DetailContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

const _firstSource = BookSource(
  bookSourceUrl: 'https://one.example',
  bookSourceName: '松窗书房',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);
const _secondSource = BookSource(
  bookSourceUrl: 'https://two.example',
  bookSourceName: '白鹭书屋',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);
const _thirdSource = BookSource(
  bookSourceUrl: 'https://three.example',
  bookSourceName: '青灯书阁',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);

const _firstAuthor = SearchBook(
  name: '雾港来信',
  author: '林舟',
  bookUrl: 'https://one.example/book/1',
  origin: 'https://one.example',
  originName: '松窗书房',
);
const _secondAuthor = SearchBook(
  name: '雾港来信',
  author: '林舟',
  bookUrl: 'https://two.example/novel/23',
  origin: 'https://two.example',
  originName: '白鹭书屋',
);
const _thirdAuthor = SearchBook(
  name: '雾港来信',
  author: '林舟',
  bookUrl: 'https://three.example/b/7',
  origin: 'https://three.example',
  originName: '青灯书阁',
);

const _replayOrigin = 'https://comic.example';
const _replayBookUrl = 'https://comic.example/offline-sample/comic/tk-g01/';
const _replayEntry = SearchBook(
  name: '雾港漫画',
  author: '图库作者',
  bookUrl: _replayBookUrl,
  origin: _replayOrigin,
  originName: '本地回放图库',
);

/// [withSample] 为 false 时注释里仍写标记、地址仍落在 `/offline-sample/`，
/// 但缺少结构化回放数据：按契约不应识别为离线回放样本。
BookSource _replaySource({bool withSample = true}) => BookSource(
  bookSourceUrl: _replayOrigin,
  bookSourceName: '本地回放图库',
  bookSourceType: 2,
  bookSourceComment: 'TUKU-OFFLINE-SAMPLE-v1',
  extra: withSample
      ? const {
          'offlineSample': {
            'marker': 'TUKU-OFFLINE-SAMPLE-v1',
            'replayPathPrefix': '/offline-sample/',
            'books': [
              {'id': 'tk-g01'},
            ],
          },
        }
      : const {},
);

class _SourceSearchService extends SourceImportService {
  _SourceSearchService(super.services, this.respond);

  final Future<List<SearchBook>> Function(BookSource, String) respond;
  final requests = <(String, String)>[];

  @override
  Future<List<SearchBook>> search(BookSource source, String keyword) {
    requests.add((source.bookSourceUrl, keyword));
    return respond(source, keyword);
  }
}

/// 旧数据兼容：历史写入的书源地址与书籍地址可能带首尾空白。
BookshelfBook _legacyWhitespace() => BookshelfBook(
  id: 'legacy-whitespace-id',
  title: _first.name,
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: '  ${_first.origin}  ',
  sourceName: _first.originName,
  bookUrl: ' ${_first.bookUrl} ',
);

const _sameAuthorSecond = SearchBook(
  name: '雾港来信',
  author: '林舟',
  bookUrl: 'https://two.example/novel/23',
  origin: 'https://two.example',
  originName: '白鹭书屋',
);

Finder _button<T extends Widget>(String text) => find.widgetWithText(T, text);

/// 封面占位 [BookCover] 大尺寸时也会渲染书名，这里只匹配头部正文里的书名。
Finder _title(String text) => find.byElementPredicate(
  (element) =>
      element.widget is Text &&
      (element.widget as Text).data == text &&
      element.findAncestorWidgetOfExactType<BookCover>() == null,
);

Future<void> _tapText(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  Future<void> pumpDetail(
    WidgetTester tester,
    ReaderController controller, {
    BookshelfBook? shelfBook,
    SearchBook? entry,
    List<SearchBook> candidates = const [],
    DetailOpenBookCallback? onOpen,
    SourceImportService? importService,
    bool openSourcePicker = false,
    bool fromSearch = false,
    VoidCallback? onBack,
    Size size = const Size(390, 844),
    double textScale = 1,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    addTearDown(controller.dispose);
    await controller.load();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: BookDetailPage(
          controller: controller,
          onOpenBook: onOpen ?? (_, {chapterIndex, chapter}) {},
          searchBook: shelfBook == null ? (entry ?? _first) : null,
          shelfBook: shelfBook,
          candidates: candidates,
          importService: importService,
          openSourcePicker: openSourcePicker,
          fromSearch: fromSearch,
          onBack: onBack,
          backLabel: '返回搜书结果',
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('静态书目头部、状态和空字段、分类简介及返回按钮语义', (tester) async {
    final semantics = tester.ensureSemantics();
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(
      storage,
      info: (_) async => const BookInfo(
        name: '雾港来信完整版',
        author: '',
        bookUrl: 'https://one.example/book/1',
        kind: '悬疑',
        status: '连载中',
        wordCount: '3 万字',
        intro: '潮水退去后，港口收到了一封信。',
      ),
    );
    var wentBack = false;
    await pumpDetail(
      tester,
      _DetailController(storage, repository),
      onBack: () => wentBack = true,
      size: const Size(320, 844),
    );

    final header = tester.widget<BookResultRow>(find.byType(BookResultRow));
    expect(header.layout, BookResultLayout.detail);
    expect(header.onOpen, isNull);
    expect(_title('雾港来信完整版'), findsOneWidget);
    expect(find.bySemanticsLabel('作者'), findsOneWidget);
    expect(find.bySemanticsLabel('状态，连载中'), findsOneWidget);
    expect(find.bySemanticsLabel('来源，松窗书房'), findsOneWidget);
    expect(find.text('最新'), findsOneWidget);
    expect(find.text('未分组'), findsOneWidget);
    expect(find.text('3 章'), findsOneWidget);
    expect(find.text(_chapters[1].title), findsNothing);
    expect(
      tester.getSize(_button<FilledButton>('阅读')).height,
      greaterThanOrEqualTo(44),
    );
    final back = find.byTooltip('返回搜书结果');
    expect(tester.getSize(back).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(back).height, greaterThanOrEqualTo(44));

    final overview = find.byType(SelectableText);
    await tester.scrollUntilVisible(
      overview,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.widget<SelectableText>(overview).data, '潮水退去后，港口收到了一封信。');
    expect(find.bySemanticsLabel('分类，悬疑'), findsOneWidget);
    expect(find.text('3 万字'), findsOneWidget);
    await tester.tap(back);
    expect(wentBack, isTrue);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('书籍信息与目录分别加载、失败重试和空目录', (tester) async {
    final storage = InMemoryReaderStorage();
    final pendingInfo = Completer<BookInfo?>();
    final pendingDirectory = Completer<List<ChapterInfo>>();
    var infoCalls = 0;
    var directoryCalls = 0;
    final repository = _DetailContent(
      storage,
      info: (_) => infoCalls++ == 0 ? pendingInfo.future : Future.value(),
      directory: (_) =>
          directoryCalls++ == 0 ? pendingDirectory.future : Future.value([]),
    );
    await pumpDetail(
      tester,
      _DetailController(storage, repository),
      size: const Size(760, 960),
    );
    expect(find.text('正在加载书籍信息…'), findsOneWidget);
    expect(find.text('正在加载目录…'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(_button<FilledButton>('阅读')).onPressed,
      isNull,
    );

    pendingInfo.completeError(const ReaderLoadException('书籍信息请求超时'));
    pendingDirectory.completeError(const ReaderLoadException('目录请求超时'));
    await tester.pumpAndSettle();
    expect(find.text('书籍信息加载失败'), findsOneWidget);
    expect(find.text('目录加载失败'), findsOneWidget);

    Finder retryIn(String message) => find.descendant(
      of: find.byWidgetPredicate(
        (widget) => widget is RegionStatus && widget.message == message,
      ),
      matching: find.text('重试'),
    );
    await tester.tap(retryIn('书籍信息加载失败'));
    await tester.pumpAndSettle();
    expect(find.text('书籍信息加载失败'), findsNothing);
    expect(find.text('目录请求超时'), findsOneWidget);
    final directoryRetry = retryIn('目录加载失败');
    await tester.ensureVisible(directoryRetry);
    await tester.tap(directoryRetry);
    await tester.pumpAndSettle();
    expect(find.text('暂无可读章节'), findsOneWidget);
    expect(find.text('0 章'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(_button<FilledButton>('阅读')).onPressed,
      isNull,
    );
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      '暂无简介',
    );
    expect(infoCalls, 2);
    expect(directoryCalls, 2);
  });

  testWidgets('下拉刷新先清掉该书缓存，再重拉详情与目录', (tester) async {
    final storage = InMemoryReaderStorage();
    final bookId = BookshelfBook.networkId(
      _firstAuthor.origin,
      _firstAuthor.bookUrl,
    );
    var infoCalls = 0;
    var directoryCalls = 0;
    final repository = _DetailContent(
      storage,
      info: (_) async {
        infoCalls++;
        return BookInfo(
          name: _first.name,
          author: '林舟',
          bookUrl: _first.bookUrl,
          status: infoCalls == 1 ? '连载中' : '已完结',
          intro: infoCalls == 1 ? '首版简介。' : '刷新后的简介。',
        );
      },
      directory: (_) async {
        directoryCalls++;
        return directoryCalls == 1
            ? _chapters
            : const [
                ..._chapters,
                ChapterInfo(title: '第四章 归港', url: 'chapter/4'),
              ];
      },
    );
    // 旧目录缓存：刷新后必须被清掉，不能继续留在本地。
    await storage.writeString(
      ReaderContentRepository.tocKey(bookId),
      '{"version":1,"chapters":[{"title":"旧缓存章","url":"old/1"}]}',
    );
    await pumpDetail(
      tester,
      _DetailController(storage, repository),
      entry: _firstAuthor,
    );
    expect(repository.events, ['info', 'directory']);
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      '首版简介。',
    );
    expect(find.text('3 章'), findsOneWidget);
    expect(find.text('连载中'), findsWidgets);

    final list = find.byType(ListView).first;
    expect(
      tester.widget<ListView>(list).physics,
      isA<AlwaysScrollableScrollPhysics>(),
    );
    await tester.fling(list, const Offset(0, 320), 1000);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(repository.clearedBooks, [bookId]);
    expect(repository.events, [
      'info',
      'directory',
      'clear',
      'info',
      'directory',
    ]);
    expect(
      await storage.readString(ReaderContentRepository.tocKey(bookId)),
      isNull,
    );
    expect(infoCalls, 2);
    expect(directoryCalls, 2);
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      '刷新后的简介。',
    );
    expect(find.text('4 章'), findsOneWidget);
    expect(find.text('已完结'), findsWidgets);
    expect(find.text('连载中'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从第二章试读，放弃与改源后入架分别保留预期状态', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    await controller.load();
    final previous = _saved(
      const SearchBook(
        name: '旧日手记',
        author: '',
        bookUrl: 'https://one.example/book/old',
        origin: 'https://one.example',
        originName: '松窗书房',
      ),
    );
    await controller.addBook(previous);
    final beforeTrial = storage.snapshot;
    final opened = <(BookshelfBook, int?, ChapterInfo?)>[];
    await pumpDetail(
      tester,
      controller,
      candidates: [_first, _second],
      onOpen: (book, {chapterIndex, chapter}) =>
          opened.add((book, chapterIndex, chapter)),
    );
    await _tapText(tester, '查看目录');
    final chapterButton = _button<TextButton>(_chapters[1].title);
    expect(tester.getSize(chapterButton).height, greaterThanOrEqualTo(44));
    await _tapText(tester, _chapters[1].title);
    final trialId = opened.single.$1.id;
    expect(opened.single.$2, 1);
    expect(opened.single.$3, same(_chapters[1]));
    expect(controller.trialSession!.progress.percent, 33);
    expect(controller.continueReadingBook!.id, previous.id);
    expect(controller.books, [previous]);
    await controller.toggleBookmark(trialId, 1);
    controller.discardTrial();
    await tester.pumpAndSettle();
    expect(controller.trialSession, isNull);
    expect(controller.bookmarksFor(trialId), isEmpty);
    expect(storage.snapshot, beforeTrial);

    await _tapText(tester, _chapters[1].title);
    await controller.toggleBookmark(trialId, 1);
    await tester.pumpAndSettle();
    await _tapText(tester, '换源');
    expect(find.byType(BottomSheet), findsOneWidget);
    final option = find.byKey(ValueKey(('detail-source', _second.origin)));
    expect(tester.getSize(option).height, greaterThanOrEqualTo(44));
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(find.text('已换到白鹭书屋，阅读进度已保留。'), findsOneWidget);
    expect(controller.trialSession!.book.sourceUrl, _second.origin);
    expect(controller.trialSession!.progress.chapterIndex, 1);
    expect(controller.bookmarksFor(trialId), [1]);
    expect(repository.directories.last.sourceUrl, _second.origin);
    expect(repository.directories.last.id, trialId);
    expect(controller.books, [previous]);

    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    expect(find.text(_second.originName), findsOneWidget);
    expect(find.text('继续阅读'), findsOneWidget);
    expect(find.text('继续试读'), findsNothing);
    await _tapText(tester, '放入书架');
    expect(controller.trialSession, isNull);
    expect(controller.books, hasLength(2));
    final saved = controller.findBook(trialId)!;
    expect(saved.sourceUrl, _second.origin);
    expect(controller.progressFor(saved)!.chapterIndex, 1);
    expect(controller.bookmarksFor(trialId), [1]);
    expect(find.text('放入书架'), findsNothing);
    await _tapText(tester, '继续阅读');
    expect(opened.last, (saved, null, null));

    final reloaded = ReaderController(storage: storage);
    addTearDown(reloaded.dispose);
    await reloaded.load();
    expect(reloaded.findBook(trialId)!.sourceUrl, _second.origin);
    expect(reloaded.progressForId(trialId)!.chapterIndex, 1);
    expect(reloaded.bookmarksFor(trialId), [1]);
  });

  testWidgets('书架入口直接换源，保留旧 id、偏移、书签和单本条目', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    await controller.load();
    final saved = _saved(_first, id: 'legacy-shelf-id');
    await controller.addBook(saved);
    await controller.saveProgress(
      ReadingProgress(
        bookId: saved.id,
        chapterIndex: 1,
        charOffset: 43,
        chapterCount: 3,
        chapterLength: 100,
        updatedAt: DateTime(2025),
      ),
      immediate: true,
    );
    await controller.toggleBookmark(saved.id, 1);
    await pumpDetail(
      tester,
      controller,
      shelfBook: saved,
      candidates: [_second],
      openSourcePicker: true,
      size: const Size(1280, 800),
    );

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('当前来源'), findsOneWidget);
    await _tapText(tester, _second.originName);
    final switched = controller.books.single;
    expect(switched.id, saved.id);
    expect(switched.sourceUrl, _second.origin);
    expect(switched.bookUrl, _second.bookUrl);
    expect(controller.progressFor(switched)!.chapterIndex, 1);
    expect(controller.progressFor(switched)!.charOffset, 43);
    expect(controller.bookmarksFor(switched.id), [1]);
    expect(find.text('继续阅读'), findsOneWidget);
    expect(find.text('已换到白鹭书屋，阅读进度已保留。'), findsOneWidget);
    expect(_button<OutlinedButton>('已在书架'), findsOneWidget);
    expect(find.text('放入书架'), findsNothing);
  });

  testWidgets('目标来源已在架时提示冲突，保留当前详情和目录', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    await controller.load();
    final first = _saved(_first);
    final second = _saved(_second);
    await controller.addBook(first);
    await controller.addBook(second);
    await pumpDetail(
      tester,
      controller,
      shelfBook: first,
      candidates: [_second],
    );

    await _tapText(tester, '换源');
    await _tapText(tester, _second.originName);
    expect(find.text('书架上已有这个来源的书籍。'), findsOneWidget);
    expect(find.textContaining('已换到'), findsNothing);
    expect(find.text(_first.originName), findsOneWidget);
    expect(controller.books, [first, second]);
    expect(repository.directories.single.sourceUrl, _first.origin);
  });

  testWidgets('旧书架来源含首尾空白时换源面板识别当前来源且不重复', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    await controller.load();
    final legacy = _legacyWhitespace();
    await controller.addBook(legacy);
    await pumpDetail(
      tester,
      controller,
      shelfBook: legacy,
      candidates: [_first, _second],
      size: const Size(1280, 800),
    );

    await _tapText(tester, '换源');
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    expect(
      find.descendant(of: dialog, matching: find.text('当前来源')),
      findsOneWidget,
    );
    final currentName = find.descendant(
      of: dialog,
      matching: find.text(_first.originName),
    );
    final alternativeName = find.descendant(
      of: dialog,
      matching: find.text(_second.originName),
    );
    expect(currentName, findsOneWidget);
    expect(alternativeName, findsOneWidget);
    final current = find.ancestor(
      of: currentName,
      matching: find.byType(ListTile),
    );
    expect(tester.widget<ListTile>(current).enabled, isFalse);
    final alternative = find.ancestor(
      of: alternativeName,
      matching: find.byType(ListTile),
    );
    expect(tester.widget<ListTile>(alternative).enabled, isTrue);

    await _tapText(tester, _second.originName);
    final switched = controller.books.single;
    expect(switched.id, legacy.id);
    expect(switched.sourceUrl, _second.origin);
    expect(repository.directories.last.sourceUrl, _second.origin);
  });

  testWidgets('旧书架来源含首尾空白时复用候选条目且仅同源候选时禁用换源', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    await controller.load();
    final legacy = _legacyWhitespace();
    await controller.addBook(legacy);
    const candidate = SearchBook(
      name: '雾港来信',
      author: '',
      bookUrl: 'https://one.example/book/1',
      origin: 'https://one.example',
      originName: '松窗书房',
      lastChapter: '第 12 章 风灯',
    );
    await pumpDetail(
      tester,
      controller,
      shelfBook: legacy,
      candidates: const [candidate],
      size: const Size(1280, 800),
    );

    expect(find.text('第 12 章 风灯'), findsOneWidget);
    expect(
      tester.widget<TextButton>(_button<TextButton>('换源')).onPressed,
      isNull,
    );
  });

  testWidgets('换源自动查找其它来源：旧来源含空白时不重复查当前源，选中后切换', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    await controller.load();
    final legacy = _legacyWhitespace();
    await controller.addBook(legacy);
    final service = _SourceSearchService(
      createDefaultAppServices(
        initialSources: const [_firstSource, _secondSource],
      ),
      (source, keyword) async => source.bookSourceUrl == _second.origin
          ? const [_sameAuthorSecond]
          : [],
    );
    await pumpDetail(
      tester,
      controller,
      shelfBook: legacy,
      importService: service,
      size: const Size(1280, 800),
    );

    await _tapText(tester, '换源');
    expect(service.requests, [(_second.origin, _first.name)]);
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    expect(
      find.descendant(of: dialog, matching: find.text('当前来源')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text(_first.originName)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text(_second.originName)),
      findsOneWidget,
    );

    await _tapText(tester, _second.originName);
    final switched = controller.books.single;
    expect(switched.id, legacy.id);
    expect(switched.sourceUrl, _second.origin);
    expect(switched.bookUrl, _second.bookUrl);
    expect(find.text('当前来源'), findsNothing);
    // 在架但无阅读进度记录时只报新源名，不虚报进度保留。
    expect(find.text('已换到白鹭书屋。'), findsOneWidget);
    expect(find.textContaining('进度已保留'), findsNothing);
  });

  testWidgets('换源自动查找失败提示并可重试，无结果后不再重复查找', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    await controller.load();
    final saved = _saved(_first);
    await controller.addBook(saved);
    var calls = 0;
    final service = _SourceSearchService(
      createDefaultAppServices(
        initialSources: [
          _firstSource,
          _secondSource,
          _thirdSource.copyWith(
            searchUrl: '/search?q={{java.privateSearch()}}',
          ),
        ],
      ),
      (source, keyword) async {
        calls++;
        if (calls == 1) {
          throw const ParserException(
            kind: ParserErrorKind.invalidFormat,
            phase: 'search',
            message: 'cookie=private',
            url: 'https://hidden.example/response',
          );
        }
        return const [];
      },
    );
    await pumpDetail(
      tester,
      controller,
      shelfBook: saved,
      importService: service,
      size: const Size(1280, 800),
    );

    await _tapText(tester, '换源');
    expect(find.text('换源查找失败，请重试。'), findsOneWidget);
    expect(find.textContaining('已换到'), findsNothing);
    expect(service.requests, [(_second.origin, _first.name)]);
    expect(find.byType(AlertDialog), findsNothing);
    await _tapText(tester, '查看明细');
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(
        of: dialog,
        matching: find.text(_secondSource.bookSourceName),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: dialog,
        matching: find.text(_thirdSource.bookSourceName),
      ),
      findsOneWidget,
    );
    expect(find.text('搜索页面格式无法解析。'), findsOneWidget);
    expect(find.textContaining('不支持'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    expect(find.textContaining('hidden.example'), findsNothing);
    await _tapText(tester, '关闭');

    await _tapText(tester, '换源');
    expect(find.text('暂未找到其他可用书源。'), findsOneWidget);
    expect(find.textContaining('搜索页面格式无法解析'), findsNothing);
    expect(find.textContaining('不支持'), findsOneWidget);
    expect(service.requests, [
      (_second.origin, _first.name),
      (_second.origin, _first.name),
    ]);
    expect(
      tester.widget<TextButton>(_button<TextButton>('换源')).onPressed,
      isNull,
    );
  });

  testWidgets('搜索进入详情显示本次去重来处数，非搜索入口不显示', (tester) async {
    final storage = InMemoryReaderStorage();
    final controller = _DetailController(storage, _DetailContent(storage));
    await pumpDetail(
      tester,
      controller,
      candidates: const [_first, _first, _second],
      fromSearch: true,
      size: const Size(390, 844),
    );
    final note = find.text('本次找到 2 个来处。');
    await tester.scrollUntilVisible(
      note,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(note, findsOneWidget);
  });

  testWidgets('非搜索入口不显示本次来处数', (tester) async {
    final storage = InMemoryReaderStorage();
    final controller = _DetailController(storage, _DetailContent(storage));
    await pumpDetail(
      tester,
      controller,
      candidates: const [_first, _second],
      size: const Size(390, 844),
    );
    expect(find.textContaining('个来处'), findsNothing);
  });

  testWidgets('搜索进入后自动补充候选不计入来处数，换源成功提示新源名', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    await controller.load();
    final service = _SourceSearchService(
      createDefaultAppServices(
        initialSources: const [_firstSource, _secondSource, _thirdSource],
      ),
      (source, keyword) async => switch (source.bookSourceUrl) {
        'https://two.example' => const [_secondAuthor],
        'https://three.example' => const [_thirdAuthor],
        _ => const <SearchBook>[],
      },
    );
    await pumpDetail(
      tester,
      controller,
      entry: _firstAuthor,
      candidates: const [_firstAuthor, _firstAuthor],
      importService: service,
      fromSearch: true,
      size: const Size(390, 844),
    );

    final note = find.text('本次找到 1 个来处。');
    await tester.scrollUntilVisible(
      note,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(note, findsOneWidget);

    await _tapText(tester, '换源');
    expect(
      service.requests,
      unorderedEquals([
        (_secondAuthor.origin, _firstAuthor.name),
        (_thirdAuthor.origin, _firstAuthor.name),
      ]),
    );
    // 查找已结束、选择面板打开时不再显示查找中反馈，已加载来源名保留。
    expect(find.text('查找书源中…'), findsNothing);
    expect(find.text('换源'), findsOneWidget);
    expect(find.text('白鹭书屋'), findsOneWidget);
    expect(find.text('青灯书阁'), findsOneWidget);
    expect(find.text('当前来源'), findsOneWidget);

    await _tapText(tester, _secondAuthor.originName);
    expect(find.text('已换到白鹭书屋。'), findsOneWidget);
    expect(find.textContaining('进度已保留'), findsNothing);
    expect(controller.books, isEmpty);
    expect(controller.trialSession, isNull);
    expect(repository.directories.last.sourceUrl, _secondAuthor.origin);
    // 补充候选加入来源列表，但来处数仍是本次搜索去重结果。
    final kept = find.text('本次找到 1 个来处。');
    if (kept.hitTestable().evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        kept,
        200,
        scrollable: find.byType(Scrollable).first,
      );
    }
    expect(kept, findsOneWidget);
  });

  testWidgets('在架时主入口显示已在书架且不可重复加入，移除入口仍可用', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    await controller.load();
    final saved = _saved(_firstAuthor);
    await controller.addBook(saved);
    await pumpDetail(
      tester,
      controller,
      shelfBook: saved,
      candidates: const [_secondAuthor],
      size: const Size(320, 640),
    );

    final added = _button<OutlinedButton>('已在书架');
    expect(added, findsOneWidget);
    expect(tester.widget<OutlinedButton>(added).onPressed, isNull);
    expect(find.text('放入书架'), findsNothing);
    final remove = _button<OutlinedButton>('移出书架');
    expect(remove, findsOneWidget);
    expect(tester.getSize(remove).height, greaterThanOrEqualTo(44));
    expect(
      tester.getSize(_button<FilledButton>('开始阅读')).height,
      greaterThanOrEqualTo(44),
    );
    await tester.tap(added, warnIfMissed: false);
    await tester.pump();
    expect(controller.books, hasLength(1));

    await _tapText(tester, '移出书架');
    expect(find.text('移除《雾港来信》？'), findsOneWidget);
    await _tapText(tester, '移除');
    expect(controller.books, isEmpty);
    expect(find.text('放入书架'), findsOneWidget);
    expect(_button<OutlinedButton>('已在书架'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏大字下在架书换源，成功反馈保留进度且不溢出', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    await controller.load();
    final saved = _saved(_firstAuthor);
    await controller.addBook(saved);
    await controller.saveProgress(
      ReadingProgress(
        bookId: saved.id,
        chapterIndex: 1,
        charOffset: 43,
        chapterCount: 3,
        chapterLength: 100,
        updatedAt: DateTime(2025),
      ),
      immediate: true,
    );
    await pumpDetail(
      tester,
      controller,
      shelfBook: saved,
      candidates: const [_secondAuthor],
      size: const Size(320, 640),
      textScale: 1.6,
    );
    expect(_button<OutlinedButton>('已在书架'), findsOneWidget);
    expect(
      tester.getSize(_button<OutlinedButton>('已在书架')).height,
      greaterThanOrEqualTo(44),
    );

    await _tapText(tester, '换源');
    expect(find.text('当前来源'), findsOneWidget);
    await _tapText(tester, _secondAuthor.originName);
    expect(find.text('已换到白鹭书屋，阅读进度已保留。'), findsOneWidget);
    expect(_button<OutlinedButton>('已在书架'), findsOneWidget);
    expect(find.text('移出书架'), findsOneWidget);
    expect(controller.books.single.sourceUrl, _secondAuthor.origin);
    expect(tester.takeException(), isNull);
  });

  testWidgets('目录行整行可点、高不低于 49，右侧点击打开对应章节', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    final opened = <(ChapterInfo?, int?)>[];
    await pumpDetail(
      tester,
      controller,
      onOpen: (book, {chapterIndex, chapter}) =>
          opened.add((chapter, chapterIndex)),
      size: const Size(390, 844),
    );

    await _tapText(tester, '查看目录');
    expect(find.byKey(const ValueKey(('chapter/2', 1))), findsOneWidget);
    final row = _button<TextButton>(_chapters[1].title);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    final size = tester.getSize(row);
    // 390 宽减去页面左右各 20 的内边距后整行铺满。
    expect(size.width, closeTo(350, 1));
    expect(size.height, greaterThanOrEqualTo(49));
    final style = tester.widget<TextButton>(row).style!;
    expect(style.alignment!.resolve(TextDirection.ltr), Alignment.centerLeft);

    final rect = tester.getRect(row);
    await tester.tapAt(Offset(rect.right - 4, rect.center.dy));
    await tester.pumpAndSettle();
    expect(opened, hasLength(1));
    expect(opened.single.$2, 1);
    expect(opened.single.$1, same(_chapters[1]));
  });

  testWidgets('目录行随大字增高且右侧仍可点', (tester) async {
    const longChapters = [
      ChapterInfo(title: '第一章 灯塔', url: 'chapter/1'),
      ChapterInfo(title: '第二章 退潮刻痕与旧港来信里漫长的回声', url: 'chapter/2'),
      ChapterInfo(title: '第三章 雨灯', url: 'chapter/3'),
    ];
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(
      storage,
      directory: (_) async => longChapters,
    );
    final controller = _DetailController(storage, repository);
    final opened = <(ChapterInfo?, int?)>[];
    await pumpDetail(
      tester,
      controller,
      onOpen: (book, {chapterIndex, chapter}) =>
          opened.add((chapter, chapterIndex)),
      size: const Size(320, 844),
      textScale: 1.6,
    );

    await _tapText(tester, '查看目录');
    final row = _button<TextButton>(longChapters[1].title);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    final size = tester.getSize(row);
    // 320 宽小于 360，页面左右内边距 16，整行铺满。
    expect(size.width, closeTo(288, 1));
    expect(size.height, greaterThan(49));

    final rect = tester.getRect(row);
    await tester.tapAt(Offset(rect.right - 4, rect.center.dy));
    await tester.pumpAndSettle();
    expect(opened, hasLength(1));
    expect(opened.single.$2, 1);
    expect(opened.single.$1, same(longChapters[1]));
    expect(tester.takeException(), isNull);
  });

  testWidgets('未入架入口显示阅读，点击行为仍是内存试读', (tester) async {
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(storage);
    final controller = _DetailController(storage, repository);
    final opened = <(BookshelfBook, int?, ChapterInfo?)>[];
    await pumpDetail(
      tester,
      controller,
      entry: _firstAuthor,
      onOpen: (book, {chapterIndex, chapter}) =>
          opened.add((book, chapterIndex, chapter)),
      size: const Size(320, 640),
      textScale: 1.6,
    );
    final beforeTrial = storage.snapshot;

    expect(find.text('试读'), findsNothing);
    expect(find.text('继续试读'), findsNothing);
    final read = _button<FilledButton>('阅读');
    expect(read, findsOneWidget);
    expect(tester.getSize(read).height, greaterThanOrEqualTo(44));

    await tester.tap(read);
    await tester.pumpAndSettle();
    expect(opened, hasLength(1));
    expect(opened.single.$2, isNull);
    expect(opened.single.$3, isNull);
    final trial = controller.trialSession!;
    expect(trial.book.id, opened.single.$1.id);
    expect(trial.progress.chapterCount, _chapters.length);
    expect(controller.books, isEmpty);
    expect(storage.snapshot, beforeTrial);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未入架入口按进度已开始且未完成显示继续阅读，已读完显示阅读', (tester) async {
    final readingStorage = InMemoryReaderStorage();
    final readingController = _DetailController(
      readingStorage,
      _DetailContent(readingStorage),
    );
    final readingBook = _saved(_firstAuthor);
    expect(
      readingController.startTrial(
        readingBook,
        chapterIndex: 1,
        chapterCount: 3,
      ),
      isNotNull,
    );
    expect(readingController.progressForId(readingBook.id)!.hasStarted, isTrue);
    expect(
      readingController.progressForId(readingBook.id)!.isFinished,
      isFalse,
    );
    await pumpDetail(
      tester,
      readingController,
      entry: _firstAuthor,
      size: const Size(320, 640),
    );
    expect(_button<FilledButton>('继续阅读'), findsOneWidget);
    expect(find.text('阅读'), findsNothing);
    expect(find.text('试读'), findsNothing);
    expect(readingController.books, isEmpty);

    final finishedStorage = InMemoryReaderStorage();
    final finishedController = _DetailController(
      finishedStorage,
      _DetailContent(finishedStorage),
    );
    final finishedBook = _saved(_firstAuthor);
    expect(
      finishedController.startTrial(
        finishedBook,
        chapterIndex: 2,
        charOffset: 100,
        chapterLength: 100,
        chapterCount: 3,
      ),
      isNotNull,
    );
    expect(
      finishedController.progressForId(finishedBook.id)!.isFinished,
      isTrue,
    );
    await pumpDetail(
      tester,
      finishedController,
      entry: _firstAuthor,
      size: const Size(320, 640),
    );
    expect(_button<FilledButton>('阅读'), findsOneWidget);
    expect(find.text('继续阅读'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情头部状态标签与信息区状态行并存，320 大字体可达', (tester) async {
    final semantics = tester.ensureSemantics();
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(
      storage,
      info: (_) async => const BookInfo(
        name: '雾港来信',
        author: '林舟',
        bookUrl: 'https://one.example/book/1',
        kind: '悬疑',
        status: '连载中',
      ),
    );
    final controller = _DetailController(storage, repository);
    await pumpDetail(
      tester,
      controller,
      entry: _firstAuthor,
      size: const Size(320, 640),
      textScale: 1.6,
    );

    final headerFinder = find.byType(BookResultRow);
    final header = tester.widget<BookResultRow>(headerFinder);
    expect(header.layout, BookResultLayout.detail);
    expect(header.statusLabel, '连载中');
    expect(
      find.descendant(of: headerFinder, matching: find.text('悬疑')),
      findsOneWidget,
    );
    final headerStatus = find.descendant(
      of: headerFinder,
      matching: find.text('连载中'),
    );
    expect(headerStatus, findsOneWidget);
    // 状态与真实类型标签并列在头部的同一标签行。
    final tagsWrap = find
        .ancestor(of: headerStatus, matching: find.byType(Wrap))
        .first;
    expect(
      find.descendant(of: tagsWrap, matching: find.text('悬疑')),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('状态，连载中'), findsOneWidget);

    final statusLabel = find.text('状态');
    await tester.scrollUntilVisible(
      statusLabel,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(statusLabel.hitTestable(), findsOneWidget);
    expect(find.bySemanticsLabel('状态，连载中'), findsOneWidget);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('详情缺状态时头部不造状态标签，信息区保留空状态行', (tester) async {
    final semantics = tester.ensureSemantics();
    final storage = InMemoryReaderStorage();
    final repository = _DetailContent(
      storage,
      info: (_) async => const BookInfo(
        name: '雾港来信',
        author: '林舟',
        bookUrl: 'https://one.example/book/1',
        kind: '悬疑',
      ),
    );
    final controller = _DetailController(storage, repository);
    await pumpDetail(
      tester,
      controller,
      entry: _firstAuthor,
      size: const Size(320, 640),
    );

    final headerFinder = find.byType(BookResultRow);
    final header = tester.widget<BookResultRow>(headerFinder);
    expect(header.statusLabel, '');
    expect(
      find.descendant(of: headerFinder, matching: find.text('悬疑')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: headerFinder, matching: find.textContaining('连载')),
      findsNothing,
    );

    final statusLabel = find.text('状态');
    await tester.scrollUntilVisible(
      statusLabel,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(statusLabel.hitTestable(), findsOneWidget);
    expect(find.bySemanticsLabel('状态'), findsOneWidget);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('离线回放作品拦截加入书架并提示，窄屏大字仍可阅读', (tester) async {
    final semantics = tester.ensureSemantics();
    final storage = InMemoryReaderStorage();
    final services = createDefaultAppServices(
      initialSources: [_replaySource()],
    );
    final repository = _DetailContent(storage, services: services);
    final controller = _DetailController(storage, repository);
    final opened = <(BookshelfBook, int?, ChapterInfo?)>[];
    await pumpDetail(
      tester,
      controller,
      entry: _replayEntry,
      onOpen: (book, {chapterIndex, chapter}) =>
          opened.add((book, chapterIndex, chapter)),
      size: const Size(320, 640),
      textScale: 1.6,
    );
    final beforeAdd = storage.snapshot;

    await _tapText(tester, '放入书架');
    final notice = '离线回放样本暂不支持加入书架，仍可阅读。';
    expect(find.text(notice), findsOneWidget);
    expect(find.bySemanticsLabel(notice), findsOneWidget);
    expect(find.text('加入书架失败，请重试。'), findsNothing);
    expect(find.text('已在书架'), findsNothing);
    expect(find.text('移出书架'), findsNothing);
    expect(_button<OutlinedButton>('放入书架'), findsOneWidget);
    expect(controller.books, isEmpty);
    expect(storage.snapshot, beforeAdd);
    expect(tester.takeException(), isNull);

    final read = _button<FilledButton>('阅读');
    await tester.ensureVisible(read);
    await tester.tap(read);
    await tester.pumpAndSettle();
    expect(opened, hasLength(1));
    expect(controller.trialSession, isNotNull);
    expect(controller.trialSession!.book.id, opened.single.$1.id);
    expect(controller.books, isEmpty);
    expect(storage.snapshot, beforeAdd);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('仅注释标记或回放路径不构成回放样本，仍可正常加入书架', (tester) async {
    final storage = InMemoryReaderStorage();
    final services = createDefaultAppServices(
      initialSources: [_replaySource(withSample: false)],
    );
    final controller = _DetailController(
      storage,
      _DetailContent(storage, services: services),
    );
    await pumpDetail(tester, controller, entry: _replayEntry);
    await _tapText(tester, '放入书架');
    expect(controller.books, hasLength(1));
    expect(controller.books.single.bookUrl, _replayBookUrl);
    expect(_button<OutlinedButton>('已在书架'), findsOneWidget);
    expect(find.text('离线回放样本暂不支持加入书架，仍可阅读。'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('回放书源下的普通路径作品不拦截加入书架', (tester) async {
    const normalEntry = SearchBook(
      name: '普通图',
      author: '林舟',
      bookUrl: 'https://comic.example/comic/1/',
      origin: _replayOrigin,
      originName: '本地回放图库',
    );
    final storage = InMemoryReaderStorage();
    final services = createDefaultAppServices(
      initialSources: [_replaySource()],
    );
    final controller = _DetailController(
      storage,
      _DetailContent(storage, services: services),
    );
    await pumpDetail(tester, controller, entry: normalEntry);
    await _tapText(tester, '放入书架');
    expect(controller.books, hasLength(1));
    expect(controller.books.single.bookUrl, 'https://comic.example/comic/1/');
    expect(_button<OutlinedButton>('已在书架'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
