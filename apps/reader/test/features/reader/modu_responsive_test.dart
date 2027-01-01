import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/rules.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/parser/search_merger.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/demo_books.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/book_cover.dart';
import 'package:legado_cross/features/reader/presentation/book_detail_page.dart';
import 'package:legado_cross/features/reader/presentation/book_result_row.dart';
import 'package:legado_cross/features/reader/presentation/book_search_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/shelf_components.dart';
import 'package:legado_cross/features/reader/presentation/shelf_page.dart';
import 'package:material_ui/material_ui.dart';

/// 视觉规范 §4/§6：手机 <360 窄档、紧凑横屏 W>=600 && H<=560、常规触控目标 44px。
const _source = BookSource(
  bookSourceUrl: 'https://one.example',
  bookSourceName: '松窗书房',
  bookSourceGroup: '小说， 自选',
  searchUrl: '/search?q={{key}}',
  enabledExplore: false,
  ruleSearch: BookListRule(bookList: 'books'),
);
const _second = BookSource(
  bookSourceUrl: 'https://two.example',
  bookSourceName: '白鹭书屋',
  bookSourceGroup: '散文',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);

const _chapters = [
  ChapterInfo(title: '第一章 灯塔', url: 'chapter/1'),
  ChapterInfo(title: '第二章 退潮刻痕', url: 'chapter/2'),
  ChapterInfo(title: '第三章 雨灯', url: 'chapter/3'),
];
const _detailEntry = SearchBook(
  name: '雾港来信',
  author: '林舟',
  bookUrl: 'https://one.example/book/1',
  origin: 'https://one.example',
  originName: '松窗书房',
);

/// 手机典型安全区（上状态栏 24 / 下手势条 34）。
const _phoneSafeArea = EdgeInsets.only(top: 24, bottom: 34);

/// 取演示书某章首段前 10 个字，用于在阅读页正文中做部分匹配。
String _opening(DemoBook book, int chapterIndex) {
  final paragraph = book.chapters[chapterIndex].paragraphs.first;
  return paragraph.length > 10 ? paragraph.substring(0, 10) : paragraph;
}

BookshelfBook _shelfBook(BookSource source, String title, String author) {
  final url = '${source.bookSourceUrl}/book';
  return BookshelfBook(
    id: BookshelfBook.networkId(source.bookSourceUrl, url),
    title: title,
    author: author,
    origin: BookOrigin.network,
    sourceUrl: source.bookSourceUrl,
    sourceName: '旧书源名',
    bookUrl: url,
  );
}

SearchBook _entry(
  BookSource source, {
  String name = '雾港 来信',
  String author = '林舟',
}) {
  return SearchBook(
    name: name,
    author: author,
    bookUrl:
        '${source.bookSourceUrl}/books/${Uri.encodeComponent(name.trim())}',
    origin: source.bookSourceUrl,
    originName: source.bookSourceName,
  );
}

class _SearchService extends SourceImportService {
  _SearchService(super.services, this.respond);

  final Future<List<SearchBook>> Function(BookSource, String) respond;

  @override
  Future<List<SearchBook>> search(BookSource source, String keyword) =>
      respond(source, keyword);
}

class _DetailContent extends ReaderContentRepository {
  _DetailContent(ReaderStorage storage) : super(storage: storage);

  @override
  Future<BookInfo?> loadBookInfoFor(ContentBookRef ref) async => const BookInfo(
    name: '雾港来信',
    author: '林舟',
    bookUrl: 'https://one.example/book/1',
    kind: '悬疑',
    status: '连载中',
    wordCount: '3 万字',
    intro: '潮水退去后，港口收到了一封信。',
  );

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref, {String origin = 'user'}) async => _chapters;
}

class _DetailController extends ReaderController {
  _DetailController(ReaderStorage storage, this._repository)
    : super(storage: storage);

  final _DetailContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

/// 卡片正文与元信息中的文本：排除封面占位 [BookCover] 内也会渲染的书名与作者。
Finder _metaText(String text) => find.byElementPredicate(
  (element) =>
      element.widget is Text &&
      (element.widget as Text).data == text &&
      element.findAncestorWidgetOfExactType<BookCover>() == null,
);

Finder _title(String text) => _metaText(text);

/// 展开移动档悬浮抽屉：抽屉默认收起在屏外，点击顶栏菜单按钮展开后再点导航。
Future<void> _openDrawer(WidgetTester tester) async {
  final menu = find
      .byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.endsWith('-menu-button'),
      )
      .hitTestable();
  expect(menu, findsOneWidget, reason: '移动档收起时由顶栏菜单按钮呼出抽屉');
  await tester.tap(menu);
  await tester.pumpAndSettle();
}

