import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';

import '../../core/parser/parser_test_support.dart';

const String _validSourceJson =
    '{"bookSourceUrl":"https://example.test/source",'
    '"bookSourceName":"测试书源",'
    '"searchUrl":"https://example.test/s?q={{key}}"}';

String _repeat(String unit, int count) =>
    List<String>.filled(count, unit).join();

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

    test('空地址与空名称按 Legado 全量口径仍可导入，字段取值错误才提示校验失败', () async {
      final relaxed = await service.importFromInput(
        '{"bookSourceUrl":"","bookSourceName":""}',
      );
      expect(relaxed.importedCount, 1);
      expect(relaxed.failedCount, 0);
      expect(relaxed.hasFailures, isFalse);
      expect(relaxed.summary, '成功导入 1 个书源。');

      await expectLater(
        service.importFromInput(
          '{"bookSourceUrl":"https://example.test/bad","bookSourceName":"书源",'
          '"bookSourceType":9}',
        ),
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

    test('整包导入同址异名互不覆盖，重复导入同一包不产生多份', () async {
      const text =
          '[{"bookSourceUrl":"https://example.test/same","bookSourceName":"同名#2",'
          '"searchUrl":"https://example.test/s?q={{key}}"},'
          '{"bookSourceUrl":"https://example.test/same","bookSourceName":"同名#3",'
          '"searchUrl":"https://example.test/s?q={{key}}"}]';

      final first = await service.importFromInput(text);
      expect(first.importedCount, 2);
      var all = await service.services.repository.getAll();
      expect(all, hasLength(2));
      expect(all.map((source) => source.bookSourceName).toSet(), <String>{
        '同名#2',
        '同名#3',
      });
      expect(all.map((source) => source.bookSourceUrl).toSet(), <String>{
        'https://example.test/same',
      });
      expect(all.map((source) => source.sourceKey).toSet(), hasLength(2));

      final second = await service.importFromInput(text);
      expect(second.importedCount, 2);
      all = await service.services.repository.getAll();
      expect(all, hasLength(2));
      expect(all.map((source) => source.bookSourceName).toSet(), <String>{
        '同名#2',
        '同名#3',
      });
    });

    test('粘贴文本体积按 UTF-8 字节数判定（不用 String.length）', () async {
      const prefix =
          '{"bookSourceUrl":"https://example.test/utf8",'
          '"bookSourceName":"书源",';
      final body = _repeat('中', 40);
      final text = '$prefix"bookSourceComment":"$body"}';
      final tokenLength = text.length;
      expect(tokenLength, lessThan(utf8ByteLengthOf(text)));
      final limited = SourceImportService(
        createDefaultAppServices(),
        maxImportBytes: tokenLength,
      );

      await expectLater(
        limited.importFromInput(text),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.message, 'message', contains('过大')),
        ),
      );
      expect(await limited.services.repository.getAll(), isEmpty);

      // 阈值等于 UTF-8 字节数时同一内容导入成功。
      final exact = await SourceImportService(
        createDefaultAppServices(),
        maxImportBytes: utf8ByteLengthOf(text),
      ).importFromInput(text);
      expect(exact.importedCount, 1);
    });
  });

  group('书源地址下载', () {
    const url = 'https://example.test/sources.json';

    test('下载带 64 MiB 响应上限与 300 秒超时，URL 导入按文件上限判定体积', () async {
      final comment = _repeat('a', 2 * 1024 * 1024 + 1024);
      final text =
          '{"bookSourceUrl":"https://example.test/big","bookSourceName":"大文件书源",'
          '"bookSourceComment":"$comment",'
          '"searchUrl":"https://example.test/s?q={{key}}"}';
      final client = FakeSourceHttpClient(<String, Object>{url: text});
      final urlService = SourceImportService(
        createDefaultAppServices(innerHttpClient: client),
      );

      final preview = await urlService.previewFromInput(url);
      expect(preview.items.single.status, SourceImportPreviewStatus.add);
      final outcome = await urlService.importFromInput(url);

      expect(outcome.importedCount, 1);
      expect(client.requests, hasLength(2));
      for (final request in client.requests) {
        expect(request.url, url);
        expect(request.maxResponseBytes, 64 * 1024 * 1024);
        expect(request.timeout, const Duration(seconds: 300));
      }
      final all = await urlService.services.repository.getAll();
      expect(all.single.bookSourceComment, comment);
    });

    test('响应体上限与文本上限跟随 maxFileImportBytes 配置', () async {
      final client = FakeSourceHttpClient(<String, Object>{
        url: _validSourceJson,
      });
      final urlService = SourceImportService(
        createDefaultAppServices(innerHttpClient: client),
        maxFileImportBytes: 100,
      );

      await expectLater(
        urlService.importFromInput(url),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having((error) => error.message, 'message', contains('过大')),
        ),
      );
      await expectLater(
        urlService.previewFromInput(url),
        throwsA(
          isA<SourceImportException>().having(
            (error) => error.message,
            'message',
            contains('过大'),
          ),
        ),
      );
      expect(client.requests, hasLength(2));
      for (final request in client.requests) {
        expect(request.maxResponseBytes, 100);
      }
      expect(await urlService.services.repository.getAll(), isEmpty);
    });

    test('响应体超限提示改用本地文件导入且不可重试', () async {
      final client = _ErrorSourceHttpClient(
        const SourceResponseLimitException(limit: 100, receivedBytes: 101),
      );
      final urlService = SourceImportService(
        createDefaultAppServices(innerHttpClient: client),
        maxFileImportBytes: 100,
      );

      await expectLater(
        urlService.importFromInput(url),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isFalse)
              .having(
                (error) => error.message,
                'message',
                '下载的书源内容过大（超过 100 字节），请改用本地文件导入。',
              )
              .having(
                (error) => error.detail,
                'detail',
                contains('response_too_large'),
              ),
        ),
      );
      expect(client.requests, hasLength(1));
      expect(client.requests.single.maxResponseBytes, 100);
      expect(await urlService.services.repository.getAll(), isEmpty);
    });

    test('下载超时提示检查网络且可重试', () async {
      final client = _ErrorSourceHttpClient(
        TimeoutException('请求超时（300000ms）'),
      );
      final urlService = SourceImportService(
        createDefaultAppServices(innerHttpClient: client),
      );

      await expectLater(
        urlService.previewFromInput(url),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isTrue)
              .having(
                (error) => error.message,
                'message',
                '下载书源超时，请检查网络后重试。',
              )
              .having((error) => error.detail, 'detail', contains('请求超时')),
        ),
      );
      expect(client.requests.single.timeout, const Duration(seconds: 300));
      expect(await urlService.services.repository.getAll(), isEmpty);
    });

    test('其它下载异常仍提示无法连接服务器', () async {
      final client = _ErrorSourceHttpClient(Exception('connection refused'));
      final urlService = SourceImportService(
        createDefaultAppServices(innerHttpClient: client),
      );

      await expectLater(
        urlService.importFromInput(url),
        throwsA(
          isA<SourceImportException>()
              .having((error) => error.canRetry, 'canRetry', isTrue)
              .having(
                (error) => error.message,
                'message',
                '下载书源失败：无法连接服务器，请检查地址与网络。',
              )
              .having(
                (error) => error.detail,
                'detail',
                contains('connection refused'),
              ),
        ),
      );
      expect(await urlService.services.repository.getAll(), isEmpty);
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

    group('搜索条目与空结果', () {
      const source = BookSource(
        bookSourceUrl: 'https://example.test',
        bookSourceName: '离线书源',
        searchUrl: '/search?q={{key}}',
        ruleSearch: BookListRule(
          bookList: '.result',
          name: '.private-title@text',
          bookUrl: '.private-book@href',
          checkKeyWord: '书名',
        ),
      );
      const rules = <String, Object>{
        '.result': ['item'],
        '.private-title@text': '测试书名',
        '.private-book@href': '/book/1',
      };

      SourceImportService offlineService(Map<String, Object> values) =>
          SourceImportService(
            createDefaultAppServices(
              innerHttpClient: FakeSourceHttpClient({
                'https://example.test/search?q=book': '离线响应',
              }),
              ruleEngine: FakeRuleEngine(keyedRules(values)),
            ),
          );

      for (final (rule, message) in [
        ('.private-title@text', '搜索结果缺少书名。'),
        ('.private-book@href', '搜索结果缺少书目链接。'),
      ]) {
        test(message, () async {
          final service = offlineService({...rules}..remove(rule));
          await expectLater(
            service.search(source, 'book'),
            throwsA(
              isA<SourceSearchException>().having(
                (error) => error.message,
                'message',
                message,
              ),
            ),
          );
        });
      }

      test('列表未匹配时返回空结果', () async {
        final service = offlineService({...rules}..remove('.result'));
        expect(await service.search(source, 'book'), isEmpty);
      });

      test('列表条目全部被 checkKeyWord 筛除时返回空结果', () async {
        final service = offlineService({
          ...rules,
          '.private-title@text': '其他结果',
        });
        expect(await service.search(source, 'book'), isEmpty);
      });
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
          source.sourceKey,
          'https://example.test/book/1',
        ),
      );
      expect(shelf.sourceUrl, source.sourceKey);
      expect(shelf.bookUrl, 'https://example.test/book/1');
      expect(shelf.addedAt, now);
    });

    test('buildShelfBook 使用同址异名的独立 sourceKey 作为来源标识', () async {
      await service.importFromInput(_validSourceJson);
      final source = (await service.services.repository.getAll()).first;
      final variant = source.copyWith(
        sourceKey: BookSource.variantKey(source.bookSourceUrl, '同址异名书源'),
      );
      const result = SearchBook(
        name: '山海旧事',
        author: '无名氏',
        bookUrl: 'https://example.test/book/1',
      );

      final shelf = service.buildShelfBook(
        book: result,
        source: variant,
        keyword: '山海',
      );

      expect(variant.sourceKey, isNot(variant.bookSourceUrl));
      expect(
        shelf.id,
        BookshelfBook.networkId(
          variant.sourceKey,
          'https://example.test/book/1',
        ),
      );
      expect(shelf.sourceUrl, variant.sourceKey);
      expect(shelf.sourceUrl, isNot(source.bookSourceUrl));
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
      final source = _searchSource('https://liubai.invalid/')
          .copyWith(searchUrl: '/s?q={{java.privateSearch()}}');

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

  group('搜索逐源超时与有限重试', () {
    const policy = ParserRetryPolicy(
      timeout: Duration(milliseconds: 50),
      maxRetries: 1,
      retryDelay: Duration.zero,
    );

    test('首次瞬态失败后重试成功', () async {
      final (:service, :parser) = _retryService(policy, (call) async {
        if (call == 1) {
          throw const ParserException(
            kind: ParserErrorKind.http,
            phase: 'search',
            message: '网络异常',
            statusCode: 503,
          );
        }
        return <SearchBook>[_searchBook()];
      });

      final result = await service.search(
        _searchSource('https://example.test/source'),
        '关键词',
      );

      expect(result, hasLength(1));
      expect(parser.searchCalls, 2);
    });

    test('不可重试的格式错误不重试', () async {
      final (:service, :parser) = _retryService(policy, (_) async {
        throw const ParserException(
          kind: ParserErrorKind.invalidFormat,
          phase: 'search',
          message: '格式错误',
        );
      });

      await expectLater(
        service.search(_searchSource('https://example.test/source'), '关键词'),
        throwsA(
          isA<SourceSearchException>().having(
            (error) => error.message,
            'message',
            '搜索页面格式无法解析。',
          ),
        ),
      );
      expect(parser.searchCalls, 1);
    });

    test('单次超时按可重试失败处理并在失败信息里带上重试次数', () async {
      final (:service, :parser) = _retryService(
        policy,
        (_) => Completer<List<SearchBook>>().future,
      );

      await expectLater(
        service.search(_searchSource('https://example.test/source'), '关键词'),
        throwsA(
          isA<SourceSearchException>().having(
            (error) => error.message,
            'message',
            '搜索超时，请稍后重试。（已重试 1 次）',
          ),
        ),
      );
      expect(parser.searchCalls, 2);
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

SearchBook _searchBook() => const SearchBook(
  name: '结果',
  author: '作者',
  bookUrl: 'https://example.test/book/1',
);

({SourceImportService service, _ScriptedSearchParser parser}) _retryService(
  ParserRetryPolicy policy,
  Future<List<SearchBook>> Function(int call) onCall,
) {
  final base = createDefaultAppServices();
  final parser = _ScriptedSearchParser(
    ruleEngine: base.ruleEngine,
    httpClient: base.httpClient,
    onCall: onCall,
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
  );
  return (
    service: SourceImportService(services, searchRetryPolicy: policy),
    parser: parser,
  );
}

/// 搜索行为可控的假解析器：记录调用次数并按次序返回预设结果。
class _ScriptedSearchParser extends SourceParser {
  _ScriptedSearchParser({
    required super.ruleEngine,
    required super.httpClient,
    required this.onCall,
  });

  final Future<List<SearchBook>> Function(int call) onCall;
  int searchCalls = 0;

  @override
  Future<List<SearchBook>> search(
    BookSource source,
    String key, {
    int page = 1,
  }) {
    searchCalls++;
    return onCall(searchCalls);
  }
}

/// 抛出预设异常（含非 Exception 的 [SourceResponseLimitException]）并记录请求。
class _ErrorSourceHttpClient implements SourceHttpClient {
  _ErrorSourceHttpClient(this.error);

  final Object error;
  final List<SourceRequest> requests = <SourceRequest>[];

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    requests.add(request);
    throw error;
  }

  @override
  void close() {}
}
