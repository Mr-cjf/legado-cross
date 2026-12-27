/// 静态求值两条语义的回归测试。
///
/// 1. `String(result)` 只接受真实字符串内容，不得把 Map / List 等对象的
///    JSON 序列化文本当作字符串匹配；同时不能阻断与 result 无关的
///    `String(baseUrl)` URL 变换和常量字面量。
/// 2. 静态求值必须消费完整表达式：`<js>` 标签外的前缀 / 非空尾随代码、
///    多个 `<js>` 标签不得被静默忽略；合法链式规则与注入 JsEvaluator 的
///    既有非静态求值行为保持不变。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_evaluator.dart';

class _RecordingJsEvaluator implements JsEvaluator {
  final List<String> scripts = <String>[];
  final List<Object?> contents = <Object?>[];

  @override
  Future<JsEvaluationResult> evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
  }) async {
    scripts.add(script);
    contents.add(content);
    return const JsEvaluationResult(values: <String>['注入结果']);
  }
}

void main() {
  final engine = DefaultRuleEngine();

  Future<RuleResponse> run(
    String rule, {
    Object? content = '甲,乙',
    RuleResultMode mode = RuleResultMode.first,
    RuleContext context = const RuleContext(),
  }) {
    return engine.evaluate(
      RuleRequest(rule: rule, content: content, mode: mode, context: context),
    );
  }

  group('String(result) 仅限真实字符串', () {
    test('Map / List 内容不序列化成 JSON 文本参与匹配', () async {
      for (final content in <Object?>[
        const <String, Object?>{'title': '甲,乙'},
        const <Object?>['甲,乙'],
      ]) {
        final res = await run(
          "@js:String(result).split(',').join('|')",
          content: content,
        );
        expect(res.values, isEmpty);
        expect(res.logs.join('\n'), contains('暂不支持'));
        expect(res.diagnostics, hasLength(1));
        expect(
          res.diagnostics.single.code,
          RuleDiagnosticCode.capabilityUnsupported,
        );
        expect(res.diagnostics.single.capability, 'js');
      }
    });

    test('真实字符串内容仍可正常静态求值', () async {
      final res = await run("@js:String(result).split(',').join('|')");
      expect(res.values, <String>['甲|乙']);
      expect(res.diagnostics, isEmpty);
    });

    test('String(result) 源串的 URL 变换同样不拿对象 JSON 文本匹配', () async {
      const script =
          "var src=String(result),hit=src.match(/shelf-([0-9]+)/),out=src;"
          "if(hit){var seg=src.split('/');out=seg[0]+'//'+seg[2]+'/section-folio-'+hit[1]+'.html';}out;";
      final res = await run(
        '@js:$script',
        content: const <String, Object?>{
          'url': 'https://www.demo-reader.test/section-shelf-321.html',
        },
      );
      expect(res.values, isEmpty);
      expect(res.diagnostics, isNotEmpty);
    });

    test('非字符串内容下不阻断独立 String(baseUrl) URL 变换与常量', () async {
      const script =
          "var src=String(baseUrl),hit=src.match(/shelf-([0-9]+)/),out=src;"
          "if(hit){var seg=src.split('/');out=seg[0]+'//'+seg[2]+'/section-folio-'+hit[1]+'.html';}out;";
      final urlRes = await run(
        '@js:$script',
        content: const <String, Object?>{'title': '甲'},
        context: const RuleContext(
          baseUrl: 'https://www.demo-reader.test/section-shelf-123.html',
        ),
      );
      expect(urlRes.values, <String>[
        'https://www.demo-reader.test/section-folio-123.html',
      ]);
      expect(urlRes.diagnostics, isEmpty);

      final literal = await run(
        "@js:'样章'",
        content: const <String, Object?>{'title': '甲'},
      );
      expect(literal.values, <String>['样章']);
      expect(literal.diagnostics, isEmpty);
    });

    test('非字符串内容不靠 result 探针猜常量：依赖 result 的模板仍被拒绝', () async {
      // 旧的双 result 探针（'' 与 '\u0001probe\u0001'）会把该结果依赖脚本
      // 误判为常量：两个探针都恰好得到 ''。显式常量限定后应判为不支持。
      final res = await run(
        "@js:result.split('\u0001probe\u0001').join('')",
        content: const <String, Object?>{'title': '甲'},
      );
      expect(res.values, isEmpty);
      expect(res.logs.join('\n'), contains('暂不支持'));
      expect(res.diagnostics, hasLength(1));
      expect(res.diagnostics.single.capability, 'js');
    });
  });

  group('静态求值必须消费完整表达式', () {
    for (final rule in <String>[
      "<js>result.split('|').join('/')</js> trailing",
      "<js>result.split('|').join('/')</js><js>result</js>",
      "prefix<js>result.split('|').join('/')</js>",
    ]) {
      test('拒绝未完整消费的 <js> 表达式: $rule', () async {
        final res = await run(rule, content: '甲|乙');
        expect(res.values, isEmpty);
        expect(res.logs.join('\n'), contains('暂不支持'));
        expect(res.diagnostics, hasLength(1));
        expect(
          res.diagnostics.single.code,
          RuleDiagnosticCode.capabilityUnsupported,
        );
        expect(res.diagnostics.single.capability, 'js');
      });
    }

    test('完整 <js> 表达式与合法链式规则保持可用', () async {
      final tag = await run(
        "<js>result.split('|').join('/')</js>",
        content: '甲|乙',
      );
      expect(tag.values, <String>['甲/乙']);
      expect(tag.diagnostics, isEmpty);

      final chain = await run(
        "@XPath://div[@class='row']/span[@class='title']/text()"
        "@js:String(result).split(String.fromCharCode(160)).join(' ')",
        content: '<div class="row"><span class="title">甲\u00A0乙</span></div>',
      );
      expect(chain.values, <String>['甲 乙']);
      expect(chain.diagnostics, isEmpty);
    });

    test('注入 JsEvaluator 时保留既有非静态求值行为', () async {
      final fake = _RecordingJsEvaluator();
      final jsEngine = DefaultRuleEngine(jsEvaluator: fake);
      final res = await jsEngine.evaluate(
        const RuleRequest(rule: '<js>result</js> trailing', content: '甲|乙'),
      );
      expect(res.values, <String>['注入结果']);
      expect(fake.scripts, <String>['result']);
      expect(res.diagnostics, isEmpty);
    });
  });
}
