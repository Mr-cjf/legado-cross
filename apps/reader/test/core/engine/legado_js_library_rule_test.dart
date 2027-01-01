import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';

/// 得奇小说书源 `jsLib` 的 `towan` 字数格式化函数。
///
/// 站点原实现只做 `document.write(Math.round(parseInt(e)/10000))`；书源
/// `jsLib` 版本按字数大小返回 `e + "字"`（< 1e4）或保留 1 位小数的
/// `(e / 1e4).toFixed(1) + "万字"`。
const String _jsLib = r'''function towan(e) {
    if(!e) return;
    if (e < 1e4) {
        return e + "字";
    } else {
        return (e / 1e4).toFixed(1) + "万字";
    }
}''';

/// 列表条目 HTML：与站点 bookbox 结构一致，`字数：<script>towan('…')</script>万字`。
const String _item548 = '''
<div class="bookbox"><div class="bookinfo">
  <h4 class="bookname"><a href="https://www.deqixss.com/books/8418/">书甲</a></h4>
  <div class="author">作者：甲</div>
  <div class="author">字数：<script>towan('5487533')</script>万字</div>
  <div class="update"><span>简介：</span>第一段
第二段</div>
</div></div>
''';

/// 整页列表：两个 bookbox，各自带自己的 `script towan(...)`。
const String _listPageHtml = '''
<html><body>
<div class="bookbox"><div class="bookinfo">
  <h4 class="bookname"><a href="https://www.deqixss.com/books/8418/">书甲</a></h4>
  <div class="author">作者：甲</div>
  <div class="author">字数：<script>towan('5487533')</script>万字</div>
  <div class="update"><span>简介：</span>第一段
第二段</div>
</div></div>
<div class="bookbox"><div class="bookinfo">
  <h4 class="bookname"><a href="https://www.deqixss.com/books/1747/">书乙</a></h4>
  <div class="author">作者：乙</div>
  <div class="author">字数：<script>towan('4800992')</script>万字</div>
  <div class="update"><span>简介：</span>乙简介</div>
</div></div>
</body></html>
''';

/// 详情页 `ruleBookInfo.wordCount` 的实际规则（可选链 + `eval`）。
const String _detailWordCountRule = r'''<js>
let size = result?.match(/towan\('(\d+)'\)/)?.[0];
eval(size || "")
</js>''';

const String _detailHtml =
    r'''<html><body><div class="itemtxt">字数：<script>towan('6438622')</script>万字</div></body></html>''';

/// 列表条目字数规则：对条目内 `//script/text()` 的结果做 `eval`。
const String _listWordCountRule = "//script/text()@js:\nif(result){\n\t eval(result)\n}";

