import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/login_check_js.dart';
import 'package:legado_cross/core/parser/parser.dart';
import 'package:legado_cross/core/services/source_operation_log.dart';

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

/// 直接执行包裹后的 `loginCheckJs` 脚本并解析信封。
Future<LoginCheckJsOutcome?> _runLoginCheckScript(
  String script, {
  required String url,
  int statusCode = 200,
  Map<String, String> headers = const <String, String>{},
  SourceHttpClient? httpClient,
  String sourceUrl = 'https://example.test',
}) async {
  final evaluator = JsInterpreterEvaluator(httpClient: httpClient);
  final result = await evaluator.evaluate(
    buildLoginCheckJsScript(
      script: script,
      url: url,
      statusCode: statusCode,
      headers: headers,
    ),
    content: _originalHtml,
    context: RuleContext(baseUrl: sourceUrl, sourceUrl: sourceUrl),
  );
  return decodeLoginCheckJsOutcome(result.values);
}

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

    test('把 code() / isSuccessful() / message() / headers() 改写为属性或辅助函数', () {
      expect(rewriteLoginCheckMembers('result.code()'), 'result.statusCode');
      expect(rewriteLoginCheckMembers('result.code'), 'result.statusCode');
      expect(rewriteLoginCheckMembers('result.code() === 200'), 'result.statusCode === 200');
      expect(
        rewriteLoginCheckMembers('result.isSuccessful()'),
        '__loginSuccess(result)',
      );
      expect(
        rewriteLoginCheckMembers('result.isSuccessful'),
        '__loginSuccess(result)',
      );
      expect(
        rewriteLoginCheckMembers('result.message()'),
        '__loginMessage(result)',
      );
      expect(rewriteLoginCheckMembers('result.headers()'), 'result.headers');
      expect(rewriteLoginCheckMembers('result.headers()["a"]'), 'result.headers["a"]');
      // 赋值形态不改写成函数调用。
      expect(
        rewriteLoginCheckMembers('result.isSuccessful = true'),
        'result.isSuccessful = true',
      );
      expect(
        rewriteLoginCheckMembers('result.message = "x"'),
        'result.message = "x"',
      );
      // 非空参调用形态语义无法确证，保守不改写。
      expect(rewriteLoginCheckMembers('result.body(1)'), 'result.body(1)');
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

  group('buildLoginCheckJsScript 信封（真实 JsInterpreterEvaluator 执行）', () {
    test('isSuccessful() 与 code() 在 199/200/299/300 边界上的判定', () async {
      for (final entry in <int, bool>{
        199: false,
        200: true,
        299: true,
        300: false,
      }.entries) {
        final outcome = await _runLoginCheckScript(
          'return result.code() + "|" + result.isSuccessful();',
          url: _requestUrl,
          statusCode: entry.key,
        );
        expect(
          outcome!.body,
          '${entry.key}|${entry.value}',
          reason: 'statusCode=${entry.key}',
        );
      }
    });

    test('headers() 读值：可读取传入的公开响应头', () async {
      final outcome = await _runLoginCheckScript(
        'return result.headers()["content-type"] + "|" + result.headers()["content-length"];',
        url: _requestUrl,
        headers: const <String, String>{
          'content-type': 'text/html',
          'content-length': '42',
        },
      );

      expect(outcome!.body, 'text/html|42');
    });

    test('脚本改写 result.headers 后信封回传 response.headers', () async {
      final outcome = await _runLoginCheckScript(
        'result.headers = {"content-type": "application/json"};\n'
        'result.body = "{\\"ok\\":true}";',
        url: _requestUrl,
        headers: const <String, String>{'content-type': 'text/html'},
      );

      expect(outcome!.body, '{"ok":true}');
      expect(outcome.url, _requestUrl);
      expect(outcome.headers, <String, String>{
        'content-type': 'application/json',
      });
    });

    test('java.connect 响应对象替换 result 后 isSuccessful()/code() 判定正确', () async {
      const apiUrl = 'https://93.184.216.34/api';
      final http = FakeSourceHttpClient(<String, Object>{
        apiUrl: const SourceResponse(
          url: apiUrl,
          statusCode: 404,
          body: 'missing',
        ),
      });

      final outcome = await _runLoginCheckScript(
        'result = await java.connect("$apiUrl");\n'
        'return result.isSuccessful() + "|" + result.code();',
        url: _requestUrl,
        httpClient: http,
        sourceUrl: 'https://93.184.216.34',
      );

      expect(outcome!.body, 'false|404');
    });

    test('java.connect 响应对象整体替换 result 时信封回传其状态码与正文', () async {
      const apiUrl = 'https://93.184.216.34/api';
      final http = FakeSourceHttpClient(<String, Object>{
        apiUrl: const SourceResponse(
          url: apiUrl,
          statusCode: 201,
          body: '{"ok":true}',
        ),
      });

      final outcome = await _runLoginCheckScript(
        'result = await java.connect("$apiUrl");',
        url: _requestUrl,
        httpClient: http,
        sourceUrl: 'https://93.184.216.34',
      );

      expect(outcome!.statusCode, 201);
      expect(outcome.body, '{"ok":true}');
      expect(outcome.url, apiUrl);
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

    test('401 响应交给脚本改写状态码与正文后解析继续', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _requestUrl: const SourceResponse(
          url: _requestUrl,
          statusCode: 401,
          body: '<div class="result"><h3><a href="/login">请先登录</a></h3></div>',
        ),
      });
      final source = _sourceWithLoginCheckJs('''
result.body = '<div class="result"><h3><a href="/book/4">登录后书名</a></h3></div>';
result.statusCode = 200;
''');

      final books = await _parser(http).search(source, 'abc');

      expect(books.single.name, '登录后书名');
      expect(books.single.bookUrl, 'https://example.test/book/4');
    });

    test('脚本抛异常时降级为原响应并记录固定诊断码', () async {
      final log = SourceOperationLog();
      final http = FakeSourceHttpClient(<String, Object>{
        _requestUrl: const SourceResponse(
          url: _requestUrl,
          statusCode: 401,
          body: _originalHtml,
        ),
      });
      final source = _sourceWithLoginCheckJs('throw new Error("未登录");');

      final error = await captureParserException(
        () => log.run('搜索', () => _parser(http).search(source, 'abc')),
      );

      expect(error.kind, ParserErrorKind.http);
      expect(error.statusCode, 401);
      expect(error.diagnostic?.reasonCode, loginCheckFailedCode);
      expect(log.lines().join('\n'), contains(loginCheckFailedCode));
      log.dispose();
    });
  });
}
