import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_image_cache.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/reader_toc_panel.dart';
import 'package:material_ui/material_ui.dart';

// 刷新回归：
// - 目录面板保留下拉刷新（目录面板自己的手势，不在本次改造范围）。
// - 阅读页（图文与文字阅读）改为顶栏独立刷新按钮：点按只清当前章正文缓存
//   并重载当前章，保留阅读位置；正文区不再包裹下拉刷新。
// 全程离线：目录与正文由测试替身直接给出，不触网、不读取真实书源。

const Size _phoneSize = Size(390, 844);
const Size _desktopSize = Size(1280, 800);
const ValueKey<String> _tocRefreshKey = ValueKey('reader-toc-refresh');
const ValueKey<String> _refreshButtonKey = ValueKey('reader-refresh-button');
const ValueKey<String> _bodyKey = ValueKey('reader-content-body');
const ValueKey<String> _pagedScrollKey = ValueKey('reader-paged-scroll');
const ValueKey<String> _topChromeKey = ValueKey('reader-top-chrome');

/// 顶栏浮层的透明度（0 表示菜单收起、顶/底栏隐藏）。
double _topChromeOpacity(WidgetTester tester) => tester
    .widget<AnimatedOpacity>(
      find
          .descendant(
            of: find.byKey(_topChromeKey),
            matching: find.byType(AnimatedOpacity),
          )
          .first,
    )
    .opacity;

const _toc = <ChapterInfo>[
  ChapterInfo(title: '第一章 灯塔', url: 'chapter/1'),
  ChapterInfo(title: '第二章 退潮刻痕', url: 'chapter/2'),
  ChapterInfo(title: '第三章 雨灯', url: 'chapter/3'),
];

const _refreshSourceUrl = 'https://refresh.example';
const _refreshBookUrl = 'https://refresh.example/book/1';

final _refreshBook = BookshelfBook(
  id: BookshelfBook.networkId(_refreshSourceUrl, _refreshBookUrl),
  title: '刷新之书',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: _refreshSourceUrl,
  sourceName: '刷新书源',
  bookUrl: _refreshBookUrl,
);

/// 从 [finder] 向下拉过刷新阈值：先等滚动物理回弹，再等指示器收尾。
Future<void> _pullToRefresh(WidgetTester tester, Finder finder) async {
  await tester.fling(finder, const Offset(0, 400), 1000);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpAndSettle();
}