void main() {
  final engine = DefaultRuleEngine(jsEvaluator: const JsInterpreterEvaluator());

  Future<RuleResponse> run(
    String rule, {
    Object? content,
    RuleResultMode mode = RuleResultMode.first,
    RuleContext context = const RuleContext(),
  }) {
    return engine.evaluate(
      RuleRequest(rule: rule, content: content, mode: mode, context: context),
    );
  }

  group('bookList 条目上下文（XPath 在条目内求值）', () {
    test('列表选出的每个 bookbox 只含自身 script；条目内 //script/text() 只取自身 towan', () async {
      final list = await run(
        '.bookbox',
        content: _listPageHtml,
        mode: RuleResultMode.all,
        context: const RuleContext(
          cssElementAsHtml: true,
          xpathElementAsXml: true,
        ),
      );
      expect(list.values, hasLength(2));
      final first = list.values[0];
      final second = list.values[1];
      expect("towan('5487533')".allMatches(first).length, 1);
      expect(first.contains("towan('4800992')"), isFalse);
      expect("towan('4800992')".allMatches(second).length, 1);
      expect(second.contains("towan('5487533')"), isFalse);

      final firstScripts = await run(
        '//script/text()',
        content: first,
        mode: RuleResultMode.all,
      );
      final secondScripts = await run(
        '//script/text()',
        content: second,
        mode: RuleResultMode.all,
      );
      expect(firstScripts.values, <String>["towan('5487533')"]);
      expect(secondScripts.values, <String>["towan('4800992')"]);

      // 对照：同一表达式在整页上会取到两个 script，条目隔离来自条目上下文。
      final pageScripts = await run(
        '//script/text()',
        content: _listPageHtml,
        mode: RuleResultMode.all,
      );
      expect(pageScripts.values, <String>[
        "towan('5487533')",
        "towan('4800992')",
      ]);

      // 非 script 的 XPath 用法不受影响。
      final names = await run(
        '//h4/a/text()',
        content: first,
        mode: RuleResultMode.all,
      );
      expect(names.values, <String>['书甲']);
    });

    test('多 bookbox 时各条目 wordCount 只取自身 towan', () async {
      final list = await run(
        '.bookbox',
        content: _listPageHtml,
        mode: RuleResultMode.all,
        context: const RuleContext(
          cssElementAsHtml: true,
          xpathElementAsXml: true,
        ),
      );
      expect(list.values, hasLength(2));

      final wordCounts = <String>[];
      for (final item in list.values) {
        final res = await run(
          _listWordCountRule,
          content: item,
          mode: RuleResultMode.first,
          context: const RuleContext(jsLib: _jsLib),
        );
        expect(res.diagnostics, isEmpty);
        wordCounts.add(res.values.single);
      }
      expect(wordCounts, <String>['548.8万字', '480.1万字']);
    });
  });

  group('jsLib 全局注入（@js / <js> / {{}}）', () {
    test('列表 wordCount 规则在 jsLib 注入后可调用 towan，得到 548.8万字', () async {
      final res = await run(
        _listWordCountRule,
        content: _item548,
        mode: RuleResultMode.first,
        context: const RuleContext(jsLib: _jsLib),
      );
      expect(res.values, <String>['548.8万字']);
      expect(res.diagnostics, isEmpty);
    });

    test('未配置 jsLib 的书源不注入：towan 未定义，返回 E_JS_EXCEPTION/ReferenceError', () async {
      final res = await run(
        _listWordCountRule,
        content: _item548,
        mode: RuleResultMode.first,
      );
      expect(res.values, isEmpty);
      expect(
        res.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.jsException),
      );
      expect(res.diagnostics.first.errorType, 'ReferenceError');
    });

    test('空白 jsLib 与未配置等价：不注入、无新增诊断', () async {
      final res = await run(
        '@js:typeof towan',
        context: const RuleContext(jsLib: '   \n '),
      );
      expect(res.values, <String>['undefined']);
      expect(res.diagnostics, isEmpty);
    });

    test('详情页 <js> 可选链 + eval：eval(size || "") 经 jsLib 得到字数', () async {
      final res = await run(
        _detailWordCountRule,
        content: _detailHtml,
        mode: RuleResultMode.first,
        context: const RuleContext(jsLib: _jsLib),
      );
      expect(res.values, <String>['643.9万字']);
      expect(res.diagnostics, isEmpty);
    });

    test('jsLib 的 <1e4 分支返回「字」', () async {
      final res = await run(
        "@js:towan('1234')",
        context: const RuleContext(jsLib: _jsLib),
      );
      expect(res.values, <String>['1234字']);
      expect(res.diagnostics, isEmpty);
    });

    test('{{}} 模板同样可调用 jsLib 函数', () async {
      final res = await run(
        "{{towan('5487533')}}",
        context: const RuleContext(jsLib: _jsLib),
      );
      expect(res.values, <String>['548.8万字']);
      expect(res.diagnostics, isEmpty);
    });

    test('jsLib 预检失败（顶层调用语句）时不注入，脚本仍求值并给出脱敏诊断', () async {
      const invalidLib = 'function towan(e) { return e; }\nleaked();';
      final res = await run(
        '@js:typeof towan + ":" + result',
        content: 'ok',
        context: const RuleContext(jsLib: invalidLib),
      );
      expect(res.values, <String>['undefined:ok']);
      final diagnostic = res.diagnostics.single;
      expect(diagnostic.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostic.message, '[js] 书源 jsLib 未通过静态预检，未注入全局函数库');
      expect(diagnostic.message.contains('leaked'), isFalse);
    });

    test('顶层数字字面量绑定（var leaked = 1;）不再触发预检失败，jsLib 照常注入', () async {
      const literalLib = 'function towan(e) { return e; }\nvar leaked = 1;';
      final res = await run(
        '@js:typeof towan + ":" + result',
        content: 'ok',
        context: const RuleContext(jsLib: literalLib),
      );
      expect(res.values, <String>['function:ok']);
      expect(res.diagnostics, isEmpty);
    });

    test('jsLib 声明保留名时不注入，脚本仍求值并给出脱敏诊断', () async {
      const reservedLib = 'function document() { return 1; }';
      final res = await run(
        '@js:typeof document + ":" + result',
        content: 'ok',
        context: const RuleContext(jsLib: reservedLib),
      );
      expect(res.values, <String>['undefined:ok']);
      final diagnostic = res.diagnostics.single;
      expect(diagnostic.code, RuleDiagnosticCode.capabilityUnsupported);
      expect(diagnostic.message, '[js] 书源 jsLib 声明了保留名，未注入全局函数库');
    });
  });

  group('eval 语义与规则脚本所需 JS 语法', () {
    test('eval 声明的变量泄漏到后续脚本（chapterToken/timestamp）', () async {
      final res = await run(
        r'''@js:eval("var chapterToken = 'tok'; var timestamp = 123;"); chapterToken + ':' + timestamp''',
      );
      expect(res.values, <String>['tok:123']);
      expect(res.diagnostics, isEmpty);
    });

    test('eval 返回表达式值、if 完成值与 eval 内函数声明', () async {
      final expr = await run('@js:eval("41 + 1")');
      expect(expr.values, <String>['42']);
      final ifCompletion = await run('@js:if (true) { eval("7 * 3") }');
      expect(ifCompletion.values, <String>['21']);
      final declared = await run(
        '@js:eval("function foo(){ return 5; }"); foo()',
      );
      expect(declared.values, <String>['5']);
      expect(expr.diagnostics, isEmpty);
      expect(ifCompletion.diagnostics, isEmpty);
      expect(declared.diagnostics, isEmpty);
    });

    test('解构 / 模板字符串 / Object.entries / 箭头函数 / String / parseInt 可用', () async {
      final destructure = await run(
        r'''@js:let [, aid, cid] = baseUrl.match(/\/books\/(\d+)\/(\d+)\.html/); aid + "-" + cid''',
        context: const RuleContext(
          baseUrl: 'https://www.deqixss.com/books/1747/1514542.html',
        ),
      );
      expect(destructure.values, <String>['1747-1514542']);

      final template = await run(
        r'''@js:let url = `https://x/books/${baseUrl}/a.html`; String(parseInt("42", 10)) + "|" + url''',
        context: const RuleContext(baseUrl: 'B'),
      );
      expect(template.values, <String>['42|https://x/books/B/a.html']);

      final entries = await run(
        r'''@js:let params = { aid: 1, cid: 2, token: "t", timestamp: 3, nonce: "n" }; Object.entries(params).map(x => x.join("=")).join("&")''',
      );
      expect(entries.values, <String>[
        'aid=1&cid=2&token=t&timestamp=3&nonce=n',
      ]);
      expect(destructure.diagnostics, isEmpty);
      expect(template.diagnostics, isEmpty);
      expect(entries.diagnostics, isEmpty);
    });
  });
}
