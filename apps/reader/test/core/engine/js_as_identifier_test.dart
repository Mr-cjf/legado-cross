import 'package:flutter_test/flutter_test.dart';
import 'package:js_interpreter/js_interpreter.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';

/// 绅士漫画书源 jsLib 里的 `k < as.size()`：`as` 是普通标识符（对象变量名），
/// 上游 js_interpreter 0.0.5 却把它注册为保留字 `keywordAs`，导致词法阶段就
/// 产出关键字 token、表达式主位置无分支可用而报语法错误。
/// 本文件锁住 vendored 补丁后的行为：`as` 可作变量名、属性名与方法调用。
void main() {
  const evaluator = JsInterpreterEvaluator();

  group('as 作为普通标识符', () {
    test('可作变量名并访问属性（var as = {size: 2}; as.size）', () async {
      final result = await evaluator.evaluate(
        'var as = {size: 2}; as.size',
        context: const RuleContext(),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['2']);
      expect(result.outcome, RuleOutcome.matched);
    });

    test('可参与比较与方法调用（k < as.size()）', () async {
      final result = await evaluator.evaluate(
        'function size() { return 3; }\n'
        'var as = {size: size};\n'
        'var k = 1;\n'
        'k < as.size();',
        context: const RuleContext(),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['true']);
    });

    test('可作对象属性名（o.as）', () async {
      final result = await evaluator.evaluate(
        'var o = {as: 5}; o.as',
        context: const RuleContext(),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['5']);
    });
  });

  group('import/export 的 as 上下文仍可解析', () {
    void parse(String source) {
      final tokens = JSLexer(source).tokenize();
      JSParser(tokens).parse();
    }

    test('import { a as b } 与 import * as ns 可解析', () {
      expect(
        () => parse("import { a as b } from 'm';\nimport * as ns from 'm';"),
        returnsNormally,
      );
    });

    test('export { a as b } 与 export * as ns 可解析', () {
      expect(
        () => parse("export { a as b };\nexport * as ns from 'm';"),
        returnsNormally,
      );
    });
  });

  group('as 在 jsLib 中', () {
    final engine = DefaultRuleEngine(jsEvaluator: evaluator);

    test('jsLib 函数内使用 var as 与 as.size 返回 1', () async {
      const lib = '''
function Api() {
  var as = {size: 1};
  return as.size;
}
''';
      final res = await engine.evaluate(
        RuleRequest(
          rule: '@js:\nApi()',
          content: '',
          mode: RuleResultMode.first,
          context: const RuleContext(jsLib: lib),
        ),
      );
      expect(res.diagnostics, isEmpty);
      expect(res.values, <String>['1']);
    });
  });
}
