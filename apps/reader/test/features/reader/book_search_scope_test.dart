import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/impl/in_memory_book_source_repository.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/rules.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/book_cover.dart';
import 'package:legado_cross/features/reader/presentation/book_result_row.dart';
import 'package:legado_cross/features/reader/presentation/book_search_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

const _first = BookSource(
  bookSourceUrl: 'https://one.example',
  bookSourceName: '松窗书房',
  bookSourceGroup: '古典，推荐',
  searchUrl: '/search?q={{key}}',
  enabledExplore: false,
  ruleSearch: BookListRule(bookList: 'books'),
);
const _second = BookSource(
  bookSourceUrl: 'https://two.example',
  bookSourceName: '白鹭书屋',
  bookSourceGroup: '散文',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);
const _disabled = BookSource(
  bookSourceUrl: 'https://disabled.example',
  bookSourceName: '停用书房',
  enabled: false,
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);
const _externalSearch = BookSource(
  bookSourceUrl: 'https://search-only.invalid',
  bookSourceName: '仅搜索测试源',
  bookSourceGroup: '混合批次',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);

BookSource _copyWithEnabled(BookSource source, bool enabled) =>
    BookSource.fromJson({...source.toJson(), 'enabled': enabled});

BookSource _numberedSource(int index) => BookSource(
  bookSourceUrl: 'https://s$index.example',
  bookSourceName: '源$index',
  searchUrl: '/search?q={{key}}',
  ruleSearch: BookListRule(bookList: 'books'),
);

SearchBook _entry(
  BookSource source, {
  String name = '雾港 来信',
  String author = '林舟',
}) {
  return SearchBook(
    name: name,
    author: author,
    bookUrl:
        '${source.bookSourceUrl}/books/${Uri.encodeComponent(name.trim())}',
    origin: source.bookSourceUrl,
    originName: source.bookSourceName,
  );
}

class _SearchService extends SourceImportService {
  _SearchService(super.services, this.respond);

  final Future<List<SearchBook>> Function(BookSource, String) respond;
  final requests = <(String, String)>[];

  @override
  Future<List<SearchBook>> search(BookSource source, String keyword) {
    requests.add((source.bookSourceUrl, keyword));
    return respond(source, keyword);
  }
}

class _ControlledRepository extends InMemoryBookSourceRepository {
  _ControlledRepository({super.initialSources});

  final pending = <Completer<List<BookSource>>>[];

  @override
  Future<List<BookSource>> getAll() {
    final completer = Completer<List<BookSource>>();
    pending.add(completer);
    return completer.future;
  }
}

final _submit = find.byKey(const ValueKey('book-search-submit'));
final _scope = find.byKey(const ValueKey('book-search-scope'));
final _field = find.byType(TextField);

Finder _title(String text) => find.byElementPredicate(
  (element) =>
      element.widget is Text &&
      (element.widget as Text).data == text &&
      element.findAncestorWidgetOfExactType<BookCover>() == null,
);

Future<void> _keyboardSearch(WidgetTester tester, String query) async {
  await tester.enterText(_field, query);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
}

