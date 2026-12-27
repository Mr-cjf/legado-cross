/// 「按 `baseUrl` 条件在两条静态选择器间二选一」的受限静态字段提取测试。
///
/// 全部字符、域名、选择器都是独创的虚构数据，不来自任何真实书源。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/conditional_static_selector.dart';

String _demoRule({
  String condition = r'page\.htm\?v=2',
  String matched = 'card-zone@title@text',
  String unmatched = 'entry-row@title@text',
}) =>
    '<js>\n'
    'if (baseUrl.match(/$condition/)){\n'
    '\tresult=(java.getString("$matched"));\n'
    '}else {\n'
    '\tresult=(java.getString("$unmatched"));\n'
    '}\n'
    '</js>';

void main() {
  group('ConditionalStaticSelector 识别与分支选择', () {
    test('识别整段 <js> 条件选择器，按 baseUrl 的字面包含选分支', () {
      final rule = ConditionalStaticSelector.tryParse(_demoRule());

      expect(rule, isNotNull);
      expect(rule!.condition, 'page.htm?v=2');
      expect(rule.matchedSelector, 'card-zone@title@text');
      expect(rule.unmatchedSelector, 'entry-row@title@text');

      expect(
        rule.selectorFor('https://demo.example/list/page.htm?v=2&from=1'),
        'card-zone@title@text',
      );
      expect(
        rule.selectorFor('https://demo.example/list/page.htm?v=1'),
        'entry-row@title@text',
      );
      expect(rule.matches('https://demo.example/list/page.htm?v=2'), isTrue);
      expect(rule.matches('https://demo.example/list/page.htm?v=20'), isTrue);
      expect(rule.matches('https://demo.example/list/page.htm?v=1'), isFalse);
    });

    test('裸脚本、@js: 前缀与 <js> 包裹是同一段文字', () {
      final wrapped = _demoRule();
      final bare = wrapped.substring(4, wrapped.length - 5).trim();
      expect(ConditionalStaticSelector.tryParse(bare), isNotNull);
      expect(ConditionalStaticSelector.tryParse('@js:$bare'), isNotNull);
      expect(ConditionalStaticSelector.tryParse('@JS:$bare'), isNotNull);
    });

    test('单引号、无外层括号、无分号的分支同样接受', () {
      const script =
          "if (baseUrl.match(/zone\\-item\\/detail/)) {"
          "result=java.getString('card-zone@title@text')"
          "} else { result=(java.getString('entry-row@title@text')) }";
      final rule = ConditionalStaticSelector.tryParse(script);

      expect(rule, isNotNull);
      expect(rule!.condition, 'zone-item/detail');
      expect(
        rule.selectorFor('https://demo.example/zone-item/detail-7'),
        'card-zone@title@text',
      );
      expect(
        rule.selectorFor('https://demo.example/other'),
        'entry-row@title@text',
      );
    });

    test('空选择器分支原样保留为空字符串', () {
      final rule = ConditionalStaticSelector.tryParse(
        _demoRule(matched: '', unmatched: 'entry-row@title@text'),
      );

      expect(rule, isNotNull);
      expect(rule!.matchedSelector, isEmpty);
      expect(
        rule.selectorFor('https://demo.example/list/page.htm?v=2'),
        isEmpty,
      );
      expect(
        rule.selectorFor('https://demo.example/list/page.htm?v=3'),
        'entry-row@title@text',
      );
    });

    test('条件字面量大小写敏感', () {
      final rule = ConditionalStaticSelector.tryParse(_demoRule())!;
      expect(
        rule.selectorFor('https://demo.example/list/PAGE.HTM?V=2'),
        'entry-row@title@text',
      );
    });
  });

  group('ConditionalStaticSelector 安全拒绝未支持结构', () {
    test('未转义的正则元字符一律拒绝', () {
      expect(
        ConditionalStaticSelector.tryParse(_demoRule(condition: 'page.*')),
        isNull,
      );
      expect(
        ConditionalStaticSelector.tryParse(_demoRule(condition: 'page+.htm')),
        isNull,
      );
      expect(
        ConditionalStaticSelector.tryParse(_demoRule(condition: 'page[0-9]')),
        isNull,
      );
    });

    test('转义字母类与未知转义一律拒绝', () {
      expect(
        ConditionalStaticSelector.tryParse(_demoRule(condition: r'page\d+')),
        isNull,
      );
      expect(
        ConditionalStaticSelector.tryParse(_demoRule(condition: r'page\whtm')),
        isNull,
      );
      expect(
        ConditionalStaticSelector.tryParse(_demoRule(condition: r'page\x2e')),
        isNull,
      );
    });

    test('正则 flags 或未闭合斜杠一律拒绝', () {
      expect(
        ConditionalStaticSelector.tryParse(
          _demoRule(condition: 'page\\.htm/i'),
        ),
        isNull,
      );
      expect(
        ConditionalStaticSelector.tryParse(
          '<js>if (baseUrl.match(/page\\.htm)) { result=(java.getString("a@text")); }'
          ' else { result=(java.getString("b@text")); }</js>',
        ),
        isNull,
      );
    });

    test('其它条件形态拒绝：result.match、取反、其它函数', () {
      final base = _demoRule();
      expect(
        ConditionalStaticSelector.tryParse(
          base.replaceFirst('baseUrl.match', 'result.match'),
        ),
        isNull,
      );
      expect(
        ConditionalStaticSelector.tryParse(
          base.replaceFirst('if (baseUrl.match', 'if (!baseUrl.match'),
        ),
        isNull,
      );
      expect(
        ConditionalStaticSelector.tryParse(
          base.replaceFirst('baseUrl.match', 'baseUrl.indexOf'),
        ),
        isNull,
      );
    });

    test('分支不是静态字符串常量：变量、拼接、多参数一律拒绝', () {
      expect(
        ConditionalStaticSelector.tryParse(
          _demoRule().replaceFirst(
            'result=(java.getString("card-zone@title@text"));',
            'result=(someValue);',
          ),
        ),
        isNull,
      );
      expect(
        ConditionalStaticSelector.tryParse(
          _demoRule().replaceFirst(
            'result=(java.getString("card-zone@title@text"));',
            'result=(java.getString("card-zone@title@text")+"tail");',
          ),
        ),
        isNull,
      );
      expect(
        ConditionalStaticSelector.tryParse(
          _demoRule().replaceFirst(
            'result=(java.getString("card-zone@title@text"));',
            'result=(java.getString("card-zone@title@text", 1));',
          ),
        ),
        isNull,
      );
    });

    test('多余语句、else if、尾随代码一律拒绝', () {
      expect(
        ConditionalStaticSelector.tryParse('var x=1;${_demoRule()}'),
        isNull,
      );
      expect(
        ConditionalStaticSelector.tryParse(
          _demoRule().replaceFirst('}else {', '}else if (true) {'),
        ),
        isNull,
      );
      expect(
        ConditionalStaticSelector.tryParse(
          _demoRule().replaceFirst('</js>', 'var y=2;</js>'),
        ),
        isNull,
      );
    });

    test('两条分支都空、空串与超长文本、普通选择器都返回 null', () {
      expect(
        ConditionalStaticSelector.tryParse(
          _demoRule(matched: '', unmatched: ''),
        ),
        isNull,
      );
      expect(ConditionalStaticSelector.tryParse(''), isNull);
      expect(ConditionalStaticSelector.tryParse(null), isNull);
      expect(
        ConditionalStaticSelector.tryParse('class.sample-panel@html'),
        isNull,
      );
      final longRule = _demoRule().replaceFirst(
        '<js>',
        '<js>${' ' * ConditionalStaticSelector.maxScriptLength}',
      );
      expect(ConditionalStaticSelector.tryParse(longRule), isNull);
      final longSelector = 'x' * 600;
      expect(
        ConditionalStaticSelector.tryParse(_demoRule(matched: longSelector)),
        isNull,
      );
    });
  });
}
