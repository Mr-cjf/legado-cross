import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';

void main() {
  const evaluator = JsInterpreterEvaluator();

  test('执行 @js 脚本：result 注入与字符串结果', () async {
    final result = await evaluator.evaluate(
      'result.split(",").join("|")',
      content: 'a,b,c',
      context: const RuleContext(baseUrl: 'https://example.test/'),
    );
    expect(result.values, <String>['a|b|c']);
    expect(result.diagnostics, isEmpty);
    expect(result.outcome, RuleOutcome.matched);
  });

  test('java.log 桥接收集日志', () async {
    final result = await evaluator.evaluate(
      'java.log("a", 1); result + "!"',
      content: 'x',
      context: const RuleContext(),
    );
    expect(result.values, <String>['x!']);
    expect(result.logs, <String>['a 1']);
  });

  test('模板 {{}} 按 JS 表达式求值', () async {
    final result = await evaluator.evaluate(
      '{{1 + 2}}',
      content: 'ignored',
      context: const RuleContext(baseUrl: 'https://example.test/'),
      asTemplate: true,
    );
    expect(result.values, <String>['3']);
  });

  test('返回 JSON 对象时序列化为 JSON 文本', () async {
    final result = await evaluator.evaluate(
      'var h = {"User-Agent": "UA", "X-Base": baseUrl}; h',
      context: const RuleContext(baseUrl: 'https://example.test/'),
    );
    expect(result.values, <String>[
      '{"User-Agent":"UA","X-Base":"https://example.test/"}',
    ]);
  });

  test('顶层 return 脚本按 Legado 语义兼容执行', () async {
    final result = await evaluator.evaluate(
      'if (result === "a") { return "hit"; }\nreturn "miss";',
      content: 'a',
      context: const RuleContext(),
    );
    expect(result.values, <String>['hit']);
  });

  test('语法错误返回 E_JS_EXCEPTION 诊断', () async {
    final result = await evaluator.evaluate(
      'var x = ;',
      context: const RuleContext(),
    );
    expect(result.values, isEmpty);
    expect(
      result.diagnostics.map((d) => d.code),
      contains(RuleDiagnosticCode.jsException),
    );
    expect(result.outcome, RuleOutcome.executionError);
  });

  test('引用未实现宿主能力时返回诊断而非抛出', () async {
    final result = await evaluator.evaluate(
      'java.ajax("https://example.test")',
      context: const RuleContext(),
    );
    expect(result.values, isEmpty);
    expect(result.diagnostics, isNotEmpty);
  });
}
