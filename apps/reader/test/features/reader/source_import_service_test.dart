import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';

const String _validSourceJson =
    '{"bookSourceUrl":"https://example.test/source",'
    '"bookSourceName":"测试书源",'
    '"searchUrl":"https://example.test/s?q={{key}}"}';

void main() {
  late SourceImportService service;

  setUp(() {
    service = SourceImportService(createDefaultAppServices());
  });

  group('导入书源', () {
    test('合法的书源 JSON 文本会被保存到仓库', () async {
      final outcome = await service.importFromInput(_validSourceJson);

      expect(outcome.importedCount, 1);
      expect(outcome.failedCount, 0);
      expect(outcome.hasFailures, isFalse);
      expect(outcome.summary, '成功导入 1 个书源。');

      final all = await service.services.repository.getAll();
      expect(
        all.map((source) => source.bookSourceUrl),
        contains('https://example.test/source'),
      );
      expect(all.map((source) => source.bookSourceName), contains('测试书源'));
    });

    test('空输入给出中文提示且不建议重试', () async {
      await expectLater(
        service.importFromInput('   '),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.message, 'message', contains('请输入')),
        ),
      );
    });

    test('不是合法 JSON 时给出格式错误提示', () async {
      await expectLater(
        service.importFromInput('{这不是 JSON'),
        throwsA(
          isA<SourceImportException>().having(
            (error) => error.message,
            'message',
            contains('格式'),
          ),
        ),
      );
    });

    test('缺少必填字段时给出校验失败提示', () async {
      await expectLater(
        service.importFromInput('{"bookSourceUrl":"","bookSourceName":""}'),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.message, 'message', contains('校验')),
        ),
      );
    });

    test('书源数组可以一次导入多个', () async {
      const text =
          '[{"bookSourceUrl":"https://example.test/a","bookSourceName":"书源甲",'
          '"searchUrl":"https://example.test/a/s?q={{key}}"},'
          '{"bookSourceUrl":"https://example.test/b","bookSourceName":"书源乙",'
          '"searchUrl":"https://example.test/b/s?q={{key}}"}]';

      final outcome = await service.importFromInput(text);
      expect(outcome.importedCount, 2);
      expect((await service.services.repository.getAll()).length, 2);
    });
  });

  group('搜索与上架数据', () {
    test('空关键词不发起搜索', () async {
      await service.importFromInput(_validSourceJson);
      final source = (await service.services.repository.getAll()).first;

      await expectLater(
        service.search(source, '  '),
        throwsA(isA<SourceSearchException>()),
      );
    });

    test('buildShelfBook 生成网络书籍条目', () async {
      await service.importFromInput(_validSourceJson);
      final source = (await service.services.repository.getAll()).first;
      final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      const result = SearchBook(
        name: '山海旧事',
        author: '无名氏',
        bookUrl: 'https://example.test/book/1',
        intro: '一段简介',
      );

      final shelf = service.buildShelfBook(
        book: result,
        source: source,
        keyword: '山海',
        now: now,
      );

      expect(shelf.origin, BookOrigin.network);
      expect(shelf.isNetwork, isTrue);
      expect(shelf.title, '山海旧事');
      expect(shelf.author, '无名氏');
      expect(shelf.intro, '一段简介');
      expect(
        shelf.id,
        BookshelfBook.networkId(
          source.bookSourceUrl,
          'https://example.test/book/1',
        ),
      );
      expect(shelf.sourceUrl, source.bookSourceUrl);
      expect(shelf.bookUrl, 'https://example.test/book/1');
      expect(shelf.addedAt, now);
    });

    test('搜索结果缺少书名与作者时有兜底文案', () async {
      await service.importFromInput(_validSourceJson);
      final source = (await service.services.repository.getAll()).first;
      const result = SearchBook(
        name: '  ',
        author: '',
        bookUrl: 'https://example.test/book/2',
      );

      final shelf = service.buildShelfBook(
        book: result,
        source: source,
        keyword: '夜航',
      );

      expect(shelf.title, '未命名书籍');
      expect(shelf.author, '佚名');
      expect(shelf.intro, '搜索关键词：夜航');
    });

    test('静态外部源在开关开启时搜索短路，不调用解析器或 HTTP', () async {
      final (:service, :parser) = _countingService(staticExternalSources: true);
      final source = _searchSource('https://liubai.invalid/');

      await expectLater(
        service.search(source, '关键词'),
        throwsA(
          isA<SourceSearchException>().having(
            (error) => error.message,
            'message',
            contains('尚未连接'),
          ),
        ),
      );
      expect(parser.searchCalls, 0);
    });

    test('普通源与开关关闭时搜索保持兼容', () async {
      final enabled = _countingService(staticExternalSources: true);
      final normal = await enabled.service.search(
        _searchSource('https://example.test/source'),
        '关键词',
      );
      expect(normal, hasLength(1));
      expect(enabled.parser.searchCalls, 1);

      final disabled = _countingService(staticExternalSources: false);
      final legacy = await disabled.service.search(
        _searchSource('https://liubai.invalid/'),
        '关键词',
      );
      expect(legacy, hasLength(1));
      expect(disabled.parser.searchCalls, 1);
    });
  });
}

class _CountingSearchParser extends SourceParser {
  _CountingSearchParser({required super.ruleEngine, required super.httpClient});

  int searchCalls = 0;

  @override
  Future<List<SearchBook>> search(
    BookSource source,
    String key, {
    int page = 1,
  }) async {
    searchCalls += 1;
    return <SearchBook>[
      SearchBook(
        name: '结果',
        author: '作者',
        bookUrl: 'https://example.test/book/1',
        origin: source.bookSourceUrl,
        originName: source.bookSourceName,
      ),
    ];
  }
}

BookSource _searchSource(String url) => BookSource(
  bookSourceUrl: url,
  bookSourceName: '测试书源',
  searchUrl: '/s?q={{key}}',
  ruleSearch: const BookListRule(bookList: 'items'),
);

({SourceImportService service, _CountingSearchParser parser}) _countingService({
  required bool staticExternalSources,
}) {
  final base = createDefaultAppServices();
  final parser = _CountingSearchParser(
    ruleEngine: base.ruleEngine,
    httpClient: base.httpClient,
  );
  final services = AppServices(
    repository: base.repository,
    validator: base.validator,
    ruleEngine: base.ruleEngine,
    cookieStore: base.cookieStore,
    httpLogStore: base.httpLogStore,
    httpClient: base.httpClient,
    parser: parser,
    debugger: base.debugger,
    checker: base.checker,
    staticExternalSources: staticExternalSources,
  );
  return (service: SourceImportService(services), parser: parser);
}
