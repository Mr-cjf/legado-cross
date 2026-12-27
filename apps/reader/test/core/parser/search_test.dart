import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/default_rule_engine.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _searchHtml =
    '<html><body><div class="result">item-1</div>'
    '<div class="result">item-2</div></body></html>';

RuleHandler _searchHandler() {
  final items = <String, Map<String, String>>{
    'item-1': <String, String>{
      'h3@text': '示例书籍',
      '.author@text': '作者甲',
      '.intro@text': '简介一',
      '.kind@text': '玄幻',
      '.latest@text': '第一章 起点',
      '.time@text': '2026-12-01',
      'h3@href': '/book/1',
      'img@src': 'https://img.example.test/1.jpg',
      '.count@text': '12万字',
    },
    'item-2': <String, String>{
      'h3@text': '其他书籍',
      '.author@text': '作者乙',
      '.intro@text': '简介二',
      '.kind@text': '都市',
      '.latest@text': '第二章 终点',
      '.time@text': '2026-12-02',
      'h3@href': 'https://other.example.test/book/2',
      'img@src': 'cover/2.jpg',
      '.count@text': '30万字',
    },
  };
  return (request) {
    if (request.rule == '.result') {
      return many(items.keys.toList());
    }
    final item = items[request.content];
    if (item == null) return const RuleResponse();
    final value = item[request.rule];
    if (value == null) return const RuleResponse();
    return one(value);
  };
}

