import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

BookSource _sourceWithExploreUrl(String? exploreUrl) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': testSourceUrl,
    'bookSourceName': '发现源',
    'exploreUrl': ?exploreUrl,
  });
}

void main() {
  group('SourceParser.parseExploreUrl', () {
    test('解析 title / url / style / infoMap 并支持 {{page}} 分页', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );
      final source = _sourceWithExploreUrl(
        '[{"title":"玄幻","url":"/list/xuanhuan/{{page}}.html",'
        '"style":{"layout_flexGrow":1},"infoMap":{"name":"title"}},'
        '{"title":"分隔行"}]',
      );

      final categories = parser.parseExploreUrl(source);

      expect(categories, hasLength(2));
      final first = categories[0];
      expect(first.title, '玄幻');
      expect(first.url, '/list/xuanhuan/{{page}}.html');
      expect(first.style, <String, dynamic>{'layout_flexGrow': 1});
      expect(first.infoMap, <String, dynamic>{'name': 'title'});
      expect(first.pageUrl(3), '/list/xuanhuan/3.html');
      expect(categories[1].title, '分隔行');
      expect(categories[1].url, '');
    });

    test('缺少 exploreUrl 抛 ruleMissing', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );

      expect(
        () => parser.parseExploreUrl(_sourceWithExploreUrl(null)),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.ruleMissing)
              .having((e) => e.phase, 'phase', 'explore')
              .having((e) => e.field, 'field', 'exploreUrl'),
        ),
      );
    });

    test('exploreUrl 非法 JSON 抛 invalidFormat（含原文）', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );

      expect(
        () => parser.parseExploreUrl(_sourceWithExploreUrl('not-json')),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.invalidFormat)
              .having((e) => e.field, 'field', 'exploreUrl')
              .having((e) => e.rule, 'rule', 'not-json'),
        ),
      );
    });

    test('exploreUrl 不是数组抛 invalidFormat', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );

      expect(
        () => parser.parseExploreUrl(
          _sourceWithExploreUrl('{"title":"不是数组"}'),
        ),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.invalidFormat)
              .having((e) => e.field, 'field', 'exploreUrl'),
        ),
      );
    });

    test('exploreUrl 空数组抛 emptyResult', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );

      expect(
        () => parser.parseExploreUrl(_sourceWithExploreUrl('[]')),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.emptyResult)
              .having((e) => e.field, 'field', 'exploreUrl'),
        ),
      );
    });

    test('exploreUrl 数组项非对象抛 invalidFormat（含下标）', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );

      expect(
        () => parser.parseExploreUrl(_sourceWithExploreUrl('[1, 2]')),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.invalidFormat)
              .having((e) => e.field, 'field', 'exploreUrl[0]'),
        ),
      );
    });

    test('exploreUrl 数组项缺少 title 与 url 抛 invalidFormat', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );

      expect(
        () => parser.parseExploreUrl(_sourceWithExploreUrl('[{"style":{}}]')),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.invalidFormat)
              .having((e) => e.field, 'field', 'exploreUrl[0]'),
        ),
      );
    });

    test('exploreUrl 含尾部多余逗号时容错解析成功（数组与对象尾部）', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );
      // 真实书源形态：对象 / 数组末尾多一个逗号。
      final source = _sourceWithExploreUrl(
        '[{"title":"最近更新","url":"/","style":{"layout_flexGrow":1,}},'
        '{"title":"玄幻","url":"/list/xuanhuan/{{page}}.html"},'
        '\n]',
      );

      final categories = parser.parseExploreUrl(source);

      expect(categories, hasLength(2));
      expect(categories[0].title, '最近更新');
      expect(categories[0].url, '/');
      expect(categories[0].style, <String, dynamic>{'layout_flexGrow': 1});
      expect(categories[1].title, '玄幻');
      expect(categories[1].pageUrl(2), '/list/xuanhuan/2.html');
    });

    test('exploreUrl 字符串内裸换行按折行续写清洗后解析成功', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );
      final source = _sourceWithExploreUrl(
        '[{"title":"最近更\n新","url":"/api/listBookRepository\n'
        'first_type_id=1"},'
        '{"title":"CRLF","url":"/a\r\n/b"}]',
      );

      final categories = parser.parseExploreUrl(source);

      expect(categories, hasLength(2));
      expect(categories[0].title, '最近更新');
      // 裸换行按折行续写删掉：不会把换行留在 URL 里被编码成 %0A。
      expect(categories[0].url, '/api/listBookRepositoryfirst_type_id=1');
      expect(categories[1].url, '/a/b');
    });

    test('空占位项与非对象项跳过，其余有效分类保留', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );
      // 源作者用 {"title":"","url":""} 做区间分隔，并混入非对象占位项。
      final source = _sourceWithExploreUrl(
        '[{"title":"","url":"","style":{"layout_flexGrow":1}},'
        '1,'
        '{"title":"玄幻","url":"/list/xuanhuan/{{page}}.html"},'
        '{"title":"","url":""},'
        '{"title":"都市","url":"/list/dushi/{{page}}.html"}]',
      );

      final categories = parser.parseExploreUrl(source);

      expect(categories.map((c) => c.title), <String>['玄幻', '都市']);
      expect(categories[0].url, '/list/xuanhuan/{{page}}.html');
      expect(categories[1].url, '/list/dushi/{{page}}.html');
    });

    test('全部为占位项时仍抛 invalidFormat（定位首个无效项）', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );

      expect(
        () => parser.parseExploreUrl(
          _sourceWithExploreUrl(
            '[{"title":"","url":""},{"title":"","url":""}]',
          ),
        ),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.invalidFormat)
              .having((e) => e.field, 'field', 'exploreUrl[0]')
              .having((e) => e.message, 'message', contains('缺少 title 与 url')),
        ),
      );
    });

    test('JSON 条目支持 type / action（button 保留 action 且不视为分组标题）', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );
      final source = _sourceWithExploreUrl(
        '[{"type":"title","title":"分组"},'
        '{"type":"link","title":"分类","url":"/list/{{page}}.html"},'
        '{"type":"button","title":"清图片线路缓存",'
        '"action":"source.put(\'imgH\',\'\')"}]',
      );

      final categories = parser.parseExploreUrl(source);

      expect(categories, hasLength(3));
      expect(categories[0].type, ExploreEntryType.title);
      expect(categories[0].isGroupHeader, isTrue);
      expect(categories[1].type, ExploreEntryType.link);
      expect(categories[1].isGroupHeader, isFalse);
      expect(categories[1].pageUrl(2), '/list/2.html');
      expect(categories[2].type, ExploreEntryType.button);
      expect(categories[2].isButton, isTrue);
      expect(categories[2].isGroupHeader, isFalse);
      expect(categories[2].url, '');
      expect(categories[2].action, "source.put('imgH','')");
    });

    test('JSON 条目 type 缺省时按 title/url 推断，未知 type 归为 link', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );
      final source = _sourceWithExploreUrl(
        '[{"title":"只有标题"},{"title":"有地址","url":"/a"},'
        '{"title":"未知类型","url":"/b","type":"weird"}]',
      );

      final categories = parser.parseExploreUrl(source);

      expect(categories, hasLength(3));
      expect(categories[0].type, ExploreEntryType.title);
      expect(categories[0].isGroupHeader, isTrue);
      expect(categories[1].type, ExploreEntryType.link);
      expect(categories[1].isGroupHeader, isFalse);
      expect(categories[2].type, ExploreEntryType.link);
    });

    test('isDynamicUrl 静态识别 JS 动态地址（不执行）', () {
      const link = ExploreCategory(title: 't', url: '/list/{{page}}.html');
      const jsPost = ExploreCategory(title: 't', url: '@js:getUrl()');
      const script = ExploreCategory(title: 't', url: '<js>result="x"</js>');
      const proto = ExploreCategory(title: 't', url: 'javascript:getUrl()');
      const button = ExploreCategory(
        title: '清缓存',
        url: '',
        type: ExploreEntryType.button,
        action: 'source.put("k","")',
      );

      expect(link.isDynamicUrl, isFalse);
      expect(jsPost.isDynamicUrl, isTrue);
      expect(script.isDynamicUrl, isTrue);
      expect(proto.isDynamicUrl, isTrue);
      expect(button.isButton, isTrue);
      expect(button.isGroupHeader, isFalse);
    });

    test('动态 exploreUrl 前缀大小写不敏感（<JS> / @JS: / JAVASCRIPT:）', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );

      final upperTag = parser.parseExploreUrl(
        _sourceWithExploreUrl(
          "<JS>G('大写标签');B('分类','/list-{{page}}.html');</JS>",
        ),
      );
      expect(upperTag, hasLength(2));
      expect(upperTag[0].type, ExploreEntryType.title);
      expect(upperTag[0].title, '大写标签');
      expect(upperTag[1].type, ExploreEntryType.link);
      expect(upperTag[1].url, '/list-{{page}}.html');

      final upperPost = parser.parseExploreUrl(
        _sourceWithExploreUrl("@JS:G('大写后处理');"),
      );
      expect(upperPost, hasLength(1));
      expect(upperPost.single.title, '大写后处理');

      final upperProto = parser.parseExploreUrl(
        _sourceWithExploreUrl("JAVASCRIPT:G('大写协议');"),
      );
      expect(upperProto, hasLength(1));
      expect(upperProto.single.title, '大写协议');
    });

    test('动态 exploreUrl 未静态提取到条目抛 emptyResult', () {
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: FakeSourceHttpClient(<String, Object>{}),
      );

      expect(
        () => parser.parseExploreUrl(
          _sourceWithExploreUrl('<js>var a=1;</js>'),
        ),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.emptyResult)
              .having((e) => e.field, 'field', 'exploreUrl'),
        ),
      );
    });
  });
}
