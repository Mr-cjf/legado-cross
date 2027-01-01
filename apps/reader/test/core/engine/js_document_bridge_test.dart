/// `java.getElement(rule)` 单参规则解析测试。
///
/// 覆盖：
/// - `setContent` 后 `getElement('tag.a.0')` 返回 Jsoup Elements 包装，
///   `.text()` / `.size()` / `.get(0)` / `.select()` / `[0]` 可用；
/// - `@@` 前缀规则与默认规则等价；
/// - `@js:` / `<js>` / `{{}}` / 正则 / XPath / JSONPath 按
///   `E_CAPABILITY_UNSUPPORTED` 拒绝；
/// - 多参调用按未确认重载拒绝；
/// - `getElements` 仍返回字符串数组（既有返回不变）。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/js_evaluator.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';

const RuleContext _context = RuleContext(baseUrl: 'https://example.test/');

const String _html =
    '<html><body>'
    '<div class="wrap">'
    '<a href="/book/1">正文一<span class="tag">连载</span></a>'
    '<a href="/book/2">正文二</a>'
    '</div>'
    '</body></html>';

const JsInterpreterEvaluator _evaluator = JsInterpreterEvaluator();

Future<JsEvaluationResult> _evaluate(String script) => _evaluator.evaluate(
  script,
  content: _html,
  context: _context,
);

void main() {
  group('java.getElement', () {
    test('setContent 后 getElement 返回 Jsoup Elements 包装', () async {
      final result = await _evaluate(
        'java.setContent(result);'
        'var links = java.getElement("tag.a.0");'
        'return ['
        '  links.size(),'
        '  links.text(),'
        '  links.get(0).text(),'
        '  links[0].attr("href"),'
        '  links.select("span").get(0).text(),'
        '  links[0].equals(links.get(0)),'
        '  String(links[99] === undefined)'
        '].join("|");',
      );

      expect(result.diagnostics, isEmpty);
      expect(
        result.values,
        <String>['1|正文一连载|正文一连载|/book/1|连载|true|true'],
      );
    });

    test('setContent 替换后的内容参与 getElement 解析', () async {
      final result = await _evaluate(
        'java.setContent("<div><a href=\\"/x\\">新正文</a></div>");'
        'return java.getElement("tag.a.0").text();',
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['新正文']);
    });

    test('@@ 前缀规则与默认规则等价', () async {
      final result = await _evaluate(
        'return java.getElement("@@tag.a.0").text();',
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['正文一连载']);
    });

    test('未带索引时返回全部匹配元素的 Elements', () async {
      final result = await _evaluate(
        'var links = java.getElement("tag.a");'
        'return ['
        '  links.size(),'
        '  links.get(1).text(),'
        '  links[1].attr("href")'
        '].join("|");',
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['2|正文二|/book/2']);
    });

    test('末段提取器不改变返回的元素集合', () async {
      final result = await _evaluate(
        'var links = java.getElement("tag.a@href");'
        'return [links.size(), links.get(0).attr("href")].join("|");',
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['2|/book/1']);
    });

    test('无匹配返回空 Elements', () async {
      final result = await _evaluate(
        'var missing = java.getElement("tag.none");'
        'return ['
        '  missing.size(),'
        '  missing.text(),'
        '  String(missing.get(0) === null)'
        '].join("|");',
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['0||true']);
    });

    test('未支持能力按 E_CAPABILITY_UNSUPPORTED 拒绝', () async {
      for (final rule in <String>[
        '@js:result',
        '<js>result</js>',
        '{{result}}',
        ':正则',
        '//div',
        r'$.a',
      ]) {
        final result = await _evaluate(
          'return java.getElement(${jsonEncode(rule)});',
        );
        expect(result.values, isEmpty, reason: rule);
        expect(
          result.diagnostics.map((d) => d.code),
          contains(RuleDiagnosticCode.capabilityUnsupported),
          reason: rule,
        );
        final diagnostic = result.diagnostics.firstWhere(
          (d) => d.member == 'getElement',
        );
        expect(diagnostic.message, isNot(contains(rule)), reason: rule);
      }
    });

    test('多参调用按 E_CAPABILITY_UNSUPPORTED 拒绝', () async {
      final result = await _evaluate(
        'return java.getElement("tag.a", 1);',
      );

      expect(result.values, isEmpty);
      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.capabilityUnsupported),
      );
      expect(
        result.diagnostics.any((d) => d.member == 'getElement'),
        isTrue,
      );
    });

    test('getElements 仍返回字符串数组（既有返回不变）', () async {
      final result = await _evaluate(
        'var els = java.getElements("tag.a");'
        'return ['
        '  els.length,'
        '  typeof els[0],'
        '  els[0].indexOf("<a ") === 0'
        '].join("|");',
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['2|string|true']);
    });
  });
}
