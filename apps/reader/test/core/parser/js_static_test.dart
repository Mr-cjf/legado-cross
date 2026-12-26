import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import '../../support/modu_fixtures.dart';
import 'parser_test_support.dart';

Map<String, dynamic> _readDynamicFixture() {
  final file = moduFixtureFile('05-dynamic-explore.json');
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  group('analyzeRuleJs（静态识别，不执行 JS）', () {
    test('普通规则与空值返回 none', () {
      for (final rule in <String?>[
        null,
        '',
        '   ',
        '.content@html',
        'class.content@html',
        'tag.img@data-original',
      ]) {
        final analysis = analyzeRuleJs(rule, field: 'ruleContent.content');
        expect(analysis.kind, JsRuleKind.none, reason: '$rule');
        expect(analysis.hasJs, isFalse);
        expect(analysis.executable, isFalse);
        expect(analysis.field, 'ruleContent.content');
        expect(analysis.raw, rule ?? '');
      }
    });

    test('selector@js:code 识别为 postProcess 并拆分 selector / code', () {
      final analysis = analyzeRuleJs(
        'class.content@html\n@js:\nresult = result.split("\\n");',
        field: 'ruleContent.content',
      );
      expect(analysis.kind, JsRuleKind.postProcess);
      expect(analysis.hasJs, isTrue);
      expect(analysis.executable, isFalse);
      expect(analysis.selector, 'class.content@html');
      expect(analysis.code, 'result = result.split("\\n");');
    });

    test('<js> 脚本片段识别为 scriptTag（去掉闭合标签）', () {
      final analysis = analyzeRuleJs('<js>result = "x";</js>');
      expect(analysis.kind, JsRuleKind.scriptTag);
      expect(analysis.code, 'result = "x";');
      expect(analysis.executable, isFalse);
    });

    test('javascript: 协议识别为 jsProtocol（大小写不敏感）', () {
      final lower = analyzeRuleJs('javascript:getUrl()');
      expect(lower.kind, JsRuleKind.jsProtocol);
      expect(lower.code, 'getUrl()');
      final upper = analyzeRuleJs('JavaScript:getUrl()');
      expect(upper.kind, JsRuleKind.jsProtocol);
    });

    test('<JS> / @JS: 大小写变体同样识别（大小写不敏感）', () {
      final upperTag = analyzeRuleJs('<JS>result = "x";</JS>');
      expect(upperTag.kind, JsRuleKind.scriptTag);
      expect(upperTag.code, 'result = "x";');
      final mixedTag = analyzeRuleJs('<Js>result = "y";</jS>');
      expect(mixedTag.kind, JsRuleKind.scriptTag);
      expect(mixedTag.code, 'result = "y";');
      final upperPost = analyzeRuleJs('class.content@html@JS:result = "z";');
      expect(upperPost.kind, JsRuleKind.postProcess);
      expect(upperPost.selector, 'class.content@html');
      expect(upperPost.code, 'result = "z";');
    });

    test('{{...}} 表达式识别为 inlineExpression', () {
      final analysis = analyzeRuleJs('/search?q={{key}}&page={{page}}');
      expect(analysis.kind, JsRuleKind.inlineExpression);
      expect(analysis.hasJs, isTrue);
      expect(analysis.code, '/search?q={{key}}&page={{page}}');
    });
  });

  group('extractJsExploreEntries', () {
    test('空输入或无 G/B/W 调用返回空列表', () {
      expect(extractJsExploreEntries(null), isEmpty);
      expect(extractJsExploreEntries(''), isEmpty);
      expect(extractJsExploreEntries('<js>var a=1;</js>'), isEmpty);
    });

    test('静态提取 G/B/W：变量拼接、String.fromCharCode 与嵌套引号 action', () {
      const raw =
          "<js>var U='https://dynamic.test/';"
          'var Q=String.fromCharCode(39);'
          "G('分组');"
          "B('分类','list-{{page}}.html');"
          'W(\'清理\',"source.put(\'imgH\',\'\');"+\'java.toast(\'+Q+\'ok\'+Q+\')\');'
          'function B(t,u){k.push({title:t});}'
          '</js>';

      final entries = extractJsExploreEntries(raw);

      expect(entries, hasLength(3));
      expect(entries[0].type, ExploreEntryType.title);
      expect(entries[0].title, '分组');
      expect(entries[0].url, '');
      expect(entries[0].action, '');
      expect(entries[0].style, <String, dynamic>{
        'layout_flexBasisPercent': 1,
        'layout_wrapBefore': true,
        'layout_justifySelf': 'flex_start',
      });
      expect(entries[1].type, ExploreEntryType.link);
      expect(entries[1].title, '分类');
      expect(entries[1].url, 'https://dynamic.test/list-{{page}}.html');
      expect(entries[1].style, <String, dynamic>{
        'layout_flexBasisPercent': 0.23,
      });
      expect(entries[2].type, ExploreEntryType.button);
      expect(entries[2].title, '清理');
      expect(entries[2].url, '');
      expect(entries[2].action, "source.put('imgH','');java.toast('ok')");
    });

    test('静态求值失败的调用跳过且不抛异常（含函数声明与成员调用）', () {
      const raw =
          "<js>var x=unknownFn();"
          "G('保留');"
          "B('跳过', x);"
          "other.B('不是调用');"
          '</js>';

      final entries = extractJsExploreEntries(raw);

      expect(entries, hasLength(1));
      expect(entries.single.type, ExploreEntryType.title);
      expect(entries.single.title, '保留');
    });

    test('变量赋值字符串内含分号、跨行赋值不被截断', () {
      const raw =
          "<js>var U='https://dynamic.test/';"
          "var semi = 'a;b';\n"
          "var multi =\n  '跨行' + '值';\n"
          'G(semi);'
          "B(multi,'from-multi');"
          '</js>';

      final entries = extractJsExploreEntries(raw);

      expect(entries, hasLength(2));
      expect(entries[0].type, ExploreEntryType.title);
      expect(entries[0].title, 'a;b');
      expect(entries[1].type, ExploreEntryType.link);
      expect(entries[1].title, '跨行值');
      expect(entries[1].url, 'https://dynamic.test/from-multi');
    });

    test('注释内的 G/B/W 调用不被提取（行注释与块注释）', () {
      const raw =
          "<js>var U='https://dynamic.test/';"
          "// G('行注释分组'); B('行注释链接','x');\n"
          "/* B('块注释链接','y');\n"
          "   W('块注释按钮','dummy'); */\n"
          "B('真实链接','real');\n"
          '</js>';

      final entries = extractJsExploreEntries(raw);

      expect(entries, hasLength(1));
      expect(entries.single.type, ExploreEntryType.link);
      expect(entries.single.title, '真实链接');
      expect(entries.single.url, 'https://dynamic.test/real');
    });

    test('夹具 05：静态提取 35 项与 exploreItems 逐项对齐（9 标题 / 25 链接 / 1 按钮）', () {
      final fixture = _readDynamicFixture();
      final source = Map<String, dynamic>.from(fixture['source'] as Map);
      final exploreUrl = source['exploreUrl'] as String;
      final expectedItems = (fixture['exploreItems'] as List)
          .cast<Map<String, dynamic>>();

      final entries = extractJsExploreEntries(exploreUrl);

      expect(entries, hasLength(35));
      expect(entries, hasLength(expectedItems.length));
      const typeNames = <ExploreEntryType, String>{
        ExploreEntryType.title: 'title',
        ExploreEntryType.link: 'link',
        ExploreEntryType.button: 'button',
      };
      for (var i = 0; i < entries.length; i++) {
        final entry = entries[i];
        final expected = expectedItems[i];
        expect(
          typeNames[entry.type],
          expected['type'],
          reason: 'index=$i type',
        );
        expect(entry.title, expected['title'], reason: 'index=$i title');
        expect(entry.url, expected['url'] ?? '', reason: 'index=$i url');
        expect(
          entry.action,
          expected['action'] ?? '',
          reason: 'index=$i action',
        );
        expect(
          entry.style,
          expected['style'] ?? const <String, dynamic>{},
          reason: 'index=$i style',
        );
      }

      final counts = <String, int>{};
      for (final entry in entries) {
        final name = typeNames[entry.type]!;
        counts.update(name, (v) => v + 1, ifAbsent: () => 1);
      }
      expect(counts, <String, int>{'title': 9, 'link': 25, 'button': 1});
      expect(
        entries[1].url,
        '{{source.getBookSourceUrl()}}albums-index-page-{{page}}.html',
      );
      expect(entries[34].type, ExploreEntryType.button);
      expect(
        entries[34].action,
        "source.put('imgH','');java.toast('已清除,重进章节将自动重测线路')",
      );

      // parseExploreUrl 走动态分支，静态提取结果进入解析模型。
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );
      final categories = parser.parseExploreUrl(BookSource.fromJson(source));

      expect(categories, hasLength(35));
      expect(categories.first.type, ExploreEntryType.title);
      expect(categories.first.isGroupHeader, isTrue);
      expect(categories.first.layout.wrapBefore, isTrue);
      expect(categories[1].type, ExploreEntryType.link);
      expect(categories[1].isGroupHeader, isFalse);
      expect(categories[1].isDynamicUrl, isFalse);
      expect(categories.last.isButton, isTrue);
      expect(categories.last.isGroupHeader, isFalse);
      expect(categories.last.action, contains("source.put('imgH'"));
    });

    test('parseExploreCategories 动态分支：提取不到条目抛 emptyResult', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );
      final source = BookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': testSourceUrl,
        'bookSourceName': '动态源',
        'exploreUrl': '<js>var a=1;</js>',
      });

      expect(
        () => parser.parseExploreUrl(source),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.emptyResult)
              .having((e) => e.field, 'field', 'exploreUrl'),
        ),
      );
    });
  });
}
