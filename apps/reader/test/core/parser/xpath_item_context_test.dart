import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/engine/html_xpath.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

/// 中性合成 HTML：书目卡片容器 + 标题/作者/链接字段。
const String _cardListHtml = '''
<html><body>
<div class="book-card"><span class="book-title">星海-初章</span><span class="book-author">云舟</span><a class="book-link" href="/book/1">详情</a></div>
<div class="book-card"><span class="book-title">晨光-末章</span><span class="book-author">松岚</span><a class="book-link" href="/book/2">详情</a></div>
</body></html>
''';

const String _bookListRule = '@XPath://div[@class="book-card"]';
const String _titleRule = '@XPath://span[@class="book-title"]';
const String _authorRule = '@XPath://span[@class="book-author"]';
const String _linkRule = '@XPath://a[@class="book-link"]/@href';
const String _titleTextRule = '@XPath://span[@class="book-title"]/text()';
const String _titleJsRule =
    "@XPath://span[@class=\"book-title\"]@js:result.split('-').join('·')";

void main() {
  final engine = DefaultRuleEngine();

  Future<RuleResponse> run(
    String rule, {
    Object? content = _cardListHtml,
    RuleResultMode mode = RuleResultMode.first,
    RuleContext context = const RuleContext(),
  }) {
    return engine.evaluate(
      RuleRequest(rule: rule, content: content, mode: mode, context: context),
    );
  }

  group('引擎：XPath 元素节点（标量取文本，列表保留 XML）', () {
    test('标量 first 未写 /text() 的元素 XPath 返回纯文本', () async {
      expect((await run(_titleRule)).values, <String>['星海-初章']);
    });

    test('默认 // XPath 在标量上下文返回纯文本', () async {
      expect((await run('//span[@class="book-title"]')).values, <String>[
        '星海-初章',
      ]);
    });

    test('属性与显式 /text() 保持原行为', () async {
      expect((await run(_linkRule)).values, <String>['/book/1']);
      expect((await run(_titleTextRule)).values, <String>['星海-初章']);
    });

    test('列表 all 模式选中容器元素保留 XML，供后续字段解析', () async {
      final scalarDefault = await run(_bookListRule, mode: RuleResultMode.all);
      expect(scalarDefault.values, <String>['星海-初章云舟详情', '晨光-末章松岚详情']);

      final res = await run(
        _bookListRule,
        mode: RuleResultMode.all,
        context: const RuleContext(xpathElementAsXml: true),
      );
      expect(res.values, hasLength(2));
      expect(
        res.values.first,
        contains('<span class="book-title">星海-初章</span>'),
      );
    });

    test('非列表 all 模式（正文批量等标量字段）元素取文本', () async {
      final res = await run(_titleRule, mode: RuleResultMode.all);
      expect(res.values, <String>['星海-初章', '晨光-末章']);
    });

    test('@js: 纯 split/join 转换前取得纯文本', () async {
      expect((await run(_titleJsRule)).values, <String>['星海·初章']);
    });

    test('容器字段上下文下 @js: 纯 split/join 仍在纯文本上转换', () async {
      final res = await run(
        _titleJsRule,
        mode: RuleResultMode.all,
        context: const RuleContext(xpathElementAsXml: true),
      );
      expect(res.values, <String>['星海·初章', '晨光·末章']);
    });
  });

  group('HtmlXPath.evaluate 元素节点模式', () {
    test('默认取元素文本，elementAsXml 时取序列化 XML，属性与 /text() 不受影响', () {
      final logs = <String>[];
      expect(
        HtmlXPath.evaluate(
          _cardListHtml,
          '//span[@class="book-title"]',
          all: false,
          logs: logs,
        ),
        <String>['星海-初章'],
      );
      final xml = HtmlXPath.evaluate(
        _cardListHtml,
        '//span[@class="book-title"]',
        all: false,
        logs: logs,
        elementAsXml: true,
      );
      expect(xml.single, contains('<span class="book-title">星海-初章</span>'));
      expect(
        HtmlXPath.evaluate(
          _cardListHtml,
          '//a[@class="book-link"]/@href',
          all: false,
          logs: logs,
        ),
        <String>['/book/1'],
      );
      expect(
        HtmlXPath.evaluate(
          _cardListHtml,
          '//span[@class="book-title"]/text()',
          all: false,
          logs: logs,
          elementAsXml: true,
        ),
        <String>['星海-初章'],
      );
      final allText = HtmlXPath.evaluate(
        _cardListHtml,
        '//div[@class="book-card"]',
        all: true,
        logs: logs,
      );
      expect(allText, hasLength(2));
      expect(allText.first, contains('星海-初章'));
    });
  });

  group('SourceParser：搜索、发现、目录、详情列表上下文与标量字段', () {
    test('搜索：bookList 保留 XML，name/author 标量取文本，@js: 在纯文本上转换', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=%E6%B5%8B%E8%AF%95&page=1':
            _cardListHtml,
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final source = searchSource(
        ruleSearch: <String, dynamic>{
          'bookList': _bookListRule,
          'name': _titleJsRule,
          'author': _authorRule,
          'bookUrl': _linkRule,
        },
      );

      final books = await parser.search(source, '测试');

      expect(books, hasLength(2));
      expect(books[0].name, '星海·初章');
      expect(books[1].name, '晨光·末章');
      expect(books[0].author, '云舟');
      expect(books[0].bookUrl, 'https://example.test/book/1');
      expect(books[1].bookUrl, 'https://example.test/book/2');
    });

    test('发现：bookList 保留 XML，name 标量取文本', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/list/1.html': _cardListHtml,
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final source = exploreSource(
        ruleExplore: <String, dynamic>{
          'bookList': _bookListRule,
          'name': _titleRule,
          'author': _authorRule,
          'bookUrl': _linkRule,
        },
      );

      final books = await parser.exploreBooks(
        source,
        const ExploreCategory(title: '分类', url: '/list/{{page}}.html'),
      );

      expect(books, hasLength(2));
      expect(books[0].name, '星海-初章');
      expect(books[0].author, '云舟');
      expect(books[0].bookUrl, 'https://example.test/book/1');
    });

    test('目录：chapterList 保留 XML，chapterName 标量取文本', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/toc': _cardListHtml,
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final source = tocSource(
        ruleToc: <String, dynamic>{
          'chapterList': _bookListRule,
          'chapterName': _titleRule,
          'chapterUrl': _linkRule,
        },
      );

      final result = await parser.toc(source, 'https://example.test/toc');

      expect(result.chapters, hasLength(2));
      expect(result.chapters[0].title, '星海-初章');
      expect(result.chapters[1].title, '晨光-末章');
      expect(result.chapters[0].url, 'https://example.test/book/1');
    });

    test('详情：init 列表首项保留 XML，name/author 标量取文本', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/book/1': _cardListHtml,
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final source = bookInfoSource(
        ruleBookInfo: <String, dynamic>{
          'init': _bookListRule,
          'name': _titleRule,
          'author': _authorRule,
        },
      );

      final info = await parser.bookInfo(source, 'https://example.test/book/1');

      expect(info.name, '星海-初章');
      expect(info.author, '云舟');
    });
  });
}
