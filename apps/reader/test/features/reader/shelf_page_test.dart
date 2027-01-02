import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/legado_core.dart'
    show InMemoryBookSourceRepository;
import 'package:legado_cross/core/logging/app_logger.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/book_cover.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/shelf_components.dart';
import 'package:legado_cross/features/reader/presentation/shelf_page.dart';
import 'package:legado_cross/features/reader/presentation/sidebar_navigation.dart';
import 'package:material_ui/material_ui.dart';

const _firstSource = BookSource(
  bookSourceUrl: 'https://one.example',
  bookSourceName: '松窗书房',
  bookSourceGroup: '小说， 自选',
);
const _secondSource = BookSource(
  bookSourceUrl: 'https://two.example',
  bookSourceName: '白鹭书屋',
  bookSourceGroup: '散文',
);

BookshelfBook _book(BookSource source, String title, String author) {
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

/// 读取全部书源时抛错的仓库：触发书架的失败投影路径。
class _ReadFailingRepository extends InMemoryBookSourceRepository {
  @override
  Future<List<BookSource>> getAll() async {
    throw StateError('fixture read failure');
  }
}

/// 记录事件的测试 logger。
class _RecordingLogger implements AppLogger {
  final List<LogEvent> events = <LogEvent>[];

  @override
  void emit(LogEvent event) => events.add(event);

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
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

/// 封面占位 [BookCover] 大尺寸时也会渲染书名，这里只匹配卡片正文里的书名。
Finder _title(String text) => find.byElementPredicate(
  (element) =>
      element.widget is Text &&
      (element.widget as Text).data == text &&
      element.findAncestorWidgetOfExactType<BookCover>() == null,
);

/// 尝试把系统中文字体注册成专用字族，让网格卡片按真实字形度量布局；
/// 历史 820×1180 / 1440×900 的网格卡片溢出是在带字体渲染时发现的。
/// 找不到可加载字体时返回 null，测试仍用默认测试字体执行同一组断言。
Future<String?> _loadSystemSansFont() async {
  const candidates = <String>[
    r'C:\Windows\Fonts\msyh.ttc',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
    '/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc',
    '/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc',
    '/System/Library/Fonts/PingFang.ttc',
  ];
  for (final path in candidates) {
    final file = File(path);
    if (!file.existsSync()) continue;
    try {
      final loader = FontLoader('ModuRegressionSans')
        ..addFont(
          Future<ByteData>.value(
            ByteData.sublistView(await file.readAsBytes()),
          ),
        );
      await loader.load();
      return 'ModuRegressionSans';
    } catch (_) {
      // 引擎不接受该字体文件（如部分 TTC）时继续尝试下一个候选。
    }
  }
  return null;
}

void main() {
  late ReaderController controller;
  late SourceImportService service;
  String? regressionFont;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    regressionFont = await _loadSystemSansFont();
  });

  setUp(() async {
    final services = createDefaultAppServices(
      initialSources: [_firstSource, _secondSource],
    );
    controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    service = SourceImportService(services);
    await controller.load();
  });

  tearDown(() => controller.dispose());

  Future<void> pumpShelf(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    String? fontFamily,
    TargetPlatform? platform,
    double textScale = 1.0,
    VoidCallback? onDiscover,
    VoidCallback? onSearch,
    ShelfOpenSourcesCallback? onSources,
    VoidCallback? onAssistant,
    ShelfOpenDetailCallback? onDetail,
    OpenBookCallback? onRead,
    Future<void> Function(BuildContext context)? onImportSources,
    bool isActive = true,
    ValueListenable<bool>? activeListenable,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    var theme = buildModuTheme();
    if (fontFamily != null) {
      theme = theme.copyWith(
        textTheme: theme.textTheme.apply(fontFamily: fontFamily),
      );
    }
    if (platform != null) {
      theme = theme.copyWith(platform: platform);
    }
    Widget buildShelf(bool active) => ShelfPage(
      controller: controller,
      importService: service,
      onOpenBook: onRead ?? (book, {restart = false}) {},
      onOpenDiscover: onDiscover,
      onOpenSearch: onSearch,
      onOpenSources: onSources,
      onOpenAssistant: onAssistant,
      onOpenDetail: onDetail,
      onImportSources: onImportSources,
      isActive: active,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        builder: textScale == 1.0
            ? null
            : (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!,
              ),
        home: activeListenable == null
            ? buildShelf(isActive)
            : ValueListenableBuilder<bool>(
                valueListenable: activeListenable,
                builder: (context, active, _) => buildShelf(active),
              ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('空书架引导搜书，手机的发现和书源入口可用', (tester) async {
    final actions = <String>[];
    await pumpShelf(
      tester,
      onSearch: () => actions.add('search'),
      onDiscover: () => actions.add('discover'),
      onSources: () async => actions.add('sources'),
    );

    expect(find.text('你的书架还是空的'), findsOneWidget);
    // 手机档取消底部标签栏：发现与书源入口收进悬浮抽屉（宽 min(64vw,240)），
    // 默认收起在屏外，正文满宽零占位。
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(ShelfSidebar), findsOneWidget);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -240);
    final workspace = tester.getRect(
      find.byKey(const ValueKey('shelf-workspace')),
    );
    expect(workspace.left, 0);
    expect(workspace.width, 390, reason: '手机正文满宽零占位');
    expect(find.byTooltip('添加书源'), findsOneWidget);
    await _tap(tester, find.text('去搜书'));
    await _tap(tester, find.text('搜书'));
    await _openDrawer(tester);
    expect(
      find.byKey(const ValueKey<String>('shelf-nav-discover')).hitTestable(),
      findsOneWidget,
    );
    await _tap(tester, find.byKey(const ValueKey<String>('shelf-nav-discover')));
    await _openDrawer(tester);
    await _tap(tester, find.byKey(const ValueKey<String>('shelf-nav-sources')));
    expect(actions, ['search', 'search', 'discover', 'sources']);
  });

  testWidgets('手机图标栏提供第 4 项「AI 助手」入口并回调', (tester) async {
    final actions = <String>[];
    await pumpShelf(
      tester,
      onDiscover: () {},
      onSources: () async {},
      onAssistant: () => actions.add('assistant'),
    );

    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(SidebarNavTile), findsNWidgets(4));
    // 悬浮抽屉收起时入口在屏外；展开后第 4 项可见可点。
    expect(
      find.byKey(const ValueKey<String>('shelf-nav-assistant')).hitTestable(),
      findsNothing,
      reason: '收起态导航入口在屏外，不拦截正文',
    );
    await _openDrawer(tester);
    expect(
      find.byKey(const ValueKey<String>('shelf-nav-assistant')).hitTestable(),
      findsOneWidget,
    );
    await _tap(tester, find.byKey(const ValueKey<String>('shelf-nav-assistant')));
    expect(actions, ['assistant']);
  });

  testWidgets('书源多分组与阅读状态交叉筛选，空态可以清除筛选', (tester) async {
    final first = _book(_firstSource, '看潮', '江白');
    final second = _book(_secondSource, '记雨', '叶舟');
    await controller.addBook(first);
    await controller.addBook(second);
    await pumpShelf(tester);

    expect(find.text('松窗书房'), findsOneWidget);
    expect(find.text('白鹭书屋'), findsOneWidget);
    expect(find.text('旧书源名'), findsNothing);
    final scope = find.byTooltip('按书源分组筛选');
    await _tap(tester, scope);
    await _tap(tester, find.text('自选'));
    expect(find.byKey(ValueKey(first.id)), findsOneWidget);
    expect(find.byKey(ValueKey(second.id)), findsNothing);

    // 抽屉内的旧筛选导航（未注入发现 / 书源回调时）与正文筛选条同名，
    // 这里限定到正文里可点的那一个（抽屉收起在屏外）。
    await _tap(tester, find.text('已读完').hitTestable());
    expect(find.text('当前筛选没有书籍'), findsOneWidget);
    await _tap(tester, find.text('清除筛选'));
    expect(find.byKey(ValueKey(first.id)), findsOneWidget);
    expect(find.byKey(ValueKey(second.id)), findsOneWidget);
  });

  testWidgets('书籍正文和菜单各自可操作，移除需要确认', (tester) async {
    final semantics = tester.ensureSemantics();
    final book = _book(_firstSource, '看潮', '江白');
    await controller.addBook(book);
    final actions = <String>[];
    await pumpShelf(
      tester,
      onRead: (book, {restart = false}) =>
          actions.add('read:${book.id}:$restart'),
      onDetail: (book, {required openSourcePicker}) =>
          actions.add('detail:${book.id}:$openSourcePicker'),
    );

    expect(find.bySemanticsLabel(RegExp(r'阅读《看潮》.*来源 松窗书房')), findsOneWidget);
    await _tap(tester, _title('看潮'));
    final menu = find.byTooltip('书籍操作');
    expect(tester.getSize(menu).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(menu).height, greaterThanOrEqualTo(44));
    await _tap(tester, menu);
    await _tap(tester, find.text('查看详情'));
    await _tap(tester, menu);
    await _tap(tester, find.text('更换书源'));
    expect(actions, [
      'read:${book.id}:false',
      'detail:${book.id}:false',
      'detail:${book.id}:true',
    ]);

    await _tap(tester, menu);
    await _tap(tester, find.text('从书架移除'));
    expect(find.byType(BottomSheet), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(controller.findBook(book.id), isNotNull);
    await _tap(tester, menu);
    await _tap(tester, find.text('从书架移除'));
    await _tap(tester, find.text('移除'));
    expect(controller.findBook(book.id), isNull);
    expect(find.text('你的书架还是空的'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('注入导入书源回调时手机空架入口调用一次且不弹本地对话框', (tester) async {
    final contexts = <BuildContext>[];
    final pending = Completer<void>();
    await pumpShelf(
      tester,
      onImportSources: (context) {
        contexts.add(context);
        return pending.future;
      },
    );

    await tester.tap(find.text('添加书源'));
    await tester.pump();
    expect(contexts, hasLength(1));
    // 回调未结束时再次点击不重复触发。
    await tester.tap(find.text('添加书源'));
    await tester.pump();
    expect(contexts, hasLength(1));
    expect(find.text('选个书源文件，或粘贴链接 / JSON。'), findsNothing);

    pending.complete();
    await tester.pumpAndSettle();
    expect(contexts, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('注入导入书源回调时手机有书与桌面侧栏入口各自调用一次', (tester) async {
    await controller.addBook(_book(_firstSource, '看潮', '江白'));
    var calls = 0;
    await pumpShelf(tester, onImportSources: (_) async => calls++);

    await _tap(tester, find.byTooltip('添加书源'));
    expect(calls, 1);
    expect(find.text('选个书源文件，或粘贴链接 / JSON。'), findsNothing);

    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    final sidebarAdd = find.descendant(
      of: find.byType(ShelfSidebar),
      matching: find.text('添加书源'),
    );
    await _tap(tester, sidebarAdd);
    expect(calls, 2);
    expect(find.text('选个书源文件，或粘贴链接 / JSON。'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('注入回调返回前页面已卸载时不抛异常', (tester) async {
    final pending = Completer<void>();
    await pumpShelf(tester, onImportSources: (_) => pending.future);
    await tester.tap(find.text('添加书源'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('未注入导入书源回调时保留本地添加书源弹窗', (tester) async {
    await pumpShelf(tester);
    await tester.tap(find.text('添加书源'));
    await tester.pumpAndSettle();
    expect(find.text('选个书源文件，或粘贴链接 / JSON。'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(find.text('选个书源文件，或粘贴链接 / JSON。'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机书架内查找匹配作者，Escape 归还入口焦点', (tester) async {
    final first = _book(_firstSource, '看潮', '江白');
    final second = _book(_secondSource, '记雨', '叶舟');
    await controller.addBook(first);
    await controller.addBook(second);
    await pumpShelf(tester, onSearch: () {});

    final open = find
        .widgetWithIcon(IconButton, Icons.search_rounded)
        .hitTestable();
    await _tap(tester, open);
    expect(find.byKey(const ValueKey('shelf-mobile-search')), findsOneWidget);
    await tester.enterText(find.byType(TextField), '叶舟');
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey(second.id)), findsOneWidget);
    expect(find.byKey(ValueKey(first.id)), findsNothing);
    await tester.enterText(find.byType(TextField), '零匹配');
    await tester.pumpAndSettle();
    expect(find.text('书架里还没有这本书'), findsOneWidget);
    expect(find.text('去搜书'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('shelf-mobile-search')), findsNothing);
    expect(tester.widget<IconButton>(open).focusNode!.hasFocus, isTrue);
  });

  testWidgets('隐藏的移动书架内查找不拦截系统返回，恢复显示保留查找状态', (tester) async {
    await controller.addBook(_book(_firstSource, '看潮', '江白'));
    await controller.addBook(_book(_secondSource, '记雨', '叶舟'));
    final active = ValueNotifier<bool>(true);
    addTearDown(active.dispose);
    await pumpShelf(tester, onSearch: () {}, activeListenable: active);

    await _tap(
      tester,
      find.widgetWithIcon(IconButton, Icons.search_rounded).hitTestable(),
    );
    await tester.enterText(find.byType(TextField), '叶舟');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('shelf-mobile-search')), findsOneWidget);

    active.value = false;
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '叶舟',
    );

    // 隐藏时不能拦截其它 tab 的系统返回，也不能清空书架内查找。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('shelf-mobile-search')), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '叶舟',
    );

    active.value = true;
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('shelf-mobile-search')), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '叶舟',
    );

    // 显示时仍由书架内查找消费返回，退出查找。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('shelf-mobile-search')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('跨视口宽度按工作区选列，切换列表仍保留分组', (tester) async {
    await controller.addBook(_book(_firstSource, '看潮', '江白'));
    await pumpShelf(tester, size: const Size(320, 740));
    await _tap(tester, find.byTooltip('按书源分组筛选'));
    await _tap(tester, find.text('小说'));

    for (final (size, columns, sidebarWidth, sidebarLeft)
        in <(Size, int, double, double)>[
      // 手机 / 平板正文满宽（workspace = 视口宽），抽屉宽 min(64vw,240) 收起在屏外；
      // 桌面 ≥1200 常驻 232px，workspace 让出 232。
      (const Size(320, 740), 3, 204.8, -204.8),
      (const Size(600, 540), 3, 240, -240),
      (const Size(800, 900), 5, 240, -240),
      (const Size(960, 900), 6, 240, -240),
      (const Size(1280, 800), 6, 232, 0),
      (const Size(1600, 900), 7, 232, 0),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      final delegate =
          grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, columns, reason: '$size');
      expect(find.text('小说'), findsOneWidget);
      expect(
        tester.getSize(find.byType(ShelfSidebar)).width,
        closeTo(sidebarWidth, 0.01),
      );
      expect(
        tester.getTopLeft(find.byType(ShelfSidebar)).dx,
        closeTo(sidebarLeft, 0.01),
        reason: '$size 抽屉收起在屏外 / 桌面常驻贴左缘',
      );
      expect(tester.takeException(), isNull);
    }

    await _tap(tester, find.byTooltip('切换列表视图'));
    expect(find.byType(SliverGrid), findsNothing);
    expect(
      tester.widget<ShelfBookCard>(find.byType(ShelfBookCard)).listLayout,
      isTrue,
    );
    expect(find.text('小说'), findsOneWidget);
  });

  testWidgets('带阅读进度的网络书在 820×1180 与 1440×900 网格中字段完整可见无溢出', (tester) async {
    final first = _book(_firstSource, '看潮', '江白');
    final second = _book(_secondSource, '记雨', '叶舟');
    await controller.addBook(first);
    await controller.addBook(second);
    final progressByBook = <BookshelfBook, ReadingProgress>{
      first: ReadingProgress(
        bookId: first.id,
        chapterIndex: 37,
        charOffset: 800,
        chapterLength: 3200,
        chapterCount: 120,
        updatedAt: DateTime(2026, 12, 26),
      ),
      second: ReadingProgress(
        bookId: second.id,
        chapterIndex: 4,
        charOffset: 500,
        chapterLength: 2000,
        chapterCount: 60,
        updatedAt: DateTime(2026, 12, 26),
      ),
    };
    for (final progress in progressByBook.values) {
      await controller.saveProgress(progress, persist: false);
    }

    await pumpShelf(
      tester,
      size: const Size(820, 1180),
      fontFamily: regressionFont,
    );

    for (final size in <Size>[const Size(820, 1180), const Size(1440, 900)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      final label = '${size.width.toInt()}×${size.height.toInt()}';
      expect(tester.takeException(), isNull, reason: '$label 书架网格不应溢出');
      expect(find.byType(ShelfSidebar), findsOneWidget);

      for (final MapEntry(key: book, value: progress)
          in progressByBook.entries) {
        final card = find.byKey(ValueKey(book.id));
        expect(card, findsOneWidget);
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        expect(
          tester.takeException(),
          isNull,
          reason: '$label 《${book.title}》不应溢出',
        );

        // 卡片整体完整落在视口内。
        final cardRect = tester.getRect(card);
        expect(
          cardRect.left,
          greaterThanOrEqualTo(0),
          reason: '$label 《${book.title}》',
        );
        expect(
          cardRect.top,
          greaterThanOrEqualTo(0),
          reason: '$label 《${book.title}》',
        );
        expect(
          cardRect.right,
          lessThanOrEqualTo(size.width),
          reason: '$label 《${book.title}》',
        );
        expect(
          cardRect.bottom,
          lessThanOrEqualTo(size.height),
          reason: '$label 《${book.title}》',
        );

        final sourceName = book.sourceUrl == _firstSource.bookSourceUrl
            ? '松窗书房'
            : '白鹭书屋';
        final fields = <(String, Finder)>[
          ('书名', find.descendant(of: card, matching: _title(book.title))),
          ('作者', find.descendant(of: card, matching: _title(book.author))),
          ('来源', find.descendant(of: card, matching: _title(sourceName))),
          (
            '状态',
            find.descendant(
              of: card,
              matching: _title(percentLabel(progress.bookFraction)),
            ),
          ),
          (
            '进度条',
            find.descendant(of: card, matching: find.byType(ShelfProgressBar)),
          ),
        ];
        for (final (name, field) in fields) {
          final fieldLabel = '$label 《${book.title}》$name';
          expect(field, findsOneWidget, reason: '$fieldLabel 未显示');
          final rect = tester.getRect(field);
          expect(
            rect.top,
            greaterThanOrEqualTo(cardRect.top),
            reason: '$fieldLabel 超出卡片上缘',
          );
          expect(
            rect.left,
            greaterThanOrEqualTo(cardRect.left),
            reason: '$fieldLabel 超出卡片左缘',
          );
          expect(
            rect.right,
            lessThanOrEqualTo(cardRect.right),
            reason: '$fieldLabel 超出卡片右缘',
          );
          expect(
            rect.bottom,
            lessThanOrEqualTo(cardRect.bottom),
            reason: '$fieldLabel 超出卡片下缘',
          );
        }
      }
    }
  });

  Future<void> pressShortcut(
    WidgetTester tester,
    LogicalKeyboardKey modifier,
  ) async {
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(modifier);
    await tester.pump();
  }

  Future<void> focusInsideShelf(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      final context = FocusManager.instance.primaryFocus?.context;
      if (context?.findAncestorWidgetOfExactType<ShelfPage>() != null &&
          context?.findAncestorWidgetOfExactType<EditableText>() == null) {
        return;
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    fail('焦点未能移入书架页内');
  }

  testWidgets('1440 桌面 232 侧栏英文副标完整显示，默认字号与大字数下都不截断', (tester) async {
    await controller.addBook(_book(_firstSource, '看潮', '江白'));

    void expectSubtitleComplete(String label) {
      final text = tester.widget<Text>(find.text('LEGADO-CROSS READER'));
      expect(text.maxLines, isNull, reason: '$label 不应限制副标行数');
      expect(
        text.overflow,
        isNot(TextOverflow.ellipsis),
        reason: '$label 不应省略副标',
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.text('LEGADO-CROSS READER'),
      );
      final content = paragraph.text.toPlainText();
      expect(content, 'LEGADO-CROSS READER', reason: label);
      expect(paragraph.didExceedMaxLines, isFalse, reason: label);
      // 232 侧栏内容宽 = 232 - 22(左) - 16(右) = 194，减去 logo 34 与间距 12 后副标可用 148。
      expect(paragraph.size.width, lessThanOrEqualTo(148.0), reason: label);
      final lineTops = <double>{};
      var visibleCount = 0;
      for (var i = 0; i < content.length; i++) {
        final char = content[i];
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: i, extentOffset: i + 1),
        );
        expect(boxes, isNotEmpty, reason: '$label 字符 $i「$char」未布局');
        for (final box in boxes) {
          lineTops.add(box.top);
          expect(box.left, greaterThanOrEqualTo(-0.01), reason: label);
          expect(box.top, greaterThanOrEqualTo(-0.01), reason: label);
          expect(
            box.bottom,
            lessThanOrEqualTo(paragraph.size.height + 0.01),
            reason: label,
          );
          // 行尾空白允许悬挂在折行边界外（不可见）；所有可见字形必须落在实际排版宽度内。
          if (char.trim().isNotEmpty) {
            visibleCount++;
            expect(
              box.right,
              lessThanOrEqualTo(paragraph.size.width + 0.01),
              reason: '$label 可见字符 $i「$char」超出副标排版宽度',
            );
          }
        }
      }
      expect(visibleCount, 18, reason: '$label 可见字符数量应完整');
      expect(
        lineTops.length,
        greaterThanOrEqualTo(2),
        reason: '$label 副标应完整换行',
      );
      final sidebar = tester.getRect(find.byType(ShelfSidebar));
      final subtitle = tester.getRect(find.text('LEGADO-CROSS READER'));
      expect(sidebar.contains(subtitle.center), isTrue, reason: label);
      expect(subtitle.right, lessThanOrEqualTo(sidebar.right), reason: label);
      expect(tester.takeException(), isNull, reason: label);
    }

    await pumpShelf(
      tester,
      size: const Size(1440, 900),
      fontFamily: regressionFont,
    );
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 232);
    expect(find.text('LEGADO-CROSS READER'), findsOneWidget);
    expectSubtitleComplete('1440×900 默认字号');
    final defaultHeight = tester
        .renderObject<RenderParagraph>(find.text('LEGADO-CROSS READER'))
        .size
        .height;

    // 2.0 大字：副标随字号放大并完整换行显示，侧栏可滚动且无溢出。
    await pumpShelf(
      tester,
      size: const Size(1440, 900),
      fontFamily: regressionFont,
      textScale: 2.0,
    );
    expect(find.text('LEGADO-CROSS READER'), findsOneWidget);
    expectSubtitleComplete('1440×900 大字 2.0');
    final bigParagraph = tester.renderObject<RenderParagraph>(
      find.text('LEGADO-CROSS READER'),
    );
    expect(bigParagraph.textScaler.scale(9.5), closeTo(19.0, 0.01));
    expect(bigParagraph.size.height, greaterThan(defaultHeight * 1.5));
  });

  testWidgets('232 侧栏副标在默认回退宽字形与 2.0 大字下完整换行且可见字形不越界', (tester) async {
    await controller.addBook(_book(_firstSource, '看潮', '江白'));

    await pumpShelf(tester, size: const Size(1440, 900), textScale: 2.0);

    expect(tester.getSize(find.byType(ShelfSidebar)).width, 232);
    expect(find.text('映想'), findsOneWidget);
    expect(find.text('全部书籍'), findsWidgets);
    final paragraph = tester.renderObject<RenderParagraph>(
      find.text('LEGADO-CROSS READER'),
    );
    final content = paragraph.text.toPlainText();
    expect(content, 'LEGADO-CROSS READER');
    expect(paragraph.didExceedMaxLines, isFalse);
    // 232 侧栏内容宽 = 232 - 22(左) - 16(右) = 194，减去 logo 34 与间距 12 后副标可用 148。
    expect(paragraph.size.width, lessThanOrEqualTo(148.0));
    expect(paragraph.textScaler.scale(9.5), closeTo(19.0, 0.01));
    final lineTops = <double>{};
    var visibleCount = 0;
    for (var i = 0; i < content.length; i++) {
      final char = content[i];
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: i, extentOffset: i + 1),
      );
      expect(boxes, isNotEmpty, reason: '字符 $i「$char」未布局');
      for (final box in boxes) {
        lineTops.add(box.top);
        expect(box.left, greaterThanOrEqualTo(-0.01));
        expect(box.top, greaterThanOrEqualTo(-0.01));
        expect(box.bottom, lessThanOrEqualTo(paragraph.size.height + 0.01));
        // 行尾空白允许悬挂在折行边界外（不可见）；所有可见字形必须落在实际排版宽度内。
        if (char.trim().isNotEmpty) {
          visibleCount++;
          expect(
            box.right,
            lessThanOrEqualTo(paragraph.size.width + 0.01),
            reason: '可见字符 $i「$char」超出副标排版宽度',
          );
        }
      }
    }
    expect(visibleCount, 18);
    expect(lineTops.length, greaterThanOrEqualTo(2));
    final sidebar = tester.getRect(find.byType(ShelfSidebar));
    final subtitle = tester.getRect(find.text('LEGADO-CROSS READER'));
    expect(sidebar.contains(subtitle.center), isTrue);
    expect(subtitle.right, lessThanOrEqualTo(sidebar.right));
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜书快捷键提示只在桌面 1440 常规档显示 Ctrl K', (tester) async {
    await controller.addBook(_book(_firstSource, '看潮', '江白'));

    Future<void> pumpAt(Size size, {double textScale = 1.0}) async {
      await pumpShelf(
        tester,
        size: size,
        platform: TargetPlatform.windows,
        textScale: textScale,
        onSearch: () {},
      );
    }

    await pumpAt(const Size(1440, 900));
    expect(find.text('搜书'), findsOneWidget);
    expect(find.text('Ctrl K'), findsOneWidget);
    expect(find.text('⌘ K'), findsNothing);
    final searchButton = find.ancestor(
      of: find.text('搜书'),
      matching: find.byType(OutlinedButton),
    );
    expect(searchButton, findsOneWidget);
    final button = tester.getRect(searchButton);
    final hint = tester.getRect(find.text('Ctrl K'));
    expect(button.contains(hint.center), isTrue);
    expect(hint.right, lessThanOrEqualTo(1440));
    expect(tester.takeException(), isNull);

    // 1200 仍是展开桌面档，保留提示。
    await pumpAt(const Size(1200, 900));
    expect(find.text('Ctrl K'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 1199 进入平板悬浮抽屉：抽屉宽 min(64vw,240) 且收起在屏外，不显示提示，文字搜书按钮仍可点。
    await pumpAt(const Size(1199, 900));
    expect(find.text('Ctrl K'), findsNothing);
    expect(find.text('搜书'), findsOneWidget);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -240);
    expect(tester.takeException(), isNull);

    // 紧凑横屏（桌面宽度、高度 ≤560）不显示提示。
    await pumpAt(const Size(1440, 500));
    expect(find.text('Ctrl K'), findsNothing);
    expect(find.text('搜书'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 平板与手机不显示提示。
    await pumpAt(const Size(900, 800));
    expect(find.text('Ctrl K'), findsNothing);
    expect(find.text('搜书'), findsOneWidget);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
    await pumpAt(const Size(390, 844));
    expect(find.text('Ctrl K'), findsNothing);
    expect(find.text('搜书'), findsOneWidget);
    expect(tester.getSize(find.byType(ShelfSidebar)).width, 240);
    expect(tester.getTopLeft(find.byType(ShelfSidebar)).dx, -240);
    expect(tester.takeException(), isNull);

    // 大字下桌面搜书收成图标按钮，提示随文字一起收起。
    await pumpAt(const Size(1440, 900), textScale: 2.0);
    expect(find.byTooltip('搜书'), findsOneWidget);
    expect(find.text('Ctrl K'), findsNothing);
    expect(tester.takeException(), isNull);

    // 没有外部搜书回调时不显示搜书入口与提示。
    await pumpShelf(
      tester,
      size: const Size(1440, 900),
      platform: TargetPlatform.windows,
    );
    expect(find.text('搜书'), findsNothing);
    expect(find.text('Ctrl K'), findsNothing);
  });

  testWidgets('macOS 桌面搜书提示显示 ⌘ K', (tester) async {
    await controller.addBook(_book(_firstSource, '看潮', '江白'));
    await pumpShelf(
      tester,
      size: const Size(1440, 900),
      platform: TargetPlatform.macOS,
      onSearch: () {},
    );
    expect(find.text('⌘ K'), findsOneWidget);
    expect(find.text('Ctrl K'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面 Ctrl+K 打开外部搜书一次，长按、输入框与弹窗都不重复触发', (tester) async {
    await controller.addBook(_book(_firstSource, '看潮', '江白'));
    final actions = <String>[];
    await pumpShelf(
      tester,
      size: const Size(1440, 900),
      platform: TargetPlatform.windows,
      onSearch: () => actions.add('search'),
    );

    await focusInsideShelf(tester);
    await pressShortcut(tester, LogicalKeyboardKey.controlLeft);
    expect(actions, ['search']);

    // 长按产生的 KeyRepeatEvent 不重复调用。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
    await tester.pump();
    expect(actions, ['search', 'search']);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyK);
    await tester.pump();
    expect(actions, ['search', 'search']);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(actions, ['search', 'search']);

    // 书架内查找输入框聚焦时让给输入，不打开外部搜书。
    await _tap(tester, find.byTooltip('书架内查找'));
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), '看');
    await tester.pumpAndSettle();
    await pressShortcut(tester, LogicalKeyboardKey.controlLeft);
    expect(actions, ['search', 'search']);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '看',
    );

    // Escape 仍可退出书架内查找，随后快捷键恢复有效。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(actions, ['search', 'search']);
    await pressShortcut(tester, LogicalKeyboardKey.controlLeft);
    expect(actions, ['search', 'search', 'search']);

    // 本地弹窗覆盖书架（路由压栈）时快捷键不触发；关闭后恢复。
    await _tap(tester, find.byTooltip('添加书源'));
    expect(find.text('选个书源文件，或粘贴链接 / JSON。'), findsOneWidget);
    await pressShortcut(tester, LogicalKeyboardKey.controlLeft);
    expect(actions, ['search', 'search', 'search']);
    await _tap(tester, find.text('取消'));
    expect(find.text('选个书源文件，或粘贴链接 / JSON。'), findsNothing);
    await focusInsideShelf(tester);
    await pressShortcut(tester, LogicalKeyboardKey.controlLeft);
    expect(actions, ['search', 'search', 'search', 'search']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('macOS 桌面用 ⌘K 触发外部搜书，Control+K 不触发', (tester) async {
    await controller.addBook(_book(_firstSource, '看潮', '江白'));
    final actions = <String>[];
    await pumpShelf(
      tester,
      size: const Size(1440, 900),
      platform: TargetPlatform.macOS,
      onSearch: () => actions.add('search'),
    );

    await focusInsideShelf(tester);
    await pressShortcut(tester, LogicalKeyboardKey.metaLeft);
    expect(actions, ['search']);
    await pressShortcut(tester, LogicalKeyboardKey.controlLeft);
    expect(actions, ['search']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面书架内查找有匹配时结果数进入 liveRegion，0 结果由 RegionStatus 播报', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final first = _book(_firstSource, '看潮', '江白');
    final second = _book(_secondSource, '记雨', '叶舟');
    await controller.addBook(first);
    await controller.addBook(second);
    await pumpShelf(
      tester,
      size: const Size(1440, 900),
      platform: TargetPlatform.windows,
      onSearch: () {},
    );

    // 未查找时不渲染结果数，也不占用版式空间。
    expect(find.byKey(const ValueKey('shelf-search-count')), findsNothing);
    expect(find.textContaining(RegExp(r'^\d+ 本书$')), findsNothing);
    final baseline = tester.getRect(find.byKey(ValueKey(first.id)));

    await _tap(tester, find.byTooltip('书架内查找'));
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), '叶舟');
    await tester.pumpAndSettle();
    expect(find.text('1 本书'), findsOneWidget);
    expect(
      find.semantics.byPredicate(
        (node) => node.flagsCollection.isLiveRegion && node.label == '1 本书',
      ),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextField), '零匹配');
    await tester.pumpAndSettle();
    expect(find.text('0 本书'), findsOneWidget);
    expect(find.text('当前筛选没有书籍'), findsOneWidget);
    expect(
      find.semantics.byPredicate(
        (node) => node.flagsCollection.isLiveRegion && node.label == '0 本书',
      ),
      findsNothing,
    );
    expect(
      find.semantics.byPredicate((node) => node.flagsCollection.isLiveRegion),
      findsOneWidget,
    );
    expect(find.semantics.byLabel('当前筛选没有书籍\n换个筛选，或回到全部书籍。'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.byKey(const ValueKey('shelf-search-count')), findsNothing);
    expect(tester.getRect(find.byKey(ValueKey(first.id))), baseline);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('隐藏时书架不抢键盘焦点和 Ctrl+K，恢复显示后快捷键可用', (tester) async {
    await controller.addBook(_book(_firstSource, '看潮', '江白'));
    final active = ValueNotifier<bool>(true);
    addTearDown(active.dispose);
    final actions = <String>[];
    await pumpShelf(
      tester,
      size: const Size(1440, 900),
      platform: TargetPlatform.windows,
      onSearch: () => actions.add('search'),
      activeListenable: active,
    );

    await focusInsideShelf(tester);
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<ShelfPage>(),
      isNotNull,
    );

    active.value = false;
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<ShelfPage>(),
      isNull,
    );
    await pressShortcut(tester, LogicalKeyboardKey.controlLeft);
    expect(actions, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<ShelfPage>(),
      isNull,
    );

    active.value = true;
    await tester.pumpAndSettle();
    await focusInsideShelf(tester);
    await pressShortcut(tester, LogicalKeyboardKey.controlLeft);
    expect(actions, ['search']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('书架书源读取失败向注入的统一 logger 投影 SOURCE_FAILED', (tester) async {
    final logger = _RecordingLogger();
    final services = createDefaultAppServices(
      config: AppServicesConfig(logger: logger),
      repository: _ReadFailingRepository(),
    );
    addTearDown(services.close);
    final failingController = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(failingController.dispose);
    await failingController.load();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: ShelfPage(
          controller: failingController,
          importService: SourceImportService(services),
          onOpenBook: (book, {restart = false}) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    final failures = logger.events
        .where((e) => e.code == LogCode.sourceFailed)
        .toList();
    expect(failures, hasLength(1));
    expect(failures.single.module, LogModule.source);
    expect(failures.single.level, LogLevel.error);
    expect(failures.single.errorCategory, LogErrorCategory.unknown);
    expect(tester.takeException(), isNull);
  });
}
