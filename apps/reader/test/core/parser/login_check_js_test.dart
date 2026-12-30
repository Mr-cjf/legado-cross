import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/login_check_js.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _requestUrl = 'https://example.test/search?q=abc&page=1';
const String _originalHtml =
    '<div class="result"><h3><a href="/book/1">原书名</a></h3></div>';

BookSource _sourceWithLoginCheckJs(String script) => BookSource.fromJson(
  <String, dynamic>{
    'bookSourceUrl': 'https://example.test',
    'bookSourceName': '测试源',
    'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
    'loginCheckJs': script,
    'ruleSearch': <String, dynamic>{
      'bookList': '.result',
      'name': 'h3 a@text',
      'bookUrl': 'h3 a@href',
    },
  },
);

SourceParser _parser(FakeSourceHttpClient http) => SourceParser(
  ruleEngine: DefaultRuleEngine(),
  httpClient: http,
  jsEvaluator: const JsInterpreterEvaluator(),
);

void main() {
  group('rewriteLoginCheckMembers', () {
    test('把 result.body() / result.url() 改写为属性访问', () {
      expect(rewriteLoginCheckMembers('result.body()'), 'result.body');
      expect(
        rewriteLoginCheckMembers('var b = result . body ( );'),
        'var b = result.body;',
      );
      expect(
        rewriteLoginCheckMembers('result.url()+result.url()'),
        'result.url+result.url',
      );
    });

    test('字符串、注释、属性访问与其它成员原样保留', () {
      expect(
        rewriteLoginCheckMembers('var s = "result.body()";'),
        'var s = "result.body()";',
      );
      expect(
        rewriteLoginCheckMembers("var s = 'result.url()';"),
        "var s = 'result.url()';",
      );
      expect(
        rewriteLoginCheckMembers('// result.body()'),
        '// result.body()',
      );
      expect(
        rewriteLoginCheckMembers('/* result.url() */'),
        '/* result.url() */',
      );
      expect(rewriteLoginCheckMembers('x.result.body()'), 'x.result.body()');
      expect(rewriteLoginCheckMembers('result.statusCode()'), 'result.statusCode()');
      expect(rewriteLoginCheckMembers('myresult.body()'), 'myresult.body()');
    });
  });

  group('decodeLoginCheckJsOutcome', () {
    test('解析 original / text / response 信封', () {
      final original = decodeLoginCheckJsOutcome(<String>['{"kind":"original"}']);
      expect(original, isNotNull);
      expect(original!.isEmpty, isTrue);

      final text = decodeLoginCheckJsOutcome(<String>[
        '{"kind":"text","body":"新正文"}',
      ]);
      expect(text!.body, '新正文');
      expect(text.url, isNull);

      final response = decodeLoginCheckJsOutcome(<String>[
        jsonEncode(<String, Object?>{
          'kind': 'response',
          'body': '新正文',
          'url': 'https://example.test/new',
          'statusCode': 201,
          'contentType': 'text/html',
          'charset': 'utf-8',
        }),
      ]);
      expect(response!.body, '新正文');
      expect(response.url, 'https://example.test/new');
      expect(response.statusCode, 201);
      expect(response.contentType, 'text/html');
      expect(response.charset, 'utf-8');
    });

    test('无值、非法 JSON、未知 kind 返回 null', () {
      expect(decodeLoginCheckJsOutcome(<String>[]), isNull);
      expect(decodeLoginCheckJsOutcome(<String>['not json']), isNull);
      expect(decodeLoginCheckJsOutcome(<String>['[]']), isNull);
      expect(decodeLoginCheckJsOutcome(<String>['{"kind":"weird"}']), isNull);
      expect(decodeLoginCheckJsOutcome(<String>['{"kind":"text"}']), isNull);
    });
  });

  group('SourceParser loginCheckJs（真实 JsInterpreterEvaluator 执行）', () {
    test('脚本替换 result 的正文与 URL 后参与后续规则解析', () async {
      final http = FakeSourceHttpClient(<String, Object>{_requestUrl: _originalHtml});
      final source = _sourceWithLoginCheckJs('''
result = {
  body: '<div class="result"><h3><a href="/book/2">改写书名</a></h3></div>',
  url: result.url()
};
''');

      final books = await _parser(http).search(source, 'abc');

      expect(books.single.name, '改写书名');
      expect(books.single.bookUrl, 'https://example.test/book/2');
    });

    test('脚本用 return 返回字符串时仅替换正文', () async {
      final http = FakeSourceHttpClient(<String, Object>{_requestUrl: _originalHtml});
      final source = _sourceWithLoginCheckJs('''
return '<div class="result"><h3><a href="/book/3">返回书名</a></h3></div>';
''');

      final books = await _parser(http).search(source, 'abc');

      expect(books.single.name, '返回书名');
      expect(books.single.bookUrl, 'https://example.test/book/3');
    });

    test('脚本抛异常时降级为原响应，解析继续', () async {
      final http = FakeSourceHttpClient(<String, Object>{_requestUrl: _originalHtml});
      final source = _sourceWithLoginCheckJs('if (!cookie) throw new Error("未登录");');

      final books = await _parser(http).search(source, 'abc');

      expect(books.single.name, '原书名');
    });

    test('脚本未修改响应时保持原响应', () async {
      final http = FakeSourceHttpClient(<String, Object>{_requestUrl: _originalHtml});
      final source = _sourceWithLoginCheckJs('var b = result.body();');

      final books = await _parser(http).search(source, 'abc');

      expect(books.single.name, '原书名');
    });
  });
}
