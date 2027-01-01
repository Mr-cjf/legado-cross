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
import 'package:legado_cross/features/reader/presentation/book_cover.dart';
import 'package:legado_cross/features/reader/presentation/book_detail_page.dart';
import 'package:legado_cross/features/reader/presentation/book_search_page.dart';
import 'package:legado_cross/features/reader/presentation/book_sources_page.dart';
import 'package:legado_cross/features/reader/presentation/category_book_list.dart';
import 'package:legado_cross/features/reader/presentation/discover_page.dart';
import 'package:legado_cross/features/reader/presentation/image_reader_page.dart';
import 'package:legado_cross/features/reader/presentation/ai_assistant/ai_assistant_tab.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/shelf_page.dart';
import 'package:legado_cross/features/reader/presentation/sidebar_navigation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/parser/parser_test_support.dart';

// Wave 4 跨页导航回归：真实 ReaderApp / ReaderShell + 真实书架、搜书、详情、阅读、
// 发现与书源管理页，离线内存存储 + 假书源搜索/HTTP，不触网、不调用模型。
//
// 覆盖 flow：
// - t-search-open / t-search-submit / t-search-open-detail / t-detail-return-search
// - t-trial-open-from-detail / t-trial-exit-request / t-trial-resume /
//   t-trial-discard / t-trial-add / t-trial-shelf-continue
// - t-catalog-enter / t-catalog-expand / t-catalog-choose-entry / t-list-back-catalog
// - t-switch-enter-sources / t-switch-discover-toggle / t-switch-reflect-discover

const _shelfSourceUrl = 'https://one.example';
const _discoverUrl = 'https://discover.example';
const _imageSourceUrl = 'https://pictures.example';
const _imageSource = BookSource(
  bookSourceUrl: _imageSourceUrl,
  bookSourceName: '海图书房',
  bookSourceType: 2,
);
final _imageBook = BookshelfBook(
  id: BookshelfBook.networkId(_imageSourceUrl, '$_imageSourceUrl/book'),
  title: '海边画册',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: _imageSourceUrl,
  sourceName: '海图书房',
  bookUrl: '$_imageSourceUrl/book',
);
const _imageChapters = <ChapterInfo>[
  ChapterInfo(title: '第一话 海边', url: 'image/1'),
  ChapterInfo(title: '第二话 归航', url: 'image/2'),
  ChapterInfo(title: '第三话 灯塔', url: 'image/3'),
];
const _imageTexts = <String>[
  '图文第一章：海边的灯塔在雾里亮起',
  '图文第二章：归航的船缓缓靠岸',
  '图文第三章：灯塔的光落在潮湿的礁石上',
];
const _query = '潮';
const _trialDialogTitle = '把这本书留在书架？';
const _secondChapterTitle = '第二章 退潮刻痕';
const _chapterOneSnippet = '开篇的灯塔在雾里明明灭灭';
const _chapterTwoSnippet = '潮水退去后，灯塔下的刻痕显出一行小字';
const _chapterThreeSnippet = '雨夜里，油灯的光在窗上晃成一团暖黄';

const _textSource = BookSource(
  bookSourceUrl: _shelfSourceUrl,
  bookSourceName: '松窗书房',
  bookSourceGroup: '古典',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);

const _target = SearchBook(
  name: '潮汐手记·五',
  author: '闻舟',
  bookUrl: 'https://one.example/book/5',
  origin: _shelfSourceUrl,
  originName: '松窗书房',
);

const _results = <SearchBook>[
  SearchBook(
    name: '潮汐手记·一',
    author: '闻舟',
    bookUrl: 'https://one.example/book/1',
    origin: _shelfSourceUrl,
    originName: '松窗书房',
  ),
  SearchBook(
    name: '潮汐手记·二',
    author: '闻舟',
    bookUrl: 'https://one.example/book/2',
    origin: _shelfSourceUrl,
    originName: '松窗书房',
  ),
  SearchBook(
    name: '潮汐手记·三',
    author: '闻舟',
    bookUrl: 'https://one.example/book/3',
    origin: _shelfSourceUrl,
    originName: '松窗书房',
  ),
  SearchBook(
    name: '潮汐手记·四',
    author: '闻舟',
    bookUrl: 'https://one.example/book/4',
    origin: _shelfSourceUrl,
    originName: '松窗书房',
  ),
  _target,
];

const _chapters = <ChapterInfo>[
  ChapterInfo(title: '第一章 灯塔', url: 'chapter/1'),
  ChapterInfo(title: _secondChapterTitle, url: 'chapter/2'),
  ChapterInfo(title: '第三章 雨灯', url: 'chapter/3'),
];

