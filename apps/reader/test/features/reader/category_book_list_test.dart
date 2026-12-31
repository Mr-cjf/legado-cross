import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/parser/parser_exception.dart';
import 'package:legado_cross/features/reader/presentation/book_cover.dart';
import 'package:legado_cross/features/reader/presentation/book_result_row.dart';
import 'package:legado_cross/features/reader/presentation/category_book_list.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/region_status.dart';
import 'package:material_ui/material_ui.dart';

SearchBook _book(int id, {String coverUrl = ''}) => SearchBook(
  name: '书目 $id',
  author: id.isEven ? '' : '作者 $id',
  bookUrl: 'https://shelf.test/book/$id',
  coverUrl: coverUrl,
  origin: 'https://shelf.test',
);

List<SearchBook> _books(int first, int last) => [
  for (var id = first; id <= last; id++) _book(id),
];

Future<void> _pumpList(
  WidgetTester tester,
  CategoryBookList list, {
  Size size = const Size(390, 1400),
  bool reduceMotion = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
      home: Scaffold(body: list),
    ),
  );
}

Finder _action(String label) => find.byWidgetPredicate(
  (widget) => widget is ModuAction && widget.label == label,
);

Iterable<int?> _ranks(WidgetTester tester) => tester
    .widgetList<BookResultRow>(find.byType(BookResultRow))
    .map((row) => row.rank);

List<String> _names(WidgetTester tester) => tester
    .widgetList<BookResultRow>(find.byType(BookResultRow))
    .map((row) => row.book.name)
    .toList();

