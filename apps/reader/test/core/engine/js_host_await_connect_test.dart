/// 旧式同步宿主写法自动 `await` 注入测试：`java.connect` 成员链、
/// `java.startBrowserAwait` 与既有 `java.ajax` 回归。
///
/// 所有域名均为公网 IP 占位地址，不含真实书源。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_web_view.dart';
import 'package:legado_cross/core/engine/js_host_await.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';

import '../parser/parser_test_support.dart';

const String _host = 'https://93.184.216.34';

/// 浏览器人机验证 fake 宿主：按事件顺序记录调用，可延迟完成。
class _RecordingAwaitHost implements SourceWebView, SourceBrowserAwaitHost {
  _RecordingAwaitHost(this.events, {this.gate});

  final List<String> events;
  final Completer<void>? gate;
  int openCalls = 0;

  @override
  bool get isSupported => true;

  @override
  bool get supportsBrowserAwait => true;

  @override
  Future<SourceWebViewResult> render(SourceWebViewRequest request) {
    throw UnimplementedError();
  }

  @override
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  ) async {
    openCalls++;
    events.add('host-start');
    final pending = gate;
    if (pending != null) await pending.future;
    events.add('host-done');
    return const SourceBrowserAwaitResult(cookieHeader: 'token=abc');
  }

  @override
  void cancelBrowserAwait() {}

  @override
  void close() {}
}