BookshelfBook _shelfBook(SearchBook entry) => BookshelfBook(
  id: BookshelfBook.networkId(_shelfSourceUrl, entry.bookUrl),
  title: entry.name,
  author: entry.author,
  origin: BookOrigin.network,
  sourceUrl: _shelfSourceUrl,
  sourceName: '松窗书房',
  bookUrl: entry.bookUrl,
);

const _contents = <String>[
  '松窗书房正文：开篇的灯塔在雾里明明灭灭，守夜人提着灯走上石阶。\n'
      '第二段：潮声一层层推上岸，把旧木牌打得发亮。',
  '松窗书房正文：潮水退去后，灯塔下的刻痕显出一行小字。\n'
      '第二段：字迹沿着防波堤延伸，一直没入雾里。\n'
      '第三段：她记下了退潮的时刻，又回头望了一眼灯塔。',
  '松窗书房正文：雨夜里，油灯的光在窗上晃成一团暖黄。\n'
      '第二段：她合上日志，听见屋檐滴水的声音。',
];

final BookSource _discoverSource = BookSource.fromJson(<String, dynamic>{
  'bookSourceName': '山川文库',
  'bookSourceUrl': _discoverUrl,
  'bookSourceGroup': '发现',
  'bookSourceType': 0,
  'enabled': true,
  'enabledExplore': true,
  'exploreUrl':
      '[{"title":"人文","url":"$_discoverUrl/humanities"},'
      '{"title":"科学","url":"$_discoverUrl/books"}]',
  'ruleExplore': <String, dynamic>{
    'bookList': 'rows',
    'name': 'name',
    'author': 'author',
    'intro': 'intro',
    'lastChapter': 'last',
    'bookUrl': 'url',
  },
});

class _NavContent extends ReaderContentRepository {
  _NavContent(InMemoryReaderStorage storage, AppServices services)
    : super(storage: storage, services: services);

  @override
  Future<BookSource?> findSource(String sourceUrl) async {
    final url = sourceUrl.trim();
    if (url == _shelfSourceUrl) return _textSource;
    if (url == _imageSourceUrl) return _imageSource;
    return null;
  }

  @override
  Future<String> sourceNameFor(String sourceUrl) async =>
      (await findSource(sourceUrl))?.bookSourceName.trim() ?? '';

  @override
  Future<BookInfo?> loadBookInfoFor(ContentBookRef ref) async => null;

  @override
  Future<List<ChapterInfo>> loadTocFor(ContentBookRef ref, {String origin = 'user'}) async {
    final url = ref.sourceUrl.trim();
    if (url == _imageSourceUrl) return _imageChapters;
    if (url != _shelfSourceUrl) {
      throw ReaderLoadException('未知来源：${ref.sourceUrl}', canRetry: false);
    }
    return _chapters;
  }

  @override
  Future<ChapterText> loadChapterFor(ContentBookRef ref, int index) async {
    final url = ref.sourceUrl.trim();
    if (url == _imageSourceUrl) {
      if (index < 0 || index >= _imageChapters.length) {
        throw ReaderLoadException('章节不存在：$index', canRetry: false);
      }
      return ChapterText(
        title: _imageChapters[index].title,
        content: '',
        fromCache: true,
        blocks: [
          ContentBlock(type: ContentBlock.typeText, text: _imageTexts[index]),
        ],
      );
    }
    if (url != _shelfSourceUrl) {
      throw ReaderLoadException('未知来源：${ref.sourceUrl}', canRetry: false);
    }
    if (index < 0 || index >= _chapters.length) {
      throw ReaderLoadException('章节不存在：$index', canRetry: false);
    }
    return ChapterText(
      title: _chapters[index].title,
      content: _contents[index],
      fromCache: true,
    );
  }
}

class _NavController extends ReaderController {
  _NavController(
    InMemoryReaderStorage storage,
    AppServices services,
    this._repository,
  ) : super(
        storage: storage,
        services: services,
        progressSaveDebounce: const Duration(milliseconds: 1),
      );

  final _NavContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}

/// 只接管书源搜索：范围外的源返回空列表，任何路径都不触网。
class _NarrowSearchService extends SourceImportService {
  _NarrowSearchService(super.services);

  final List<(String, String)> requests = <(String, String)>[];

  @override
  Future<List<SearchBook>> search(BookSource source, String keyword) async {
    requests.add((source.bookSourceUrl, keyword.trim()));
    if (source.bookSourceUrl != _shelfSourceUrl) {
      return const <SearchBook>[];
    }
    return _results;
  }
}

class _ShellHarness {
  _ShellHarness({
    required this.services,
    required this.storage,
    required this.search,
    required this.controller,
  });

