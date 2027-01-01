import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/css_rule.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';

/// 得奇小说列表条目的简介结构：`<div class="update"><span>简介：</span>...`。
/// 直接文本节点为 `    第一段\n第二段`，`简介：` 在子元素 `span` 内。
const String _bookBoxHtml = '''
<html><body>
<div class="bookbox">
  <h4 class="bookname"><a href="/books/1747/">斗破苍穹</a></h4>
  <div class="update"><span>简介：</span>    第一段
第二段</div>
</div>
</body></html>
''';

/// 多个直接文本节点被子元素隔开。
const String _multiNodesHtml =
    '<html><body><div class="update">第一段<span>简介：</span>\n第二段</div>'
    '</body></html>';

/// 只有后代元素文本，没有直接文本节点。
const String _descendantOnlyHtml =
    '<html><body><div class="update"><span>简介：</span></div></body></html>';

const String _emptyHtml =
    '<html><body><div class="update">   \n  </div></body></html>';

const String _noMatchHtml =
    '<html><body><div class="other">别处文本</div></body></html>';

/// NBSP（0xA0）大于 `' '`：Kotlin `trim { it <= ' ' }` 不裁剪它。
const String _nbspHtml =
    '<html><body><div class="update">甲<span>x</span>\u00A0乙</div>'
    '</body></html>';

/// 各项既有提取器的对照结构。
const String _extractorsHtml =
    '<html><body>'
    '<a class="link" href="/books/1747/" data-id="42" title="书">链接<span>子</span></a>'
    '</body></html>';

/// 直接调用 Legado 默认路径的规则求值（与 legado_selector_semantics_test 同风格）。
List<String> _legado(String content, String rule, {bool all = true}) {
  return CssRule.evaluate(
    content,
    rule,
    all: all,
    logs: <String>[],
    legadoDefault: true,
    diagnostics: <JsDiagnostic>[],
  );
}

void main() {
  final engine = DefaultRuleEngine();

  Future<RuleResponse> run(
    String rule, {
    Object? content = _bookBoxHtml,
    RuleResultMode mode = RuleResultMode.first,
    RuleContext context = const RuleContext(),
  }) {
    return engine.evaluate(
      RuleRequest(rule: rule, content: content, mode: mode, context: context),
    );
  }

  group('@textNodes 提取（Legado AnalyzeByJSoup 语义）', () {
    test('只取直接文本节点并逐个裁剪，按 \\n 连接，不含子元素文本', () {
      expect(_legado(_bookBoxHtml, '.update@textNodes'), <String>['第一段\n第二段']);
    });

    test('被元素隔开的多个直接文本节点按出现顺序用 \\n 连接', () {
      expect(_legado(_multiNodesHtml, '.update@textNodes'), <String>[
        '第一段\n第二段',
      ]);
    });

    test('对照：@text 仍取聚合全文（含子元素「简介：」）', () {
      expect(_legado(_bookBoxHtml, '.update@text'), <String>[
        '简介：    第一段\n第二段',
      ]);
      expect(_legado(_multiNodesHtml, '.update@text'), <String>['第一段简介：\n第二段']);
    });

    test('只有后代元素文本时 textNodes 为空，@text 仍有结果', () {
      expect(_legado(_descendantOnlyHtml, '.update@textNodes'), isEmpty);
      expect(_legado(_descendantOnlyHtml, '.update@text'), <String>['简介：']);
    });

    test('空白文本节点被过滤；空元素返回空', () {
      expect(_legado(_emptyHtml, '.update@textNodes'), isEmpty);
    });

    test('选择器无匹配时返回空', () {
      expect(_legado(_noMatchHtml, '.update@textNodes'), isEmpty);
    });

    test('只按字符码 <= 0x20 裁剪，NBSP 保留', () {
      expect(_legado(_nbspHtml, '.update@textNodes'), <String>['甲\n\u00A0乙']);
    });

    test('显式 CSS 路径 .update@textNodes 同样走 textNodes 提取', () {
      expect(
        CssRule.evaluate(
          _bookBoxHtml,
          '.update@textNodes',
          all: true,
          logs: <String>[],
        ),
        <String>['第一段\n第二段'],
      );
    });

    test('引擎入口 .update@textNodes 识别为「选择器 .update + textNodes 取值」', () async {
      final response = await run('.update@textNodes');
      expect(response.values, <String>['第一段\n第二段']);
      expect(response.diagnostics, isEmpty);
      expect(
        response.logs.where((String l) => l.contains('textNodes')),
        isEmpty,
        reason: 'textNodes 不应被当成选择器或属性名而产生日志',
      );
    });
  });

  group('既有提取器不受 @textNodes 影响', () {
    test('text / ownText 行为不变', () {
      expect(_legado(_extractorsHtml, 'a@text'), <String>['链接子']);
      expect(_legado(_extractorsHtml, 'a@ownText'), <String>['链接']);
    });

    test('tag / innerHtml / html / all 行为不变', () {
      expect(_legado(_extractorsHtml, 'a@tag'), <String>['a']);
      expect(_legado(_extractorsHtml, 'a@innerHtml'), <String>[
        '链接<span>子</span>',
      ]);
      final html = _legado(_extractorsHtml, 'a@html').single;
      expect(html, contains('href="/books/1747/"'));
      expect(html, contains('<span>子</span>'));
      expect(_legado(_extractorsHtml, 'a@all'), <String>[html]);
    });

    test('属性名提取行为不变', () {
      expect(_legado(_extractorsHtml, 'a@href'), <String>['/books/1747/']);
      expect(_legado(_extractorsHtml, 'a@data-id'), <String>['42']);
      expect(_legado(_extractorsHtml, 'a@title'), <String>['书']);
    });
  });
}