Future<void> _pumpTocPanel(
  WidgetTester tester, {
  required List<ChapterInfo> toc,
  Future<void> Function()? onRefresh,
}) async {
  tester.view.physicalSize = _phoneSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(
        body: ReaderTocPanel(
          toc: toc,
          currentIndex: 0,
          palette: ReaderThemes.paper,
          bookTitle: '刷新之书',
          onSelect: (_) {},
          onRefresh: onRefresh,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpReader(
  WidgetTester tester, {
  required ReaderController controller,
  Size size = _phoneSize,
  ReaderImageCache? imageCache,
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: ReaderPage(
        book: _refreshBook,
        controller: controller,
        imageCache: imageCache,
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump();
  }
}

Future<({_RefreshContent repository, _RefreshController controller})>
_createHarness() async {
  final storage = InMemoryReaderStorage();
  final repository = _RefreshContent(storage);
  final controller = _RefreshController(storage, repository);
  await controller.load();
  return (repository: repository, controller: controller);
}

Finder _refreshIconButton() => find.descendant(
  of: find.byKey(_refreshButtonKey),
  matching: find.byType(IconButton),
);

void main() {
  testWidgets('目录面板传入 onRefresh 时下拉触发刷新回调', (tester) async {
    var refreshes = 0;
    await _pumpTocPanel(
      tester,
      toc: _toc,
      onRefresh: () async {
        refreshes++;
      },
    );
    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(find.byKey(_tocRefreshKey), findsOneWidget);
    // 章节不足一屏也必须能拖动，否则下拉手势到不了指示器。
    expect(
      tester.widget<ListView>(find.byType(ListView)).physics,
      isA<AlwaysScrollableScrollPhysics>(),
    );

    await _pullToRefresh(tester, find.byKey(_tocRefreshKey));

    expect(refreshes, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('目录面板未传 onRefresh 时不渲染刷新指示器', (tester) async {
    await _pumpTocPanel(tester, toc: _toc);
    expect(find.byType(RefreshIndicator), findsNothing);
    expect(find.byKey(_tocRefreshKey), findsNothing);
    // 未开启下拉刷新时列表保持默认物理特性。
    expect(tester.widget<ListView>(find.byType(ListView)).physics, isNull);
  });

  testWidgets('目录为空时同样可以下拉刷新目录', (tester) async {
    var refreshes = 0;
    await _pumpTocPanel(
      tester,
      toc: const <ChapterInfo>[],
      onRefresh: () async {
        refreshes++;
      },
    );
    expect(find.byKey(_tocRefreshKey), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsOneWidget);

    await _pullToRefresh(tester, find.byKey(_tocRefreshKey));

    expect(refreshes, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('文字分页阅读：顶栏有独立刷新按钮，正文不再包裹下拉刷新', (tester) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    await _pumpReader(tester, controller: harness.controller);

    final refresh = find.byKey(_refreshButtonKey);
    expect(refresh, findsOneWidget);
    expect(
      tester.getSize(refresh),
      const Size(44, 44),
      reason: '刷新按钮保持 44×44 热区',
    );
    expect(
      find.descendant(of: refresh, matching: find.byIcon(Icons.refresh_rounded)),
      findsOneWidget,
    );
    final icon = tester.widget<Icon>(
      find.descendant(of: refresh, matching: find.byIcon(Icons.refresh_rounded)),
    );
    expect(icon.size, 22, reason: '刷新图标 22px');
    expect(find.byTooltip('刷新'), findsOneWidget);
    expect(find.byType(RefreshIndicator), findsNothing, reason: '正文区不再包裹下拉刷新');
    expect(find.byKey(_pagedScrollKey), findsOneWidget);
    final pagedScroll = tester.widget<SingleChildScrollView>(
      find.byKey(_pagedScrollKey),
    );
    expect(
      pagedScroll.physics,
      isNull,
      reason: '分页不再为下拉刷新套 AlwaysScrollableScrollPhysics',
    );
    expect(find.byType(RefreshIndicator), findsNothing);
    expect(harness.repository.events, <String>['toc', 'chapter:0']);
  });

  testWidgets('文字滚动阅读：顶栏同样有刷新按钮，刷新后保持阅读位置', (tester) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    await _pumpReader(
      tester,
      controller: harness.controller,
      size: _desktopSize,
    );

    expect(find.byKey(_refreshButtonKey), findsOneWidget);
    final scrollable = find.descendant(
      of: find.byKey(_bodyKey),
      matching: find.byType(Scrollable),
    );
    expect(scrollable, findsOneWidget, reason: '滚动模式正文只有一个滚动区');
    final scrollView = tester.widget<SingleChildScrollView>(
      find.descendant(
        of: find.byKey(_bodyKey),
        matching: find.byType(SingleChildScrollView),
      ),
    );
    expect(
      scrollView.physics,
      isNull,
      reason: '滚动不再为下拉刷新套 AlwaysScrollableScrollPhysics',
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0), reason: '长章应可滚动');
    position.jumpTo(240);
    await tester.pumpAndSettle();
    expect(position.pixels, closeTo(240, 0.01));

    await tester.tap(find.byKey(_refreshButtonKey));
    await tester.pumpAndSettle();

    expect(harness.repository.clearedChapters, <int>[0]);
    expect(harness.repository.clearedBooks, isEmpty, reason: '不再清整本书缓存');
    expect(harness.repository.events, <String>[
      'toc',
      'chapter:0',
      'clearChapter:0',
      'chapter:0',
    ]);
    final restored = tester.state<ScrollableState>(scrollable).position.pixels;
    expect(restored, closeTo(240, 1.0), reason: '刷新后保持原阅读位置');
  });

  testWidgets('点按刷新：只清当前章缓存，刷新中显示进度并防重入，成功 pill「已刷新本章」', (
    tester,
  ) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    final repository = harness.repository;
    await _pumpReader(tester, controller: harness.controller);
    expect(repository.events, <String>['toc', 'chapter:0']);

    final gate = Completer<void>();
    repository.chapterGate = gate;
    final refresh = find.byKey(_refreshButtonKey);
    await tester.tap(refresh);
    await tester.pump();
    await tester.pump();

    expect(repository.events, <String>[
      'toc',
      'chapter:0',
      'clearChapter:0',
      'chapter:0',
    ]);
    expect(
      find.descendant(of: refresh, matching: find.byType(CircularProgressIndicator)),
      findsOneWidget,
      reason: '刷新中图标换成 20px 进度环',
    );
    expect(
      find.descendant(of: refresh, matching: find.byIcon(Icons.refresh_rounded)),
      findsNothing,
    );
    final button = tester.widget<IconButton>(_refreshIconButton());
    expect(button.onPressed, isNull, reason: '刷新中按钮禁用，重复点按无效');
    expect(
      find.textContaining('第 1 章正文第一段', findRichText: true),
      findsWidgets,
      reason: '刷新中旧内容保持可见',
    );
    expect(
      find.text('正在加载章节…'),
      findsNothing,
      reason: '刷新中不切换为整页加载状态',
    );
    expect(repository.chapterCalls, <int>[0, 0]);

    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('已刷新本章'), findsOneWidget, reason: '成功 pill「已刷新本章」');
    expect(repository.clearedBooks, isEmpty, reason: '不再调用 clearBookCache 清整本书');
    expect(repository.clearedChapters, <int>[0]);
    expect(repository.chapterCalls, <int>[0, 0]);
    expect(
      find.textContaining('第 1 章正文第一段', findRichText: true),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);

    await tester.pumpAndSettle();
    expect(
      tester.widget<IconButton>(_refreshIconButton()).onPressed,
      isNotNull,
      reason: '刷新结束按钮恢复可点',
    );
  });

  testWidgets('刷新失败：保留旧内容与位置，不切整页错误视图，显示失败 pill 且可再点重试', (
    tester,
  ) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    final repository = harness.repository;
    await _pumpReader(tester, controller: harness.controller);

    repository.failNextChapterLoad = true;
    await tester.tap(find.byKey(_refreshButtonKey));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(repository.chapterCalls, <int>[0, 0]);
    expect(repository.clearedChapters, <int>[0]);
    expect(repository.clearedBooks, isEmpty);
    expect(
      find.text('刷新失败，已保留当前内容，可再点刷新重试'),
      findsOneWidget,
      reason: '刷新专用失败 pill',
    );
    expect(
      find.text('章节加载失败'),
      findsNothing,
      reason: '刷新失败不把正文区换成整页错误视图',
    );
    expect(
      find.textContaining('第 1 章正文第一段', findRichText: true),
      findsWidgets,
      reason: '刷新失败保留已加载的旧内容',
    );
    expect(
      tester.widget<IconButton>(_refreshIconButton()).onPressed,
      isNotNull,
      reason: '失败后按钮恢复可点，可再点重试',
    );

    // 再点刷新成功：旧失败 pill 被成功提示替换。
    await tester.tap(find.byKey(_refreshButtonKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已刷新本章'), findsOneWidget);
    expect(repository.chapterCalls, <int>[0, 0, 0]);
    expect(repository.clearedChapters, <int>[0, 0]);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('章节加载中（_chapterLoading）刷新按钮禁用，加载结束自动恢复', (tester) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    final repository = harness.repository;
    final gate = Completer<void>();
    repository.chapterGate = gate;
    await _pumpReader(tester, controller: harness.controller, settle: false);
    for (var i = 0; i < 10 && !repository.events.contains('chapter:0'); i++) {
      await tester.pump();
    }
    expect(repository.events, <String>['toc', 'chapter:0']);

    final refresh = find.byKey(_refreshButtonKey);
    expect(refresh, findsOneWidget);
    expect(
      tester.widget<IconButton>(_refreshIconButton()).onPressed,
      isNull,
      reason: '章节加载中刷新按钮禁用',
    );
    expect(
      find.descendant(of: refresh, matching: find.byIcon(Icons.refresh_rounded)),
      findsOneWidget,
      reason: '非本按钮触发的加载中仍显示刷新图标（38% 禁用态）',
    );
    expect(
      find.descendant(of: refresh, matching: find.byType(CircularProgressIndicator)),
      findsNothing,
    );

    gate.complete();
    await tester.pumpAndSettle();
    expect(
      tester.widget<IconButton>(_refreshIconButton()).onPressed,
      isNotNull,
      reason: '加载结束按钮自动恢复',
    );
  });

  testWidgets('刷新当前章不清图片磁盘缓存', (tester) async {
    final dir = Directory.systemTemp.createTempSync('reader-refresh-image-cache');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final imageCache = ReaderImageCache(rootDir: dir);
    final uri = Uri.parse('https://img.example/cover.jpg');
    await tester.runAsync(() async {
      await imageCache.put(uri, <int>[1, 2, 3, 4]);
    });
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    await _pumpReader(
      tester,
      controller: harness.controller,
      imageCache: imageCache,
    );

    await tester.tap(find.byKey(_refreshButtonKey));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(harness.repository.clearedChapters, <int>[0]);
    expect(find.text('已刷新本章'), findsOneWidget);

    final file = await tester.runAsync(() => imageCache.lookup(uri));
    expect(file, isNotNull, reason: '刷新当前章不得清图片磁盘缓存');
    await tester.pumpAndSettle();
  });

  testWidgets('错误态点按刷新：只清失败章缓存再重试，成功后显示「已刷新本章」', (
    tester,
  ) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    final repository = harness.repository;
    repository.failNextChapterLoad = true;
    await _pumpReader(tester, controller: harness.controller);

    expect(repository.chapterCalls, <int>[0]);
    expect(find.text('章节加载失败'), findsOneWidget, reason: '首次加载失败走整页错误视图');
    expect(find.byKey(_refreshButtonKey), findsOneWidget, reason: '错误态顶栏仍可刷新');

    await tester.tap(find.byKey(_refreshButtonKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(repository.clearedChapters, <int>[0], reason: '只清失败章');
    expect(repository.clearedBooks, isEmpty, reason: '错误态刷新不重拉目录 / 不清整本缓存');
    expect(repository.chapterCalls, <int>[0, 0], reason: '清缓存后重试当前失败章');
    expect(find.text('已刷新本章'), findsOneWidget, reason: '错误态刷新成功也发成功 pill');
    expect(find.text('章节加载失败'), findsNothing, reason: '成功后离开错误视图');
    expect(
      find.textContaining('第 1 章正文第一段', findRichText: true),
      findsWidgets,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('旧目录可用且正文可读时刷新只清单章缓存，不触发 clearBookCache', (tester) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    final repository = harness.repository;
    await _pumpReader(
      tester,
      controller: harness.controller,
      size: _desktopSize,
    );

    // 桌面侧栏目录下拉刷新失败：_tocError 非空，但旧目录与旧正文仍可用。
    repository.failNextTocLoad = true;
    await _pullToRefresh(tester, find.byKey(_tocRefreshKey));
    expect(repository.events, <String>['toc', 'chapter:0', 'clearBook', 'toc']);
    expect(
      find.textContaining('第 1 章正文第一段', findRichText: true),
      findsWidgets,
      reason: '目录重载失败仍保留旧正文',
    );

    await tester.tap(find.byKey(_refreshButtonKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      repository.clearedBooks,
      hasLength(1),
      reason: '刷新按钮不得再清整本缓存（只允许目录面板那次 clearBook）',
    );
    expect(repository.events, <String>[
      'toc',
      'chapter:0',
      'clearBook',
      'toc',
      'clearChapter:0',
      'chapter:0',
    ]);
    expect(find.text('已刷新本章'), findsOneWidget);
    expect(find.text('目录加载失败'), findsNothing, reason: '单章刷新成功即恢复正文，不再显示目录错误视图');
    expect(
      find.textContaining('第 1 章正文第一段', findRichText: true),
      findsWidgets,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('目录缺失时刷新走目录保底：清整本缓存后重拉目录并加载当前章', (tester) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    final repository = harness.repository;
    repository.failNextTocLoad = true;
    await _pumpReader(tester, controller: harness.controller);

    expect(repository.events, <String>['toc']);
    expect(find.text('目录加载失败'), findsOneWidget);
    expect(find.byKey(_refreshButtonKey), findsOneWidget, reason: '目录错误态顶栏仍在');

    await tester.tap(find.byKey(_refreshButtonKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      repository.events,
      <String>['toc', 'clearBook', 'toc', 'chapter:0'],
      reason: '目录缺失时刷新走目录保底（clearBookCache → 重拉目录 → 加载当前章）',
    );
    expect(
      find.textContaining('第 1 章正文第一段', findRichText: true),
      findsWidgets,
    );
    expect(find.text('已刷新本章'), findsNothing, reason: '保底成功且无旧章时不显示单章刷新 pill');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('目录保底分支失败：保留旧正文并提示失败 pill（3 秒）', (tester) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    final repository = harness.repository;
    await _pumpReader(
      tester,
      controller: harness.controller,
      size: _desktopSize,
    );
    expect(repository.events, <String>['toc', 'chapter:0']);

    // 目录重载返回空目录：_toc 变为空而旧正文仍在，下次刷新走目录保底分支。
    repository.tocResult = const <ChapterInfo>[];
    await _pullToRefresh(tester, find.byKey(_tocRefreshKey));
    expect(repository.events, <String>['toc', 'chapter:0', 'clearBook', 'toc']);
    // 保底分支里目录重载失败：应提示失败 pill，而不是静默或成功。
    repository.failNextTocLoad = true;
    await tester.tap(find.byKey(_refreshButtonKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(repository.events, <String>[
      'toc',
      'chapter:0',
      'clearBook',
      'toc',
      'clearBook',
      'toc',
    ]);
    expect(
      find.text('刷新失败，已保留当前内容，可再点刷新重试'),
      findsOneWidget,
      reason: '目录保底分支失败不再静默',
    );
    expect(find.text('目录加载失败'), findsWidgets, reason: '目录为空且重载失败由目录错误视图兜底');
    final snack = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(snack.duration, const Duration(seconds: 3), reason: '失败 pill 展示 3 秒');
    expect(find.text('已刷新本章'), findsNothing);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('刷新期间滚动的位置按应用正文时重新读取，不被拉回发起刷新时的位置', (tester) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    final repository = harness.repository;
    await _pumpReader(
      tester,
      controller: harness.controller,
      size: _desktopSize,
    );
    final scrollable = find.descendant(
      of: find.byKey(_bodyKey),
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(240);
    await tester.pumpAndSettle();

    final gate = Completer<void>();
    repository.chapterGate = gate;
    await tester.tap(find.byKey(_refreshButtonKey));
    await tester.pump();
    await tester.pump();
    expect(
      repository.events,
      <String>['toc', 'chapter:0', 'clearChapter:0', 'chapter:0'],
    );

    // 刷新在途时继续滚动：应用新正文应以此刻的位置为准。
    final live = tester.state<ScrollableState>(scrollable).position;
    live.jumpTo(640);
    await tester.pump();
    expect(live.pixels, closeTo(640, 0.01));

    gate.complete();
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(scrollable).position.pixels,
      closeTo(640, 1.0),
      reason: '刷新成功不得把滚动位置拉回发起刷新时的 240',
    );
    expect(find.text('已刷新本章'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('chrome 隐藏时 F5 刷新不弹出顶底栏，读屏不再暴露隐藏按钮', (tester) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    final repository = harness.repository;
    await _pumpReader(
      tester,
      controller: harness.controller,
      size: _desktopSize,
    );
    final bodyRect = tester.getRect(find.byKey(_bodyKey));
    // 点正文中间收起菜单：顶/底栏隐藏（不透明度 0）。
    await tester.tapAt(bodyRect.center);
    await tester.pumpAndSettle();
    expect(_topChromeOpacity(tester), 0);
    expect(
      tester
          .widget<IgnorePointer>(
            find
                .descendant(
                  of: find.byKey(_topChromeKey),
                  matching: find.byType(IgnorePointer),
                )
                .first,
          )
          .ignoring,
      isTrue,
      reason: '菜单收起后顶栏（含刷新按钮）不接收交互',
    );

    final gate = Completer<void>();
    repository.chapterGate = gate;
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    await tester.pump();
    await tester.pump();

    expect(
      repository.events,
      <String>['toc', 'chapter:0', 'clearChapter:0', 'chapter:0'],
      reason: 'F5 与顶栏刷新按钮同一语义',
    );
    expect(
      _topChromeOpacity(tester),
      0,
      reason: 'chrome 隐藏时原地刷新不得弹出顶/底栏',
    );
    expect(find.text('正在加载章节…'), findsNothing, reason: '刷新中不切整页加载');
    expect(
      find.textContaining('第 1 章正文第一段', findRichText: true),
      findsWidgets,
      reason: '刷新中旧正文可见',
    );

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('已刷新本章'), findsOneWidget);
    expect(_topChromeOpacity(tester), 0, reason: '刷新成功仍保持 chrome 隐藏');
    expect(tester.takeException(), isNull);
  });

  testWidgets('刷新中读屏标签为「正在刷新」，禁用态前景 38% 透明度', (tester) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    final repository = harness.repository;
    final semantics = tester.ensureSemantics();
    await _pumpReader(tester, controller: harness.controller);
    expect(
      tester.getSemantics(find.byKey(_refreshButtonKey)).label,
      '刷新',
      reason: '空闲时读屏标签「刷新」',
    );

    final gate = Completer<void>();
    repository.chapterGate = gate;
    await tester.tap(find.byKey(_refreshButtonKey));
    await tester.pump();
    await tester.pump();

    expect(
      tester.getSemantics(find.byKey(_refreshButtonKey)).label,
      '正在刷新',
      reason: '刷新中读屏标签',
    );
    final button = tester.widget<IconButton>(_refreshIconButton());
    final disabledColor = button.style!.foregroundColor!.resolve(
      <WidgetState>{WidgetState.disabled},
    );
    expect(disabledColor, isNotNull);
    expect(
      disabledColor!.a,
      closeTo(0.38, 0.01),
      reason: '刷新中禁用态前景 38% 透明度',
    );

    gate.complete();
    await tester.pumpAndSettle();
    expect(tester.getSemantics(find.byKey(_refreshButtonKey)).label, '刷新');
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('320 宽窄屏：顶栏刷新按钮不溢出，44×44 热区保持', (tester) async {
    final harness = await _createHarness();
    addTearDown(harness.controller.dispose);
    await _pumpReader(
      tester,
      controller: harness.controller,
      size: const Size(320, 640),
    );
    final refresh = find.byKey(_refreshButtonKey);
    expect(refresh, findsOneWidget);
    expect(tester.getSize(refresh), const Size(44, 44));
    expect(tester.takeException(), isNull, reason: '320 宽顶栏不得溢出');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

/// 记录调用顺序的刷新用内容仓库：目录与正文均由测试给出，不触网。
class _RefreshContent extends ReaderContentRepository {
  _RefreshContent(ReaderStorage storage) : super(storage: storage);

  /// 按发生顺序记录目录加载、清缓存与章节加载。
  final List<String> events = <String>[];
  final List<int> chapterCalls = <int>[];
  final List<String> clearedBooks = <String>[];
  final List<int> clearedChapters = <int>[];

  /// 设置后下一次章节加载会等待它完成（用于观察刷新中状态）。
  Completer<void>? chapterGate;

  /// 下次章节加载抛出可重试错误（模拟刷新失败）。
  bool failNextChapterLoad = false;

  /// 下次目录加载抛出可重试错误（模拟目录刷新失败）。
  bool failNextTocLoad = false;

  /// 目录加载返回的章节列表（默认 [_toc]；测试可改成空目录模拟退化）。
  List<ChapterInfo> tocResult = _toc;

  @override
  Future<({List<ChapterInfo> chapters, bool isComplete})> loadTocWithStatus(
    BookshelfBook book,
  ) async {
    events.add('toc');
    if (failNextTocLoad) {
      failNextTocLoad = false;
      throw const ReaderLoadException('目录刷新失败（测试）');
    }
    return (chapters: tocResult, isComplete: true);
  }

  @override
  Future<ChapterText> loadChapter(BookshelfBook book, int index) async {
    events.add('chapter:$index');
    chapterCalls.add(index);
    final gate = chapterGate;
    if (gate != null) {
      chapterGate = null;
      await gate.future;
    }
    if (failNextChapterLoad) {
      failNextChapterLoad = false;
      throw const ReaderLoadException('刷新失败（测试）');
    }
    return ChapterText(
      title: _toc[index].title,
      content: <String>[
        '第 ${index + 1} 章正文第一段。',
        '第 ${index + 1} 章正文第二段。',
        for (var i = 0; i < 80; i++)
          '第 ${index + 1} 章正文续段 ${i + 1}，用于验证长章滚动位置保持。',
      ].join('\n'),
      fromCache: false,
    );
  }

  @override
  Future<void> clearChapterContent(String bookId, int index) async {
    events.add('clearChapter:$index');
    clearedChapters.add(index);
    await super.clearChapterContent(bookId, index);
  }

  @override
  Future<void> clearBookCache(String bookId) async {
    events.add('clearBook');
    clearedBooks.add(bookId);
    await super.clearBookCache(bookId);
  }
}

class _RefreshController extends ReaderController {
  _RefreshController(ReaderStorage storage, this._repository)
    : super(storage: storage);

  final _RefreshContent _repository;

  @override
  ReaderContentRepository get content => _repository;
}