/// 收起已展开的悬浮抽屉：走抽屉内固定的「收起」入口。
Future<void> _closeDrawer(WidgetTester tester) async {
  final collapse = find.text('收起').hitTestable();
  expect(collapse, findsOneWidget, reason: '抽屉内应提供固定收起按钮');
  await tester.tap(collapse);
  await tester.pumpAndSettle();
}

Future<void> _pump(
  WidgetTester tester,
  Widget page, {
  required Size size,
  double textScale = 1.0,
  EdgeInsets padding = EdgeInsets.zero,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            textScaler: TextScaler.linear(textScale),
            padding: padding,
            viewPadding: padding,
          ),
          child: child!,
        );
      },
      home: page,
    ),
  );
  await tester.pumpAndSettle();
}

/// 挂载真实 [ReaderApp]（壳层 + 书架 + 阅读页），用于同一 State 内验证跨断点行为。
Future<ReaderController> _pumpApp(
  WidgetTester tester, {
  required Size size,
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
  await tester.pumpWidget(
    ReaderApp(
      controller: controller,
      importService: SourceImportService(services),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

void main() {
  testWidgets('窄手机大字体与安全区下书架无布局错误且主要操作可触达', (tester) async {
    final services = createDefaultAppServices(
      initialSources: [_source, _second],
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    final book = _shelfBook(_source, '看潮', '江白');
    await controller.addBook(book);
    final actions = <String>[];
    await _pump(
      tester,
      ShelfPage(
        controller: controller,
        importService: SourceImportService(services),
        onOpenBook: (book, {restart = false}) => actions.add('read'),
        onOpenDiscover: () => actions.add('discover'),
        onOpenSearch: () => actions.add('search'),
        onOpenSources: () async => actions.add('sources'),
        onImportSources: (_) async => actions.add('import'),
      ),
      size: const Size(320, 640),
      textScale: 1.6,
      padding: _phoneSafeArea,
    );

    expect(tester.takeException(), isNull);

    // 大字体下顶栏搜书收敛为图标按钮，仍满足 44px 触控目标。
    final search = find.byTooltip('搜书');
    final add = find.byTooltip('添加书源');
    final searchButton = find.ancestor(
      of: search,
      matching: find.byType(IconButton),
    );
    final addButton = find.ancestor(of: add, matching: find.byType(IconButton));
    expect(searchButton.hitTestable(), findsOneWidget);
    expect(addButton.hitTestable(), findsOneWidget);
    expect(tester.getSize(searchButton).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(searchButton).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(addButton).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(addButton).height, greaterThanOrEqualTo(44));
    await tester.tap(searchButton);
    await tester.tap(addButton);
    expect(actions, ['search', 'import']);

    // 手机悬浮抽屉（宽 min(64vw,240)=204.8）默认收起在屏外，正文满宽零占位；
    // 展开后主要入口可见并触发回调。
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(ShelfSidebar), findsOneWidget);
    expect(
      tester.getSize(find.byType(ShelfSidebar)).width,
      closeTo(204.8, 0.01),
    );
    expect(
      tester.getTopLeft(find.byType(ShelfSidebar)).dx,
      closeTo(-204.8, 0.01),
    );
    final workspace = tester.getRect(
      find.byKey(const ValueKey('shelf-workspace')),
    );
    expect(workspace.left, 0);
    expect(workspace.width, 320, reason: '手机正文满宽零占位');
    expect(
      find.byKey(const ValueKey<String>('shelf-nav-discover')).hitTestable(),
      findsNothing,
      reason: '收起态导航入口在屏外，不拦截正文',
    );
    await _openDrawer(tester);
    final discover = find.byKey(const ValueKey<String>('shelf-nav-discover'));
    final sources = find.byKey(const ValueKey<String>('shelf-nav-sources'));
    await tester.ensureVisible(discover);
    await tester.pumpAndSettle();
    expect(discover.hitTestable(), findsOneWidget);
    await tester.tap(discover);
    await tester.pumpAndSettle();
    await _openDrawer(tester);
    await tester.ensureVisible(sources);
    await tester.pumpAndSettle();
    expect(sources.hitTestable(), findsOneWidget);
    await tester.tap(sources);
    await tester.pumpAndSettle();
    expect(actions, ['search', 'import', 'discover', 'sources']);

    // 书卡可滚动触达并打开阅读（只滚动内容列表，不滚动侧栏）。
    await tester.scrollUntilVisible(
      _title('看潮'),
      150,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    // 收起态无边缘把手；书名本身仍在视口内，
    // 点击卡片本体打开阅读。
    final titleRect = tester.getRect(_title('看潮'));
    expect(titleRect.top, greaterThanOrEqualTo(0));
    expect(titleRect.bottom, lessThanOrEqualTo(640));
    expect(find.byType(ShelfBookCard).first.hitTestable(), findsOneWidget);
    await tester.tap(find.byType(ShelfBookCard).first);
    expect(actions.last, 'read');
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄手机大字体与安全区下搜书提交、结果和详情链接可触达，跨断点保留查询', (tester) async {
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_source, _second]),
      (source, _) async => [_entry(source)],
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: service.services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    final opened = <SearchBookGroup>[];
    await _pump(
      tester,
      BookSearchPage(
        controller: controller,
        importService: service,
        onOpenDetail: opened.add,
        onOpenSources: () async {},
      ),
      size: const Size(320, 640),
      textScale: 1.6,
      padding: _phoneSafeArea,
    );

    expect(tester.takeException(), isNull);
    final submit = find.byKey(const ValueKey('book-search-submit'));
    expect(submit.hitTestable(), findsOneWidget);
    expect(tester.getSize(submit).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(submit).height, greaterThanOrEqualTo(44));

    await tester.enterText(find.byType(TextField), '雾港');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(BookResultRow), findsOneWidget);
    expect(find.text('1 部作品 · 2 个候选来源'), findsOneWidget);

    final link = find.text('详情链接 · ${_entry(_source).bookUrl}');
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    expect(link.hitTestable(), findsOneWidget);
    await tester.tap(link);
    expect(opened, hasLength(1));

    // 从窄手机大字体切到紧凑横屏短高：查询与结果保留且无布局错误。
    tester.view.physicalSize = const Size(644, 360);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '雾港',
    );
    expect(find.byType(BookResultRow), findsOneWidget);
  });

  testWidgets('窄手机大字体与安全区下详情底栏操作可见、目录可滚动触达', (tester) async {
    final storage = InMemoryReaderStorage();
    final controller = _DetailController(storage, _DetailContent(storage));
    addTearDown(controller.dispose);
    await controller.load();
    await _pump(
      tester,
      BookDetailPage(
        controller: controller,
        onOpenBook: (book, {chapterIndex, chapter}) {},
        searchBook: _detailEntry,
        onBack: () {},
        backLabel: '返回搜书结果',
      ),
      size: const Size(320, 640),
      textScale: 1.6,
      padding: _phoneSafeArea,
    );

    expect(tester.takeException(), isNull);
    final read = find.widgetWithText(FilledButton, '阅读');
    expect(read.hitTestable(), findsOneWidget);
    expect(tester.getSize(read).height, greaterThanOrEqualTo(44));
    final addToShelf = find.widgetWithText(OutlinedButton, '放入书架');
    expect(addToShelf.hitTestable(), findsOneWidget);
    expect(tester.getSize(addToShelf).height, greaterThanOrEqualTo(44));

    final toc = find.widgetWithText(TextButton, '查看目录');
    await tester.scrollUntilVisible(
      toc,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(toc);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final chapter = find.widgetWithText(TextButton, _chapters[1].title);
    await tester.scrollUntilVisible(
      chapter,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.getSize(chapter).height, greaterThanOrEqualTo(44));
    expect(tester.takeException(), isNull);
  });

  testWidgets('紧凑横屏短高下书架、搜书与详情页无布局错误且主要操作可见', (tester) async {
    const landscape = Size(644, 360);

    // 书架：平板档悬浮抽屉（宽 min(64vw,240)=240）收起在屏外，正文满宽 + 顶栏隐藏副标题。
    final services = createDefaultAppServices(
      initialSources: [_source, _second],
    );
    final shelf = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(shelf.dispose);
    await shelf.load();
    await shelf.addBook(_shelfBook(_source, '看潮', '江白'));
    final shelfActions = <String>[];
    await _pump(
      tester,
      ShelfPage(
        controller: shelf,
        importService: SourceImportService(services),
        onOpenBook: (book, {restart = false}) => shelfActions.add('read'),
        onOpenSearch: () => shelfActions.add('search'),
        onOpenSources: () async => shelfActions.add('sources'),
        onImportSources: (_) async {},
      ),
      size: landscape,
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(ShelfSidebar), findsOneWidget);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -240);
    final shelfWorkspace = tester.getRect(
      find.byKey(const ValueKey('shelf-workspace')),
    );
    expect(shelfWorkspace.left, 0);
    expect(shelfWorkspace.width, 644, reason: '平板正文满宽零占位');
    final shelfSearch = find.text('搜书');
    expect(shelfSearch.hitTestable(), findsOneWidget);
    await tester.tap(shelfSearch);
    expect(shelfActions, ['search']);
    await tester.scrollUntilVisible(
      _title('看潮'),
      120,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(_title('看潮').hitTestable(), findsOneWidget);
    await tester.tap(_title('看潮'));
    expect(shelfActions.last, 'read');

    // 搜书：短高下顶栏压缩，提交与结果仍可达。
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_source, _second]),
      (source, _) async => [_entry(source)],
    );
    final search = ReaderController(
      storage: InMemoryReaderStorage(),
      services: service.services,
    );
    addTearDown(search.dispose);
    await search.load();
    await _pump(
      tester,
      BookSearchPage(
        controller: search,
        importService: service,
        onOpenDetail: (_) {},
        onOpenSources: () async {},
      ),
      size: landscape,
    );
    expect(tester.takeException(), isNull);
    final submit = find.byKey(const ValueKey('book-search-submit'));
    expect(submit.hitTestable(), findsOneWidget);
    expect(tester.getSize(submit).height, greaterThanOrEqualTo(44));
    await tester.enterText(find.byType(TextField), '雾港');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(BookResultRow), findsOneWidget);

    // 详情：短高下底栏操作保持在视口内且不小于 44px。
    final storage = InMemoryReaderStorage();
    final detail = _DetailController(storage, _DetailContent(storage));
    addTearDown(detail.dispose);
    await detail.load();
    await _pump(
      tester,
      BookDetailPage(
        controller: detail,
        onOpenBook: (book, {chapterIndex, chapter}) {},
        searchBook: _detailEntry,
        onBack: () {},
        backLabel: '返回搜书结果',
      ),
      size: landscape,
    );
    expect(tester.takeException(), isNull);
    final read = find.widgetWithText(FilledButton, '阅读');
    expect(read.hitTestable(), findsOneWidget);
    expect(tester.getSize(read).height, greaterThanOrEqualTo(44));
    expect(
      find.widgetWithText(OutlinedButton, '放入书架').hitTestable(),
      findsOneWidget,
    );
  });

  testWidgets('真实 ReaderApp 同一阅读 State 跨 1023/1024 自动模式切换保留章节，切回后可继续翻章', (
    tester,
  ) async {
    // 自动模式（ReaderPageMode.auto）：1023 宽为分页，1024 宽为滚动（reader_page.dart:481-484）。
    await _pumpApp(tester, size: const Size(1023, 844));
    await tester.tap(find.text('加入演示书籍').first);
    await tester.pumpAndSettle();
    final book = demoBooks.first;
    final total = book.chapters.length;
    await tester.tap(find.text(book.title).first);
    await tester.pumpAndSettle();
    expect(find.byTooltip('目录'), findsOneWidget, reason: '应通过真实壳层进入阅读页');

    // 1023 宽：分页底栏显示「x/y 页 · 第 n/N 章」，切到第 2 章。
    expect(find.textContaining(' 页 · '), findsOneWidget);
    await tester.tap(find.text('下一章'));
    await tester.pumpAndSettle();
    expect(find.textContaining(' 页 · 第 2/$total 章'), findsOneWidget);
    expect(
      find.textContaining(_opening(book, 1), findRichText: true),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);

    // 1024 宽：同一阅读 State 自动切到滚动模式，底栏不再有页码，仍停在第 2 章且正文可见。
    tester.view.physicalSize = const Size(1024, 844);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.textContaining(' 页 · '),
      findsNothing,
      reason: '1024 宽自动模式应使用滚动布局',
    );
    expect(find.text('第 2/$total 章'), findsOneWidget);
    expect(
      find.textContaining(_opening(book, 1), findRichText: true),
      findsWidgets,
    );
    expect(find.byTooltip('目录'), findsOneWidget, reason: '切宽不应退出阅读页');

    // 切回 1023 宽：回到分页，仍停在第 2 章，并可继续翻到第 3 章。
    tester.view.physicalSize = const Size(1023, 844);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining(' 页 · 第 2/$total 章'), findsOneWidget);
    await tester.tap(find.text('下一章'));
    await tester.pumpAndSettle();
    expect(find.textContaining(' 页 · 第 3/$total 章'), findsOneWidget);
    expect(
      find.textContaining(_opening(book, 2), findRichText: true),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('书架同一 State 跨 360/600 与 1199/1200 切换保留查找词与结果，抽屉与 232 侧栏对应', (
    tester,
  ) async {
    // 手机 / 平板为宽 min(64vw,240) 的悬浮抽屉（默认收起在屏外、正文满宽），
    // 桌面 ≥1200 常驻 232px；360 宽保留手机路径，599/600 边界由下方专门用例覆盖。
    final services = createDefaultAppServices(
      initialSources: [_source, _second],
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    await controller.addBook(_shelfBook(_source, '看潮', '江白'));
    await controller.addBook(_shelfBook(_second, '退潮', '周青'));
    final actions = <String>[];
    await _pump(
      tester,
      ShelfPage(
        controller: controller,
        importService: SourceImportService(services),
        onOpenBook: (book, {restart = false}) =>
            actions.add('read:${book.title}'),
        onOpenDiscover: () => actions.add('discover'),
        onOpenSearch: () => actions.add('search'),
        onOpenSources: () async => actions.add('sources'),
        onImportSources: (_) async {},
      ),
      size: const Size(360, 700),
    );

    // 360 宽（<600 手机档）：无底部标签栏，悬浮抽屉宽 min(64vw,240)=230.4 且收起在屏外，正文满宽。
    expect(tester.takeException(), isNull);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(ShelfSidebar), findsOneWidget);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 230.4);
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -230.4);
    final phoneWorkspace = tester.getRect(
      find.byKey(const ValueKey('shelf-workspace')),
    );
    expect(phoneWorkspace.left, 0);
    expect(phoneWorkspace.width, 360, reason: '手机正文满宽零占位');
    expect(
      find.byKey(const ValueKey<String>('shelf-nav-discover')).hitTestable(),
      findsNothing,
      reason: '收起态导航入口在屏外',
    );
    await _openDrawer(tester);
    expect(
      find.byKey(const ValueKey<String>('shelf-nav-sources')).hitTestable(),
      findsOneWidget,
    );
    await _closeDrawer(tester);

    // 手机书架内查找为全屏；输入查询词后只匹配「看潮」。
    final shelfSearchEntry = find.byTooltip('书架内查找');
    expect(shelfSearchEntry.hitTestable(), findsOneWidget);
    await tester.tap(shelfSearchEntry);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('shelf-mobile-search')), findsOneWidget);
    await tester.enterText(find.byType(TextField), '看潮');
    await tester.pumpAndSettle();
    expect(find.text('1 本书'), findsOneWidget);
    expect(_title('看潮'), findsOneWidget);
    expect(_title('退潮'), findsNothing);

    // 600 宽（平板起始）：无底部标签栏，悬浮抽屉宽 240 且收起在屏外、正文满宽，查找词与匹配结果保留。
    tester.view.physicalSize = const Size(600, 700);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(NavigationBar), findsNothing);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -240);
    expect(
      tester.getRect(find.byKey(const ValueKey('shelf-workspace'))).left,
      0,
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '看潮',
    );
    expect(_title('退潮'), findsNothing);
    expect(_title('看潮').hitTestable(), findsOneWidget);

    // 1199 宽仍为平板悬浮抽屉（宽 240，收起在屏外），查找词保持。
    tester.view.physicalSize = const Size(1199, 700);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -240);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '看潮',
    );
    expect(_title('看潮').hitTestable(), findsOneWidget);

    // 1200 宽（桌面起始）：常驻 232px 侧栏、正文让出 232，查找词与匹配保留，并可直接打开匹配的书。
    tester.view.physicalSize = const Size(1200, 700);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 232);
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, 0);
    final desktopWorkspace = tester.getRect(
      find.byKey(const ValueKey('shelf-workspace')),
    );
    expect(desktopWorkspace.left, 232, reason: '桌面正文让出 232px 常驻侧栏');
    expect(desktopWorkspace.width, 1200 - 232);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '看潮',
    );
    expect(_title('退潮'), findsNothing);
    expect(_title('看潮').hitTestable(), findsOneWidget);
    await tester.tap(_title('看潮'));
    expect(actions.last, 'read:看潮');

    // 回到 360 宽：同一 State 仍停在全屏查找，关闭后悬浮抽屉恢复并继续操作。
    tester.view.physicalSize = const Size(360, 700);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('shelf-mobile-search')), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '看潮',
    );
    expect(find.text('1 本书'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭书架内查找'));
    await tester.pumpAndSettle();
    expect(find.byType(ShelfSidebar), findsOneWidget);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 230.4);
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -230.4);
    expect(_title('退潮').hitTestable(), findsOneWidget);
    await _openDrawer(tester);
    await tester.tap(find.byKey(const ValueKey<String>('shelf-nav-discover')));
    await tester.pumpAndSettle();
    expect(actions.last, 'discover');
    expect(tester.takeException(), isNull);
  });

  testWidgets('599/600 边界下紧凑网格网络书显示作者与来源无溢出，跨断点查找状态保留', (tester) async {
    final services = createDefaultAppServices(
      initialSources: [_source, _second],
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    await controller.addBook(_shelfBook(_source, '看潮', '江白'));
    await controller.addBook(_shelfBook(_second, '退潮', '周青'));
    await _pump(
      tester,
      ShelfPage(
        controller: controller,
        importService: SourceImportService(services),
        onOpenBook: (book, {restart = false}) {},
        onOpenDiscover: () {},
        onOpenSearch: () {},
        onOpenSources: () async {},
        onImportSources: (_) async {},
      ),
      size: const Size(599, 700),
    );

    // 599 宽（<600，紧凑 3 列网格）：网络书卡片完整显示作者与书源，无底部溢出；
    // 手机悬浮抽屉宽 min(64vw,240)=240 且收起在屏外，正文满宽。
    expect(tester.takeException(), isNull);
    expect(find.byType(ShelfSidebar), findsOneWidget);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -240);
    expect(
      tester.getRect(find.byKey(const ValueKey('shelf-workspace'))).width,
      599,
      reason: '手机正文满宽零占位',
    );
    final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
    expect(
      (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
          .crossAxisCount,
      3,
    );
    // 屏左缘 44px 边缘把手可能盖住首列卡片书名中心；书名在视口内且卡片本体可点。
    final phoneTitle = tester.getRect(_title('看潮'));
    expect(phoneTitle.top, greaterThanOrEqualTo(0));
    expect(phoneTitle.bottom, lessThanOrEqualTo(700));
    expect(find.byType(ShelfBookCard).first.hitTestable(), findsOneWidget);
    expect(_metaText('江白'), findsOneWidget);
    expect(_metaText('松窗书房'), findsOneWidget);

    // 打开书架内查找并输入查询词。
    await tester.tap(find.byTooltip('书架内查找'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('shelf-mobile-search')), findsOneWidget);
    await tester.enterText(find.byType(TextField), '看潮');
    await tester.pumpAndSettle();
    expect(find.text('1 本书'), findsOneWidget);

    // 600 宽（平板起始）：悬浮抽屉宽 240 仍收起在屏外，查找词保持，网格仍展示作者与来源。
    tester.view.physicalSize = const Size(600, 700);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -240);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '看潮',
    );
    expect(_metaText('江白'), findsOneWidget);
    expect(_metaText('松窗书房'), findsOneWidget);

    // 回到 599 宽：仍停在全屏查找且结果保持，无异常。
    tester.view.physicalSize = const Size(599, 700);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('shelf-mobile-search')), findsOneWidget);
    expect(find.text('1 本书'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '看潮',
    );
  });

  testWidgets('大字下书架网格在 320/599/600/1199/1200 切换无溢出且保留作者与来源', (tester) async {
    final services = createDefaultAppServices(
      initialSources: [_source, _second],
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    await controller.addBook(_shelfBook(_source, '看潮', '江白'));
    await controller.addBook(_shelfBook(_second, '退潮', '周青'));
    await _pump(
      tester,
      ShelfPage(
        controller: controller,
        importService: SourceImportService(services),
        onOpenBook: (book, {restart = false}) {},
        onOpenDiscover: () {},
        onOpenSearch: () {},
        onOpenSources: () async {},
        onImportSources: (_) async {},
      ),
      size: const Size(320, 700),
      textScale: 1.8,
    );
    for (final size in const <Size>[
      Size(320, 700),
      Size(599, 700),
      Size(600, 700),
      Size(1199, 800),
      Size(1200, 800),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '大字 1.8 @ $size 不应溢出');
      expect(find.text('江白'), findsWidgets, reason: '作者字段在 $size 保留');
      expect(find.text('松窗书房'), findsWidgets, reason: '来源字段在 $size 保留');
    }
  });
}
