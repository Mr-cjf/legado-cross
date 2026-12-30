import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_evaluator.dart';
import 'package:legado_cross/core/engine/json_path.dart';

const String _html = '''
<html><head><title>测试页</title></head><body>
<div id="main" class="list">
  <div class="item" data-id="1"><a href="/book/1">第一本</a><span class="author">作者甲</span><p class="intro">简介  一</p></div>
  <div class="item" data-id="2"><a href="/book/2">第二本</a><span class="author">作者乙</span><p class="intro">简介二</p></div>
  <div class="item" data-id="3"><a href="/book/3">第三本</a><span class="author">作者丙</span></div>
</div>
</body></html>
''';

const String _containerHtml = '''
<html><body>
<div class="container-a">
  <div class="grid-item" data-a="1">A1</div>
  <div class="grid-item" data-a="2">A2</div>
  <div class="grid-item" data-a="3">A3</div>
</div>
<div class="container-b">
  <div class="grid-item" data-b="1">B1</div>
  <div class="grid-item" data-b="2">B2</div>
</div>
</body></html>
''';

const String _json =
    '{"code":0,"data":{"name":"斗破","list":[{"id":1,"name":"甲","type":"x"},'
    '{"id":2,"name":"乙","type":"y"},{"id":3,"name":"丙","type":"x"}]}}';

const String _xml =
    '<?xml version="1.0" encoding="utf-8"?>'
    '<rss><channel><item><title>A</title></item>'
    '<item><title>B</title></item></channel></rss>';

class _FakeJsEvaluator implements JsEvaluator {
  final List<String> scripts = <String>[];
  final List<bool> asTemplateFlags = <bool>[];

  @override
  Future<JsEvaluationResult> evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
  }) async {
    scripts.add(script);
    asTemplateFlags.add(asTemplate);
    if (script.contains('throw')) {
      throw StateError('boom');
    }
    return const JsEvaluationResult(
      values: <String>['js-result'],
      logs: <String>['js-log'],
    );
  }
}

