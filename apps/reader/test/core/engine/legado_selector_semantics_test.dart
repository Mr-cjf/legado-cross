import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/css_rule.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/html_document_cache.dart';
import 'package:legado_cross/core/engine/html_xpath.dart';

const String _attrHtml = '''
<html><body>
<div id="box">
  <a xlink:href="/x" epub:type="note" xml:lang="en">链接</a>
  <div class="wrap"><span>内容</span></div>
</div>
</body></html>
''';

const String _listHtml = '''
<html><body>
<ul id="list">
  <li>0</li><li>1</li><li>2</li><li>3</li><li>4</li><li>5</li>
</ul>
</body></html>
''';

const String _anchorHtml = '''
<html><body>
<div class="links">
  <a href="1">一</a><a href="2">二</a><a href="3">三</a><a href="4">四</a><a href="5">五</a>
</div>
</body></html>
''';

const String _textHtml =
    '<html><body><div><p>甲</p><p>乙</p></div></body></html>';

const String _xml =
    '<?xml version="1.0" encoding="utf-8"?>'
    '<rss><channel><item><title>A</title></item>'
    '<item><title>B</title></item></channel></rss>';

const String _scriptHtml = '''
<html><body>
<div id="article"><script>var ad = "广告";</script><style>.ad{display:none}</style><p>正文<script>track();</script></p></div>
</body></html>
''';

/// 直接调用 Legado 默认路径的 CSS 规则求值。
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

/// 直接调用 Legado 默认路径并返回诊断。
List<JsDiagnostic> _legadoDiagnostics(String content, String rule) {
  final diagnostics = <JsDiagnostic>[];
  CssRule.evaluate(
    content,
    rule,
    all: true,
    logs: <String>[],
    legadoDefault: true,
    diagnostics: diagnostics,
  );
  return diagnostics;
}

List<String> _li(String rule) => _legado(_listHtml, rule);

