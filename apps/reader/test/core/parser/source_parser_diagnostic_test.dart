import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/parser/parser.dart';
import 'package:legado_cross/core/services/source_diagnostic_context.dart';
import 'package:legado_cross/core/services/source_diagnostic_models.dart';
import 'package:legado_cross/core/services/source_diagnostic_store.dart';

import 'parser_test_support.dart';

/// 诊断存储故障时，解析结果不受影响。
class _ThrowingStore extends SourceDiagnosticStore {
  @override
  SourceDiagnosticRecord? record(SourceDiagnosticRecord record) {
    throw StateError('诊断存储故障');
  }
}

const String _searchPageUrl =
    'https://example.test/search?q=%E7%A4%BA%E4%BE%8B&page=1';

RuleHandler _searchHandler() {
  return (request) {
    if (request.rule == '.result') {
      return many(<String>['item-1', 'item-2']);
    }
    if (request.content == 'item-1' || request.content == 'item-2') {
      if (request.rule == 'h3@text') return one('示例书籍');
      if (request.rule == '.author@text') return one('作者甲');
      if (request.rule == 'h3@href') return one('/book/1');
    }
    return const RuleResponse();
  };
}

SourceParser _searchParser() {
  final http = FakeSourceHttpClient(<String, Object>{
    _searchPageUrl: '<html></html>',
  });
  return SourceParser(
    ruleEngine: FakeRuleEngine(_searchHandler()),
    httpClient: http,
  );
}

