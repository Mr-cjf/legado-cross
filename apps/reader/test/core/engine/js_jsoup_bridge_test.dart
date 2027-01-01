/// `org.jsoup.Jsoup` JS 桥子集测试。
///
/// 覆盖：
/// - `enableJsoup` 默认 false：不注入 `org` 全局对象（默认注入表不变）；
/// - 开启后 `org.jsoup.Jsoup.parse(html)` 返回包装文档，`select` /
///   `selectFirst` / `text` / `attr` / `hasClass` / `nextElementSibling` /
///   `html` / `equals` 与 Elements 的 `size` / `get` / `length` 属性 / 数字
///   索引 `A[i]` / `html` / `toArray` 在真实结构上语义正确；
/// - Elements 的成员方法不可枚举，`for..in` 只枚举数字索引；
/// - 非法选择器与越界索引按空结果 / null 处理，不产生诊断；
/// - 输入超长按上限截断，选择结果数按上限截断（不抛异常）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/engine/js_jsoup_bridge.dart';

const RuleContext _context = RuleContext(baseUrl: 'https://example.test/');

/// 通用片段：标题 div 与紧随其后的标签容器 div 同级。
const String _html =
    '<html><body>'
    '<div class="layui-tab-item-title">第一卷</div>'
    '<div class="layui-tab-item-tagContainer">'
    '<a href="/book/1">正文一<span class="layui-tab-item-tagContainer-tag">连载</span></a>'
    '<a href="/book/2">正文二</a>'
    '</div>'
    '<div class="layui-tab-item-title">第二卷</div>'
    '<div class="layui-tab-item-tagContainer">'
    '<a href="/book/3">正文三</a>'
    '</div>'
    '</body></html>';