void main() {
  Future<ReaderController> pumpSearch(
    WidgetTester tester,
    SourceImportService service, {
    FutureOr<void> Function()? onSources,
    String initialQuery = '',
    String? initialSource,
    bool staticExternalSources = false,
    Size size = const Size(390, 844),
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: service.services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: BookSearchPage(
          controller: controller,
          importService: service,
          initialQuery: initialQuery,
          initialSourceUrl: initialSource,
          onOpenDetail: (_) {},
          onOpenSources: onSources,
          staticExternalSources: staticExternalSources,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets('调整范围返回后清除已过期的范围重置提示', (tester) async {
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first, _disabled]),
      (source, _) async => [_entry(source)],
    );
    await pumpSearch(
      tester,
      service,
      initialSource: _disabled.bookSourceUrl,
      onSources: () async {
        await service.services.repository.save(
          _copyWithEnabled(_disabled, true),
        );
      },
    );
    expect(find.text('所选范围已不可用，已切换到全部参与源。'), findsOneWidget);
    expect(find.text('1 个书源参与搜书'), findsOneWidget);

    await tester.tap(find.text('调整范围'));
    await tester.pumpAndSettle();
    expect(find.text('所选范围已不可用，已切换到全部参与源。'), findsNothing);
    expect(find.text('2 个书源参与搜书'), findsOneWidget);
    expect(tester.widget<DropdownButton<String>>(_scope).value, 'all');

    await _keyboardSearch(tester, '雾港');
    await tester.pumpAndSettle();
    expect(service.requests, [
      (_first.bookSourceUrl, '雾港'),
      (_disabled.bookSourceUrl, '雾港'),
    ]);
  });

  testWidgets('调整范围返回时真实失效仍提示，下一轮返回后再清除', (tester) async {
    var adjustments = 0;
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first, _second]),
      (source, _) async => [_entry(source)],
    );
    await pumpSearch(
      tester,
      service,
      initialSource: _first.bookSourceUrl,
      onSources: () async {
        adjustments++;
        if (adjustments == 1) {
          await service.services.repository.save(
            _copyWithEnabled(_first, false),
          );
        }
      },
    );
    expect(find.text('所选范围已不可用，已切换到全部参与源。'), findsNothing);
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:${_first.bookSourceUrl}',
    );

    await tester.tap(find.text('调整范围'));
    await tester.pumpAndSettle();
    expect(find.text('所选范围已不可用，已切换到全部参与源。'), findsOneWidget);
    expect(tester.widget<DropdownButton<String>>(_scope).value, 'all');
    expect(find.text('1 个书源参与搜书'), findsOneWidget);

    await tester.tap(find.text('调整范围'));
    await tester.pumpAndSettle();
    expect(find.text('所选范围已不可用，已切换到全部参与源。'), findsNothing);
    expect(tester.widget<DropdownButton<String>>(_scope).value, 'all');
    expect(find.text('1 个书源参与搜书'), findsOneWidget);
  });

  testWidgets('旧的书源读取晚返回不覆盖新范围与提示', (tester) async {
    final repository = _ControlledRepository(initialSources: [_first, _second]);
    final service = _SearchService(
      createDefaultAppServices(repository: repository),
      (source, _) async => [_entry(source)],
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: service.services,
    );
    addTearDown(controller.dispose);
    await controller.load();

    late StateSetter setHostState;
    var initialSource = _disabled.bookSourceUrl;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return BookSearchPage(
              controller: controller,
              importService: service,
              initialSourceUrl: initialSource,
              onOpenDetail: (_) {},
            );
          },
        ),
      ),
    );
    await tester.pump();
    expect(repository.pending, hasLength(1));

    setHostState(() => initialSource = _first.bookSourceUrl);
    await tester.pump();
    expect(repository.pending, hasLength(2));

    repository.pending[1].complete(const [_first, _second]);
    await tester.pumpAndSettle();
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:${_first.bookSourceUrl}',
    );
    expect(find.text('所选范围已不可用，已切换到全部参与源。'), findsNothing);

    repository.pending[0].complete(const [_second]);
    await tester.pumpAndSettle();
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:${_first.bookSourceUrl}',
    );
    expect(find.text('所选范围已不可用，已切换到全部参与源。'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空输入与超过 60 字的关键词被拦截，60 字可提交', (tester) async {
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first]),
      (source, _) async => [_entry(source)],
    );
    await pumpSearch(tester, service);

    await tester.tap(_submit);
    await tester.pump();
    expect(find.text('请输入书名或作者'), findsOneWidget);
    expect(service.requests, isEmpty);

    await tester.enterText(_field, '   ');
    await tester.pump();
    await tester.tap(_submit);
    await tester.pump();
    expect(find.text('请输入书名或作者'), findsOneWidget);
    expect(service.requests, isEmpty);

    await tester.enterText(_field, '书' * 61);
    await tester.pump();
    await tester.tap(_submit);
    await tester.pump();
    expect(find.text('请输入 60 字以内的关键词'), findsOneWidget);
    expect(service.requests, isEmpty);

    final exact = '书' * 60;
    await tester.enterText(_field, exact);
    await tester.pump();
    await tester.tap(_submit);
    await tester.pumpAndSettle();
    expect(service.requests, [(_first.bookSourceUrl, exact)]);
  });

  test('跨源搜索并发不超过 4 且按书源顺序汇总', () async {
    final sources = [for (var i = 0; i < 6; i++) _numberedSource(i)];
    final gates = <Completer<List<SearchBook>>>[];
    var active = 0;
    var peak = 0;
    final service = _SearchService(
      createDefaultAppServices(initialSources: sources),
      (source, keyword) {
        active++;
        if (active > peak) peak = active;
        final gate = Completer<List<SearchBook>>();
        gates.add(gate);
        return gate.future.whenComplete(() => active--);
      },
    );

    final future = searchBookSources(
      service,
      sources,
      '雾港',
      isCurrent: () => true,
    );
    await Future<void>.delayed(Duration.zero);
    expect(gates, hasLength(4));
    expect(peak, 4);
    expect(service.requests.map((request) => request.$1), [
      for (var i = 0; i < 4; i++) sources[i].bookSourceUrl,
    ]);

    for (var i = 0; i < sources.length; i++) {
      await Future<void>.delayed(Duration.zero);
      expect(gates.length, greaterThan(i));
      gates[i].complete([_entry(sources[i], name: '书 $i')]);
    }
    final outcome = await future;
    expect(peak, 4);
    expect(service.requests, hasLength(6));
    expect(outcome.failedSources, 0);
    expect(outcome.books.map((book) => book.name), [
      for (var i = 0; i < 6; i++) '书 $i',
    ]);
  });

  testWidgets('宽屏结果行按工作区 C 判定规格，主列封顶 760', (tester) async {
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first]),
      (source, _) async => [_entry(source)],
    );
    await pumpSearch(tester, service, initialQuery: '雾港');
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();

    final row = tester.widget<BookResultRow>(find.byType(BookResultRow));
    expect(row.workspaceWidth, 1280);
    expect(tester.getSize(find.byType(BookResultRow)).width, 760);
    expect(tester.widget<Text>(_title('雾港 来信')).style?.fontSize, 19);
    expect(find.textContaining('打开详情即可选择书源'), findsOneWidget);
  });

  testWidgets('混合静态源只查真实源，错误分母按真实源计算', (tester) async {
    var retry = false;
    final service = _SearchService(
      createDefaultAppServices(
        initialSources: [_first, _second, _externalSearch],
        staticExternalSources: true,
      ),
      (source, _) async {
        if (source.bookSourceUrl == _second.bookSourceUrl && !retry) {
          throw const SourceImportException('网络异常');
        }
        return [_entry(source)];
      },
    );
    await pumpSearch(tester, service, initialQuery: '雾港');
    expect(find.textContaining('3 个书源参与搜书'), findsOneWidget);
    expect(find.textContaining('1 个外部源仅静态记录'), findsOneWidget);
    expect(service.requests, [
      (_first.bookSourceUrl, '雾港'),
      (_second.bookSourceUrl, '雾港'),
    ]);
    expect(find.text('1 个书源搜索失败'), findsOneWidget);
    expect(find.byType(BookResultRow), findsOneWidget);
    expect(
      tester
          .widget<DropdownButton<String>>(_scope)
          .items!
          .map((item) => item.value),
      contains('source:${_externalSearch.bookSourceUrl}'),
    );

    retry = true;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(service.requests, [
      (_first.bookSourceUrl, '雾港'),
      (_second.bookSourceUrl, '雾港'),
      (_first.bookSourceUrl, '雾港'),
      (_second.bookSourceUrl, '雾港'),
    ]);
    expect(find.text('1 部作品 · 2 个候选来源'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('仅静态范围不请求真实源，空态提示后可切到全部参与源', (tester) async {
    final external = _externalSearch.copyWith(
      searchUrl: '/search?q={{java.privateSearch()}}',
    );
    final service = _SearchService(
      createDefaultAppServices(initialSources: [external, _first]),
      (source, _) async => [_entry(source)],
    );
    await pumpSearch(
      tester,
      service,
      staticExternalSources: true,
      initialSource: _externalSearch.bookSourceUrl,
      initialQuery: '雾港',
      onSources: () async {},
    );
    expect(service.requests, isEmpty);
    expect(find.textContaining('1 个书源参与搜书'), findsOneWidget);
    expect(find.textContaining('1 个外部源仅静态记录'), findsOneWidget);
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:${_externalSearch.bookSourceUrl}',
    );
    expect(find.text('没有找到匹配的书'), findsOneWidget);
    expect(find.textContaining('外部真实源尚未连接，不会生成模拟搜索结果。'), findsOneWidget);
    expect(find.text('此书源无法搜书'), findsNothing);
    expect(find.textContaining('privateSearch'), findsNothing);
    expect(find.text('0 部作品 · 0 个候选来源'), findsOneWidget);
    expect(find.text('搜索全部参与源'), findsOneWidget);
    expect(find.text('调整范围'), findsOneWidget);
    expect(find.text('管理书源'), findsNothing);

    await tester.tap(find.text('搜索全部参与源'));
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<String>>(_scope).value, 'all');
    expect(service.requests, [(_first.bookSourceUrl, '雾港')]);
    expect(find.textContaining('2 个书源参与搜书'), findsOneWidget);
    expect(find.textContaining('1 个外部源仅静态记录'), findsOneWidget);
    expect(find.byType(BookResultRow), findsOneWidget);
  });

  testWidgets('全部参与源均为静态时同样不请求并给出外部空态', (tester) async {
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_externalSearch]),
      (source, _) async => [_entry(source)],
    );
    await pumpSearch(
      tester,
      service,
      staticExternalSources: true,
      initialQuery: '雾港',
    );
    expect(service.requests, isEmpty);
    expect(find.textContaining('1 个书源参与搜书'), findsOneWidget);
    expect(find.textContaining('1 个外部源仅静态记录'), findsOneWidget);
    expect(find.text('没有找到匹配的书'), findsOneWidget);
    expect(find.textContaining('外部真实源尚未连接，不会生成模拟搜索结果。'), findsOneWidget);
    expect(find.text('搜索全部参与源'), findsNothing);
  });

  testWidgets('点击空态「搜索全部参与源」恢复全部范围、关键词与可见结果', (tester) async {
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first, _second]),
      (source, _) async => source.bookSourceUrl == _second.bookSourceUrl
          ? [_entry(source)]
          : const <SearchBook>[],
    );
    await pumpSearch(
      tester,
      service,
      initialSource: _first.bookSourceUrl,
      initialQuery: '雾港',
    );
    expect(service.requests, [(_first.bookSourceUrl, '雾港')]);
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:${_first.bookSourceUrl}',
    );
    expect(find.text('没有找到匹配的书'), findsOneWidget);
    expect(find.text('搜索全部参与源'), findsOneWidget);
    expect(tester.widget<TextField>(_field).controller!.text, '雾港');

    await tester.tap(find.text('搜索全部参与源'));
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<String>>(_scope).value, 'all');
    expect(tester.widget<TextField>(_field).controller!.text, '雾港');
    expect(service.requests, [
      (_first.bookSourceUrl, '雾港'),
      (_first.bookSourceUrl, '雾港'),
      (_second.bookSourceUrl, '雾港'),
    ]);
    expect(find.text('搜索全部参与源'), findsNothing);
    expect(find.text('没有找到匹配的书'), findsNothing);
    expect(find.byType(BookResultRow), findsOneWidget);
    expect(_title('雾港 来信'), findsOneWidget);
    expect(find.text('1 部作品 · 1 个候选来源'), findsOneWidget);
  });

  testWidgets('静态源开关关闭时按普通源搜索并展示结果', (tester) async {
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first, _externalSearch]),
      (source, _) async => [_entry(source)],
    );
    await pumpSearch(tester, service, initialQuery: '雾港');
    expect(service.requests, [
      (_first.bookSourceUrl, '雾港'),
      (_externalSearch.bookSourceUrl, '雾港'),
    ]);
    expect(find.textContaining('外部源仅静态记录'), findsNothing);
    expect(find.textContaining('外部真实源尚未连接，不会生成模拟搜索结果。'), findsNothing);
    expect(find.text('2 个书源参与搜书'), findsOneWidget);
    expect(find.byType(BookResultRow), findsOneWidget);
    expect(find.text('1 部作品 · 2 个候选来源'), findsOneWidget);
  });

  test('searchBookSources 在静态源旗标启用时跳过静态外部源', () async {
    final service = _SearchService(
      createDefaultAppServices(
        initialSources: [_first, _externalSearch],
        staticExternalSources: true,
      ),
      (source, _) async => [_entry(source)],
    );
    final outcome = await searchBookSources(
      service,
      const [_externalSearch, _first],
      '雾港',
      isCurrent: () => true,
    );
    expect(service.requests, [(_first.bookSourceUrl, '雾港')]);
    expect(outcome.books, hasLength(1));
    expect(outcome.books.single.origin, _first.bookSourceUrl);
    expect(outcome.failedSources, 0);
  });

  testWidgets('键盘切到末页后焦点留在有效分页控件，返回首页后留在下一页', (tester) async {
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first]),
      (source, _) async => [
        for (var i = 1; i <= 4; i++) _entry(source, name: '书 $i'),
      ],
    );
    await pumpSearch(tester, service, initialQuery: '雾港');
    expect(find.text('第 1 / 2 页'), findsOneWidget);

    final next = tester.widget<TextButton>(
      find.ancestor(of: find.text('下一页'), matching: find.byType(TextButton)),
    );
    next.focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 2 页'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, '上一页');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('第 1 / 2 页'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, '下一页');
  });

  testWidgets('正常点按翻页不抢走当前焦点', (tester) async {
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first]),
      (source, _) async => [
        for (var i = 1; i <= 4; i++) _entry(source, name: '书 $i'),
      ],
    );
    await pumpSearch(
      tester,
      service,
      initialQuery: '雾港',
      size: const Size(390, 1200),
    );
    final fieldFocus = tester.widget<TextField>(_field).focusNode!;
    fieldFocus.requestFocus();
    await tester.pump();

    final nextText = find.text('下一页');
    await tester.ensureVisible(nextText);
    await tester.pump();
    await tester.tap(nextText);
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 2 页'), findsOneWidget);
    expect(fieldFocus.hasPrimaryFocus, isTrue);
    expect(FocusManager.instance.primaryFocus?.debugLabel, isNot('搜书结果摘要'));
    expect(FocusManager.instance.primaryFocus?.debugLabel, isNot('上一页'));
  });
}