void main() {
  final engine = DefaultRuleEngine();

  Future<RuleResponse> run(
    String rule, {
    Object? content = _attrHtml,
    RuleResultMode mode = RuleResultMode.all,
  }) {
    return engine.evaluate(
      RuleRequest(
        rule: rule,
        content: content,
        mode: mode,
        context: const RuleContext(),
      ),
    );
  }

  group('阶段1：带冒号的命名空间属性名（Legado 默认路径）', () {
    test('a@xlink:href / a@epub:type / a@xml:lang 提取属性值且无 css-pseudo 诊断', () {
      expect(_legado(_attrHtml, 'a@xlink:href'), <String>['/x']);
      expect(_legado(_attrHtml, 'a@epub:type'), <String>['note']);
      expect(_legado(_attrHtml, 'a@xml:lang'), <String>['en']);

      for (final rule in <String>[
        'a@xlink:href',
        'a@epub:type',
        'a@xml:lang',
      ]) {
        final diagnostics = _legadoDiagnostics(_attrHtml, rule);
        expect(
          diagnostics,
          isEmpty,
          reason: '$rule 不应产生任何诊断（尤其不应有 css-pseudo:*）',
        );
      }
    });

    test('引擎入口 @@a@<命名空间属性> 取到属性值', () async {
      final xlink = await run('@@a@xlink:href');
      expect(xlink.values, <String>['/x']);
      final epub = await run('@@a@epub:type');
      expect(epub.values, <String>['note']);
      final xmlLang = await run('@@a@xml:lang');
      expect(xmlLang.values, <String>['en']);
    });

    test('末段像属性名但作用域元素无该属性时回落当选择器', () {
      // div#box 与 div.wrap 都没有 span 属性，末段 span 回落为标签选择器。
      expect(_legado(_attrHtml, 'div@span'), <String>['内容']);
    });

    test('真伪类仍报 css-pseudo:<name> 诊断（伪类扫描未被放宽）', () {
      final diagnostics = _legadoDiagnostics(_attrHtml, 'a:contains(链接)');
      expect(diagnostics, hasLength(1));
      expect(diagnostics.single.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostics.single.capability, 'css-pseudo:contains');
    });
  });

  group('阶段3：区间为闭区间（交叉推出）', () {
    test('[0:3] 含索引 3（4 个元素）', () {
      expect(_li('li[0:3]@text'), <String>['0', '1', '2', '3']);
    });

    test('[-1:0] 完整反转', () {
      expect(_li('li[-1:0]@text'), <String>['5', '4', '3', '2', '1', '0']);
    });

    test('[0:3:2] 步长', () {
      expect(_li('li[0:3:2]@text'), <String>['0', '2']);
    });

    test('省略端点 [start:] / [:end] / [:]', () {
      expect(_li('li[2:]@text'), <String>['2', '3', '4', '5']);
      expect(_li('li[:2]@text'), <String>['0', '1', '2']);
      expect(_li('li[:]@text'), <String>['0', '1', '2', '3', '4', '5']);
    });

    test('负索引与负端点归一化', () {
      expect(_li('li[-2]@text'), <String>['4']);
      expect(_li('li[-3:]@text'), <String>['3', '4', '5']);
      expect(_li('li[-1:-3]@text'), <String>['5', '4', '3']);
    });

    test('first 模式取区间首个元素', () {
      expect(_legado(_listHtml, 'li[0:3]@text', all: false), <String>['0']);
      expect(_legado(_listHtml, 'li[-1:0]@text', all: false), <String>['5']);
    });
  });

  group('阶段4：! 排除、列表反向与 children 等价', () {
    test('[!0] 排除单个索引', () {
      expect(_li('li[!0]@text'), <String>['1', '2', '3', '4', '5']);
    });

    test('[!0:3] 排除闭区间', () {
      expect(_li('li[!0:3]@text'), <String>['4', '5']);
    });

    test('[!0,2] 混合排除', () {
      expect(_li('li[!0,2]@text'), <String>['1', '3', '4', '5']);
    });

    test('@ 分段里的 !0:3 排除（tag.a@!0:3@text）', () {
      expect(_legado(_anchorHtml, 'tag.a@!0:3@text'), <String>['五']);
    });

    test('规则最前面加 - 前缀使结果列表反序', () {
      expect(_legado(_listHtml, '-tag.li@text'), <String>[
        '5',
        '4',
        '3',
        '2',
        '1',
        '0',
      ]);
      expect(_legado(_listHtml, '-tag.li@text', all: false), <String>['5']);
    });

    test('- 前缀 + :正则 也反序（-:pattern）', () {
      const html = '<html><body><p>1</p><p>2</p><p>3</p></body></html>';
      expect(_legado(html, r'-:\d'), <String>['3', '2', '1']);
      expect(_legado(html, r'-:\d', all: false), <String>['3']);
    });

    test('head@.1@text 等价 head@[1]@text 等价 head@children[1]@text', () {
      // 用 ul/li 验证同一等价关系：纯索引 @ 分段以当前作用域元素的 children 为基数。
      expect(_li('ul@.1@text'), <String>['1']);
      expect(_li('ul@[1]@text'), <String>['1']);
      expect(_li('ul@children[1]@text'), <String>['1']);
    });
  });

  group('A2.1 已补齐能力回归', () {
    test('.0 索引', () {
      expect(_li('li.0@text'), <String>['0']);
    });

    test('.-1 负索引', () {
      expect(_li('li.-1@text'), <String>['5']);
    });

    test('[0,1,2] 索引列表', () {
      expect(_li('li[0,1,2]@text'), <String>['0', '1', '2']);
    });

    test('children 步骤', () {
      expect(_li('ul.children@text'), <String>['0', '1', '2', '3', '4', '5']);
    });

    test('class./id./tag./text. 步骤', () {
      expect(_legado(_attrHtml, 'class.wrap@text'), <String>['内容']);
      expect(_legado(_attrHtml, 'id.box@tag'), <String>['div']);
      expect(_li('tag.li@text'), <String>['0', '1', '2', '3', '4', '5']);
      expect(_legado(_textHtml, 'tag.p.text.甲@text'), <String>['甲']);
    });

    test('@ 顶层分段', () {
      expect(_legado(_anchorHtml, 'class.links@tag.a@text'), <String>[
        '一',
        '二',
        '三',
        '四',
        '五',
      ]);
    });
  });

  group('Legado 提取器：@html 移除 script/style，@all 保留', () {
    test('@html 移除元素内的 script / style 内容', () {
      final values = _legado(_scriptHtml, 'id.article@html');
      expect(values, hasLength(1));
      final html = values.single;
      expect(html, contains('id="article"'));
      expect(html, contains('<p>正文</p>'));
      expect(html, isNot(contains('<script')));
      expect(html, isNot(contains('track()')));
      expect(html, isNot(contains('var ad')));
      expect(html, isNot(contains('<style')));
      expect(html, isNot(contains('.ad{display:none}')));
    });

    test('@outerHtml 与 @html 同样移除 script / style', () {
      expect(
        _legado(_scriptHtml, 'id.article@outerHtml'),
        _legado(_scriptHtml, 'id.article@html'),
      );
    });

    test('@all 保留 script / style（不移除）', () {
      final all = _legado(_scriptHtml, 'id.article@all').single;
      expect(all, contains('<script>var ad = "广告";</script>'));
      expect(all, contains('<style>.ad{display:none}</style>'));
      expect(all, contains('track()'));
    });

    test('无 script/style 时 @html 结果与 @all 一致（行为未变）', () {
      final html = _legado(_attrHtml, 'div#box@html').single;
      expect(html, contains('<div id="box">'));
      expect(html, contains('<span>内容</span>'));
      expect(html, contains('xlink:href="/x"'));
      expect(html, _legado(_attrHtml, 'div#box@all').single);
    });

    test('移除只发生在本次提取，不污染共享缓存文档', () {
      final first = _legado(_scriptHtml, 'id.article@html').single;
      expect(first, isNot(contains('<script')));
      // 同一份内容（命中 HtmlDocumentCache 同一文档）再取 @all 仍含 script/style。
      final all = _legado(_scriptHtml, 'id.article@all').single;
      expect(all, contains('<script>var ad = "广告";</script>'));
      expect(all, contains('<style>.ad{display:none}</style>'));
      // 再取一次 @html 结果稳定。
      expect(_legado(_scriptHtml, 'id.article@html').single, first);
    });

    test('引擎入口 @@id.article@html / @@id.article@all 与 @css 路径生效', () async {
      final html = await run('@@id.article@html', content: _scriptHtml);
      expect(html.values.single, isNot(contains('<script')));
      final all = await run('@@id.article@all', content: _scriptHtml);
      expect(all.values.single, contains('<script>var ad = "广告";</script>'));
      final css = await run('@css:#article@html', content: _scriptHtml);
      expect(css.values.single, isNot(contains('<script')));
    });
  });

  group('XPath 诊断与 nodeToText', () {
    test('基础 XPath 文本提取', () {
      final logs = <String>[];
      final values = HtmlXPath.evaluate(
        _xml,
        '//item/title/text()',
        all: true,
        logs: logs,
      );
      expect(values, <String>['A', 'B']);
    });

    test('xpath:<function> 诊断（未接入的外部资源函数）', () {
      final logs = <String>[];
      final diagnostics = <JsDiagnostic>[];
      final values = HtmlXPath.evaluate(
        _xml,
        "doc('x')",
        all: true,
        logs: logs,
        diagnostics: diagnostics,
      );
      expect(values, isEmpty);
      expect(diagnostics, hasLength(1));
      expect(diagnostics.single.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostics.single.capability, 'xpath:doc');
    });

    test('xpath 诊断（求值期能力不足：未知函数）', () {
      final logs = <String>[];
      final diagnostics = <JsDiagnostic>[];
      final values = HtmlXPath.evaluate(
        _xml,
        '//item[nosuchfn()]',
        all: true,
        logs: logs,
        diagnostics: diagnostics,
      );
      expect(values, isEmpty);
      expect(diagnostics, hasLength(1));
      expect(diagnostics.single.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostics.single.capability, 'xpath');
    });

    test('XPathParserException 语法错误只写日志不产诊断', () {
      final logs = <String>[];
      final diagnostics = <JsDiagnostic>[];
      final values = HtmlXPath.evaluate(
        _xml,
        '//item[',
        all: true,
        logs: logs,
        diagnostics: diagnostics,
      );
      expect(values, isEmpty);
      expect(diagnostics, isEmpty);
      expect(logs.any((line) => line.contains('语法错误')), isTrue);
    });
  });

  group('XPath 解析 / 转换缓存', () {
    test('同一 HTML 两次 parseHtmlAsXml 命中转换缓存并返回同一实例', () {
      const html =
          '<html><body><div class="cache-probe">缓存命中</div></body></html>';
      final docBefore = HtmlDocumentCache.debugParseCount;
      final convertBefore = HtmlXPath.debugXmlConvertCount;

      final first = HtmlXPath.parseHtmlAsXml(html);
      expect(HtmlDocumentCache.debugParseCount, docBefore + 1);
      expect(HtmlXPath.debugXmlConvertCount, convertBefore + 1);
      final xml = first.toXmlString();
      expect(xml, contains('class="cache-probe"'));
      expect(xml, contains('缓存命中'));

      final second = HtmlXPath.parseHtmlAsXml(html);
      expect(identical(second, first), isTrue);
      expect(HtmlDocumentCache.debugParseCount, docBefore + 1);
      expect(HtmlXPath.debugXmlConvertCount, convertBefore + 1);
    });

    test('同一合法 XML 两次求值命中解析缓存，结果一致', () {
      const xml =
          '<?xml version="1.0"?><rss><channel>'
          '<item><title>缓存甲</title></item>'
          '<item><title>缓存乙</title></item>'
          '</channel></rss>';
      final docBefore = HtmlDocumentCache.debugParseCount;
      final parseBefore = HtmlXPath.debugXmlParseCount;

      final first = HtmlXPath.evaluate(
        xml,
        '//item/title/text()',
        all: true,
        logs: <String>[],
      );
      expect(first, <String>['缓存甲', '缓存乙']);
      expect(HtmlXPath.debugXmlParseCount, parseBefore + 1);
      expect(HtmlDocumentCache.debugParseCount, docBefore);

      final second = HtmlXPath.evaluate(
        xml,
        '//item/title/text()',
        all: true,
        logs: <String>[],
      );
      expect(second, <String>['缓存甲', '缓存乙']);
      expect(HtmlXPath.debugXmlParseCount, parseBefore + 1);
      expect(HtmlDocumentCache.debugParseCount, docBefore);
    });

    test('同一 HTML 两次求值复用同一次转换（回退路径不重复转换）', () {
      const html =
          '<html><body><ul class="xpath-cache">'
          '<li>甲<br></li><li>乙</li></ul></body></html>';
      final docBefore = HtmlDocumentCache.debugParseCount;
      final convertBefore = HtmlXPath.debugXmlConvertCount;

      final first = HtmlXPath.evaluate(
        html,
        '//li/text()',
        all: true,
        logs: <String>[],
      );
      expect(first, <String>['甲', '乙']);
      expect(HtmlDocumentCache.debugParseCount, docBefore + 1);
      expect(HtmlXPath.debugXmlConvertCount, convertBefore + 1);

      final second = HtmlXPath.evaluate(
        html,
        '//li/text()',
        all: true,
        logs: <String>[],
      );
      expect(second, <String>['甲', '乙']);
      expect(HtmlDocumentCache.debugParseCount, docBefore + 1);
      expect(HtmlXPath.debugXmlConvertCount, convertBefore + 1);
    });

    test('转换缓存超出条目上限驱逐最旧条目，命中刷新最近使用顺序', () {
      final capacity = HtmlDocumentCache.maxEntries;
      expect(capacity, greaterThanOrEqualTo(2));
      final contents = <String>[
        for (var i = 0; i < capacity; i++)
          '<html><body><div class="evict-$i">$i</div></body></html>',
      ];
      final convertBefore = HtmlXPath.debugXmlConvertCount;
      final first = HtmlXPath.parseHtmlAsXml(contents[0]);
      final second = HtmlXPath.parseHtmlAsXml(contents[1]);
      for (var i = 2; i < capacity; i++) {
        HtmlXPath.parseHtmlAsXml(contents[i]);
      }
      expect(HtmlXPath.debugXmlConvertCount, convertBefore + capacity);

      // 命中条目 0（原本最旧）：刷新为最近使用，不重新转换。
      expect(identical(HtmlXPath.parseHtmlAsXml(contents[0]), first), isTrue);
      expect(HtmlXPath.debugXmlConvertCount, convertBefore + capacity);

      // 新条目入缓存：被驱逐的是条目 1，而不是刚命中的条目 0。
      HtmlXPath.parseHtmlAsXml('<html><body><div>新条目</div></body></html>');
      expect(HtmlXPath.debugXmlConvertCount, convertBefore + capacity + 1);

      expect(identical(HtmlXPath.parseHtmlAsXml(contents[0]), first), isTrue);
      expect(HtmlXPath.debugXmlConvertCount, convertBefore + capacity + 1);

      final secondAgain = HtmlXPath.parseHtmlAsXml(contents[1]);
      expect(identical(secondAgain, second), isFalse);
      expect(HtmlXPath.debugXmlConvertCount, convertBefore + capacity + 2);
    });
  });
}
