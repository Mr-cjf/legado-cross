import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/presentation/book_sources_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/region_status.dart';
import 'package:material_ui/material_ui.dart';

const _textSource = BookSource(
  bookSourceUrl: 'https://words.example.test/source',
  bookSourceName: '留白书局',
  bookSourceGroup: '随笔，小说',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'tag.li'),
  exploreUrl: '推荐::/explore',
  enabledExplore: false,
);

const _imageSource = BookSource(
  bookSourceUrl: 'https://pictures.example.test/source',
  bookSourceName: '连环画书局',
  bookSourceGroup: '漫画',
  bookSourceType: 2,
  exploreUrl: '最新::/explore',
  enabled: false,
  enabledExplore: false,
);

const _uncapableSource = BookSource(
  bookSourceUrl: 'https://offline.example.test/source',
  bookSourceName: '无搜索书局',
  enabled: true,
  enabledExplore: true,
  exploreUrl: '推荐::/explore',
);

const _staticExternalSource = BookSource(
  bookSourceUrl: 'https://search-only.invalid/',
  bookSourceName: '仅搜索测试源',
  bookSourceGroup: '混合批次',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'tag.li'),
  enabled: true,
  enabledExplore: false,
);

class _Repository extends InMemoryBookSourceRepository {
  _Repository({super.initialSources});

  bool failReads = false;
  bool failNextSave = false;
  Future<List<BookSource>>? pendingRead;
  final reads = <Completer<List<BookSource>>>[];
  int getAllCalls = 0;
  List<String>? deletedUrls;

  @override
  Future<List<BookSource>> getAll() async {
    getAllCalls++;
    if (pendingRead case final pending?) return pending;
    if (reads.isNotEmpty) return reads.removeAt(0).future;
    if (failReads) throw StateError('fixture read failure');
    return super.getAll();
  }

  @override
  Future<void> save(BookSource source) async {
    if (failNextSave) {
      failNextSave = false;
      throw StateError('fixture write failure');
    }
    await super.save(source);
  }

  @override
  Future<BookSourceBatchCommitResult> commitBatch({
    List<BookSource> upserts = const [],
    List<String> deleteUrls = const [],
  }) async {
    deletedUrls = List.of(deleteUrls);
    return super.commitBatch(upserts: upserts, deleteUrls: deleteUrls);
  }
}

Future<void> _pumpPage(
  WidgetTester tester,
  BookSourceRepository repository, {
  Size size = const Size(1280, 850),
  Future<void> Function(BuildContext)? onImport,
  ValueChanged<BookSource>? onSearchSource,
  ValueChanged<BookSource>? onDiscoverSource,
  VoidCallback? onSourcesChanged,
  int refreshRevision = 0,
  bool staticExternalSources = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(
        body: BookSourcesPage(
          repository: repository,
          onImport: onImport,
          onSearchSource: onSearchSource,
          onDiscoverSource: onDiscoverSource,
          onSourcesChanged: onSourcesChanged,
          refreshRevision: refreshRevision,
          staticExternalSources: staticExternalSources,
        ),
      ),
    ),
  );
}

FocusNode _rowFocusFor(WidgetTester tester, String name) {
  final detector = find.ancestor(
    of: find.text(name),
    matching: find.byType(FocusableActionDetector),
  );
  return tester.widget<FocusableActionDetector>(detector.first).focusNode!;
}

Future<void> _openKeyboardMenu(WidgetTester tester, String name) async {
  final focus = _rowFocusFor(tester, name);
  focus.requestFocus();
  await tester.pump();
  expect(FocusManager.instance.primaryFocus, focus);
  await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
  await tester.pumpAndSettle();
  expect(find.text('编辑'), findsOneWidget);
}

void _expectUsableFocus(WidgetTester tester) {
  final focus = FocusManager.instance.primaryFocus;
  expect(focus, isNotNull, reason: '焦点不应丢失');
  expect(focus, isNot(isA<FocusScopeNode>()));
  expect(focus!.hasPrimaryFocus, isTrue);
  expect(focus.context?.mounted, isTrue);
  expect(focus.canRequestFocus, isTrue);
  final page = tester.element(find.byType(BookSourcesPage));
  var insidePage = false;
  (focus.context! as Element).visitAncestorElements((element) {
    if (element == page) {
      insidePage = true;
      return false;
    }
    return true;
  });
  expect(insidePage, isTrue, reason: '焦点应留在书源管理页内');
}