  final AppServices services;
  final InMemoryReaderStorage storage;
  final _NarrowSearchService search;
  final _NavController controller;
}

_NavController _newController(
  InMemoryReaderStorage storage,
  AppServices services,
) {
  final repository = _NavContent(storage, services);
  final controller = _NavController(storage, services, repository);
  addTearDown(controller.dispose);
  return controller;
}

Future<_ShellHarness> _pumpShell(
  WidgetTester tester, {
  required List<BookSource> sources,
  FakeSourceHttpClient? client,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);

  final services = createDefaultAppServices(
    initialSources: sources,
    innerHttpClient: client,
    ruleEngine: FakeRuleEngine((request) {
      return switch (request.rule) {
        'rows' => many(['row']),
        'name' => one('发现的书'),
        'author' => one('测试作者'),
        'intro' => one('测试简介'),
        'last' => one('末章'),
        'url' => one('/books/1'),
        _ => many([]),
      };
    }),
  );
  final storage = InMemoryReaderStorage();
  final search = _NarrowSearchService(services);
  final controller = _newController(storage, services);
  await tester.pumpWidget(
    ReaderApp(controller: controller, importService: search),
  );
  await tester.pumpAndSettle();
  return _ShellHarness(
    services: services,
    storage: storage,
    search: search,
    controller: controller,
  );
}

/// 卸载旧壳层并用同一份存储与书源仓库重开应用（模拟冷启动恢复）。
Future<_NavController> _restartShell(
  WidgetTester tester,
  _ShellHarness harness,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  final controller = _newController(harness.storage, harness.services);
  await tester.pumpWidget(
    ReaderApp(controller: controller, importService: harness.search),
  );
  await tester.pumpAndSettle();
  return controller;
}