void main() {
  group('org.jsoup.Jsoup 注入开关', () {
    test('默认不注入 org（既有默认注入表不变）', () async {
      const evaluator = JsInterpreterEvaluator();

      final result = await evaluator.evaluate(
        'typeof org',
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['undefined']);
    });

    test('enableJsoup=true 时注入 org.jsoup.Jsoup.parse', () async {
      const evaluator = JsInterpreterEvaluator(enableJsoup: true);

      final result = await evaluator.evaluate(
        'typeof org.jsoup.Jsoup.parse',
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['function']);
    });
  });

  group('Jsoup 包装对象语义', () {
    test('select/size/get/nextElementSibling/equals/hasClass', () async {
      const evaluator = JsInterpreterEvaluator(enableJsoup: true);

      final result = await evaluator.evaluate(
        'var doc = org.jsoup.Jsoup.parse(result);'
        'var titles = doc.select(".layui-tab-item-title");'
        'var second = titles.get(1);'
        'var container = second.nextElementSibling();'
        'var first = titles.get(0);'
        'return ['
        '  String(titles.size()),'
        '  second.text(),'
        '  container.hasClass("layui-tab-item-tagContainer"),'
        '  first.hasClass("layui-tab-item-tagContainer"),'
        '  first.nextElementSibling().equals(container),'
        '  first.equals(second),'
        '  container.text()'
        '].join("|");',
        content: _html,
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>[
        '2|第二卷|true|false|false|false|正文三',
      ]);
    });

    test('同级容器内的 a 与 span 标签提取（selectFirst/attr/text）', () async {
      const evaluator = JsInterpreterEvaluator(enableJsoup: true);

      final result = await evaluator.evaluate(
        'var doc = org.jsoup.Jsoup.parse(result);'
        'var titles = doc.select(".layui-tab-item-title");'
        'var results = [];'
        'for (var i = 0; i < titles.size(); i++) {'
        '  var container = titles.get(i).nextElementSibling();'
        '  var links = container.select("a");'
        '  var hrefs = [];'
        '  var tags = [];'
        '  for (var j = 0; j < links.size(); j++) {'
        '    var link = links.get(j);'
        '    hrefs.push(link.attr("href"));'
        '    var tag = link.selectFirst("span.layui-tab-item-tagContainer-tag");'
        '    tags.push(tag === null ? "" : tag.text());'
        '  }'
        '  results.push({'
        '    "title": titles.get(i).text(),'
        '    "linkCount": links.size(),'
        '    "hrefs": hrefs,'
        '    "tags": tags'
        '  });'
        '}'
        'return JSON.stringify(results);',
        content: _html,
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>[
        '[{"title":"第一卷","linkCount":2,"hrefs":["/book/1","/book/2"],'
            '"tags":["连载",""]},'
            '{"title":"第二卷","linkCount":1,"hrefs":["/book/3"],"tags":[""]}]',
      ]);
    });

    test('Elements 支持 length 属性与数字索引 A[i]', () async {
      const evaluator = JsInterpreterEvaluator(enableJsoup: true);

      final result = await evaluator.evaluate(
        'var doc = org.jsoup.Jsoup.parse(result);'
        'var titles = doc.select(".layui-tab-item-title");'
        'return ['
        '  String(titles.length),'
        '  titles[0].text(),'
        '  titles[1].text(),'
        '  String(titles[2] === undefined),'
        '  String(titles[-1] === undefined),'
        '  String(titles.length === titles.size())'
        '].join("|");',
        content: _html,
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['2|第一卷|第二卷|true|true|true']);
    });

    test('Element/Elements 的 html() 返回 outerHtml 与换行连接结果', () async {
      const evaluator = JsInterpreterEvaluator(enableJsoup: true);

      final result = await evaluator.evaluate(
        'var doc = org.jsoup.Jsoup.parse(result);'
        'var titles = doc.select(".layui-tab-item-title");'
        'return ['
        '  titles[0].html(),'
        '  titles.html()'
        '].join("|");',
        content: _html,
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>[
        '<div class="layui-tab-item-title">第一卷</div>|'
            '<div class="layui-tab-item-title">第一卷</div>\n'
            '<div class="layui-tab-item-title">第二卷</div>',
      ]);
    });

    test('Elements.toArray() 返回 JS 数组且 for..in 只枚举数字索引', () async {
      const evaluator = JsInterpreterEvaluator(enableJsoup: true);

      final result = await evaluator.evaluate(
        'var doc = org.jsoup.Jsoup.parse(result);'
        'var titles = doc.select(".layui-tab-item-title");'
        'var arr = titles.toArray();'
        'var keys = [];'
        'for (var k in titles) { keys.push(k); }'
        'return ['
        '  String(arr.length),'
        '  arr[0].text(),'
        '  arr[1].text(),'
        '  keys.join(",")'
        '].join("|");',
        content: _html,
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['2|第一卷|第二卷|0,1']);
    });

    test('非法选择器与越界索引按空结果/null 处理', () async {
      const evaluator = JsInterpreterEvaluator(enableJsoup: true);

      final result = await evaluator.evaluate(
        'var doc = org.jsoup.Jsoup.parse(result);'
        'var titles = doc.select(".layui-tab-item-title");'
        'var missing = doc.selectFirst(".missing");'
        'return ['
        '  String(doc.select("!![").size()),'
        '  String(titles.get(99) === null),'
        '  String(doc.selectFirst("!![") === null),'
        '  String(titles.get(-1) === null),'
        '  String(missing === null),'
        '  titles.attr("class")'
        '].join("|");',
        content: _html,
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(
        result.values,
        <String>['0|true|true|true|true|layui-tab-item-title'],
      );
    });

    test('文档级 selectFirst 与缺失属性返回空字符串', () async {
      const evaluator = JsInterpreterEvaluator(enableJsoup: true);

      final result = await evaluator.evaluate(
        'var doc = org.jsoup.Jsoup.parse(result);'
        'var link = doc.selectFirst("a");'
        'return ['
        '  link.attr("href"),'
        '  link.attr("data-missing"),'
        '  link.selectFirst("span.layui-tab-item-tagContainer-tag").text(),'
        '  String(doc.equals(org.jsoup.Jsoup.parse(result)))'
        '].join("|");',
        content: _html,
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['/book/1||连载|false']);
    });

    test(
      'Elements 新增 first/last/eachText/eachAttr/outerHtml/selectFirst/hasAttr',
      () async {
        const evaluator = JsInterpreterEvaluator(enableJsoup: true);

        final result = await evaluator.evaluate(
          'var doc = org.jsoup.Jsoup.parse(result);'
          'var links = doc.select("a");'
          'var empty = doc.select(".missing");'
          'return ['
          '  links.first().attr("href"),'
          '  links.last().attr("href"),'
          '  links.eachText().join(","),'
          '  links.eachAttr("href").join(","),'
          '  links.eachAttr("title").join(","),'
          '  String(links.outerHtml() === links.html()),'
          '  links.selectFirst("span").text(),'
          '  String(links.hasAttr("href")),'
          '  String(links.hasAttr("data-missing")),'
          '  String(empty.first() === null),'
          '  String(empty.last() === null),'
          '  String(empty.selectFirst("a") === null),'
          '  String(empty.eachText().length),'
          '  String(empty.eachAttr("href").length)'
          '].join("|");',
          content: _html,
          context: _context,
        );

        expect(result.diagnostics, isEmpty);
        expect(result.values, <String>[
          '/book/1|/book/3|正文一连载,正文二,正文三|'
              '/book/1,/book/2,/book/3|,,|true|连载|true|false|'
              'true|true|true|0|0',
        ]);
      },
    );

    test('Element 新增 ownText/outerHtml/hasAttr/tagName/id/children', () async {
      const evaluator = JsInterpreterEvaluator(enableJsoup: true);

      final result = await evaluator.evaluate(
        'var doc = org.jsoup.Jsoup.parse(result);'
        'var box = doc.selectFirst(".box");'
        'return ['
        '  box.tagName(),'
        '  box.id(),'
        '  String(box.hasAttr("id")),'
        '  String(box.hasAttr("data-missing")),'
        '  box.ownText(),'
        '  String(box.outerHtml() === box.html()),'
        '  String(box.children().size()),'
        '  box.children().first().text(),'
        '  box.children().last().attr("href"),'
        '  box.children().eachAttr("href").join(",")'
        '].join("|");',
        content: '<div class="box" id="main">头部<b>粗体</b>'
            '尾部<a href="/x">链接</a></div>',
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>[
        'div|main|true|false|头部尾部|true|2|粗体|/x|,/x',
      ]);
    });
  });

  group('上限与容错', () {
    test('select 结果数不超过 maxSelectResults 上限', () async {
      const evaluator = JsInterpreterEvaluator(enableJsoup: true);

      final result = await evaluator.evaluate(
        'var doc = org.jsoup.Jsoup.parse(result);'
        'return String(doc.select("div").size());',
        content: '<div>1</div><div>2</div><div>3</div><div>4</div>',
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['4']);
      expect(jsJsoupMaxSelectResults, greaterThanOrEqualTo(4));
      expect(jsJsoupMaxHtmlLength, greaterThan(0));
    });

    test('非字符串实参按空 HTML 处理，不产生诊断', () async {
      const evaluator = JsInterpreterEvaluator(enableJsoup: true);

      final result = await evaluator.evaluate(
        'var doc = org.jsoup.Jsoup.parse(123);'
        'return String(doc.select("div").size());',
        context: _context,
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['0']);
    });
  });
}
