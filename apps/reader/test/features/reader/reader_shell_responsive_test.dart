import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/rules.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/book_cover.dart';
import 'package:legado_cross/features/reader/presentation/book_search_page.dart';
import 'package:legado_cross/features/reader/presentation/book_sources_page.dart';
import 'package:legado_cross/features/reader/presentation/discover_page.dart';
import 'package:legado_cross/features/reader/presentation/ai_assistant/ai_assistant_tab.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/shelf_components.dart';
import 'package:legado_cross/features/reader/presentation/shelf_page.dart';
import 'package:legado_cross/features/reader/presentation/sidebar_navigation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/parser/parser_test_support.dart';

// ReaderShell 跨断点回归：真实 ReaderApp / ReaderShell + 真实书架、发现、书源管理、搜书页，
// 离线内存存储 + 假书源搜索，不触网、不调用模型、不读写用户数据。
// 覆盖壳层在 599/600（手机↔平板悬浮抽屉）与 1199/1200（平板悬浮抽屉↔桌面 232px 常驻侧栏）切换时：
// - 非首页 tab 保留，筛选输入与所属 State 保持；
// - 手机 / 平板抽屉占 0 宽（正文满宽），收起时在屏外；可见输入不越过导航区域，无双底栏 / 双侧栏；
// - 可从非首页 tab 返回书架；
// - 桌面 Ctrl+K 真实打开搜书、提交查询并返回书架。

const _shelfSourceUrl = 'https://one.example';
const _discoverUrl = 'https://discover.example';
const _secondDiscoverUrl = 'https://discover-two.example';
const _discoverFilter = '山川';
const _sourcesFilter = '松窗';
const _searchQuery = '雾港';

const _textSource = BookSource(
  bookSourceUrl: _shelfSourceUrl,
  bookSourceName: '松窗书房',
  bookSourceGroup: '古典',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);

// 发现书源带可解析的发现入口，供发现页按名称与分组筛选；每个测试内按需构造独立实例。
BookSource _discoverSource(String name, String url, {String group = '发现'}) =>
    BookSource.fromJson(<String, dynamic>{
      'bookSourceName': name,
      'bookSourceUrl': url,
      'bookSourceGroup': group,
      'bookSourceType': 0,
      'enabled': true,
      'enabledExplore': true,
      'exploreUrl': '[{"title":"人文","url":"$url/humanities"}]',
      'ruleExplore': <String, dynamic>{
        'bookList': 'rows',
        'name': 'name',
        'author': 'author',
        'intro': 'intro',
        'lastChapter': 'last',
        'bookUrl': 'url',
      },
    });

const _searchResult = SearchBook(
  name: '雾港来信',
  author: '林舟',
  bookUrl: 'https://one.example/book/1',
  origin: _shelfSourceUrl,
  originName: '松窗书房',
);

/// 只接管书源搜索并记录请求，任何路径都不触网。
class _RecordingSearchService extends SourceImportService {
  _RecordingSearchService(super.services);

  final List<(String, String)> requests = <(String, String)>[];

  @override
  Future<List<SearchBook>> search(BookSource source, String keyword) async {
    requests.add((source.bookSourceUrl, keyword.trim()));
    if (source.bookSourceUrl != _shelfSourceUrl) {
      return const <SearchBook>[];
    }
    return const <SearchBook>[_searchResult];
  }
}

class _ShellHarness {
  _ShellHarness({required this.search, required this.controller});

  final _RecordingSearchService search;
  final ReaderController controller;
}

Future<_ShellHarness> _pumpShell(
  WidgetTester tester, {
  required Size size,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);

  final services = createDefaultAppServices(
    initialSources: <BookSource>[
      _textSource,
      _discoverSource('山川文库', _discoverUrl, group: '地理'),
      _discoverSource('白鹭文苑', _secondDiscoverUrl, group: '文学'),
    ],
    ruleEngine: FakeRuleEngine((request) => many(<String>[])),
  );
  final controller = ReaderController(
    storage: InMemoryReaderStorage(),
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  addTearDown(controller.dispose);
  final search = _RecordingSearchService(services);
  await tester.pumpWidget(
    ReaderApp(controller: controller, importService: search),
  );
  await tester.pumpAndSettle();
  return _ShellHarness(search: search, controller: controller);
}

Future<void> _resize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await tester.pumpAndSettle();
}

