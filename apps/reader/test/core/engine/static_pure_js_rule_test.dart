import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_evaluator.dart';
import 'package:legado_cross/core/engine/static_pure_js.dart';

const String _singleItemHtml =
    '<div class="row"><span class="title">甲\u00A0乙</span></div>';

const String _multiItemHtml = '''
<div class="row"><span class="title">甲\u00A0乙</span></div>
<div class="row"><span class="title">丙\u00A0丁</span></div>
<div class="row"><span class="title">戊|己</span></div>
''';

const String _titleRule =
    '@XPath://div[@class="row"]/span[@class="title"]/text()'
    '@js:String(result).split(String.fromCharCode(160)).join(\' \')';

String _repeat(String value, int count) =>
    List<String>.filled(count, value).join();

class _RecordingJsEvaluator implements JsEvaluator {
  final List<String> scripts = <String>[];
  final List<Object?> contents = <Object?>[];
  final List<bool> asTemplateFlags = <bool>[];

  @override
  Future<JsEvaluationResult> evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
  }) async {
    scripts.add(script);
    contents.add(content);
    asTemplateFlags.add(asTemplate);
    return const JsEvaluationResult(
      values: <String>['注入结果'],
      logs: <String>['注入日志'],
    );
  }
}

void main() {
  final engine = DefaultRuleEngine();

  Future<RuleResponse> run(
    String rule, {
    Object? content = _singleItemHtml,
    RuleResultMode mode = RuleResultMode.first,
  }) {
    return engine.evaluate(
      RuleRequest(rule: rule, content: content, mode: mode),
    );
  }

  group('纯字符串静态 JS 子集：标题后处理', () {
    test('XPath 字段 + @js 精确 split/join 转换标题', () async {
      final single = await run(_titleRule);
      expect(single.values, <String>['甲 乙']);
      expect(single.logs, isEmpty);
      expect(single.diagnostics, isEmpty);

      final multiple = await run(_titleRule, content: _multiItemHtml);
      expect(multiple.values, <String>['甲 乙\n丙 丁\n戊|己']);
      expect(multiple.logs, isEmpty);
      expect(multiple.diagnostics, isEmpty);
    });

    test('直接 @js、<js> 与可选分号、空白', () async {
      final direct = await run(
        '@js:String(result).split(String.fromCharCode(160)).join(\' \')',
        content: '甲\u00A0乙；丙\u00A0丁',
      );
      expect(direct.values, <String>['甲 乙；丙 丁']);
      expect(direct.diagnostics, isEmpty);

      final tag = await run(
        "<js>result.split('|').join('/')</js>",
        content: '戊|己|庚',
      );
      expect(tag.values, <String>['戊/己/庚']);

      final spaced = await run(
        "@js:  result . split ( String.fromCharCode( 38 , 35 , 59 ) ) . join ( '+' ) ; ",
        content: 'a&#;b&#;c',
      );
      expect(spaced.values, <String>['a+b+c']);

      final escaped = await run(
        r"@js:result.split('\n').join(' ')",
        content: '甲\n乙',
      );
      expect(escaped.values, <String>['甲 乙']);

      final quote = await run(
        '@js:result.split(\'"\').join(\'\')',
        content: '甲"乙',
      );
      expect(quote.values, <String>['甲乙']);
    });
  });

  group('复杂脚本拒绝诊断', () {
    final rejected = <String>[
      '@js:String(result).match(/[0-9]+/)',
      '@js:var text = String(result); text',
      '@js:result.split("a").join("b").trim()',
      '@js:result.split("a").join("b"); var x = 1;',
      '@js:result.split("a").join("b") + "!"',
      '@js:if (result) { result } else { "" }',
      '@js:({ "甲": "一" })[String(result)] || result',
      '@js:result.split("").join("")',
      '@js:String(result).split(String.fromCharCode()).join("")',
      '@js:result.split("a").join("b") // note',
      '@js:result.split("a").join("b");;',
      '@js:result.split("a").join("b").replace("x", "y")',
      '@js:result.replace(/syntheticMarker/g, "x")',
    ];

    test('正则/变量/条件/查表/额外语句等均返回 unsupported', () async {
      for (var i = 0; i < rejected.length; i++) {
        final res = await run(rejected[i]);
        expect(res.values, isEmpty, reason: 'case $i');
        expect(res.logs.join('\n'), contains('暂不支持'), reason: 'case $i');
        expect(
          res.logs.join('\n'),
          isNot(contains('syntheticMarker')),
          reason: 'case $i',
        );
        expect(res.diagnostics, hasLength(1), reason: 'case $i');
        expect(
          res.diagnostics.single.code,
          RuleDiagnosticCode.capabilityUnsupported,
          reason: 'case $i',
        );
        expect(res.diagnostics.single.capability, 'js', reason: 'case $i');
        expect(
          res.outcome,
          RuleOutcome.capabilityUnsupported,
          reason: 'case $i',
        );
      }
    });

    test('多行复杂后处理字段与无基础匹配时都保留诊断', () async {
      final complexFields = <String>[
        '@XPath://div[@class="row"]/span[@class="title"]/text()'
            '@js:String(result).match(/[0-9]+/gu)[0]',
        '@XPath://div[@class="row"]/span[@class="title"]/text()'
            '@js:var matched = String(result).match(/x/); matched ? matched[1] : ""',
        '@XPath://div[@class="row"]/span[@class="title"]/text()'
            '@js:map = { "甲": "一" }; map[String(result)] || result',
      ];
      for (var i = 0; i < complexFields.length; i++) {
        final res = await run(complexFields[i]);
        expect(res.values, isEmpty, reason: 'case $i');
        expect(res.logs.join('\n'), contains('暂不支持'), reason: 'case $i');
        expect(
          res.diagnostics.single.code,
          RuleDiagnosticCode.capabilityUnsupported,
          reason: 'case $i',
        );
      }

      final missingBase = await run(
        '@XPath://div[@class="missing"]/text()'
        '@js:String(result).replace(/[0-9]/g, "*")',
      );
      expect(missingBase.values, isEmpty);
      expect(missingBase.logs.join('\n'), contains('暂不支持'));
      expect(
        missingBase.diagnostics.single.code,
        RuleDiagnosticCode.capabilityUnsupported,
      );
    });
  });

  group('常量字符串字面量子集', () {
    test('单个字面量（可选结尾分号）可直接静态求值', () async {
      final single = await run("@js:'样章'", content: '忽略内容');
      expect(single.values, <String>['样章']);
      expect(single.logs, isEmpty);
      expect(single.diagnostics, isEmpty);

      final semicolon = await run('@js:"样章";', content: '忽略内容');
      expect(semicolon.values, <String>['样章']);
      expect(semicolon.diagnostics, isEmpty);

      final direct = StaticPureJs.evaluate("'样章'", result: '任意内容');
      expect(direct.supported, isTrue);
      expect(direct.values, <String>['样章']);
      expect(direct.reason, isNull);
      expect(direct.isConstantLiteral, isTrue);
    });

    test('只有常量字面量脚本带 isConstantLiteral 标记', () {
      final template = StaticPureJs.evaluate(
        "result.split(',').join('|')",
        result: '甲,乙',
      );
      expect(template.supported, isTrue);
      expect(template.isConstantLiteral, isFalse);

      final unsupported = StaticPureJs.evaluate("'样章'+'x'", result: '');
      expect(unsupported.supported, isFalse);
      expect(unsupported.isConstantLiteral, isFalse);
    });

    test('字面量与其它语句拼接时仍判定为不支持', () async {
      for (final rule in <String>[
        "@js:'样章'+'x'",
        "@js:'样章';var x=1;",
        "@js:var x='样章';x",
        "@js:'样章' 'x'",
      ]) {
        final res = await run(rule);
        expect(res.values, isEmpty, reason: rule);
        expect(
          res.diagnostics.single.code,
          RuleDiagnosticCode.capabilityUnsupported,
          reason: rule,
        );
      }
    });
  });

  group('边界与上限', () {
    test('合法边界：空白、可选分号、精确输出上限', () {
      final spaced = StaticPureJs.evaluate(
        "  String( result ) . split ( String.fromCharCode( 160 ) ) . join ( ' ' ) ;  ",
        result: '甲\u00A0乙',
      );
      expect(spaced.supported, isTrue);
      expect(spaced.values, <String>['甲 乙']);
      expect(spaced.reason, isNull);

      final baseline = StaticPureJs.evaluate(
        "result.split('a').join('b')",
        result: _repeat('a', 10),
      );
      expect(baseline.supported, isTrue);
      expect(baseline.values.single, _repeat('b', 10));

      const expandRule = "result.split('a').join('bb')";
      final atLimit = StaticPureJs.evaluate(
        expandRule,
        result: _repeat('a', 32768),
      );
      expect(atLimit.supported, isTrue);
      expect(atLimit.values.single.length, StaticPureJs.maxOutputLength);

      final overExpansion = StaticPureJs.evaluate(
        expandRule,
        result: _repeat('a', 32769),
      );
      expect(overExpansion.supported, isFalse);
      expect(overExpansion.reason, contains('输出内容超出受限长度上限'));

      const shrinkRule = "result.split('a').join('b')";
      final noExpansion = StaticPureJs.evaluate(
        shrinkRule,
        result: _repeat('a', 65536),
      );
      expect(noExpansion.supported, isTrue);
      expect(noExpansion.values.single.length, 65536);

      final outputTooLong = StaticPureJs.evaluate(
        shrinkRule,
        result: _repeat('a', 65537),
      );
      expect(outputTooLong.supported, isFalse);
      expect(outputTooLong.reason, contains('输出内容超出受限长度上限'));
    });

    test('拒绝超限脚本、输入、字面量、token、参数与非法格式', () {
      final empty = StaticPureJs.evaluate('  \n\t ', result: 'a');
      expect(empty.supported, isFalse);
      expect(empty.reason, contains('脚本为空'));

      final longScript = StaticPureJs.evaluate(
        "result.split('a').join('b')${_repeat('x', 4096)}",
        result: 'a',
      );
      expect(longScript.supported, isFalse);
      expect(longScript.reason, contains('脚本超出受限长度上限'));

      final longInput = StaticPureJs.evaluate(
        "result.split('a').join('b')",
        result: _repeat('a', StaticPureJs.maxContentLength + 1),
      );
      expect(longInput.supported, isFalse);
      expect(longInput.reason, contains('输入内容超出受限长度上限'));

      final tooManyTokens = StaticPureJs.evaluate(
        _repeat('(', StaticPureJs.maxTokens + 1),
        result: 'a',
      );
      expect(tooManyTokens.supported, isFalse);
      expect(tooManyTokens.reason, contains('token 数超出受限上限'));

      final longSeparator = StaticPureJs.evaluate(
        "result.split('123456789').join('x')",
        result: 'a',
      );
      expect(longSeparator.supported, isFalse);
      expect(longSeparator.reason, contains('分隔符超出受限长度上限'));

      final longLiteral = StaticPureJs.evaluate(
        "result.split('${_repeat('a', StaticPureJs.maxLiteralLength + 1)}').join('x')",
        result: 'a',
      );
      expect(longLiteral.supported, isFalse);
      expect(longLiteral.reason, contains('字符串字面量超出受限长度上限'));

      final tooManyCodes = StaticPureJs.evaluate(
        "String(result).split(String.fromCharCode(1,2,3,4,5)).join('')",
        result: 'a',
      );
      expect(tooManyCodes.supported, isFalse);
      expect(tooManyCodes.reason, contains('参数个数超出受限上限'));

      final codeOutOfRange = StaticPureJs.evaluate(
        "String(result).split(String.fromCharCode(65536)).join('')",
        result: 'a',
      );
      expect(codeOutOfRange.supported, isFalse);
      expect(codeOutOfRange.reason, contains('字符码超出受限范围'));

      final badEscape = StaticPureJs.evaluate(
        r"result.split('\q').join(' ')",
        result: 'a',
      );
      expect(badEscape.supported, isFalse);
      expect(badEscape.reason, contains('转义不受支持'));

      final malformed = <String>[
        r"result.split('a).join('b')",
        r"result.split('a').join('b'",
        r"result.split('a').join('b', 'c')",
        r"result.split('a', 'b').join('c')",
        "result.split('a\nb').join('c')",
      ];
      for (var i = 0; i < malformed.length; i++) {
        final outcome = StaticPureJs.evaluate(malformed[i], result: 'a');
        expect(outcome.supported, isFalse, reason: 'case $i');
        expect(outcome.reason, isNotNull, reason: 'case $i');
      }
    });

    test('x 与 u 转义必须为两位或四位有效十六进制', () {
      final hex2 = StaticPureJs.evaluate(r"'\x41\x2e'", result: '无关');
      expect(hex2.supported, isTrue);
      expect(hex2.values, <String>['A.']);

      final hex4 = StaticPureJs.evaluate(r"'\u4e2d\u6587'", result: '无关');
      expect(hex4.supported, isTrue);
      expect(hex4.values, <String>['中文']);

      final inTemplate = StaticPureJs.evaluate(
        r"result.split('\x2c').join('\u0020')",
        result: '甲,乙',
      );
      expect(inTemplate.supported, isTrue);
      expect(inTemplate.values, <String>['甲 乙']);

      final invalidEscapes = <String>[
        r"'\x+1'",
        r"'\x-1'",
        r"'\x 1'",
        r"'\x1'",
        r"'\x1g'",
        r"'\u+041'",
        r"'\u-041'",
        r"'\u 041'",
        r"'\u041'",
        r"'\u00g1'",
        r"'\u{41}'",
      ];
      for (var i = 0; i < invalidEscapes.length; i++) {
        final outcome = StaticPureJs.evaluate(invalidEscapes[i], result: 'a');
        expect(outcome.supported, isFalse, reason: 'case $i');
        expect(outcome.reason, contains('转义不受支持'), reason: 'case $i');
      }
    });

    test('常量字面量先于正文输入长度判定，其他限额仍保留', () {
      final huge = _repeat('a', StaticPureJs.maxContentLength + 1);
      final literal = StaticPureJs.evaluate("'样章'", result: huge);
      expect(literal.supported, isTrue);
      expect(literal.values, <String>['样章']);
      expect(literal.reason, isNull);

      final atLiteralLimit = StaticPureJs.evaluate(
        "'${_repeat('a', StaticPureJs.maxLiteralLength)}'",
        result: huge,
      );
      expect(atLiteralLimit.supported, isTrue);

      final template = StaticPureJs.evaluate(
        "result.split('a').join('b')",
        result: huge,
      );
      expect(template.supported, isFalse);
      expect(template.reason, contains('输入内容超出受限长度上限'));

      final longLiteral = StaticPureJs.evaluate(
        "'${_repeat('a', StaticPureJs.maxLiteralLength + 1)}'",
        result: huge,
      );
      expect(longLiteral.supported, isFalse);
      expect(longLiteral.reason, contains('字符串字面量超出受限长度上限'));

      final longScript = StaticPureJs.evaluate(
        "'${_repeat('a', StaticPureJs.maxScriptLength)}'",
        result: 'a',
      );
      expect(longScript.supported, isFalse);
      expect(longScript.reason, contains('脚本超出受限长度上限'));
    });
  });

  group('注入 JsEvaluator 时保留既有委托行为', () {
    test('静态可识别与复杂脚本均交给注入的 evaluator', () async {
      final fake = _RecordingJsEvaluator();
      final jsEngine = DefaultRuleEngine(jsEvaluator: fake);

      final titleRes = await jsEngine.evaluate(
        const RuleRequest(rule: _titleRule, content: _singleItemHtml),
      );
      expect(titleRes.values, <String>['注入结果']);
      expect(titleRes.logs, <String>['注入日志']);
      expect(titleRes.diagnostics, isEmpty);
      expect(fake.scripts, <String>[
        'String(result).split(String.fromCharCode(160)).join(\' \')',
      ]);
      expect(fake.contents, <Object?>['甲\u00A0乙']);
      expect(fake.asTemplateFlags, <bool>[false]);

      final complexRes = await jsEngine.evaluate(
        const RuleRequest(rule: '@js:result.match(/x/)', content: '中性内容'),
      );
      expect(complexRes.values, <String>['注入结果']);
      expect(complexRes.diagnostics, isEmpty);
      expect(fake.scripts.last, 'result.match(/x/)');

      final templateRes = await jsEngine.evaluate(
        const RuleRequest(rule: '{{result}}', content: '中性内容'),
      );
      expect(templateRes.values, <String>['注入结果']);
      expect(fake.asTemplateFlags.last, isTrue);
    });

    test('注入时基础规则无匹配保持空结果且不调用 evaluator', () async {
      final fake = _RecordingJsEvaluator();
      final jsEngine = DefaultRuleEngine(jsEvaluator: fake);
      final res = await jsEngine.evaluate(
        const RuleRequest(
          rule:
              '@XPath://div[@class="missing"]/text()'
              '@js:result.split("a").join("b")',
          content: _singleItemHtml,
        ),
      );
      expect(res.values, isEmpty);
      expect(res.logs, isEmpty);
      expect(res.diagnostics, isEmpty);
      expect(fake.scripts, isEmpty);
    });
  });
}
