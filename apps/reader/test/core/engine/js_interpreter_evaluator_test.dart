import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/js_execution_context.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/engine/js_rule_variables.dart';
import 'package:legado_cross/core/parser/parser.dart';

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

  test('execution 预算到期映射为 E_TIMEOUT（可重试）', () async {
    const timeoutEvaluator = JsInterpreterEvaluator();
    final execution = timeoutEvaluator.beginExecution(
      budget: const Duration(milliseconds: 50),
    );
    addTearDown(execution.dispose);
    final result = await timeoutEvaluator.evaluateWithExecution(
      '(async () => { await new Promise(() => {}); })()',
      context: const RuleContext(baseUrl: 'https://example.test/'),
      execution: execution,
    );
    final codes = result.diagnostics.map((d) => d.code).toList();
    expect(codes, contains(RuleDiagnosticCode.timeout));
    final primary = result.diagnostics.last;
    expect(primary.code, RuleDiagnosticCode.timeout);
    expect(result.outcome, RuleOutcome.timeout);
    expect(
      isRetryableParserError(
        ParserException.fromDiagnostic(
          diagnostic: primary,
          phase: 'explore',
          field: 'exploreUrl',
        ),
      ),
      isTrue,
    );
  });

  test('execution 停止时保留已收集的宿主诊断且超时诊断置末（可重试）', () async {
    // 预算给足，先等待脚本真正执行到 java.put 标记（此前的 base64Encode
    // 非法实参已收集宿主诊断），再确定性触发预算到期停止：避免墙钟预算在
    // 慢机上先于脚本启动到期，导致断言依赖时序。
    final variables = JsRuleVariables();
    final evaluator = JsInterpreterEvaluator(ruleVariables: variables);
    final execution = evaluator.beginExecution(
      budget: const Duration(seconds: 30),
    );
    addTearDown(execution.dispose);
    final pending = evaluator.evaluateWithExecution(
      '(async () => {'
      '  java.base64Encode(123);'
      '  java.put("ready", "1");'
      '  await new Promise(() => {});'
      '})()',
      context: const RuleContext(
        baseUrl: 'https://example.test/',
        sourceKey: 'source-a',
      ),
      execution: execution,
    );
    final wait = Stopwatch()..start();
    while (!variables.snapshotFor('source-a').containsKey('ready') &&
        wait.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(
      variables.snapshotFor('source-a').containsKey('ready'),
      isTrue,
      reason: '脚本应在预算内执行到 java.put 标记',
    );
    execution.cancel(JsStopReason.deadlineExceeded);
    final result = await pending;
    final codes = result.diagnostics.map((d) => d.code).toList();
    // 已收集的宿主诊断（base64Encode 非法实参）不因 execution 停止而丢失，
    // 且超时诊断作为主诊断置末。
    expect(codes, <String>[
      RuleDiagnosticCode.jsException,
      RuleDiagnosticCode.timeout,
    ]);
    final primary = result.diagnostics.last;
    expect(primary.code, RuleDiagnosticCode.timeout);
    expect(result.outcome, RuleOutcome.timeout);
    expect(
      isRetryableParserError(
        ParserException.fromDiagnostic(
          diagnostic: primary,
          phase: 'explore',
          field: 'exploreUrl',
        ),
      ),
      isTrue,
    );
  });

  test('execution 显式取消映射为 E_CANCELLED（不可重试）', () async {
    const cancelledEvaluator = JsInterpreterEvaluator();
    final execution = cancelledEvaluator.beginExecution();
    addTearDown(execution.dispose);
    execution.cancel(JsStopReason.cancelled);
    final result = await cancelledEvaluator.evaluateWithExecution(
      'result',
      context: const RuleContext(),
      execution: execution,
    );
    expect(result.diagnostics.last.code, RuleDiagnosticCode.cancelled);
    expect(result.outcome, RuleOutcome.timeout);
    expect(
      isRetryableParserError(
        ParserException.fromDiagnostic(
          diagnostic: result.diagnostics.last,
          phase: 'explore',
        ),
      ),
      isFalse,
    );
  });

  test('普通 JS 异常仍为 E_JS_EXCEPTION（不可重试）', () async {
    final result = await evaluator.evaluate(
      'throw new Error("boom")',
      context: const RuleContext(),
    );
    expect(
      result.diagnostics.map((d) => d.code),
      contains(RuleDiagnosticCode.jsException),
    );
    expect(result.outcome, RuleOutcome.executionError);
    expect(
      isRetryableParserError(
        ParserException.fromDiagnostic(
          diagnostic: result.diagnostics.last,
          phase: 'explore',
        ),
      ),
      isFalse,
    );
  });

  group('java.put 宿主桥', () {
    test('java.put("k", [1,2]) 按 JS 语义逗号拼接写入且不丢求值结果', () async {
      final variables = JsRuleVariables();
      final putEvaluator = JsInterpreterEvaluator(ruleVariables: variables);
      final result = await putEvaluator.evaluate(
        'var fl = [1, 2]; java.put("fl", fl); "ok"',
        context: const RuleContext(sourceKey: 'source-a'),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ok']);
      expect(variables.snapshotFor('source-a'), <String, String>{
        'fl': '1,2',
      });
    });

    test('java.put 按 JS 语义字符串化对象/数字/布尔/null，并忽略多余实参', () async {
      final variables = JsRuleVariables();
      final putEvaluator = JsInterpreterEvaluator(ruleVariables: variables);
      final result = await putEvaluator.evaluate(
        'java.put("obj", {a: 1});'
        'java.put("num", 3.5);'
        'java.put("int", 3);'
        'java.put("flag", true);'
        'java.put("nil", null);'
        'java.put("extra", "v", 1, 2);'
        '"done"',
        context: const RuleContext(sourceKey: 'source-a'),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['done']);
      expect(variables.snapshotFor('source-a'), <String, String>{
        'obj': '[object Object]',
        'num': '3.5',
        'int': '3',
        'flag': 'true',
        'nil': 'null',
        'extra': 'v',
      });
    });

    test('java.put 失败降级为日志且保留求值结果', () async {
      final variables = JsRuleVariables();
      final putEvaluator = JsInterpreterEvaluator(ruleVariables: variables);
      final result = await putEvaluator.evaluate(
        'java.put(); java.put("", "v"); "still-ok"',
        context: const RuleContext(sourceKey: 'source-a'),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['still-ok']);
      expect(result.logs, isNotEmpty);
      expect(variables.snapshotFor('source-a'), isEmpty);
    });
  });
}
