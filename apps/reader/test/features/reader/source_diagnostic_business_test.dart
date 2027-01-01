/// 业务层使用期诊断上下文包裹与空结果判定测试（2C）。
///
/// 覆盖：
/// - SourceImportService.search：每书源一次搜索只写一条诊断（success / empty /
///   failure），重试归并为单条，正常无匹配为 empty；sourceRef / origin / 字段均正确；
/// - ReaderContentRepository：详情 / 目录 / 正文调用在诊断上下文中执行，
///   目录过滤后无可读章节记为 empty；文字源空正文记为 empty（忽略附带块）；
///   图文源允许空章且仍记为 empty；预取来源标记 prefetch，前台使用为 user；
///   缓存命中不产生诊断。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/core/services/source_diagnostic_models.dart';
import 'package:legado_cross/core/services/source_diagnostic_store.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';

import '../../core/parser/parser_test_support.dart';

void main() {
  group('搜索诊断（SourceImportService）', () {
    const policy = ParserRetryPolicy(
      timeout: Duration(milliseconds: 50),
      maxRetries: 1,
      retryDelay: Duration.zero,
    );

    BookSource searchSource(String url) => BookSource(
      bookSourceUrl: url,
      bookSourceName: '测试书源',
      searchUrl: '/s?q={{key}}',
      ruleSearch: const BookListRule(bookList: 'items'),
    );

    ({SourceImportService service, _ScriptedSearchParser parser, SourceDiagnosticStore store})
    build(Future<List<SearchBook>> Function(int call) onCall) {
      final base = createDefaultAppServices();
      final parser = _ScriptedSearchParser(
        ruleEngine: base.ruleEngine,
        httpClient: base.httpClient,
        onCall: onCall,
      );
      final store = SourceDiagnosticStore();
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
        diagnosticStore: store,
      );
      return (
        service: SourceImportService(services, searchRetryPolicy: policy),
        parser: parser,
        store: store,
      );
    }

    test('搜索成功：单条 success 记录，sourceRef/origin/字段正确', () async {
      final source = searchSource('https://example.test');
      final built = build(
        (_) async => <SearchBook>[
          const SearchBook(
            name: '结果',
            author: '作者',
            bookUrl: 'https://example.test/book/1',
          ),
        ],
      );

      final result = await built.service.search(source, '关键词');

      expect(result, hasLength(1));
      final records = built.store.query(stage: 'search').records;
      expect(records, hasLength(1));
      final record = records.single;
      expect(record.status, SourceDiagnosticStatus.success);
      expect(record.stage, 'search');
      expect(record.origin, SourceDiagnosticOrigins.user);
      // 对外 sourceRef 是安全哈希（不等于原始 sourceKey），内部 sourceKey 保留精确键。
      expect(
        record.sourceRef,
        SourceDiagnosticSanitizer.safeSourceRef(source.sourceKey),
      );
      expect(record.sourceRef, isNot(source.sourceKey));
      expect(record.sourceKey, source.sourceKey);
      expect(record.bookSourceUrl, 'https://example.test');
      // 序列化输出不含内部 sourceKey 字段。
      expect(record.toJson().containsKey('sourceKey'), isFalse);
      expect(record.parse.field, 'bookList');
      expect(record.parse.outcome, RuleOutcome.matched.name);
      expect(record.parse.count, 1);
      expect(record.parse.empty, isFalse);
    });

    test('搜索正常无匹配（解析器返回空列表）：仍记录且 status 为 empty', () async {
      final source = searchSource('https://example.test');
      final built = build((_) async => const <SearchBook>[]);

      final result = await built.service.search(source, '关键词');

      expect(result, isEmpty);
      final record = built.store.query(stage: 'search').records.single;
      expect(record.status, SourceDiagnosticStatus.empty);
      expect(record.parse.empty, isTrue);
      expect(record.parse.outcome, RuleOutcome.noMatch.name);
      expect(record.parse.count, 0);
    });

    test('搜索解析器抛出正常无匹配异常：按业务空结果记为 empty', () async {
      final source = searchSource('https://example.test');
      final built = build(
        (_) async => throw const ParserException(
          kind: ParserErrorKind.emptyResult,
          phase: 'search',
          message: 'bookList 未匹配到任何条目',
          field: 'ruleSearch.bookList',
        ),
      );

      final result = await built.service.search(source, '关键词');

      expect(result, isEmpty);
      final record = built.store.query(stage: 'search').records.single;
      expect(record.status, SourceDiagnosticStatus.empty);
      expect(record.parse.empty, isTrue);
      expect(record.parse.outcome, RuleOutcome.noMatch.name);
      expect(record.parse.field, 'bookList');
      expect(record.parse.errorCode, RuleDiagnosticCode.noMatch);
    });

    test('瞬态失败后重试成功：两次尝试归并为单条 success 诊断', () async {
      final source = searchSource('https://example.test');
      final built = build((call) async {
        if (call == 1) {
          throw const ParserException(
            kind: ParserErrorKind.http,
            phase: 'search',
            message: '网络异常',
            statusCode: 503,
          );
        }
        return <SearchBook>[
          const SearchBook(
            name: '结果',
            author: '作者',
            bookUrl: 'https://example.test/book/1',
          ),
        ];
      });

      final result = await built.service.search(source, '关键词');

      expect(result, hasLength(1));
      expect(built.parser.searchCalls, 2);
      final records = built.store.query(stage: 'search').records;
      expect(records, hasLength(1), reason: '重试不得产生多条诊断');
      expect(records.single.status, SourceDiagnosticStatus.success);
    });

    test('重试后仍失败：单条 failure 诊断且错误码受控', () async {
      final source = searchSource('https://example.test');
      final built = build(
        (_) async => throw const ParserException(
          kind: ParserErrorKind.http,
          phase: 'search',
          message: '服务不可用 503',
          statusCode: 503,
        ),
      );

      await expectLater(
        built.service.search(source, '关键词'),
        throwsA(isA<SourceSearchException>()),
      );
      expect(built.parser.searchCalls, 2);
      final records = built.store.query(stage: 'search').records;
      expect(records, hasLength(1), reason: '重试不得产生多条诊断');
      final record = records.single;
      expect(record.status, SourceDiagnosticStatus.failure);
      expect(record.parse.errorCode, 'E_HTTP');
      expect(record.parse.outcome, RuleOutcome.executionError.name);
      expect(record.parse.safeMessage, isNot(contains('503')));
    });

    test('重试层超时（无 diagnostic）：错误码映射为 E_TIMEOUT', () async {
      final source = searchSource('https://example.test');
      final built = build(
        (_) async => throw ParserException(
          kind: ParserErrorKind.http,
          phase: 'search',
          message: '解析超时（超过 50ms，phase=search）',
          cause: TimeoutException('timeout'),
        ),
      );

      await expectLater(
        built.service.search(source, '关键词'),
        throwsA(isA<SourceSearchException>()),
      );
      final record = built.store.query(stage: 'search').records.single;
      expect(record.status, SourceDiagnosticStatus.failure);
      expect(record.parse.errorCode, 'E_TIMEOUT');
      expect(record.parse.safeMessage, '请求超时');
    });

    test('规则缺失（无 diagnostic）：错误码映射为 E_RULE_MISSING', () async {
      final source = searchSource('https://example.test');
      final built = build(
        (_) async => throw const ParserException(
          kind: ParserErrorKind.ruleMissing,
          phase: 'search',
          message: '缺少 searchUrl',
          field: 'ruleSearch.searchUrl',
        ),
      );

      await expectLater(
        built.service.search(source, '关键词'),
        throwsA(isA<SourceSearchException>()),
      );
      final record = built.store.query(stage: 'search').records.single;
      expect(record.status, SourceDiagnosticStatus.failure);
      expect(record.parse.errorCode, 'E_RULE_MISSING');
      expect(record.parse.safeMessage, '书源规则缺少必需字段');
    });
  });

  group('详情 / 目录 / 正文诊断（ReaderContentRepository）', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);

    const imageSource = BookSource(
      bookSourceUrl: 'https://pictures.test',
      bookSourceName: '图库源',
      bookSourceType: bookSourceTypeImage,
    );
    const textSource = BookSource(
      bookSourceUrl: 'https://text.test',
      bookSourceName: '文字源',
    );
    const textWithInfoSource = BookSource(
      bookSourceUrl: 'https://text.test',
      bookSourceName: '文字源',
      ruleBookInfo: BookInfoRule(name: 'h1@text'),
    );

    BookshelfBook bookFor(BookSource source, String path) => BookshelfBook(
      id: BookshelfBook.networkId(source.bookSourceUrl, 'https://${source.bookSourceUrl.split('://').last}$path'),
      title: '图文书',
      author: '作者',
      origin: BookOrigin.network,
      sourceUrl: source.bookSourceUrl,
      bookUrl: 'https://${source.bookSourceUrl.split('://').last}$path',
      addedAt: now,
    );

    ({AppServices services, _FakeParser parser, SourceDiagnosticStore store})
    buildServices({
      required BookSource source,
      required TocResult toc,
      required Future<ContentResult> Function(String chapterUrl) onContent,
    }) {
      final parser = _FakeParser(
        ruleEngine: FakeRuleEngine(keyedRules(const <String, Object>{})),
        httpClient: FakeSourceHttpClient(const <String, Object>{}),
        tocResult: toc,
        onContent: onContent,
      );
      final store = SourceDiagnosticStore();
      final seed = createDefaultAppServices(
        initialSources: <BookSource>[source],
        innerHttpClient: FakeSourceHttpClient(const <String, Object>{}),
        diagnosticStore: store,
      );
      return (
        services: AppServices(
          repository: seed.repository,
          validator: seed.validator,
          ruleEngine: seed.ruleEngine,
          cookieStore: seed.cookieStore,
          httpLogStore: seed.httpLogStore,
          httpClient: seed.httpClient,
          parser: parser,
          debugger: seed.debugger,
          checker: seed.checker,
          diagnosticStore: store,
        ),
        parser: parser,
        store: store,
      );
    }

    test('详情成功：单条 bookInfo success 记录', () async {
      final built = buildServices(
        source: textWithInfoSource,
        toc: const TocResult(chapters: <Chapter>[]),
        onContent: (_) async => const ContentResult(title: '', content: '正文'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );
      final book = bookFor(textWithInfoSource, '/book/1');

      final info = await repo.loadBookInfoFor(ContentBookRef.fromShelfBook(book));

      expect(info, isNotNull);
      expect(built.parser.bookInfoCalls, 1);
      final records = built.store.query(stage: 'bookInfo').records;
      expect(records, hasLength(1));
      final record = records.single;
      expect(record.status, SourceDiagnosticStatus.success);
      expect(record.origin, SourceDiagnosticOrigins.user);
      expect(
        record.sourceRef,
        SourceDiagnosticSanitizer.safeSourceRef(textWithInfoSource.sourceKey),
      );
      expect(record.sourceKey, textWithInfoSource.sourceKey);
      expect(record.parse.field, 'name');
      expect(record.parse.outcome, RuleOutcome.matched.name);
      expect(record.parse.count, 1);
    });

    test('目录有可读章节：单条 toc success 记录', () async {
      final built = buildServices(
        source: textSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第一章', url: 'https://text.test/c/1'),
          ],
        ),
        onContent: (_) async => const ContentResult(title: '', content: '正文'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );
      final book = bookFor(textSource, '/book/1');

      final toc = await repo.loadToc(book);

      expect(toc, hasLength(1));
      final records = built.store.query(stage: 'toc').records;
      expect(records, hasLength(1));
      final record = records.single;
      expect(record.status, SourceDiagnosticStatus.success);
      expect(record.origin, SourceDiagnosticOrigins.user);
      expect(
        record.sourceRef,
        SourceDiagnosticSanitizer.safeSourceRef(textSource.sourceKey),
      );
      expect(record.parse.field, 'chapterList');
      expect(record.parse.count, 1);
      expect(record.parse.isComplete, isTrue);
    });

    test('目录不完整（isComplete=false）：记为单条 toc partial 记录', () async {
      final built = buildServices(
        source: textSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第一章', url: 'https://text.test/c/1'),
          ],
          isComplete: false,
        ),
        onContent: (_) async => const ContentResult(title: '', content: '正文'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      final toc = await repo.loadToc(bookFor(textSource, '/book/1'));
      expect(toc, hasLength(1));
      final records = built.store.query(stage: 'toc').records;
      expect(records, hasLength(1));
      final record = records.single;
      expect(record.status, SourceDiagnosticStatus.partial);
      expect(record.parse.isComplete, isFalse);
      expect(record.parse.count, 1);
      // 聚合统计：partial 不计成功，计入失败侧并单独计数。
      final bucket = built.store
          .aggregate()
          .buckets
          .firstWhere((b) => b.stage == 'toc');
      expect(bucket.successes, 0);
      expect(bucket.failures, 1);
      expect(bucket.partials, 1);
    });

    test('目录过滤后无可读章节：仍记为单条 toc empty 记录', () async {
      final built = buildServices(
        source: textSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '卷一', url: '   '),
          ],
        ),
        onContent: (_) async => const ContentResult(title: '', content: '正文'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      await expectLater(
        repo.loadToc(bookFor(textSource, '/book/1')),
        throwsA(isA<ReaderLoadException>()),
      );
      final records = built.store.query(stage: 'toc').records;
      expect(records, hasLength(1));
      final record = records.single;
      expect(record.status, SourceDiagnosticStatus.empty);
      expect(record.parse.empty, isTrue);
      expect(record.parse.count, 0);
      expect(record.parse.outcome, RuleOutcome.noMatch.name);
    });

    test('文字源空正文但附带图片块：按业务判定记为 content empty', () async {
      final built = buildServices(
        source: textSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '空章', url: 'https://text.test/c/1'),
          ],
        ),
        onContent: (_) async => const ContentResult(
          title: '空章',
          content: '  ',
          blocks: <ContentBlock>[
            ContentBlock(type: ContentBlock.typeImage, src: 'https://img.test/1.png'),
          ],
        ),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      await expectLater(
        repo.loadChapter(bookFor(textSource, '/book/1'), 0),
        throwsA(isA<ReaderLoadException>()),
      );
      final records = built.store.query(stage: 'content').records;
      expect(records, hasLength(1), reason: '解析层 success 与业务口径不同仍只记一条');
      final record = records.single;
      expect(record.status, SourceDiagnosticStatus.empty);
      expect(record.parse.empty, isTrue);
      expect(record.parse.field, 'content');
    });

    test('图文源空章：返回空章节并记为 content empty（正常空）', () async {
      final built = buildServices(
        source: imageSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第1话', url: 'https://pictures.test/c/1'),
          ],
        ),
        onContent: (_) async => const ContentResult(title: '第1话', content: ''),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );

      final chapter = await repo.loadChapter(bookFor(imageSource, '/book/1'), 0);

      expect(chapter.content, isEmpty);
      final records = built.store.query(stage: 'content').records;
      expect(records, hasLength(1));
      final record = records.single;
      expect(record.status, SourceDiagnosticStatus.empty);
      expect(record.parse.empty, isTrue);
      expect(record.origin, SourceDiagnosticOrigins.user);
      expect(
        record.sourceRef,
        SourceDiagnosticSanitizer.safeSourceRef(imageSource.sourceKey),
      );
    });

    test('预取来源标记 prefetch：后台抓取记录为 prefetch，随后前台命中缓存不再产生诊断', () async {
      final built = buildServices(
        source: textSource,
        toc: const TocResult(
          chapters: <Chapter>[
            Chapter(index: 0, title: '第一章', url: 'https://text.test/c/1'),
            Chapter(index: 1, title: '第二章', url: 'https://text.test/c/2'),
          ],
        ),
        onContent: (_) async => const ContentResult(title: '第二章', content: '第二章正文'),
      );
      addTearDown(built.services.close);
      final repo = ReaderContentRepository(
        storage: InMemoryReaderStorage(),
        services: built.services,
      );
      final book = bookFor(textSource, '/book/1');
      final ref = ContentBookRef.fromShelfBook(book);

      // 前台先加载目录（user）并缓存。
      await repo.loadTocFor(ref);
      expect(
        built.store.query(stage: 'toc').records.single.origin,
        SourceDiagnosticOrigins.user,
      );

      // 后台预取第 2 章。
      await repo.prefetchAfter(ref, 0, count: 1);
      final contentRecords = built.store.query(stage: 'content').records;
      expect(contentRecords, hasLength(1));
      expect(contentRecords.single.origin, SourceDiagnosticOrigins.prefetch);
      expect(contentRecords.single.status, SourceDiagnosticStatus.success);

      // 前台读取同一章命中缓存：不调用解析器、不新增诊断。
      final cached = await repo.loadChapterFor(ref, 1);
      expect(cached.content, '第二章正文');
      expect(built.parser.contentCalls, 1);
      expect(built.store.query(stage: 'content').records, hasLength(1));
    });
  });
}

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

class _FakeParser extends SourceParser {
  _FakeParser({
    required super.ruleEngine,
    required super.httpClient,
    required this.tocResult,
    required this.onContent,
  });

  final TocResult tocResult;
  final Future<ContentResult> Function(String chapterUrl) onContent;
  int bookInfoCalls = 0;
  int tocCalls = 0;
  int contentCalls = 0;

  @override
  Future<BookInfo> bookInfo(
    BookSource source,
    String bookUrl, {
    String? fallbackName,
    Map<String, dynamic>? book,
  }) async {
    bookInfoCalls += 1;
    return BookInfo(name: '静态详情', author: '作者', bookUrl: bookUrl);
  }

  @override
  Future<TocResult> toc(
    BookSource source,
    String tocUrl, {
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
  }) async {
    tocCalls += 1;
    return tocResult;
  }

  @override
  Future<ContentResult> content(
    BookSource source,
    String chapterUrl, {
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
  }) async {
    contentCalls += 1;
    return onContent(chapterUrl);
  }
}
