import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/impl/in_memory_book_source_repository.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/static_source.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/add_source_dialog.dart';
import 'package:legado_cross/features/reader/presentation/book_result_row.dart';
import 'package:legado_cross/features/reader/presentation/book_search_page.dart';
import 'package:legado_cross/features/reader/presentation/book_sources_page.dart';
import 'package:legado_cross/features/reader/presentation/category_book_list.dart';
import 'package:legado_cross/features/reader/presentation/discover_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/shelf_components.dart';
import 'package:legado_cross/features/reader/presentation/sidebar_navigation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/parser/parser_test_support.dart';
import '../../support/modu_fixtures.dart';

// 01/02 夹具原值不带尾斜杠；同址更新沿用既有 URL 键，故不走 canonical 形式。
const _liubaiUrl = 'https://liubai.invalid';
// 夹具直构的现有源保留原值；经导入新增的源按 canonicalSourceUrl 补根尾斜杠。
const _searchOnlyUrl = 'https://search-only.invalid';
const _exploreOnlyUrl = 'https://explore-only.invalid';
const _missingRuleUrl = 'https://missing-rule.invalid';
const _missingNameUrl = 'https://missing-name.invalid';
const _normalUrl = 'https://normal.example';

String _fixture(String name) => moduFixtureFile(name).readAsStringSync();

BookSource _fixtureSource(String name) =>
    BookSource.fromJson(jsonDecode(_fixture(name)) as Map<String, dynamic>);

List<BookSource> _fixtureBatch(String name) =>
    (jsonDecode(_fixture(name)) as List<dynamic>)
        .map((item) => BookSource.fromJson(item as Map<String, dynamic>))
        .toList();

/// 复用真实 [SourceImportService]，只接管搜索请求，避免任何网络与模型调用。
class _RecordingImportService extends SourceImportService {
  _RecordingImportService(super.services, {this.onSearch});

  final List<(String url, String keyword)> requests = <(String, String)>[];
  final List<String> sourceKeys = <String>[];
  final List<SearchBook> Function(BookSource source, String keyword)? onSearch;

  @override
  Future<List<SearchBook>> search(BookSource source, String keyword) async {
    final normalized = keyword.trim();
    requests.add((source.bookSourceUrl, normalized));
    sourceKeys.add(source.sourceKey);
    return onSearch?.call(source, normalized) ?? const <SearchBook>[];
  }
}

class _FlowRecorder {
  int? lastAddedCount;
}

enum _ShellView { discover, sources, search }

/// 以真实 [BookSourcesPage] / [DiscoverPage] / [BookSearchPage] + 真实
/// [showAddSourceDialog] 组装的壳层：只补上导航与导入/刷新信号接线，
/// 其它产品页面全部走实际实现与离线内存服务。
class _FlowShell extends StatefulWidget {
  const _FlowShell({
    required this.services,
    required this.controller,
    required this.importService,
    required this.recorder,
    this.initialView = _ShellView.sources,
  });

  final AppServices services;
  final ReaderController controller;
  final _RecordingImportService importService;
  final _FlowRecorder recorder;
  final _ShellView initialView;

  @override
  State<_FlowShell> createState() => _FlowShellState();
}

class _FlowShellState extends State<_FlowShell> {
  late _ShellView _view = widget.initialView;
  int _sourcesRevision = 0;
  String? _searchSourceUrl;
  String? _discoverSourceUrl;

  Future<void> _openImport(BuildContext dialogContext) async {
    final added = await showAddSourceDialog(
      dialogContext,
      controller: widget.controller,
      importService: widget.importService,
    );
    if (!mounted) return;
    widget.recorder.lastAddedCount = added;
    setState(() => _sourcesRevision++);
  }

  void _openSearch(BookSource source) {
    setState(() {
      _searchSourceUrl = source.bookSourceUrl;
      _view = _ShellView.search;
    });
  }

  void _openDiscover(BookSource source) {
    setState(() {
      _discoverSourceUrl = source.bookSourceUrl;
      _view = _ShellView.discover;
    });
  }

  void _go(_ShellView view) => setState(() => _view = view);

