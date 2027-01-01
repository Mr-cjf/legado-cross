import 'dart:async' show Completer;
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/book_source_repository.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/impl/in_memory_book_source_repository.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';
import 'package:legado_cross/features/reader/presentation/category_book_list.dart';
import 'package:legado_cross/features/reader/presentation/discover_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/parser/parser_test_support.dart';
import '../../support/modu_tuku_fixture.dart';

BookSource _source(
  String name,
  String url,
  String explore, {
  String group = '测试',
  bool enabled = true,
  bool enabledExplore = true,
  int type = 0,
}) => BookSource.fromJson({
  'bookSourceName': name,
  'bookSourceUrl': url,
  'bookSourceGroup': group,
  'bookSourceType': type,
  'enabled': enabled,
  'enabledExplore': enabledExplore,
  'searchUrl': '/search?q={{key}}',
  'ruleSearch': {'bookList': 'rows'},
  'exploreUrl': explore,
  'ruleExplore': {
    'bookList': 'rows',
    'name': 'name',
    'author': 'author',
    'intro': 'intro',
    'lastChapter': 'last',
    'bookUrl': 'url',
  },
});

SourceParser _parser(FakeSourceHttpClient client) => SourceParser(
  httpClient: client,
  ruleEngine: FakeRuleEngine((request) {
    return switch (request.rule) {
      'rows' => many(request.content == 'empty' ? [] : ['row']),
      'name' => one('发现的书'),
      'author' => one('测试作者'),
      'intro' => one('测试简介'),
      'last' => one('末章'),
      'url' => one('/books/1'),
      _ => many([]),
    };
  }),
);

Future<void> _pumpPage(
  WidgetTester tester, {
  required BookSourceRepository repository,
  required FakeSourceHttpClient client,
  SourceParser? parser,
  Size size = const Size(390, 1050),
  EdgeInsets safeArea = EdgeInsets.zero,
  String? initialSourceUrl,
  int discoverJumpRevision = 0,
  int sourcesRevision = 0,
  bool staticExternalSources = false,
  ParserRetryPolicy exploreRetryPolicy = exploreParserRetryPolicy,
  void Function(SearchBook, BookSource)? onOpenBook,
  ValueChanged<BookSource>? onSearchSource,
  VoidCallback? onManageSources,
  bool settle = true,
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
          data: media.copyWith(padding: safeArea, viewPadding: safeArea),
          child: child!,
        );
      },
      home: Scaffold(
        body: DiscoverPage(
          repository: repository,
          parser: parser ?? _parser(client),
          initialSourceUrl: initialSourceUrl,
          discoverJumpRevision: discoverJumpRevision,
          sourcesRevision: sourcesRevision,
          staticExternalSources: staticExternalSources,
          exploreRetryPolicy: exploreRetryPolicy,
          onOpenBook: onOpenBook ?? (_, _) {},
          onSearchSource: onSearchSource,
          onManageSources: onManageSources,
        ),
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

SourceParser _multiParser(FakeSourceHttpClient client, {int count = 20}) =>
    SourceParser(
      httpClient: client,
      ruleEngine: FakeRuleEngine((request) {
        final offset = request.content == 'two' ? count : 0;
        final items = [for (var i = 0; i < count; i++) 'row${offset + i}'];
        return switch (request.rule) {
          'rows' => many(items),
          'name' => one('书${request.content}'),
          'author' => one('测试作者'),
          'intro' => one('测试简介'),
          'last' => one('末章'),
          'url' => one('/books/${request.content}'),
          _ => many([]),
        };
      }),
    );

Finder _choice(String name) => find.widgetWithText(OutlinedButton, name);

Finder _sourceHeading(String name) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label.startsWith('$name，'),
);

Finder _action(String label) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label == label,
);

Finder _tip(String message) => find.byWidgetPredicate(
  (widget) => widget is Tooltip && widget.message == message,
);

FocusNode _resultFocus(WidgetTester tester) => tester
    .widget<Focus>(
      find.byWidgetPredicate(
        (widget) => widget is Focus && widget.focusNode?.debugLabel == '书单标题',
      ),
    )
    .focusNode!;

Future<void> _scrollResultsToBottom(WidgetTester tester) async {
  final scrollable = find
      .descendant(
        of: find.byType(CategoryBookList),
        matching: find.byType(Scrollable),
      )
      .first;
  final position = tester.state<ScrollableState>(scrollable).position;
  for (var i = 0; i < 20; i++) {
    final before = position.pixels;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    if ((position.pixels - before).abs() < 0.5 &&
        position.pixels >= position.maxScrollExtent - 0.5) {
      break;
    }
  }
}

Future<void> _scrollResultsToTop(WidgetTester tester) async {
  final scrollable = find
      .descendant(
        of: find.byType(CategoryBookList),
        matching: find.byType(Scrollable),
      )
      .first;
  final position = tester.state<ScrollableState>(scrollable).position;
  for (var i = 0; i < 20; i++) {
    final before = position.pixels;
    position.jumpTo(position.minScrollExtent);
    await tester.pumpAndSettle();
    if ((position.pixels - before).abs() < 0.5 &&
        position.pixels <= position.minScrollExtent + 0.5) {
      break;
    }
  }
}

class _RetryRepository extends InMemoryBookSourceRepository {
  _RetryRepository({required super.initialSources});

  var reads = 0;

  @override
  Future<List<BookSource>> getAll() async {
    if (++reads == 1) throw StateError('read failed');
    return super.getAll();
  }
}

class _CountingRepository extends InMemoryBookSourceRepository {
  _CountingRepository({required super.initialSources});

  var reads = 0;

  @override
  Future<List<BookSource>> getAll() async {
    reads++;
    return super.getAll();
  }
}

class _DelayedFirstRequestClient extends FakeSourceHttpClient {
  _DelayedFirstRequestClient(super.routes);

  final firstResponse = Completer<SourceResponse>();

  @override
  Future<SourceResponse> send(SourceRequest request) {
    if (requests.isNotEmpty) return super.send(request);
    requests.add(request);
    return firstResponse.future;
  }
}