Future<void> _tapFinder(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

/// 收集并清空当前挂起异常，便于同时验证 State/文本与 tester 无异常。
List<Object> _drainExceptions(WidgetTester tester) {
  final errors = <Object>[];
  while (true) {
    final error = tester.takeException();
    if (error == null) break;
    errors.add(error);
  }
  return errors;
}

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

/// 侧栏入口按 ModuAction 语义标签点击：移动档先展开悬浮抽屉，桌面常驻侧栏直接点。
Future<void> _tapNav(WidgetTester tester, String label) async {
  if (tester.view.physicalSize.width < 1200) {
    await _openDrawer(tester);
  }
  await _tapFinder(tester, _shelfNav(label).last);
}

Future<void> _focusInsideShelf(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context != null &&
        context.findAncestorWidgetOfExactType<ShelfPage>() != null &&
        context.findAncestorWidgetOfExactType<EditableText>() == null) {
      return;
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  fail('Tab 未能把焦点移入书架页内');
}

/// 当前主题下所有侧栏底色容器；用于确认任一时刻只有一套侧栏。
Finder _sidebarBoxes(WidgetTester tester, Finder contextFinder) {
  final color = ModuPalette.of(tester.element(contextFinder)).sidebar;
  return find.byWidgetPredicate(
    (widget) => widget is ColoredBox && widget.color == color,
  );
}

Finder _sourceHeading(String name) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label.startsWith('$name，'),
);

Finder _shelfNav(String label) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label == label,
);

/// 封面占位 [BookCover] 也会渲染书名，这里只匹配结果行正文里的书名。
Finder _title(String text) => find.byElementPredicate(
  (element) =>
      element.widget is Text &&
      (element.widget as Text).data == text &&
      element.findAncestorWidgetOfExactType<BookCover>() == null,
);

void _expectOnShelf(WidgetTester tester, {required Size viewport}) {
  expect(
    find.byType(ShelfPage),
    findsOneWidget,
    reason: '回到书架 tab 应显示真实 ShelfPage',
  );
  expect(find.byType(DiscoverPage), findsNothing);
  expect(find.byType(BookSourcesPage), findsNothing);
  // 全档位取消底部标签栏：书架自带一套侧栏；手机 / 平板为悬浮抽屉（宽 min(64vw,240)，
  // 默认收起在屏外，正文满宽），桌面 ≥1200 常驻 232px。
  expect(find.byType(NavigationBar), findsNothing, reason: '书架不再使用底部标签栏');
  expect(find.byType(ShelfSidebar), findsOneWidget);
  final overlay = viewport.width < 1200;
  final drawerWidth = math.min(viewport.width * 0.64, 240.0);
  expect(
    tester.getSize(find.byType(ShelfSidebar)).width,
    overlay ? drawerWidth : 232.0,
  );
  expect(
    tester.getTopLeft(find.byType(ShelfSidebar)).dx,
    overlay ? -drawerWidth : 0,
    reason: overlay ? '移动档抽屉默认收起在屏外' : '桌面 232px 侧栏常驻贴左缘',
  );
  final workspace = tester.getRect(
    find.byKey(const ValueKey('shelf-workspace')),
  );
  expect(workspace.left, overlay ? 0 : 232, reason: '手机 / 平板正文满宽，桌面让出 232px');
  expect(workspace.width, overlay ? viewport.width : viewport.width - 232);
  expect(
    _sidebarBoxes(tester, find.byType(ShelfPage)),
    findsOneWidget,
    reason: '书架 tab 只应有书架自带的一侧栏',
  );
}

