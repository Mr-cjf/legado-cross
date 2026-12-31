import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_evaluator.dart';

const String _html = '''
<div class="row"><span class="title">第一本</span><a class="link" title="x||y">链接</a></div>
<div class="author">作者甲</div>
''';

class _RecordingJsEvaluator implements JsEvaluator {
  final List<String> scripts = <String>[];
  final List<Object?> contents = <Object?>[];
  final List<bool> asTemplateFlags = <bool>[];
  Future<List<String>> Function(String script, Object? content)? resultFor;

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
    final values = resultFor == null
        ? <String>['js:$script']
        : await resultFor!(script, content);
    return JsEvaluationResult(values: values, logs: const <String>['js-log']);
  }
}

void main() {
  group('顶层组合中的 JS 路由', () {
    test('@js:...||@css:.title 保留短路，不把整个组合送给 evaluator', () async {
      final evaluator = _RecordingJsEvaluator()
        ..resultFor = (_, _) async => <String>['js-ok'];
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      final res = await engine.evaluate(
        const RuleRequest(
          rule: '@js:result.split(",").join("|")||@css:.title',
          content: _html,
        ),
      );

      expect(res.values, <String>['js-ok']);
      expect(evaluator.scripts, <String>['result.split(",").join("|")']);
      expect(evaluator.contents, <Object?>[_html]);
      expect(evaluator.asTemplateFlags, <bool>[false]);
    });

    test('@js:...||@css:.title 在 JS 空结果时回退 CSS', () async {
      final evaluator = _RecordingJsEvaluator()
        ..resultFor = (_, _) async => <String>[];
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      final res = await engine.evaluate(
        const RuleRequest(
          rule: '@js:result.split(",").join("|")||@css:.title',
          content: _html,
        ),
      );

      expect(res.values, <String>['第一本']);
      expect(evaluator.scripts, <String>['result.split(",").join("|")']);
    });

    test('<js>...</js>||B 保留短路', () async {
      final empty = _RecordingJsEvaluator()
        ..resultFor = (_, _) async => <String>[];
      final res = await DefaultRuleEngine(jsEvaluator: empty).evaluate(
        const RuleRequest(
          rule: '<js>result</js>||@css:.author',
          content: _html,
        ),
      );
      expect(res.values, <String>['作者甲']);
      expect(empty.asTemplateFlags, <bool>[false]);

      final hit = _RecordingJsEvaluator()
        ..resultFor = (_, _) async => <String>['js-hit'];
      final resHit = await DefaultRuleEngine(jsEvaluator: hit).evaluate(
        const RuleRequest(
          rule: '<js>result</js>||@css:.author',
          content: _html,
        ),
      );
      expect(resHit.values, <String>['js-hit']);
      expect(hit.scripts, <String>['result']);
    });

    test('A&&B@js:... 只让 JS 处理 B 的结果', () async {
      final evaluator = _RecordingJsEvaluator()
        ..resultFor = (_, content) async => <String>['($content)'];
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      final res = await engine.evaluate(
        const RuleRequest(
          rule: '@css:.title&&@css:.author@js:toUpper()',
          content: _html,
        ),
      );

      expect(res.values, <String>['第一本(作者甲)']);
      expect(evaluator.scripts, <String>['toUpper()']);
      expect(evaluator.contents, <Object?>['作者甲']);
    });

    test('A||@js:... 在 A 命中时不调用 evaluator', () async {
      final evaluator = _RecordingJsEvaluator();
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      final res = await engine.evaluate(
        const RuleRequest(rule: '@css:.title||@js:result', content: _html),
      );

      expect(res.values, <String>['第一本']);
      expect(evaluator.scripts, isEmpty);
    });

    test('A||@js:... 在 A 为空时 JS 使用原始内容而非空段', () async {
      final evaluator = _RecordingJsEvaluator()
        ..resultFor = (_, _) async => <String>['js-ok'];
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      final res = await engine.evaluate(
        const RuleRequest(rule: '@css:.missing||@js:result', content: _html),
      );

      expect(res.values, <String>['js-ok']);
      expect(evaluator.scripts, <String>['result']);
      expect(evaluator.contents, <Object?>[_html]);
    });

    test('A&&@js:... 保留拼接，空 A 仍会执行 JS', () async {
      final evaluator = _RecordingJsEvaluator()
        ..resultFor = (_, _) async => <String>['JS'];
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      final hit = await engine.evaluate(
        const RuleRequest(rule: '@css:.title&&@js:result', content: _html),
      );
      expect(hit.values, <String>['第一本JS']);
      expect(evaluator.contents, <Object?>[_html]);

      final empty = await engine.evaluate(
        const RuleRequest(rule: '@css:.missing&&@js:result', content: _html),
      );
      expect(empty.values, <String>['JS']);
      expect(evaluator.contents, <Object?>[_html, _html]);
    });

    test('@js:...&&@css:.author 保留顶层拼接', () async {
      final evaluator = _RecordingJsEvaluator()
        ..resultFor = (_, _) async => <String>['JS'];
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      final res = await engine.evaluate(
        const RuleRequest(rule: '@js:result&&@css:.author', content: _html),
      );

      expect(res.values, <String>['JS作者甲']);
      expect(evaluator.contents, <Object?>[_html]);
    });
  });

  group('复杂脚本不被误拆', () {
    test('脚本内部顶层 || 右值非书源前缀时保持原脚本', () async {
      final evaluator = _RecordingJsEvaluator();
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);

      final res = await engine.evaluate(
        const RuleRequest(
          rule: '@js:map = { "甲": "一" }; map[String(result)] || result',
          content: '甲',
        ),
      );

      expect(res.values, <String>[
        'js:map = { "甲": "一" }; map[String(result)] || result',
      ]);
      expect(evaluator.scripts, <String>[
        'map = { "甲": "一" }; map[String(result)] || result',
      ]);
    });

    test('脚本内部 &&、引号、嵌套括号不被当作外层组合', () async {
      final evaluator = _RecordingJsEvaluator();
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);
      const script =
          '(function(){ return result && ((result.split("||@css:.title")).join("x")); })()';

      final res = await engine.evaluate(
        const RuleRequest(rule: '@js:$script', content: 'a'),
      );

      expect(res.values, <String>['js:$script']);
      expect(evaluator.scripts, <String>[script]);
    });

    test('复杂脚本未注入 evaluator 时静态拒绝并附带能力诊断', () async {
      final engine = DefaultRuleEngine();

      final res = await engine.evaluate(
        const RuleRequest(
          rule: '@js:map = { "甲": "一" }; map[String(result)] || result',
          content: '甲',
        ),
      );

      expect(res.values, isEmpty);
      expect(res.logs.join('\n'), contains('暂不支持'));
      expect(
        res.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.capabilityUnsupported),
      );
    });

    test('脚本字符串字面量中的 ||@css: 不被当作外层回退', () async {
      final evaluator = _RecordingJsEvaluator();
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);
      const script = 'result.replace("||@css:.title", "-")';

      final res = await engine.evaluate(
        const RuleRequest(rule: '@js:$script', content: 'a||@css:.title'),
      );

      expect(res.values, <String>['js:$script']);
      expect(evaluator.scripts, <String>[script]);
    });
  });

  group('引号与属性筛选保持字面量', () {
    test('CSS 属性选择器引号中的 @js: 不触发 JS 路由', () async {
      final evaluator = _RecordingJsEvaluator();
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);
      const html = '<a title="@js:x">链接</a>';

      final res = await engine.evaluate(
        const RuleRequest(rule: '@css:a[title="@js:x"]', content: html),
      );

      expect(res.values, <String>['链接']);
      expect(evaluator.scripts, isEmpty);
    });

    test('XPath 属性筛选引号中的 @js: 不触发 JS 路由', () async {
      final evaluator = _RecordingJsEvaluator();
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);
      const html = '<a href="@js:x">链接</a>';

      final res = await engine.evaluate(
        const RuleRequest(
          rule: '@XPath://a[@href="@js:x"]/text()',
          content: html,
        ),
      );

      expect(res.values, <String>['链接']);
      expect(evaluator.scripts, isEmpty);
    });

    test('CSS 属性选择器引号中的 <js> 不触发 JS 路由', () async {
      final evaluator = _RecordingJsEvaluator();
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);
      const html = '<a title="<js>x</js>">链接</a>';

      final res = await engine.evaluate(
        const RuleRequest(rule: '@css:a[title="<js>x</js>"]', content: html),
      );

      expect(res.values, <String>['链接']);
      expect(evaluator.scripts, isEmpty);
    });

    test('CSS 字面量中的 ||、&& 与 ## 不被拆分', () async {
      final engine = DefaultRuleEngine();
      const html =
          '<a title="x||y">甲</a><a title="x&&y">乙</a><a title="a##b">丙</a>';

      expect(
        (await engine.evaluate(
          const RuleRequest(rule: '@css:a[title="x||y"]', content: html),
        )).values,
        <String>['甲'],
      );
      expect(
        (await engine.evaluate(
          const RuleRequest(rule: '@css:a[title="x&&y"]', content: html),
        )).values,
        <String>['乙'],
      );
      expect(
        (await engine.evaluate(
          const RuleRequest(rule: '@css:a[title="a##b"]', content: html),
        )).values,
        <String>['丙'],
      );
    });
  });

  group('## 替换字面量保持原义', () {
    test('替换 pattern 中的 @js: 不触发 JS 路由', () async {
      final evaluator = _RecordingJsEvaluator();
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);
      const html = '<span class="title">@js:x</span>';

      final res = await engine.evaluate(
        const RuleRequest(rule: '@css:.title##@js:x##done', content: html),
      );

      expect(res.values, <String>['done']);
      expect(evaluator.scripts, isEmpty);
      expect(res.diagnostics, isEmpty);
    });

    test('替换 pattern 中的 <js> 不触发 JS 路由', () async {
      final evaluator = _RecordingJsEvaluator();
      final engine = DefaultRuleEngine(jsEvaluator: evaluator);
      const html = '<span class="title">a&#60;js&#62;x&#60;/js&#62;a</span>';

      final res = await engine.evaluate(
        const RuleRequest(rule: '@css:.title##<js>x</js>##done', content: html),
      );

      expect(res.values, <String>['adonea']);
      expect(evaluator.scripts, isEmpty);
      expect(res.diagnostics, isEmpty);
    });

    test('替换 pattern 中的 && 不被顶层拆分', () async {
      final engine = DefaultRuleEngine();
      const html = '<span class="title">a&&b</span>';

      final res = await engine.evaluate(
        const RuleRequest(rule: '@css:.title##a&&b##ok', content: html),
      );

      expect(res.values, <String>['ok']);
    });

    test('替换 pattern 中的 ## 置于引号内时仍按 CSS 字面量处理', () async {
      final engine = DefaultRuleEngine();
      const html = '<a title="a##b">链接</a>';

      final res = await engine.evaluate(
        const RuleRequest(rule: '@css:a[title="a##b"]', content: html),
      );

      expect(res.values, <String>['链接']);
    });
  });

  group('原有纯后处理与脚本字面量兼容', () {
    test('书源标题纯 split/join 后处理保持不变', () async {
      final engine = DefaultRuleEngine();
      const html =
          '<div class="row"><span class="title">第一本\u00a0作者</span></div>'
          '<div class="row"><span class="title">第二本\u00a0作者</span></div>';
      const rule =
          '@XPath://div[@class="row"]/span[@class="title"]/text()@js:String(result).split(String.fromCharCode(160)).join(\' \')';

      final res = await engine.evaluate(
        const RuleRequest(rule: rule, content: html, mode: RuleResultMode.all),
      );

      expect(res.values, <String>['第一本 作者', '第二本 作者']);
    });

    test('@js: 字符串中的 ## 不触发替换拆分', () async {
      final engine = DefaultRuleEngine();

      final res = await engine.evaluate(
        const RuleRequest(
          rule: '@js:result.split("##").join("x")',
          content: 'a##b',
        ),
      );

      expect(res.values, <String>['axb']);
    });
  });
}
