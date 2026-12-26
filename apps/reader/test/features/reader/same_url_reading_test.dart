import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/book_source_repository.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/impl/in_memory_book_source_repository.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/rules.dart';
import 'package:legado_cross/core/parser/parser.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/book_cover.dart';
import 'package:legado_cross/features/reader/presentation/book_detail_page.dart';
import 'package:legado_cross/features/reader/presentation/book_search_page.dart';
import 'package:legado_cross/features/reader/presentation/category_book_list.dart';
import 'package:legado_cross/features/reader/presentation/discover_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/shelf_page.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/parser/parser_test_support.dart';

const _sharedUrl = 'https://shared.example';
const _bookUrl = '$_sharedUrl/book/1';
const _tocUrl = '$_sharedUrl/book/1/toc';
final _variantKey = BookSource.variantKey(_sharedUrl, '同址新源');

BookSource _source({
  required String name,
  String? sourceKey,
  required String prefix,
  required String explore,
}) => BookSource(
  bookSourceUrl: _sharedUrl,
  bookSourceName: name,
  sourceKey: sourceKey,
  exploreUrl: explore,
  ruleExplore: BookListRule(
    bookList: '$prefix.rows',
    name: '$prefix.name',
    author: '$prefix.author',
    bookUrl: '$prefix.url',
  ),
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(
    bookList: '$prefix.rows',
    name: '$prefix.name',
    author: '$prefix.author',
    bookUrl: '$prefix.url',
  ),
  ruleToc: TocRule(
    chapterList: '$prefix.toc',
    chapterName: '$prefix.chapterName',
    chapterUrl: '$prefix.chapterUrl',
  ),
  ruleContent: ContentRule(content: '$prefix.body'),
);

final _oldSource = _source(
  name: '旧源书房',
  prefix: 'old',
  explore: '[{"title":"旧分类","url":"/old"}]',
);
final _variantSource = _source(
  name: '同址新源',
  sourceKey: _variantKey,
  prefix: 'new',
  explore: '[{"title":"新分类","url":"/new"}]',
);

BookshelfBook _shelfBook(
  BookSource source, {
  String title = '同址之书',
  String author = '林舟',
  String? sourceName,
}) => BookshelfBook(
  id: BookshelfBook.networkId(source.sourceKey, _bookUrl),
  title: title,
  author: author,
  origin: BookOrigin.network,
  sourceUrl: source.sourceKey,
  sourceName: sourceName ?? source.bookSourceName,
  bookUrl: _bookUrl,
  tocUrl: _tocUrl,
);

class _RecordingSearchService extends SourceImportService {
  _RecordingSearchService(super.services, this.respond);

  final Future<List<SearchBook>> Function(BookSource, String) respond;
  final requests = <(String, String)>[];

  @override
  Future<List<SearchBook>> search(BookSource source, String keyword) {
    requests.add((source.sourceKey, keyword));
    return respond(source, keyword);
  }
}

Finder _title(String text) => find.byElementPredicate(
  (element) =>
      element.widget is Text &&
      (element.widget as Text).data == text &&
      element.findAncestorWidgetOfExactType<BookCover>() == null,
);

Finder _choice(String name) => find.widgetWithText(OutlinedButton, name);

Finder _sourceHeading(String name) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label.startsWith('$name，'),
);

Finder _action(String label) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label == label,
);

Future<void> _keyboardSearch(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField), query);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
}

