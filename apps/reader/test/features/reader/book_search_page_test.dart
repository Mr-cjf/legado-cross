import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/rules.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/core/parser/parser_exception.dart';
import 'package:legado_cross/core/parser/search_merger.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/book_cover.dart';
import 'package:legado_cross/features/reader/presentation/book_result_row.dart';
import 'package:legado_cross/features/reader/presentation/book_search_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/parser/parser_test_support.dart';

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
const _discoverOnly = BookSource(
  bookSourceUrl: 'https://discover.example',
  bookSourceName: '发现书屋',
  exploreUrl: '/explore',
);
const _dynamic = BookSource(
  bookSourceUrl: 'https://dynamic.example',
  bookSourceName: '动态书房',
  searchUrl: '/search?q={{java.privateSearch()}}',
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

final _submit = find.byKey(const ValueKey('book-search-submit'));
final _scope = find.byKey(const ValueKey('book-search-scope'));
final _field = find.byType(TextField);

/// 封面占位 [BookCover] 也会渲染书名，这里只匹配结果行正文里的书名。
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
    ValueChanged<SearchBookGroup>? onDetail,
    FutureOr<void> Function()? onSources,
    String initialQuery = '',
    String? initialSource,
    bool reduceMotion = false,
    BookshelfBook? savedBook,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: service.services,
    );
    addTearDown(controller.dispose);
    await controller.load();
    if (savedBook != null) await controller.addBook(savedBook);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildModuTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: reduceMotion),
          child: child!,
        ),
        home: BookSearchPage(
          controller: controller,
          importService: service,
          initialQuery: initialQuery,
          initialSourceUrl: initialSource,
          onOpenDetail: onDetail ?? (_) {},
          onOpenSources: onSources,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets('跨源同书归并，去掉同源重复，行与链接传同一组候选', (tester) async {
    final semantics = tester.ensureSemantics();
    final first = _entry(_first);
    final second = _entry(_second, name: ' 雾港  来信 ', author: ' 林舟 ');
    final service = _SearchService(
      createDefaultAppServices(
        initialSources: [_first, _second, _disabled, _discoverOnly],
      ),
      (source, _) async => source == _first ? [first, first] : [second],
    );
    final selected = <SearchBookGroup>[];
    await pumpSearch(
      tester,
      service,
      onDetail: selected.add,
      savedBook: BookshelfBook(
        id: BookshelfBook.networkId(second.origin, second.bookUrl),
        title: second.name.trim(),
        author: second.author.trim(),
        origin: BookOrigin.network,
        sourceUrl: second.origin,
        bookUrl: second.bookUrl,
      ),
    );

    expect(tester.getSize(_submit).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(_submit).width, greaterThanOrEqualTo(44));
    await _keyboardSearch(tester, '  雾港  ');
    await tester.pumpAndSettle();
    expect(service.requests, [
      (_first.bookSourceUrl, '雾港'),
      (_second.bookSourceUrl, '雾港'),
    ]);
    expect(find.text('1 部作品 · 2 个候选来源'), findsOneWidget);
    final row = tester.widget<BookResultRow>(find.byType(BookResultRow));
    expect(row.layout, BookResultLayout.search);
    expect(row.sourceCount, 2);
    expect(row.inShelf, isTrue);
    expect(
      find.bySemanticsLabel(RegExp(r'雾港 来信.*2 个来源.*已在书架')),
      findsOneWidget,
    );

    await tester.tap(_title(first.name));
    await tester.pumpAndSettle();
    final link = find.text('详情链接 · ${first.bookUrl}');
    await tester.ensureVisible(link);
    await tester.tap(link);
    expect(selected, hasLength(2));
    expect(selected.first.entries, [first, second]);
    expect(selected.last, same(selected.first));

    await tester.tap(_scope);
    await tester.pumpAndSettle();
    await tester.tap(find.text('分组 · 推荐').last);
    await tester.pumpAndSettle();
    expect(service.requests.last, (_first.bookSourceUrl, '雾港'));
    expect(find.text('1 部作品 · 1 个候选来源'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('单源初始范围、加载去动效、错误重试及零结果保留关键词', (tester) async {
    final pending = Completer<List<SearchBook>>();
    var attempt = 0;
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first, _second]),
      (_, _) {
        if (attempt++ == 0) return pending.future;
        return Future.error(
          const SourceImportException(
            '没有找到相关书籍',
            detail: 'emptyResult · search',
          ),
        );
      },
    );
    await pumpSearch(
      tester,
      service,
      initialSource: _second.bookSourceUrl,
      reduceMotion: true,
    );
    await _keyboardSearch(tester, '不存在');
    expect(find.text('正在搜书…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    pending.completeError(TimeoutException('token=private'));
    await tester.pumpAndSettle();
    expect(find.text('搜书失败'), findsOneWidget);
    expect(find.text('白鹭书屋：搜索超时，请稍后重试。'), findsOneWidget);
    expect(find.textContaining('token=private'), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('没有找到匹配的书'), findsOneWidget);
    expect(find.text('0 部作品 · 0 个候选来源'), findsOneWidget);
    expect(find.text('查看明细'), findsNothing);
    expect(tester.widget<TextField>(_field).controller!.text, '不存在');
    expect(service.requests, List.filled(2, (_second.bookSourceUrl, '不存在')));
    expect(find.text('搜索全部参与源'), findsOneWidget);
  });

  testWidgets('部分书源失败时保留结果，重试复用原查询', (tester) async {
    var retry = false;
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first, _second]),
      (source, _) async {
        if (source == _second && !retry) {
          throw const ParserException(
            kind: ParserErrorKind.http,
            phase: 'search',
            message: 'raw request cookie',
          );
        }
        return [_entry(source)];
      },
    );
    await pumpSearch(tester, service, initialQuery: '雾港');
    expect(find.text('1 个书源搜索失败'), findsOneWidget);
    expect(find.textContaining('白鹭书屋：网络连接异常'), findsOneWidget);
    expect(find.textContaining('raw request cookie'), findsNothing);
    expect(find.byType(BookResultRow), findsOneWidget);

    retry = true;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('1 部作品 · 2 个候选来源'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('全部失败的明细按书源显示安全分类，重试可回到正常空结果', (tester) async {
    var retry = false;
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first, _second]),
      (source, _) async {
        if (retry) return [];
        if (source == _first) {
          throw const ParserException(
            kind: ParserErrorKind.http,
            phase: 'search',
            message: 'password=private',
            url: 'https://secret.example/request',
            statusCode: 403,
          );
        }
        throw ParserException.fromDiagnostic(
          diagnostic: const JsDiagnostic(
            code: RuleDiagnosticCode.capabilityUnsupported,
            message: 'private script body',
            jsStack: ['private stack frame'],
          ),
          phase: 'search',
          rule: 'private rule body',
        );
      },
    );
    await pumpSearch(tester, service, initialQuery: '雾港');
    expect(find.text('搜书失败'), findsOneWidget);
    expect(find.text('没有找到匹配的书'), findsNothing);
    await tester.tap(find.text('查看明细'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(
      tester
          .widgetList<ListTile>(
            find.descendant(of: dialog, matching: find.byType(ListTile)),
          )
          .map(
            (tile) =>
                ((tile.title! as Text).data, (tile.subtitle! as Text).data),
          ),
      [('松窗书房', '服务器返回 HTTP 403。'), ('白鹭书屋', '当前版本不支持该书源的搜索规则。')],
    );
    for (final secret in [
      'private',
      'secret.example',
      'one.example',
      'two.example',
    ]) {
      expect(find.textContaining(secret), findsNothing);
    }
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    retry = true;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('没有找到匹配的书'), findsOneWidget);
    expect(find.text('查看明细'), findsNothing);
    expect(service.requests, [
      (_first.bookSourceUrl, '雾港'),
      (_second.bookSourceUrl, '雾港'),
      (_first.bookSourceUrl, '雾港'),
      (_second.bookSourceUrl, '雾港'),
    ]);
  });

  testWidgets('缺少必填条目的书源显示失败，列表未匹配的书源正常完成', (tester) async {
    final noName = _first.copyWith(
      ruleSearch: const BookListRule(
        bookList: 'matched',
        name: '.private-title@text',
        bookUrl: '.book@href',
      ),
    );
    final noLink = _second.copyWith(
      ruleSearch: const BookListRule(
        bookList: 'matched',
        name: '.title@text',
        bookUrl: '.private-book@href',
      ),
    );
    const noMatch = BookSource(
      bookSourceUrl: 'https://empty.example.test',
      bookSourceName: '空列表书源',
      searchUrl: '/search?q={{key}}',
      ruleSearch: BookListRule(bookList: 'unmatched'),
    );
    final http = FakeSourceHttpClient({
      for (final source in [noName, noLink, noMatch])
        '${source.bookSourceUrl}/search?q=book': '离线响应',
    });
    final service = SourceImportService(
      createDefaultAppServices(
        initialSources: [noName, noLink, noMatch],
        innerHttpClient: http,
        ruleEngine: FakeRuleEngine(
          keyedRules({
            'matched': ['item'],
            '.title@text': '测试书名',
            '.book@href': '/books/1',
          }),
        ),
      ),
    );

    await pumpSearch(tester, service, initialQuery: 'book');

    expect(http.requests, hasLength(3));
    expect(find.text('2 个书源搜索失败'), findsOneWidget);
    expect(find.text('没有找到匹配的书'), findsNothing);
    await tester.tap(find.text('查看明细'));
    await tester.pumpAndSettle();
    final tiles = tester.widgetList<ListTile>(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ListTile),
      ),
    );
    expect(
      tiles.map(
        (tile) => ((tile.title! as Text).data, (tile.subtitle! as Text).data),
      ),
      unorderedEquals([
        (noName.bookSourceName, '搜索结果缺少书名。'),
        (noLink.bookSourceName, '搜索结果缺少书目链接。'),
      ]),
    );
    expect(find.textContaining('private-'), findsNothing);
    expect(find.textContaining('/search?q='), findsNothing);
  });

  testWidgets('旧请求晚返回时不覆盖新查询，分页跨窗口宽度保持', (tester) async {
    final stale = Completer<List<SearchBook>>();
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first]),
      (source, query) => query == '旧查询'
          ? stale.future
          : Future.value([
              for (var i = 1; i <= 4; i++) _entry(source, name: '新书 $i'),
            ]),
    );
    await pumpSearch(tester, service);
    await _keyboardSearch(tester, '旧查询');
    await _keyboardSearch(tester, '新查询');
    await tester.pumpAndSettle();
    expect(find.byType(BookResultRow), findsNWidgets(3));
    stale.complete([_entry(_first, name: '旧书')]);
    await tester.pumpAndSettle();
    expect(find.text('旧书'), findsNothing);

    final next = find.text('下一页');
    await tester.ensureVisible(next);
    await tester.pump();
    await tester.tap(next);
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    expect(_title('新书 4'), findsOneWidget);
    expect(find.text('第 2 / 2 页'), findsOneWidget);
    expect(find.textContaining('打开详情即可选择书源'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(service.requests, [
      (_first.bookSourceUrl, '旧查询'),
      (_first.bookSourceUrl, '新查询'),
    ]);
  });

  testWidgets('初始指定书源已停用时提示范围变更并等待提交', (tester) async {
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first, _disabled]),
      (source, _) async => [_entry(source)],
    );
    await pumpSearch(
      tester,
      service,
      initialSource: _disabled.bookSourceUrl,
      initialQuery: '雾港',
    );

    expect(find.text('所选范围已不可用，已切换到全部参与源。'), findsOneWidget);
    expect(tester.widget<DropdownButton<String>>(_scope).value, 'all');
    expect(service.requests, isEmpty);
    await tester.tap(_submit);
    await tester.pumpAndSettle();
    expect(service.requests, [(_first.bookSourceUrl, '雾港')]);
  });

  testWidgets('不可执行的同址异名书源保留范围且不请求其他书源', (tester) async {
    final dynamicVariant = _dynamic.copyWith(
      bookSourceUrl: _first.bookSourceUrl,
      sourceKey: BookSource.variantKey(
        _first.bookSourceUrl,
        _dynamic.bookSourceName,
      ),
    );
    final service = _SearchService(
      createDefaultAppServices(
        initialSources: [_first, dynamicVariant, _discoverOnly],
      ),
      (source, _) async => [_entry(source)],
    );
    await pumpSearch(
      tester,
      service,
      initialSource: dynamicVariant.sourceKey,
      initialQuery: '雾港',
    );
    expect(
      tester.widget<DropdownButton<String>>(_scope).value,
      'source:${dynamicVariant.sourceKey}',
    );
    expect(find.text('此书源无法搜书'), findsOneWidget);
    expect(find.textContaining('不支持'), findsOneWidget);
    expect(find.textContaining('privateSearch'), findsNothing);
    expect(service.requests, isEmpty);

    await tester.tap(find.text('搜索全部参与源'));
    await tester.pumpAndSettle();
    expect(service.requests, [(_first.bookSourceUrl, '雾港')]);
    expect(find.byType(BookResultRow), findsOneWidget);

    await tester.tap(_scope);
    await tester.pumpAndSettle();
    await tester.tap(find.text('动态书房（不可搜）').last);
    await tester.pumpAndSettle();
    expect(find.text('此书源无法搜书'), findsOneWidget);
    expect(find.byType(BookResultRow), findsNothing);
    expect(service.requests, [(_first.bookSourceUrl, '雾港')]);
  });

  testWidgets('没有参与源时可进入书源管理，返回后更新搜索范围', (tester) async {
    var opened = false;
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_disabled, _discoverOnly]),
      (source, _) async => [_entry(source)],
    );
    await pumpSearch(
      tester,
      service,
      onSources: () async {
        opened = true;
        await service.services.repository.save(_first);
      },
    );
    expect(find.text('还没有参与搜书的源'), findsOneWidget);
    await tester.tap(find.text('管理书源'));
    await tester.pumpAndSettle();
    expect(opened, isTrue);
    expect(service.requests, isEmpty);
    expect(find.text('1 个书源参与搜书'), findsOneWidget);
    await _keyboardSearch(tester, '雾港');
    await tester.pumpAndSettle();
    expect(service.requests, [(_first.bookSourceUrl, '雾港')]);
  });

  testWidgets('空或超长关键词提交后错误只播报一次，修正后清除', (tester) async {
    final semantics = tester.ensureSemantics();
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first]),
      (source, _) async => [_entry(source)],
    );
    await pumpSearch(tester, service);

    List<String> liveLabels() => <String>[
      for (final node
          in find.semantics
              .byPredicate((node) => node.flagsCollection.isLiveRegion)
              .evaluate())
        node.label,
    ];
    int mentions(String text) => find.semantics
        .byPredicate(
          (node) =>
              node.label == text || node.hint == text || node.value == text,
        )
        .evaluate()
        .length;

    await _keyboardSearch(tester, '');
    await tester.pumpAndSettle();
    expect(liveLabels(), ['请输入书名或作者']);
    expect(mentions('请输入书名或作者'), 1);
    expect(tester.widget<TextField>(_field).focusNode!.hasFocus, isTrue);
    expect(service.requests, isEmpty);

    // 模拟不支持 announce 的平台（SDK 才会给 errorText 加 liveRegion）。
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    await tester.pumpAndSettle();
    expect(liveLabels(), ['请输入书名或作者']);
    expect(mentions('请输入书名或作者'), 1);

    await tester.enterText(_field, '雾港');
    await tester.pumpAndSettle();
    // 输入后框下联想可展开，liveRegion 只播报建议，不再重复错误文案。
    expect(liveLabels(), ['没有匹配的建议，仍可直接搜书']);
    expect(mentions('请输入书名或作者'), 0);

    await _keyboardSearch(tester, '书' * 61);
    await tester.pumpAndSettle();
    expect(liveLabels(), ['请输入 60 字以内的关键词']);
    expect(mentions('请输入 60 字以内的关键词'), 1);
    expect(service.requests, isEmpty);
    semantics.dispose();
  });

  testWidgets('搜索失败与无结果分别入日志，详情脱敏并带堆栈', (tester) async {
    final service = _SearchService(
      createDefaultAppServices(initialSources: [_first, _second]),
      (source, _) async {
        if (source == _first) {
          throw const ParserException(
            kind: ParserErrorKind.http,
            phase: 'search',
            message: 'password=private',
            statusCode: 403,
          );
        }
        // 正常无匹配：不算失败，但日志要能与出错区分。
        throw const ParserException(
          kind: ParserErrorKind.emptyResult,
          phase: 'search',
          message: '未匹配到搜索结果',
        );
      },
    );
    await pumpSearch(tester, service, initialQuery: '雾港');
    expect(find.text('1 个书源搜索失败'), findsOneWidget);

    await tester.tap(find.text('查看日志'));
    await tester.pumpAndSettle();
    final logText = tester
        .widget<SelectableText>(find.byType(SelectableText))
        .data!;
    expect(logText, contains('[搜索失败] 失败 松窗书房'));
    // 403 属风控状态：日志细分归「风控」，kind 仍是 http。
    expect(logText, contains('错误:解析失败(风控)'));
    expect(logText, contains('password=***'));
    expect(logText, isNot(contains('password=private')));
    expect(logText, contains('↳ 详情:'));
    expect(logText, contains('kind=http phase=search status=403'));
    expect(logText, contains('↳ 堆栈:'));
    // 无匹配的书源单独以「无结果」记录，不混入失败条目。
    expect(logText, contains('[搜索失败] 无结果 白鹭书屋'));
    expect(logText, contains('错误:解析失败(无匹配)'));
    expect(logText, contains('[搜索失败] 部分失败 数量 1'));
  });
}
