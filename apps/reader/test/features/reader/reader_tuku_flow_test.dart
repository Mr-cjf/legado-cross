import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/book_detail_page.dart';
import 'package:legado_cross/features/reader/presentation/category_book_list.dart';
import 'package:legado_cross/features/reader/presentation/discover_page.dart';
import 'package:legado_cross/features/reader/presentation/image_reader_page.dart';
import 'package:legado_cross/features/reader/presentation/offline_comic_illustration.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/modu_tuku_fixture.dart';

/// 夹具 04 的真实元信息（与夹具原文核对后用于断言）。
const String _sourceName = '图库漫画';
const String _sourceUrl = 'https://www.tuku.cc/';
const String _bookUrl = '/offline-sample/comic/tk-g02-1/';
const String _bookName = '和青梅竹马之间不会有恋爱喜剧';

/// 禁止创建真实 HttpClient 的守卫（记录命中并抛错）。
class _RejectingHttpOverrides extends HttpOverrides {
  final List<String> created = <String>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    created.add('createHttpClient');
    return _RejectingHttpClient(created);
  }
}

class _RejectingHttpClient implements HttpClient {
  _RejectingHttpClient(this._created);

  final List<String> _created;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    _created.add('HttpClient.${invocation.memberName}');
    throw StateError('离线回放不应创建真实 HttpClient：${invocation.memberName}');
  }
}

/// 点可见目标：先确保进入视口再点击。
Future<void> _tapVisible(
  WidgetTester tester,
  Finder finder, {
  required String label,
}) async {
  expect(finder, findsWidgets, reason: '找不到可点击目标：$label');
  final target = finder.first;
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

/// 找到 CategoryBookList 内的滚动视图。
Finder _resultsScrollable() {
  final results = find.byType(CategoryBookList);
  expect(results, findsOneWidget);
  return find.descendant(of: results, matching: find.byType(Scrollable)).first;
}

/// 把结果列表滚到底部，暴露分页摘要与「下一页」。
Future<void> _scrollResultsToBottom(WidgetTester tester) async {
  final state = tester.state<ScrollableState>(_resultsScrollable());
  final position = state.position;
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

/// 把结果列表滚回顶部，暴露当前地址、筛选选择器与第 1 本书。
Future<void> _scrollResultsToTop(WidgetTester tester) async {
  final state = tester.state<ScrollableState>(_resultsScrollable());
  final position = state.position;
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

/// 当前结果列表的滚动偏移。
double _resultsOffset(WidgetTester tester) =>
    tester.state<ScrollableState>(_resultsScrollable()).position.pixels;

/// 在结果列表中点击指定书名的书卡（必要时向下滚动直到构建出来），
/// 返回点击离开书单前那一刻的滚动偏移，供返回后比对。
Future<double> _tapResultBook(WidgetTester tester, String name) async {
  final results = find.byType(CategoryBookList);
  final target = find.descendant(of: results, matching: find.text(name));
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      240,
      scrollable: _resultsScrollable(),
    );
  }
  expect(target, findsWidgets, reason: '找不到可点击的结果书名：$name');
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  final offsetBeforeLeaving = _resultsOffset(tester);
  await tester.tap(target.first);
  await tester.pumpAndSettle();
  return offsetBeforeLeaving;
}

Finder _resultText(String text) => find.descendant(
  of: find.byType(CategoryBookList),
  matching: find.text(text),
);

/// 点击 `label == label` 的 ModuAction。
Finder _action(String label) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label == label,
);

/// 发现页目录/筛选选择器里的选项（两者都是 OutlinedButton）。
Finder _choice(String label) => find.widgetWithText(OutlinedButton, label);

/// 当前结果页的地址文本（要求可见时调用）。
String _currentAddress(WidgetTester tester) {
  final finder = find.textContaining('当前地址 · ');
  expect(finder, findsOneWidget, reason: '结果页应显示当前地址');
  return tester.widget<Text>(finder).data ?? '';
}

/// 断言地址符合期望分类/页，并排除基址拼接产生的双斜杠。
void _expectCategoryAddress(
  WidgetTester tester, {
  required String suffix,
  required String reason,
}) {
  final text = _currentAddress(tester);
  expect(text, startsWith('当前地址 · '));
  expect(text, endsWith(suffix), reason: reason);
  expect(text, isNot(contains('//comics')), reason: '$reason（不应出现基址拼接双斜杠）');
}