void main() {
  testWidgets('同址异名搜书：单源范围按 sourceKey 精确过滤，不误选同址另一源', (tester) async {
    final service = _RecordingSearchService(
      createDefaultAppServices(
        initialSources: [_oldSource, _variantSource],
        innerHttpClient: FakeSourceHttpClient(const <String, Object>{}),
      ),
      (source, _) async => [
        SearchBook(
          name: '雾港',
          author: '林舟',
          bookUrl: _bookUrl,
          origin: source.sourceKey,
          originName: source.bookSourceName,
        ),
      ],
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: service.services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: BookSearchPage(
          controller: controller,
          importService: service,
          initialSourceUrl: _variantSource.sourceKey,
          onOpenDetail: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _keyboardSearch(tester, '雾港');
    await tester.pumpAndSettle();

    expect(service.requests, [(_variantSource.sourceKey, '雾港')]);
    expect(_variantSource.sourceKey, isNot(_oldSource.sourceKey));
    expect(find.text('1 部作品 · 1 个候选来源'), findsOneWidget);
    expect(_title('雾港'), findsOneWidget);
  });

  testWidgets('同址异名搜书：同书同址两规则归并后保留两个来源键，互不覆盖', (tester) async {
    final service = _RecordingSearchService(
      createDefaultAppServices(
        initialSources: [_oldSource, _variantSource],
        innerHttpClient: FakeSourceHttpClient(const <String, Object>{}),
      ),
      (source, _) async => [
        SearchBook(
          name: '雾港',
          author: '林舟',
          bookUrl: _bookUrl,
          origin: source.sourceKey,
          originName: source.bookSourceName,
        ),
      ],
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: service.services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    final groups = <SearchBookGroup>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: BookSearchPage(
          controller: controller,
          importService: service,
          onOpenDetail: groups.add,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _keyboardSearch(tester, '雾港');
    await tester.pumpAndSettle();

    expect(service.requests.map((request) => request.$1).toSet(), {
      _oldSource.sourceKey,
      _variantSource.sourceKey,
    });
    expect(find.text('1 部作品 · 2 个候选来源'), findsOneWidget);
    await tester.tap(_title('雾港'));
    await tester.pumpAndSettle();
    expect(groups, hasLength(1));
    expect(groups.single.entries.map((entry) => entry.origin).toSet(), {
      _oldSource.bookSourceUrl,
      _variantKey,
    });
    expect(groups.single.entries.map((entry) => entry.originName).toSet(), {
      '旧源书房',
      '同址新源',
    });
  });

  testWidgets('同址异名发现：按 sourceKey 独立展开与切换目录，请求仍用真实地址', (tester) async {
    final client = FakeSourceHttpClient(<String, Object>{
      '$_sharedUrl/old': 'old-page',
      '$_sharedUrl/new': 'new-page',
    });
    final engine = FakeRuleEngine(
      (request) => switch (request.rule) {
        'old.rows' || 'new.rows' => many(<String>['row']),
        'old.name' => one('旧源发现书'),
        'new.name' => one('新源发现书'),
        'old.author' || 'new.author' => one('林舟'),
        'old.url' => one('/book/old'),
        'new.url' => one('/book/new'),
        _ => const RuleResponse(),
      },
    );
    final opened = <(SearchBook, BookSource)>[];
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1050);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: Scaffold(
          body: DiscoverPage(
            repository: InMemoryBookSourceRepository(
              initialSources: [_oldSource, _variantSource],
            ),
            parser: SourceParser(ruleEngine: engine, httpClient: client),
            initialSourceUrl: _variantSource.sourceKey,
            onOpenBook: (book, source) => opened.add((book, source)),
            onSearchSource: (_) {},
            onManageSources: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('2 / 2 个发现书源'), findsOneWidget);
    expect(_sourceHeading('旧源书房'), findsOneWidget);
    expect(_sourceHeading('同址新源'), findsOneWidget);
    expect(_choice('新分类'), findsOneWidget);
    expect(_choice('旧分类'), findsNothing);

    await tester.tap(_choice('新分类'));
    await tester.pumpAndSettle();
    expect(find.byType(CategoryBookList), findsOneWidget);
    await tester.tap(_action('详情链接 · $_sharedUrl/book/new'));
    await tester.pumpAndSettle();
    expect(opened, hasLength(1));
    expect(opened.single.$2, same(_variantSource));
    expect(opened.single.$1.origin, _variantKey);
    expect(opened.single.$1.originName, '同址新源');
    expect(opened.single.$1.bookUrl, '$_sharedUrl/book/new');

    await tester.tap(_action('书源目录'));
    await tester.pumpAndSettle();
    await tester.tap(_sourceHeading('旧源书房'));
    await tester.pumpAndSettle();
    expect(_choice('旧分类'), findsOneWidget);
    expect(_choice('新分类'), findsOneWidget);

    await tester.tap(_choice('旧分类'));
    await tester.pumpAndSettle();
    await tester.tap(_action('详情链接 · $_sharedUrl/book/old'));
    await tester.pumpAndSettle();
    expect(opened, hasLength(2));
    expect(opened.last.$2, same(_oldSource));
    expect(opened.last.$1.origin, _sharedUrl);
    expect(opened.last.$1.originName, '旧源书房');
    expect(client.requests.map((request) => request.url).toList(), [
      '$_sharedUrl/new',
      '$_sharedUrl/old',
    ]);
  });

  testWidgets('同址异名书架：书源名称按 sourceKey 精确映射，旧名称不覆盖', (tester) async {
    final services = createDefaultAppServices(
      initialSources: [_oldSource, _variantSource],
      innerHttpClient: FakeSourceHttpClient(const <String, Object>{}),
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    await controller.addBook(_shelfBook(_oldSource, sourceName: '旧快照名'));
    await controller.addBook(_shelfBook(_variantSource, sourceName: '旧快照名'));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: ShelfPage(
          controller: controller,
          importService: SourceImportService(services),
          onOpenBook: (_, {restart = false}) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(_title('同址之书'), findsNWidgets(2));
    expect(find.text('旧源书房'), findsOneWidget);
    expect(find.text('同址新源'), findsOneWidget);
    expect(find.text('旧快照名'), findsNothing);
    expect(find.text(_variantKey), findsNothing);
  });

  testWidgets('同址异名详情换源：两个来源键都列出，切换保留来源键且不暴露内部键', (tester) async {
    final services = createDefaultAppServices(
      initialSources: [_oldSource, _variantSource],
      innerHttpClient: FakeSourceHttpClient(const <String, Object>{}),
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    final book = _shelfBook(_oldSource);
    await controller.addBook(book);
    final candidates = [
      SearchBook(
        name: '同址之书',
        author: '林舟',
        bookUrl: _bookUrl,
        origin: _oldSource.sourceKey,
        originName: _oldSource.bookSourceName,
      ),
      SearchBook(
        name: '同址之书',
        author: '林舟',
        bookUrl: _bookUrl,
        origin: _variantSource.sourceKey,
        originName: _variantSource.bookSourceName,
      ),
    ];
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: BookDetailPage(
          controller: controller,
          onOpenBook: (_, {chapterIndex, chapter}) {},
          shelfBook: book,
          candidates: candidates,
          importService: SourceImportService(services),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final switchButton = find.text('换源');
    await tester.ensureVisible(switchButton);
    await tester.tap(switchButton);
    await tester.pumpAndSettle();
    expect(find.text('选择书源'), findsOneWidget);
    expect(
      find.byKey(ValueKey(('detail-source', _oldSource.sourceKey))),
      findsOneWidget,
    );
    final variantTile = find.byKey(
      ValueKey(('detail-source', _variantSource.sourceKey)),
    );
    expect(variantTile, findsOneWidget);
    await tester.ensureVisible(variantTile);
    await tester.tap(variantTile);
    await tester.pumpAndSettle();

    expect(find.textContaining('已换到同址新源'), findsOneWidget);
    final updated = controller.findBook(book.id)!;
    expect(updated.sourceUrl, _variantKey);
    expect(updated.sourceName, '同址新源');
    expect(updated.bookUrl, _bookUrl);
    expect(find.text(_variantKey), findsNothing);
    expect(find.textContaining('legado-local-variant:'), findsNothing);
  });

  test('同址异名阅读取源：按 sourceKey 精确取源，请求仍走真实地址', () async {
    final client = FakeSourceHttpClient(<String, Object>{
      _tocUrl: 'toc-page',
      '$_sharedUrl/c/1': 'chapter-page',
    });
    final engine = FakeRuleEngine(
      (request) => switch (request.rule) {
        'old.toc' || 'new.toc' => many(<String>['ch']),
        'old.chapterName' => one('旧源第一章'),
        'new.chapterName' => one('新源第一章'),
        'old.chapterUrl' || 'new.chapterUrl' => one('/c/1'),
        'old.body' => one('旧源正文'),
        'new.body' => one('新源正文'),
        _ => const RuleResponse(),
      },
    );
    final services = createDefaultAppServices(
      initialSources: [_oldSource, _variantSource],
      innerHttpClient: client,
      ruleEngine: engine,
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    final oldBook = _shelfBook(_oldSource);
    final variantBook = _shelfBook(_variantSource);

    final variantChapter = await controller.content.loadChapter(variantBook, 0);
    expect(variantChapter.title, '新源第一章');
    expect(variantChapter.content, '新源正文');
    final oldChapter = await controller.content.loadChapter(oldBook, 0);
    expect(oldChapter.title, '旧源第一章');
    expect(oldChapter.content, '旧源正文');

    expect(client.requests.map((request) => request.url).toList(), [
      _tocUrl,
      '$_sharedUrl/c/1',
      _tocUrl,
      '$_sharedUrl/c/1',
    ]);
    expect(engine.requestsFor('new.body'), hasLength(1));
    expect(engine.requestsFor('old.body'), hasLength(1));
  });

  test('同址异名删源：移除主项后旧书不自动用同址另一条请求，B 仍可读', () async {
    final client = FakeSourceHttpClient(<String, Object>{
      _tocUrl: 'toc-page',
      '$_sharedUrl/c/1': 'chapter-page',
    });
    final engine = FakeRuleEngine(
      (request) => switch (request.rule) {
        'old.toc' || 'new.toc' => many(<String>['ch']),
        'old.chapterName' => one('旧源第一章'),
        'new.chapterName' => one('新源第一章'),
        'old.chapterUrl' || 'new.chapterUrl' => one('/c/1'),
        'old.body' => one('旧源正文'),
        'new.body' => one('新源正文'),
        _ => const RuleResponse(),
      },
    );
    final services = createDefaultAppServices(
      initialSources: [_oldSource, _variantSource],
      innerHttpClient: client,
      ruleEngine: engine,
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    final oldBook = _shelfBook(_oldSource);
    final variantBook = _shelfBook(_variantSource);
    await controller.addBook(oldBook);
    await controller.addBook(variantBook);

    final sources = services.repository as BookSourceKeyRepository;
    expect(await sources.deleteBySourceKey(_oldSource.sourceKey), isTrue);
    expect(await controller.content.findSource(_oldSource.sourceKey), isNull);
    expect(await controller.content.findSource(_variantKey), isNotNull);

    await expectLater(
      controller.content.loadChapter(oldBook, 0),
      throwsA(isA<ReaderLoadException>()),
    );
    expect(client.requests, isEmpty);
    expect(engine.requestsFor('old.body'), isEmpty);
    expect(engine.requestsFor('new.body'), isEmpty);

    final variantChapter = await controller.content.loadChapter(variantBook, 0);
    expect(variantChapter.title, '新源第一章');
    expect(variantChapter.content, '新源正文');
    expect(client.requests.map((request) => request.url).toList(), [
      _tocUrl,
      '$_sharedUrl/c/1',
    ]);
    expect(engine.requestsFor('old.body'), isEmpty);
    expect(engine.requestsFor('new.body'), hasLength(1));
  });

  testWidgets('删源且无名称：书架与详情仅在真实网址可辨认时展示网址，不露内部键', (tester) async {
    final services = createDefaultAppServices(
      initialSources: [_oldSource, _variantSource],
      innerHttpClient: FakeSourceHttpClient(const <String, Object>{}),
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    final sources = services.repository as BookSourceKeyRepository;
    expect(await sources.deleteBySourceKey(_oldSource.sourceKey), isTrue);
    expect(await sources.deleteBySourceKey(_variantKey), isTrue);
    final oldBook = _shelfBook(_oldSource, sourceName: '');
    final variantBook = _shelfBook(_variantSource, sourceName: '');
    await controller.addBook(oldBook);
    await controller.addBook(variantBook);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: ShelfPage(
          controller: controller,
          importService: SourceImportService(services),
          onOpenBook: (_, {restart = false}) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_title('同址之书'), findsNWidgets(2));
    expect(find.text('书源已缺失'), findsOneWidget);
    expect(find.text(_sharedUrl), findsOneWidget, reason: '旧数据真实网址应保留展示');
    expect(find.textContaining('legado-local-variant'), findsNothing);
    expect(find.text(_variantKey), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: BookDetailPage(
          controller: controller,
          onOpenBook: (_, {chapterIndex, chapter}) {},
          shelfBook: variantBook,
          candidates: const [],
          importService: SourceImportService(services),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('书源已缺失'), findsWidgets);
    expect(find.textContaining('legado-local-variant'), findsNothing);
    expect(find.text(_variantKey), findsNothing);
  });

  testWidgets('删源且无名称：阅读页更多菜单不展示内部键而显示缺源文案', (tester) async {
    final services = createDefaultAppServices(
      initialSources: [_oldSource, _variantSource],
      innerHttpClient: FakeSourceHttpClient(const <String, Object>{}),
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    final variantBook = _shelfBook(_variantSource, sourceName: '');
    await controller.addBook(variantBook);
    final sources = services.repository as BookSourceKeyRepository;
    expect(await sources.deleteBySourceKey(_variantKey), isTrue);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: ReaderPage(
          book: variantBook,
          controller: controller,
          readingKind: SourceReadingKind.image,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('legado-local-variant'), findsNothing);
    expect(find.text(_variantKey), findsNothing);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('来源：书源已缺失'), findsOneWidget);
    expect(find.textContaining('legado-local-variant'), findsNothing);
    expect(find.text(_variantKey), findsNothing);
  });

  test('来源兜底标签：真实网址可辨认优先网址，内部键缺源不展示内部键', () {
    expect(sourceFallbackLabel(null, _sharedUrl), _sharedUrl);
    expect(sourceFallbackLabel('', _sharedUrl), _sharedUrl);
    expect(
      sourceFallbackLabel('https://real.example', _variantKey),
      'https://real.example',
    );
    expect(sourceFallbackLabel(null, _variantKey), '书源已缺失');
    expect(
      sourceFallbackLabel(null, _variantKey),
      isNot(contains('legado-local')),
    );
    expect(sourceFallbackLabel(null, ''), '书源已缺失');
    expect(isInternalSourceKey(_variantKey), isTrue);
    expect(isInternalSourceKey(_sharedUrl), isFalse);
  });
}
