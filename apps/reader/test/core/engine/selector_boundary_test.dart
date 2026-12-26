import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';

const _html = '<b data-k="&lt;/js&gt;">书名</b><i>备用</i>';
const _css = '@css:b[data-k="</js>"]@text';
const _quotedTag =
    '''if(baseUrl.match(/catalog/)){result=java.getString('$_css')}'''
    '''else{result=java.getString("")}''';

Future<RuleResponse> _evaluate(String rule) => DefaultRuleEngine().evaluate(
  RuleRequest(
    rule: rule,
    content: _html,
    context: const RuleContext(baseUrl: 'https://example.test/catalog'),
  ),
);

void main() {
  test('正则中的引号及转义斜杠不影响外层 ||', () async {
    const rule =
        r'''@js:if (baseUrl . match ( /a\/'b/ )){result=java.getString("@css:i@text")}'''
        r'''else{result=java.getString("")}||@css:b@text''';
    final result = await _evaluate(rule);
    expect(result.values, ['书名']);
    expect(result.diagnostics, isEmpty);
  });

  test('字符串中的结束标签不影响脚本、组合符和替换后缀', () async {
    final result = await _evaluate('<js>$_quotedTag</js>##书##新');
    expect(result.values, ['新名']);
    expect(result.diagnostics, isEmpty);

    final fallback = await _evaluate('<js>$_quotedTag</js>||@css:i@text');
    expect(fallback.values, ['书名']);
    expect(fallback.diagnostics, isEmpty);
  });

  test('JS 字面量扫描不干扰普通 CSS 组合规则', () async {
    for (final rule in ['@css:b@text', _css, '@css:x@text||$_css']) {
      final result = await _evaluate(rule);
      expect(result.values, ['书名'], reason: rule);
      expect(result.diagnostics, isEmpty, reason: rule);
    }
  });

  test('只有字符串中的结束标签时仍拒绝缺失闭合标签', () async {
    final result = await _evaluate('<js>$_quotedTag');
    expect(result.values, isEmpty);
    expect(result.logs, contains(contains('缺少 </js> 闭合标签')));
  });

  test('拒绝真正结束标签后的尾随代码、第二段标签和额外语句', () async {
    for (final rule in [
      '<js>$_quotedTag</js>tail()',
      '<js>$_quotedTag</js><js>$_quotedTag</js>',
      '<js>$_quotedTag;tail()</js>',
      'prefix<js>$_quotedTag</js>',
    ]) {
      final result = await _evaluate(rule);
      expect(result.values, isEmpty, reason: rule);
      expect(
        result.diagnostics.map((item) => item.code),
        contains('E_CAPABILITY_UNSUPPORTED'),
        reason: rule,
      );
    }
  });

  test('扫描正则边界后仍拒绝正则字符类和 flags', () async {
    for (final rule in [
      "@js:${_quotedTag.replaceFirst('/catalog/', "/[/'|]/")}||@css:i@text",
      "@js:${_quotedTag.replaceFirst('/catalog/', '/catalog/i')}||@css:i@text",
    ]) {
      final result = await _evaluate(rule);
      expect(result.values, ['备用'], reason: rule);
      expect(
        result.diagnostics.map((item) => item.code),
        contains('E_CAPABILITY_UNSUPPORTED'),
        reason: rule,
      );
    }
  });
}
