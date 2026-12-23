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
  });
}