void main() {
  group('SourceParser 使用期诊断埋点', () {
    test('search 成功写入 success 记录（stage/count/outcome）', () async {
      final parser = _searchParser();
      final store = SourceDiagnosticStore();
      final ctx = SourceDiagnosticContext(
        store: store,
        sourceRef: 's1',
        bookSourceUrl: testSourceUrl,
      );

      final books = await SourceDiagnosticContext.runAsync(
        ctx,
        () => parser.search(searchSource(), '示例'),
      );

      expect(books, hasLength(2));
      final record = store.query(sourceRef: 's1', stage: 'search').records.single;
      expect(record.status, SourceDiagnosticStatus.success);
      expect(record.stage, 'search');
      expect(record.durationMs, greaterThanOrEqualTo(0));
      expect(record.parse.field, 'bookList');
      expect(record.parse.outcome, RuleOutcome.matched.name);
      expect(record.parse.count, 2);
      expect(record.parse.empty, isFalse);
      expect(record.parse.errorCode, isNull);
    });

    test('search 失败写入 failure 记录，仅含受控错误码与安全文案', () async {
      final parser = _searchParser();
      final store = SourceDiagnosticStore();
      final ctx = SourceDiagnosticContext(store: store, sourceRef: 's1');

      final error = await captureParserException(() async {
        await SourceDiagnosticContext.runAsync(
          ctx,
          () => parser.search(searchSource(searchUrl: null), '示例'),
        );
      });

      expect(error.kind, ParserErrorKind.ruleMissing);
      final record = store.query(sourceRef: 's1', stage: 'search').records.single;
      expect(record.status, SourceDiagnosticStatus.failure);
      expect(record.parse.errorCode, RuleDiagnosticCode.ruleMissing);
      expect(record.parse.reasonCode, isNull);
      expect(record.parse.field, 'searchUrl');
      expect(record.parse.outcome, RuleOutcome.ruleMissing.name);
      expect(record.parse.safeMessage, '书源规则缺少必需字段');
      expect(record.parse.safeMessage, isNot(contains('searchUrl')));
    });

    test('规则求值异常的原文不写入诊断，仅回落受控文案', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _searchPageUrl: '<html></html>',
      });
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine((request) {
          if (request.rule == '.result') {
            throw StateError('secret-token-should-not-leak');
          }
          return const RuleResponse();
        }),
        httpClient: http,
      );
      final store = SourceDiagnosticStore();
      final ctx = SourceDiagnosticContext(store: store, sourceRef: 's1');

      await captureParserException(() async {
        await SourceDiagnosticContext.runAsync(
          ctx,
          () => parser.search(searchSource(), '示例'),
        );
      });

      final record = store.query(sourceRef: 's1', stage: 'search').records.single;
      expect(record.status, SourceDiagnosticStatus.failure);
      expect(record.parse.errorCode, 'ruleEvaluation');
      expect(record.parse.safeMessage, '解析失败');
      expect(
        record.parse.safeMessage,
        isNot(contains('secret-token-should-not-leak')),
      );
    });

    test('bookInfo 成功写入 success 记录（name 有效）', () async {
      const bookUrl = 'https://example.test/book/1';
      final http = FakeSourceHttpClient(<String, Object>{
        bookUrl: '<html></html>',
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == '.info') return one('<div class="info"></div>');
        if (request.rule == 'h1@text') return one('示例书籍');
        if (request.rule == 'a.toc@href') return one('/toc/1');
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final store = SourceDiagnosticStore();
      final ctx = SourceDiagnosticContext(store: store, sourceRef: 's1');

      final info = await SourceDiagnosticContext.runAsync(
        ctx,
        () => parser.bookInfo(bookInfoSource(), bookUrl),
      );

      expect(info.name, '示例书籍');
      final record =
          store.query(sourceRef: 's1', stage: 'bookInfo').records.single;
      expect(record.status, SourceDiagnosticStatus.success);
      expect(record.parse.field, 'name');
      expect(record.parse.outcome, RuleOutcome.matched.name);
      expect(record.parse.count, 1);
      expect(record.parse.empty, isFalse);
    });

    test('toc 成功写入 success 记录（count 与 isComplete）', () async {
      const tocUrl = 'https://example.test/toc/1';
      final http = FakeSourceHttpClient(<String, Object>{
        tocUrl: '<html></html>',
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == 'li.chapter') {
          return many(<String>['c1', 'c2']);
        }
        if (request.rule == 'a@text') return one('第一章');
        if (request.rule == 'a@href') return one('/chapter/1');
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final store = SourceDiagnosticStore();
      final ctx = SourceDiagnosticContext(store: store, sourceRef: 's1');

      final toc = await SourceDiagnosticContext.runAsync(
        ctx,
        () => parser.toc(tocSource(), tocUrl),
      );

      expect(toc.chapters, hasLength(2));
      expect(toc.isComplete, isTrue);
      final record = store.query(sourceRef: 's1', stage: 'toc').records.single;
      expect(record.status, SourceDiagnosticStatus.success);
      expect(record.parse.field, 'chapterList');
      expect(record.parse.outcome, RuleOutcome.matched.name);
      expect(record.parse.count, 2);
      expect(record.parse.isComplete, isTrue);
      expect(record.parse.empty, isFalse);
    });

    test('content 成功写入 success 记录（count 取正文长度）', () async {
      const chapterUrl = 'https://example.test/chapter/1';
      final http = FakeSourceHttpClient(<String, Object>{
        chapterUrl: '<html><body><div id="content">正文第一段</div></body></html>',
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == '#content@html') return one('正文第一段');
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final store = SourceDiagnosticStore();
      final ctx = SourceDiagnosticContext(store: store, sourceRef: 's1');

      final result = await SourceDiagnosticContext.runAsync(
        ctx,
        () => parser.content(contentSource(), chapterUrl),
      );

      expect(result.content.trim(), isNotEmpty);
      final record =
          store.query(sourceRef: 's1', stage: 'content').records.single;
      expect(record.status, SourceDiagnosticStatus.success);
      expect(record.parse.field, 'content');
      expect(record.parse.outcome, RuleOutcome.matched.name);
      expect(record.parse.count, result.content.trim().length);
      expect(record.parse.empty, isFalse);
    });

    test('诊断存储抛异常被吞掉，不影响解析结果', () async {
      final parser = _searchParser();
      final store = _ThrowingStore();
      final ctx = SourceDiagnosticContext(store: store, sourceRef: 's1');

      final books = await SourceDiagnosticContext.runAsync(
        ctx,
        () => parser.search(searchSource(), '示例'),
      );

      expect(books, hasLength(2));
      expect(store.length, 0);
    });

    test('诊断存储抛异常时解析失败仍原样上抛 ParserException', () async {
      final parser = _searchParser();
      final store = _ThrowingStore();
      final ctx = SourceDiagnosticContext(store: store, sourceRef: 's1');

      final error = await captureParserException(() async {
        await SourceDiagnosticContext.runAsync(
          ctx,
          () => parser.search(searchSource(searchUrl: null), '示例'),
        );
      });

      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.phase, 'search');
      expect(store.length, 0);
    });

    test('缺少诊断上下文时不写入任何记录且解析正常', () async {
      final parser = _searchParser();

      final books = await parser.search(searchSource(), '示例');

      expect(books, hasLength(2));
    });
  });
}
