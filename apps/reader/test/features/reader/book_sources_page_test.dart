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
  EdgeInsets safeArea = EdgeInsets.zero,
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
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(padding: safeArea, viewPadding: safeArea),
          child: child!,
        );
      },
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
    find.byKey(ValueKey((source.sourceKey, title)));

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

  testWidgets('动态模板停用搜书入口并保留发现和本地开关', (tester) async {
    final source = _textSource.copyWith(
      searchUrl: '/search?q={{java.privateSearch()}}',
      enabledExplore: true,
    );
    final repository = _Repository(initialSources: [source]);
    final searched = <BookSource>[];
    final discovered = <BookSource>[];
    await _pumpPage(
      tester,
      repository,
      onSearchSource: searched.add,
      onDiscoverSource: discovered.add,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('不支持'), findsOneWidget);
    expect(find.textContaining('privateSearch'), findsNothing);
    expect(find.text('去搜书'), findsNothing);
    final toggle = tester.widget<Switch>(_switchFor(source, '参与搜书'));
    expect(toggle.value, isTrue);
    expect(toggle.onChanged, isNull);
    expect(searched, isEmpty);
    await _tap(tester, '去逛逛');
    expect(discovered.single.sourceKey, source.sourceKey);
    final saved = (await repository.getAll()).single;
    expect(saved.enabled, isTrue);
    expect(saved.enabledExplore, isTrue);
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

  testWidgets('同址异名书源按项管理：两行显示、开关、回调、置顶、编辑、导出与删除互不影响', (tester) async {
    const base = BookSource(
      bookSourceUrl: 'https://shared.example.test/source',
      bookSourceName: '同址甲书局',
      bookSourceGroup: '同步',
      searchUrl: '/search?q={{key}}',
      ruleSearch: BookListRule(bookList: 'tag.li'),
    );
    const variantRaw = BookSource(
      bookSourceUrl: 'https://shared.example.test/source',
      bookSourceName: '同址乙书局',
      bookSourceGroup: '同步',
      searchUrl: '/search?q={{key}}',
      ruleSearch: BookListRule(bookList: 'tag.li'),
    );
    final variant = variantRaw.copyWith(
      sourceKey: BookSource.allocateSourceKey(
        variantRaw.bookSourceUrl,
        variantRaw.bookSourceName,
        {base.sourceKey},
      ),
    );
    expect(variant.sourceKey, isNot(base.sourceKey));
    final repository = _Repository(initialSources: [base, variant]);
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
    BookSource? searched;
    await _pumpPage(
      tester,
      repository,
      onSearchSource: (source) => searched = source,
    );
    await tester.pumpAndSettle();
    expect(find.text(base.bookSourceName), findsOneWidget);
    expect(find.text(variant.bookSourceName), findsOneWidget);
    expect(find.text('显示 2 / 2 个书源'), findsOneWidget);
    expect(find.text(base.bookSourceUrl), findsNWidgets(2));
    expect(find.text(variant.sourceKey), findsNothing);

    final variantSearch = _switchFor(variant, '参与搜书');
    await tester.ensureVisible(variantSearch);
    await tester.tap(variantSearch);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(variantSearch).value, isFalse);
    expect(tester.widget<Switch>(_switchFor(base, '参与搜书')).value, isTrue);
    expect((await repository.getByUrl(variant.sourceKey))!.enabled, isFalse);
    expect((await repository.getByUrl(base.sourceKey))!.enabled, isTrue);

    final baseRow = find.byKey(ValueKey(base.sourceKey));
    final baseSearchLink = find.descendant(
      of: baseRow,
      matching: find.widgetWithText(TextButton, '去搜书'),
    );
    await tester.ensureVisible(baseSearchLink);
    await tester.tap(baseSearchLink);
    await tester.pumpAndSettle();
    expect(searched?.sourceKey, base.sourceKey);
    expect(searched?.bookSourceName, base.bookSourceName);

    await tester.tap(
      find.text(variant.bookSourceName),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await _tap(tester, '编辑');
    expect(find.text('编辑书源'), findsOneWidget);
    final nameField = find.byKey(const ValueKey('bookSourceName'));
    expect(
      tester.widget<TextField>(nameField).controller!.text,
      variant.bookSourceName,
    );
    await tester.enterText(nameField, '改名乙书局');
    await tester.pumpAndSettle();
    await _tap(tester, '保存书源');
    expect(find.text('改名乙书局'), findsOneWidget);
    expect(find.text(base.bookSourceName), findsOneWidget);
    final edited = (await repository.getByUrl(variant.sourceKey))!;
    expect(edited.bookSourceName, '改名乙书局');
    expect(edited.sourceKey, variant.sourceKey);
    expect(edited.bookSourceUrl, base.bookSourceUrl);
    expect(edited.enabled, isFalse);
    expect(
      (await repository.getByUrl(base.sourceKey))!.bookSourceName,
      base.bookSourceName,
    );

    await tester.tap(
      find.text('改名乙书局'),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await _tap(tester, '搜索');
    expect(searched?.sourceKey, variant.sourceKey);
    expect(searched?.bookSourceName, '改名乙书局');
    expect((await repository.getByUrl(variant.sourceKey))!.enabled, isTrue);
    expect((await repository.getByUrl(base.sourceKey))!.enabled, isTrue);

    await tester.tap(
      find.text('改名乙书局'),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await _tap(tester, '置顶');
    expect(
      (await repository.getByUrl(variant.sourceKey))!.customOrder,
      lessThan(0),
    );
    expect((await repository.getByUrl(base.sourceKey))!.customOrder, 0);
    expect(
      tester.getTopLeft(find.text('改名乙书局')).dy,
      lessThan(tester.getTopLeft(find.text(base.bookSourceName)).dy),
    );

    await _tap(tester, '多选');
    final variantRow = find.byKey(ValueKey(variant.sourceKey));
    final variantCheckbox = find.descendant(
      of: variantRow,
      matching: find.byType(Checkbox),
    );
    await tester.ensureVisible(variantCheckbox);
    await tester.tap(variantCheckbox);
    await tester.pumpAndSettle();
    await _tap(tester, '导出所选 JSON');
    final exported = jsonDecode(clipboard!) as List<dynamic>;
    expect(exported, hasLength(1));
    final exportedSource = BookSource.fromJson(
      Map<String, dynamic>.from(exported.single as Map),
    );
    expect(exportedSource.bookSourceName, '改名乙书局');
    expect(exportedSource.bookSourceUrl, base.bookSourceUrl);

    await _tap(tester, '结束多选');
    final beforeDelete = await repository.getAll();
    expect(beforeDelete, hasLength(2));
    expect(beforeDelete.map((item) => item.sourceKey).toSet(), {
      base.sourceKey,
      variant.sourceKey,
    });
    await tester.tap(
      find.text(base.bookSourceName),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await _tap(tester, '删除');
    expect(find.text('移除「${base.bookSourceName}」？'), findsOneWidget);
    await _tap(tester, '移除');
    expect(find.text(base.bookSourceName), findsNothing);
    expect(find.text('改名乙书局'), findsOneWidget);
    // 仓库 getByUrl 在 sourceKey 未命中时会按同 bookSourceUrl 回退到兄弟项，
    // 同址异名场景须用精确的 getBySourceKey 断言删除结果（仓库回退问题另行处理）。
    expect(await repository.getBySourceKey(base.sourceKey), isNull);
    expect(await repository.getBySourceKey(variant.sourceKey), isNotNull);
    final remaining = await repository.getAll();
    expect(remaining, hasLength(1));
    expect(remaining.single.sourceKey, variant.sourceKey);
    expect(remaining.single.bookSourceName, '改名乙书局');
  });

  testWidgets('同址异名主项被外部删除后旧行开关不误改兄弟项且不重新保存', (tester) async {
    const base = BookSource(
      bookSourceUrl: 'https://shared.example.test/removed',
      bookSourceName: '同址甲书局',
      bookSourceGroup: '同步',
      enabled: false,
      searchUrl: '/search?q={{key}}',
      ruleSearch: BookListRule(bookList: 'tag.li'),
    );
    final variant =
        BookSource(
          bookSourceUrl: 'https://shared.example.test/removed',
          bookSourceName: '同址乙书局',
          bookSourceGroup: '同步',
          enabled: false,
          searchUrl: '/search-variant?q={{key}}',
          ruleSearch: const BookListRule(bookList: 'tag.variant'),
        ).copyWith(
          sourceKey: BookSource.allocateSourceKey(base.bookSourceUrl, '同址乙书局', {
            base.sourceKey,
          }),
        );
    expect(variant.sourceKey, isNot(base.sourceKey));
    final repository = _Repository(initialSources: [base, variant]);
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    expect(find.text(base.bookSourceName), findsOneWidget);
    expect(find.text(variant.bookSourceName), findsOneWidget);
    expect(find.text('显示 2 / 2 个书源'), findsOneWidget);

    // 页面未刷新时直接从库删除主项 A；旧实现 getByUrl 会按同址回退命中 B。
    expect(await repository.deleteBySourceKey(base.sourceKey), isTrue);
    final baseSearch = _switchFor(base, '参与搜书');
    await tester.ensureVisible(baseSearch);
    await tester.tap(baseSearch);
    await tester.pumpAndSettle();

    expect(find.text('该书源已移除。'), findsOneWidget);
    expect(await repository.getBySourceKey(base.sourceKey), isNull);
    final currentVariant = (await repository.getBySourceKey(
      variant.sourceKey,
    ))!;
    expect(currentVariant.enabled, isFalse);
    expect(currentVariant.searchUrl, variant.searchUrl);
    expect(currentVariant.ruleSearch.bookList, 'tag.variant');
    expect(currentVariant.bookSourceName, variant.bookSourceName);
    final remaining = await repository.getAll();
    expect(remaining, hasLength(1));
    expect(remaining.single.sourceKey, variant.sourceKey);
    expect(tester.widget<Switch>(_switchFor(variant, '参与搜书')).value, isFalse);
    expect(tester.widget<Switch>(baseSearch).value, isFalse);
  });

  testWidgets('同址异名批量导出与批量移除按精确键处理，保留兄弟书源', (tester) async {
    const baseRaw = BookSource(
      bookSourceUrl: 'https://shared.example.test/batch',
      bookSourceName: '同址甲书局',
      bookSourceGroup: '同步',
      searchUrl: '/search?q={{key}}',
      ruleSearch: BookListRule(bookList: 'tag.li'),
    );
    const variantRaw = BookSource(
      bookSourceUrl: 'https://shared.example.test/batch',
      bookSourceName: '同址乙书局',
      bookSourceGroup: '同步',
      searchUrl: '/search?q={{key}}',
      ruleSearch: BookListRule(bookList: 'tag.li'),
    );
    final variant = variantRaw.copyWith(
      sourceKey: BookSource.allocateSourceKey(
        variantRaw.bookSourceUrl,
        variantRaw.bookSourceName,
        {baseRaw.sourceKey},
      ),
    );
    final repository = _Repository(
      initialSources: [baseRaw, variant, _textSource],
    );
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
    expect(find.text('显示 3 / 3 个书源'), findsOneWidget);

    await _tap(tester, '多选');
    for (final key in [baseRaw.sourceKey, _textSource.sourceKey]) {
      final checkbox = find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(Checkbox),
      );
      await tester.ensureVisible(checkbox);
      await tester.tap(checkbox);
      await tester.pumpAndSettle();
    }
    expect(find.text('已选 2 个'), findsOneWidget);

    await _tap(tester, '导出所选 JSON');
    final exported = jsonDecode(clipboard!) as List<dynamic>;
    expect(exported, hasLength(2));
    final exportedSources = exported
        .map(
          (item) => BookSource.fromJson(Map<String, dynamic>.from(item as Map)),
        )
        .toList();
    expect(exportedSources.map((source) => source.bookSourceName).toSet(), {
      baseRaw.bookSourceName,
      _textSource.bookSourceName,
    });
    expect(
      exportedSources.any((source) => source.bookSourceName == '同址乙书局'),
      isFalse,
    );

    await _tap(tester, '移除所选');
    expect(find.text('移除 2 个书源？'), findsOneWidget);
    await _tap(tester, '移除');
    expect(
      repository.deletedUrls,
      unorderedEquals([baseRaw.sourceKey, _textSource.sourceKey]),
    );
    final remaining = await repository.getAll();
    expect(remaining, hasLength(1));
    final kept = remaining.single;
    expect(kept.sourceKey, variant.sourceKey);
    expect(kept.bookSourceName, '同址乙书局');
    expect(kept.bookSourceUrl, baseRaw.bookSourceUrl);
    expect(kept.bookSourceGroup, '同步');
    expect(find.text('同址乙书局'), findsOneWidget);
    expect(find.text('同址甲书局'), findsNothing);
  });

  testWidgets('移除所选前过滤已失效的选择，不误删同址另一书源', (tester) async {
    const baseRaw = BookSource(
      bookSourceUrl: 'https://shared.example.test/stale',
      bookSourceName: '同址甲书局',
      searchUrl: '/search?q={{key}}',
      ruleSearch: BookListRule(bookList: 'tag.li'),
    );
    final variant = baseRaw.copyWith(
      bookSourceName: '同址乙书局',
      sourceKey: BookSource.allocateSourceKey(baseRaw.bookSourceUrl, '同址乙书局', {
        baseRaw.sourceKey,
      }),
    );
    final repository = _Repository(
      initialSources: [baseRaw, variant, _textSource],
    );
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    await _tap(tester, '多选');
    for (final key in [baseRaw.sourceKey, _textSource.sourceKey]) {
      final checkbox = find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(Checkbox),
      );
      await tester.ensureVisible(checkbox);
      await tester.tap(checkbox);
      await tester.pumpAndSettle();
    }
    expect(find.text('已选 2 个'), findsOneWidget);

    // 页面尚未刷新时，外部按精确 sourceKey 删除了选中的 base
    // （其 sourceKey 恰为同址 URL，旧实现批量移除会回退误删 variant）。
    expect(await repository.deleteBySourceKey(baseRaw.sourceKey), isTrue);
    await _tap(tester, '移除所选');
    expect(find.text('移除 2 个书源？'), findsOneWidget);
    await _tap(tester, '移除');

    expect(repository.deletedUrls, [_textSource.sourceKey]);
    final remaining = await repository.getAll();
    expect(remaining, hasLength(1));
    expect(remaining.single.sourceKey, variant.sourceKey);
    expect(remaining.single.bookSourceName, '同址乙书局');
    expect(find.text('同址乙书局'), findsOneWidget);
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

  testWidgets('书源超过 200 条时筛选输入防抖，200ms 后才应用查询', (tester) async {
    final sources = [
      for (var i = 0; i < 260; i++)
        BookSource(
          bookSourceUrl: 'https://bulk.example.test/source-$i',
          bookSourceName: '批量书源$i',
          bookSourceGroup: '批量',
          searchUrl: '/bulk/$i?q={{key}}',
          ruleSearch: const BookListRule(bookList: 'books'),
        ),
    ];
    final repository = _Repository(initialSources: sources);
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    expect(find.text('显示 260 / 260 个书源'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '书源259');
    await tester.pump();
    // 未到 200ms：仍展示全部，避免每次按键都做全量过滤。
    expect(find.text('显示 260 / 260 个书源'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 190));
    expect(find.text('显示 260 / 260 个书源'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('显示 1 / 260 个书源'), findsOneWidget);
    expect(find.text('批量书源259'), findsOneWidget);
  });

  testWidgets('列表非空时筛选条件也提供行内清除入口', (tester) async {
    final repository = _Repository(initialSources: [_textSource, _imageSource]);
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    expect(find.text('清除筛选'), findsNothing);
    final filter = find.byType(TextField);

    await tester.enterText(filter, '留白');
    await tester.pumpAndSettle();
    expect(find.text('显示 1 / 2 个书源'), findsOneWidget);
    expect(find.text('清除筛选'), findsOneWidget);

    await _tap(tester, '清除筛选');
    expect(find.text('显示 2 / 2 个书源'), findsOneWidget);
    expect(find.text('清除筛选'), findsNothing);
    expect(tester.widget<TextField>(filter).controller!.text, isEmpty);
    _expectUsableFocus(tester);
  });

  testWidgets('连续输入只应用最后一次查询，清除筛选取消挂起的防抖', (tester) async {
    final sources = [
      for (var i = 0; i < 260; i++)
        BookSource(
          bookSourceUrl: 'https://bulk.example.test/source-$i',
          bookSourceName: '批量书源$i',
          bookSourceGroup: '批量',
          searchUrl: '/bulk/$i?q={{key}}',
          ruleSearch: const BookListRule(bookList: 'books'),
        ),
    ];
    final repository = _Repository(initialSources: sources);
    await _pumpPage(tester, repository);
    await tester.pumpAndSettle();
    final filter = find.byType(TextField);

    await tester.enterText(filter, '书源25');
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('显示 260 / 260 个书源'), findsOneWidget);
    // 第二次输入重置 200ms 计时，第一次输入不会单独触发过滤。
    await tester.enterText(filter, '书源259');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('显示 260 / 260 个书源'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('显示 1 / 260 个书源'), findsOneWidget);

    // 防抖期间点「清除筛选」会取消挂起的计时，不套用过期查询。
    await tester.enterText(filter, '书源25');
    await tester.pump(const Duration(milliseconds: 50));
    await _tap(tester, '清除筛选');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('显示 260 / 260 个书源'), findsOneWidget);
    expect(find.text('批量书源0'), findsOneWidget);
  });

  testWidgets('安全区：书源管理顶栏避让状态栏、底部不压手势条，无安全区时不加留白', (tester) async {
    final repository = _Repository(initialSources: [_textSource]);
    final heading = find.text('书源管理');

    // 无安全区（桌面 / Web）：滚动视口占满整屏、内容起点仍在 verticalInset，
    // 不因安全区逻辑额外留白（visual-spec §17.3「无安全区等价」）。
    await _pumpPage(tester, repository, size: const Size(390, 844));
    await tester.pumpAndSettle();
    final zeroTop = tester.getTopLeft(heading).dy;
    final zeroViewport = tester.getRect(find.byType(CustomScrollView));
    expect(zeroViewport.top, 0.0);
    expect(zeroViewport.bottom, 844.0);
    // 内容起点仍为 verticalInset 20：安全区为 0 时不增加额外留白。
    expect(zeroTop, 30.0);

    // 手机典型安全区（上状态栏 24 / 下手势条 34）。
    await _pumpPage(
      tester,
      repository,
      size: const Size(390, 844),
      safeArea: const EdgeInsets.only(top: 24, bottom: 34),
    );
    await tester.pumpAndSettle();
    final safeTop = tester.getTopLeft(heading).dy;
    final safeViewport = tester.getRect(find.byType(CustomScrollView));

    // 顶栏整体下移 24，标题不再落在状态栏内。
    expect(safeTop, zeroTop + 24);
    expect(safeTop, greaterThanOrEqualTo(24));
    // 列表视口底部让出手势条高度，末项不再压手势条。
    expect(safeViewport.top, 24.0);
    expect(safeViewport.bottom, 844.0 - 34);

    // 键盘弹起时底部安全区归零（MediaQuery.padding 已扣掉 viewInsets），
    // 顶部仍让出状态栏、底部不再留白，避免与键盘重复扣除。
    await _pumpPage(
      tester,
      repository,
      size: const Size(390, 844),
      safeArea: const EdgeInsets.only(top: 24),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(heading).dy, zeroTop + 24);
    expect(tester.getRect(find.byType(CustomScrollView)).bottom, 844.0);
  });
}
