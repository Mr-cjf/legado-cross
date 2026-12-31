import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/search_history_store.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/book_search_page.dart';
import 'package:legado_cross/features/reader/presentation/book_search_suggestions.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

final _field = find.byType(TextField);
final _panel = find.byType(SearchSuggestionPanel);
final _scope = find.byKey(const ValueKey('book-search-scope'));

BookshelfBook _book(String title, String author) =>
    BookshelfBook(id: 'suggest-$title', title: title, author: author);

/// 会话记录：页面实例、书库控制器与写入内存的最近搜索存储。
typedef _Harness = ({
  ReaderController controller,
  InMemoryReaderStorage storage,
  SearchHistoryStore history,
});

Future<_Harness> _pumpPage(
  WidgetTester tester, {
  List<BookshelfBook> books = const [],
  List<String> history = const [],
  bool reduceMotion = false,
  Size size = const Size(390, 844),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final service = SourceImportService(
    createDefaultAppServices(initialSources: const []),
  );
  final controller = ReaderController(
    storage: InMemoryReaderStorage(),
    services: service.services,
  );
  addTearDown(controller.dispose);
  await controller.load();
  for (final book in books) {
    await controller.addBook(book);
  }
  final storage = InMemoryReaderStorage();
  final store = SearchHistoryStore(storage);
  if (history.isNotEmpty) await store.save(history);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
      home: BookSearchPage(
        controller: controller,
        importService: service,
        onOpenDetail: (_) {},
        searchHistory: store,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (controller: controller, storage: storage, history: store);
}

/// 输入 [query]，等过 200ms 防抖与 150ms 出现动画。
Future<void> _openAfterTyping(WidgetTester tester, String query) async {
  await tester.enterText(_field, query);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 160));
}

/// 面板祖先链上的最小不透明度：未出现动画时返回 1。
double _minOpacity(WidgetTester tester) {
  final values = tester
      .widgetList<Opacity>(
        find.ancestor(of: _panel, matching: find.byType(Opacity)),
      )
      .map((widget) => widget.opacity);
  return values.isEmpty ? 1 : values.reduce((a, b) => a < b ? a : b);
}

List<String> _labels(List<SearchSuggestion> items) => [
  for (final item in items) item.label,
];

