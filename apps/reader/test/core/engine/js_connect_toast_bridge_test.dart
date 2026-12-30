/// `java.connect` 响应对象（属性 + 方法）与 `java.toast` / `java.longToast`
/// 注入测试。
///
/// 覆盖：
/// - `java.connect(url)` 同时提供 `getBody()` 方法与既有 `.body` 属性，
///   `.statusCode` / `.url` / `.contentType` / `.charset` 保持可读；
/// - `code()` / `isSuccessful()` / `toString()` 与非 2xx 响应；
/// - `onToast` 回调捕获 `toast`（long=false）与 `longToast`（long=true）；
/// - 未提供回调时默认不注入（既有默认注入表不变）；
/// - `enableToast` 开启 no-op 桥后脚本调用不报错。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';

import '../parser/parser_test_support.dart';

/// 公网 IP 字面量：HTTP 桥静态校验通过且不下发 DNS 解析。
const String _sourceUrl = 'https://93.184.216.34';
const String _apiUrl = 'https://93.184.216.34/api';

RuleContext _context() =>
    const RuleContext(baseUrl: _sourceUrl, sourceUrl: _sourceUrl);

void main() {
  group('java.connect 响应对象（属性 + 方法）', () {
    test('getBody() 与 .body 属性共存，属性访问保持可读', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _apiUrl: const SourceResponse(
          url: _apiUrl,
          statusCode: 200,
          body: '{"ok":true}',
          headers: <String, String>{
            'content-type': 'application/json',
            'set-cookie': 'sid=secret',
          },
          contentType: 'application/json',
          charset: 'utf-8',
        ),
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);

      final result = await evaluator.evaluate(
        '(async () => {'
        '  const r = await java.connect("$_apiUrl");'
        '  return ['
        '    r.getBody(), r.body, String(r.statusCode), r.url, r.code(),'
        '    r.isSuccessful(), r.contentType, r.charset,'
        '    r.headers["content-type"],'
        '    r.headers["set-cookie"] === undefined ? "no-secret" : "leak"'
        '  ].join("|");'
        '})()',
        context: _context(),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>[
        '{"ok":true}|{"ok":true}|200|$_apiUrl|200|true|'
            'application/json|utf-8|application/json|no-secret',
      ]);
      expect(http.requests, hasLength(1));
    });

    test('toString() 返回正文，isSuccessful() 对非 2xx 为 false', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _apiUrl: const SourceResponse(
          url: _apiUrl,
          statusCode: 404,
          body: 'missing',
        ),
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);

      final result = await evaluator.evaluate(
        '(async () => {'
        '  const r = await java.connect("$_apiUrl");'
        '  return [r.toString(), String(r.code()), r.isSuccessful()].join("|");'
        '})()',
        context: _context(),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['missing|404|false']);
    });
  });

  group('java.toast / java.longToast 注入', () {
    test('onToast 回调捕获 toast（long=false）与 longToast（long=true）', () async {
      final calls = <String>[];
      final evaluator = JsInterpreterEvaluator(
        onToast: (String message, {bool? long}) {
          calls.add('$message|${long ?? false}');
        },
      );

      final result = await evaluator.evaluate(
        'java.toast("普通"); java.longToast("长提示"); "done"',
        context: _context(),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['done']);
      expect(calls, <String>['普通|false', '长提示|true']);
    });

    test('非字符串实参被静默丢弃，不产生诊断', () async {
      final calls = <String>[];
      final evaluator = JsInterpreterEvaluator(
        onToast: (String message, {bool? long}) {
          calls.add(message);
        },
      );

      final result = await evaluator.evaluate(
        'java.longToast(123); java.toast(); java.longToast("ok")',
        context: _context(),
      );

      expect(result.diagnostics, isEmpty);
      expect(calls, <String>['ok']);
    });

    test('默认环境不注入 toast/longToast（既有注入表不变）', () async {
      const evaluator = JsInterpreterEvaluator();

      final result = await evaluator.evaluate(
        'typeof java.toast + "|" + typeof java.longToast',
        context: _context(),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['undefined|undefined']);
    });

    test('enableToast 开启 no-op 桥后调用不报错', () async {
      const evaluator = JsInterpreterEvaluator(enableToast: true);

      final result = await evaluator.evaluate(
        'java.toast("x"); java.longToast("y"); "ok"',
        context: _context(),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ok']);
    });
  });
}