void main() {
  final Map<String, dynamic> fixture = loadTukuFixture04();
  final String fixtureText = loadTukuFixture04Text();
  final Map<String, dynamic> sample =
      fixture['offlineSample'] as Map<String, dynamic>;
  final Map<String, dynamic> detail = sample['detail'] as Map<String, dynamic>;
  final List<dynamic> detailChapters = detail['chapters'] as List<dynamic>;
  final Map<String, dynamic> firstChapter =
      detailChapters.first as Map<String, dynamic>;
  final List<dynamic> firstChapterBlocks =
      firstChapter['blocks'] as List<dynamic>;

  HttpOverrides? previousOverrides;
  late _RejectingHttpOverrides httpGuard;

  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    httpGuard = _RejectingHttpOverrides();
    HttpOverrides.global = httpGuard;
  });

  tearDownAll(() {
    HttpOverrides.global = previousOverrides;
  });

  testWidgets(
    '04 图库漫画离线回放：真实 ReaderApp 导入 → 看分类 → 筛选第 2 页 → 详情 → 第一话图文 → 退出恢复',
    (tester) async {
      // 手机竖屏尺寸（真实 ReaderApp 壳层）。
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 真实夹具原文（未改写、未预置书源/缓存）。
      final marker = sample['marker'] as String;
      expect(fixtureText, contains(marker), reason: '输入必须包含离线样本 marker');
      expect(fixture['bookSourceName'], _sourceName);
      expect(fixture['bookSourceUrl'], _sourceUrl);
      expect((fixture['bookSourceType'] as num).toInt(), 2);
      expect(firstChapter['title'], '第1话 一起长大的早晨');
      expect(firstChapterBlocks.length, 7);
      expect(detailChapters.length, 12);

      // 严格守卫：任何联网或 JS 规则求值立即失败。
      final networkGuard = ReplayNetworkGuard();
      final ruleGuard = ReplayRuleGuard();
      final storage = InMemoryReaderStorage();
      final services = createDefaultAppServices(
        innerHttpClient: networkGuard,
        ruleEngine: ruleGuard,
      );
      final controller = ReaderController(storage: storage, services: services);
      final importService = SourceImportService(services);
      addTearDown(controller.dispose);

      expect(
        await services.repository.getAll(),
        isEmpty,
        reason: '开始前仓库必须为空（不得预写书源）',
      );
      expect(storage.snapshot, isEmpty, reason: '开始前缓存必须为空（不得预写缓存）');
      expect(controller.books, isEmpty, reason: '开始前书架必须为空（不得预写书架）');

      await tester.pumpWidget(
        ReaderApp(controller: controller, importService: importService),
      );
      await tester.pumpAndSettle();
      expect(controller.books, isEmpty);
      expect(find.text('添加书源'), findsWidgets, reason: '空书架应提供「添加书源」入口');

      // 1) 真实壳层导入：空书架 → 添加书源 → 粘贴夹具原文 → 识别并预览 → 保存所选书源。
      await _tapVisible(tester, find.text('添加书源'), label: '空书架「添加书源」');
      final input = find.byType(TextField);
      expect(input, findsWidgets, reason: '添加书源对话框应有输入框');
      await tester.ensureVisible(input.first);
      await tester.enterText(input.first, fixtureText);
      await tester.pumpAndSettle();
      await _tapVisible(tester, find.text('识别并预览'), label: '「识别并预览」');
      await _tapVisible(tester, find.text('保存所选书源'), label: '「保存所选书源」');

      final imported = await services.repository.getAll();
      expect(imported, hasLength(1));
      expect(imported.single.bookSourceName, _sourceName);
      expect(imported.single.bookSourceUrl, _sourceUrl);
      expect(imported.single.bookSourceType, 2);
      expect(imported.single.extra['offlineSample'], isNotNull);
      expect(
        find.text('看分类'),
        findsOneWidget,
        reason: '图库（type 2）导源后应出现「看分类」入口',
      );

      // 2) 「看分类」→ 壳层真实导航切换到发现页并定向到该源（IndexedStack 保留首页各页实例）。
      await _tapVisible(tester, find.text('看分类'), label: '导入结果「看分类」');
      expect(find.byType(DiscoverPage), findsOneWidget, reason: '壳层应切到真实发现页');
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is ModuAction && widget.label.startsWith('$_sourceName，'),
        ),
        findsOneWidget,
        reason: '发现页应定向展开「图库漫画」书源',
      );
      expect(controller.books, isEmpty, reason: '仅进入发现页不应入架');

      // 3) 真实筛选选择器：先点目录里的「热血-港台」进入结果区并显示筛选器，
      //    再依次点「已完结」「连载中」「日本」「恋爱」四个筛选胶囊。
      await _tapVisible(tester, _choice('热血-港台'), label: '目录「热血-港台」');
      expect(find.byType(CategoryBookList), findsOneWidget);
      await tester.pumpAndSettle();
      _expectCategoryAddress(
        tester,
        suffix: '/comics-region1-tag1-status1-p1/',
        reason: '目录「热血-港台」应属 连载中/港台/热血 第 1 页',
      );

      await _tapVisible(tester, _choice('已完结'), label: '筛选「已完结」');
      _expectCategoryAddress(
        tester,
        suffix: '/comics-region1-tag1-status2-p1/',
        reason: '点「已完结」后应为 已完结/港台/热血 第 1 页',
      );

      await _tapVisible(tester, _choice('连载中'), label: '筛选「连载中」');
      _expectCategoryAddress(
        tester,
        suffix: '/comics-region1-tag1-status1-p1/',
        reason: '点「连载中」后应回到 连载中/港台/热血 第 1 页',
      );

      await _tapVisible(tester, _choice('日本'), label: '筛选「日本」');
      _expectCategoryAddress(
        tester,
        suffix: '/comics-region2-tag1-status1-p1/',
        reason: '点「日本」后应为 连载中/日本/热血 第 1 页',
      );

      await _tapVisible(tester, _choice('恋爱'), label: '筛选「恋爱」');
      _expectCategoryAddress(
        tester,
        suffix: '/comics-region2-tag2-status1-p1/',
        reason: '点「恋爱」后应为 连载中/日本/恋爱 第 1 页',
      );

      // 4) 第 1 页：3 本书来自离线样本，tk-g02-1 不在第 1 页。
      await _scrollResultsToBottom(tester);
      expect(find.textContaining('第 1 页'), findsOneWidget);
      expect(_resultText('恋爱短篇 二'), findsWidgets);
      expect(_resultText('恋爱短篇 三'), findsWidgets);
      expect(_resultText('恋爱短篇 四'), findsWidgets);
      expect(_resultText(_bookName), findsNothing, reason: 'tk-g02-1 只在第 2 页');

      // 5) 翻到第 2 页：地址、摘要、3 本书都来自离线样本。
      await _tapVisible(tester, _action('下一页'), label: '分页「下一页」');
      await tester.pumpAndSettle();
      await _scrollResultsToTop(tester);
      _expectCategoryAddress(
        tester,
        suffix: '/comics-region2-tag2-status1-p2/',
        reason: '第 2 页地址应仍属 连载中/日本/恋爱',
      );
      await _scrollResultsToBottom(tester);
      expect(find.textContaining('第 2 页'), findsOneWidget);
      expect(_resultText(_bookName), findsWidgets);
      expect(_resultText('恋爱短篇 五'), findsWidgets);
      expect(_resultText('恋爱短篇 六'), findsWidgets);
      expect(_resultText('恋爱短篇 二'), findsNothing, reason: '第 2 页不应残留第 1 页条目');

      // 6) 点第 2 页目标书的详情链接 → 真实详情路由。
      //    进入详情前书单已滚动到非零位置，记录该偏移供返回后核对。
      final savedListOffset = await _tapResultBook(tester, _bookName);
      expect(
        savedListOffset,
        greaterThan(0),
        reason: '离开书单前应已滚动到非零位置（避免无意义的 0==0 比对）',
      );
      expect(find.byType(BookDetailPage), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('书籍详情'), findsOneWidget);
      expect(find.text('12 章'), findsOneWidget, reason: '目录应来自离线样本的 12 章');
      expect(find.text('青叶遥（演示）'), findsWidgets, reason: '详情应展示离线样本的作者元信息');
      expect(find.text('连载中'), findsWidgets, reason: '详情应展示离线样本的状态元信息');
      expect(
        find.widgetWithText(FilledButton, '阅读'),
        findsOneWidget,
        reason: '未入架主按钮应为「阅读」',
      );
      expect(find.widgetWithText(OutlinedButton, '放入书架'), findsOneWidget);
      expect(controller.books, isEmpty, reason: '进入详情不等于入架');

      // 7) 「放入书架」：离线回放样本明确提示不支持且不落库，之后仍可正常试读。
      await _tapVisible(
        tester,
        find.widgetWithText(OutlinedButton, '放入书架'),
        label: '详情「放入书架」',
      );
      expect(
        find.text('离线回放样本暂不支持加入书架，仍可阅读。'),
        findsOneWidget,
        reason: '离线回放样本点「放入书架」应提示不支持',
      );
      expect(controller.books, isEmpty, reason: '离线回放样本点「放入书架」不得入架');
      expect(
        controller.findBook(BookshelfBook.networkId(_sourceUrl, _bookUrl)),
        isNull,
        reason: '书架不得出现该书的落库记录',
      );
      expect(
        (await services.repository.getAll()),
        hasLength(1),
        reason: '点「放入书架」不得改动书源仓库',
      );
      expect(
        find.widgetWithText(FilledButton, '阅读'),
        findsOneWidget,
        reason: '提示后主按钮仍为「阅读」',
      );

      // 8) 查看目录 → 选第一话 → 真实壳层分派图文阅读页。
      await _tapVisible(tester, find.text('查看目录'), label: '「查看目录」');
      expect(find.text('第1话 一起长大的早晨'), findsOneWidget);
      await _tapVisible(
        tester,
        find.text('第1话 一起长大的早晨'),
        label: '首话「第1话 一起长大的早晨」',
      );

      // 9) 图文流：真实 ImageReaderPage / ReaderPage / ReaderImageFlow / OfflineComicIllustration（无注入 imageLoader）。
      expect(find.byType(ImageReaderPage), findsOneWidget);
      expect(find.byType(ReaderPage), findsOneWidget);
      expect(find.byType(ReaderImageFlow), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.textContaining('（演示旁白）青梅竹马的早晨，总是从同一班电车开始。'), findsOneWidget);
      expect(find.text('图片加载失败'), findsNothing);
      expect(find.text('重试'), findsNothing);
      final imageScroll = tester
          .widget<SingleChildScrollView>(
            find.byKey(const ValueKey('reader-image-scroll')),
          )
          .controller!;
      expect(imageScroll.hasClients, isTrue);
      // 滚到底会自动进入下一章：这里停在阈值（max(80, 视口/3)）之外逐屏下移，
      // 让懒加载队列加载完全部离线示意图而仍留在第一话。
      for (var i = 0; i < 8; i++) {
        final position = imageScroll.position;
        final limit =
            position.maxScrollExtent -
            math.max(80.0, position.viewportDimension / 3) -
            8;
        imageScroll.jumpTo(
          math.min(position.pixels + position.viewportDimension, limit),
        );
        await tester.pumpAndSettle();
      }
      final indices =
          tester
              .widgetList<OfflineComicIllustration>(
                find.byType(OfflineComicIllustration),
              )
              .map((widget) => widget.index)
              .toList()
            ..sort();
      final badgeCount = find.text('离线示意图').evaluate().length;
      expect(indices, <int>[
        3,
        4,
        5,
        6,
        7,
        8,
      ], reason: 'art/03..08.svg 应走默认离线示意图组件');
      expect(badgeCount, 6, reason: '6 个离线示意图角标');
      expect(networkGuard.attempts, isEmpty);
      expect(ruleGuard.attempts, isEmpty);

      // 10) 退出试读：图文试读不支持加架 → 明确「退出试读？」而非询问留在书架，保留取消与放弃行为。
      final scrolledBeforeExit = imageScroll.position.pixels;
      expect(scrolledBeforeExit, greaterThan(0), reason: '退出前应已滚离章首');
      await _tapVisible(tester, find.text('返回'), label: '阅读页「返回」');
      expect(
        find.text('把这本书留在书架？'),
        findsNothing,
        reason: '不可入架的图文试读不应询问是否留在书架',
      );
      expect(find.text('退出试读？'), findsOneWidget);
      expect(find.text('此图文试读暂不支持加入书架。'), findsOneWidget);
      expect(find.text('退出后不保留本次阅读位置。'), findsOneWidget);
      expect(find.text('加入并返回'), findsNothing, reason: '图文离线试读不应提供加入书架按钮');
      expect(find.text('暂不加入，返回'), findsNothing);
      expect(find.text('再读一会儿'), findsOneWidget);
      expect(find.text('放弃并返回'), findsOneWidget);
      // 取消：仍在试读、仍在本章、滚动位置保留，且不产生新请求。
      await _tapVisible(tester, find.text('再读一会儿'), label: '「再读一会儿」');
      expect(find.text('退出试读？'), findsNothing);
      expect(find.byType(ReaderPage), findsOneWidget);
      expect(find.textContaining('（演示旁白）青梅竹马的早晨，总是从同一班电车开始。'), findsOneWidget);
      expect(
        controller.isTrialBook(BookshelfBook.networkId(_sourceUrl, _bookUrl)),
        isTrue,
        reason: '取消退出后应仍在试读',
      );
      expect(controller.books, isEmpty, reason: '取消退出不得入架');
      expect(
        imageScroll.position.pixels,
        closeTo(scrolledBeforeExit, 0.5),
        reason: '取消退出后应保留阅读滚动位置',
      );
      expect(networkGuard.attempts, isEmpty, reason: '取消退出不应产生网络请求');
      expect(ruleGuard.attempts, isEmpty, reason: '取消退出不应产生规则求值');
      expect(httpGuard.created, isEmpty, reason: '取消退出不应创建真实 HttpClient');
      // 放弃并返回：清除试读会话、不保留阅读位置、回到详情。
      await _tapVisible(tester, find.text('返回'), label: '阅读页「返回」');
      expect(find.text('退出试读？'), findsOneWidget);
      await _tapVisible(tester, find.text('放弃并返回'), label: '「放弃并返回」');

      // 11) 回到详情：试读会话已清除、书架仍为空、主按钮回到未开始状态。
      expect(find.byType(BookDetailPage), findsOneWidget);
      expect(find.byType(ReaderPage), findsNothing);
      expect(controller.books, isEmpty, reason: '放弃并返回不应入架');
      expect(
        controller.isTrialBook(BookshelfBook.networkId(_sourceUrl, _bookUrl)),
        isFalse,
        reason: '试读会话应被清除',
      );
      expect(find.text('放弃并返回'), findsNothing);
      expect(find.text('退出试读？'), findsNothing);
      final primaryLabels = find
          .descendant(
            of: find.byType(FilledButton),
            matching: find.byType(Text),
          )
          .evaluate()
          .map((element) => (element.widget as Text).data)
          .whereType<String>()
          .toList();
      expect(primaryLabels, contains(anyOf('阅读', '继续阅读')));
      expect(find.text('开始阅读'), findsNothing);
      expect(find.text('继续试读'), findsNothing);
      expect(find.text('12 章'), findsOneWidget, reason: '返回详情后目录仍为 12 章');
      // 退出试读后不得产生重复网络/JS/HttpClient 请求。
      expect(networkGuard.attempts, isEmpty, reason: '退出试读后不得产生重复网络请求');
      expect(ruleGuard.attempts, isEmpty, reason: '退出试读后不得产生重复规则/JS 求值');
      expect(httpGuard.created, isEmpty, reason: '退出试读后不得创建真实 HttpClient');

      // 12) 详情返回 → 壳层发现页仍停留在原分类第 2 页、原筛选位置与原滚动偏移（visual-spec §11）。
      await _tapVisible(tester, find.byTooltip('返回'), label: '详情页返回按钮');
      expect(find.byType(DiscoverPage), findsOneWidget);
      expect(find.byType(CategoryBookList), findsOneWidget);
      final restoredListOffset = _resultsOffset(tester);
      expect(
        restoredListOffset,
        greaterThan(0),
        reason: '返回书单后滚动偏移应为非零（确实滚动过）',
      );
      expect(
        restoredListOffset,
        closeTo(savedListOffset, 0.5),
        reason: '返回原书单后应保持离开前的滚动偏移',
      );
      await _scrollResultsToTop(tester);
      _expectCategoryAddress(
        tester,
        suffix: '/comics-region2-tag2-status1-p2/',
        reason: '返回后应仍在 连载中/日本/恋爱 第 2 页',
      );
      expect(_choice('连载中'), findsOneWidget, reason: '筛选器仍保留在结果页顶部');
      expect(_choice('日本'), findsOneWidget, reason: '筛选器仍保留在结果页顶部');
      expect(_choice('恋爱'), findsOneWidget, reason: '筛选器仍保留在结果页顶部');
      await _scrollResultsToBottom(tester);
      expect(find.textContaining('第 2 页'), findsOneWidget);
      expect(_resultText(_bookName), findsWidgets);
      expect(_resultText('恋爱短篇 五'), findsWidgets);
      expect(_resultText('恋爱短篇 六'), findsWidgets);
      expect(_resultText('恋爱短篇 二'), findsNothing);

      // 收尾：全程零联网、零 JS、零真实 HttpClient。
      expect(networkGuard.attempts, isEmpty, reason: '整条 04 路线不得发起网络请求');
      expect(ruleGuard.attempts, isEmpty, reason: '整条 04 路线不得执行 JS/规则求值');
      expect(httpGuard.created, isEmpty, reason: '整条 04 路线不得创建真实 HttpClient');
      expect(await services.repository.getAll(), hasLength(1));

      // 清空树并放掉可能残留的计时器，避免 pending timer 报错。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    },
  );
}
