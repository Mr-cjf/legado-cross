/// 书源外部 jsLib URL（JSON 映射）的拉取与内联。
///
/// 覆盖：
/// - JSON 映射中的 http(s) URL 经受限 HTTP 路径拉取并内联为库源码，库函数
///   可在 `@js` / `<js>` / `{{}}` 求值中直接调用；
/// - 拉取结果随解释器缓存条目复用，第二次求值不重复拉取；
/// - 拉取失败（非 2xx / 传输异常）时不注入、给脱敏诊断且不抛出；
/// - 非 http(s) URL（`file:` / `data:` / 协议相对）仍拒绝且不发任何请求；
/// - 缺少 HTTP 客户端或来源基址不可校验时不拉取并给出能力诊断；
/// - 多个 URL 按出现顺序拼接；URL 个数超限时拒绝。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';

/// 公网形态的书源基址与 jsLib 地址：通过静态公网校验且无需 DNS。
const String _base = 'https://libs.example.com';
const String _libUrl = 'https://cdn.example.com/lib.js';

/// 离线 fake HTTP 客户端：记录请求并按 URL 返回固定响应/异常。
class _StubHttpClient implements SourceHttpClient {
  _StubHttpClient(this.routes);

  final Map<String, Object> routes;
  final List<SourceRequest> requests = <SourceRequest>[];

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    requests.add(request);
    final entry = routes[request.url];
    if (entry == null) {
      return SourceResponse(
        url: request.url,
        statusCode: 404,
        body: 'not found',
      );
    }
    if (entry is Exception || entry is Error) {
      throw entry;
    }
    return SourceResponse(
      url: request.url,
      statusCode: 200,
      body: entry as String,
    );
  }

  @override
  void close() {}
}

RuleContext _context(String jsLib) => RuleContext(
  baseUrl: '$_base/',
  sourceUrl: _base,
  sourceKey: 'source-ext-lib',
  jsLib: jsLib,
);

void main() {
  group('外部 jsLib URL（JSON 映射）', () {
    test('拉取 http(s) URL 并内联，求值可调用库函数', () async {
      final http = _StubHttpClient(<String, Object>{
        _libUrl: "function foo(){return 'ok';}",
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        'foo()',
        context: _context('{"lib":"$_libUrl"}'),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ok']);
      expect(http.requests.map((request) => request.url), <String>[_libUrl]);
      expect(http.requests.single.method, 'GET');
    });

    test('二次求值不重复拉取（缓存条目复用）', () async {
      final http = _StubHttpClient(<String, Object>{
        _libUrl: "function foo(){return 'ok';}",
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final context = _context('{"lib":"$_libUrl"}');

      final first = await evaluator.evaluate('foo()', context: context);
      expect(first.diagnostics, isEmpty);
      expect(first.values, <String>['ok']);
      expect(http.requests, hasLength(1));

      final second = await evaluator.evaluate('foo()', context: context);
      expect(second.diagnostics, isEmpty);
      expect(second.values, <String>['ok']);
      expect(http.requests, hasLength(1));
    });

    test('URL 拉取失败（非 2xx）给出可读诊断且不抛出、不注入', () async {
      final http = _StubHttpClient(<String, Object>{});
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        '"ok"',
        context: _context('{"lib":"$_libUrl"}'),
      );

      expect(result.values, <String>['ok']);
      final diagnostic = result.diagnostics.single;
      expect(diagnostic.code, RuleDiagnosticCode.http);
      expect(diagnostic.message, contains('外部 URL 拉取失败'));
      expect(diagnostic.message, contains('未注入全局函数库'));
      expect(diagnostic.message, isNot(contains('cdn.example.com')));
      expect(http.requests, hasLength(1));
    });

    test('URL 传输异常给出可读诊断且不抛出', () async {
      final http = _StubHttpClient(<String, Object>{
        _libUrl: Exception('boom'),
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        '"ok"',
        context: _context('{"lib":"$_libUrl"}'),
      );

      expect(result.values, <String>['ok']);
      final diagnostic = result.diagnostics.single;
      expect(diagnostic.code, RuleDiagnosticCode.http);
      expect(diagnostic.message, contains('外部 URL 拉取失败'));
      expect(diagnostic.message, isNot(contains('cdn.example.com')));
    });

    test('非 http(s) URL（file: / data: / 协议相对）仍拒绝且不发请求', () async {
      for (final url in <String>[
        'file:///etc/passwd',
        'data:text/javascript,function%20f(){}',
        '//cdn.example.com/lib.js',
      ]) {
        final http = _StubHttpClient(<String, Object>{});
        final evaluator = JsInterpreterEvaluator(httpClient: http);
        final result = await evaluator.evaluate(
          '"ok"',
          context: _context('{"lib":"$url"}'),
        );

        expect(result.values, <String>['ok'], reason: url);
        final diagnostic = result.diagnostics.single;
        expect(
          diagnostic.code,
          RuleDiagnosticCode.capabilityUnsupported,
          reason: url,
        );
        expect(diagnostic.message, contains('外部 jsLib URL 不支持'), reason: url);
        expect(diagnostic.message, isNot(contains('cdn.example.com')));
        expect(http.requests, isEmpty, reason: url);
      }
    });

    test('缺少 HTTP 客户端时不拉取并给出能力诊断', () async {
      const evaluator = JsInterpreterEvaluator();
      final result = await evaluator.evaluate(
        '"ok"',
        context: _context('{"lib":"$_libUrl"}'),
      );

      expect(result.values, <String>['ok']);
      final diagnostic = result.diagnostics.single;
      expect(diagnostic.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostic.message, contains('外部 URL 无法拉取'));
      expect(diagnostic.message, isNot(contains('cdn.example.com')));
    });

    test('多个 URL 按出现顺序拼接，两个库函数均可调用', () async {
      const firstUrl = 'https://cdn.example.com/first.js';
      const secondUrl = 'https://cdn.example.com/second.js';
      final http = _StubHttpClient(<String, Object>{
        firstUrl: "function foo(){return 'a';}",
        secondUrl: "function bar(){return 'b';}",
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        'foo() + bar()',
        context: _context('{"first":"$firstUrl","second":"$secondUrl"}'),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ab']);
      expect(http.requests.map((request) => request.url), <String>[
        firstUrl,
        secondUrl,
      ]);
    });

    test('URL 个数超出上限时拒绝且不发请求', () async {
      final http = _StubHttpClient(<String, Object>{});
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final urls = <String>[
        for (var i = 0; i <= JsInterpreterEvaluator.maxExternalJsLibUrls; i++)
          '"https://cdn.example.com/lib$i.js"',
      ];
      final result = await evaluator.evaluate(
        '"ok"',
        context: _context('{"libs":[${urls.join(',')}]}'),
      );

      expect(result.values, <String>['ok']);
      final diagnostic = result.diagnostics.single;
      expect(diagnostic.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostic.message, contains('数量超出上限'));
      expect(http.requests, isEmpty);
    });
  });
}
