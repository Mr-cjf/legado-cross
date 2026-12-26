import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/js_evaluator.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const _compactUrl = '$testSourceUrl/catalog/compact.htm?v=2';
const _plainUrl = '$testSourceUrl/archive/plain.htm';
const _html = '''
<div class="card" title="星港" href="book/1"></div>
<div class="card" title="山谷" href="book/2"></div>
<div class="row" href="book/3">
  <span class="row-title">小岛</span>
  <span class="x">x</span><span class="f">回退名称</span>
  <span class="script-text">@js:书名</span>
</div>
''';

String _conditional(String matched, String unmatched) =>
    '''
if (baseUrl.match(/compact\\.htm\\?v=2/)) {
  result = java.getString("$matched");
} else {
  result = java.getString("$unmatched");
}
''';

void main() {
  final engine = DefaultRuleEngine();
  final parser = SourceParser(
    ruleEngine: engine,
    httpClient: FakeSourceHttpClient(<String, Object>{
      '$testSourceUrl/go': const SourceResponse(
        url: _compactUrl,
        statusCode: 200,
        body: _html,
      ),
      _plainUrl: _html,
    }),
  );
  const redirected = ExploreCategory(title: '卡片分类', url: '/go');
  const plain = ExploreCategory(title: '普通分类', url: _plainUrl);

  test('发现列表和条目按响应 URL 选择规则并保留各自容器', () async {
    final source = exploreSource(
      ruleExplore: <String, dynamic>{
        'bookList': '<js>${_conditional('class.card', '@css:.row')}</js>',
        'name': '@js:${_conditional('title', '.row-title@text')}',
        'bookUrl': 'href',
        'author': '@js:"佚名"',
      },
    );

    final cards = await parser.exploreBooks(source, redirected);
    expect(cards.map((book) => book.name), ['星港', '山谷']);
    expect(cards.map((book) => book.bookUrl), [
      '$testSourceUrl/catalog/book/1',
      '$testSourceUrl/catalog/book/2',
    ]);
    expect(cards.map((book) => book.author), everyElement('佚名'));

    final rows = await parser.exploreBooks(source, plain);
    expect(rows.single.name, '小岛');
    expect(rows.single.bookUrl, '$testSourceUrl/archive/book/3');
  });

  test('空列表分支报告正常无匹配', () async {
    final source = exploreSource(
      ruleExplore: <String, dynamic>{
        'bookList': '<js>${_conditional('', 'class.row')}</js>',
        'name': 'title',
        'bookUrl': 'href',
      },
    );

    final error = await captureParserException(
      () => parser.exploreBooks(source, redirected),
    );
    expect(error.field, 'ruleExplore.bookList');
    expect(error.outcome, RuleOutcome.noMatch);
  });

  test('发现列表的静态后缀可从混合条目提取书名', () async {
    final parser = SourceParser(
      ruleEngine: DefaultRuleEngine(),
      httpClient: FakeSourceHttpClient({
        _compactUrl: '''
          <section class="entry"><p>分类说明</p></section>
          <section class="entry"><h3><a href="book/4">雾原</a></h3></section>
          <section class="entry"><p>分页分隔</p></section>
          <section class="entry"><h3><a href="book/5">灯塔</a></h3></section>
        ''',
      }),
    );
    final source = exploreSource(
      ruleExplore: {
        'bookList': '<js>unsupportedOperation()</js>\n.featured&&.entry',
        'name': '<js>${_conditional('h3@a@text', 'p@text')}</js>',
        'bookUrl': 'h3@a@href',
      },
    );

    final books = await parser.exploreBooks(
      source,
      const ExploreCategory(title: '精选', url: _compactUrl),
    );

    expect(books.map((book) => book.name), ['雾原', '灯塔']);
    expect(books.map((book) => book.bookUrl), [
      '$testSourceUrl/catalog/book/4',
      '$testSourceUrl/catalog/book/5',
    ]);
  });

  test('条目条件的空分支交给普通规则回退', () async {
    final source = exploreSource(
      ruleExplore: <String, dynamic>{
        'bookList': 'class.row',
        'name': '<js>${_conditional('title', '')}</js>||@css:.row-title@text',
        'bookUrl': 'href',
      },
    );

    final books = await parser.exploreBooks(source, plain);
    expect(books.single.name, '小岛');
  });

  test('条目名称替换为空时使用外层回退', () async {
    final condition = _conditional('title', r'@css:.x@text##^x$');
    final source = exploreSource(
      ruleExplore: <String, dynamic>{
        'bookList': 'class.row',
        'name': '<js>$condition</js>||@css:.f@text',
        'bookUrl': 'href',
      },
    );

    final books = await parser.exploreBooks(source, plain);
    expect(books.single.name, '回退名称');
  });

  test('条件正则中的转义括号不影响外层回退', () async {
    const rule = r'''
@js:if (baseUrl.match(/on\(/)) {
  result = java.getString("");
} else {
  result = java.getString("@css:.x@text");
} ||@css:.f@text
''';

    final response = await engine.evaluate(
      const RuleRequest(
        rule: rule,
        content: _html,
        context: RuleContext(baseUrl: '$testSourceUrl/on('),
      ),
    );
    expect(response.values, ['回退名称']);
    expect(response.diagnostics, isEmpty);
  });

  test('选中分支的替换模式可包含 JS 标记', () async {
    final condition = _conditional('@css:.script-text@text##^@js:', 'title');
    final response = await engine.evaluate(
      RuleRequest(
        rule: '<js>$condition</js>',
        content: _html,
        context: const RuleContext(baseUrl: _compactUrl),
      ),
    );
    expect(response.values, ['书名']);
    expect(response.diagnostics, isEmpty);
  });

  test('有前置规则、脚本不完整或分支要求嵌套 JS 时沿用原诊断', () async {
    final script = _conditional('title', '.row-title@text');
    final nested = _conditional(
      "@js:if (baseUrl.match(/catalog/)) { result = java.getString('title'); } "
          "else { result = java.getString('href'); }",
      'title',
    );
    for (final rule in [
      'class.card@js:$script',
      '<js>$script</js>extra()',
      '<js>@js:$script</js>',
      '<js>$nested</js>',
      '<js>${_conditional("@css:.x@text@js:'脚本'##^x", 'title')}</js>',
    ]) {
      final response = await engine.evaluate(
        RuleRequest(
          rule: rule,
          content: _html,
          context: const RuleContext(baseUrl: _compactUrl),
        ),
      );
      expect(response.values, isEmpty, reason: rule);
      expect(response.outcome, RuleOutcome.capabilityUnsupported, reason: rule);
    }
  });

  test('已注入的 JS 求值器优先于静态条件', () async {
    final engine = DefaultRuleEngine(
      jsEvaluator: const UnsupportedJsEvaluator(),
    );
    final response = await engine.evaluate(
      RuleRequest(
        rule: '<js>${_conditional('class.card', 'class.row')}</js>',
        content: _html,
        context: const RuleContext(baseUrl: _compactUrl),
      ),
    );
    expect(response.outcome, RuleOutcome.capabilityUnsupported);
  });
}