  Widget _page() {
    switch (_view) {
      case _ShellView.discover:
        return DiscoverPage(
          repository: widget.services.repository,
          parser: widget.services.parser,
          onOpenBook: (_, _) {},
          onManageSources: () => _go(_ShellView.sources),
          onSearchSource: _openSearch,
          initialSourceUrl: _discoverSourceUrl,
          sourcesRevision: _sourcesRevision,
        );
      case _ShellView.sources:
        return BookSourcesPage(
          repository: widget.services.repository,
          onImport: _openImport,
          onSearchSource: _openSearch,
          onDiscoverSource: _openDiscover,
          onSourcesChanged: () => setState(() => _sourcesRevision++),
          refreshRevision: _sourcesRevision,
        );
      case _ShellView.search:
        return BookSearchPage(
          controller: widget.controller,
          importService: widget.importService,
          onOpenDetail: (_) {},
          initialSourceUrl: _searchSourceUrl,
          onOpenDiscover: () => _go(_ShellView.discover),
          onOpenSources: () => _go(_ShellView.sources),
          onBack: () => _go(_ShellView.sources),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          Expanded(child: _page()),
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: SafeArea(
              top: false,
              child: Row(
                children: [
                  for (final entry in const <(_ShellView, String)>[
                    (_ShellView.discover, '发现'),
                    (_ShellView.sources, '书源'),
                    (_ShellView.search, '搜书'),
                  ])
                    Expanded(
                      child: TextButton(
                        key: ValueKey('shell-nav-${entry.$1.name}'),
                        onPressed: () => _go(entry.$1),
                        child: Text(entry.$2),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FlowHarness {
  _FlowHarness({
    required this.services,
    required this.controller,
    required this.importService,
    required this.recorder,
  });

  final AppServices services;
  final ReaderController controller;
  final _RecordingImportService importService;
  final _FlowRecorder recorder;
}

final _scope = find.byKey(const ValueKey('book-search-scope'));

Finder _nav(_ShellView view) => find.byKey(ValueKey('shell-nav-${view.name}'));

Finder _switchFor(String url, String label) =>
    find.byKey(ValueKey((url, label)));

Finder _choice(String name) => find.widgetWithText(OutlinedButton, name);

Finder _sourceHeading(String name) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label.startsWith('$name，'),
);

Finder _action(String label) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label == label,
);

/// 侧栏导航入口按 ModuAction 语义标签点击（手机图标栏收起时不渲染文字）。
Finder _navTab(String label) => find
    .byWidgetPredicate((widget) => widget is ModuAction && widget.label == label)
    .last;

/// 导航入口所在侧栏框架的抽屉控制器（书架页与壳层各持一套侧栏）。
ModuSidebarController? _sidebarControllerOf(WidgetTester tester, Finder entry) {
  final frame = find.ancestor(
    of: entry,
    matching: find.byType(ModuSidebarFrame),
  );
  if (frame.evaluate().isEmpty) return null;
  return tester.widget<ModuSidebarFrame>(frame.first).controller;
}

/// 点侧栏导航：手机 / 平板的导航在悬浮抽屉里（默认收起在屏外），先展开抽屉；
/// 桌面常驻侧栏直接点。
Future<void> _tapNavTab(WidgetTester tester, String label) async {
  final entry = _navTab(label);
  final controller = _sidebarControllerOf(tester, entry);
  if (controller != null && !controller.isOpen) {
    controller.open();
    await tester.pumpAndSettle();
  }
  await _tap(tester, entry);
}

Finder _dialogFinder(Finder matching) =>
    find.descendant(of: find.byType(Dialog), matching: matching);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _keyboardSearch(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField), query);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

Future<_FlowHarness> _pumpFlow(
  WidgetTester tester, {
  required List<BookSource> sources,
  _ShellView initialView = _ShellView.sources,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(412, 2000);
  addTearDown(tester.view.reset);

  final repository = InMemoryBookSourceRepository(initialSources: sources);
  final services = createDefaultAppServices(repository: repository);
  addTearDown(services.close);
  final importService = _RecordingImportService(services);
  final controller = ReaderController(
    storage: InMemoryReaderStorage(),
    services: services,
  );
  addTearDown(controller.dispose);
  await controller.load();
  final recorder = _FlowRecorder();

  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: _FlowShell(
        services: services,
        controller: controller,
        importService: importService,
        recorder: recorder,
        initialView: initialView,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return _FlowHarness(
    services: services,
    controller: controller,
    importService: importService,
    recorder: recorder,
  );
}

Future<BookSource> _savedSource(_FlowHarness harness, String url) async {
  final all = await harness.services.repository.getAll();
  return all.firstWhere((source) => source.bookSourceUrl == url);
}

Future<void> _openBatchImport(WidgetTester tester, String fixtureName) async {
  await _tap(tester, find.text('导入书源'));
  expect(find.byType(Dialog), findsOneWidget);
  // 已有可搜源时窗口直接复用已有源进入搜索阶段，需先切回输入阶段。
  expect(_dialogFinder(find.text('搜索并加入书架')), findsOneWidget);
  await _tap(tester, _dialogFinder(find.text('再导入一个')));
  expect(_dialogFinder(find.text('添加书源')), findsOneWidget);
  await tester.enterText(
    _dialogFinder(find.byType(TextField)),
    _fixture(fixtureName),
  );
  await tester.pump();
  await _tap(tester, _dialogFinder(find.text('识别并预览')));
  expect(_dialogFinder(find.text('确认导入书源')), findsOneWidget);
}

void main() {
  testWidgets('关闭已有源的发现开关后：发现页不再出现，仍可全量与单源搜索', (tester) async {
    final liubai = BookSource.fromJson(<String, dynamic>{
      ..._fixtureSource('01-liubai-single.json').toJson(),
      'enabledExplore': true,
    });
    final batch = _fixtureBatch('03-mixed-batch.json');
    final searchOnly = batch[0];
    final exploreOnly = batch[1];

    final harness = await _pumpFlow(
      tester,
      sources: [liubai, searchOnly, exploreOnly],
      initialView: _ShellView.discover,
    );

    // 初始：留白书局与仅发现测试源在发现目录中，仅搜索测试源不在。
    expect(_sourceHeading('留白书局'), findsOneWidget);
    expect(_sourceHeading('仅发现测试源'), findsOneWidget);
    expect(_sourceHeading('仅搜索测试源'), findsNothing);

    // 进入书源页，关闭留白书局的「开启发现」。
    await _tap(tester, _nav(_ShellView.sources));
    expect(find.text('留白书局'), findsOneWidget);
    expect(tester.widget<Switch>(_switchFor(_liubaiUrl, '开启发现')).value, isTrue);
    expect(tester.widget<Switch>(_switchFor(_liubaiUrl, '参与搜书')).value, isTrue);

    await _tap(tester, _switchFor(_liubaiUrl, '开启发现'));
    final saved = await _savedSource(harness, _liubaiUrl);
    expect(saved.enabledExplore, isFalse);
    expect(saved.enabled, isTrue);
    expect(
      tester.widget<Switch>(_switchFor(_liubaiUrl, '开启发现')).value,
      isFalse,
    );
    expect(tester.widget<Switch>(_switchFor(_liubaiUrl, '参与搜书')).value, isTrue);

    // 返回发现页：留白书局不再出现在发现目录。
    await _tap(tester, _nav(_ShellView.discover));
    expect(_sourceHeading('留白书局'), findsNothing);
    expect(_sourceHeading('仅发现测试源'), findsOneWidget);

    // 进入搜书页：全量搜索仍包含留白书局与仅搜索测试源。
    await _tap(tester, _nav(_ShellView.search));
    expect(tester.widget<DropdownButton<String>>(_scope).value, 'all');
    await _keyboardSearch(tester, '雾港');
    expect(
      harness.importService.requests.map((request) => request.$1).toSet(),
      <String>{_liubaiUrl, _searchOnlyUrl},
    );
    expect(harness.importService.requests, hasLength(2));
    expect(
      harness.importService.requests.every((request) => request.$2 == '雾港'),
      isTrue,
    );

    // 切换搜索范围为单源留白书局：自动重搜，仅请求该书源。
    final beforeSingle = harness.importService.requests.length;
    await tester.tap(_scope);
    await tester.pumpAndSettle();
    await tester.tap(find.text('留白书局').last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:$_liubaiUrl',
    );
    expect(
      harness.importService.requests.sublist(beforeSingle),
      <(String, String)>[(_liubaiUrl, '雾港')],
    );
    expect(harness.controller.books, isEmpty);
  });

  testWidgets('复用已有源去搜书/去逛逛；导入窗口复用已有源，预览后取消不写入', (tester) async {
    final liubai = _fixtureSource('01-liubai-single.json');
    final harness = await _pumpFlow(tester, sources: [liubai]);

    // 去搜书：单源搜索页直接以该书源为范围。
    expect(
      tester.widget<Switch>(_switchFor(_liubaiUrl, '开启发现')).value,
      isFalse,
    );
    await _tap(tester, find.text('去搜书'));
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:$_liubaiUrl',
    );
    await _keyboardSearch(tester, '雾港');
    expect(harness.importService.requests, <(String, String)>[
      (_liubaiUrl, '雾港'),
    ]);
    await _tap(tester, find.byTooltip('返回'));
    expect(find.text('导入书源'), findsOneWidget);

    // 去逛逛：打开并保存发现开关，发现页目录中展开该书源。
    await _tap(tester, find.text('去逛逛'));
    final afterDiscover = await _savedSource(harness, _liubaiUrl);
    expect(afterDiscover.enabledExplore, isTrue);
    expect(afterDiscover.enabled, isTrue);
    expect(_sourceHeading('留白书局'), findsOneWidget);

    // 回到书源页打开导入窗口：优先复用已有可搜源，不要求重新粘贴文本。
    await _tap(tester, _nav(_ShellView.sources));
    await _tap(tester, find.text('导入书源'));
    expect(find.byType(Dialog), findsOneWidget);
    expect(_dialogFinder(find.text('搜索并加入书架')), findsOneWidget);
    expect(_dialogFinder(find.text('再导入一个')), findsOneWidget);
    expect(_dialogFinder(find.text('留白书局')), findsWidgets);

    // 再导入一个 → 预览已有源同址更新 → 取消，不产生任何写入。
    await _tap(tester, _dialogFinder(find.text('再导入一个')));
    expect(_dialogFinder(find.text('添加书源')), findsOneWidget);
    await tester.enterText(
      _dialogFinder(find.byType(TextField)),
      _fixture('02-liubai-update.json'),
    );
    await tester.pump();
    await _tap(tester, _dialogFinder(find.text('识别并预览')));
    expect(_dialogFinder(find.text('确认导入书源')), findsOneWidget);
    expect(_dialogFinder(find.textContaining('可更新 1')), findsOneWidget);
    expect(_dialogFinder(find.text('保留本地名称、分组及搜索 / 发现开关')), findsOneWidget);

    await _tap(tester, _dialogFinder(find.byTooltip('关闭')));
    expect(find.byType(Dialog), findsNothing);
    expect(harness.recorder.lastAddedCount, 0);

    // 仓库内容与打开导入窗口前完全一致（02 的分组/开关/时间均未写入）。
    final all = await harness.services.repository.getAll();
    expect(all, hasLength(1));
    final saved = all.single;
    expect(saved.bookSourceUrl, _liubaiUrl);
    expect(saved.bookSourceName, '留白书局');
    expect(saved.bookSourceGroup, '随笔');
    expect(saved.enabled, isTrue);
    expect(saved.enabledExplore, isTrue);
    expect(saved.lastUpdateTime, 1700000000000);
    expect(harness.controller.books, isEmpty);
  });

  testWidgets('同址更新保留本地设置；混合批次加入书架 0 本的生命周期跨页刷新', (tester) async {
    final liubai = _fixtureSource('01-liubai-single.json');
    final harness = await _pumpFlow(tester, sources: [liubai]);

    // --- 路径一：同址更新 02，默认保留本地名称/分组/开关，时间取较新 ---
    await _openBatchImport(tester, '02-liubai-update.json');
    expect(_dialogFinder(find.textContaining('可更新 1')), findsOneWidget);
    final preserve = find.ancestor(
      of: find.text('保留本地名称、分组及搜索 / 发现开关'),
      matching: find.byType(CheckboxListTile),
    );
    expect(preserve, findsOneWidget);
    expect(tester.widget<CheckboxListTile>(preserve).value, isTrue);

    await _tap(tester, _dialogFinder(find.text('保存所选书源')));
    expect(_dialogFinder(find.text('搜索并加入书架')), findsOneWidget);
    expect(_dialogFinder(find.text('成功更新 1 个。')), findsOneWidget);
    expect(_dialogFinder(find.textContaining('已加入')), findsNothing);
    expect(harness.controller.books, isEmpty);

    await _tap(tester, _dialogFinder(find.text('完成')));
    expect(find.byType(Dialog), findsNothing);
    expect(harness.recorder.lastAddedCount, 0);

    // 不覆盖任何书源，也不新增重复条目。
    var all = await harness.services.repository.getAll();
    expect(all, hasLength(1));
    var saved = all.single;
    expect(saved.bookSourceUrl, _liubaiUrl);
    expect(saved.bookSourceName, '留白书局');
    expect(saved.bookSourceGroup, '随笔');
    expect(saved.enabled, isTrue);
    expect(saved.enabledExplore, isFalse);
    expect(saved.lastUpdateTime, 1735000000000);

    // 书源页反映新数据并保留本地设置。
    expect(find.text('显示 1 / 1 个书源'), findsOneWidget);
    expect(find.textContaining('随笔'), findsWidgets);
    expect(tester.widget<Switch>(_switchFor(_liubaiUrl, '参与搜书')).value, isTrue);
    expect(
      tester.widget<Switch>(_switchFor(_liubaiUrl, '开启发现')).value,
      isFalse,
    );

    // 发现页按保留后的开关反映：留白书局仍不出现。
    await _tap(tester, _nav(_ShellView.discover));
    expect(_sourceHeading('留白书局'), findsNothing);

    // --- 路径二：混合批次 03，导入 3 条、无效 1 条，全程不加入书架 ---
    await _tap(tester, _nav(_ShellView.sources));
    await _openBatchImport(tester, '03-mixed-batch.json');
    expect(_dialogFinder(find.textContaining('新增 3')), findsWidgets);
    expect(_dialogFinder(find.textContaining('无效 1')), findsWidgets);

    await _tap(tester, _dialogFinder(find.text('保存所选书源')));
    expect(_dialogFinder(find.text('搜索并加入书架')), findsOneWidget);
    expect(_dialogFinder(find.text('成功导入 3 个书源，另有 1 个未通过校验。')), findsOneWidget);
    expect(_dialogFinder(find.textContaining('已加入')), findsNothing);
    expect(harness.controller.books, isEmpty);

    await _tap(tester, _dialogFinder(find.text('完成')));
    expect(find.byType(Dialog), findsNothing);
    expect(harness.recorder.lastAddedCount, 0);

    // 仓库：同址更新 1 条 + 新增 3 条，缺名项未写入，无重复。
    all = await harness.services.repository.getAll();
    expect(all, hasLength(4));
    final urls = all.map((source) => source.bookSourceUrl).toList();
    expect(urls.toSet(), <String>{
      _liubaiUrl,
      '$_searchOnlyUrl/',
      '$_exploreOnlyUrl/',
      '$_missingRuleUrl/',
    });
    expect(urls, hasLength(urls.toSet().length));
    expect(urls, isNot(contains('$_missingNameUrl/')));
    saved = await _savedSource(harness, _liubaiUrl);
    expect(saved.bookSourceGroup, '随笔');
    expect(saved.enabled, isTrue);
    expect(saved.enabledExplore, isFalse);
    expect(saved.lastUpdateTime, 1735000000000);

    // 书源页反映 4 条新数据。
    expect(find.text('显示 4 / 4 个书源'), findsOneWidget);
    expect(find.text('留白书局'), findsOneWidget);
    expect(find.text('仅搜索测试源'), findsOneWidget);
    expect(find.text('仅发现测试源'), findsOneWidget);
    expect(find.text('有地址缺规则测试源'), findsOneWidget);
    expect(find.text('未命名书源'), findsNothing);
    expect(
      tester.widget<Switch>(_switchFor(_liubaiUrl, '开启发现')).value,
      isFalse,
    );

    // 发现页反映新数据：仅发现测试源出现，未开启发现的源不出现。
    await _tap(tester, _nav(_ShellView.discover));
    expect(_sourceHeading('仅发现测试源'), findsOneWidget);
    expect(_sourceHeading('仅搜索测试源'), findsNothing);
    expect(_sourceHeading('留白书局'), findsNothing);
    expect(_sourceHeading('有地址缺规则测试源'), findsNothing);
    expect(harness.controller.books, isEmpty);
  });

  testWidgets('真实 ReaderApp 壳层：静态外部源批次导入落库，书架 0 本、不伪造书目、0 出站请求', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 2000);
    addTearDown(tester.view.reset);

    // 生产同等开关：桌面/移动端运行时会以 staticExternalSources: true 创建服务。
    final client = FakeSourceHttpClient(const <String, Object>{});
    final repository = InMemoryBookSourceRepository(initialSources: const []);
    final services = createDefaultAppServices(
      repository: repository,
      staticExternalSources: true,
      innerHttpClient: client,
    );
    addTearDown(services.close);
    final importService = _RecordingImportService(services);
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();

    await tester.pumpWidget(
      ReaderApp(controller: controller, importService: importService),
    );
    await tester.pumpAndSettle();

    // 空书架经真实 ReaderApp 壳层进入导入窗口。
    expect(find.text('你的书架还是空的'), findsOneWidget);
    expect(find.byType(ShelfBookCard), findsNothing);
    await _tap(tester, find.widgetWithText(OutlinedButton, '添加书源').first);
    expect(find.byType(Dialog), findsOneWidget);
    expect(_dialogFinder(find.text('添加书源')), findsOneWidget);

    // 真实 03 混合批次（全部 .invalid 静态测试源）→ 预览 → 保存。
    await tester.enterText(
      _dialogFinder(find.byType(TextField)),
      _fixture('03-mixed-batch.json'),
    );
    await tester.pump();
    await _tap(tester, _dialogFinder(find.text('识别并预览')));
    expect(_dialogFinder(find.text('确认导入书源')), findsOneWidget);
    expect(_dialogFinder(find.textContaining('新增 3')), findsWidgets);
    expect(_dialogFinder(find.textContaining('无效 1')), findsWidgets);

    await _tap(tester, _dialogFinder(find.text('保存所选书源')));
    expect(_dialogFinder(find.text('搜索并加入书架')), findsOneWidget);
    expect(_dialogFinder(find.text('成功导入 3 个书源，另有 1 个未通过校验。')), findsOneWidget);
    expect(_dialogFinder(find.textContaining('已加入')), findsNothing);
    expect(controller.books, isEmpty);

    await _tap(tester, _dialogFinder(find.text('完成')));
    expect(find.byType(Dialog), findsNothing);

    // 导入落库：3 条可导入源写入，缺名项不写入；全部为静态外部源。
    final all = await services.repository.getAll();
    expect(all, hasLength(3));
    final urls = all.map((source) => source.bookSourceUrl).toSet();
    expect(urls, <String>{
      '$_searchOnlyUrl/',
      '$_exploreOnlyUrl/',
      '$_missingRuleUrl/',
    });
    expect(urls, isNot(contains('$_missingNameUrl/')));
    for (final source in all) {
      expect(
        isStaticExternalSource(source),
        isTrue,
        reason: '${source.bookSourceUrl} 应为 .invalid 静态外部源',
      );
      expect(source.bookSourceGroup, '混合批次');
    }
    final searchOnly = all.firstWhere(
      (source) => source.bookSourceUrl == '$_searchOnlyUrl/',
    );
    expect(searchOnly.bookSourceName, '仅搜索测试源');
    expect(searchOnly.enabled, isTrue);
    expect(searchOnly.enabledExplore, isFalse);
    final exploreOnly = all.firstWhere(
      (source) => source.bookSourceUrl == '$_exploreOnlyUrl/',
    );
    expect(exploreOnly.bookSourceName, '仅发现测试源');
    expect(exploreOnly.enabledExplore, isTrue);

    // 不加书架、不伪造书目、0 出站请求。
    expect(controller.books, isEmpty);
    expect(find.byType(ShelfBookCard), findsNothing);
    expect(find.text('你的书架还是空的'), findsOneWidget);
    expect(find.textContaining('已加入'), findsNothing);
    expect(importService.requests, isEmpty);
    expect(client.requests, isEmpty);

    // 书架底部导航 → 书源管理：3 张静态源卡片尚未连接；按能力展示搜索/发现入口。
    await _tapNavTab(tester, '书源');
    expect(find.byType(BookSourcesPage), findsOneWidget);
    expect(find.text('显示 3 / 3 个书源'), findsOneWidget);
    expect(find.text('仅搜索测试源'), findsOneWidget);
    expect(find.text('仅发现测试源'), findsOneWidget);
    expect(find.text('有地址缺规则测试源'), findsOneWidget);
    expect(find.text('文本 · 已启用 · 尚未连接'), findsNWidgets(3));
    expect(find.widgetWithText(TextButton, '去搜书'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '去逛逛'), findsOneWidget);
    final searchOnlySearch = tester.widget<Switch>(
      _switchFor('$_searchOnlyUrl/', '参与搜书'),
    );
    expect(searchOnlySearch.value, isTrue);
    expect(searchOnlySearch.onChanged, isNotNull);
    final searchOnlyDiscover = tester.widget<Switch>(
      _switchFor('$_searchOnlyUrl/', '开启发现'),
    );
    expect(searchOnlyDiscover.value, isFalse);
    expect(searchOnlyDiscover.onChanged, isNull);
    final exploreOnlyDiscover = tester.widget<Switch>(
      _switchFor('$_exploreOnlyUrl/', '开启发现'),
    );
    expect(exploreOnlyDiscover.value, isTrue);
    expect(exploreOnlyDiscover.onChanged, isNotNull);
    expect(
      tester.widget<Switch>(_switchFor('$_exploreOnlyUrl/', '参与搜书')).onChanged,
      isNull,
    );
    expect(
      tester.widget<Switch>(_switchFor('$_missingRuleUrl/', '参与搜书')).onChanged,
      isNull,
    );
    expect(
      tester.widget<Switch>(_switchFor('$_missingRuleUrl/', '开启发现')).onChanged,
      isNull,
    );

    // 去逛逛 → 发现页：仅发现测试源作为静态入口出现，选中后只显示入口已记录。
    await _tap(tester, find.text('去逛逛'));
    expect(find.byType(DiscoverPage), findsOneWidget);
    expect(find.text('1 / 1 个发现书源'), findsOneWidget);
    expect(_sourceHeading('仅发现测试源'), findsOneWidget);
    expect(_sourceHeading('仅搜索测试源'), findsNothing);
    if (_choice('全部').evaluate().isEmpty) {
      await _tap(tester, _sourceHeading('仅发现测试源'));
    }
    await _tap(tester, _choice('全部'));
    expect(find.text('入口已记录，尚未连接书源'), findsOneWidget);
    expect(find.textContaining('来自你导入的静态配置'), findsOneWidget);
    expect(find.byType(CategoryBookList), findsNothing);
    expect(find.text('发现的书'), findsNothing);
    expect(client.requests, isEmpty);
    expect(importService.requests, isEmpty);
    expect(controller.books, isEmpty);

    // 回书源页 → 去搜书：仅搜索测试源为单源范围，静态提示且不出站、不生成书目。
    await _tapNavTab(tester, '书源');
    expect(find.text('显示 3 / 3 个书源'), findsOneWidget);
    await _tap(tester, find.text('去搜书'));
    expect(find.byType(BookSearchPage), findsOneWidget);
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:$_searchOnlyUrl/',
    );
    expect(find.text('1 个书源参与搜书 · 1 个外部源仅静态记录'), findsOneWidget);
    await _keyboardSearch(tester, '雾港');
    expect(find.text('没有找到匹配的书'), findsOneWidget);
    expect(find.textContaining('外部真实源尚未连接，不会生成模拟搜索结果。'), findsOneWidget);
    expect(find.text('0 部作品 · 0 个候选来源'), findsOneWidget);
    expect(find.text('搜索全部参与源'), findsOneWidget);
    expect(find.byType(BookResultRow), findsNothing);
    expect(importService.requests, isEmpty);
    expect(client.requests, isEmpty);

    // 返回管理页 → 书架仍为空：全程未加入书架、未伪造书目、0 出站请求。
    await _tap(tester, find.byTooltip('返回'));
    await _tapNavTab(tester, '书架');
    expect(find.text('你的书架还是空的'), findsOneWidget);
    expect(find.byType(ShelfBookCard), findsNothing);
    expect(controller.books, isEmpty);
    expect(client.requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 ReaderApp 壳层：普通源与静态外部源并存，搜书与发现只请求普通源', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 2000);
    addTearDown(tester.view.reset);

    final normal = BookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': _normalUrl,
      'bookSourceName': '松窗书房',
      'bookSourceGroup': '古典',
      'bookSourceType': 0,
      'enabled': true,
      'enabledExplore': true,
      'searchUrl': '$_normalUrl/search?q={{key}}',
      'ruleSearch': <String, dynamic>{
        'bookList': '.item',
        'name': 'h3@text',
        'bookUrl': 'h3@href',
      },
      'exploreUrl': '[{"title":"人文","url":"$_normalUrl/humanities"}]',
      'ruleExplore': <String, dynamic>{
        'bookList': 'rows',
        'name': 'name',
        'author': 'author',
        'intro': 'intro',
        'lastChapter': 'last',
        'bookUrl': 'url',
      },
    });
    final batch = _fixtureBatch('03-mixed-batch.json');
    final searchOnly = batch[0];
    final exploreOnly = batch[1];
    final client = FakeSourceHttpClient(<String, Object>{
      '$_normalUrl/humanities': 'one',
    });
    final ruleEngine = FakeRuleEngine(
      keyedRules(<String, Object>{
        'rows': <String>['row'],
        'name': '远方来信',
        'author': '测试作者',
        'intro': '测试简介',
        'last': '末章',
        'url': '$_normalUrl/books/1',
      }),
    );
    final services = createDefaultAppServices(
      repository: InMemoryBookSourceRepository(
        initialSources: [normal, searchOnly, exploreOnly],
      ),
      staticExternalSources: true,
      innerHttpClient: client,
      ruleEngine: ruleEngine,
    );
    addTearDown(services.close);
    final importService = _RecordingImportService(
      services,
      onSearch: (source, keyword) =>
          source.bookSourceUrl == _normalUrl && keyword == '雾港'
          ? const <SearchBook>[
              SearchBook(
                name: '雾港来信',
                author: '测试作者',
                bookUrl: '/books/1',
                origin: _normalUrl,
                originName: '松窗书房',
              ),
            ]
          : const <SearchBook>[],
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();

    await tester.pumpWidget(
      ReaderApp(controller: controller, importService: importService),
    );
    await tester.pumpAndSettle();

    // 空书架 → 搜书：静态源只计入外部静态记录，真实搜索只请求普通源并出结果。
    expect(find.text('你的书架还是空的'), findsOneWidget);
    await _tap(tester, find.widgetWithText(OutlinedButton, '搜书'));
    expect(find.byType(BookSearchPage), findsOneWidget);
    expect(find.text('2 个书源参与搜书 · 1 个外部源仅静态记录'), findsOneWidget);
    await _keyboardSearch(tester, '雾港');
    expect(importService.requests, <(String, String)>[(_normalUrl, '雾港')]);
    expect(
      importService.requests.where(
        (request) => request.$1.contains('.invalid'),
      ),
      isEmpty,
    );
    expect(find.text('雾港来信'), findsWidgets);
    expect(find.text('1 部作品 · 1 个候选来源'), findsOneWidget);
    expect(find.byType(BookResultRow), findsOneWidget);
    expect(find.textContaining('外部真实源尚未连接'), findsNothing);
    expect(client.requests, isEmpty);

    // 返回书架 → 发现：普通源正常联网出书，静态源入口只记录、不请求。
    await _tap(tester, find.byTooltip('返回'));
    expect(find.byType(BookSearchPage), findsNothing);
    await _tapNavTab(tester, '发现');
    expect(find.byType(DiscoverPage), findsOneWidget);
    expect(find.text('2 / 2 个发现书源'), findsOneWidget);
    expect(_sourceHeading('松窗书房'), findsOneWidget);
    expect(_sourceHeading('仅发现测试源'), findsOneWidget);

    if (_choice('人文').evaluate().isEmpty) {
      await _tap(tester, _sourceHeading('松窗书房'));
    }
    await _tap(tester, _choice('人文'));
    expect(find.byType(CategoryBookList), findsOneWidget);
    expect(find.text('远方来信'), findsWidgets);
    expect(find.text('入口已记录，尚未连接书源'), findsNothing);
    expect(client.requests.map((request) => request.url), <String>[
      '$_normalUrl/humanities',
    ]);
    expect(
      client.requests.where((request) => request.url.contains('.invalid')),
      isEmpty,
    );
    expect(ruleEngine.requests, isNotEmpty);

    await _tap(tester, _action('书源目录'));
    expect(find.byType(CategoryBookList), findsNothing);
    if (_choice('全部').evaluate().isEmpty) {
      await _tap(tester, _sourceHeading('仅发现测试源'));
    }
    await _tap(tester, _choice('全部'));
    expect(find.text('入口已记录，尚未连接书源'), findsOneWidget);
    expect(find.textContaining('来自你导入的静态配置'), findsOneWidget);
    expect(find.byType(CategoryBookList), findsNothing);
    expect(find.text('远方来信'), findsNothing);
    expect(client.requests, hasLength(1));
    expect(
      client.requests.where((request) => request.url.contains('.invalid')),
      isEmpty,
    );

    // 书架仍为空，未加入任何书目。
    await _tapNavTab(tester, '书架');
    expect(find.byType(ShelfBookCard), findsNothing);
    expect(controller.books, isEmpty);
    expect(find.textContaining('已加入'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 ReaderApp 壳层：同一已启用书源再次去逛逛应切回并进入该源范围的搜书页', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 2000);
    addTearDown(tester.view.reset);

    const alphaUrl = 'https://alpha.example';
    const betaUrl = 'https://beta.example';
    final alpha = BookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': alphaUrl,
      'bookSourceName': '甲源',
      'bookSourceGroup': '古典',
      'bookSourceType': 0,
      'enabled': true,
      'enabledExplore': true,
      'searchUrl': '$alphaUrl/search?q={{key}}',
      'ruleSearch': <String, dynamic>{
        'bookList': '.item',
        'name': 'h3@text',
        'bookUrl': 'h3@href',
      },
      'exploreUrl': '[{"title":"甲分类","url":"$alphaUrl/a-cat"}]',
      'ruleExplore': <String, dynamic>{
        'bookList': 'aRows',
        'name': 'aName',
        'author': 'aAuthor',
        'intro': 'aIntro',
        'lastChapter': 'aLast',
        'bookUrl': 'aUrl',
      },
    });
    final beta = BookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': betaUrl,
      'bookSourceName': '乙源',
      'bookSourceGroup': '古典',
      'bookSourceType': 0,
      'enabled': true,
      'enabledExplore': true,
      'searchUrl': '$betaUrl/search?q={{key}}',
      'ruleSearch': <String, dynamic>{
        'bookList': '.item',
        'name': 'h3@text',
        'bookUrl': 'h3@href',
      },
      'exploreUrl': '[{"title":"乙分类","url":"$betaUrl/b-cat"}]',
      'ruleExplore': <String, dynamic>{
        'bookList': 'bRows',
        'name': 'bName',
        'author': 'bAuthor',
        'intro': 'bIntro',
        'lastChapter': 'bLast',
        'bookUrl': 'bUrl',
      },
    });
    // 仅离线 fake 路由响应分类请求，不访问真实网络。
    final client = FakeSourceHttpClient(<String, Object>{
      '$alphaUrl/a-cat': 'alpha-body',
      '$betaUrl/b-cat': 'beta-body',
    });
    final ruleEngine = FakeRuleEngine(
      keyedRules(<String, Object>{
        'aRows': <String>['row'],
        'aName': '甲源之书',
        'aAuthor': '甲作者',
        'aIntro': '甲简介',
        'aLast': '甲末章',
        'aUrl': '$alphaUrl/books/1',
        'bRows': <String>['row'],
        'bName': '乙源之书',
        'bAuthor': '乙作者',
        'bIntro': '乙简介',
        'bLast': '乙末章',
        'bUrl': '$betaUrl/books/1',
      }),
    );
    final services = createDefaultAppServices(
      // 乙源放首位：若首次去逛逛未定位到甲源，默认展开的会是乙源。
      repository: InMemoryBookSourceRepository(initialSources: [beta, alpha]),
      staticExternalSources: true,
      innerHttpClient: client,
      ruleEngine: ruleEngine,
    );
    addTearDown(services.close);
    final importService = _RecordingImportService(services);
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();

    await tester.pumpWidget(
      ReaderApp(controller: controller, importService: importService),
    );
    await tester.pumpAndSettle();
    expect(find.text('你的书架还是空的'), findsOneWidget);

    Finder rowAction(String url, String label) => find.descendant(
      of: find.byKey(ValueKey(url)),
      matching: find.text(label),
    );

    // 书源管理 → 对已启用甲源点『去逛逛』：发现页定位到甲源（非默认展开的乙源）。
    await _tapNavTab(tester, '书源');
    expect(find.byType(BookSourcesPage), findsOneWidget);
    expect(find.text('显示 2 / 2 个书源'), findsOneWidget);
    await _tap(tester, rowAction(alphaUrl, '去逛逛'));
    expect(find.byType(DiscoverPage), findsOneWidget);
    expect(find.text('2 / 2 个发现书源'), findsOneWidget);
    expect(_sourceHeading('甲源'), findsOneWidget);
    expect(_sourceHeading('乙源'), findsOneWidget);
    expect(_choice('甲分类'), findsOneWidget);
    expect(_choice('乙分类'), findsNothing);
    expect(client.requests, isEmpty);
    expect(importService.requests, isEmpty);

    // 发现内手动切到乙源：展开乙源并进入乙源分类结果视图（只命中离线 fake）。
    await _tap(tester, _sourceHeading('乙源'));
    expect(_choice('乙分类'), findsOneWidget);
    await _tap(tester, _choice('乙分类'));
    expect(find.byType(CategoryBookList), findsOneWidget);
    expect(_action('书源目录'), findsOneWidget);
    expect(find.text('乙源之书'), findsWidgets);
    expect(find.text('甲源之书'), findsNothing);
    expect(client.requests.map((request) => request.url), <String>[
      '$betaUrl/b-cat',
    ]);

    // 回书源管理页 → 对同一已启用甲源再次点『去逛逛』：应切回甲源并退出乙源结果视图。
    await _tapNavTab(tester, '书源');
    expect(find.byType(BookSourcesPage), findsOneWidget);
    expect(rowAction(alphaUrl, '去逛逛'), findsOneWidget);
    await _tap(tester, rowAction(alphaUrl, '去逛逛'));
    expect(find.byType(DiscoverPage), findsOneWidget);
    expect(find.byType(CategoryBookList), findsNothing);
    expect(find.text('乙源之书'), findsNothing);
    expect(_choice('甲分类'), findsOneWidget);
    expect(client.requests.map((request) => request.url), <String>[
      '$betaUrl/b-cat',
    ]);

    // 甲源面板内『在这个书源里搜书』→ 进入甲源范围的搜书页，返回发现页。
    final alphaSearch = find.descendant(
      of: find.byKey(const ValueKey(alphaUrl)),
      matching: _action('在这个书源里搜书'),
    );
    expect(alphaSearch, findsOneWidget);
    await _tap(tester, alphaSearch);
    expect(find.byType(BookSearchPage), findsOneWidget);
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:$alphaUrl',
    );
    expect(find.text('1 个书源参与搜书'), findsOneWidget);
    expect(importService.requests, isEmpty);
    expect(client.requests.map((request) => request.url), <String>[
      '$betaUrl/b-cat',
    ]);
    expect(find.byType(BookResultRow), findsNothing);

    await _tap(tester, find.byTooltip('返回'));
    expect(find.byType(BookSearchPage), findsNothing);
    expect(find.byType(DiscoverPage), findsOneWidget);

    // 全程未加入书架、未伪造书目。
    await _tapNavTab(tester, '书架');
    expect(find.text('你的书架还是空的'), findsOneWidget);
    expect(find.byType(ShelfBookCard), findsNothing);
    expect(controller.books, isEmpty);
    expect(find.textContaining('已加入'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 ReaderApp 壳层：同址替换导入 02 后统计提示、管理页与发现页刷新新配置且仅一份、0 请求', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 2000);
    addTearDown(tester.view.reset);

    final client = FakeSourceHttpClient(const <String, Object>{});
    final repository = InMemoryBookSourceRepository(initialSources: const []);
    final services = createDefaultAppServices(
      repository: repository,
      staticExternalSources: true,
      innerHttpClient: client,
    );
    addTearDown(services.close);
    final importService = _RecordingImportService(services);
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();

    await tester.pumpWidget(
      ReaderApp(controller: controller, importService: importService),
    );
    await tester.pumpAndSettle();

    // --- 第一轮：真实空书架路径导入 01，新增 1 条、入架 0 本 ---
    expect(find.text('你的书架还是空的'), findsOneWidget);
    await _tap(tester, find.widgetWithText(OutlinedButton, '添加书源').first);
    expect(find.byType(Dialog), findsOneWidget);
    await tester.enterText(
      _dialogFinder(find.byType(TextField)),
      _fixture('01-liubai-single.json'),
    );
    await tester.pump();
    await _tap(tester, _dialogFinder(find.text('识别并预览')));
    expect(_dialogFinder(find.text('确认导入书源')), findsOneWidget);
    expect(_dialogFinder(find.textContaining('新增 1')), findsWidgets);
    await _tap(tester, _dialogFinder(find.text('保存所选书源')));
    expect(_dialogFinder(find.text('搜索并加入书架')), findsOneWidget);
    expect(_dialogFinder(find.text('成功导入 1 个书源。')), findsOneWidget);
    expect(_dialogFinder(find.textContaining('已加入')), findsNothing);
    expect(controller.books, isEmpty);
    await _tap(tester, _dialogFinder(find.text('完成')));
    expect(find.byType(Dialog), findsNothing);

    // 新增落库按 canonical 补根尾斜杠，仓库仅 1 条。
    const liubaiKey = '$_liubaiUrl/';
    var all = await services.repository.getAll();
    expect(all, hasLength(1));
    expect(all.single.bookSourceUrl, liubaiKey);
    expect(all.single.bookSourceName, '留白书局');
    expect(all.single.bookSourceGroup, '随笔');
    expect(all.single.enabled, isTrue);
    expect(all.single.enabledExplore, isFalse);
    expect(all.single.lastUpdateTime, 1700000000000);

    // 书源管理首轮数据：尚未连接，开启发现默认关闭。
    await _tapNavTab(tester, '书源');
    expect(find.byType(BookSourcesPage), findsOneWidget);
    expect(find.text('显示 1 / 1 个书源'), findsOneWidget);
    expect(find.text('留白书局'), findsOneWidget);
    expect(find.textContaining('随笔'), findsWidgets);
    expect(find.text('文本 · 已启用 · 尚未连接'), findsOneWidget);
    expect(tester.widget<Switch>(_switchFor(liubaiKey, '参与搜书')).value, isTrue);
    expect(tester.widget<Switch>(_switchFor(liubaiKey, '开启发现')).value, isFalse);

    // --- 第二轮：从真实书源页「导入书源」再次导入同址 02，取消保留本地设置 ---
    await _openBatchImport(tester, '02-liubai-update.json');
    expect(_dialogFinder(find.textContaining('可更新 1')), findsOneWidget);
    final preserve = find.ancestor(
      of: find.text('保留本地名称、分组及搜索 / 发现开关'),
      matching: find.byType(CheckboxListTile),
    );
    expect(preserve, findsOneWidget);
    expect(tester.widget<CheckboxListTile>(preserve).value, isTrue);
    await _tap(tester, preserve);
    expect(tester.widget<CheckboxListTile>(preserve).value, isFalse);

    await _tap(tester, _dialogFinder(find.text('保存所选书源')));
    expect(_dialogFinder(find.text('搜索并加入书架')), findsOneWidget);
    expect(_dialogFinder(find.text('成功更新 1 个。')), findsOneWidget);
    expect(_dialogFinder(find.textContaining('已加入')), findsNothing);
    expect(controller.books, isEmpty);
    await _tap(tester, _dialogFinder(find.text('完成')));
    expect(find.byType(Dialog), findsNothing);

    // 同址替换：仍只有 1 条，字段改为 02 新配置，无重复新增。
    all = await services.repository.getAll();
    expect(all, hasLength(1));
    final saved = all.single;
    expect(saved.bookSourceUrl, liubaiKey);
    expect(saved.bookSourceName, '留白书局');
    expect(saved.bookSourceGroup, '旧书');
    expect(saved.enabled, isFalse);
    expect(saved.enabledExplore, isTrue);
    expect(saved.lastUpdateTime, 1735000000000);
    expect(isStaticExternalSource(saved), isTrue);

    // 回到管理页即见新配置：分组旧书、已停用、开启发现开启，仅 1 份。
    expect(find.byType(BookSourcesPage), findsOneWidget);
    expect(find.text('显示 1 / 1 个书源'), findsOneWidget);
    expect(find.text('留白书局'), findsOneWidget);
    expect(find.textContaining('旧书'), findsWidgets);
    expect(find.textContaining('随笔'), findsNothing);
    expect(find.text('文本 · 已停用 · 尚未连接'), findsOneWidget);
    expect(tester.widget<Switch>(_switchFor(liubaiKey, '参与搜书')).value, isFalse);
    expect(tester.widget<Switch>(_switchFor(liubaiKey, '开启发现')).value, isTrue);

    // 发现页刷新：新开启发现的留白书局出现且只出现一次。
    await _tapNavTab(tester, '发现');
    expect(find.byType(DiscoverPage), findsOneWidget);
    expect(find.text('1 / 1 个发现书源'), findsOneWidget);
    expect(_sourceHeading('留白书局'), findsOneWidget);

    // 全程 0 出站请求、书架仍为空、未伪造书目。
    expect(client.requests, isEmpty);
    expect(importService.requests, isEmpty);
    expect(controller.books, isEmpty);
    await _tapNavTab(tester, '书架');
    expect(find.text('你的书架还是空的'), findsOneWidget);
    expect(find.byType(ShelfBookCard), findsNothing);
    expect(find.textContaining('已加入'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实 ReaderApp 壳层：同址异名书源一次与分批新增并存、独立复用与搜索选择、导入互不覆盖', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 2000);
    addTearDown(tester.view.reset);

    const twinUrl = 'https://twin.example';
    const twinKey = 'https://twin.example/';

    Map<String, dynamic> twinSource({
      required String name,
      required String group,
      required String path,
      required int lastUpdateTime,
      bool enabled = true,
      bool enabledExplore = false,
    }) => <String, dynamic>{
      'bookSourceUrl': twinUrl,
      'bookSourceName': name,
      'bookSourceGroup': group,
      'bookSourceType': 0,
      'enabled': enabled,
      'enabledExplore': enabledExplore,
      'lastUpdateTime': lastUpdateTime,
      'searchUrl': '$twinUrl/search/$path?q={{key}}',
      'ruleSearch': <String, dynamic>{
        'bookList': 'class.book-list@tag.li',
        'name': 'tag.a@text',
        'author': 'class.author@text',
        'bookUrl': 'tag.a@href',
      },
    };

    String fingerprint(BookSource source) => <Object?>[
      source.sourceKey,
      source.bookSourceUrl,
      source.bookSourceName,
      source.bookSourceGroup,
      source.enabled,
      source.enabledExplore,
      source.lastUpdateTime,
      source.searchUrl,
    ].join('|');

    Map<String, String> fingerprints(List<BookSource> sources) =>
        <String, String>{
          for (final source in sources) source.sourceKey: fingerprint(source),
        };

    final client = FakeSourceHttpClient(const <String, Object>{});
    final repository = InMemoryBookSourceRepository(initialSources: const []);
    final services = createDefaultAppServices(
      repository: repository,
      innerHttpClient: client,
    );
    addTearDown(services.close);
    final importService = _RecordingImportService(
      services,
      onSearch: (source, keyword) {
        if (keyword != '雾港') return const <SearchBook>[];
        final bookName = switch (source.bookSourceName.trim()) {
          '同址甲' => '甲之书',
          '同址乙' => '乙之书',
          '同址丙' => '丙之书',
          _ => '未知之书',
        };
        return <SearchBook>[
          SearchBook(
            name: bookName,
            author: '雾港作者',
            bookUrl: '$twinKey/book/${source.sourceKey}',
            origin: source.sourceKey,
            originName: source.bookSourceName,
          ),
        ];
      },
    );
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);
    await controller.load();

    await tester.pumpWidget(
      ReaderApp(controller: controller, importService: importService),
    );
    await tester.pumpAndSettle();

    // --- 第一轮：空书架一次导入同址异名两条 + 同址同名重复项，新增 2、冲突 1 ---
    expect(find.text('你的书架还是空的'), findsOneWidget);
    await _tap(tester, find.widgetWithText(OutlinedButton, '添加书源').first);
    expect(find.byType(Dialog), findsOneWidget);
    expect(_dialogFinder(find.text('添加书源')), findsOneWidget);
    await tester.enterText(
      _dialogFinder(find.byType(TextField)),
      jsonEncode(<Map<String, dynamic>>[
        twinSource(
          name: '同址甲',
          group: '甲组',
          path: 'alpha',
          lastUpdateTime: 1700000000000,
        ),
        twinSource(
          name: '同址乙',
          group: '乙组',
          path: 'beta',
          lastUpdateTime: 1700000001000,
        ),
        twinSource(
          name: '同址甲',
          group: '重复组',
          path: 'alpha-dup',
          lastUpdateTime: 1700000002000,
        ),
      ]),
    );
    await tester.pump();
    await _tap(tester, _dialogFinder(find.text('识别并预览')));
    expect(_dialogFinder(find.text('确认导入书源')), findsOneWidget);
    expect(_dialogFinder(find.text('新增 2')), findsOneWidget);
    expect(_dialogFinder(find.text('可更新 0')), findsOneWidget);
    expect(_dialogFinder(find.text('已存在 0')), findsOneWidget);
    expect(_dialogFinder(find.text('冲突 1')), findsOneWidget);
    expect(_dialogFinder(find.text('无效 0')), findsOneWidget);
    expect(_dialogFinder(find.text('已选：新增 2 个，替换 0 个')), findsOneWidget);
    expect(_dialogFinder(find.text('保留本地名称、分组及搜索 / 发现开关')), findsNothing);
    await _tap(tester, _dialogFinder(find.text('保存所选书源')));
    expect(_dialogFinder(find.text('搜索并加入书架')), findsOneWidget);
    expect(_dialogFinder(find.text('成功导入 2 个书源，另有 1 个未通过校验。')), findsOneWidget);
    expect(_dialogFinder(find.textContaining('已加入')), findsNothing);
    expect(controller.books, isEmpty);
    await _tap(tester, _dialogFinder(find.text('完成')));
    expect(find.byType(Dialog), findsNothing);

    // 两条同址记录各占独立 identity：首条沿用规范 URL 键，第二条使用非 HTTP 本地键。
    var all = await repository.getAll();
    expect(all, hasLength(2));
    expect(all.map((source) => source.bookSourceName).toSet(), <String>{
      '同址甲',
      '同址乙',
    });
    final first = all.firstWhere((source) => source.bookSourceName == '同址甲');
    final second = all.firstWhere((source) => source.bookSourceName == '同址乙');
    for (final source in <BookSource>[first, second]) {
      expect(source.bookSourceUrl, twinKey);
      expect(source.enabled, isTrue);
      expect(source.enabledExplore, isFalse);
    }
    expect(first.bookSourceGroup, '甲组');
    expect(second.bookSourceGroup, '乙组');
    expect(first.lastUpdateTime, 1700000000000);
    expect(second.lastUpdateTime, 1700000001000);
    expect(first.sourceKey, twinKey);
    expect(second.sourceKey, isNot(twinKey));
    expect(second.sourceKey.startsWith('http'), isFalse);

    // 书源管理页并列显示两条同址书源，各自拥有独立开关。
    await _tapNavTab(tester, '书源');
    expect(find.byType(BookSourcesPage), findsOneWidget);
    expect(find.text('显示 2 / 2 个书源'), findsOneWidget);
    expect(find.text('同址甲'), findsOneWidget);
    expect(find.text('同址乙'), findsOneWidget);
    expect(find.text('文本 · 已启用'), findsNWidgets(2));
    expect(find.text(twinKey), findsNWidgets(2));
    expect(find.byKey(ValueKey(first.sourceKey)), findsOneWidget);
    expect(find.byKey(ValueKey(second.sourceKey)), findsOneWidget);
    expect(
      tester.widget<Switch>(_switchFor(first.sourceKey, '参与搜书')).value,
      isTrue,
    );
    expect(
      tester.widget<Switch>(_switchFor(second.sourceKey, '参与搜书')).value,
      isTrue,
    );

    // 关闭一条的参与搜书不影响同址的另一条。
    await _tap(tester, _switchFor(first.sourceKey, '参与搜书'));
    expect((await repository.getByUrl(first.sourceKey))!.enabled, isFalse);
    expect((await repository.getByUrl(second.sourceKey))!.enabled, isTrue);
    expect(
      tester.widget<Switch>(_switchFor(first.sourceKey, '参与搜书')).value,
      isFalse,
    );
    expect(
      tester.widget<Switch>(_switchFor(second.sourceKey, '参与搜书')).value,
      isTrue,
    );
    await _tap(tester, _switchFor(first.sourceKey, '参与搜书'));
    expect((await repository.getByUrl(first.sourceKey))!.enabled, isTrue);
    expect((await repository.getByUrl(second.sourceKey))!.enabled, isTrue);

    // 管理页复用第二条「去搜书」：搜索范围锁定该 sourceKey，只请求该条。
    await _tap(
      tester,
      find.descendant(
        of: find.byKey(ValueKey(second.sourceKey)),
        matching: find.text('去搜书'),
      ),
    );
    expect(find.byType(BookSearchPage), findsOneWidget);
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:${second.sourceKey}',
    );
    expect(find.text('1 个书源参与搜书'), findsOneWidget);
    await _keyboardSearch(tester, '雾港');
    expect(importService.sourceKeys, <String>[second.sourceKey]);
    expect(importService.requests, <(String, String)>[(twinKey, '雾港')]);
    expect(find.text('乙之书'), findsWidgets);
    expect(find.text('甲之书'), findsNothing);
    expect(find.text('1 部作品 · 1 个候选来源'), findsOneWidget);
    await _tap(tester, find.byTooltip('返回'));
    expect(find.byType(BookSearchPage), findsNothing);
    expect(find.byType(BookSourcesPage), findsOneWidget);

    // 书架去搜书为全量范围：两个源各自独立出书，可切换来源范围单选。
    await _tapNavTab(tester, '书架');
    expect(find.text('你的书架还是空的'), findsOneWidget);
    await _tap(tester, find.widgetWithText(OutlinedButton, '搜书'));
    expect(find.byType(BookSearchPage), findsOneWidget);
    expect(tester.widget<DropdownButton<String>>(_scope).value, 'all');
    expect(find.text('2 个书源参与搜书'), findsOneWidget);
    final beforeAll = importService.sourceKeys.length;
    await _keyboardSearch(tester, '雾港');
    final allKeys = importService.sourceKeys.sublist(beforeAll);
    expect(allKeys, hasLength(2));
    expect(allKeys.toSet(), <String>{first.sourceKey, second.sourceKey});
    expect(find.text('甲之书'), findsWidgets);
    expect(find.text('乙之书'), findsWidgets);
    expect(find.text('1 个来源'), findsNWidgets(2));
    expect(find.text('2 部作品 · 2 个候选来源'), findsOneWidget);

    final beforeScope = importService.sourceKeys.length;
    await tester.tap(_scope);
    await tester.pumpAndSettle();
    await tester.tap(find.text('同址甲').last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:${first.sourceKey}',
    );
    expect(importService.sourceKeys.sublist(beforeScope), <String>[
      first.sourceKey,
    ]);
    expect(find.text('甲之书'), findsWidgets);
    expect(find.text('乙之书'), findsNothing);
    expect(find.text('1 部作品 · 1 个候选来源'), findsOneWidget);
    await _tap(tester, find.byTooltip('返回'));
    expect(find.byType(BookSearchPage), findsNothing);

    // --- 第二轮：已存在两条同址源后，从书源页分批导入同址第三名，不覆盖前两条 ---
    await _tapNavTab(tester, '书源');
    expect(find.byType(BookSourcesPage), findsOneWidget);
    final beforeBatch = fingerprints(all);
    await _tap(tester, find.text('导入书源'));
    expect(find.byType(Dialog), findsOneWidget);
    expect(_dialogFinder(find.text('搜索并加入书架')), findsOneWidget);
    await _tap(tester, _dialogFinder(find.text('再导入一个')));
    expect(_dialogFinder(find.text('添加书源')), findsOneWidget);
    await tester.enterText(
      _dialogFinder(find.byType(TextField)),
      jsonEncode(
        twinSource(
          name: '同址丙',
          group: '丙组',
          path: 'gamma',
          lastUpdateTime: 1740000000000,
        ),
      ),
    );
    await tester.pump();
    await _tap(tester, _dialogFinder(find.text('识别并预览')));
    expect(_dialogFinder(find.text('确认导入书源')), findsOneWidget);
    expect(_dialogFinder(find.text('新增 1')), findsOneWidget);
    expect(_dialogFinder(find.text('可更新 0')), findsOneWidget);
    expect(_dialogFinder(find.text('已存在 0')), findsOneWidget);
    expect(_dialogFinder(find.text('冲突 0')), findsOneWidget);
    expect(_dialogFinder(find.text('无效 0')), findsOneWidget);
    expect(_dialogFinder(find.text('已选：新增 1 个，替换 0 个')), findsOneWidget);
    await _tap(tester, _dialogFinder(find.text('保存所选书源')));
    expect(_dialogFinder(find.text('成功导入 1 个书源。')), findsOneWidget);
    await _tap(tester, _dialogFinder(find.text('完成')));
    expect(find.byType(Dialog), findsNothing);

    all = await repository.getAll();
    expect(all, hasLength(3));
    final third = all.firstWhere((source) => source.bookSourceName == '同址丙');
    expect(third.bookSourceUrl, twinKey);
    expect(third.bookSourceGroup, '丙组');
    expect(third.lastUpdateTime, 1740000000000);
    expect(<String>{
      first.sourceKey,
      second.sourceKey,
      third.sourceKey,
    }, hasLength(3));
    expect(third.sourceKey.startsWith('http'), isFalse);
    var afterBatch = fingerprints(all);
    expect(afterBatch[first.sourceKey], beforeBatch[first.sourceKey]);
    expect(afterBatch[second.sourceKey], beforeBatch[second.sourceKey]);
    expect(afterBatch[third.sourceKey], isNot(beforeBatch[first.sourceKey]));
    expect(find.text('显示 3 / 3 个书源'), findsOneWidget);
    expect(find.text('同址甲'), findsOneWidget);
    expect(find.text('同址乙'), findsOneWidget);
    expect(find.text('同址丙'), findsOneWidget);
    expect(find.text('文本 · 已启用'), findsNWidgets(3));

    // --- 第三轮：同址同名（含首尾空白）较新配置仍按更新处理，保留本地名称/分组/开关 ---
    await _tap(tester, find.text('导入书源'));
    expect(_dialogFinder(find.text('搜索并加入书架')), findsOneWidget);
    await _tap(tester, _dialogFinder(find.text('再导入一个')));
    expect(_dialogFinder(find.text('添加书源')), findsOneWidget);
    await tester.enterText(
      _dialogFinder(find.byType(TextField)),
      jsonEncode(
        twinSource(
          name: ' 同址甲 ',
          group: '新甲组',
          path: 'alpha-v2',
          lastUpdateTime: 1750000000000,
          enabled: false,
          enabledExplore: true,
        ),
      ),
    );
    await tester.pump();
    await _tap(tester, _dialogFinder(find.text('识别并预览')));
    expect(_dialogFinder(find.text('确认导入书源')), findsOneWidget);
    expect(_dialogFinder(find.text('可更新 1')), findsOneWidget);
    expect(_dialogFinder(find.text('新增 0')), findsOneWidget);
    expect(_dialogFinder(find.text('已存在 0')), findsOneWidget);
    expect(_dialogFinder(find.text('冲突 0')), findsOneWidget);
    expect(_dialogFinder(find.text('无效 0')), findsOneWidget);
    expect(_dialogFinder(find.text('已选：新增 0 个，替换 1 个')), findsOneWidget);
    final preserve = find.ancestor(
      of: find.text('保留本地名称、分组及搜索 / 发现开关'),
      matching: find.byType(CheckboxListTile),
    );
    expect(preserve, findsOneWidget);
    expect(tester.widget<CheckboxListTile>(preserve).value, isTrue);
    await _tap(tester, _dialogFinder(find.text('保存所选书源')));
    expect(_dialogFinder(find.text('成功更新 1 个。')), findsOneWidget);
    expect(_dialogFinder(find.textContaining('已加入')), findsNothing);
    await _tap(tester, _dialogFinder(find.text('完成')));
    expect(find.byType(Dialog), findsNothing);

    all = await repository.getAll();
    expect(all, hasLength(3));
    final updated = all.firstWhere(
      (source) => source.sourceKey == first.sourceKey,
    );
    expect(updated.bookSourceUrl, twinKey);
    expect(updated.bookSourceName, '同址甲');
    expect(updated.bookSourceGroup, '甲组');
    expect(updated.enabled, isTrue);
    expect(updated.enabledExplore, isFalse);
    expect(updated.searchUrl, '$twinUrl/search/alpha-v2?q={{key}}');
    expect(updated.lastUpdateTime, 1750000000000);
    final afterUpdate = fingerprints(all);
    expect(afterUpdate[second.sourceKey], afterBatch[second.sourceKey]);
    expect(afterUpdate[third.sourceKey], afterBatch[third.sourceKey]);
    expect(afterUpdate.keys.toSet(), afterBatch.keys.toSet());
    expect(afterUpdate[first.sourceKey], isNot(afterBatch[first.sourceKey]));
    expect(find.text('显示 3 / 3 个书源'), findsOneWidget);
    expect(find.text('文本 · 已启用'), findsNWidgets(3));
    expect(find.textContaining('新甲组'), findsNothing);

    // --- 第四轮：同址同名较旧配置归为已存在，默认不勾选，关闭后不写入 ---
    final beforeExisting = fingerprints(all);
    await _tap(tester, find.text('导入书源'));
    expect(_dialogFinder(find.text('搜索并加入书架')), findsOneWidget);
    await _tap(tester, _dialogFinder(find.text('再导入一个')));
    expect(_dialogFinder(find.text('添加书源')), findsOneWidget);
    await tester.enterText(
      _dialogFinder(find.byType(TextField)),
      jsonEncode(
        twinSource(
          name: '同址乙',
          group: '乙组新',
          path: 'beta-old',
          lastUpdateTime: 1000,
        ),
      ),
    );
    await tester.pump();
    await _tap(tester, _dialogFinder(find.text('识别并预览')));
    expect(_dialogFinder(find.text('确认导入书源')), findsOneWidget);
    expect(_dialogFinder(find.text('已存在 1')), findsOneWidget);
    expect(_dialogFinder(find.text('可更新 0')), findsOneWidget);
    expect(_dialogFinder(find.text('新增 0')), findsOneWidget);
    expect(_dialogFinder(find.text('冲突 0')), findsOneWidget);
    expect(_dialogFinder(find.text('无效 0')), findsOneWidget);
    expect(_dialogFinder(find.text('已选：新增 0 个，替换 0 个')), findsOneWidget);
    expect(_dialogFinder(find.text('保留本地名称、分组及搜索 / 发现开关')), findsOneWidget);
    await _tap(tester, _dialogFinder(find.byTooltip('关闭')));
    expect(find.byType(Dialog), findsNothing);

    all = await repository.getAll();
    expect(all, hasLength(3));
    expect(fingerprints(all), beforeExisting);
    expect(find.byType(BookSourcesPage), findsOneWidget);
    expect(find.text('显示 3 / 3 个书源'), findsOneWidget);
    expect(find.text('同址甲'), findsOneWidget);
    expect(find.text('同址乙'), findsOneWidget);
    expect(find.text('同址丙'), findsOneWidget);
    expect(find.textContaining('乙组新'), findsNothing);
    expect(client.requests, isEmpty);
    expect(controller.books, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
