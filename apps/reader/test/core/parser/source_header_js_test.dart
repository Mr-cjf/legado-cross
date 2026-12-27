import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _searchHtml =
    '<div class="result"><h3><a href="/book/1">示例书籍</a></h3>'
    '<span class="author">作者甲</span></div>';

BookSource _sourceWithHeader(String? header) =>
    BookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': 'https://example.test',
      'bookSourceName': '测试源',
      'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
      'header': ?header,
      'ruleSearch': <String, dynamic>{
        'bookList': '.result',
        'name': 'h3 a@text',
        'author': '.author@text',
        'bookUrl': 'h3 a@href',
      },
    });

void main() {
  group('书源 header @js', () {
    test('@js 返回 JSON 对象并接入实际请求头', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': _searchHtml,
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
        jsEvaluator: const JsInterpreterEvaluator(),
      );
      final source = _sourceWithHeader(
        '@js:({"User-Agent": "UA-" + String(result), '
        '"Referer": baseUrl})',
      );

      final books = await parser.search(source, 'abc');

      expect(books.single.name, '示例书籍');
      final request = http.requests.single;
      expect(request.headers['User-Agent'], 'UA-');
      expect(
        request.headers['Referer'],
        'https://example.test/search?q=abc&page=1',
      );
    });

    test('<js> 包裹形式等价可用', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': _searchHtml,
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
        jsEvaluator: const JsInterpreterEvaluator(),
      );
      final source = _sourceWithHeader(
        '<js>({"X-Token": "token-" + "1"})</js>',
      );

      await parser.search(source, 'abc');

      expect(http.requests.single.headers['X-Token'], 'token-1');
    });

    test('普通 JSON header 原样保留，不依赖 JS 求值器', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': _searchHtml,
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );
      final source = _sourceWithHeader(
        '{"User-Agent":"UA","Referer":"https://example.test/"}',
      );

      await parser.search(source, 'abc');

      expect(http.requests.single.headers['User-Agent'], 'UA');
      expect(http.requests.single.headers['Referer'], 'https://example.test/');
    });

    test('未注入 JsEvaluator 时 header @js 报能力缺失', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': _searchHtml,
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
      );
      final source = _sourceWithHeader('@js:({"User-Agent": "UA"})');

      final error = await captureParserException(
        () => parser.search(source, 'abc'),
      );

      expect(error.field, 'header');
      expect(error.outcome, RuleOutcome.capabilityUnsupported);
      expect(http.requests, isEmpty);
    });

    test('JS 脚本未返回 JSON 对象时报格式错误', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': _searchHtml,
      });
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: http,
        jsEvaluator: const JsInterpreterEvaluator(),
      );
      final source = _sourceWithHeader('@js:"not-an-object"');

      final error = await captureParserException(
        () => parser.search(source, 'abc'),
      );

      expect(error.field, 'header');
      expect(http.requests, isEmpty);
    });
  });
}
