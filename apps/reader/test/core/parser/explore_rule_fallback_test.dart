import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const _url = '$testSourceUrl/list/1.html';
const _category = ExploreCategory(title: '分类', url: _url);

BookSource _source({
  required Map<String, dynamic> ruleExplore,
  Map<String, dynamic>? ruleSearch,
}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': testSourceUrl,
    'bookSourceName': '回退源',
    'exploreUrl': '[{"title":"分类","url":"/list/{{page}}.html"}]',
    'ruleExplore': ruleExplore,
    'ruleSearch': ?ruleSearch,
  });
}

Map<String, dynamic> _rule(String list, {String? kind}) {
  return <String, dynamic>{
    'bookList': list,
    'name': 'h3@a@text',
    'author': '.by@text',
    'bookUrl': 'h3@a@href',
    'kind': ?kind,
  };
}

const _html = '''
<section class="entry"><h3><a href="/e/1">条目甲</a></h3><span class="by">作者甲</span><span class="tag">玄幻</span></section>
<section class="entry"><h3><a href="/e/2">条目乙</a></h3><span class="by">作者乙</span><span class="tag">都市</span></section>
<div class="result"><h3><a href="/r/1">搜索条目</a></h3><span class="by">搜索作者</span><span class="tag">搜索分类</span></div>
''';

void main() {
  SourceParser parserWith(String html) {
    return SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: FakeSourceHttpClient(<String, Object>{_url: html}),
    );
  }

  test('ruleExplore.bookList 非空时使用 ruleExplore，不回退 ruleSearch', () async {
    final parser = parserWith(_html);
    final source = _source(
      ruleExplore: _rule('class.entry', kind: '.tag@text'),
      ruleSearch: _rule('class.result', kind: '.tag@text'),
    );

    final books = await parser.exploreBooks(source, _category);

    expect(books, hasLength(2));
    expect(books.map((book) => book.name), ['条目甲', '条目乙']);
    expect(books.map((book) => book.author), ['作者甲', '作者乙']);
    expect(books.map((book) => book.kind), ['玄幻', '都市']);
    expect(books.map((book) => book.bookUrl), [
      '$testSourceUrl/e/1',
      '$testSourceUrl/e/2',
    ]);
  });

  test('ruleExplore.bookList 为空且 ruleSearch.bookList 非空时整条回退 ruleSearch', () async {
    final parser = parserWith(_html);
    final source = _source(
      ruleExplore: <String, dynamic>{},
      ruleSearch: _rule('class.result', kind: '.tag@text'),
    );

    final books = await parser.exploreBooks(source, _category);

    expect(books, hasLength(1));
    final book = books.single;
    expect(book.name, '搜索条目');
    expect(book.author, '搜索作者');
    expect(book.kind, '搜索分类');
    expect(book.bookUrl, '$testSourceUrl/r/1');
  });

  test('ruleExplore.bookList 仅空白时同样整条回退 ruleSearch', () async {
    final parser = parserWith(_html);
    final source = _source(
      ruleExplore: <String, dynamic>{
        'bookList': '   ',
        'name': 'h3@a@text',
        'bookUrl': 'h3@a@href',
      },
      ruleSearch: _rule('class.result', kind: '.tag@text'),
    );

    final books = await parser.exploreBooks(source, _category);

    expect(books.map((book) => book.name), ['搜索条目']);
    expect(books.map((book) => book.bookUrl), ['$testSourceUrl/r/1']);
  });

  test('回退 ruleSearch 后列表无匹配诊断字段前缀为 ruleSearch', () async {
    final parser = parserWith('<div class="other">无匹配</div>');
    final source = _source(
      ruleExplore: <String, dynamic>{},
      ruleSearch: _rule('class.result'),
    );

    final error = await captureParserException(
      () => parser.exploreBooks(source, _category),
    );

    expect(error.kind, ParserErrorKind.emptyResult);
    expect(error.outcome, RuleOutcome.noMatch);
    expect(error.phase, 'explore');
    expect(error.field, 'ruleSearch.bookList');
  });

  test('ruleExplore.bookList 与 ruleSearch.bookList 都为空抛 ruleMissing', () async {
    final parser = parserWith(_html);
    final source = _source(
      ruleExplore: <String, dynamic>{},
      ruleSearch: <String, dynamic>{},
    );

    final error = await captureParserException(
      () => parser.exploreBooks(source, _category),
    );

    expect(error.kind, ParserErrorKind.ruleMissing);
    expect(error.phase, 'explore');
    expect(error.field, 'ruleExplore.bookList');
    expect(error.message, contains('ruleSearch'));
  });

  group('发现阶段不执行 checkKeyWord 过滤', () {
    test('ruleExplore 为空 + ruleSearch.checkKeyWord 不匹配时 exploreBooks 仍返回书单', () async {
      final parser = parserWith(_html);
      final source = _source(
        ruleExplore: <String, dynamic>{},
        ruleSearch: <String, dynamic>{
          ..._rule('class.result', kind: '.tag@text'),
          'checkKeyWord': '绿帽',
        },
      );

      final books = await parser.exploreBooks(source, _category);

      expect(books, hasLength(1));
      expect(books.single.name, '搜索条目');
      expect(books.single.bookUrl, '$testSourceUrl/r/1');
    });

    test('ruleExplore 自带 checkKeyWord 不匹配时 exploreBooks 同样不过滤', () async {
      final parser = parserWith(_html);
      final source = _source(
        ruleExplore: <String, dynamic>{
          ..._rule('class.entry', kind: '.tag@text'),
          'checkKeyWord': '不存在的关键词',
        },
        ruleSearch: _rule('class.result', kind: '.tag@text'),
      );

      final books = await parser.exploreBooks(source, _category);

      expect(books.map((book) => book.name), ['条目甲', '条目乙']);
    });

    test('同一书源 search 阶段仍执行 checkKeyWord 过滤并报错', () async {
      final searchUrl =
          'https://example.test/search?q=${Uri.encodeComponent('绿帽')}&page=1';
      final parser = SourceParser(
        ruleEngine: DefaultRuleEngine(),
        httpClient: FakeSourceHttpClient(<String, Object>{
          _url: _html,
          searchUrl: _html,
        }),
      );
      final source = BookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': testSourceUrl,
        'bookSourceName': '回退源',
        'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
        'exploreUrl': '[{"title":"分类","url":"/list/{{page}}.html"}]',
        'ruleExplore': <String, dynamic>{},
        'ruleSearch': <String, dynamic>{
          ..._rule('class.result', kind: '.tag@text'),
          'checkKeyWord': '绿帽',
        },
      });

      final books = await parser.exploreBooks(source, _category);
      expect(books, hasLength(1));

      final error = await captureParserException(
        () => parser.search(source, '绿帽'),
      );
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.outcome, RuleOutcome.noMatch);
      expect(error.phase, 'search');
      expect(error.field, 'ruleSearch.checkKeyWord');
    });
  });
}