Future<void> _tapFinder(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _tapText(WidgetTester tester, String label) =>
    _tapFinder(tester, find.text(label));

/// 导航入口所在侧栏框架的抽屉控制器（书架页与壳层各持一套侧栏）。
ModuSidebarController? _sidebarControllerOf(WidgetTester tester, Finder entry) {
  final frame = find.ancestor(
    of: entry,
    matching: find.byType(ModuSidebarFrame),
  );
  if (frame.evaluate().isEmpty) return null;
  return tester.widget<ModuSidebarFrame>(frame.first).controller;
}

/// 侧栏导航入口按 ModuAction 语义标签点击。
///
/// 手机 / 平板的导航在悬浮抽屉里（默认收起、整屏外）：先展开抽屉再点入口；
/// 桌面常驻侧栏直接点。取最后一个匹配（侧栏在正文之后渲染），避免误击页面里
/// 同名的操作。
Future<void> _tapNav(WidgetTester tester, String label) async {
  final entry = find
      .byWidgetPredicate((widget) => widget is ModuAction && widget.label == label)
      .last;
  final controller = _sidebarControllerOf(tester, entry);
  if (controller != null && !controller.isOpen) {
    controller.open();
    await tester.pumpAndSettle();
  }
  await _tapFinder(tester, entry);
}

Future<void> _systemBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

final Finder _scope = find.byKey(const ValueKey('book-search-scope'));

/// 封面占位 [BookCover] 也会渲染书名，这里只匹配结果行正文里的书名。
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

/// 书架 → 搜书 → 提交查询 → 翻到第 2 页 → 目标书目的详情链接进入详情页。
///
/// 当前搜书页的行标题与详情链接共用同一个打开详情回调，直接点标题就会进入
/// 详情页，因此这里在结果行上定位并点击独立的详情链接。
Future<void> _searchAndOpenDetail(
  WidgetTester tester,
  _ShellHarness harness,
) async {
  await _tapText(tester, '搜书');
  expect(
    find.byType(BookSearchPage),
    findsOneWidget,
    reason: '书架搜书入口应打开真实书源搜书页',
  );

  await tester.enterText(find.byType(TextField), _query);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
  await tester.pumpAndSettle();
  expect(harness.search.requests, [(_shelfSourceUrl, _query)]);
  expect(find.text('5 部作品 · 5 个候选来源'), findsOneWidget);

  await _tapText(tester, '下一页');
  expect(find.text('第 2 / 2 页'), findsOneWidget);
  final title = _title(_target.name);
  expect(title, findsOneWidget, reason: '第 2 页应显示目标书目');
  final link = find.text('详情链接 · ${_target.bookUrl}');
  expect(link, findsOneWidget);
  await _tapFinder(tester, link);
  expect(find.byType(BookDetailPage), findsOneWidget, reason: '点详情链接应进入真实详情页');
}

/// 详情 → 展开目录并点第二章章节行 → 试读应直接从第二章开始。
Future<void> _enterTrialFromDetail(WidgetTester tester) async {
  await _tapText(tester, '查看目录');
  await _tapText(tester, _secondChapterTitle);
  expect(
    find.textContaining(_chapterTwoSnippet, findRichText: true),
    findsWidgets,
    reason: '试读应按详情所选章节打开第二章正文',
  );
  expect(
    find.textContaining(_chapterOneSnippet, findRichText: true),
    findsNothing,
    reason: '按指定章节试读不应从第一章开始',
  );
  expect(find.byTooltip('返回来处'), findsOneWidget);
}

void main() {
  testWidgets('书架→搜书→详情→指定章节试读：系统返回取消与放弃、点退出放弃均清试读且不入架，原路返回搜书保留查询与页码', (
    tester,
  ) async {
    final harness = await _pumpShell(
      tester,
      sources: [_textSource, _discoverSource],
    );
    final controller = harness.controller;

    await _searchAndOpenDetail(tester, harness);
    await _enterTrialFromDetail(tester);

    final trialId = controller.trialSession?.bookId;
    expect(trialId, isNotNull, reason: '从详情进入第二章试读应建立试读会话');
    expect(trialId, BookshelfBook.networkId(_shelfSourceUrl, _target.bookUrl));
    expect(controller.isTrialBook(trialId!), isTrue);
    expect(controller.isInShelf(trialId), isFalse);
    expect(
      controller.progressForId(trialId)?.chapterIndex,
      1,
      reason: '试读进度应从所选第二章（索引 1）开始',
    );

    // 系统返回 → 确认弹窗 → 再读一会儿：留在阅读页，试读与进度保留。
    await _systemBack(tester);
    expect(find.text(_trialDialogTitle), findsOneWidget);
    expect(find.text('再读一会儿'), findsOneWidget);
    expect(find.text('暂不加入，返回'), findsOneWidget);
    expect(find.text('加入并返回'), findsOneWidget);
    await _tapText(tester, '再读一会儿');
    expect(find.text(_trialDialogTitle), findsNothing);
    expect(
      find.textContaining(_chapterTwoSnippet, findRichText: true),
      findsWidgets,
      reason: '选「再读一会儿」应留在第二章试读',
    );
    expect(controller.trialSession?.bookId, trialId);
    expect(controller.isInShelf(trialId), isFalse);

    // 系统返回 → 暂不加入，返回：放弃试读并回到打开阅读器前的详情页。
    await _systemBack(tester);
    expect(find.text(_trialDialogTitle), findsOneWidget);
    await _tapText(tester, '暂不加入，返回');
    expect(
      find.byType(BookDetailPage),
      findsOneWidget,
      reason: '放弃试读应回到打开阅读器前的详情页',
    );
    expect(controller.trialSession, isNull, reason: '放弃后试读会话应清空');
    expect(controller.isTrialBook(trialId), isFalse);
    expect(controller.isInShelf(trialId), isFalse, reason: '放弃试读不得入架');
    expect(controller.progressForId(trialId), isNull, reason: '放弃后不留试读进度');
    expect(controller.lastReadBook, isNull, reason: '放弃后不得记录上次阅读');
    expect(find.text('已在书架'), findsNothing);
    expect(find.text('放入书架'), findsOneWidget);
    expect(
      find.text('阅读'),
      findsOneWidget,
      reason: '未入架且未开始的详情主按钮显示「阅读/继续阅读」中的「阅读」',
    );
    expect(find.text('试读'), findsNothing);
    expect(find.text('继续试读'), findsNothing);
    expect(find.text('继续阅读'), findsNothing);

    // 点详情页内主按钮「阅读」重新进入试读（未指定章节从第一章开始），
    // 再点阅读页退出按钮 → 暂不加入，返回。
    await _tapText(tester, '阅读');
    expect(
      find.textContaining(_chapterOneSnippet, findRichText: true),
      findsWidgets,
      reason: '未指定章节时试读从第一章开始',
    );
    expect(controller.isTrialBook(trialId), isTrue);
    await _tapFinder(tester, find.byTooltip('返回来处'));
    expect(find.text(_trialDialogTitle), findsOneWidget);
    await _tapText(tester, '暂不加入，返回');
    expect(
      find.byType(BookDetailPage),
      findsOneWidget,
      reason: '点退出按钮后放弃试读应回到详情页',
    );
    expect(controller.trialSession, isNull);
    expect(controller.isTrialBook(trialId), isFalse);
    expect(controller.isInShelf(trialId), isFalse);
    expect(controller.progressForId(trialId), isNull);
    expect(controller.lastReadBook, isNull);

    // 原路返回搜书页：查询词、范围、第 2 页与结果都保留，且不重复请求书源。
    await _tapFinder(tester, find.byTooltip('返回搜书结果'));
    expect(find.byType(BookSearchPage), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      _query,
      reason: '返回搜书页应保留查询词',
    );
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'all',
      reason: '返回搜书页应保留搜索范围',
    );
    expect(find.text('5 部作品 · 5 个候选来源'), findsOneWidget);
    expect(find.text('第 2 / 2 页'), findsOneWidget, reason: '返回搜书页应保留页码位置');
    expect(harness.search.requests, hasLength(1), reason: '返回搜书页不应重复请求书源');

    // 放弃试读不留任何持久化状态：重开应用仍停在书架。
    final reopened = await _restartShell(tester, harness);
    expect(reopened.isInShelf(trialId), isFalse);
    expect(reopened.isTrialBook(trialId), isFalse);
    expect(reopened.lastReadBook, isNull);
    expect(find.byType(ReaderPage), findsNothing, reason: '放弃试读后重开应用不应自动进入阅读页');
    expect(find.text('搜书'), findsOneWidget, reason: '放弃试读后重开应用应停留在书架首页');
  });

  testWidgets('书架→搜书→详情→第二章试读→加入并返回：详情与书架入架，重开应用续读第二章并能返回书架', (tester) async {
    final harness = await _pumpShell(
      tester,
      sources: [_textSource, _discoverSource],
    );
    final controller = harness.controller;

    await _searchAndOpenDetail(tester, harness);
    await _enterTrialFromDetail(tester);

    await _systemBack(tester);
    expect(find.text(_trialDialogTitle), findsOneWidget);
    await _tapText(tester, '加入并返回');

    final addedId = BookshelfBook.networkId(_shelfSourceUrl, _target.bookUrl);
    expect(
      find.byType(BookDetailPage),
      findsOneWidget,
      reason: '加入并返回应回到打开阅读器前的详情页',
    );
    expect(controller.trialSession, isNull, reason: '入架后试读会话应转为书架书目');
    expect(controller.isInShelf(addedId), isTrue);
    expect(controller.isTrialBook(addedId), isFalse);
    expect(controller.findBook(addedId)?.title, _target.name);
    expect(
      controller.progressForId(addedId)?.chapterIndex,
      1,
      reason: '入架应保留试读时的第二章进度',
    );
    expect(controller.lastReadBook, isNotNull, reason: '入架后应记录上次阅读');
    expect(find.widgetWithText(OutlinedButton, '已在书架'), findsOneWidget);
    expect(find.text('继续阅读'), findsOneWidget, reason: '入架后主按钮变为「继续阅读」');
    expect(find.text('阅读'), findsNothing);
    expect(find.text('试读'), findsNothing);
    expect(find.text('继续试读'), findsNothing);

    // 重开应用：恢复上次阅读并直接续读第二章。
    final reopened = await _restartShell(tester, harness);
    expect(reopened.trialSession, isNull);
    expect(reopened.isInShelf(addedId), isTrue);
    expect(reopened.lastReadBook, isNotNull);
    expect(
      find.textContaining(_chapterTwoSnippet, findRichText: true),
      findsWidgets,
      reason: '重开应用应自动续读上次的第二章',
    );
    expect(
      find.textContaining(_chapterOneSnippet, findRichText: true),
      findsNothing,
      reason: '续读不应回到第一章',
    );
    expect(find.byTooltip('返回书架'), findsOneWidget);

    await _tapFinder(tester, find.byTooltip('返回书架'));
    expect(find.text('搜书'), findsOneWidget, reason: '在架书返回后应回到书架页');
    expect(find.text(_target.name), findsWidgets);
    expect(
      find.textContaining('33%'),
      findsWidgets,
      reason: '书架卡片应显示第二章进度 33%',
    );
  });

  testWidgets('书架→发现→展开书源进入分类→书源目录返回：筛选词、展开状态与分类焦点保留', (tester) async {
    final client = FakeSourceHttpClient({'$_discoverUrl/humanities': 'one'});
    await _pumpShell(tester, sources: [_discoverSource], client: client);

    await _tapNav(tester, '发现');
    expect(find.byType(DiscoverPage), findsOneWidget, reason: '书架发现入口应打开真实发现页');
    expect(find.text('1 / 1 个发现书源'), findsOneWidget);
    expect(_sourceHeading('山川文库'), findsOneWidget);
    expect(_choice('人文'), findsOneWidget);
    expect(_choice('科学'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '山川');
    await tester.pumpAndSettle();
    expect(find.text('1 / 1 个发现书源'), findsOneWidget);
    expect(_choice('科学'), findsOneWidget, reason: '按书源名筛选后已展开的分类仍可见');

    await _tapFinder(tester, _choice('人文'));
    expect(
      find.byType(CategoryBookList),
      findsOneWidget,
      reason: '点分类入口应进入真实分类书单',
    );
    expect(find.text('发现的书'), findsWidgets);
    expect(_choice('人文'), findsNothing, reason: '进入分类后书源目录隐藏');
    expect(_action('书源目录'), findsOneWidget);

    await _tapFinder(tester, _action('书源目录'));
    expect(find.byType(CategoryBookList), findsNothing);
    expect(find.text('1 / 1 个发现书源'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '山川',
      reason: '返回目录应保留筛选词',
    );
    expect(_choice('科学'), findsOneWidget, reason: '返回目录应保留书源展开状态');
    expect(
      tester.widget<OutlinedButton>(_choice('人文')).focusNode!.hasPrimaryFocus,
      isTrue,
      reason: '返回目录焦点应回到刚进入的分类入口',
    );
    expect(client.requests.map((request) => request.url), [
      '$_discoverUrl/humanities',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('书架→书源管理切换「开启发现」→发现页刷新：空态与恢复可展示书源', (tester) async {
    final client = FakeSourceHttpClient({'$_discoverUrl/humanities': 'one'});
    final harness = await _pumpShell(
      tester,
      sources: [_discoverSource],
      client: client,
    );

    await _tapNav(tester, '书源');
    expect(
      find.byType(BookSourcesPage),
      findsOneWidget,
      reason: '书架书源入口应打开真实书源管理页',
    );
    expect(find.text('山川文库'), findsWidgets);
    final discoverSwitch = find.byKey(
      ValueKey((_discoverSource.bookSourceUrl, '开启发现')),
    );
    expect(tester.widget<Switch>(discoverSwitch).value, isTrue);
    await _tapFinder(tester, discoverSwitch);
    expect(tester.widget<Switch>(discoverSwitch).value, isFalse);
    final disabled = await harness.services.repository.getByUrl(
      _discoverSource.bookSourceUrl,
    );
    expect(disabled?.enabledExplore, isFalse, reason: '关闭「开启发现」应写回书源仓库');

    await _tapNav(tester, '发现');
    expect(find.byType(DiscoverPage), findsOneWidget);
    expect(find.text('还没有可展示的发现书源'), findsOneWidget, reason: '关闭发现后进入发现页应显示空态');

    await _tapNav(tester, '书源');
    expect(find.byType(BookSourcesPage), findsOneWidget);
    await _tapFinder(tester, discoverSwitch);
    expect(tester.widget<Switch>(discoverSwitch).value, isTrue);
    final enabled = await harness.services.repository.getByUrl(
      _discoverSource.bookSourceUrl,
    );
    expect(enabled?.enabledExplore, isTrue, reason: '重新开启应写回书源仓库');

    await _tapNav(tester, '发现');
    expect(find.byType(DiscoverPage), findsOneWidget);
    expect(
      find.text('还没有可展示的发现书源'),
      findsNothing,
      reason: '重新开启后回到发现页应刷新出可展示书源',
    );
    expect(find.text('1 / 1 个发现书源'), findsOneWidget);
    expect(_sourceHeading('山川文库'), findsOneWidget);
    expect(_choice('人文'), findsOneWidget);
  });

  testWidgets('手机图标栏 AI 助手入口：进入显示未接入提示，可切回书架', (tester) async {
    await _pumpShell(tester, sources: [_textSource]);
    expect(
      find.byType(SidebarNavTile),
      findsNWidgets(4),
      reason: '书架手机图标栏应有书架/发现/书源/AI 助手 4 项',
    );

    await _tapNav(tester, 'AI 助手');
    expect(find.byType(AiAssistantTab), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('ai-assistant-no-controller')),
      findsOneWidget,
      reason: '未注入 Agent 控制器时应给出提示而不是启动宿主',
    );
    expect(find.byType(ShelfPage), findsNothing);

    await _tapNav(tester, '书架');
    expect(find.byType(ShelfPage), findsOneWidget, reason: '点侧栏书架应回到书架页');
    expect(find.byType(AiAssistantTab), findsNothing);
  });

  testWidgets('在架书：阅读器→详情→选另一章返回即实际跳转，退出重开保存；同章再次指令仍回到该章，普通继续阅读不回写', (
    tester,
  ) async {
    final harness = await _pumpShell(
      tester,
      sources: [_textSource, _discoverSource],
    );
    final controller = harness.controller;
    final book = _shelfBook(_target);
    expect(await controller.addBook(book), isTrue);
    await tester.pumpAndSettle();

    await _tapFinder(tester, find.text(book.title).first);
    expect(find.byType(ReaderPage), findsOneWidget, reason: '点书架条目应进入阅读页');
    expect(
      find.textContaining(_chapterOneSnippet, findRichText: true),
      findsWidgets,
      reason: '未指定章节时从第一章开始阅读',
    );

    // 阅读器 → 详情 → 选第三章：返回同一阅读路由并实际跳到第三章。
    await _tapFinder(tester, find.byTooltip('查看书籍详情'));
    expect(find.byType(BookDetailPage), findsOneWidget);
    await _tapText(tester, '查看目录');
    await _tapText(tester, _chapters[2].title);
    expect(
      find.byType(BookDetailPage),
      findsNothing,
      reason: '详情选章后应弹回打开它的阅读路由',
    );
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(
      find.textContaining(_chapterThreeSnippet, findRichText: true),
      findsWidgets,
      reason: '详情选第三章应让同一阅读器实际跳转到第三章',
    );
    expect(
      find.textContaining(_chapterOneSnippet, findRichText: true),
      findsNothing,
      reason: '跳转后不应仍停在第一章',
    );
    expect(controller.progressForId(book.id)?.chapterIndex, 2);

    // 退出阅读器并重开应用：应续读上次选中的第三章。
    // 经详情选章后该阅读路由带有指定章（返回语义为「返回来处」），仍按原路退回书架。
    await _tapFinder(tester, find.byTooltip('返回来处'));
    expect(find.byType(ReaderPage), findsNothing);
    expect(controller.progressForId(book.id)?.chapterIndex, 2);

    final reopened = await _restartShell(tester, harness);
    expect(reopened.progressForId(book.id)?.chapterIndex, 2);
    expect(find.byType(ReaderPage), findsOneWidget, reason: '重开应用应恢复到上次阅读的书籍');
    expect(
      find.textContaining(_chapterThreeSnippet, findRichText: true),
      findsWidgets,
      reason: '重开应用应停在上次从详情选中的第三章',
    );
    expect(
      find.textContaining(_chapterTwoSnippet, findRichText: true),
      findsNothing,
      reason: '重开应用不应退回详情选章前的章节',
    );

    // 先用底栏「上一章」离开第三章，再从详情再次选择同一个第三章：
    // 即使初始章索引未变化，重复指令也必须把阅读器拉回第三章。
    await _tapText(tester, '上一章');
    expect(
      find.textContaining(_chapterTwoSnippet, findRichText: true),
      findsWidgets,
      reason: '上一章应切到第二章',
    );
    expect(reopened.progressForId(book.id)?.chapterIndex, 1);

    await _tapFinder(tester, find.byTooltip('查看书籍详情'));
    expect(find.byType(BookDetailPage), findsOneWidget);
    await _tapText(tester, '查看目录');
    await _tapText(tester, _chapters[2].title);
    expect(find.byType(BookDetailPage), findsNothing);
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(
      find.textContaining(_chapterThreeSnippet, findRichText: true),
      findsWidgets,
      reason: '同一章重复从详情选择仍应跳回该章',
    );
    expect(
      find.textContaining(_chapterTwoSnippet, findRichText: true),
      findsNothing,
      reason: '重复选章后不应停留在上一章',
    );
    expect(reopened.progressForId(book.id)?.chapterIndex, 2);

    // 不选章、点「继续阅读」只回到原阅读路由，不重新下发章节指令。
    await _tapFinder(tester, find.byTooltip('查看书籍详情'));
    expect(find.byType(BookDetailPage), findsOneWidget);
    await _tapText(tester, '继续阅读');
    expect(find.byType(BookDetailPage), findsNothing);
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(
      find.textContaining(_chapterThreeSnippet, findRichText: true),
      findsWidgets,
      reason: '继续阅读普通返回应保持当前章节',
    );
    expect(reopened.progressForId(book.id)?.chapterIndex, 2);
  });

  testWidgets('试读书：阅读器→详情→选另一章返回即跳到所选章并保留试读；加入并返回后入架进度为所选章', (tester) async {
    final harness = await _pumpShell(
      tester,
      sources: [_textSource, _discoverSource],
    );
    final controller = harness.controller;

    await _searchAndOpenDetail(tester, harness);
    await _tapText(tester, '阅读');
    final trialId = controller.trialSession?.bookId;
    expect(trialId, isNotNull, reason: '详情主按钮应开启试读');
    expect(trialId, BookshelfBook.networkId(_shelfSourceUrl, _target.bookUrl));
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(find.byTooltip('返回来处'), findsOneWidget);
    expect(
      find.textContaining(_chapterOneSnippet, findRichText: true),
      findsWidgets,
      reason: '未指定章节时试读从第一章开始',
    );

    // 试读中打开详情并选择第三章：返回同一试读路由并实际跳到第三章。
    await _tapFinder(tester, find.byTooltip('查看书籍详情'));
    expect(find.byType(BookDetailPage), findsOneWidget);
    await _tapText(tester, '查看目录');
    await _tapText(tester, _chapters[2].title);
    expect(
      find.byType(BookDetailPage),
      findsNothing,
      reason: '试读详情选章后应弹回试读阅读路由',
    );
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(
      find.textContaining(_chapterThreeSnippet, findRichText: true),
      findsWidgets,
      reason: '试读中详情选第三章也应实际跳到第三章',
    );
    expect(
      find.textContaining(_chapterOneSnippet, findRichText: true),
      findsNothing,
      reason: '试读跳转后不应仍停在第一章',
    );
    expect(controller.trialSession?.bookId, trialId, reason: '详情选章后试读会话应保留');
    expect(controller.isTrialBook(trialId!), isTrue);
    expect(controller.isInShelf(trialId), isFalse, reason: '试读选章不应自动入架');
    expect(controller.progressForId(trialId)?.chapterIndex, 2);

    // 退出试读并加入书架：回到来处详情，入架进度与详情状态跟随所选第三章。
    await _systemBack(tester);
    expect(find.text(_trialDialogTitle), findsOneWidget);
    await _tapText(tester, '加入并返回');
    expect(
      find.byType(BookDetailPage),
      findsOneWidget,
      reason: '试读加入并返回应回到打开试读前的详情页',
    );
    expect(controller.trialSession, isNull);
    expect(controller.isInShelf(trialId), isTrue);
    expect(
      controller.progressForId(trialId)?.chapterIndex,
      2,
      reason: '加入书架应保留试读时所选的第三章进度',
    );
    expect(find.widgetWithText(OutlinedButton, '已在书架'), findsOneWidget);
    expect(find.text('继续阅读'), findsOneWidget);
  });

  testWidgets('图文来源：壳层分派 ImageReaderPage，阅读器→详情选另一章实际跳转，同一章重复指令仍回到该章', (
    tester,
  ) async {
    final harness = await _pumpShell(
      tester,
      sources: [_textSource, _imageSource, _discoverSource],
    );
    final controller = harness.controller;
    expect(await controller.addBook(_imageBook), isTrue);
    await tester.pumpAndSettle();

    await _tapFinder(tester, find.text(_imageBook.title).first);
    expect(
      find.byType(ImageReaderPage),
      findsOneWidget,
      reason: '真实 bookSourceType 为图文时壳层应分派到 ImageReaderPage',
    );
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(
      find.textContaining(_imageTexts[0]),
      findsWidgets,
      reason: '图文阅读页应显示第一章块内容',
    );

    await _tapFinder(tester, find.byTooltip('更多'));
    await _tapText(tester, '书籍详情');
    expect(find.byType(BookDetailPage), findsOneWidget);
    await _tapText(tester, '查看目录');
    await _tapText(tester, _imageChapters[2].title);
    expect(find.byType(BookDetailPage), findsNothing);
    expect(find.byType(ImageReaderPage), findsOneWidget);
    expect(
      find.textContaining(_imageTexts[2]),
      findsWidgets,
      reason: '图文阅读器经详情选章后应实际跳到第三章',
    );
    expect(
      find.textContaining(_imageTexts[0]),
      findsNothing,
      reason: '图文跳转后不应仍停在第一章',
    );
    expect(controller.progressForId(_imageBook.id)?.chapterIndex, 2);

    await _tapText(tester, '上一章');
    expect(
      find.textContaining(_imageTexts[1]),
      findsWidgets,
      reason: '图文底栏「上一章」应切到第二章',
    );
    expect(controller.progressForId(_imageBook.id)?.chapterIndex, 1);

    await _tapFinder(tester, find.byTooltip('更多'));
    await _tapText(tester, '书籍详情');
    expect(find.byType(BookDetailPage), findsOneWidget);
    await _tapText(tester, '查看目录');
    await _tapText(tester, _imageChapters[2].title);
    expect(find.byType(BookDetailPage), findsNothing);
    expect(find.byType(ImageReaderPage), findsOneWidget);
    expect(
      find.textContaining(_imageTexts[2]),
      findsWidgets,
      reason: '图文模式同一章重复从详情选择仍应跳回第三章',
    );
    expect(
      find.textContaining(_imageTexts[1]),
      findsNothing,
      reason: '图文模式重复选章后不应停留在第二章',
    );
    expect(controller.progressForId(_imageBook.id)?.chapterIndex, 2);
  });
}
