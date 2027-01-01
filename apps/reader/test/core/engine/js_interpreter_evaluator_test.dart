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

  test('java.t2s / java.s2t 可用且不再报未知成员', () async {
    final result = await evaluator.evaluate(
      'java.t2s("繁體字")',
      context: const RuleContext(),
    );
    expect(result.values, <String>['繁体字']);
    expect(result.diagnostics, isEmpty);
    expect(result.outcome, RuleOutcome.matched);

    final traditional = await evaluator.evaluate(
      'java.s2t("汉字")',
      context: const RuleContext(),
    );
    expect(traditional.values, <String>['漢字']);
    expect(traditional.diagnostics, isEmpty);
    expect(traditional.outcome, RuleOutcome.matched);
  });

  test('execution 预算到期映射为 E_TIMEOUT（可重试）并保留宿主诊断', () async {
    // 预算到期在 JsExecutionContext 里等价于 `cancel(deadlineExceeded)`
    // （预算 Timer 到期时正是 cancel 该原因）。这里在脚本内用宿主回调同步
    // 触发同一次停止，而不依赖墙钟预算：预算计时从 `beginExecution` 起算，
    // 而解释器与宿主桥的首次构建（冷启动实测可达上百毫秒，CI 上更久）会先
    // 吃掉预算；预算在脚本主体执行前到期时 `java.base64Encode(123)` 根本
    // 不会运行，宿主诊断自然无从产生（CI 偶发 Actual: ['E_TIMEOUT'] 即此）。
    late JsExecutionContext execution;
    var stopRequested = false;
    final timeoutEvaluator = JsInterpreterEvaluator(
      onToast: (message, {bool? long}) {
        stopRequested = true;
        execution.cancel(JsStopReason.deadlineExceeded);
      },
    );
    execution = timeoutEvaluator.beginExecution(
      budget: const Duration(seconds: 5),
    );
    addTearDown(execution.dispose);
    final result = await timeoutEvaluator.evaluateWithExecution(
      '(async () => {'
      // 非法实参（数字）→ 宿主侧 E_JS_EXCEPTION 诊断，由同步 java 桥上报。
      '  java.base64Encode(123);'
      '  java.toast("stop");'
      '  await new Promise(() => {});'
      '})()',
      context: const RuleContext(baseUrl: 'https://example.test/'),
      execution: execution,
    );
    expect(stopRequested, isTrue, reason: '宿主回调应触发本次 execution 停止');
    final codes = result.diagnostics.map((d) => d.code).toList();
    expect(codes, contains(RuleDiagnosticCode.timeout));
    // 已收集的宿主诊断（base64Encode 非法实参）不因 execution 停止而丢失。
    expect(codes, contains(RuleDiagnosticCode.jsException));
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

  group('诊断归类', () {
    test('未知 java 成员归类为 E_CAPABILITY_UNSUPPORTED 并带成员名', () async {
      final result = await evaluator.evaluate(
        'java.nope(1)',
        context: const RuleContext(),
      );
      expect(result.values, isEmpty);
      final diagnostic = result.diagnostics.last;
      expect(diagnostic.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostic.member, 'nope');
      expect(diagnostic.message, contains('nope'));
      expect(diagnostic.errorType, 'TypeError');
      expect(result.outcome, RuleOutcome.capabilityUnsupported);
    });

    test('已有宿主诊断时保留宿主码，不被 E_JS_EXCEPTION 覆盖', () async {
      final result = await evaluator.evaluate(
        'java.base64Encode("x", "UTF-8"); throw new Error("boom");',
        context: const RuleContext(),
      );
      final codes = result.diagnostics.map((d) => d.code).toList();
      expect(codes, isNotEmpty);
      expect(
        codes.every(
          (code) => code == RuleDiagnosticCode.capabilityUnsupported,
        ),
        isTrue,
        reason: '$codes',
      );
      expect(codes, isNot(contains(RuleDiagnosticCode.jsException)));
    });

    test('已有宿主诊断时未知 java 成员不覆盖宿主归类', () async {
      final result = await evaluator.evaluate(
        'java.base64Encode("x", "UTF-8"); java.nope()',
        context: const RuleContext(),
      );
      final diagnostic = result.diagnostics.last;
      expect(diagnostic.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostic.member, isNull);
      expect(
        result.diagnostics.map((d) => d.member),
        isNot(contains('nope')),
      );
    });

    test('外部 jsLib URL 透出专用诊断文案', () async {
      final result = await evaluator.evaluate(
        '"ok"',
        context: const RuleContext(jsLib: 'https://example.com/jsLib.js'),
      );
      expect(result.values, <String>['ok']);
      final diagnostic = result.diagnostics.single;
      expect(diagnostic.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(
        diagnostic.message,
        startsWith('[js] 书源 jsLib 外部 jsLib URL 不支持：'),
      );
      expect(diagnostic.message, contains('未注入全局函数库'));
      expect(diagnostic.message, isNot(contains('未通过静态预检')));
      expect(diagnostic.message, isNot(contains('example.com')));
    });

    test('非外部 URL 的 jsLib 预检失败仍报通用文案', () async {
      final result = await evaluator.evaluate(
        '"ok"',
        context: const RuleContext(jsLib: 'var x = compute();'),
      );
      expect(
        result.diagnostics.map((d) => d.message),
        contains('[js] 书源 jsLib 未通过静态预检，未注入全局函数库'),
      );
    });
  });

  group('Legado 全局：source 别名 / infoMap / \$\$\$', () {
    test('source.key / source.loginUrl / source.enabledCookieJar 可读', () async {
      final result = await evaluator.evaluate(
        'var s = source;\n'
        's.key + "|" + s.getKey() + "|" + s.loginUrl + "|" + s.enabledCookieJar;',
        context: const RuleContext(
          baseUrl: 'https://example.test/explore',
          sourceKey: 'internal-9',
          sourceUrl: 'https://example.test/source.json',
          sourceLoginUrl: 'https://example.test/login.js',
          sourceEnabledCookieJar: true,
        ),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>[
        'https://example.test/source.json|'
            'https://example.test/source.json|'
            'https://example.test/login.js|true',
      ]);
    });

    test('source.loginUrl 缺省仍可读（键存在、值为 null，不抛 ReferenceError）', () async {
      final result = await evaluator.evaluate(
        'String(source.loginUrl) + "/" + typeof source.loginUrl;',
        context: const RuleContext(
          sourceUrl: 'https://example.test/source.json',
        ),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['null/object']);
    });

    test('infoMap 属性可读写且 infoMap.save() 不报错', () async {
      final result = await evaluator.evaluate(
        'infoMap["频道"] = "玄幻";\n'
        'infoMap.count = 2;\n'
        'infoMap.save();\n'
        'infoMap["频道"] + "/" + infoMap.count;',
        context: const RuleContext(),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['玄幻/2']);
    });

    test('\$\$\$ 对象可读写属性', () async {
      final result = await evaluator.evaluate(
        r'$$$.url = "https://example.test/api";' '\n'
        r'$$$.n = 1;' '\n'
        r'$$$.url + "/" + $$$.n;',
        context: const RuleContext(),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['https://example.test/api/1']);
    });

    test('infoMap / \$\$\$ 每次求值隔离，不跨求值残留', () async {
      final first = await evaluator.evaluate(
        'infoMap["频道"] = "玄幻";\n'
        r'$$$.url = "u";' '\n'
        r'infoMap["频道"] + $$$.url;',
        context: const RuleContext(),
      );
      expect(first.diagnostics, isEmpty);
      expect(first.values, <String>['玄幻u']);

      final second = await evaluator.evaluate(
        'typeof infoMap["频道"] + "/" + typeof \$\$\$.url;',
        context: const RuleContext(),
      );
      expect(second.diagnostics, isEmpty);
      expect(second.values, <String>['undefined/undefined']);
    });
  });

  group('Legado 全局：key / page / Env', () {
    test('key / page 缺省可读：空串与 "1"，不抛 ReferenceError', () async {
      final result = await evaluator.evaluate(
        'typeof key + "/" + key + "/" + typeof page + "/" + page;',
        context: const RuleContext(),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['string//string/1']);
    });

    test('key / page 取 RuleContext.variables 同名键', () async {
      final result = await evaluator.evaluate(
        'key + "/" + page;',
        context: const RuleContext(
          variables: <String, Object?>{'key': '斗破', 'page': 2},
        ),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['斗破/2']);
    });

    test('Env 可读：书源环境快照字段', () async {
      final result = await evaluator.evaluate(
        'Env.bookSourceUrl + "|" + Env.baseUrl + "|" + Env.sourceKey;',
        context: const RuleContext(
          baseUrl: 'https://example.test/explore',
          sourceKey: 'internal-9',
          sourceUrl: 'https://example.test/source.json',
        ),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>[
        'https://example.test/source.json|'
            'https://example.test/explore|internal-9',
      ]);
    });

    test('key / page / Env 每次求值重新注入，不跨求值残留', () async {
      final first = await evaluator.evaluate(
        'key = "改写"; page = "9"; Env.extra = "x";\n'
        'key + "|" + page + "|" + Env.extra;',
        context: const RuleContext(),
      );
      expect(first.diagnostics, isEmpty);
      expect(first.values, <String>['改写|9|x']);

      final second = await evaluator.evaluate(
        'key + "|" + page + "|" + typeof Env.extra;',
        context: const RuleContext(),
      );
      expect(second.diagnostics, isEmpty);
      expect(second.values, <String>['|1|undefined']);
    });
  });
}