/// 从列表顶部下拉触发 [RefreshIndicator]：先滚动物理回弹，再由指示器收尾。
Future<void> _pullToRefresh(WidgetTester tester) async {
  await tester.fling(find.byType(CustomScrollView), const Offset(0, 500), 1000);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('每批展示三本，保留排名与来源，键盘可追加到末批', (tester) async {
    final requested = <int>[];
    final books = _books(1, 5);
    await _pumpList(
      tester,
      CategoryBookList(
        sourceName: '小书屋',
        ranked: true,
        loadPage: (page) async {
          requested.add(page);
          return books;
        },
        onOpenBook: (_) {},
        isInShelf: (book) => identical(book, books.first),
      ),
    );
    await tester.pumpAndSettle();
    expect(_ranks(tester), [1, 2, 3]);
    expect(find.text('已显示 3 / 5 本'), findsOneWidget);
    expect(find.text('小书屋'), findsNWidgets(3));
    expect(
      find.descendant(
        of: find.byType(BookResultRow),
        matching: find.text('已在书架'),
      ),
      findsOneWidget,
    );
    final rows = tester.widgetList<BookResultRow>(find.byType(BookResultRow));
    expect(
      rows.every(
        (row) =>
            row.sourceCount == 1 && row.layout == BookResultLayout.discovery,
      ),
      isTrue,
    );

    final more = _action('加载更多');
    final hotZone = tester.getSize(more);
    expect(hotZone.width, greaterThanOrEqualTo(44));
    expect(hotZone.height, greaterThanOrEqualTo(44));
    tester.widget<ModuAction>(more).focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(_ranks(tester), [1, 2, 3, 4, 5]);
    expect(
      tester.widget<Text>(find.text('04')).style!.color,
      ModuPalette.light.accent,
    );
    expect(find.text('已显示全部 5 本'), findsOneWidget);
    expect(more, findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, '书单进度');
    expect(requested, [1]);
  });

  testWidgets('在架筛选保留榜单名次，空筛选可清除并继续追加', (tester) async {
    final semantics = tester.ensureSemantics();
    final requested = <int>[];
    await _pumpList(
      tester,
      CategoryBookList(
        sourceName: '小书屋',
        ranked: true,
        hasPageTemplate: true,
        onOpenBook: (_) {},
        isInShelf: (book) => book.name != '书目 4',
        loadPage: (page) async {
          requested.add(page);
          return switch (page) {
            1 => _books(1, 3),
            2 => _books(4, 5),
            _ => [],
          };
        },
      ),
    );
    await tester.pumpAndSettle();

    final notInShelf = _action('未加入书架');
    expect(tester.getSize(notInShelf).height, greaterThanOrEqualTo(44));
    await tester.tap(notInShelf);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(notInShelf).flagsCollection.isSelected,
      Tristate.isTrue,
    );
    expect(find.text('当前筛选没有匹配的书。'), findsOneWidget);
    expect(find.byType(BookResultRow), findsNothing);

    await tester.tap(_action('清除书单筛选'));
    await tester.pumpAndSettle();
    expect(_ranks(tester), [1, 2, 3]);
    expect(
      tester.widget<ModuAction>(_action('全部书籍')).focusNode!.hasPrimaryFocus,
      isTrue,
    );

    await tester.tap(notInShelf);
    await tester.pumpAndSettle();
    await tester.tap(_action('加载更多'));
    await tester.pumpAndSettle();
    expect(_ranks(tester), [4]);
    expect(find.text('已显示 1 本'), findsOneWidget);
    expect(requested, [1, 2]);

    await tester.tap(_action('已在书架'));
    await tester.pumpAndSettle();
    expect(_ranks(tester), [1, 2, 3]);
    await tester.tap(_action('加载更多'));
    await tester.pumpAndSettle();
    expect(_ranks(tester), [1, 2, 3, 5]);
    expect(requested, [1, 2]);
    semantics.dispose();
  });

  testWidgets('尾部 160 像素内触发追加，同一页仅请求一次并保留滚动位置', (tester) async {
    final requested = <int>[];
    final next = Completer<List<SearchBook>>();
    await _pumpList(
      tester,
      CategoryBookList(
        sourceName: '小书屋',
        hasPageTemplate: true,
        onOpenBook: (_) {},
        loadPage: (page) async {
          requested.add(page);
          return page == 1 ? _books(1, 3) : await next.future;
        },
      ),
      size: const Size(390, 320),
      reduceMotion: true,
    );
    await tester.pumpAndSettle();
    final position = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!
        .position;
    final end = position.maxScrollExtent;
    expect(end, greaterThan(160));
    position.jumpTo(end - 161);
    await tester.pump();
    expect(requested, [1]);
    position.jumpTo(end - 159);
    position.jumpTo(end - 158);
    await tester.pump();
    expect(requested, [1, 2]);

    final offset = position.pixels;
    next.complete(_books(4, 6));
    await tester.pumpAndSettle();
    expect(position.pixels, offset);
    expect(requested, [1, 2]);
  });

  testWidgets('追加错误保留旧结果，原页重试后去重并播报末批', (tester) async {
    final semantics = tester.ensureSemantics();
    final requested = <int>[];
    final pending = Completer<List<SearchBook>>();
    final initial = _books(1, 3);
    var tryPageTwo = 0;
    await _pumpList(
      tester,
      CategoryBookList(
        sourceName: '小书屋',
        ranked: true,
        hasPageTemplate: true,
        loadPage: (page) async {
          requested.add(page);
          if (page == 1) return initial;
          if (page == 3) return [];
          if (++tryPageTwo == 1) return pending.future;
          return [initial.last, _book(4)];
        },
        onOpenBook: (_) {},
      ),
      reduceMotion: true,
    );
    await tester.pumpAndSettle();
    await tester.tap(_action('加载更多'));
    await tester.pump();
    expect(_ranks(tester), [1, 2, 3]);
    expect(
      tester.widget<SliverOpacity>(find.byType(SliverOpacity)).opacity,
      .65,
    );
    expect(find.semantics.byLabel('正在加载更多书籍…'), findsOne);
    expect(
      find.descendant(
        of: find.byType(RegionStatus),
        matching: find.byType(RotationTransition),
      ),
      findsNothing,
    );

    pending.completeError(StateError('fetch failed'));
    await tester.pumpAndSettle();
    expect(find.semantics.byLabel(RegExp(r'^加载失败(?:\n|$)')), findsOne);
    expect(find.text('已保留本次加载的 3 本书。'), findsOneWidget);
    expect(_ranks(tester), [1, 2, 3]);
    await tester.tap(_action('重试'));
    await tester.pumpAndSettle();
    expect(_ranks(tester), [1, 2, 3, 4]);

    await tester.tap(_action('加载更多'));
    await tester.pumpAndSettle();
    expect(requested, [1, 2, 2, 3]);
    expect(find.semantics.byLabel('已显示全部 4 本'), findsOne);
    expect(_action('加载更多'), findsNothing);
    semantics.dispose();
  });

  testWidgets('列表解析无匹配显示空态，字段解析失败走重试', (tester) async {
    var calls = 0;
    var back = 0;
    await _pumpList(
      tester,
      CategoryBookList(
        sourceName: '小书屋',
        onOpenBook: (_) {},
        onBack: () => back++,
        loadPage: (_) async {
          final field = ++calls == 1
              ? 'ruleExplore.name'
              : 'ruleExplore.bookList';
          throw ParserException(
            kind: ParserErrorKind.emptyResult,
            phase: 'explore',
            field: field,
            message: '无匹配',
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('加载失败'), findsOneWidget);
    await tester.tap(_action('重试'));
    await tester.pumpAndSettle();
    expect(find.text('这一格，暂时留白'), findsOneWidget);
    expect(find.byType(BookResultRow), findsNothing);
    await tester.tap(_action('返回书源目录'));
    expect(back, 1);
    expect(calls, 2);
  });

  testWidgets('图库翻页保持连续排名，探测到末页后可回到前页再向前', (tester) async {
    final requested = <int>[];
    await _pumpList(
      tester,
      CategoryBookList(
        sourceName: '图库',
        hasPageTemplate: true,
        usePager: true,
        ranked: true,
        pageUrl: (page) => 'https://shelf.test/list/$page',
        loadPage: (page) async {
          requested.add(page);
          return switch (page) {
            1 => _books(1, 2),
            2 => _books(3, 3),
            _ => [],
          };
        },
        onOpenBook: (_) {},
      ),
    );
    await tester.pumpAndSettle();
    expect(_action('上一页'), findsNothing);
    expect(find.text('上一页'), findsOneWidget);
    expect(_ranks(tester), [1, 2]);
    await tester.tap(_action('下一页'));
    await tester.pumpAndSettle();
    expect(_ranks(tester), [3]);
    expect(find.text('当前地址 · https://shelf.test/list/2'), findsOneWidget);
    await tester.tap(_action('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('1 本 · 图库 · 第 2 / 2 页'), findsOneWidget);
    expect(_action('下一页'), findsNothing);

    await tester.tap(_action('上一页'));
    await tester.pumpAndSettle();
    expect(_ranks(tester), [1, 2]);
    await tester.tap(_action('下一页'));
    await tester.pumpAndSettle();
    expect(_ranks(tester), [3]);
    expect(requested, [1, 2, 3, 1, 2]);
  });

  testWidgets('封面在各断点回退至统一占位，条目和链接都传递原始书目', (tester) async {
    final semantics = tester.ensureSemantics();
    final book = _book(2, coverUrl: 'unsupported://covers/2');
    final opened = <SearchBook>[];
    await _pumpList(
      tester,
      CategoryBookList(
        sourceName: '小书屋',
        loadPage: (_) async => [book],
        onOpenBook: opened.add,
      ),
      size: const Size(390, 850),
    );
    await tester.pumpAndSettle();

    for (final (width, coverWidth) in [
      (390.0, 70.0),
      (760.0, 84.0),
      (761.0, 69.0),
      (990.0, 69.0),
      (991.0, 991 * .21),
    ]) {
      tester.view.physicalSize = Size(width, 850);
      await tester.pumpAndSettle();
      final cover = find.byType(BookCover);
      expect(tester.getSize(cover).width, closeTo(coverWidth, .001));
      expect(tester.widget<BookCover>(cover).title, book.name);
    }

    expect(find.text('简介：暂无简介'), findsOneWidget);
    expect(find.textContaining('作者：'), findsNothing);
    expect(find.text('小书屋'), findsOneWidget);
    expect(find.semantics.byLabel(RegExp('书目 2.*小书屋')), findsOne);
    final details = '详情链接 · ${book.bookUrl}';
    expect(find.semantics.byLabel(details), findsOne);
    expect(
      find.semantics.byPredicate((node) => node.flagsCollection.isLink),
      findsOne,
    );
    final row = find.byWidgetPredicate(
      (widget) => widget is ModuAction && widget.label.startsWith('书目 2，'),
    );
    for (final control in [row, _action(details)]) {
      final size = tester.getSize(control);
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, greaterThanOrEqualTo(44));
      await tester.tap(control);
    }
    expect(opened, [book, book]);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('下拉刷新重载第 1 页，丢弃已追加的书与旧分页状态', (tester) async {
    final requested = <int>[];
    var epoch = 0;
    await _pumpList(
      tester,
      CategoryBookList(
        sourceName: '小书屋',
        ranked: true,
        hasPageTemplate: true,
        onOpenBook: (_) {},
        loadPage: (page) async {
          requested.add(page);
          if (page != 1) return _books(4, 5);
          return epoch == 0 ? _books(1, 3) : _books(7, 9);
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(_names(tester), ['书目 1', '书目 2', '书目 3']);

    await tester.tap(_action('加载更多'));
    await tester.pumpAndSettle();
    expect(_names(tester), ['书目 1', '书目 2', '书目 3', '书目 4', '书目 5']);
    expect(requested, [1, 2]);

    epoch = 1;
    await _pullToRefresh(tester);
    expect(requested, [1, 2, 1]);
    expect(_names(tester), ['书目 7', '书目 8', '书目 9']);
    expect(find.text('已显示 3 本'), findsOneWidget);
    expect(_ranks(tester), [1, 2, 3]);

    // 分页已归零：再追加仍从第 2 页开始，接在刷新后的结果后面。
    await tester.tap(_action('加载更多'));
    await tester.pumpAndSettle();
    expect(requested, [1, 2, 1, 2]);
    expect(_names(tester), ['书目 7', '书目 8', '书目 9', '书目 4', '书目 5']);
    expect(_ranks(tester), [1, 2, 3, 4, 5]);
  });

  testWidgets('刷新进行中时再次下拉被忽略，不并发请求', (tester) async {
    final requested = <int>[];
    final pending = Completer<List<SearchBook>>();
    var pageOneCalls = 0;
    await _pumpList(
      tester,
      CategoryBookList(
        sourceName: '小书屋',
        hasPageTemplate: true,
        onOpenBook: (_) {},
        loadPage: (page) async {
          requested.add(page);
          if (page != 1) return _books(4, 5);
          if (++pageOneCalls == 1) return _books(1, 3);
          return pending.future;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(_names(tester), ['书目 1', '书目 2', '书目 3']);

    await _pullToRefresh(tester);
    expect(requested, [1, 1]);
    expect(find.byType(BookResultRow), findsNothing);

    await _pullToRefresh(tester);
    expect(requested, [1, 1]);

    pending.complete(_books(7, 9));
    await tester.pumpAndSettle();
    expect(_names(tester), ['书目 7', '书目 8', '书目 9']);
    expect(requested, [1, 1]);
  });

  testWidgets('加载更多进行中时下拉刷新被忽略，不打断追加', (tester) async {
    final requested = <int>[];
    final pageTwo = Completer<List<SearchBook>>();
    await _pumpList(
      tester,
      CategoryBookList(
        sourceName: '小书屋',
        hasPageTemplate: true,
        onOpenBook: (_) {},
        loadPage: (page) async {
          requested.add(page);
          return page == 1 ? _books(1, 3) : pageTwo.future;
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_action('加载更多'));
    await tester.pump();
    expect(requested, [1, 2]);

    await _pullToRefresh(tester);
    expect(requested, [1, 2]);
    expect(_names(tester), ['书目 1', '书目 2', '书目 3']);

    pageTwo.complete(_books(4, 5));
    await tester.pumpAndSettle();
    expect(requested, [1, 2]);
    expect(_names(tester), ['书目 1', '书目 2', '书目 3', '书目 4', '书目 5']);
  });

  testWidgets('下拉刷新清除失败态并重新加载第 1 页', (tester) async {
    final requested = <int>[];
    await _pumpList(
      tester,
      CategoryBookList(
        sourceName: '小书屋',
        hasPageTemplate: true,
        onOpenBook: (_) {},
        loadPage: (page) async {
          requested.add(page);
          if (requested.length == 1) throw StateError('fetch failed');
          return _books(1, 3);
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.byType(BookResultRow), findsNothing);

    await _pullToRefresh(tester);
    await tester.pumpAndSettle();
    expect(find.text('加载失败'), findsNothing);
    expect(_names(tester), ['书目 1', '书目 2', '书目 3']);
    expect(requested, [1, 1]);
  });
}