void main() {
  group('adaptLegacyHostExpression：java.connect / startBrowserAwait', () {
    test('connect 成员链改写为 (await java.connect(...)).成员', () {
      expect(
        adaptLegacyHostExpression(
          "var html = java.connect(baseUrl + '/so').getBody();",
        ),
        "var html = (await java.connect(baseUrl + '/so')).getBody();",
      );
      expect(
        adaptLegacyHostExpression('java.connect(url).body'),
        '(await java.connect(url)).body',
      );
      expect(
        adaptLegacyHostExpression('java.connect(url);'),
        'await java.connect(url);',
      );
    });

    test('startBrowserAwait 语句注入 await，成员链同样保留语义', () {
      expect(
        adaptLegacyHostExpression("java.startBrowserAwait(url, '人机验证');"),
        "await java.startBrowserAwait(url, '人机验证');",
      );
      expect(
        adaptLegacyHostExpression('java.startBrowserAwait(url).then(x)'),
        '(await java.startBrowserAwait(url)).then(x)',
      );
    });

    test('已有显式 await 的写法原样保留（不重复注入）', () {
      const explicit = '(await java.connect(url)).getBody()';
      expect(adaptLegacyHostExpression(explicit), explicit);
      expect(
        adaptLegacyHostExpression('await java.startBrowserAwait(url, "x");'),
        'await java.startBrowserAwait(url, "x");',
      );
      expect(
        adaptLegacyHostExpression('JSON.parse(await java.ajax(url))'),
        'JSON.parse(await java.ajax(url))',
      );
    });

    test('java.ajax 既有行为不变', () {
      expect(
        adaptLegacyHostExpression('JSON.parse(java.ajax(url))'),
        'JSON.parse(await java.ajax(url))',
      );
      expect(
        adaptLegacyHostExpression('String(java.ajax(url))'),
        'String(await java.ajax(url))',
      );
      expect(
        adaptLegacyHostExpression('var a = java.ajax(url);\nJSON.stringify(a)'),
        'var a = await java.ajax(url);\nJSON.stringify(a)',
      );
    });

    test('多声明 var 只对含 java.ajax 的声明器注入 await', () {
      // 真机 `#87 折趣书屋@游客` 形态：source.key 与 java.ajax 写在同一条
      // 多声明 var 里，逐声明器注入 await。
      expect(
        adaptLegacyHostExpression(
          'var su = source.key, url = su + "/menu.html", '
          'html = java.ajax(url);\nhtml;',
        ),
        'var su = source.key, url = su + "/menu.html", '
        'html = await java.ajax(url);\nhtml;',
      );
      // 一条语句里多个含 java.ajax 的声明器各自注入。
      expect(
        adaptLegacyHostExpression(
          'var a = java.ajax(u1), b = java.ajax(u2);\n'
          'JSON.stringify([a, b])',
        ),
        'var a = await java.ajax(u1), b = await java.ajax(u2);\n'
        'JSON.stringify([a, b])',
      );
      // 没有宿主调用的多声明 var 原样保留。
      const plain = 'var su = source.key, url = su + "/menu.html";\nurl;';
      expect(adaptLegacyHostExpression(plain), plain);
      // 已有显式 await 的多声明 var 不重复注入。
      const explicit =
          'var a = 1, b = await java.ajax(u);\nJSON.stringify([a, b])';
      expect(adaptLegacyHostExpression(explicit), explicit);
    });

    test('字符串与注释中的同名文本不被改写', () {
      const source =
          '// java.connect(url).getBody()\n'
          "var s = 'java.connect(url).getBody()';\n"
          'java.connect(url);';
      const expected =
          '// java.connect(url).getBody()\n'
          "var s = 'java.connect(url).getBody()';\n"
          'await java.connect(url);';
      expect(adaptLegacyHostExpression(source), expected);
    });

    test('非 async 顶层 IIFE 可安全转换并注入 await', () {
      expect(
        adaptLegacyHostExpression(
          '(function(){ var html = java.connect(url).getBody();'
          ' return html; })();',
        ),
        '(async function(){ var html = (await java.connect(url)).getBody();'
        ' return html; })();',
      );
    });

    test('前置语句 + 末尾同步 IIFE 仍可转换，前置语句原样保留', () {
      expect(
        adaptLegacyHostExpression(
          "java.longToast('start');\n"
          '(function(){ var html = java.connect(url).getBody();'
          ' return html; })();',
        ),
        "java.longToast('start');\n"
        '(async function(){ var html = (await java.connect(url)).getBody();'
        ' return html; })();',
      );
    });

    test('嵌套非 async 函数内不改写（fail-closed）', () {
      const source =
          'var f = function(){ return java.connect(url).getBody(); };\n'
          'java.connect(url);';
      expect(
        adaptLegacyHostExpression(source),
        'var f = function(){ return java.connect(url).getBody(); };\n'
        'await java.connect(url);',
      );
    });
  });

  group('evaluator：同步写法与显式 await', () {
    test('同步写法 java.connect(...).getBody() 经自动 await 取值', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        '$_host/so': '<html><body>ok</body></html>',
      });
      final evaluator = JsInterpreterEvaluator(
        httpClient: http,
        enableToast: true,
      );

      final result = await evaluator.evaluate(
        'var html = java.connect("$_host/so").getBody();\n'
        'html;',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['<html><body>ok</body></html>']);
    });

    test('同步写法 startBrowserAwait 在宿主完成后才继续后续语句', () async {
      final events = <String>[];
      final gate = Completer<void>();
      final host = _RecordingAwaitHost(events, gate: gate);
      final evaluator = JsInterpreterEvaluator(
        webView: host,
        enableToast: true,
        onToast: (message, {long}) => events.add('toast:$message'),
      );

      final pending = evaluator.evaluate(
        "java.longToast('before');\n"
        "java.startBrowserAwait('$_host/verify', '人机验证');\n"
        "java.longToast('after');\n"
        "'done';",
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );
      await Future<void>.delayed(Duration.zero);
      expect(host.openCalls, 1);
      expect(events, <String>['toast:before', 'host-start']);

      gate.complete();
      final result = await pending;

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['done']);
      expect(events, <String>[
        'toast:before',
        'host-start',
        'host-done',
        'toast:after',
      ]);
    });

    test('显式 await 写法仍工作', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        '$_host/so': 'explicit-ok',
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);

      final result = await evaluator.evaluate(
        'var html = (await java.connect("$_host/so")).getBody();\nhtml;',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['explicit-ok']);
    });

    test('java.ajax 回归仍通过自动 await', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        '$_host/ajax': 'ajax-ok',
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);

      final result = await evaluator.evaluate(
        'String(java.ajax("$_host/ajax"))',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ajax-ok']);
    });

    test('多声明 var 中的 java.ajax 得到 HTML 文本而不是 Promise', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        '$_host/menu.html': '<html>menu</html>',
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);

      final result = await evaluator.evaluate(
        'var su = source.key, url = su + "/menu.html", '
        'html = java.ajax(url), tail = html + "!";\n'
        'tail;',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['<html>menu</html>!']);
    });

    test('前置 longToast 语句 + 同步 IIFE 经自动 await 取值', () async {
      final events = <String>[];
      final http = FakeSourceHttpClient(<String, Object>{
        '$_host/so': 'iife-ok',
      });
      final evaluator = JsInterpreterEvaluator(
        httpClient: http,
        enableToast: true,
        onToast: (message, {long}) => events.add('toast:$message'),
      );

      final result = await evaluator.evaluate(
        "java.longToast('start');\n"
        '(function(){ var html = java.connect("$_host/so").getBody();'
        ' return html; })();',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['iife-ok']);
      expect(events, <String>['toast:start']);
    });
  });
}
