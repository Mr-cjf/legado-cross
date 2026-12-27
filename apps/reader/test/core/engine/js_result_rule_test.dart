import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';

void main() {
  final engine = DefaultRuleEngine(
    jsEvaluator: const JsInterpreterEvaluator(),
  );

  test('@js: 表达式按行包装 img 标签', () async {
    const rule =
        '@js:result.split("\\n").map(x=>\'<img src="\'+x+\'">\').join("\\n")';
    final res = await engine.evaluate(
      const RuleRequest(
        rule: rule,
        content: 'https://c.test/1.jpg\nhttps://c.test/2.jpg',
        mode: RuleResultMode.all,
      ),
    );
    expect(res.diagnostics, isEmpty);
    expect(res.values, <String>[
      '<img src="https://c.test/1.jpg">\n'
          '<img src="https://c.test/2.jpg">',
    ]);
  });
}