/// 断言当前仍停留在指定非首页 tab，并且根据视口宽度只存在一套壳层导航。
void _expectShellTab(
  WidgetTester tester, {
  required Type page,
  required int tabIndex,
  required String input,
  required TextEditingController inputController,
  required Size viewport,
}) {
  expect(find.byType(page), findsOneWidget, reason: '跨断点后应保留非首页 tab');
  expect(find.byType(ShelfPage), findsNothing, reason: '非首页 tab 不应回落到书架');

  final field = find.byType(TextField);
  expect(field, findsOneWidget);
  expect(
    tester.widget<TextField>(field).controller,
    same(inputController),
    reason: '跨断点应保留同一个筛选输入控制器',
  );
  expect(inputController.text, input, reason: '跨断点应保留筛选输入内容');

  final fieldRect = tester.getRect(field);
  final overlay = viewport.width < 1200;
  final drawerWidth = math.min(viewport.width * 0.64, 240.0);
  final sidebarWidth = overlay ? drawerWidth : 232.0;
  expect(field.hitTestable(), findsOneWidget, reason: '筛选输入应保持可见可交互');
  expect(fieldRect.left, greaterThanOrEqualTo(overlay ? 0 : sidebarWidth));
  expect(fieldRect.right, lessThanOrEqualTo(viewport.width));
  expect(fieldRect.top, greaterThanOrEqualTo(0));
  expect(fieldRect.bottom, lessThanOrEqualTo(viewport.height));

  final pageRect = tester.getRect(find.byType(page));
  final sidebars = _sidebarBoxes(tester, find.byType(page));
  expect(find.byType(NavigationBar), findsNothing, reason: '全档位取消底部导航');
  expect(sidebars, findsOneWidget, reason: '应只有一套壳层侧栏');
  expect(find.byType(ShelfSidebar), findsNothing, reason: '不应同时出现书架侧栏');
  expect(
    tester.getTopLeft(sidebars).dx,
    overlay ? -drawerWidth : 0,
    reason: overlay ? '移动档抽屉默认收起在屏外' : '桌面侧栏常驻贴左缘',
  );
  expect(tester.getSize(sidebars).width, sidebarWidth);
  expect(pageRect.left, overlay ? 0 : sidebarWidth);
  expect(pageRect.width, overlay ? viewport.width : viewport.width - sidebarWidth);
  expect(pageRect.bottom, viewport.height);
  final selectedTile = tester.widget<SidebarNavTile>(
    find.byWidgetPredicate(
      (widget) => widget is SidebarNavTile && widget.selected,
    ),
  );
  const navLabels = <String>['书架', '发现', '书源', 'AI 助手', '浏览器'];
  expect(selectedTile.label, navLabels[tabIndex], reason: '侧栏应选中当前 tab');
}