void main() {
  group('SourceParser.search', () {
    test('正常搜索：构造 URL 并按 ruleSearch 解析全部字段', () async {
      const url = 'https://example.test/search?q=%E7%A4%BA%E4%BE%8B&page=2';
      final http = FakeSourceHttpClient(<String, Object>{url: _searchHtml});
      final engine = FakeRuleEngine(_searchHandler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final books = await parser.search(searchSource(), '示例', page: 2);

      expect(http.requests.single.url, url);
      expect(books, hasLength(2));

      final first = books[0];
      expect(first.name, '示例书籍');
      expect(first.author, '作者甲');
      expect(first.intro, '简介一');
      expect(first.kind, '玄幻');
      expect(first.lastChapter, '第一章 起点');
      expect(first.updateTime, '2026-12-01');
      expect(first.bookUrl, 'https://example.test/book/1');
      expect(first.coverUrl, 'https://img.example.test/1.jpg');
      expect(first.wordCount, '12万字');
      expect(first.origin, testSourceUrl);
      expect(first.originName, '测试源');

      final second = books[1];
      expect(second.name, '其他书籍');
      expect(second.bookUrl, 'https://other.example.test/book/2');
      expect(second.coverUrl, 'https://example.test/cover/2.jpg');

      final listRequest = engine.requestsFor('.result').single;
      expect(listRequest.mode, RuleResultMode.all);
      expect(listRequest.content, _searchHtml);
      expect(listRequest.context.baseUrl, url);
      expect(listRequest.context.sourceKey, testSourceUrl);

      final nameRequest = engine.requestsFor('h3@text').first;
      expect(nameRequest.content, 'item-1');
      expect(nameRequest.mode, RuleResultMode.first);
      expect(nameRequest.context.baseUrl, url);
    });

    test('书源 enabledCookieJar=false 传入 SourceRequest', () async {
      const url = 'https://example.test/search?q=%E7%A4%BA%E4%BE%8B&page=1';
      final http = FakeSourceHttpClient(<String, Object>{url: _searchHtml});
      final engine = FakeRuleEngine(_searchHandler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      await parser.search(
        searchSource().copyWith(enabledCookieJar: false),
        '示例',
      );

      expect(http.requests.single.enabledCookieJar, isFalse);
    });

    test('书源 enabledCookieJar=true 传入 SourceRequest', () async {
      const url = 'https://example.test/search?q=%E7%A4%BA%E4%BE%8B&page=1';
      final http = FakeSourceHttpClient(<String, Object>{url: _searchHtml});
      final engine = FakeRuleEngine(_searchHandler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      await parser.search(
        searchSource().copyWith(enabledCookieJar: true),
        '示例',
      );

      expect(http.requests.single.enabledCookieJar, isTrue);
    });

    test('checkKeyWord 过滤不匹配条目', () async {
      final ruleSearch = <String, dynamic>{
        'checkKeyWord': '示例',
        'bookList': '.result',
        'name': 'h3@text',
        'bookUrl': 'h3@href',
      };
      const url = 'https://example.test/search?q=%E7%A4%BA%E4%BE%8B&page=1';
      final http = FakeSourceHttpClient(<String, Object>{url: _searchHtml});
      final engine = FakeRuleEngine(_searchHandler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final books = await parser.search(
        searchSource(ruleSearch: ruleSearch),
        '示例',
      );

      expect(books, hasLength(1));
      expect(books.single.name, '示例书籍');
    });

    test('checkKeyWord 无匹配时抛可定位错误', () async {
      final ruleSearch = <String, dynamic>{
        'checkKeyWord': '不存在的关键词',
        'bookList': '.result',
        'name': 'h3@text',
        'bookUrl': 'h3@href',
      };
      const url = 'https://example.test/search?q=x&page=1';
      final http = FakeSourceHttpClient(<String, Object>{url: _searchHtml});
      final engine = FakeRuleEngine(_searchHandler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.search(searchSource(ruleSearch: ruleSearch), 'x'),
      );
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.phase, 'search');
      expect(error.field, 'ruleSearch.checkKeyWord');
      expect(error.rule, '不存在的关键词');
      expect(error.toString(), contains('ruleSearch.checkKeyWord'));
    });

    test('相对 bookUrl 按重定向后的最终 URL 解析', () async {
      const requestUrl =
          'https://example.test/search?q=%E7%A4%BA%E4%BE%8B&page=1';
      const finalUrl =
          'https://m.example.test/search?q=%E7%A4%BA%E4%BE%8B&page=1';
      final http = FakeSourceHttpClient(<String, Object>{
        requestUrl: SourceResponse(
          url: finalUrl,
          statusCode: 200,
          body: _searchHtml,
        ),
      });
      final engine = FakeRuleEngine(_searchHandler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final books = await parser.search(searchSource(), '示例');

      expect(books[0].bookUrl, 'https://m.example.test/book/1');
      expect(engine.requestsFor('.result').single.context.baseUrl, finalUrl);
    });

    test('缺少 searchUrl 抛 ruleMissing 且不发请求', () async {
      final http = FakeSourceHttpClient(<String, Object>{});
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.search(searchSource(searchUrl: null), '示例'),
      );
      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.phase, 'search');
      expect(error.field, 'searchUrl');
      expect(http.requests, isEmpty);
      expect(engine.requests, isEmpty);
    });

    test('缺少 ruleSearch.bookList 抛 ruleMissing 且不发请求', () async {
      final http = FakeSourceHttpClient(<String, Object>{});
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.search(
          searchSource(ruleSearch: <String, dynamic>{'name': 'h3@text'}),
          '示例',
        ),
      );
      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.phase, 'search');
      expect(error.field, 'ruleSearch.bookList');
      expect(http.requests, isEmpty);
    });

    test('HTTP 非 2xx 抛 http 错误（含状态码与 URL）', () async {
      const url = 'https://example.test/search?q=x&page=1';
      final http = FakeSourceHttpClient(<String, Object>{
        url: const SourceResponse(
          url: url,
          statusCode: 500,
          body: 'server error',
        ),
      });
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.search(searchSource(), 'x'),
      );
      expect(error.kind, ParserErrorKind.http);
      expect(error.phase, 'search');
      expect(error.statusCode, 500);
      expect(error.url, url);
      expect(engine.requests, isEmpty);
    });

    test('HTTP 请求抛异常时包装为 http 错误并保留 cause', () async {
      const url = 'https://example.test/search?q=x&page=1';
      final cause = Exception('socket closed');
      final http = FakeSourceHttpClient(<String, Object>{url: cause});
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.search(searchSource(), 'x'),
      );
      expect(error.kind, ParserErrorKind.http);
      expect(error.phase, 'search');
      expect(error.url, url);
      expect(error.cause, same(cause));
    });

    test('响应正文为空抛 emptyResult', () async {
      const url = 'https://example.test/search?q=x&page=1';
      final http = FakeSourceHttpClient(<String, Object>{
        url: const SourceResponse(url: url, statusCode: 200, body: '   '),
      });
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.search(searchSource(), 'x'),
      );
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.phase, 'search');
      expect(error.url, url);
    });

    test('bookList 规则无结果抛 emptyResult（含规则信息）', () async {
      const url = 'https://example.test/search?q=x&page=1';
      final http = FakeSourceHttpClient(<String, Object>{url: _searchHtml});
      final engine = FakeRuleEngine((_) => const RuleResponse());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.search(searchSource(), 'x'),
      );
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.phase, 'search');
      expect(error.field, 'ruleSearch.bookList');
      expect(error.rule, '.result');
      expect(error.url, url);
    });

    test('条目缺少 name 抛 emptyResult（定位到条目与字段）', () async {
      const url = 'https://example.test/search?q=x&page=1';
      final http = FakeSourceHttpClient(<String, Object>{url: _searchHtml});
      final engine = FakeRuleEngine((request) {
        if (request.rule == '.result') return many(<String>['item-1']);
        if (request.rule == 'h3@href') return one('/book/1');
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.search(searchSource(), 'x'),
      );
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.field, 'ruleSearch.name');
      expect(error.rule, 'h3@text');
      expect(error.message, contains('第 1 个条目'));
    });

    test('条目缺少 bookUrl 抛 emptyResult', () async {
      const url = 'https://example.test/search?q=x&page=1';
      final http = FakeSourceHttpClient(<String, Object>{url: _searchHtml});
      final engine = FakeRuleEngine((request) {
        if (request.rule == '.result') return many(<String>['item-1']);
        if (request.rule == 'h3@text') return one('示例书籍');
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.search(searchSource(), 'x'),
      );
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.field, 'ruleSearch.bookUrl');
      expect(error.rule, 'h3@href');
    });

    test('缺少 ruleSearch.name 规则时抛 ruleMissing', () async {
      const url = 'https://example.test/search?q=x&page=1';
      final http = FakeSourceHttpClient(<String, Object>{url: _searchHtml});
      final engine = FakeRuleEngine((request) {
        if (request.rule == '.result') return many(<String>['item-1']);
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.search(
          searchSource(
            ruleSearch: <String, dynamic>{
              'bookList': '.result',
              'bookUrl': 'h3@href',
            },
          ),
          'x',
        ),
      );
      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.field, 'ruleSearch.name');
    });

    test('规则引擎抛异常时包装为 ruleEvaluation（含字段与规则）', () async {
      const url = 'https://example.test/search?q=x&page=1';
      final http = FakeSourceHttpClient(<String, Object>{url: _searchHtml});
      final cause = StateError('bad xpath');
      final engine = FakeRuleEngine((_) => throw cause);
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.search(searchSource(), 'x'),
      );
      expect(error.kind, ParserErrorKind.ruleEvaluation);
      expect(error.phase, 'search');
      expect(error.field, 'ruleSearch.bookList');
      expect(error.rule, '.result');
      expect(error.cause, same(cause));
      expect(error.toString(), contains('ruleSearch.bookList'));
    });
  });

  group('SourceParser.exploreBooks', () {
    test('按分类 URL 抓取并用 ruleExplore 解析', () async {
      const url = 'https://example.test/list/2.html';
      final http = FakeSourceHttpClient(<String, Object>{
        url: '<html>list</html>',
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == '.item') return many(<String>['e1', 'e2']);
        if (request.content == 'e1') {
          if (request.rule == '.name@text') return one('发现书一');
          if (request.rule == '.link@href') return one('/book/e1');
        }
        if (request.content == 'e2') {
          if (request.rule == '.name@text') return one('发现书二');
          if (request.rule == '.link@href') return one('/book/e2');
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      const category = ExploreCategory(title: '分类', url: '/list/{{page}}.html');

      final books = await parser.exploreBooks(
        exploreSource(),
        category,
        page: 2,
      );

      expect(http.requests.single.url, url);
      expect(books, hasLength(2));
      expect(books[0].name, '发现书一');
      expect(books[0].bookUrl, 'https://example.test/book/e1');
      expect(books[1].name, '发现书二');
      expect(books[1].bookUrl, 'https://example.test/book/e2');
      expect(engine.requestsFor('.item').single.mode, RuleResultMode.all);
    });

    test('分类 URL 为空抛 ruleMissing 且不发请求', () async {
      final http = FakeSourceHttpClient(<String, Object>{});
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.exploreBooks(
          exploreSource(),
          const ExploreCategory(title: '空分类', url: ''),
        ),
      );
      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.phase, 'explore');
      expect(error.field, 'exploreUrl.url');
      expect(http.requests, isEmpty);
    });

    test('缺少 ruleExplore.bookList 抛 ruleMissing 且不发请求', () async {
      final http = FakeSourceHttpClient(<String, Object>{});
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.exploreBooks(
          exploreSource(ruleExplore: <String, dynamic>{'name': '.name@text'}),
          const ExploreCategory(title: '分类', url: '/list/{{page}}.html'),
        ),
      );
      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.phase, 'explore');
      expect(error.field, 'ruleExplore.bookList');
      expect(http.requests, isEmpty);
    });

    test('发现页 HTTP 失败抛 http 错误（phase=explore）', () async {
      const url = 'https://example.test/list/1.html';
      final http = FakeSourceHttpClient(<String, Object>{
        url: const SourceResponse(url: url, statusCode: 403, body: 'forbidden'),
      });
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.exploreBooks(
          exploreSource(),
          const ExploreCategory(title: '分类', url: '/list/{{page}}.html'),
        ),
      );
      expect(error.kind, ParserErrorKind.http);
      expect(error.phase, 'explore');
      expect(error.statusCode, 403);
      expect(error.url, url);
    });
  });

  group('选填字段含不支持表达式时 search / exploreBooks 仍保留有效条目', () {
    const html =
        '<html><body>'
        '<div class="result">'
        '<h3><a href="/book/1">示例书籍</a></h3>'
        '<span class="author">作者甲</span>'
        '<span class="latest">第一章</span>'
        '<span class="time">2026-12-01</span>'
        '<img src="/images/1.jpg">'
        '</div>'
        '<div class="result">'
        '<h3><a href="https://other.example.test/book/2">其他书籍</a></h3>'
        '<span class="author">作者乙</span>'
        '<span class="latest">第二章</span>'
        '<span class="time">2026-12-02</span>'
        '<img src="https://img.example.test/2.jpg">'
        '</div>'
        '</body></html>';

    final rule = <String, dynamic>{
      'bookList': '@css:.result@html',
      'name': '@css:h3 a@text',
      'bookUrl': '@css:h3 a@href',
      'author': '@css:.author@text',
      'intro': "@js:result + '__UNSUPPORTED_INTRO__'",
      'kind': '<js>result + "__UNSUPPORTED_KIND__"</js>',
      'lastChapter': '@css:.latest@text',
      'updateTime': '@css:.time@text',
      'coverUrl': '@css:img@src',
      'wordCount': '{{1 + 2}}',
    };

    final scenarios = <({String name, bool explore, String url})>[
      (
        name: 'search',
        explore: false,
        url: 'https://example.test/search?q=x&page=1',
      ),
      (
        name: 'exploreBooks',
        explore: true,
        url: 'https://example.test/list/1.html',
      ),
    ];

    for (final scenario in scenarios) {
      test('${scenario.name} 保留书名与链接正确的条目，不支持选填为空', () async {
        final http = FakeSourceHttpClient(<String, Object>{scenario.url: html});
        final parser = SourceParser(
          ruleEngine: DefaultRuleEngine(),
          httpClient: http,
        );
        final books = scenario.explore
            ? await parser.exploreBooks(
                exploreSource(ruleExplore: rule),
                const ExploreCategory(title: '分类', url: '/list/{{page}}.html'),
              )
            : await parser.search(searchSource(ruleSearch: rule), 'x');

        expect(http.requests.map((r) => r.url), <String>[scenario.url]);
        expect(books, hasLength(2));
        expect(books[0].name, '示例书籍');
        expect(books[0].bookUrl, 'https://example.test/book/1');
        expect(books[0].author, '作者甲');
        expect(books[0].lastChapter, '第一章');
        expect(books[0].updateTime, '2026-12-01');
        expect(books[0].coverUrl, 'https://example.test/images/1.jpg');
        expect(books[0].intro, isEmpty);
        expect(books[0].kind, isEmpty);
        expect(books[0].wordCount, isEmpty);

        expect(books[1].name, '其他书籍');
        expect(books[1].bookUrl, 'https://other.example.test/book/2');
        expect(books[1].author, '作者乙');
        expect(books[1].lastChapter, '第二章');
        expect(books[1].updateTime, '2026-12-02');
        expect(books[1].coverUrl, 'https://img.example.test/2.jpg');
        expect(books[1].intro, isEmpty);
        expect(books[1].kind, isEmpty);
        expect(books[1].wordCount, isEmpty);

        for (final book in books) {
          final optional = <String>[
            book.intro,
            book.kind,
            book.wordCount,
          ].join('|');
          expect(optional, isNot(contains('@js:')));
          expect(optional, isNot(contains('<js>')));
          expect(optional, isNot(contains('{{')));
          expect(optional, isNot(contains('__UNSUPPORTED')));
        }
      });
    }
  });

  test('BookSource 类型仅通过契约依赖（编译期保证）', () {
    // 引用 BookSource 以确认测试源构造走 3A 模型。
    expect(searchSource().bookSourceUrl, testSourceUrl);
  });
}
