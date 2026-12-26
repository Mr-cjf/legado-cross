import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const _url = '$testSourceUrl/catalog.html';
const _category = ExploreCategory(title: '精选', url: _url);
const _titleRule = r'''
<js>
if (baseUrl.match(/catalog\.html/)) {
  result = java.getString("h3@a@text");
} else {
  result = java.getString("p@text");
}
</js>
''';
const _separator = '<section class="entry"><p>分类分隔</p></section>';

void main() {
  Future<List<SearchBook>> discover(String html, {String name = _titleRule}) {
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: FakeSourceHttpClient({_url: html}),
    );
    return parser.exploreBooks(
      exploreSource(
        ruleExplore: {
          'bookList': 'class.entry',
          'name': name,
          'bookUrl': 'h3@a@href',
        },
      ),
      _category,
    );
  }

  test('发现页跳过夹在有效结果中的无书名容器', () async {
    final books = await discover('''
      $_separator
      <section class="entry"><h3><a href="/x">雾港</a></h3></section>
      $_separator
      <section class="entry"><h3><a href="/y">山径</a></h3></section>
      $_separator
    ''');
    expect(books.map((book) => book.name), ['雾港', '山径']);
    expect(books.map((book) => book.bookUrl), [
      '$testSourceUrl/x',
      '$testSourceUrl/y',
    ]);
  });

  test('整页书名无匹配时保留首个条目的诊断', () async {
    final error = await captureParserException(
      () => discover('$_separator$_separator'),
    );
    expect(error.field, 'ruleExplore.name');
    expect(error.outcome, RuleOutcome.noMatch);
    expect(error.message, contains('第 1 个条目'));
  });

  test('书名规则的能力错误继续上报', () async {
    final error = await captureParserException(
      () => discover(_separator, name: '@js:undefinedFunction()'),
    );
    expect(error.field, 'ruleExplore.name');
    expect(error.outcome, RuleOutcome.capabilityUnsupported);
  });

  test('有书名的条目缺少详情链接时继续上报', () async {
    final error = await captureParserException(
      () => discover('''
        $_separator
        <section class="entry"><h3><a>雾港</a></h3></section>
      '''),
    );
    expect(error.field, 'ruleExplore.bookUrl');
    expect(error.outcome, RuleOutcome.noMatch);
  });
}