void main() {
  group('发现 tab 跨断点', () {
    testWidgets('599/600 边界保留同一 State、筛选输入与单套导航，并可返回书架', (tester) async {
      await _pumpShell(tester, size: const Size(599, 900));

      await _tapNav(tester, '发现');
      expect(find.byType(DiscoverPage), findsOneWidget);
      final stateBefore = tester.state(find.byType(DiscoverPage));
      final inputController = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      await tester.enterText(find.byType(TextField), _discoverFilter);
      await tester.pumpAndSettle();
      expect(find.text('1 / 2 个发现书源'), findsOneWidget);
      expect(_sourceHeading('山川文库'), findsOneWidget);
      expect(_sourceHeading('白鹭文苑'), findsNothing);

      _expectShellTab(
        tester,
        page: DiscoverPage,
        tabIndex: 1,
        input: _discoverFilter,
        inputController: inputController,
        viewport: const Size(599, 900),
      );

      for (final size in const <Size>[
        Size(600, 900),
        Size(599, 900),
        Size(1199, 900),
        Size(1200, 900),
      ]) {
        await _resize(tester, size);
        expect(tester.takeException(), isNull, reason: '尺寸 $size 不应出现布局异常');
        expect(
          identical(tester.state(find.byType(DiscoverPage)), stateBefore),
          isTrue,
          reason: '尺寸 $size 切换后应保留同一个发现页 State',
        );
        _expectShellTab(
          tester,
          page: DiscoverPage,
          tabIndex: 1,
          input: _discoverFilter,
          inputController: inputController,
          viewport: size,
        );
        expect(find.text('1 / 2 个发现书源'), findsOneWidget);
        expect(_sourceHeading('山川文库'), findsOneWidget);
        expect(_sourceHeading('白鹭文苑'), findsNothing);
      }

      await _tapNav(tester, '书架');
      _expectOnShelf(tester, viewport: const Size(1200, 900));
      expect(tester.takeException(), isNull);
    });

    testWidgets('1199/1200 边界保留同一 State、筛选输入与悬浮抽屉/232 侧栏宽度，并可返回书架', (
      tester,
    ) async {
      await _pumpShell(tester, size: const Size(1199, 900));
      expect(find.byType(ShelfSidebar), findsOneWidget);
      // 1199 平板：抽屉宽 min(64vw,240)=240，默认收起在屏外。
      expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
      expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -240);

      await _tapNav(tester, '发现');
      expect(find.byType(DiscoverPage), findsOneWidget);
      final stateBefore = tester.state(find.byType(DiscoverPage));
      final inputController = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      await tester.enterText(find.byType(TextField), _discoverFilter);
      await tester.pumpAndSettle();

      for (final size in const <Size>[
        Size(1199, 900),
        Size(1200, 900),
        Size(1199, 900),
      ]) {
        await _resize(tester, size);
        expect(tester.takeException(), isNull, reason: '尺寸 $size 不应出现布局异常');
        expect(
          identical(tester.state(find.byType(DiscoverPage)), stateBefore),
          isTrue,
          reason: '尺寸 $size 切换后应保留同一个发现页 State',
        );
        _expectShellTab(
          tester,
          page: DiscoverPage,
          tabIndex: 1,
          input: _discoverFilter,
          inputController: inputController,
          viewport: size,
        );
        expect(find.text('1 / 2 个发现书源'), findsOneWidget);
        expect(_sourceHeading('山川文库'), findsOneWidget);
        expect(_sourceHeading('白鹭文苑'), findsNothing);
      }

      await _tapNav(tester, '书架');
      _expectOnShelf(tester, viewport: const Size(1199, 900));
      expect(tester.takeException(), isNull);
    });

    testWidgets('发现→书架→发现往返保留筛选/分组状态，离屏页面不抛 Material 异常', (tester) async {
      await _pumpShell(tester, size: const Size(1200, 900));

      await _tapNav(tester, '发现');
      final stateBefore = tester.state(find.byType(DiscoverPage));
      final inputController = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      await tester.enterText(find.byType(TextField), _discoverFilter);
      await tester.pumpAndSettle();
      await _tapFinder(tester, find.text('全部分组'));
      await _tapFinder(tester, find.text('地理').last);
      expect(
        tester
            .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
            .value,
        '地理',
      );
      expect(find.text('1 / 2 个发现书源'), findsOneWidget);
      expect(_sourceHeading('山川文库'), findsOneWidget);
      expect(_sourceHeading('白鹭文苑'), findsNothing);

      await _tapNav(tester, '书架');
      final toShelfErrors = _drainExceptions(tester);
      expect(find.byType(ShelfPage), findsOneWidget);
      expect(find.byType(DiscoverPage), findsNothing);

      await _tapNav(tester, '发现');
      final backErrors = _drainExceptions(tester);
      expect(find.byType(DiscoverPage), findsOneWidget);
      expect(find.byType(ShelfPage), findsNothing);
      expect(
        identical(tester.state(find.byType(DiscoverPage)), stateBefore),
        isTrue,
        reason: '发现→书架→发现往返应保留同一个发现页 State',
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller,
        same(inputController),
        reason: '往返后应保留筛选输入控制器',
      );
      expect(inputController.text, _discoverFilter, reason: '往返后应保留筛选词');
      expect(
        tester
            .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
            .value,
        '地理',
        reason: '往返后应保留非默认分组',
      );
      expect(find.text('1 / 2 个发现书源'), findsOneWidget);
      _expectShellTab(
        tester,
        page: DiscoverPage,
        tabIndex: 1,
        input: _discoverFilter,
        inputController: inputController,
        viewport: const Size(1200, 900),
      );
      final errors = <Object>[...toShelfErrors, ...backErrors];
      expect(
        errors,
        isEmpty,
        reason:
            '发现→书架→发现往返不应抛离屏页面缺少 Material 等异常: '
            '${errors.map((e) => e.toString().split('\n').first).join(' | ')}',
      );
    });
  });

  group('书源管理 tab 跨断点', () {
    testWidgets('599/600 边界保留同一 State、筛选输入与单套导航，并可返回书架', (tester) async {
      await _pumpShell(tester, size: const Size(599, 900));

      await _tapNav(tester, '书源');
      expect(find.byType(BookSourcesPage), findsOneWidget);
      final stateBefore = tester.state(find.byType(BookSourcesPage));
      final inputController = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      await tester.enterText(find.byType(TextField), _sourcesFilter);
      await tester.pumpAndSettle();
      expect(find.text('显示 1 / 3 个书源'), findsOneWidget);
      expect(find.byKey(const ValueKey(_shelfSourceUrl)), findsOneWidget);
      expect(find.byKey(const ValueKey(_discoverUrl)), findsNothing);
      expect(find.byKey(const ValueKey(_secondDiscoverUrl)), findsNothing);

      _expectShellTab(
        tester,
        page: BookSourcesPage,
        tabIndex: 2,
        input: _sourcesFilter,
        inputController: inputController,
        viewport: const Size(599, 900),
      );

      for (final size in const <Size>[
        Size(600, 900),
        Size(599, 900),
        Size(1199, 900),
        Size(1200, 900),
      ]) {
        await _resize(tester, size);
        expect(tester.takeException(), isNull, reason: '尺寸 $size 不应出现布局异常');
        expect(
          identical(tester.state(find.byType(BookSourcesPage)), stateBefore),
          isTrue,
          reason: '尺寸 $size 切换后应保留同一个书源管理页 State',
        );
        _expectShellTab(
          tester,
          page: BookSourcesPage,
          tabIndex: 2,
          input: _sourcesFilter,
          inputController: inputController,
          viewport: size,
        );
        expect(find.text('显示 1 / 3 个书源'), findsOneWidget);
        expect(find.byKey(const ValueKey(_shelfSourceUrl)), findsOneWidget);
        expect(find.byKey(const ValueKey(_discoverUrl)), findsNothing);
        expect(find.byKey(const ValueKey(_secondDiscoverUrl)), findsNothing);
      }

      await _tapNav(tester, '书架');
      _expectOnShelf(tester, viewport: const Size(1200, 900));
      expect(tester.takeException(), isNull);
    });

    testWidgets('1199/1200 边界保留同一 State、筛选输入与悬浮抽屉/232 侧栏宽度，并可返回书架', (
      tester,
    ) async {
      await _pumpShell(tester, size: const Size(1199, 900));
      expect(find.byType(ShelfSidebar), findsOneWidget);
      // 1199 平板：抽屉宽 min(64vw,240)=240，默认收起在屏外。
      expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
      expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -240);

      await _tapNav(tester, '书源');
      expect(find.byType(BookSourcesPage), findsOneWidget);
      final stateBefore = tester.state(find.byType(BookSourcesPage));
      final inputController = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      await tester.enterText(find.byType(TextField), _sourcesFilter);
      await tester.pumpAndSettle();

      for (final size in const <Size>[
        Size(1199, 900),
        Size(1200, 900),
        Size(1199, 900),
      ]) {
        await _resize(tester, size);
        expect(tester.takeException(), isNull, reason: '尺寸 $size 不应出现布局异常');
        expect(
          identical(tester.state(find.byType(BookSourcesPage)), stateBefore),
          isTrue,
          reason: '尺寸 $size 切换后应保留同一个书源管理页 State',
        );
        _expectShellTab(
          tester,
          page: BookSourcesPage,
          tabIndex: 2,
          input: _sourcesFilter,
          inputController: inputController,
          viewport: size,
        );
        expect(find.text('显示 1 / 3 个书源'), findsOneWidget);
        expect(find.byKey(const ValueKey(_shelfSourceUrl)), findsOneWidget);
        expect(find.byKey(const ValueKey(_discoverUrl)), findsNothing);
        expect(find.byKey(const ValueKey(_secondDiscoverUrl)), findsNothing);
      }

      await _tapNav(tester, '书架');
      _expectOnShelf(tester, viewport: const Size(1199, 900));
      expect(tester.takeException(), isNull);
    });

    testWidgets('书源管理→书架→书源管理并跨 599→600 保留筛选与启用筛选状态', (tester) async {
      await _pumpShell(tester, size: const Size(599, 900));

      await _tapNav(tester, '书源');
      final stateBefore = tester.state(find.byType(BookSourcesPage));
      final inputController = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      await tester.enterText(find.byType(TextField), _sourcesFilter);
      await tester.pumpAndSettle();
      await _tapFinder(tester, find.text('全部书源'));
      await _tapFinder(tester, find.text('已启用').last);
      expect(find.text('已启用'), findsOneWidget);
      expect(find.text('显示 1 / 3 个书源'), findsOneWidget);

      await _tapNav(tester, '书架');
      final toShelfErrors = _drainExceptions(tester);
      expect(find.byType(ShelfPage), findsOneWidget);
      expect(find.byType(BookSourcesPage), findsNothing);

      await _resize(tester, const Size(600, 900));
      final resizeErrors = _drainExceptions(tester);
      expect(find.byType(ShelfPage), findsOneWidget);
      // 600 平板：抽屉宽 240 且收起在屏外。
      expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
      expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -240);

      await _tapNav(tester, '书源');
      final backErrors = _drainExceptions(tester);
      expect(find.byType(BookSourcesPage), findsOneWidget);
      expect(find.byType(ShelfPage), findsNothing);
      expect(
        identical(tester.state(find.byType(BookSourcesPage)), stateBefore),
        isTrue,
        reason: '书源管理→书架→书源管理并跨 599→600 应保留同一个书源管理页 State',
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller,
        same(inputController),
        reason: '跨断点往返后应保留筛选输入控制器',
      );
      expect(inputController.text, _sourcesFilter, reason: '跨断点往返后应保留筛选词');
      expect(find.text('已启用'), findsOneWidget, reason: '跨断点往返后应保留非默认启用状态筛选');
      expect(find.text('显示 1 / 3 个书源'), findsOneWidget);
      _expectShellTab(
        tester,
        page: BookSourcesPage,
        tabIndex: 2,
        input: _sourcesFilter,
        inputController: inputController,
        viewport: const Size(600, 900),
      );
      final errors = <Object>[...toShelfErrors, ...resizeErrors, ...backErrors];
      expect(
        errors,
        isEmpty,
        reason:
            '书源管理往返与跨 599→600 不应出现异常: '
            '${errors.map((e) => e.toString().split('\n').first).join(' | ')}',
      );
    });
  });

  testWidgets('桌面 Ctrl+K 在真实壳层打开搜书、提交查询并返回书架', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final harness = await _pumpShell(tester, size: const Size(1440, 900));
    expect(find.byType(ShelfPage), findsOneWidget);

    await _focusInsideShelf(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(
      find.byType(BookSearchPage),
      findsOneWidget,
      reason: '桌面 Ctrl+K 应通过真实书架快捷键打开搜书页',
    );
    final field = find.byType(TextField);
    expect(field, findsOneWidget);
    expect(tester.widget<TextField>(field).decoration?.labelText, '搜索书名或作者');

    await tester.enterText(field, _searchQuery);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(harness.search.requests, <(String, String)>[
      (_shelfSourceUrl, _searchQuery),
    ], reason: '应实际向可搜索书源发起查询');
    expect(find.text('1 部作品 · 1 个候选来源'), findsOneWidget);
    expect(_title('雾港来信'), findsOneWidget);

    await _tapFinder(tester, find.byTooltip('返回'));
    expect(find.byType(BookSearchPage), findsNothing);
    _expectOnShelf(tester, viewport: const Size(1440, 900));
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 助手 tab：窄屏图标栏 5 项可进入，跨断点保持单套导航并可返回书架', (tester) async {
    await _pumpShell(tester, size: const Size(599, 900));

    await _tapNav(tester, 'AI 助手');
    expect(find.byType(AiAssistantTab), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('ai-assistant-no-controller')),
      findsOneWidget,
    );
    expect(find.byType(ShelfPage), findsNothing);

    for (final size in const <Size>[
      Size(600, 900),
      Size(599, 900),
      Size(1199, 900),
      Size(1200, 900),
    ]) {
      await _resize(tester, size);
      expect(tester.takeException(), isNull, reason: '尺寸 $size 不应出现布局异常');
      expect(find.byType(AiAssistantTab), findsOneWidget);
      expect(find.byType(ShelfPage), findsNothing);
      expect(find.byType(NavigationBar), findsNothing, reason: '窄屏已取消底部标签栏');
      expect(_sidebarBoxes(tester, find.byType(AiAssistantTab)), findsOneWidget);
      expect(
        find.byType(SidebarNavTile),
        findsNWidgets(5),
        reason: '侧栏应有书架/发现/书源/AI 助手/浏览器 5 项',
      );
      final tile = tester.widget<SidebarNavTile>(
        find.byWidgetPredicate(
          (widget) => widget is SidebarNavTile && widget.label == 'AI 助手',
        ),
      );
      expect(tile.selected, isTrue, reason: '侧栏应选中 AI 助手');
    }

    await _tapNav(tester, '书架');
    _expectOnShelf(tester, viewport: const Size(1200, 900));
    expect(tester.takeException(), isNull);
  });

  testWidgets('右手模式：侧栏贴右缘、正文让位镜像，切回左手后复位', (tester) async {
    final harness = await _pumpShell(tester, size: const Size(1440, 900));

    // 默认左手：232px 侧栏贴左缘，正文在其右侧。
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, 0);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 232);

    // 切到右手：整套位置镜像，正文改在左侧留位，任一时刻仍只有一套侧栏。
    await harness.controller.updateSettings(
      harness.controller.settings.copyWith(sidebarHand: SidebarHand.right),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '右手模式不应出现布局异常');
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, 1440 - 232);
    final workspace = tester.getRect(
      find.byKey(const ValueKey('shelf-workspace')),
    );
    expect(workspace.left, 0, reason: '右手时正文让出右侧 232px');
    expect(workspace.width, 1440 - 232);
    expect(_sidebarBoxes(tester, find.byType(ShelfPage)), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);

    // 非首页 tab 同样镜像，且不出现第二套侧栏。
    await _tapNav(tester, '发现');
    expect(find.byType(DiscoverPage), findsOneWidget);
    final sidebars = _sidebarBoxes(tester, find.byType(DiscoverPage));
    expect(sidebars, findsOneWidget, reason: '右手时发现 tab 仍只有一套侧栏');
    expect(tester.getTopLeft(sidebars).dx, 1440 - 232);
    expect(find.byType(ShelfSidebar), findsNothing);

    // 切回左手：侧栏回到左缘，正文让位方向复位。
    await harness.controller.updateSettings(
      harness.controller.settings.copyWith(sidebarHand: SidebarHand.left),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getTopLeft(sidebars).dx, 0);
    expect(find.byType(DiscoverPage), findsOneWidget, reason: '换手不重置当前 tab');

    // 移动档右手镜像：抽屉收起在屏外右侧、无边缘把手，展开后抽屉贴右缘、正文仍满宽。
    await harness.controller.updateSettings(
      harness.controller.settings.copyWith(sidebarHand: SidebarHand.right),
    );
    await tester.pumpAndSettle();
    await _resize(tester, const Size(599, 900));
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('sidebar-edge-handle')),
      findsNothing,
      reason: '收起态不再显示边缘把手',
    );
    final closedDrawer = tester.getRect(
      find.byKey(const ValueKey('sidebar-drawer')),
    );
    expect(closedDrawer.left, 599, reason: '右手收起时抽屉整块在屏外右侧');
    expect(closedDrawer.width, 240);
    await _openDrawer(tester);
    final openedDrawer = tester.getRect(
      find.byKey(const ValueKey('sidebar-drawer')),
    );
    expect(openedDrawer.right, 599, reason: '右手展开时抽屉贴右缘');
    expect(openedDrawer.left, 599 - 240);
    final discoverRect = tester.getRect(find.byType(DiscoverPage));
    expect(discoverRect.left, 0, reason: '移动档正文满宽不让位');
    expect(discoverRect.width, 599);
    // 切回左手：展开中的抽屉镜像回左缘，正文仍满宽。
    await harness.controller.updateSettings(
      harness.controller.settings.copyWith(sidebarHand: SidebarHand.left),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      tester.getRect(find.byKey(const ValueKey('sidebar-drawer'))).left,
      0,
      reason: '左手展开时抽屉贴左缘',
    );
  });
}