Finder _switchFor(BookSource source, String title) =>
    find.byKey(ValueKey((source.bookSourceUrl, title)));

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

class _RevisionHost extends StatefulWidget {
  const _RevisionHost({
    super.key,
    required this.repository,
    this.onImport,
    this.onSourcesChanged,
  });

  final BookSourceRepository repository;
  final Future<void> Function(BuildContext context)? onImport;
  final VoidCallback? onSourcesChanged;

  @override
  State<_RevisionHost> createState() => _RevisionHostState();
}

class _RevisionHostState extends State<_RevisionHost> {
  int _revision = 0;

  void bumpRevision() => setState(() => _revision++);

  @override
  Widget build(BuildContext context) => BookSourcesPage(
    repository: widget.repository,
    onImport: widget.onImport,
    onSourcesChanged: widget.onSourcesChanged,
    refreshRevision: _revision,
  );
}

Future<void> _pumpHost(WidgetTester tester, _RevisionHost host) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1280, 850);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(body: host),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('读取中与空态使用区域状态，导入入口刷新列表', (tester) async {
    final pending = Completer<List<BookSource>>();
    final repository = _Repository()..pendingRead = pending.future;
    var changes = 0;
    await _pumpPage(
      tester,
      repository,
      onImport: (_) => repository.save(_textSource),
      onSourcesChanged: () => changes++,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is RegionStatus && widget.kind == RegionStatusKind.loading,
      ),
      findsOneWidget,
    );

    repository.pendingRead = null;
    pending.complete(const []);
    await tester.pumpAndSettle();
    expect(find.text('还没有书源'), findsOneWidget);
    await _tap(tester, '导入第一个书源');
    expect(find.text(_textSource.bookSourceName), findsOneWidget);
    // 导入不再因 onImport 返回就无条件广播，只在未收到 revision 时本地重读。
    expect(changes, 0);
  });

  testWidgets('首次读取失败可重试，后续失败继续展示已读取列表', (tester) async {
    final repository = _Repository(initialSources: [_textSource])
      ..failReads = true;
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    expect(find.text('读取书源失败'), findsOneWidget);
    expect(find.text('当前没有可用的书源缓存。'), findsOneWidget);
    repository.failReads = false;
    await _tap(tester, '重试');
    expect(find.text(_textSource.bookSourceName), findsOneWidget);

    repository.failReads = true;
    await _tap(tester, '刷新列表');
    expect(find.text('正在显示上次读取的书源。'), findsOneWidget);
    expect(find.text(_textSource.bookSourceName), findsOneWidget);
    final dismiss = find.bySemanticsLabel('关闭缓存提示');
    final semantics = tester.ensureSemantics();
    await tester.tap(dismiss);
    await tester.pumpAndSettle();
    expect(find.text('正在显示上次读取的书源。'), findsNothing);
    expect(find.text('读取书源失败'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('按分组和名称筛选，清除筛选恢复书源', (tester) async {
    final repository = _Repository(initialSources: [_textSource, _imageSource]);
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    expect(find.text('显示 2 / 2 个书源'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('book-source-group-filter')));
    await tester.pumpAndSettle();
    await _tap(tester, '小说');
    expect(find.text('显示 1 / 2 个书源'), findsOneWidget);
    expect(find.text(_textSource.bookSourceName), findsOneWidget);
    expect(find.text(_imageSource.bookSourceName), findsNothing);

    await tester.enterText(find.byType(TextField), '不存在');
    await tester.pumpAndSettle();
    expect(find.text('没有符合筛选条件的书源'), findsOneWidget);
    await _tap(tester, '清除筛选');
    expect(find.text('显示 2 / 2 个书源'), findsOneWidget);
    expect(find.text(_imageSource.bookSourceName), findsOneWidget);
  });

  testWidgets('独立保存两个开关，快捷入口只补齐对应用途', (tester) async {
    final repository = _Repository(initialSources: [_textSource, _imageSource]);
    BookSource? searched;
    BookSource? discovered;
    await _pumpPage(
      tester,
      repository,
      onSearchSource: (source) => searched = source,
      onDiscoverSource: (source) => discovered = source,
    );
    await tester.pumpAndSettle();

    final searchSwitch = _switchFor(_textSource, '参与搜书');
    expect(tester.widget<Switch>(searchSwitch).value, isTrue);
    repository.failNextSave = true;
    await tester.tap(searchSwitch);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(searchSwitch).value, isTrue);
    expect(find.text('开关保存失败，请重试。'), findsOneWidget);
    await _tap(tester, '重试');
    final disabled = (await repository.getByUrl(_textSource.bookSourceUrl))!;
    expect(disabled.enabled, isFalse);
    expect(disabled.enabledExplore, isFalse);
    expect(tester.widget<Switch>(searchSwitch).value, isFalse);

    await _tap(tester, '去搜书');
    expect(searched?.bookSourceUrl, _textSource.bookSourceUrl);
    expect(searched?.enabled, isTrue);
    expect(searched?.enabledExplore, isFalse);
    final noSearch = _switchFor(_imageSource, '参与搜书');
    expect(tester.widget<Switch>(noSearch).onChanged, isNull);
    expect(find.text('未配置搜索'), findsOneWidget);

    await _tap(tester, '看分类');
    expect(discovered?.bookSourceUrl, _imageSource.bookSourceUrl);
    expect(discovered?.enabled, isFalse);
    expect(discovered?.enabledExplore, isTrue);
    final updated = await repository.getByUrl(_imageSource.bookSourceUrl);
    expect(updated?.enabledExplore, isTrue);
  });

  testWidgets('能力缺失的书源开关保留真实启用状态但禁用', (tester) async {
    final repository = _Repository(initialSources: [_uncapableSource]);
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    final searchSwitch = _switchFor(_uncapableSource, '参与搜书');
    expect(tester.widget<Switch>(searchSwitch).value, isTrue);
    expect(tester.widget<Switch>(searchSwitch).onChanged, isNull);
    expect(find.text('未配置搜索'), findsOneWidget);
    final discoverSwitch = _switchFor(_uncapableSource, '开启发现');
    expect(tester.widget<Switch>(discoverSwitch).value, isTrue);
    expect(tester.widget<Switch>(discoverSwitch).onChanged, isNotNull);
  });

  testWidgets('刷新成功后清除上一次的操作错误横幅', (tester) async {
    final repository = _Repository(initialSources: [_textSource])
      ..failNextSave = true;
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    await tester.tap(_switchFor(_textSource, '参与搜书'));
    await tester.pumpAndSettle();
    expect(find.text('开关保存失败，请重试。'), findsOneWidget);
    await _tap(tester, '刷新列表');
    expect(find.text('开关保存失败，请重试。'), findsNothing);
  });

  testWidgets('剪贴板写入失败时提示复制失败而非导出失败', (tester) async {
    final repository = _Repository(initialSources: [_textSource]);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(code: 'clipboard_failure');
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    await _tap(tester, '导出 JSON');
    expect(find.text('复制到剪贴板失败，请重试。'), findsOneWidget);
    expect(find.text('书源导出失败，请重试。'), findsNothing);
  });

  testWidgets('鼠标、长按和键盘打开同一菜单，置顶顺序持久化', (tester) async {
    final repository = _Repository(initialSources: [_textSource, _imageSource]);
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    final imageName = find.text(_imageSource.bookSourceName);
    await tester.tap(
      imageName,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('编辑'), findsOneWidget);
    await _tap(tester, '置顶');
    expect(
      (await repository.getByUrl(_imageSource.bookSourceUrl))!.customOrder,
      lessThan(0),
    );
    expect(
      tester.getTopLeft(imageName).dy,
      lessThan(tester.getTopLeft(find.text(_textSource.bookSourceName)).dy),
    );

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.text('取消置顶'), findsOneWidget);
    await _tap(tester, '取消置顶');
    expect(
      (await repository.getByUrl(_imageSource.bookSourceUrl))!.customOrder,
      0,
    );

    await tester.longPress(imageName);
    await tester.pumpAndSettle();
    expect(find.text('置顶'), findsOneWidget);
    await _tap(tester, '编辑');
    expect(find.text('编辑书源'), findsOneWidget);
  });

  testWidgets('批量导出选中的 JSON，确认后一次移除选中书源', (tester) async {
    final repository = _Repository(initialSources: [_textSource, _imageSource]);
    String? clipboard;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    await _tap(tester, '多选');
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await _tap(tester, '导出所选 JSON');
    final exported = jsonDecode(clipboard!) as List<dynamic>;
    expect(exported.single['bookSourceUrl'], _textSource.bookSourceUrl);

    await tester.tap(find.byType(Checkbox).last);
    await tester.pumpAndSettle();
    await _tap(tester, '移除所选');
    expect(await repository.getAll(), hasLength(2));
    await _tap(tester, '移除');
    expect(repository.deletedUrls, [
      _textSource.bookSourceUrl,
      _imageSource.bookSourceUrl,
    ]);
    expect(await repository.getAll(), isEmpty);
  });

  testWidgets('窄版快捷入口单独一行，跨断点保留筛选和最小触控尺寸', (tester) async {
    final repository = _Repository(initialSources: [_textSource, _imageSource]);
    await _pumpPage(
      tester,
      repository,
      size: const Size(320, 780),
      onSearchSource: (_) {},
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '留白');
    await tester.pumpAndSettle();
    expect(find.text('显示 1 / 2 个书源'), findsNothing);
    final searchSwitch = _switchFor(_textSource, '参与搜书');
    final searchLink = find.widgetWithText(TextButton, '去搜书');
    final menu = find.byTooltip('${_textSource.bookSourceName}的书源菜单');
    expect(
      tester.getTopLeft(searchLink).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(searchSwitch).dy),
    );
    for (final control in [searchSwitch, searchLink, menu]) {
      final size = tester.getSize(control);
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, greaterThanOrEqualTo(44));
    }

    tester.view.physicalSize = const Size(600, 550);
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(1280, 850);
    await tester.pumpAndSettle();
    expect(find.text('显示 1 / 2 个书源'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '留白',
    );
    expect(
      tester.getCenter(searchLink).dy,
      closeTo(tester.getCenter(searchSwitch).dy, 3),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('静态外部源窄屏标示尚未连接且不误标示例，普通源与能力保持原样', (tester) async {
    final repository = _Repository(
      initialSources: [_staticExternalSource, _textSource],
    );
    var searches = 0;
    var discovers = 0;
    await _pumpPage(
      tester,
      repository,
      size: const Size(320, 780),
      staticExternalSources: true,
      onSearchSource: (_) => searches++,
      onDiscoverSource: (_) => discovers++,
    );
    await tester.pumpAndSettle();

    final staticCard = find.byKey(
      ValueKey(_staticExternalSource.bookSourceUrl),
    );
    final textCard = find.byKey(ValueKey(_textSource.bookSourceUrl));
    expect(
      find.descendant(of: staticCard, matching: find.textContaining('尚未连接')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: textCard, matching: find.textContaining('尚未连接')),
      findsNothing,
    );
    expect(find.textContaining('示例'), findsNothing);

    final staticSearch = _switchFor(_staticExternalSource, '参与搜书');
    final staticDiscover = _switchFor(_staticExternalSource, '开启发现');
    expect(tester.widget<Switch>(staticSearch).value, isTrue);
    expect(tester.widget<Switch>(staticSearch).onChanged, isNotNull);
    expect(tester.widget<Switch>(staticDiscover).value, isFalse);
    expect(tester.widget<Switch>(staticDiscover).onChanged, isNull);
    expect(find.text('未配置发现'), findsOneWidget);
    expect(
      find.descendant(
        of: staticCard,
        matching: find.widgetWithText(TextButton, '去搜书'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: staticCard, matching: find.text('去逛逛')),
      findsNothing,
    );
    expect(
      tester.widget<Switch>(_switchFor(_textSource, '参与搜书')).onChanged,
      isNotNull,
    );
    expect(
      tester.widget<Switch>(_switchFor(_textSource, '开启发现')).onChanged,
      isNotNull,
    );
    expect(searches, 0);
    expect(discovers, 0);
    expect(tester.takeException(), isNull);

    await tester.tap(staticSearch);
    await tester.pumpAndSettle();
    final staticToggled = (await repository.getByUrl(
      _staticExternalSource.bookSourceUrl,
    ))!;
    expect(staticToggled.enabled, isFalse);
    expect(staticToggled.enabledExplore, isFalse);
    expect(tester.widget<Switch>(staticSearch).value, isFalse);

    final textDiscover = _switchFor(_textSource, '开启发现');
    await tester.tap(textDiscover);
    await tester.pumpAndSettle();
    final textToggled = (await repository.getByUrl(_textSource.bookSourceUrl))!;
    expect(textToggled.enabled, isTrue);
    expect(textToggled.enabledExplore, isTrue);
    expect(tester.widget<Switch>(textDiscover).value, isTrue);
    expect(tester.widget<Switch>(staticDiscover).value, isFalse);
    expect(tester.widget<Switch>(staticDiscover).onChanged, isNull);
    expect(searches, 0);
    expect(discovers, 0);
    expect(tester.takeException(), isNull);

    await _pumpPage(tester, repository, size: const Size(320, 780));
    await tester.pumpAndSettle();
    expect(find.textContaining('尚未连接'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('外部刷新保留筛选与分组，已删除项从多选计数和批量操作剔除', (tester) async {
    final repository = _Repository(
      initialSources: [_textSource, _imageSource, _uncapableSource],
    );
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    await _tap(tester, '多选');
    for (var i = 0; i < 3; i++) {
      final checkbox = find.byType(Checkbox).at(i);
      await tester.ensureVisible(checkbox);
      await tester.pumpAndSettle();
      await tester.tap(checkbox);
      await tester.pumpAndSettle();
    }
    expect(find.text('已选 3 个'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('book-source-group-filter')));
    await tester.pumpAndSettle();
    await _tap(tester, '小说');
    await tester.enterText(find.byType(TextField), '留白');
    await tester.pumpAndSettle();
    expect(find.text('已选 3 个'), findsOneWidget);

    await repository.deleteByUrl(_imageSource.bookSourceUrl);
    await _pumpPage(tester, repository, refreshRevision: 1);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '留白',
    );
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.byKey(const ValueKey('book-source-group-filter')),
          )
          .value,
      '小说',
    );
    expect(find.text(_textSource.bookSourceName), findsOneWidget);
    expect(find.text(_imageSource.bookSourceName), findsNothing);
    expect(find.text('已选 2 个'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '');
    await tester.tap(find.byKey(const ValueKey('book-source-group-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部分组').last);
    await tester.pumpAndSettle();
    await _tap(tester, '移除所选');
    expect(find.text('移除 2 个书源？'), findsOneWidget);
    await _tap(tester, '移除');
    expect(
      repository.deletedUrls,
      unorderedEquals([
        _textSource.bookSourceUrl,
        _uncapableSource.bookSourceUrl,
      ]),
    );
    expect(repository.deletedUrls, isNot(contains(_imageSource.bookSourceUrl)));
    expect(await repository.getAll(), isEmpty);
  });

  testWidgets('较早的异步读取不覆盖外部刷新后的新列表', (tester) async {
    final repository = _Repository(initialSources: [_textSource]);
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();

    final slow = Completer<List<BookSource>>();
    repository.reads.add(slow);
    await tester.tap(find.text('刷新列表'));
    await tester.pump();

    await repository.save(_imageSource);
    await _pumpPage(tester, repository, refreshRevision: 1);
    await tester.pumpAndSettle();
    expect(find.text('显示 2 / 2 个书源'), findsOneWidget);
    expect(find.text(_imageSource.bookSourceName), findsOneWidget);

    slow.complete(const [_textSource]);
    await tester.pumpAndSettle();
    expect(find.text('显示 2 / 2 个书源'), findsOneWidget);
    expect(find.text(_textSource.bookSourceName), findsOneWidget);
    expect(find.text(_imageSource.bookSourceName), findsOneWidget);
    expect(find.text('读取书源失败'), findsNothing);
  });

  testWidgets('键盘菜单关闭和菜单刷新后焦点留在当前书源', (tester) async {
    final repository = _Repository(initialSources: [_textSource, _imageSource]);
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    final rowFocus = _rowFocusFor(tester, _textSource.bookSourceName);

    await _openKeyboardMenu(tester, _textSource.bookSourceName);
    await _tap(tester, '刷新');
    expect(FocusManager.instance.primaryFocus, rowFocus);

    await _openKeyboardMenu(tester, _textSource.bookSourceName);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('编辑'), findsNothing);
    expect(FocusManager.instance.primaryFocus, rowFocus);
  });

  testWidgets('键盘激活窄屏书源菜单按钮打开同一菜单，关闭归还按钮焦点', (tester) async {
    final repository = _Repository(initialSources: [_textSource, _imageSource]);
    await _pumpPage(tester, repository, size: const Size(320, 780));
    await tester.pumpAndSettle();
    final menuButton = find.descendant(
      of: find.byKey(ValueKey(_textSource.bookSourceUrl)),
      matching: find.byType(IconButton),
    );
    final menuFocus = tester.widget<IconButton>(menuButton).focusNode!;
    menuFocus.requestFocus();
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, menuFocus);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('编辑'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('编辑'), findsNothing);
    expect(FocusManager.instance.primaryFocus, menuFocus);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(find.text('编辑'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('编辑'), findsNothing);
    expect(FocusManager.instance.primaryFocus, menuFocus);
    _expectUsableFocus(tester);
  });

  testWidgets('键盘菜单单条删除确认后焦点落在可用控件', (tester) async {
    final repository = _Repository(initialSources: [_textSource, _imageSource]);
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    await _openKeyboardMenu(tester, _textSource.bookSourceName);
    await _tap(tester, '删除');
    expect(find.text('移除「${_textSource.bookSourceName}」？'), findsOneWidget);
    await _tap(tester, '移除');
    expect(find.text(_textSource.bookSourceName), findsNothing);
    expect(find.text(_imageSource.bookSourceName), findsOneWidget);
    _expectUsableFocus(tester);
  });

  testWidgets('取消导入不广播且保留筛选和多选状态', (tester) async {
    final repository = _Repository(initialSources: [_textSource, _imageSource]);
    var changes = 0;
    final hostKey = GlobalKey<_RevisionHostState>();
    await _pumpHost(
      tester,
      _RevisionHost(
        key: hostKey,
        repository: repository,
        onImport: (_) async {},
        onSourcesChanged: () => changes++,
      ),
    );
    await _tap(tester, '多选');
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book-source-group-filter')));
    await tester.pumpAndSettle();
    await _tap(tester, '小说');
    await tester.enterText(find.byType(TextField), '留白');
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个'), findsOneWidget);
    expect(find.text(_imageSource.bookSourceName), findsNothing);

    final readsBefore = repository.getAllCalls;
    await _tap(tester, '导入书源');
    expect(changes, 0);
    expect(repository.getAllCalls - readsBefore, 1);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '留白',
    );
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.byKey(const ValueKey('book-source-group-filter')),
          )
          .value,
      '小说',
    );
    expect(find.text('已选 1 个'), findsOneWidget);
    expect(find.text(_textSource.bookSourceName), findsOneWidget);
    expect(find.text(_imageSource.bookSourceName), findsNothing);
  });

  testWidgets('壳层导入提交由 revision 刷新且不重复读取', (tester) async {
    final repository = _Repository(initialSources: [_textSource]);
    var changes = 0;
    final hostKey = GlobalKey<_RevisionHostState>();
    await _pumpHost(
      tester,
      _RevisionHost(
        key: hostKey,
        repository: repository,
        onImport: (_) async {
          await repository.save(_imageSource);
          hostKey.currentState!.bumpRevision();
        },
        onSourcesChanged: () => changes++,
      ),
    );
    await tester.enterText(find.byType(TextField), '书局');
    await tester.pumpAndSettle();
    await _tap(tester, '多选');
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    final readsBefore = repository.getAllCalls;

    await _tap(tester, '导入书源');
    expect(changes, 0);
    expect(repository.getAllCalls - readsBefore, 1);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '书局',
    );
    expect(find.text(_imageSource.bookSourceName), findsOneWidget);
    expect(find.text('显示 2 / 2 个书源'), findsOneWidget);
    expect(find.text('已选 1 个'), findsOneWidget);
  });

  testWidgets('导入处理中收到外部 revision 不漏刷新且不重复读取', (tester) async {
    final repository = _Repository(initialSources: [_textSource]);
    var changes = 0;
    final pending = Completer<void>();
    final hostKey = GlobalKey<_RevisionHostState>();
    await _pumpHost(
      tester,
      _RevisionHost(
        key: hostKey,
        repository: repository,
        onImport: (_) => pending.future,
        onSourcesChanged: () => changes++,
      ),
    );
    final readsBefore = repository.getAllCalls;
    await tester.ensureVisible(find.text('导入书源'));
    await tester.tap(find.text('导入书源'));
    await tester.pump();
    expect(find.text('正在处理书源…'), findsNothing);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '导入书源'))
          .onPressed,
      isNull,
    );

    await repository.save(_imageSource);
    hostKey.currentState!.bumpRevision();
    await tester.pump();
    await tester.pump();
    expect(find.text(_imageSource.bookSourceName), findsOneWidget);
    expect(find.text('正在处理书源…'), findsNothing);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '导入书源'))
          .onPressed,
      isNull,
    );
    expect(repository.getAllCalls - readsBefore, 1);

    pending.complete();
    await tester.pumpAndSettle();
    expect(changes, 0);
    expect(repository.getAllCalls - readsBefore, 1);
    expect(find.text(_imageSource.bookSourceName), findsOneWidget);
    expect(find.text('正在处理书源…'), findsNothing);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '导入书源'))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('真实点击导入可等待 pumpAndSettle，取消后恢复操作状态', (tester) async {
    final repository = _Repository(initialSources: [_textSource]);
    var importCalls = 0;
    var changes = 0;
    final hostKey = GlobalKey<_RevisionHostState>();
    await _pumpHost(
      tester,
      _RevisionHost(
        key: hostKey,
        repository: repository,
        onImport: (context) async {
          importCalls++;
          await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('导入书源预览'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('取消导入'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: const Text('确认导入'),
                ),
              ],
            ),
          );
        },
        onSourcesChanged: () => changes++,
      ),
    );
    final readsBefore = repository.getAllCalls;

    await tester.tap(find.text('导入书源'));
    await tester.pumpAndSettle();
    expect(find.text('导入书源预览'), findsOneWidget);
    expect(find.text('正在处理书源…'), findsNothing);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '导入书源'))
          .onPressed,
      isNull,
    );
    expect(importCalls, 1);

    await tester.tap(find.text('取消导入'));
    await tester.pumpAndSettle();
    expect(find.text('导入书源预览'), findsNothing);
    expect(find.text('正在处理书源…'), findsNothing);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '导入书源'))
          .onPressed,
      isNotNull,
    );
    expect(find.text(_imageSource.bookSourceName), findsNothing);
    expect(changes, 0);
    expect(importCalls, 1);
    expect(repository.getAllCalls - readsBefore, 1);
  });

  testWidgets('真实点击导入可等待 pumpAndSettle，异步保存成功后刷新并恢复状态', (tester) async {
    final repository = _Repository(initialSources: [_textSource]);
    var importCalls = 0;
    var changes = 0;
    final saveGate = Completer<void>();
    final hostKey = GlobalKey<_RevisionHostState>();
    await _pumpHost(
      tester,
      _RevisionHost(
        key: hostKey,
        repository: repository,
        onImport: (context) async {
          importCalls++;
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('导入书源预览'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('取消导入'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: const Text('确认导入'),
                ),
              ],
            ),
          );
          if (confirmed != true) return;
          await saveGate.future;
          await repository.save(_imageSource);
          hostKey.currentState!.bumpRevision();
        },
        onSourcesChanged: () => changes++,
      ),
    );
    final readsBefore = repository.getAllCalls;

    await tester.tap(find.text('导入书源'));
    await tester.pumpAndSettle();
    expect(find.text('导入书源预览'), findsOneWidget);
    expect(find.text('正在处理书源…'), findsNothing);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '导入书源'))
          .onPressed,
      isNull,
    );
    expect(importCalls, 1);

    await tester.tap(find.text('确认导入'));
    await tester.pumpAndSettle();
    expect(find.text('导入书源预览'), findsNothing);
    expect(find.text('正在处理书源…'), findsNothing);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '导入书源'))
          .onPressed,
      isNull,
    );
    expect(find.text(_imageSource.bookSourceName), findsNothing);
    expect(repository.getAllCalls - readsBefore, 0);

    saveGate.complete();
    await tester.pumpAndSettle();
    expect(find.text(_imageSource.bookSourceName), findsOneWidget);
    expect(find.text('显示 2 / 2 个书源'), findsOneWidget);
    expect(find.text('正在处理书源…'), findsNothing);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '导入书源'))
          .onPressed,
      isNotNull,
    );
    expect(changes, 0);
    expect(importCalls, 1);
    expect(repository.getAllCalls - readsBefore, 1);
  });
}