void main() {
  final engine = DefaultRuleEngine();

  Future<RuleResponse> run(
    String rule, {
    Object? content = _html,
    RuleResultMode mode = RuleResultMode.first,
    RuleContext context = const RuleContext(),
  }) {
    return engine.evaluate(
      RuleRequest(rule: rule, content: content, mode: mode, context: context),
    );
  }

  group('默认规则 / CSS', () {
    test('默认 CSS 选择器（all 与 first）', () async {
      final all = await run('.item a', mode: RuleResultMode.all);
      expect(all.values, <String>['第一本', '第二本', '第三本']);
      final first = await run('.item a');
      expect(first.values, <String>['第一本']);
    });

    test('@@ 前缀等价于默认规则', () async {
      final res = await run('@@.item a', mode: RuleResultMode.all);
      expect(res.values, <String>['第一本', '第二本', '第三本']);
    });

    test('@css: 选择器与 @attr 属性提取', () async {
      expect(
        (await run('@css:.item@data-id', mode: RuleResultMode.all)).values,
        <String>['1', '2', '3'],
      );
      expect(
        (await run('@css:.item a@href', mode: RuleResultMode.all)).values,
        <String>['/book/1', '/book/2', '/book/3'],
      );
      expect((await run('@css:.author')).values, <String>['作者甲']);
      expect(
        (await run('@CSS:.item a@href', mode: RuleResultMode.all)).values,
        <String>['/book/1', '/book/2', '/book/3'],
      );
      final html = await run('@css:.item a@html');
      expect(html.first, contains('<a href="/book/1">第一本</a>'));
    });

    test('Legado 默认规则前缀 class./id./tag.', () async {
      expect(
        (await run('class.author', mode: RuleResultMode.all)).values,
        <String>['作者甲', '作者乙', '作者丙'],
      );
      expect((await run('tag.span.author')).values, <String>['作者甲']);
      final idRes = await run('id.main@class');
      expect(idRes.values, <String>['list']);
    });
  });

  group('XPath', () {
    test('@XPath: 属性、文本与谓词', () async {
      expect(
        (await run('@XPath://div[@class="item"]/a/@href', mode: RuleResultMode.all))
            .values,
        <String>['/book/1', '/book/2', '/book/3'],
      );
      expect(
        (await run('@XPath://div[@id="main"]/div/span/text()', mode: RuleResultMode.all))
            .values,
        <String>['作者甲', '作者乙', '作者丙'],
      );
      expect(
        (await run('@XPath://div[@class="item"][2]/a/text()')).values,
        <String>['第二本'],
      );
      expect(
        (await run('@XPath://div[@class="item"]/@data-id', mode: RuleResultMode.all))
            .values,
        <String>['1', '2', '3'],
      );
      expect(
        (await run('@XPath://title/text()')).values,
        <String>['测试页'],
      );
    });

    test('// 开头省略 @XPath: 前缀', () async {
      expect(
        (await run('//div[@class="item"]/a/text()', mode: RuleResultMode.all))
            .values,
        <String>['第一本', '第二本', '第三本'],
      );
    });

    test('XML 内容 XPath', () async {
      expect(
        (await run('@XPath://item/title/text()', content: _xml, mode: RuleResultMode.all))
            .values,
        <String>['A', 'B'],
      );
    });

    test('不合法的 HTML 也能解析', () async {
      final res = await run(
        '@XPath://div[@class="x"]/p/text()',
        content: '<div class="x"><p>hello<p>world</div>',
        mode: RuleResultMode.all,
      );
      expect(res.values, <String>['hello', 'world']);
    });

    test('XPath 在非字符串内容上返回空并记录日志', () async {
      final res = await run(
        '@XPath://a',
        content: const <String, Object?>{'a': 1},
      );
      expect(res.values, isEmpty);
      expect(res.logs.join('\n'), contains('不是 HTML/XML'));
    });
  });

  group('JSONPath', () {
    test('@Json: 基础路径与列表', () async {
      expect((await run('@Json:\$.data.name', content: _json)).values, <String>['斗破']);
      expect(
        (await run('@Json:\$.data.list[*].name', content: _json, mode: RuleResultMode.all))
            .values,
        <String>['甲', '乙', '丙'],
      );
      expect(
        (await run('@Json:\$.data.list[0].id', content: _json)).values,
        <String>['1'],
      );
      expect(
        (await run('@Json:\$.data.list[-1].name', content: _json)).values,
        <String>['丙'],
      );
    });

    test('@Json: 递归下降、通配与并集', () async {
      expect(
        (await run('@Json:\$..name', content: _json, mode: RuleResultMode.all)).values,
        <String>['斗破', '甲', '乙', '丙'],
      );
      expect(
        (await run('@Json:\$.data.list[0,2].name', content: _json, mode: RuleResultMode.all))
            .values,
        <String>['甲', '丙'],
      );
      expect(
        (await run("@Json:\$['data']['name']", content: _json)).values,
        <String>['斗破'],
      );
      expect(
        (await run('@Json:\$.data.list[0:2].name', content: _json, mode: RuleResultMode.all))
            .values,
        <String>['甲', '乙'],
      );
    });

    test('@Json: 过滤表达式', () async {
      expect(
        (await run("@Json:\$.data.list[?(@.type=='x')].name",
                content: _json, mode: RuleResultMode.all))
            .values,
        <String>['甲', '丙'],
      );
      expect(
        (await run('@Json:\$.data.list[?(@.id>1)].name',
                content: _json, mode: RuleResultMode.all))
            .values,
        <String>['乙', '丙'],
      );
    });

    test('默认规则在 JSON 字符串 / Map 上走 JSONPath', () async {
      expect((await run('\$.data.name', content: _json)).values, <String>['斗破']);
      expect(
        (await run('@Json:data.name', content: _json)).values,
        <String>['斗破'],
      );
      final mapContent = <String, Object?>{
        'a': <String, Object?>{'b': 'x'},
        'list': <Object?>[
          <String, Object?>{'n': '1'},
          <String, Object?>{'n': '2'},
        ],
      };
      expect((await run('@Json:\$.a.b', content: mapContent)).values, <String>['x']);
      expect(
        (await run('a.b', content: mapContent)).values,
        <String>['x'],
      );
      expect(
        (await run('@Json:\$.list[*].n', content: mapContent, mode: RuleResultMode.all))
            .values,
        <String>['1', '2'],
      );
    });

    test('非法 JSON 记录日志并返回空', () async {
      final res = await run('@Json:\$.a', content: 'not json');
      expect(res.values, isEmpty);
      expect(res.logs.join('\n'), contains('不是合法 JSON'));
    });

    test('JsonPath 直接调用', () {
      final values = JsonPath.evaluate(<String, Object?>{
        'a': <Object?>[
          <String, Object?>{'k': 'v1'},
          <String, Object?>{'k': 'v2'},
        ],
      }, '\$.a[*].k');
      expect(values, <String>['v1', 'v2']);
    });
  });

  group('正则规则与 ## 替换', () {
    test(': 正则列表 / 首值', () async {
      final all = await run(':href="(/book/\\d+)"', mode: RuleResultMode.all);
      expect(all.values, <String>['/book/1', '/book/2', '/book/3']);
      final first = await run(':href="(/book/\\d+)"');
      expect(first.values, <String>['/book/1']);
      final noGroup = await run(':第[一二三]本', mode: RuleResultMode.all);
      expect(noGroup.values, <String>['第一本', '第二本', '第三本']);
    });

    test('## 替换：删除匹配 / 捕获组 / 单次', () async {
      final removed = await run(
        '@css:.intro##\\s+##',
        mode: RuleResultMode.all,
      );
      expect(removed.values, <String>['简介一', '简介二']);

      final group = await run(
        '@css:.item a@href##/book/(\\d+)##id=\$1',
        mode: RuleResultMode.all,
      );
      expect(group.values, <String>['id=1', 'id=2', 'id=3']);

      final single = await run(
        '@css:.item a##第',
        mode: RuleResultMode.all,
      );
      expect(single.values, <String>['一本', '二本', '三本']);
    });

    test('### 表示替换全部', () async {
      const content = '<p>aaa</p>';
      final all = await run('@css:p##a##b###', content: content);
      expect(all.values, <String>['bbb']);
      final first = await run('@css:p##a##b', content: content);
      expect(first.values, <String>['baa']);
    });

    test('正则替换与组合规则同时使用', () async {
      final res = await run(
        '@css:.item a@href||@css:.author##作者##',
        mode: RuleResultMode.all,
      );
      expect(res.values, <String>['/book/1', '/book/2', '/book/3']);
    });
  });

  group('组合规则', () {
    test('|| 取首个非空分支', () async {
      final res = await run('@css:.not-exist||@css:.author');
      expect(res.values, <String>['作者甲']);
      expect(res.logs.join('\n'), contains('[||]'));
    });

    test('|| 全部为空返回空', () async {
      final res = await run('@css:.none1||@css:.none2');
      expect(res.values, isEmpty);
    });

    test('&& 单值拼接', () async {
      final res = await run('@css:.item a&&@css:.author');
      expect(res.values, <String>['第一本作者甲']);
    });

    test('&& 列表按索引合并', () async {
      final res = await run(
        '@css:.item a@href&&@css:.item a',
        mode: RuleResultMode.all,
      );
      expect(res.values, <String>['/book/1第一本', '/book/2第二本', '/book/3第三本']);
    });

    test('列表容器上下文 && 按分支顺序追加（3 项 + 2 项 → 5 项）', () async {
      final res = await run(
        '.container-a .grid-item&&.container-b .grid-item',
        content: _containerHtml,
        mode: RuleResultMode.all,
        context: const RuleContext(cssElementAsHtml: true),
      );
      expect(res.values, hasLength(5));
      expect(res.values[0], contains('data-a="1"'));
      expect(res.values[1], contains('data-a="2"'));
      expect(res.values[2], contains('data-a="3"'));
      expect(res.values[3], contains('data-b="1"'));
      expect(res.values[4], contains('data-b="2"'));
      for (final value in res.values) {
        expect(
          RegExp(r'class="grid-item"').allMatches(value).length,
          1,
          reason: '每个容器条目应独立成项，不应把两分支 HTML 拼成一项',
        );
      }
    });

    test('列表容器上下文 && 追加顺序跟随规则分支顺序而非 DOM 顺序', () async {
      final res = await run(
        '.container-b .grid-item&&.container-a .grid-item',
        content: _containerHtml,
        mode: RuleResultMode.all,
        context: const RuleContext(cssElementAsHtml: true),
      );
      expect(res.values, hasLength(5));
      expect(res.values[0], contains('data-b="1"'));
      expect(res.values[1], contains('data-b="2"'));
      expect(res.values[2], contains('data-a="1"'));
      expect(res.values[3], contains('data-a="2"'));
      expect(res.values[4], contains('data-a="3"'));
    });

    test('标量上下文 && 单值拼接与 all 按索引合并保持不变', () async {
      final first = await run('@css:.item a&&@css:.author');
      expect(first.values, <String>['第一本作者甲']);
      final all = await run(
        '@css:.item a@href&&@css:.item a',
        mode: RuleResultMode.all,
      );
      expect(all.values, <String>['/book/1第一本', '/book/2第二本', '/book/3第三本']);
    });

    test('%% 交叉合并', () async {
      final first = await run('@css:.item a@href%%@css:.item@data-id');
      expect(first.values, <String>['/book/11']);
      final all = await run(
        '@css:.item a@href%%@css:.item@data-id',
        mode: RuleResultMode.all,
      );
      expect(all.values.length, 9);
      expect(all.values.first, '/book/11');
      expect(all.values.last, '/book/33');
    });

    test('|| 与 && 优先级：&& 先于 ||', () async {
      final res = await run('@css:.none&&@css:.none2||@css:.author');
      expect(res.values, <String>['作者甲']);
    });
  });

  group('@get: 与模板', () {
    const ctx = RuleContext(
      baseUrl: 'https://example.com/search',
      variables: <String, Object?>{
        'key': '斗破',
        'page': 2,
        'user': <String, Object?>{'name': '张三'},
      },
    );

    test('@get: 取书源变量', () async {
      final res = await run('@get:key', context: ctx);
      expect(res.values, <String>['斗破']);
      final braced = await run('@get:{page}', context: ctx);
      expect(braced.values, <String>['2']);
      final missing = await run('@get:missing', context: ctx);
      expect(missing.values, isEmpty);
      expect(missing.logs.join('\n'), contains('变量不存在'));
    });

    test('{{}} 模板：变量 / JSONPath / 文本拼接', () async {
      expect(
        (await run('https://x.com/s?q={{key}}&page={{page}}', context: ctx)).values,
        <String>['https://x.com/s?q=斗破&page=2'],
      );
      expect(
        (await run('{{user.name}}', context: ctx)).values,
        isEmpty,
      );
      expect(
        (await run(r'{{$.user.name}}', context: ctx)).values,
        <String>['张三'],
      );
      expect(
        (await run('{{baseUrl}}', context: ctx)).values,
        <String>['https://example.com/search'],
      );
      final unknown = await run('{{unknownVar}}', context: ctx);
      expect(unknown.values, isEmpty);
      expect(unknown.logs.join('\n'), contains('暂不支持'));
    });

    test('模板中的列表值（all 模式）', () async {
      const listCtx = RuleContext(
        variables: <String, Object?>{
          'pages': <Object?>[1, 2, 3],
        },
      );
      final res = await run('{{pages}}', context: listCtx, mode: RuleResultMode.all);
      expect(res.values, <String>['1', '2', '3']);
      final first = await run('{{pages}}', context: listCtx);
      expect(first.values, <String>['1']);
    });
  });

  group('JS 规则桩', () {
    test('未注入 JsEvaluator：返回空并记录暂不支持', () async {
      final atJs = await run('@js:result.split(",")');
      expect(atJs.values, isEmpty);
      expect(atJs.logs.join('\n'), contains('暂不支持'));

      final tag = await run('<js>result</js>');
      expect(tag.values, isEmpty);
      expect(tag.logs.join('\n'), contains('暂不支持'));

      final template = await run('{{result + 1}}');
      expect(template.values, isEmpty);
      expect(template.logs.join('\n'), contains('暂不支持'));
    });

    test('注入 JsEvaluator 后委托执行并转发日志', () async {
      final fake = _FakeJsEvaluator();
      final jsEngine = DefaultRuleEngine(jsEvaluator: fake);

      final res = await jsEngine.evaluate(
        const RuleRequest(rule: '@js:result', content: _html),
      );
      expect(res.values, <String>['js-result']);
      expect(res.logs, contains('js-log'));
      expect(fake.scripts, <String>['result']);
      expect(fake.asTemplateFlags, <bool>[false]);

      final templateRes = await jsEngine.evaluate(
        const RuleRequest(rule: '{{result}}', content: _html),
      );
      expect(templateRes.values, <String>['js-result']);
      expect(fake.asTemplateFlags.last, isTrue);

      final errorRes = await jsEngine.evaluate(
        const RuleRequest(rule: '@js:throw', content: _html),
      );
      expect(errorRes.values, isEmpty);
      expect(errorRes.logs.join('\n'), contains('JS 执行失败'));
    });
  });

  group('边界情况', () {
    test('空规则 / 空内容', () async {
      expect((await run('')).values, isEmpty);
      expect((await run('@css:.item', content: '')).values, isEmpty);
      expect((await run('@css:.item', content: null)).values, isEmpty);
    });

    test('mode first 最多返回一个值', () async {
      final res = await run('@css:.item a', mode: RuleResultMode.first);
      expect(res.values, <String>['第一本']);
      expect(res.first, '第一本');
      expect(res.isEmpty, isFalse);
    });

    test('不存在的 CSS 选择器返回空', () async {
      final res = await run('@css:.not-found', mode: RuleResultMode.all);
      expect(res.values, isEmpty);
      expect(res.isEmpty, isTrue);
      expect(res.first, isNull);
    });

    test('组合分隔符出现在属性选择器 / 引号内不被误拆', () async {
      final html = '<div class="a"><a title="x&&y">链接</a></div>';
      final res = await run(
        '@css:a[title="x&&y"]',
        content: html,
      );
      expect(res.values, <String>['链接']);
    });
  });
}