void main() {
  group('buildSearchSuggestions', () {
    const books = [
      BookshelfBook(id: '1', title: '山海经', author: '许由'),
      BookshelfBook(id: '2', title: '山居笔记', author: '林舟'),
      BookshelfBook(id: '3', title: '雪拥蓝关', author: '山海'),
    ];

    test('空词只返回最近搜索，没有历史返回空列表', () {
      final recent = buildSearchSuggestions(
        query: '',
        books: books,
        history: const ['雾港', '山'],
      );
      expect(_labels(recent), ['雾港', '山']);
      expect(
        recent.map((item) => item.kind),
        everyElement(SearchSuggestionKind.history),
      );
      expect(
        buildSearchSuggestions(query: '  ', books: books, history: const []),
        isEmpty,
      );
    });

    test('书名前缀至多两条，再排作者、历史与其余书名，同文案去重', () {
      final items = buildSearchSuggestions(
        query: '山',
        books: books,
        history: const ['山海经', '山行'],
      );
      expect(_labels(items), ['山海经', '山居笔记', '山海', '山行']);
      expect(items.map((item) => item.kind), [
        SearchSuggestionKind.book,
        SearchSuggestionKind.book,
        SearchSuggestionKind.author,
        SearchSuggestionKind.history,
      ]);
    });

    test('只取包含关键词的建议，limit 截断，作者与书名可同文案去重', () {
      final items = buildSearchSuggestions(
        query: '林舟',
        books: books,
        history: const ['林舟'],
        limit: 1,
      );
      expect(_labels(items), ['林舟']);
      expect(items.single.kind, SearchSuggestionKind.author);
      expect(
        buildSearchSuggestions(
          query: '白鲸',
          books: books,
          history: const ['雾港'],
        ),
        isEmpty,
      );
    });

    test('匹配片段只标首次出现', () {
      final style = const TextStyle(color: Color(0xFF804B23));
      final spans = highlightSuggestion('山外山', '山', style);
      expect(spans.map((span) => (span as TextSpan).text), ['山', '外山']);
      expect((spans.first as TextSpan).style, style);
      expect(
        highlightSuggestion('雾港', '山', style).single,
        isA<TextSpan>().having((span) => span.text, 'text', '雾港'),
      );
    });
  });

  group('SearchHistoryStore', () {
    test('按提交顺序记录：新词置顶、去重、上限截断', () async {
      final storage = InMemoryReaderStorage();
      final store = SearchHistoryStore(storage, maxEntries: 3);
      expect(await store.load(), isEmpty);
      await store.save(recordSearchTerm(const [], '雾港'));
      var entries = await store.load();
      expect(entries, ['雾港']);
      entries = recordSearchTerm(entries, '山');
      entries = recordSearchTerm(entries, '雾港');
      expect(entries, ['雾港', '山']);
      entries = recordSearchTerm(entries, '书');
      entries = recordSearchTerm(entries, '夜', maxEntries: 3);
      expect(entries, ['夜', '书', '雾港']);
      await store.save(entries);
      expect(await store.load(), ['夜', '书', '雾港']);
      expect(storage.snapshot[SearchHistoryStore.storageKey], isNotEmpty);
      expect(recordSearchTerm(const ['雾港'], '  '), ['雾港']);
      expect(recordSearchTerm(const ['雾港'], '山'), ['山', '雾港']);
      expect(sameSearchTerms(const ['a', 'b'], const ['a', 'b']), isTrue);
      expect(sameSearchTerms(const ['a'], const ['b']), isFalse);
      expect(sameSearchTerms(const ['a'], const ['a', 'b']), isFalse);
      await store.clear();
      expect(await store.load(), isEmpty);
    });

    test('内容损坏、非字符串与重复项按空或去重处理', () async {
      final storage = InMemoryReaderStorage();
      final store = SearchHistoryStore(storage);
      await storage.writeString(SearchHistoryStore.storageKey, 'not json');
      expect(await store.load(), isEmpty);
      await storage.writeString(SearchHistoryStore.storageKey, '{"a":1}');
      expect(await store.load(), isEmpty);
      await storage.writeString(
        SearchHistoryStore.storageKey,
        '[" 雾港 ", 3, "", "雾港", "山"]',
      );
      expect(await store.load(), ['雾港', '山']);
    });
  });

  group('框下联想', () {
    testWidgets('空框聚焦无历史不展开', (tester) async {
      await _pumpPage(tester);
      await tester.tap(_field);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(_panel, findsNothing);
      expect(find.byType(SearchSuggestionRow), findsNothing);
    });

    testWidgets('空框聚焦有历史时只列最近搜索', (tester) async {
      await _pumpPage(tester, history: const ['雾港', '山']);
      await tester.tap(_field);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(_panel, findsOneWidget);
      expect(find.text('雾港'), findsOneWidget);
      expect(find.text('山'), findsOneWidget);
      expect(find.text('最近搜索'), findsNWidgets(2));
    });

    testWidgets('输入停 200ms 才出建议，加载态可区分', (tester) async {
      await _pumpPage(
        tester,
        books: [_book('山居笔记', '林舟'), _book('山海经', '许由')],
        history: const ['山行'],
      );
      await tester.enterText(_field, '山');
      await tester.pump();
      expect(_panel, findsOneWidget);
      expect(find.text('正在查找建议…'), findsOneWidget);
      expect(find.text('山行'), findsNothing);
      expect(find.byType(SearchSuggestionRow), findsNothing);

      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(find.text('正在查找建议…'), findsNothing);
      expect(find.byType(SearchSuggestionRow), findsNWidgets(3));
      expect(find.text('山居笔记'), findsOneWidget);
      expect(find.text('山海经'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 160));
    });

    testWidgets('面板以输入框为锚点：左右齐边、下方 6px、上限 220', (tester) async {
      await _pumpPage(
        tester,
        history: const ['一', '二', '三', '四', '五', '六', '七', '八'],
      );
      await tester.tap(_field);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      final fieldRect = tester.getRect(_field);
      final panelRect = tester.getRect(_panel);
      expect(panelRect.left, moreOrLessEquals(fieldRect.left, epsilon: 1));
      expect(panelRect.width, moreOrLessEquals(fieldRect.width, epsilon: 1));
      expect(
        panelRect.top,
        moreOrLessEquals(fieldRect.bottom + 6, epsilon: 1),
      );
      expect(panelRect.height, moreOrLessEquals(220, epsilon: 1));
      expect(find.byType(SearchSuggestionRow), findsWidgets);
    });

    testWidgets('方向键从首末项开始并停到边界，Enter 选中活动项提交', (tester) async {
      final harness = await _pumpPage(
        tester,
        books: [_book('山居笔记', '林舟'), _book('山海经', '许由')],
        history: const ['山行'],
      );
      await _openAfterTyping(tester, '山');
      expect(_panel, findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(
        tester.widget<SearchSuggestionRow>(
          find.byType(SearchSuggestionRow).last,
        ).active,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(
        tester.widget<SearchSuggestionRow>(
          find.byType(SearchSuggestionRow).last,
        ).active,
        isTrue,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(_field).controller!.text, '山行');
      expect(_panel, findsNothing);
      expect(await harness.history.load(), ['山行']);
    });

    testWidgets('点击建议回填、提交并记入最近搜索', (tester) async {
      final harness = await _pumpPage(
        tester,
        books: [_book('山居笔记', '林舟')],
      );
      await _openAfterTyping(tester, '山居');
      await tester.tap(find.text('山居笔记'));
      await tester.pumpAndSettle();
      expect(_panel, findsNothing);
      expect(tester.widget<TextField>(_field).controller!.text, '山居笔记');
      expect(await harness.history.load(), ['山居笔记']);
    });

    testWidgets('无活动项时方向键不改词，空态回车提交原词', (tester) async {
      await _pumpPage(tester);
      await _openAfterTyping(tester, '白鲸');
      expect(find.text('没有匹配的建议，仍可直接搜书'), findsOneWidget);
      expect(find.byType(SearchSuggestionRow), findsNothing);
      expect(_panel, findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(tester.widget<TextField>(_field).controller!.text, '白鲸');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(_panel, findsNothing);
      expect(find.text('还没有参与搜书的源'), findsOneWidget);
    });

    testWidgets('Esc 收起保留输入，点击外部也收起', (tester) async {
      await _pumpPage(tester, history: const ['雾港']);
      await tester.tap(_field);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(_panel, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(_panel, findsNothing);
      expect(tester.widget<TextField>(_field).controller!.text, isEmpty);

      await tester.tap(_field);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(_panel, findsOneWidget);
      await tester.tapAt(const Offset(380, 420));
      await tester.pump();
      expect(_panel, findsNothing);
    });

    testWidgets('减少动效取消旋转与出现动画，文字仍可读', (tester) async {
      await _pumpPage(tester, history: const ['雾港'], reduceMotion: true);
      await tester.tap(_field);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(_minOpacity(tester), 1);
      expect(find.text('雾港'), findsOneWidget);
      expect(find.byType(SearchSuggestionRow), findsOneWidget);

      await tester.enterText(_field, '雾');
      await tester.pump();
      expect(find.text('正在查找建议…'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(find.byType(SearchSuggestionRow), findsOneWidget);
      expect(_minOpacity(tester), 1);
    });

    testWidgets('普通动效：出现时淡入 150ms', (tester) async {
      await _pumpPage(tester, history: const ['雾港']);
      await tester.tap(_field);
      await tester.pump();
      expect(_panel, findsOneWidget);
      expect(_minOpacity(tester), lessThan(1));
      await tester.pump(const Duration(milliseconds: 160));
      expect(_minOpacity(tester), 1);
    });

    testWidgets('窄屏展开时隐藏范围控件，收起后恢复', (tester) async {
      await _pumpPage(tester, history: const ['雾港']);
      expect(_scope, findsOneWidget);
      await tester.tap(_field);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(_panel, findsOneWidget);
      expect(_scope, findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(_panel, findsNothing);
      expect(_scope, findsOneWidget);
    });

    testWidgets('宽屏点搜索范围先收起建议', (tester) async {
      await _pumpPage(
        tester,
        history: const ['雾港'],
        size: const Size(900, 800),
      );
      await tester.tap(_field);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(_panel, findsOneWidget);
      await tester.tap(_scope);
      await tester.pumpAndSettle();
      expect(_panel, findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    });

    testWidgets('读屏：实时播报加载、条数与空态，行带序号与总数', (tester) async {
      final handle = tester.ensureSemantics();
      // 只取联想面板的实时播报：页面状态区另有自己的 liveRegion。
      List<String> suggestionLive() => [
        for (final node
            in find.semantics
                .byPredicate(
                  (node) =>
                      node.flagsCollection.isLiveRegion &&
                      (node.label.contains('查找') || node.label.contains('建议')),
                )
                .evaluate())
          node.label,
      ];
      List<String> panelLabels() => [
        for (final node
            in find.semantics
                .byPredicate(
                  (node) => node.identifier == kSearchSuggestionListId,
                )
                .evaluate())
          node.label,
      ];
      await _pumpPage(tester, history: const ['雾港']);

      await tester.enterText(_field, '雾');
      await tester.pump();
      // 出现动画进行中也保留语义，加载态立即可播报。
      await tester.pump(const Duration(milliseconds: 160));
      expect(panelLabels(), ['正在查找建议…']);
      expect(suggestionLive(), ['正在查找建议…']);

      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(panelLabels(), ['搜索建议共 1 条，可用上下键选择']);
      expect(suggestionLive(), ['搜索建议共 1 条，可用上下键选择']);
      expect(
        find.bySemanticsLabel('雾港，最近搜索，第 1 项，共 1 项'),
        findsOneWidget,
      );

      await tester.enterText(_field, '白鲸');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      // 空态文字只由实时播报读一次，不再作为文本节点重复朗读。
      expect(panelLabels(), ['没有匹配的建议，仍可直接搜书']);
      expect(find.text('没有匹配的建议，仍可直接搜书'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('组合输入期间暂停联想，组合结束重新计时', (tester) async {
      // 不用历史，保证空框聚焦本身不展开面板。
      await _pumpPage(tester, books: [_book('雾港来信', '林舟')]);
      await tester.showKeyboard(_field);
      await tester.pump();
      expect(_panel, findsNothing);
      // 输入法组合中：有文本但处于 composing，不展开、不计时。
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'wu',
          composing: TextRange(start: 0, end: 2),
          selection: TextSelection.collapsed(offset: 2),
        ),
      );
      await tester.pump();
      expect(_panel, findsNothing);
      await tester.pump(const Duration(milliseconds: 250));
      expect(_panel, findsNothing);

      // 组合结束：重新计时后按完整文本给出建议。
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '雾',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
      await tester.pump();
      expect(_panel, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(find.byType(SearchSuggestionRow), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 160));
    });
  });
}