void main() {
  testWidgets('独立展开书源、按名称和分组筛选，返回还原分类焦点', (tester) async {
    final first = _source(
      '甲书源',
      'https://first.test',
      '[{"title":"人文","url":"/history"},'
          '{"title":"随笔","url":"/notes"},'
          '{"title":"新书","url":"/new"}]',
      group: '文学',
    );
    final second = _source(
      '乙书源',
      'https://second.test',
      '[{"title":"科学","url":"/science"}]',
      group: '知识，精选',
      enabled: false,
    );
    final disabled = _source(
      '关闭发现',
      'https://disabled.test',
      '[{"title":"不出现","url":"/a"}]',
      enabledExplore: false,
    );
    final client = FakeSourceHttpClient({'https://second.test/science': 'one'});
    final opened = <(SearchBook, BookSource)>[];
    final searched = <BookSource>[];
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(
        initialSources: [first, second, disabled],
      ),
      client: client,
      onOpenBook: (book, source) => opened.add((book, source)),
      onSearchSource: searched.add,
    );

    expect(find.text('2 / 2 个发现书源'), findsOneWidget);
    expect(_sourceHeading(disabled.bookSourceName), findsNothing);
    expect(_choice('人文'), findsOneWidget);
    expect(
      tester.getTopLeft(_choice('人文')).dy,
      tester.getTopLeft(_choice('新书')).dy,
    );
    expect(_choice('科学'), findsNothing);
    await tester.tap(_sourceHeading('乙书源'));
    await tester.pumpAndSettle();
    expect(_choice('人文'), findsOneWidget);
    expect(_choice('科学'), findsOneWidget);
    expect(
      tester.getSize(_sourceHeading('乙书源')).height,
      greaterThanOrEqualTo(44),
    );
    expect(tester.getSize(_choice('科学')).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(_choice('科学')).width, greaterThanOrEqualTo(44));

    await tester.tap(_action('在这个书源里搜书'));
    expect(searched, [first]);

    await tester.tap(find.text('全部分组'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('知识').last);
    await tester.pumpAndSettle();
    expect(_sourceHeading('甲书源'), findsNothing);
    expect(find.text('1 / 2 个发现书源'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '乙');
    await tester.pumpAndSettle();
    await tester.tap(_choice('科学'));
    await tester.pumpAndSettle();
    expect(find.byType(CategoryBookList), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('发现的书'), findsWidgets);

    await tester.tap(_action('详情链接 · https://second.test/books/1'));
    final (book, source) = opened.single;
    expect(source, same(second));
    expect(book.origin, second.bookSourceUrl);
    expect(book.author, '测试作者');
    expect(book.intro, '测试简介');
    expect(book.lastChapter, '末章');

    await tester.tap(_action('书源目录'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '乙',
    );
    expect(
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .value,
      '知识',
    );
    expect(
      tester.widget<OutlinedButton>(_choice('科学')).focusNode!.hasPrimaryFocus,
      isTrue,
    );
    await tester.tap(_choice('科学'));
    await tester.pumpAndSettle();
    expect(client.requests.map((request) => request.url), [
      'https://second.test/science',
    ]);
  });

  testWidgets('静态提取脚本的标题、普通链接、维护按钮和动态地址', (tester) async {
    final semantics = tester.ensureSemantics();
    final source = _source(
      '脚本源',
      'https://script.test',
      "<js>G('书单分区');B('月榜','/list-{{page}}');"
          "W('维护','java.toast(1)');B('动态地址','@js:makeUrl()');</js>",
    );
    final client = FakeSourceHttpClient({'https://script.test/list-1': 'one'});
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
    );

    expect(find.semantics.byLabel('书单分区'), findsOne);
    final heading = tester.getSemantics(find.text('书单分区'));
    expect(heading.flagsCollection.isHeader, isTrue);
    expect(_choice('书单分区'), findsNothing);
    expect(tester.widget<OutlinedButton>(_choice('维护')).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(_choice('动态地址')).onPressed, isNull);
    expect(_tip('此维护操作需要脚本支持。'), findsOneWidget);
    expect(_tip('此分类地址需要动态脚本。'), findsOneWidget);
    expect(find.semantics.byLabel('维护，此维护操作需要脚本支持。'), findsOne);
    expect(find.semantics.byLabel('动态地址，此分类地址需要动态脚本。'), findsOne);
    final maintenance = tester.getSemantics(_choice('维护'));
    expect(maintenance.flagsCollection.isButton, isTrue);
    expect(maintenance.flagsCollection.isEnabled, Tristate.isFalse);
    expect(
      maintenance.getSemanticsData().hasAction(SemanticsAction.tap),
      isFalse,
    );
    expect(find.semantics.byLabel('脚本源，测试 · 3 个入口'), findsOne);
    await tester.tap(_choice('维护'), warnIfMissed: false);
    await tester.tap(_choice('动态地址'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(client.requests, isEmpty);
    expect(tester.takeException(), isNull);

    await tester.tap(_choice('月榜'));
    await tester.pumpAndSettle();
    expect(find.text('发现的书'), findsWidgets);
    expect(client.requests.single.url, 'https://script.test/list-1');
    await tester.tap(_action('书源目录'));
    await tester.pumpAndSettle();
    final category = tester.getSemantics(_choice('月榜'));
    expect(category.flagsCollection.isSelected, Tristate.isTrue);
    semantics.dispose();
  });

  testWidgets('图库的状态切换优先保留地区并从首个题材的第 1 页读取', (tester) async {
    final source = _source(
      '图库',
      'https://comics.test',
      '['
          '{"title":"连载中"},'
          '{"title":"山野-华语","url":"/region2/tag1/status1/{{page}}"},'
          '{"title":"都市-华语","url":"/region2/tag2/status1/{{page}}"},'
          '{"title":"已完结"},'
          '{"title":"全部-日韩","url":"/region3/tag0/status2/{{page}}"},'
          '{"title":"全部-华语","url":"/region2/tag0/status2/{{page}}"},'
          '{"title":"都市-华语","url":"/region2/tag2/status2/{{page}}"}'
          ']',
      type: 2,
    );
    final client = FakeSourceHttpClient({
      'https://comics.test/region2/tag1/status1/1': 'one',
      'https://comics.test/region2/tag0/status2/1': 'one',
      'https://comics.test/region3/tag0/status2/1': 'one',
    });
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
    );
    await tester.tap(_choice('山野-华语'));
    await tester.pumpAndSettle();
    expect(find.text('2 个状态 · 2 个地区 · 3 种题材 · 5 个组合'), findsOneWidget);
    expect(find.textContaining('第 1 页'), findsOneWidget);
    await tester.tap(_choice('已完结'));
    await tester.pumpAndSettle();
    expect(find.text('全部-华语'), findsOneWidget);
    expect(
      client.requests.last.url,
      'https://comics.test/region2/tag0/status2/1',
    );
    await tester.tap(_choice('日韩'));
    await tester.pumpAndSettle();
    expect(find.text('全部-日韩'), findsOneWidget);
    expect(
      client.requests.last.url,
      'https://comics.test/region3/tag0/status2/1',
    );
    await tester.tap(_action('书源目录'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<OutlinedButton>(_choice('山野-华语'))
          .focusNode!
          .hasPrimaryFocus,
      isTrue,
    );
  });

  testWidgets('内容宽度 760 两侧切换单栏和双栏，保留当前书单', (tester) async {
    final source = _source(
      '断点源',
      'https://layout.test',
      '[{"title":"分类","url":"/list"}]',
    );
    final client = FakeSourceHttpClient({'https://layout.test/list': 'one'});
    // 断点按内容宽度 C = min(窗口宽, 1416) - 2 * inset 判断（visual-spec §4）。
    // 窗口宽 600–1199 时 inset = 30：窗口 821 → C=761（双栏），窗口 820 → C=760（单栏）。
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
      size: const Size(821, 1050),
    );
    await tester.tap(_choice('分类'));
    await tester.pumpAndSettle();
    expect(_sourceHeading('断点源'), findsOneWidget);
    expect(find.byType(CategoryBookList), findsOneWidget);
    expect(_action('书源目录'), findsNothing);

    for (final width in [820.0, 819.0]) {
      tester.view.physicalSize = Size(width, 1050);
      await tester.pumpAndSettle();
      expect(_sourceHeading('断点源'), findsNothing);
      expect(_action('书源目录'), findsOneWidget);
      expect(find.byType(CategoryBookList), findsOneWidget);
      expect(find.text('发现的书'), findsWidgets);
    }
    await tester.tap(_action('书源目录'));
    await tester.pumpAndSettle();
    expect(_choice('分类'), findsOneWidget);
    expect(find.byType(CategoryBookList), findsNothing);

    tester.view.physicalSize = const Size(821, 1050);
    await tester.pumpAndSettle();
    expect(_choice('分类'), findsOneWidget);
    expect(find.byType(CategoryBookList), findsOneWidget);
    expect(client.requests, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽版按分类布局权重排版，窄版入口三列且分组项独占一行', (tester) async {
    final source = _source(
      '布局源',
      'https://weights.test',
      '['
          '{"title":"分组标题"},'
          '{"title":"甲","url":"/a","style":{"layout_flexBasisPercent":0.25}},'
          '{"title":"乙","url":"/b","style":{"layout_flexBasisPercent":0.25}},'
          '{"title":"丙","url":"/c","style":{"layout_flexBasisPercent":0.25}},'
          '{"title":"丁","url":"/d","style":{"layout_flexBasisPercent":0.25}},'
          '{"title":"戊","url":"/e","style":{"layout_flexBasisPercent":0.2,"layout_flexGrow":0}},'
          '{"title":"己","url":"/f","style":{"layout_flexBasisPercent":0.2,"layout_flexGrow":2}},'
          '{"title":"独占一行","url":"/g","style":{"layout_wrapBefore":true}}'
          ']',
    );
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: FakeSourceHttpClient({}),
      size: const Size(1216, 1050),
    );

    Rect entry(String label) => tester.getRect(_choice(label));

    final width = entry('独占一行').width;
    expect(entry('甲').width, closeTo((width - 3 * 6) / 4, .001));
    expect(entry('甲').top, entry('丁').top);
    expect(entry('戊').top, entry('己').top);
    expect(entry('戊').width, closeTo(width * .2 - 6 * .8, .001));
    expect(entry('戊').width + 6 + entry('己').width, closeTo(width, .001));
    expect(entry('独占一行').top, greaterThan(entry('己').top));
    expect(tester.getRect(find.text('分组标题')).bottom, lessThan(entry('甲').top));

    tester.view.physicalSize = const Size(760, 1050);
    await tester.pumpAndSettle();
    expect(entry('甲').top, entry('丙').top);
    expect(entry('丁').top, greaterThan(entry('丙').top));
    expect(entry('甲').width, closeTo(entry('丁').width, .001));
    expect(entry('独占一行').width, greaterThan(entry('甲').width));
  });

  testWidgets('目录重试保留指定书源，书单重试保留分类并能从空态返回', (tester) async {
    const url = 'https://retry.test';
    final first = _source(
      '甲源',
      'https://one.test',
      '[{"title":"甲类","url":"/list"}]',
    );
    final target = _source('目标源', url, '[{"title":"待重试","url":"/list"}]');
    final client = FakeSourceHttpClient({});
    final repository = _RetryRepository(initialSources: [first, target]);
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      initialSourceUrl: url,
    );

    expect(find.text('发现书源读取失败'), findsOneWidget);
    await tester.tap(_action('重试'));
    await tester.pumpAndSettle();
    expect(repository.reads, 2);
    expect(_choice('甲类'), findsNothing);
    await tester.tap(_choice('待重试'));
    await tester.pumpAndSettle();
    expect(find.text('加载失败'), findsOneWidget);

    client.routes['$url/list'] = 'empty';
    await tester.tap(_action('重试'));
    await tester.pumpAndSettle();
    expect(find.text('这一格，暂时留白'), findsOneWidget);
    expect(client.requests.map((request) => request.url), [
      '$url/list',
      '$url/list',
    ]);
    await tester.tap(_action('返回书源目录'));
    await tester.pumpAndSettle();
    expect(_choice('待重试'), findsOneWidget);
  });

  testWidgets('目录无源时可打开管理，有源无匹配时可清除筛选', (tester) async {
    final repository = InMemoryBookSourceRepository();
    final client = FakeSourceHttpClient({});
    var managed = 0;
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      onManageSources: () => managed++,
    );
    expect(find.text('还没有可展示的发现书源'), findsOneWidget);
    await tester.tap(_action('管理书源'));
    expect(managed, 1);

    final source = _source(
      '书屋',
      'https://source.test',
      '[{"title":"文学","url":"/list"}]',
    );
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
    );
    expect(find.text('1 / 1 个发现书源'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '无匹配');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的书源'), findsOneWidget);
    expect(find.textContaining('个发现书源'), findsNothing);
    expect(_action('清除筛选'), findsOneWidget);
    await tester.tap(_action('清除筛选'));
    await tester.pumpAndSettle();
    expect(_choice('文学'), findsOneWidget);
    expect(find.text('1 / 1 个发现书源'), findsOneWidget);
    expect(find.text('没有匹配的书源'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('双栏重复激活已选分类聚焦已有结果，不重拉、不丢页码和滚动', (tester) async {
    final source = _source(
      '分页源',
      'https://pager.test',
      '[{"title":"分类","url":"/list-{{page}}"}]',
      type: 2,
    );
    final client = FakeSourceHttpClient({
      'https://pager.test/list-1': 'one',
      'https://pager.test/list-2': 'two',
    });
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
      parser: _multiParser(client),
      size: const Size(821, 400),
    );
    await tester.tap(_choice('分类'));
    await tester.pumpAndSettle();
    expect(client.requests.map((request) => request.url), [
      'https://pager.test/list-1',
    ]);

    final results = find.descendant(
      of: find.byType(CategoryBookList),
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(results.first).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(_action('下一页'));
    await tester.pumpAndSettle();
    expect(client.requests.map((request) => request.url), [
      'https://pager.test/list-1',
      'https://pager.test/list-2',
    ]);
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.textContaining('第 2 页'), findsOneWidget);

    position.jumpTo(180);
    await tester.pumpAndSettle();
    expect(position.pixels, 180);

    await tester.tap(_choice('分类'));
    await tester.pumpAndSettle();
    expect(_resultFocus(tester).hasPrimaryFocus, isTrue);
    expect(position.pixels, 180);
    expect(client.requests, hasLength(2));
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.textContaining('第 2 页'), findsOneWidget);
    position.jumpTo(180);
    await tester.pumpAndSettle();

    final button = tester.widget<OutlinedButton>(_choice('分类'));
    button.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    expect(button.focusNode!.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(_resultFocus(tester).hasPrimaryFocus, isTrue);
    expect(position.pixels, 180);
    expect(client.requests, hasLength(2));
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.textContaining('第 2 页'), findsOneWidget);
  });

  testWidgets('图库分类选择器键盘切换后焦点留在选中按钮，指针切换不抢焦点', (tester) async {
    final source = _source(
      '图库',
      'https://comics.test',
      '['
          '{"title":"连载中"},'
          '{"title":"山野-华语","url":"/region2/tag1/status1/{{page}}"},'
          '{"title":"都市-华语","url":"/region2/tag2/status1/{{page}}"},'
          '{"title":"已完结"},'
          '{"title":"全部-日韩","url":"/region3/tag0/status2/{{page}}"},'
          '{"title":"全部-华语","url":"/region2/tag0/status2/{{page}}"},'
          '{"title":"都市-华语","url":"/region2/tag2/status2/{{page}}"}'
          ']',
      type: 2,
    );
    final client = FakeSourceHttpClient({
      'https://comics.test/region2/tag1/status1/1': 'one',
      'https://comics.test/region2/tag2/status1/1': 'one',
      'https://comics.test/region2/tag0/status2/1': 'one',
      'https://comics.test/region3/tag0/status2/1': 'one',
    });
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
    );
    await tester.tap(_choice('山野-华语'));
    await tester.pumpAndSettle();
    expect(
      client.requests.single.url,
      'https://comics.test/region2/tag1/status1/1',
    );

    Future<FocusNode> focusPill(OutlinedButton button) async {
      button.focusNode!.requestFocus();
      await tester.pump();
      return button.focusNode!;
    }

    final genre = tester.widget<OutlinedButton>(_choice('都市'));
    expect((await focusPill(genre)).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      client.requests.last.url,
      'https://comics.test/region2/tag2/status1/1',
    );
    expect(
      tester.widget<OutlinedButton>(_choice('都市')).focusNode!.hasPrimaryFocus,
      isTrue,
    );

    final status = tester.widget<OutlinedButton>(_choice('已完结'));
    expect((await focusPill(status)).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      client.requests.last.url,
      'https://comics.test/region2/tag0/status2/1',
    );
    expect(
      tester.widget<OutlinedButton>(_choice('已完结')).focusNode!.hasPrimaryFocus,
      isTrue,
    );

    final region = tester.widget<OutlinedButton>(_choice('日韩'));
    expect((await focusPill(region)).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      client.requests.last.url,
      'https://comics.test/region3/tag0/status2/1',
    );
    expect(
      tester.widget<OutlinedButton>(_choice('日韩')).focusNode!.hasPrimaryFocus,
      isTrue,
    );

    await tester.tap(_choice('华语'));
    await tester.pumpAndSettle();
    expect(
      client.requests.last.url,
      'https://comics.test/region2/tag0/status2/1',
    );
    expect(_resultFocus(tester).hasPrimaryFocus, isFalse);
  });

  testWidgets('静态外部开关默认关闭，保留域名书源仍按联网书单处理', (tester) async {
    final source = _source(
      '留白书局',
      'https://liubai.invalid',
      '[{"title":"编辑推荐"},{"title":"最新上架","url":"/explore/latest"}]',
      group: '随笔',
    );
    final client = FakeSourceHttpClient({
      'https://liubai.invalid/explore/latest': 'one',
    });
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
    );
    await tester.tap(_choice('最新上架'));
    await tester.pumpAndSettle();
    expect(client.requests.single.url, 'https://liubai.invalid/explore/latest');
    expect(find.text('发现的书'), findsWidgets);
    expect(find.text('入口已记录，尚未连接书源'), findsNothing);
  });

  testWidgets('外部静态源展示静态分类但不联网，可返回并在宽窄屏切换其它源', (tester) async {
    final external = _source(
      '留白书局',
      'https://liubai.invalid',
      '[{"title":"编辑推荐"},{"title":"最新上架","url":"/explore/latest"}]',
      group: '随笔',
    );
    final online = _source(
      '联网源',
      'https://online.test',
      '[{"title":"文学","url":"/list"}]',
    );
    final client = FakeSourceHttpClient({'https://online.test/list': 'one'});
    var managed = 0;
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(
        initialSources: [external, online],
      ),
      client: client,
      initialSourceUrl: 'https://liubai.invalid',
      staticExternalSources: true,
      onManageSources: () => managed++,
    );
    expect(_choice('最新上架'), findsOneWidget);
    await tester.tap(_choice('最新上架'));
    await tester.pumpAndSettle();
    expect(find.text('入口已记录，尚未连接书源'), findsOneWidget);
    expect(find.textContaining('来自你导入的静态配置'), findsOneWidget);
    expect(find.byType(CategoryBookList), findsNothing);
    expect(client.requests, isEmpty);
    expect(find.text('发现的书'), findsNothing);

    await tester.tap(_action('书源目录'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<OutlinedButton>(_choice('最新上架')).focusNode!.hasPrimaryFocus,
      isTrue,
    );
    await tester.tap(_sourceHeading('联网源'));
    await tester.pumpAndSettle();
    await tester.tap(_choice('文学'));
    await tester.pumpAndSettle();
    expect(client.requests.single.url, 'https://online.test/list');
    expect(find.text('发现的书'), findsWidgets);

    tester.view.physicalSize = const Size(821, 1050);
    await tester.pumpAndSettle();
    expect(_choice('最新上架'), findsOneWidget);
    await tester.tap(_choice('最新上架'));
    await tester.pumpAndSettle();
    expect(find.text('入口已记录，尚未连接书源'), findsOneWidget);
    expect(find.byType(CategoryBookList), findsNothing);
    expect(_resultFocus(tester).hasPrimaryFocus, isTrue);
    expect(client.requests, hasLength(1));
    await tester.tap(_choice('文学'));
    await tester.pumpAndSettle();
    expect(find.text('发现的书'), findsWidgets);
    expect(
      client.requests.map((request) => request.url).last,
      'https://online.test/list',
    );
    expect(client.requests, hasLength(2));

    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(),
      client: client,
      staticExternalSources: true,
      onManageSources: () => managed++,
    );
    expect(find.text('还没有可展示的发现书源'), findsOneWidget);
    await tester.tap(_action('管理书源'));
    expect(managed, 1);
  });

  testWidgets('文本发现首批不足一屏时自动追加，拖拽可看到全部八本且不重复请求', (tester) async {
    final source = _source(
      '文本发现',
      'https://text.test',
      '[{"title":"编辑推荐","url":"/list-{{page}}"}]',
    );
    final client = FakeSourceHttpClient({
      'https://text.test/list-1': 'one',
      'https://text.test/list-2': 'empty',
    });
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
      parser: _multiParser(client, count: 8),
      size: const Size(390, 801),
    );
    await tester.tap(_choice('编辑推荐'));
    await tester.pumpAndSettle();

    final list = find.byType(CategoryBookList);
    Finder row(int index) => find.byKey(
      ValueKey<(String, String, String)>((
        'https://text.test/books/row$index',
        '',
        '',
      )),
    );
    List<String?> requested() =>
        client.requests.map((request) => request.url).toList();

    final position = tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position;

    // 首批 3 本时尾部在 160 像素阈值内但内容仅略超出视口；应自动追加到第 6 本。
    expect(requested(), ['https://text.test/list-1']);
    expect(position.maxScrollExtent, greaterThan(160));
    expect(row(3), findsOneWidget);
    expect(row(7), findsNothing);

    await tester.drag(list, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(row(4), findsOneWidget);
    expect(requested(), ['https://text.test/list-1']);

    await tester.drag(list, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(row(5), findsOneWidget);
    expect(requested(), ['https://text.test/list-1']);

    await tester.drag(list, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(row(6), findsOneWidget);
    expect(requested(), ['https://text.test/list-1']);

    await tester.drag(list, const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(row(7), findsOneWidget);
    expect(find.text('已显示全部 8 本'), findsOneWidget);
    expect(_action('加载更多'), findsNothing);
    expect(requested(), [
      'https://text.test/list-1',
      'https://text.test/list-2',
    ]);

    await tester.drag(list, const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(requested(), [
      'https://text.test/list-1',
      'https://text.test/list-2',
    ]);
  });

  testWidgets('大视口文本发现保留手动追加，加载更多可逐批看到八本', (tester) async {
    final source = _source(
      '文本发现',
      'https://text.test',
      '[{"title":"编辑推荐","url":"/list-{{page}}"}]',
    );
    final client = FakeSourceHttpClient({
      'https://text.test/list-1': 'one',
      'https://text.test/list-2': 'empty',
    });
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
      parser: _multiParser(client, count: 8),
      size: const Size(390, 2000),
    );
    await tester.tap(_choice('编辑推荐'));
    await tester.pumpAndSettle();

    Finder row(int index) => find.byKey(
      ValueKey<(String, String, String)>((
        'https://text.test/books/row$index',
        '',
        '',
      )),
    );
    List<String?> requested() =>
        client.requests.map((request) => request.url).toList();

    expect(find.text('已显示 3 / 8 本（已加载）'), findsOneWidget);
    expect(row(2), findsOneWidget);
    expect(row(3), findsNothing);
    expect(requested(), ['https://text.test/list-1']);
    final more = _action('加载更多');
    expect(tester.getRect(more).bottom, lessThanOrEqualTo(2000));

    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('已显示 6 / 8 本（已加载）'), findsOneWidget);
    expect(row(5), findsOneWidget);
    expect(row(6), findsNothing);
    expect(requested(), ['https://text.test/list-1']);

    await tester.tap(_action('加载更多'));
    await tester.pumpAndSettle();
    expect(find.text('已显示 8 本'), findsOneWidget);
    expect(row(7), findsOneWidget);
    expect(requested(), ['https://text.test/list-1']);

    await tester.tap(_action('加载更多'));
    await tester.pumpAndSettle();
    expect(find.text('已显示全部 8 本'), findsOneWidget);
    expect(_action('加载更多'), findsNothing);
    expect(requested(), [
      'https://text.test/list-1',
      'https://text.test/list-2',
    ]);
  });

  testWidgets('桌面分类 chip 实际命中高度达到 44，边缘命中可点', (tester) async {
    final source = _source(
      '桌面源',
      'https://desktop.test',
      '[{"title":"编辑推荐","url":"/list"}]',
    );
    final client = FakeSourceHttpClient({'https://desktop.test/list': 'one'});
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
      size: const Size(821, 1050),
    );
    final chip = _choice('编辑推荐');
    final rect = tester.getRect(chip);
    expect(rect.height, greaterThanOrEqualTo(44));
    expect(rect.width, greaterThanOrEqualTo(44));
    final target = tester.renderObject(chip);
    for (final y in [rect.top + 1, rect.bottom - 1]) {
      final hit = tester.hitTestOnBinding(Offset(rect.center.dx, y));
      expect(hit.path.any((entry) => entry.target == target), isTrue);
    }
    await tester.tapAt(Offset(rect.center.dx, rect.top + 2));
    await tester.pumpAndSettle();
    expect(client.requests.single.url, 'https://desktop.test/list');
    expect(find.byType(CategoryBookList), findsOneWidget);
  });

  testWidgets('04 真实回放：状态地区题材可用，地址规范一致，分页保留选择且零请求', (tester) async {
    final source = BookSource.fromJson(loadTukuFixture04());
    final network = ReplayNetworkGuard();
    final rules = ReplayRuleGuard();
    final semantics = tester.ensureSemantics();
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: FakeSourceHttpClient(const {}),
      parser: SourceParser(httpClient: network, ruleEngine: rules),
      initialSourceUrl: source.bookSourceUrl,
    );

    final catalogEntry = _choice('恋爱-日本').first;
    await tester.ensureVisible(catalogEntry);
    await tester.pump();
    await tester.tap(catalogEntry);
    await tester.pumpAndSettle();

    bool selected(String label) =>
        tester.getSemantics(_choice(label)).flagsCollection.isSelected ==
        Tristate.isTrue;

    expect(find.text('2 个状态 · 5 个地区 · 13 种题材 · 130 个组合'), findsOneWidget);
    expect(
      find.text('当前地址 · https://www.tuku.cc/comics-region2-tag2-status1-p1/'),
      findsOneWidget,
    );
    expect(find.text('恋爱短篇 二'), findsWidgets);
    expect(find.text('恋爱短篇 三'), findsWidgets);
    expect(find.text('恋爱短篇 四'), findsWidgets);
    expect(selected('连载中'), isTrue);
    expect(selected('日本'), isTrue);
    expect(selected('恋爱'), isTrue);

    await _scrollResultsToBottom(tester);
    await tester.tap(_action('下一页'));
    await tester.pumpAndSettle();
    await _scrollResultsToTop(tester);
    expect(
      find.text('当前地址 · https://www.tuku.cc/comics-region2-tag2-status1-p2/'),
      findsOneWidget,
    );
    expect(find.textContaining('//comics'), findsNothing);
    await _scrollResultsToBottom(tester);
    expect(find.textContaining('第 2 页'), findsOneWidget);
    expect(find.text('和青梅竹马之间不会有恋爱喜剧'), findsWidgets);
    expect(find.text('恋爱短篇 五'), findsWidgets);
    expect(find.text('恋爱短篇 六'), findsWidgets);

    await tester.tap(_action('上一页'));
    await tester.pumpAndSettle();
    await _scrollResultsToTop(tester);
    expect(
      find.text('当前地址 · https://www.tuku.cc/comics-region2-tag2-status1-p1/'),
      findsOneWidget,
    );
    expect(find.textContaining('//comics'), findsNothing);
    expect(selected('连载中'), isTrue);
    expect(selected('日本'), isTrue);
    expect(selected('恋爱'), isTrue);

    await tester.ensureVisible(_choice('已完结'));
    await tester.pump();
    await tester.tap(_choice('已完结'));
    await tester.pumpAndSettle();
    await _scrollResultsToTop(tester);
    expect(
      find.text('当前地址 · https://www.tuku.cc/comics-region2-tag1-status2-p1/'),
      findsOneWidget,
    );
    expect(selected('已完结'), isTrue);
    expect(selected('日本'), isTrue);
    expect(selected('热血'), isTrue);

    await tester.ensureVisible(_choice('连载中'));
    await tester.pump();
    await tester.tap(_choice('连载中'));
    await tester.pumpAndSettle();
    await _scrollResultsToTop(tester);
    expect(
      find.text('当前地址 · https://www.tuku.cc/comics-region2-tag1-status1-p1/'),
      findsOneWidget,
    );
    expect(selected('连载中'), isTrue);
    expect(selected('日本'), isTrue);
    expect(selected('热血'), isTrue);

    await tester.ensureVisible(_choice('港台'));
    await tester.pump();
    await tester.tap(_choice('港台'));
    await tester.pumpAndSettle();
    await _scrollResultsToTop(tester);
    expect(
      find.text('当前地址 · https://www.tuku.cc/comics-region1-tag1-status1-p1/'),
      findsOneWidget,
    );
    expect(selected('连载中'), isTrue);
    expect(selected('港台'), isTrue);
    expect(selected('热血'), isTrue);

    semantics.dispose();
    expect(network.attempts, isEmpty);
    expect(rules.attempts, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图库预览和翻页请求按实际来源地址展开模板，预览省略请求选项', (tester) async {
    const baseUrl = 'https://api.comics.test/feed';
    const firstPage = '$baseUrl/list?page=1&q=%E4%B8%AD%2Fb';
    const secondPage = '$baseUrl/list?page=2&q=%E4%B8%AD%2Fb';
    final querySource = _source(
      '查询图库',
      baseUrl,
      r'[{"title":"分类","url":"{{source . getBookSourceUrl ( )}}/list'
          r'?page={{page}}&q=%E4%B8%AD%2Fb'
          r',{\"headers\":{\"X-Test\":\"preview-private\"}}"}]',
      type: 2,
    ).copyWith(sourceKey: 'local-comics-key');
    final queryClient = FakeSourceHttpClient({
      firstPage: 'one',
      secondPage: 'two',
    });
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [querySource]),
      client: queryClient,
      parser: _multiParser(queryClient, count: 1),
    );
    await tester.tap(_choice('分类'));
    await tester.pumpAndSettle();
    expect(find.text('当前地址 · $firstPage'), findsOneWidget);
    expect(find.textContaining('preview-private'), findsNothing);

    await _scrollResultsToBottom(tester);
    await tester.tap(_action('下一页'));
    await tester.pumpAndSettle();
    await _scrollResultsToTop(tester);
    expect(find.text('当前地址 · $secondPage'), findsOneWidget);

    await _scrollResultsToBottom(tester);
    await tester.tap(_action('上一页'));
    await tester.pumpAndSettle();
    await _scrollResultsToTop(tester);
    expect(find.text('当前地址 · $firstPage'), findsOneWidget);
    expect(queryClient.requests.map((request) => request.url), [
      firstPage,
      secondPage,
      firstPage,
    ]);
    expect(queryClient.requests.map((request) => request.headers['X-Test']), [
      'preview-private',
      'preview-private',
      'preview-private',
    ]);
  });

  testWidgets('未命名分类的未知模板只显示书单失败提示', (tester) async {
    final source = _source(
      '分类图库',
      'https://comics.test',
      '[{"url":"/list/{{java.privateCategory()}}?page={{page}}"}]',
      type: 2,
    );
    final client = FakeSourceHttpClient(const {});
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
    );

    expect(find.textContaining('privateCategory'), findsNothing);
    await tester.tap(_choice('未命名分类'));
    await tester.pumpAndSettle();

    expect(find.text('无法读取书单，请检查此书源的发现规则。'), findsOneWidget);
    expect(find.textContaining('当前地址'), findsNothing);
    expect(
      find.textContaining('privateCategory', skipOffstage: false),
      findsNothing,
    );
    expect(client.requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('普通文本源不显示图库地址，模板查询与编码保持不变', (tester) async {
    final textSource = _source(
      '普通源',
      'https://text.test',
      '[{"title":"列表","url":"/list?page={{page}}&q=%E4%B8%AD"}]',
    );
    final textClient = FakeSourceHttpClient({
      'https://text.test/list?page=1&q=%E4%B8%AD': 'empty',
    });
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [textSource]),
      client: textClient,
    );
    await tester.tap(_choice('列表'));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前地址'), findsNothing);
    expect(find.text('这一格，暂时留白'), findsOneWidget);
    expect(
      textClient.requests.single.url,
      'https://text.test/list?page=1&q=%E4%B8%AD',
    );
  });

  testWidgets('显式跳转序号重选同源并消费一次，普通重建与刷新保留手动选择', (tester) async {
    const aUrl = 'https://a.test';
    const bUrl = 'https://b.test';
    const cUrl = 'https://c.test';
    final a = _source('甲源', aUrl, '[{"title":"甲类","url":"/a"}]');
    final b = _source('乙源', bUrl, '[{"title":"乙类","url":"/b"}]');
    final c = _source('丙源', cUrl, '[{"title":"丙类","url":"/c"}]');
    final client = FakeSourceHttpClient({
      '$aUrl/a': 'one',
      '$bUrl/b': 'one',
      '$cUrl/c': 'one',
    });
    final parser = _parser(client);
    final repository = _CountingRepository(initialSources: [a, b]);
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: aUrl,
    );
    expect(repository.reads, 1);
    expect(_choice('甲类'), findsOneWidget);
    expect(_choice('乙类'), findsNothing);

    await tester.tap(_sourceHeading('甲源'));
    await tester.pumpAndSettle();
    expect(_choice('甲类'), findsNothing);

    await tester.tap(_sourceHeading('乙源'));
    await tester.pumpAndSettle();
    await tester.tap(_choice('乙类'));
    await tester.pumpAndSettle();
    expect(find.byType(CategoryBookList), findsOneWidget);
    expect(client.requests.map((request) => request.url), ['$bUrl/b']);

    // 相同 initialSourceUrl 的新序号视为新的显式目标，直接选用已有源，不重读仓库。
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: aUrl,
      discoverJumpRevision: 1,
    );
    expect(repository.reads, 1);
    expect(_choice('甲类'), findsOneWidget);
    expect(find.byType(CategoryBookList), findsNothing);
    expect(find.text('选择一个书源分类查看书单。'), findsOneWidget);
    expect(client.requests.map((request) => request.url), ['$bUrl/b']);

    await tester.tap(_sourceHeading('甲源'));
    await tester.pumpAndSettle();
    expect(_choice('甲类'), findsNothing);
    // 定向进入只展开目标书源：乙源已收起，需要时再展开。
    await tester.tap(_sourceHeading('乙源'));
    await tester.pumpAndSettle();
    await tester.tap(_choice('乙类'));
    await tester.pumpAndSettle();
    expect(find.byType(CategoryBookList), findsOneWidget);
    expect(client.requests.map((request) => request.url), [
      '$bUrl/b',
      '$bUrl/b',
    ]);

    // 常规重建不复用已消费的跳转目标。
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: aUrl,
      discoverJumpRevision: 1,
    );
    expect(repository.reads, 1);
    expect(_choice('甲类'), findsNothing);
    expect(find.byType(CategoryBookList), findsOneWidget);
    expect(client.requests.map((request) => request.url), [
      '$bUrl/b',
      '$bUrl/b',
    ]);

    // sourcesRevision 刷新保留手动选择，也不复用旧跳转目标。
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: aUrl,
      discoverJumpRevision: 1,
      sourcesRevision: 1,
    );
    expect(repository.reads, 2);
    expect(_choice('甲类'), findsNothing);
    expect(find.byType(CategoryBookList), findsOneWidget);
    expect(find.text('选择一个书源分类查看书单。'), findsNothing);
    expect(client.requests.map((request) => request.url), [
      '$bUrl/b',
      '$bUrl/b',
    ]);

    // 新的序号再次显式选中 A。
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: aUrl,
      discoverJumpRevision: 2,
      sourcesRevision: 1,
    );
    expect(repository.reads, 2);
    expect(_choice('甲类'), findsOneWidget);
    expect(find.byType(CategoryBookList), findsNothing);

    // 写库新增源并显式跳转，即使未触发刷新也读取仓库并使用新源。
    await repository.save(c);
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: cUrl,
      discoverJumpRevision: 3,
      sourcesRevision: 1,
    );
    expect(repository.reads, 3);
    expect(_choice('丙类'), findsOneWidget);
    expect(find.byType(CategoryBookList), findsNothing);
    await tester.tap(_choice('丙类'));
    await tester.pumpAndSettle();
    expect(client.requests.map((request) => request.url), [
      '$bUrl/b',
      '$bUrl/b',
      '$cUrl/c',
    ]);
  });

  testWidgets('看分类从甲切到乙再回甲，甲的迟到旧结果不会覆盖新书单', (tester) async {
    const aUrl = 'https://a.test';
    const bUrl = 'https://b.test';
    final repository = InMemoryBookSourceRepository(
      initialSources: [
        _source('甲源', aUrl, '[{"title":"甲类","url":"/list"}]'),
        _source('乙源', bUrl, '[{"title":"乙类","url":"/list"}]'),
      ],
    );
    final client = _DelayedFirstRequestClient({
      '$aUrl/list': '甲的新书',
      '$bUrl/list': '乙的书',
    });
    final parser = SourceParser(
      httpClient: client,
      ruleEngine: FakeRuleEngine(
        (request) => switch (request.rule) {
          'rows' => many([request.content as String]),
          'name' => one(request.content as String),
          'url' => one('/book'),
          _ => many([]),
        },
      ),
    );

    Future<void> jumpTo(String sourceUrl, int revision) => _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      initialSourceUrl: sourceUrl,
      discoverJumpRevision: revision,
    );

    await jumpTo(aUrl, 1);
    await tester.tap(_choice('甲类'));
    await tester.pump();
    expect(client.requests.single.url, '$aUrl/list');

    await jumpTo(bUrl, 2);
    await tester.tap(_choice('乙类'));
    await tester.pumpAndSettle();
    expect(find.text('乙的书'), findsWidgets);

    await jumpTo(aUrl, 3);
    await tester.tap(_choice('甲类'));
    await tester.pumpAndSettle();
    expect(find.text('甲的新书'), findsWidgets);
    expect(client.requests.map((request) => request.url), [
      '$aUrl/list',
      '$bUrl/list',
      '$aUrl/list',
    ]);

    client.firstResponse.complete(
      const SourceResponse(url: '$aUrl/list', statusCode: 200, body: '甲的旧书'),
    );
    await tester.pumpAndSettle();
    expect(find.text('甲的新书'), findsWidgets);
    expect(find.text('甲的旧书'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('写库更新已有源后显式跳转使用最新发现配置', (tester) async {
    const aUrl = 'https://a.test';
    final oldSource = _source('甲源', aUrl, '[{"title":"旧分类","url":"/old"}]');
    final newSource = _source('甲源', aUrl, '[{"title":"新分类","url":"/new"}]');
    final client = FakeSourceHttpClient({'$aUrl/new': 'one'});
    final parser = _parser(client);
    final repository = _CountingRepository(initialSources: [oldSource]);
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: aUrl,
    );
    expect(repository.reads, 1);
    expect(_choice('旧分类'), findsOneWidget);

    await repository.save(newSource);
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: aUrl,
      discoverJumpRevision: 1,
      sourcesRevision: 1,
    );
    expect(repository.reads, 2);
    expect(_choice('旧分类'), findsNothing);
    expect(_choice('新分类'), findsOneWidget);

    await tester.tap(_choice('新分类'));
    await tester.pumpAndSettle();
    expect(client.requests.map((request) => request.url), ['$aUrl/new']);
  });

  testWidgets('未配置发现的空态文案与读屏语义完整，可打开管理', (tester) async {
    final semantics = tester.ensureSemantics();
    var managed = 0;
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(),
      client: FakeSourceHttpClient({}),
      onManageSources: () => managed++,
    );
    const message = '还没有可展示的发现书源';
    const description = '添加带有发现入口的书源，或在书源管理中开启发现。';
    const label = '$message\n$description';
    expect(find.text(message), findsOneWidget);
    expect(find.text(description), findsOneWidget);
    expect(find.semantics.byLabel(label), findsOne);
    expect(
      find.semantics.byPredicate(
        (node) => node.label == label && node.flagsCollection.isLiveRegion,
      ),
      findsOne,
    );
    final action = tester.getSemantics(_action('管理书源'));
    expect(action.flagsCollection.isButton, isTrue);
    await tester.tap(_action('管理书源'));
    expect(managed, 1);
    semantics.dispose();
  });

  testWidgets('定向进入同址异名书源：收起旧源、清旧结果并只展开目标源', (tester) async {
    const url = 'https://same.test';
    // 同网址异名：两条书源共享地址，靠 sourceKey 区分。
    final alpha = _source(
      '甲源',
      url,
      '[{"title":"甲分类","url":"/cat"}]',
    ).copyWith(sourceKey: BookSource.variantKey(url, '甲源'));
    final beta = _source(
      '乙源',
      url,
      '[{"title":"乙分类","url":"/cat"}]',
    ).copyWith(sourceKey: BookSource.variantKey(url, '乙源'));
    final client = FakeSourceHttpClient({'$url/cat': 'one'});
    final parser = _parser(client);
    final repository = InMemoryBookSourceRepository(
      initialSources: [alpha, beta],
    );

    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: alpha.sourceKey,
    );
    expect(_choice('甲分类'), findsOneWidget);
    expect(_choice('乙分类'), findsNothing);

    await tester.tap(_choice('甲分类'));
    await tester.pumpAndSettle();
    expect(find.byType(CategoryBookList), findsOneWidget);
    expect(find.text('发现的书'), findsWidgets);

    // 定向进入同址异名的乙源：旧结果清空、旧源收起，只展开乙源。
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: beta.sourceKey,
      discoverJumpRevision: 1,
    );
    expect(_choice('乙分类'), findsOneWidget);
    expect(_choice('甲分类'), findsNothing);
    expect(find.byType(CategoryBookList), findsNothing);
    expect(find.text('选择一个书源分类查看书单。'), findsOneWidget);
  });

  testWidgets('定向目标缺少发现入口时清掉旧结果，不继续显示上一个源', (tester) async {
    const aUrl = 'https://a.test';
    final a = _source('甲源', aUrl, '[{"title":"甲类","url":"/a"}]');
    final client = FakeSourceHttpClient({'$aUrl/a': 'one'});
    final parser = _parser(client);
    final repository = InMemoryBookSourceRepository(initialSources: [a]);

    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: aUrl,
    );
    await tester.tap(_choice('甲类'));
    await tester.pumpAndSettle();
    expect(find.byType(CategoryBookList), findsOneWidget);

    // 定向到一个没有发现入口的书源：旧结果必须清掉。
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(821, 1050),
      initialSourceUrl: 'https://missing.test',
      discoverJumpRevision: 1,
    );
    expect(find.byType(CategoryBookList), findsNothing);
    expect(find.text('选择一个书源分类查看书单。'), findsOneWidget);
  });

  testWidgets('窄屏长目录定向到屏外目标时自动滚到目标，分类入口可直接点击', (tester) async {
    const sourceCount = 20;
    String pad(int value) => value.toString().padLeft(2, '0');
    final sources = [
      for (var i = 1; i <= sourceCount; i++)
        _source(
          '源${pad(i)}',
          'https://s$i.test',
          '[{"title":"分类${pad(i)}","url":"/list"}]',
        ),
    ];
    final client = FakeSourceHttpClient({});
    final parser = _parser(client);
    final repository = InMemoryBookSourceRepository(initialSources: sources);

    // 定向到目录末项：目标书源原本在窄屏可视区之外，
    // 页面应自行滚到目标，末项的分类入口无需人工滚动即可点击。
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(390, 844),
      initialSourceUrl: 'https://s$sourceCount.test',
    );
    expect(_choice('分类${pad(sourceCount)}'), findsOneWidget);
    expect(_choice('分类${pad(sourceCount)}').hitTestable(), findsOneWidget);
    expect(_choice('分类${pad(sourceCount - 1)}'), findsNothing);

    // 目标分类入口无需人工滚动即可点击：点下去能进入书单视图。
    await tester.tap(_choice('分类${pad(sourceCount)}'));
    await tester.pumpAndSettle();
    expect(find.byType(CategoryBookList), findsOneWidget);

    // 再定向回目录首项：同样应自动滚回目标位置，首项分类入口直接可点击。
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      parser: parser,
      size: const Size(390, 844),
      initialSourceUrl: 'https://s1.test',
      discoverJumpRevision: 1,
    );
    expect(_choice('分类${pad(1)}'), findsOneWidget);
    expect(_choice('分类${pad(1)}').hitTestable(), findsOneWidget);
    expect(_choice('分类${pad(sourceCount)}'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('发现分类失败逐个记录到操作日志并附带详情与堆栈', (tester) async {
    final first = _source('破源一', 'https://bad1.test', 'not json');
    final second = _source('破源二', 'https://bad2.test', '[{}]');
    final client = FakeSourceHttpClient({});
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [first, second]),
      client: client,
    );
    expect(find.text('发现书源读取失败'), findsOneWidget);

    await tester.tap(find.byTooltip('查看日志'));
    await tester.pumpAndSettle();
    final logText = tester
        .widget<SelectableText>(find.byType(SelectableText))
        .data!;
    expect(logText, contains('#1 破源一'));
    expect(logText, contains('#2 破源二'));
    expect(logText, contains('错误:解析失败(格式错误)'));
    expect(logText, contains('↳ 详情:'));
    expect(logText, contains('phase=explore'));
    expect(logText, contains('↳ 堆栈:'));
    expect(logText, contains('成功 0 / 失败 2'));
    expect(logText, contains('[发现分类] 全部失败'));
  });

  testWidgets('发现分类遇到非解析异常也记录且不会卡在加载中', (tester) async {
    final source = _source(
      '怪物源',
      'https://boom.test',
      '[{"title":"甲类","url":"/list"}]',
    );
    final client = FakeSourceHttpClient({});
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
      parser: _StateErrorParser(client),
    );
    expect(find.text('正在读取发现书源…'), findsNothing);
    expect(find.text('发现书源读取失败'), findsOneWidget);

    await tester.tap(find.byTooltip('查看日志'));
    await tester.pumpAndSettle();
    final logText = tester
        .widget<SelectableText>(find.byType(SelectableText))
        .data!;
    expect(logText, contains('[发现分类] 异常 #1 怪物源'));
    expect(logText, contains('错误:其他'));
    expect(logText, contains('type=StateError'));
    expect(logText, contains('未预期异常'));
    expect(logText, contains('↳ 堆栈:'));
  });
  testWidgets('发现分类首次瞬态失败后重试成功并记录重试次数', (tester) async {
    final source = _source(
      '抖动源',
      'https://flaky.test',
      '[{"title":"人文","url":"/history"}]',
    );
    final client = FakeSourceHttpClient({'https://flaky.test/history': 'one'});
    final parser = _ScriptedExploreParser(
      client,
      onCall: (call) async {
        if (call == 1) {
          throw const ParserException(
            kind: ParserErrorKind.http,
            phase: 'explore',
            message: '网络抖动',
            statusCode: 503,
          );
        }
        return const <ExploreCategory>[
          ExploreCategory(title: '人文', url: '/history'),
        ];
      },
    );
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
      parser: parser,
      exploreRetryPolicy: const ParserRetryPolicy(
        timeout: Duration(seconds: 1),
        maxRetries: 2,
        retryDelay: Duration.zero,
      ),
    );

    expect(parser.calls, 2);
    expect(_choice('人文'), findsOneWidget);
    await tester.tap(find.byTooltip('查看日志'));
    await tester.pumpAndSettle();
    final logText = tester
        .widget<SelectableText>(find.byType(SelectableText))
        .data!;
    expect(logText, contains('[发现分类] 重试成功 #1 抖动源'));
    expect(logText, contains('重试1次后成功'));
  });

  testWidgets('发现分类不可重试的解析错误不重试', (tester) async {
    final source = _source(
      '固定源',
      'https://stable.test',
      '[{"title":"人文","url":"/history"}]',
    );
    final client = FakeSourceHttpClient({'https://stable.test/history': 'one'});
    final parser = _ScriptedExploreParser(
      client,
      onCall: (call) async {
        if (call == 1) {
          throw const ParserException(
            kind: ParserErrorKind.invalidFormat,
            phase: 'explore',
            message: '格式错误',
          );
        }
        return const <ExploreCategory>[
          ExploreCategory(title: '人文', url: '/history'),
        ];
      },
    );
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
      parser: parser,
      exploreRetryPolicy: const ParserRetryPolicy(
        timeout: Duration(seconds: 1),
        maxRetries: 2,
        retryDelay: Duration.zero,
      ),
    );

    expect(parser.calls, 1);
    expect(find.text('发现书源读取失败'), findsOneWidget);
    await tester.tap(find.byTooltip('查看日志'));
    await tester.pumpAndSettle();
    final logText = tester
        .widget<SelectableText>(find.byType(SelectableText))
        .data!;
    expect(logText, contains('[发现分类] 失败 #1 固定源'));
    expect(logText, contains('重试0次'));
    expect(logText, contains('kind=invalidFormat'));
  });

  testWidgets('发现分类单次超时按可重试失败处理且不卡加载', (tester) async {
    final source = _source(
      '慢源',
      'https://slow.test',
      '[{"title":"人文","url":"/history"}]',
    );
    final client = FakeSourceHttpClient({'https://slow.test/history': 'one'});
    final parser = _ScriptedExploreParser(
      client,
      onCall: (_) => Completer<List<ExploreCategory>>().future,
    );
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
      parser: parser,
      exploreRetryPolicy: const ParserRetryPolicy(
        timeout: Duration(milliseconds: 50),
        maxRetries: 1,
        retryDelay: Duration.zero,
      ),
    );

    expect(parser.calls, 2);
    expect(find.text('正在读取发现书源…'), findsNothing);
    expect(find.text('发现书源读取失败'), findsOneWidget);
    await tester.tap(find.byTooltip('查看日志'));
    await tester.pumpAndSettle();
    final logText = tester
        .widget<SelectableText>(find.byType(SelectableText))
        .data!;
    expect(logText, contains('[发现分类] 失败 #1 慢源'));
    expect(logText, contains('重试1次'));
    expect(logText, contains('kind=http'));
    expect(logText, contains('msg=解析超时'));
  });

  testWidgets('发现目录下拉刷新重新读取，刷新后展示新分类', (tester) async {
    final source = _source(
      '下拉源',
      'https://pull.test',
      '[{"title":"首次分类","url":"/history"}]',
    );
    final client = FakeSourceHttpClient({'https://pull.test/history': 'one'});
    final parser = _ScriptedExploreParser(
      client,
      onCall: (call) async => <ExploreCategory>[
        ExploreCategory(title: call == 1 ? '首次分类' : '刷新分类', url: '/history'),
      ],
    );
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
      parser: parser,
    );
    expect(parser.calls, 1);
    expect(_choice('首次分类'), findsOneWidget);

    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, 400),
      1000,
    );
    await tester.pumpAndSettle();

    expect(parser.calls, 2);
    expect(_choice('刷新分类'), findsOneWidget);
    expect(_choice('首次分类'), findsNothing);
  });

  testWidgets('发现目录下拉刷新读取进行中不重复触发', (tester) async {
    final source = _source(
      '慢源',
      'https://slowpull.test',
      '[{"title":"慢分类","url":"/history"}]',
    );
    final client = FakeSourceHttpClient({
      'https://slowpull.test/history': 'one',
    });
    final pending = Completer<List<ExploreCategory>>();
    final parser = _ScriptedExploreParser(
      client,
      onCall: (_) => pending.future,
    );
    await _pumpPage(
      tester,
      repository: InMemoryBookSourceRepository(initialSources: [source]),
      client: client,
      parser: parser,
      settle: false,
    );
    await tester.pump();
    expect(parser.calls, 1);
    expect(find.text('正在读取发现书源…'), findsOneWidget);

    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, 400),
      1000,
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(parser.calls, 1);

    pending.complete(const <ExploreCategory>[
      ExploreCategory(title: '慢分类', url: '/history'),
    ]);
    await tester.pumpAndSettle();
    expect(_choice('慢分类'), findsOneWidget);
    expect(find.text('正在读取发现书源…'), findsNothing);
  });

  testWidgets('安全区：发现书源顶栏避让状态栏、底部不压手势条，无安全区时不加留白', (tester) async {
    final client = FakeSourceHttpClient({});
    final repository = InMemoryBookSourceRepository(
      initialSources: [_source('安全区源', 'https://safe.example', '')],
    );
    final heading = find.text('发现书源');

    // 无安全区（桌面 / Web）：与修复前基线一致（标题顶 7、视口高 1050），
    // 不因安全区逻辑额外留白（visual-spec §17.3「无安全区等价」）。
    await _pumpPage(tester, repository: repository, client: client);
    final zeroTop = tester.getTopLeft(heading).dy;
    final zeroViewportBottom = tester
        .getBottomLeft(find.byType(CustomScrollView).first)
        .dy;
    expect(zeroTop, 7.0);
    expect(zeroViewportBottom, 1050.0);

    // 手机典型安全区（上状态栏 24 / 下手势条 34）。
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      safeArea: const EdgeInsets.only(top: 24, bottom: 34),
    );
    final safeTop = tester.getTopLeft(heading).dy;
    final safeViewportBottom = tester
        .getBottomLeft(find.byType(CustomScrollView).first)
        .dy;

    // 顶栏整体下移 24，标题不再落在状态栏内。
    expect(safeTop, zeroTop + 24);
    expect(safeTop, greaterThanOrEqualTo(24));
    // 列表视口底部让出手势条高度，且末项不压手势条。
    expect(safeViewportBottom, zeroViewportBottom - 34);
    expect(safeViewportBottom, lessThanOrEqualTo(1050 - 34));

    // 键盘弹起时底部安全区归零（MediaQuery.padding 已扣掉 viewInsets），
    // 顶部仍让出状态栏、底部不再留白，避免与键盘重复扣除。
    await _pumpPage(
      tester,
      repository: repository,
      client: client,
      safeArea: const EdgeInsets.only(top: 24),
    );
    expect(tester.getTopLeft(heading).dy, zeroTop + 24);
    expect(
      tester.getBottomLeft(find.byType(CustomScrollView).first).dy,
      zeroViewportBottom,
    );
  });
}

/// 逐源解析行为可控的假解析器：记录调用次数并按次序返回预设结果。
class _ScriptedExploreParser extends SourceParser {
  _ScriptedExploreParser(FakeSourceHttpClient client, {required this.onCall})
    : super(httpClient: client, ruleEngine: FakeRuleEngine((_) => many([])));

  final Future<List<ExploreCategory>> Function(int call) onCall;
  int calls = 0;

  @override
  Future<List<ExploreCategory>> parseExploreUrlAsync(
    BookSource source, {
    String phase = 'explore',
  }) {
    calls++;
    return onCall(calls);
  }
}

class _StateErrorParser extends SourceParser {
  _StateErrorParser(FakeSourceHttpClient client)
    : super(httpClient: client, ruleEngine: FakeRuleEngine((_) => many([])));

  @override
  Future<List<ExploreCategory>> parseExploreUrlAsync(
    BookSource source, {
    String phase = 'explore',
  }) async {
    throw StateError('未预期异常');
  }
}
