import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _sourceWithSlash = 'https://example.test/';
const String _html =
    '<html><body><div class="result">item-1</div></body></html>';

RuleHandler _oneItemHandler() {
  return (request) {
    if (request.rule == '.result') return many(<String>['item-1']);
    if (request.content == 'item-1') {
      if (request.rule == 'h3@text') return one('示例书籍');
      if (request.rule == 'h3@href') return one('/book/1');
    }
    return const RuleResponse();
  };
}

BookSource _searchBookSource({
  required String bookSourceUrl,
  String searchUrl =
      '{{source.getBookSourceUrl()}}search?q={{key}}&page={{page}}',
}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': bookSourceUrl,
    'bookSourceName': '测试源',
    'searchUrl': searchUrl,
    'ruleSearch': <String, dynamic>{
      'bookList': '.result',
      'name': 'h3@text',
      'bookUrl': 'h3@href',
    },
  });
}

BookSource _exploreBookSource(String bookSourceUrl) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': bookSourceUrl,
    'bookSourceName': '发现源',
    'exploreUrl': '[{"title":"分类","url":"/list/{{page}}.html"}]',
    'ruleExplore': <String, dynamic>{
      'bookList': '.item',
      'name': '.name@text',
      'bookUrl': '.link@href',
    },
  });
}

FakeRuleEngine _exploreEngine() {
  return FakeRuleEngine((request) {
    if (request.rule == '.item') return many(<String>['e1']);
    if (request.content == 'e1') {
      if (request.rule == '.name@text') return one('发现书一');
      if (request.rule == '.link@href') return one('/book/e1');
    }
    return const RuleResponse();
  });
}

const String _sourceSearchTemplate =
    '{{source.getBookSourceUrl()}}search?q={{key}}&page={{page}}';

/// 白名单之外的猜测型表达式：不再视为可搜。
const List<String> _guessedExpressions = <String>[
  '{{source.getKey()}}search?q={{key}}',
  '{{source.bookSourceUrl}}search?q={{key}}',
  '{{bookSourceUrl}}search?q={{key}}',
  '{{source.getVariable("sg") ?? "xs"}}search?q={{key}}',
  '{{key + "&x=1"}}search',
  '{{(page)}}search',
];

void main() {
  group('buildSearchUrl', () {
    test('展开 {{source.getBookSourceUrl()}} 为运行时书源地址原值', () {
      final built = buildSearchUrl(
        searchUrl: _sourceSearchTemplate,
        bookSourceUrl: 'https://example.test/',
        key: '三国',
        page: 2,
      );
      expect(built, 'https://example.test/search?q=%E4%B8%89%E5%9B%BD&page=2');
    });

    test('不自动补斜杠：原值无尾斜杠时按原样拼接', () {
      final built = buildSearchUrl(
        searchUrl: '{{source.getBookSourceUrl()}}/search?q={{key}}',
        bookSourceUrl: 'https://example.test/sub',
        key: 'k',
        page: 1,
      );
      expect(built, 'https://example.test/sub/search?q=k');
    });

    test('展开 {{baseUrl}}：与来源地址占位符同义（有基址）', () {
      expect(
        buildSearchUrl(
          searchUrl: '{{baseUrl}}search?q={{key}}&page={{page}}',
          bookSourceUrl: _sourceWithSlash,
          key: 'k',
          page: 2,
        ),
        'https://example.test/search?q=k&page=2',
      );
      expect(
        searchUrlUnsupportedReason(
          '{{baseUrl}}search?q={{key}}&page={{page}}',
          _sourceWithSlash,
        ),
        isNull,
      );
      expect(
        buildSearchUrl(
          searchUrl: '{{ baseUrl }}/search?q={{key}}',
          bookSourceUrl: testSourceUrl,
          key: 'k',
          page: 1,
        ),
        'https://example.test/search?q=k',
      );
      expect(
        buildSearchUrl(
          searchUrl: '{{baseUrl}}search,{"method":"POST","body":"q={{key}}"}',
          bookSourceUrl: _sourceWithSlash,
          key: 'k',
          page: 1,
        ),
        'https://example.test/search,{"method":"POST","body":"q=k"}',
      );
      expect(
        buildSearchUrl(
          searchUrl: 'https://api.test/s?q={{key}}&b={{baseUrl}}',
          bookSourceUrl: _sourceWithSlash,
          key: 'k',
          page: 1,
        ),
        'https://api.test/s?q=k&b=https://example.test/',
      );
    });

    test('{{baseUrl}} 缺基址时拒绝（与来源地址占位符同口径）', () {
      for (final template in <String>[
        '{{baseUrl}}search?q={{key}}',
        '{{baseUrl}}/search?q={{key}}',
      ]) {
        expect(
          () => buildSearchUrl(
            searchUrl: template,
            bookSourceUrl: '',
            key: 'k',
            page: 1,
          ),
          throwsA(isA<DynamicUrlTemplateException>()),
          reason: template,
        );
        expect(
          searchUrlUnsupportedReason(template, ''),
          isNotNull,
          reason: template,
        );
      }
    });

    test('{{baseUrl}} 无分界拼接改变主机（跨主机）时拒绝且不泄漏地址', () {
      const template = '{{baseUrl}}search?q={{key}}';
      expect(
        () => buildSearchUrl(
          searchUrl: template,
          bookSourceUrl: testSourceUrl,
          key: 'k',
          page: 1,
        ),
        throwsA(isA<DynamicUrlTemplateException>()),
      );
      final reason = searchUrlUnsupportedReason(template, testSourceUrl);
      expect(reason, isNotNull);
      expect(reason, isNot(contains('example.test')));
      expect(reason, isNot(contains('baseUrl')));
    });

    test('单遍展开：{{baseUrl}} 注入值中的占位符不会被二次解释', () {
      expect(
        () => buildSearchUrl(
          searchUrl: '{{baseUrl}}/search',
          bookSourceUrl: 'https://example.test/{{key}}/',
          key: 'k',
          page: 1,
        ),
        throwsA(isA<DynamicUrlTemplateException>()),
      );
    });

    test('来源占位符在地址开头且无分界拼接会改变主机时拒绝', () {
      for (final template in <String>[
        _sourceSearchTemplate,
        '{{ source.getBookSourceUrl() }}search?q={{key}}',
        '{{source.getBookSourceUrl()}}list/{{page}}.html',
      ]) {
        expect(
          () => buildSearchUrl(
            searchUrl: template,
            bookSourceUrl: testSourceUrl,
            key: 'k',
            page: 1,
          ),
          throwsA(isA<DynamicUrlTemplateException>()),
          reason: template,
        );
        final reason = searchUrlUnsupportedReason(template, testSourceUrl);
        expect(reason, isNotNull, reason: template);
        expect(reason, isNot(contains('example.test')), reason: template);
        expect(reason, isNot(contains('search')), reason: template);
      }
    });

    test('来源占位符在地址开头时保留分界拼接等正常行为', () {
      const noSlashSource = 'https://example.test';
      final cases =
          <({String source, String template, int page, String expected})>[
            (
              source: noSlashSource,
              template: '{{source.getBookSourceUrl()}}/search?q={{key}}&page={{page}}',
              page: 1,
              expected: 'https://example.test/search?q=k&page=1',
            ),
            (
              source: noSlashSource,
              template: '{{source.getBookSourceUrl()}}?q={{key}}&page={{page}}',
              page: 1,
              expected: 'https://example.test?q=k&page=1',
            ),
            (
              source: noSlashSource,
              template: '{{source.getBookSourceUrl()}},{"method":"POST","body":"q={{key}}"}',
              page: 1,
              expected: 'https://example.test,{"method":"POST","body":"q=k"}',
            ),
            (
              source: 'https://example.test/sub',
              template: _sourceSearchTemplate,
              page: 1,
              expected: 'https://example.test/subsearch?q=k&page=1',
            ),
            (
              source: noSlashSource,
              template: '{{source.getBookSourceUrl()}}:8443/search?q={{key}}',
              page: 1,
              expected: 'https://example.test:8443/search?q=k',
            ),
            (
              source: 'https://example.test:8080',
              template: '{{source.getBookSourceUrl()}}/search?q={{key}}',
              page: 1,
              expected: 'https://example.test:8080/search?q=k',
            ),
            (
              source: noSlashSource,
              template: '  {{source.getBookSourceUrl()}}/search?q={{key}}  ',
              page: 1,
              expected: 'https://example.test/search?q=k',
            ),
          ];
      for (final c in cases) {
        final built = buildSearchUrl(
          searchUrl: c.template,
          bookSourceUrl: c.source,
          key: 'k',
          page: c.page,
        );
        expect(built, c.expected, reason: c.template);
        expect(
          searchUrlUnsupportedReason(c.template, c.source),
          isNull,
          reason: c.template,
        );
      }
    });

    test('查询参数与选项中使用来源占位符不受主机边界限制影响', () {
      const noSlashSource = 'https://example.test';
      const queryTemplate =
          'https://example.test/search?q={{key}}&s={{source.getBookSourceUrl()}}';
      expect(
        buildSearchUrl(
          searchUrl: queryTemplate,
          bookSourceUrl: noSlashSource,
          key: 'k',
          page: 1,
        ),
        'https://example.test/search?q=k&s=https://example.test',
      );
      expect(searchUrlUnsupportedReason(queryTemplate, noSlashSource), isNull);

      const optionTemplate =
          'https://example.test/search,{"body":"q={{key}}&s={{source.getBookSourceUrl()}}"}';
      expect(
        buildSearchUrl(
          searchUrl: optionTemplate,
          bookSourceUrl: noSlashSource,
          key: 'k',
          page: 1,
        ),
        'https://example.test/search,{"body":"q=k&s=https://example.test"}',
      );
      expect(searchUrlUnsupportedReason(optionTemplate, noSlashSource), isNull);
    });

    test('占位符兼容可选空格', () {
      final built = buildSearchUrl(
        searchUrl:
            '{{ source.getBookSourceUrl() }}search?q={{ key }}&page={{ page }}',
        bookSourceUrl: _sourceWithSlash,
        key: 'k',
        page: 3,
      );
      expect(built, 'https://example.test/search?q=k&page=3');
    });

    test('白名单之外的猜测型表达式不再接受（baseUrl 见同义展开用例）', () {
      for (final template in _guessedExpressions) {
        expect(
          () => buildSearchUrl(
            searchUrl: template,
            bookSourceUrl: _sourceWithSlash,
            key: 'k',
            page: 1,
          ),
          throwsA(isA<DynamicUrlTemplateException>()),
          reason: template,
        );
        expect(
          searchUrlUnsupportedReason(template, _sourceWithSlash),
          isNotNull,
          reason: template,
        );
      }
    });

    test('key 按 URL 编码插入，page 为数字', () {
      final built = buildSearchUrl(
        searchUrl: 'https://example.test/s?q={{key}}&p={{page}}',
        bookSourceUrl: _sourceWithSlash,
        key: '三国 演义',
        page: 3,
      );
      expect(
        built,
        'https://example.test/s?q=%E4%B8%89%E5%9B%BD%20%E6%BC%94%E4%B9%89&p=3',
      );
    });

    test('相对搜索地址按 bookSourceUrl 解析（保留 resolveUrl 行为）', () {
      final built = buildSearchUrl(
        searchUrl: '/search?q={{key}}',
        bookSourceUrl: 'https://example.test/base/',
        key: 'k',
        page: 1,
      );
      expect(built, 'https://example.test/search?q=k');
    });

    test('相对搜索地址遇无效书源地址时给出固定安全原因', () {
      expect(
        () => buildSearchUrl(
          searchUrl: '/search?q={{key}}',
          bookSourceUrl: 'not a url',
          key: 'k',
          page: 1,
        ),
        throwsA(isA<DynamicUrlTemplateException>()),
      );
      final reason = searchUrlUnsupportedReason(
        '/search?q={{key}}',
        'not a url',
      );
      expect(reason, isNotNull);
      expect(reason, isNot(contains('/search')));
      expect(reason, isNot(contains('not a url')));
    });

    test('单遍展开：来源地址原值中的占位符不会被二次解释', () {
      expect(
        () => buildSearchUrl(
          searchUrl: '{{source.getBookSourceUrl()}}search',
          bookSourceUrl: 'https://example.test/{{key}}/',
          key: 'k',
          page: 1,
        ),
        throwsA(isA<DynamicUrlTemplateException>()),
      );
    });

    test('缺少书源地址时拒绝来源地址占位符', () {
      expect(
        () => buildSearchUrl(
          searchUrl: _sourceSearchTemplate,
          bookSourceUrl: '',
          key: 'k',
          page: 1,
        ),
        throwsA(isA<DynamicUrlTemplateException>()),
      );
    });

    test('来源地址值注入尾随选项、含 userInfo 或花括号时拒绝', () {
      for (final value in <String>[
        'https://example.test/,{"method":"POST"}',
        'https://user:pass@example.test/',
        'https://example.test/{{key}}',
        ' https://example.test/',
        'https://example.test/\n',
      ]) {
        expect(
          () => buildSearchUrl(
            searchUrl: _sourceSearchTemplate,
            bookSourceUrl: value,
            key: 'k',
            page: 1,
          ),
          throwsA(isA<DynamicUrlTemplateException>()),
          reason: value,
        );
        expect(
          searchUrlUnsupportedReason(_sourceSearchTemplate, value),
          isNotNull,
          reason: value,
        );
      }
    });

    test('模板自身含 userInfo 或多余花括号时拒绝', () {
      for (final template in <String>[
        'https://user:pass@example.test/search?q={{key}}',
        'https://example.test/search?q={{key}}&x={a}',
      ]) {
        expect(
          () => buildSearchUrl(
            searchUrl: template,
            bookSourceUrl: _sourceWithSlash,
            key: 'k',
            page: 1,
          ),
          throwsA(isA<DynamicUrlTemplateException>()),
          reason: template,
        );
      }
    });

    test('非 HTTP(S) 地址与动态脚本地址被拒绝', () {
      for (final template in <String>[
        'file:///etc/passwd',
        '@js:getUrl()',
        '<js>result</js>',
        'javascript:getUrl()',
      ]) {
        expect(
          () => buildSearchUrl(
            searchUrl: template,
            bookSourceUrl: _sourceWithSlash,
            key: 'k',
            page: 1,
          ),
          throwsA(isA<DynamicUrlTemplateException>()),
          reason: template,
        );
      }
    });

    test('超出模板长度与表达式数量上限时拒绝', () {
      final tooLong =
          'https://example.test/?q={{key}}&pad=${'a' * (maxDynamicUrlTemplateLength + 1)}';
      expect(
        () => buildSearchUrl(
          searchUrl: tooLong,
          bookSourceUrl: _sourceWithSlash,
          key: 'k',
          page: 1,
        ),
        throwsA(isA<DynamicUrlTemplateException>()),
      );
      final tooMany =
          'https://example.test/?q={{key}}${'&p={{page}}' * (maxDynamicUrlTemplateCount + 1)}';
      expect(
        () => buildSearchUrl(
          searchUrl: tooMany,
          bookSourceUrl: _sourceWithSlash,
          key: 'k',
          page: 1,
        ),
        throwsA(isA<DynamicUrlTemplateException>()),
      );
    });

    test('展开后加末尾固定字符刚好达上限可通过，超 1 则拒绝', () {
      final key = 'k' * 10;
      final exactTail = 'a' * (maxDynamicExpandedLength - key.length);
      final exactTemplate = '{{key}}$exactTail';
      expect(
        exactTemplate.length,
        lessThanOrEqualTo(maxDynamicUrlTemplateLength),
      );
      final built = expandUrlTemplateWithContext(
        exactTemplate,
        key: key,
        page: 1,
        bookSourceUrl: _sourceWithSlash,
      );
      expect(built.length, maxDynamicExpandedLength);
      expect(built, '$key$exactTail');

      final overTail = 'a' * (maxDynamicExpandedLength - key.length + 1);
      final overTemplate = '{{key}}$overTail';
      expect(
        overTemplate.length,
        lessThanOrEqualTo(maxDynamicUrlTemplateLength),
      );
      expect(
        () => expandUrlTemplateWithContext(
          overTemplate,
          key: key,
          page: 1,
          bookSourceUrl: _sourceWithSlash,
        ),
        throwsA(
          isA<DynamicUrlTemplateException>().having(
            (e) => e.reason,
            'reason',
            '地址模板展开结果过长',
          ),
        ),
      );
    });

    test('超大 key 在编码前即因展开结果过长被拒绝', () {
      final hugeKey = 'k' * (maxDynamicExpandedLength + 1);
      expect(
        () => expandUrlTemplateWithContext(
          '{{key}}',
          key: hugeKey,
          page: 1,
          bookSourceUrl: _sourceWithSlash,
        ),
        throwsA(
          isA<DynamicUrlTemplateException>().having(
            (e) => e.reason,
            'reason',
            '地址模板展开结果过长',
          ),
        ),
      );
    });
  });

  group('searchUrlUnsupportedReason', () {
    test('白名单模板返回 null（旧 key/page 与来源地址占位符）', () {
      expect(
        searchUrlUnsupportedReason(_sourceSearchTemplate, _sourceWithSlash),
        isNull,
      );
      expect(
        searchUrlUnsupportedReason(
          'https://example.test/search?q={{key}}&page={{page}}',
          testSourceUrl,
        ),
        isNull,
      );
    });

    test('非法与猜测型表达式返回安全简短原因（不含原始表达式）', () {
      const cases = <String>[
        '{{getUrl()}}',
        "{{java.lang.Runtime.getRuntime().exec('x')}}",
        '{{@js:result}}',
        '{{keyword}}',
        '{{key',
        '{{key {{page}}}}',
        ..._guessedExpressions,
        'file:///etc/passwd',
        '@js:getUrl()',
      ];
      for (final template in cases) {
        final reason = searchUrlUnsupportedReason(template, _sourceWithSlash);
        expect(reason, isNotNull, reason: template);
        expect(reason, isNot(contains('{{')), reason: template);
        expect(
          reason!.toLowerCase(),
          isNot(contains('exec')),
          reason: template,
        );
        expect(reason, isNot(contains('Runtime')), reason: template);
        expect(reason, isNot(contains('getVariable')), reason: template);
        expect(reason, isNot(contains('baseUrl')), reason: template);
        expect(reason, isNot(contains('example.test')), reason: template);
      }
    });

    test('缺少书源地址时来源地址占位符不可用', () {
      expect(searchUrlUnsupportedReason(_sourceSearchTemplate, ''), isNotNull);
    });

    test('未接入的尾随选项（js）返回原因', () {
      expect(
        searchUrlUnsupportedReason(
          '{{source.getBookSourceUrl()}}search?q={{key}},{"js":"x"}',
          _sourceWithSlash,
        ),
        isNotNull,
      );
    });

    test('尾随选项 JSON 非法时给出固定原因且不泄漏地址与选项', () {
      const template = '{{source.getBookSourceUrl()}}search?q={{key}},{bad}';
      final reason = searchUrlUnsupportedReason(template, _sourceWithSlash);
      expect(reason, '搜索地址的尾随选项格式无效');
      expect(reason, isNot(contains('example.test')));
      expect(reason, isNot(contains('search')));
      expect(reason, isNot(contains('bad')));
    });

    test('来源地址注入选项时给出固定原因且不泄漏原值', () {
      const value = 'https://example.test/,{"method":"POST"}';
      final reason = searchUrlUnsupportedReason(_sourceSearchTemplate, value);
      expect(reason, isNotNull);
      expect(reason, isNot(contains('example.test')));
      expect(reason, isNot(contains('method')));
      expect(reason, isNot(contains(',')));
    });
  });

  group('SourceParser.search 与动态模板', () {
    test('使用运行时 bookSourceUrl 原值展开并发出请求（非界面调用）', () async {
      const url = 'https://example.test/search?q=%E4%B8%89%E5%9B%BD&page=1';
      final http = FakeSourceHttpClient(<String, Object>{url: _html});
      final engine = FakeRuleEngine(_oneItemHandler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final books = await parser.search(
        _searchBookSource(bookSourceUrl: _sourceWithSlash),
        '三国',
      );

      expect(http.requests.single.url, url);
      expect(books.single.name, '示例书籍');
      expect(books.single.bookUrl, 'https://example.test/book/1');
      expect(books.single.origin, _sourceWithSlash);
    });

    test('尾随选项保留并交给请求构造（method / body）', () async {
      const searchUrl =
          '{{source.getBookSourceUrl()}}search,'
          '{"method":"POST","body":"q={{key}}"}';
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search': _html,
      });
      final engine = FakeRuleEngine(_oneItemHandler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      await parser.search(
        _searchBookSource(
          bookSourceUrl: _sourceWithSlash,
          searchUrl: searchUrl,
        ),
        'k',
      );

      final request = http.requests.single;
      expect(request.url, 'https://example.test/search');
      expect(request.method, 'POST');
      expect(request.body, 'q=k');
    });

    test('非法与猜测型模板抛 invalidFormat 且不发请求', () async {
      const cases = <String>[
        '{{getUrl()}}',
        "{{java.lang.Runtime.getRuntime().exec('x')}}",
        '@js:getUrl()',
        '{{@js:result}}',
        '{{keyword}}',
        '{{key',
        'file:///etc/passwd',
        ..._guessedExpressions,
      ];
      for (final template in cases) {
        final http = FakeSourceHttpClient(<String, Object>{});
        final parser = SourceParser(
          ruleEngine: FakeRuleEngine(_oneItemHandler()),
          httpClient: http,
        );
        final error = await captureParserException(
          () => parser.search(
            _searchBookSource(
              bookSourceUrl: _sourceWithSlash,
              searchUrl: template,
            ),
            'k',
          ),
        );
        expect(error.kind, ParserErrorKind.invalidFormat, reason: template);
        expect(error.phase, 'search', reason: template);
        expect(error.field, 'searchUrl', reason: template);
        expect(error.message, isNot(contains('{{')), reason: template);
        expect(error.message, isNot(contains('exec')), reason: template);
        expect(http.requests, isEmpty, reason: template);
      }
    });

    test('尾随选项 JSON 非法或来源地址注入选项时抛 invalidFormat、不发请求且不泄漏原始内容', () async {
      final cases = <({String sourceUrl, String template})>[
        (
          sourceUrl: _sourceWithSlash,
          template: '{{source.getBookSourceUrl()}}search?q={{key}},{bad}',
        ),
        (
          sourceUrl: 'https://example.test/,{"method":"POST"}',
          template: _sourceSearchTemplate,
        ),
        (
          sourceUrl: 'https://user:pass@example.test/',
          template: _sourceSearchTemplate,
        ),
      ];
      for (final c in cases) {
        final http = FakeSourceHttpClient(<String, Object>{});
        final parser = SourceParser(
          ruleEngine: FakeRuleEngine(_oneItemHandler()),
          httpClient: http,
        );
        final error = await captureParserException(
          () => parser.search(
            _searchBookSource(
              bookSourceUrl: c.sourceUrl,
              searchUrl: c.template,
            ),
            'k',
          ),
        );
        expect(error.kind, ParserErrorKind.invalidFormat, reason: c.template);
        expect(error.phase, 'search', reason: c.template);
        expect(error.field, 'searchUrl', reason: c.template);
        expect(
          error.message,
          isNot(contains('example.test')),
          reason: c.template,
        );
        expect(error.message, isNot(contains('bad')), reason: c.template);
        expect(error.message, isNot(contains('method')), reason: c.template);
        expect(error.message, isNot(contains('pass')), reason: c.template);
        expect(error.message, isNot(contains('{{')), reason: c.template);
        expect(http.requests, isEmpty, reason: c.template);
      }
    });

    test('来源无尾斜线时无分界拼接抛 invalidFormat、不发请求，分界拼接正常请求', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=k': _html,
      });
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(_oneItemHandler()),
        httpClient: http,
      );
      final error = await captureParserException(
        () =>
            parser.search(_searchBookSource(bookSourceUrl: testSourceUrl), 'k'),
      );
      expect(error.kind, ParserErrorKind.invalidFormat);
      expect(error.phase, 'search');
      expect(error.field, 'searchUrl');
      expect(error.message, isNot(contains('example.test')));
      expect(http.requests, isEmpty);

      final books = await parser.search(
        _searchBookSource(
          bookSourceUrl: testSourceUrl,
          searchUrl: '{{source.getBookSourceUrl()}}/search?q={{key}}',
        ),
        'k',
      );
      expect(http.requests.single.url, 'https://example.test/search?q=k');
      expect(books.single.name, '示例书籍');
    });

    test('旧 {{key}} / {{page}} 行为保持', () async {
      const url = 'https://example.test/search?q=%E7%A4%BA%E4%BE%8B&page=2';
      final http = FakeSourceHttpClient(<String, Object>{url: _html});
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(_oneItemHandler()),
        httpClient: http,
      );

      final books = await parser.search(searchSource(), '示例', page: 2);

      expect(http.requests.single.url, url);
      expect(books.single.name, '示例书籍');
    });
  });

  group('SourceParser.exploreBooks 与动态模板', () {
    test('分类地址按运行时 bookSourceUrl 原值展开（与搜索取值一致）', () async {
      const url = 'https://example.test/list/2.html';
      final http = FakeSourceHttpClient(<String, Object>{
        url: '<html>list</html>',
      });
      final parser = SourceParser(
        ruleEngine: _exploreEngine(),
        httpClient: http,
      );
      const category = ExploreCategory(
        title: '分类',
        url: '{{source.getBookSourceUrl()}}list/{{page}}.html',
      );

      final books = await parser.exploreBooks(
        _exploreBookSource(_sourceWithSlash),
        category,
        page: 2,
      );

      expect(http.requests.single.url, url);
      expect(books.single.name, '发现书一');
    });

    test('不自动补斜杠：无尾斜杠的来源地址按原样拼接', () async {
      const url = 'https://example.test/sub/list/2.html';
      final http = FakeSourceHttpClient(<String, Object>{
        url: '<html>list</html>',
      });
      final parser = SourceParser(
        ruleEngine: _exploreEngine(),
        httpClient: http,
      );
      const category = ExploreCategory(
        title: '分类',
        url: '{{source.getBookSourceUrl()}}/list/{{page}}.html',
      );

      await parser.exploreBooks(
        _exploreBookSource('https://example.test/sub'),
        category,
        page: 2,
      );

      expect(http.requests.single.url, url);
    });

    test('相对分类地址兼容旧行为', () async {
      const url = 'https://example.test/list/2.html';
      final http = FakeSourceHttpClient(<String, Object>{
        url: '<html>list</html>',
      });
      final parser = SourceParser(
        ruleEngine: _exploreEngine(),
        httpClient: http,
      );
      const category = ExploreCategory(title: '分类', url: '/list/{{page}}.html');

      final books = await parser.exploreBooks(
        _exploreBookSource(_sourceWithSlash),
        category,
        page: 2,
      );

      expect(http.requests.single.url, url);
      expect(books.single.name, '发现书一');
    });

    test('来源无尾斜线时分类无分界拼接抛 invalidFormat、不发请求，分界拼接正常请求', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/list/2.html': '<html>list</html>',
      });
      final parser = SourceParser(
        ruleEngine: _exploreEngine(),
        httpClient: http,
      );
      final error = await captureParserException(
        () => parser.exploreBooks(
          _exploreBookSource(testSourceUrl),
          const ExploreCategory(
            title: '分类',
            url: '{{source.getBookSourceUrl()}}list/{{page}}.html',
          ),
          page: 2,
        ),
      );
      expect(error.kind, ParserErrorKind.invalidFormat);
      expect(error.phase, 'explore');
      expect(error.field, 'exploreUrl.url');
      expect(error.message, isNot(contains('example.test')));
      expect(http.requests, isEmpty);

      final books = await parser.exploreBooks(
        _exploreBookSource(testSourceUrl),
        const ExploreCategory(
          title: '分类',
          url: '{{source.getBookSourceUrl()}}/list/{{page}}.html',
        ),
        page: 2,
      );
      expect(http.requests.single.url, 'https://example.test/list/2.html');
      expect(books.single.name, '发现书一');
    });

    test('分类地址 {{baseUrl}}：与来源地址占位符同义展开', () async {
      const url = 'https://example.test/list/2.html';
      final http = FakeSourceHttpClient(<String, Object>{
        url: '<html>list</html>',
      });
      final parser = SourceParser(
        ruleEngine: _exploreEngine(),
        httpClient: http,
      );
      const category = ExploreCategory(
        title: '分类',
        url: '{{baseUrl}}list/{{page}}.html',
      );

      final books = await parser.exploreBooks(
        _exploreBookSource(_sourceWithSlash),
        category,
        page: 2,
      );

      expect(http.requests.single.url, url);
      expect(books.single.name, '发现书一');
    });

    test('分类地址 {{baseUrl}} 缺基址或无分界改变主机时拒绝且不发请求', () async {
      expect(
        () => const ExploreCategory(
          title: '分类',
          url: '{{baseUrl}}list/{{page}}.html',
        ).pageUrl(1, bookSourceUrl: ''),
        throwsA(isA<DynamicUrlTemplateException>()),
      );

      final http = FakeSourceHttpClient(<String, Object>{});
      final parser = SourceParser(
        ruleEngine: _exploreEngine(),
        httpClient: http,
      );
      final error = await captureParserException(
        () => parser.exploreBooks(
          _exploreBookSource(testSourceUrl),
          const ExploreCategory(
            title: '分类',
            url: '{{baseUrl}}list/{{page}}.html',
          ),
          page: 2,
        ),
      );
      expect(error.kind, ParserErrorKind.invalidFormat);
      expect(error.phase, 'explore');
      expect(error.field, 'exploreUrl.url');
      expect(error.message, isNot(contains('example.test')));
      expect(http.requests, isEmpty);
    });

    test('非法与猜测型分类表达式抛 invalidFormat 且不发请求', () async {
      const cases = <String>[
        '{{getUrl()}}',
        '@js:getUrl()',
        'javascript:getUrl()',
        '{{source.getBookSourceUrl()}}list/{{keyword}}',
        '{{source.getVariable("x")}}list/{{page}}.html',
        '{{page + 1}}list',
      ];
      for (final template in cases) {
        final http = FakeSourceHttpClient(<String, Object>{});
        final parser = SourceParser(
          ruleEngine: _exploreEngine(),
          httpClient: http,
        );
        final error = await captureParserException(
          () => parser.exploreBooks(
            _exploreBookSource(_sourceWithSlash),
            ExploreCategory(title: '分类', url: template),
          ),
        );
        expect(error.kind, ParserErrorKind.invalidFormat, reason: template);
        expect(error.phase, 'explore', reason: template);
        expect(error.field, 'exploreUrl.url', reason: template);
        expect(error.message, isNot(contains('{{')), reason: template);
        expect(http.requests, isEmpty, reason: template);
      }
    });
  });

  group('ExploreCategory.pageUrl 兼容', () {
    test('旧 pageUrl(page) 仅展开 {{page}}，来源地址占位符原样保留', () {
      const category = ExploreCategory(
        title: '分类',
        url: '{{source.getBookSourceUrl()}}list/{{page}}.html',
      );
      expect(category.pageUrl(2), '{{source.getBookSourceUrl()}}list/2.html');
    });

    test('传入 bookSourceUrl 时展开来源地址占位符', () {
      const category = ExploreCategory(
        title: '分类',
        url: '{{source.getBookSourceUrl()}}list/{{page}}.html',
      );
      expect(
        category.pageUrl(2, bookSourceUrl: _sourceWithSlash),
        'https://example.test/list/2.html',
      );
    });

    test('传入 bookSourceUrl 且表达式不支持时抛异常', () {
      const category = ExploreCategory(title: '分类', url: '{{getUrl()}}');
      expect(
        () => category.pageUrl(1, bookSourceUrl: _sourceWithSlash),
        throwsA(isA<DynamicUrlTemplateException>()),
      );
    });
  });

  group('assertNoUnsupportedUrlTemplates', () {
    test('残留的 key/page 占位符放行，其余（含 {{baseUrl}}）仍按未接入拒绝', () {
      expect(
        () => assertNoUnsupportedUrlTemplates(
          'https://example.test/s?q={{key}}&page={{page}}',
          phase: 'detail',
        ),
        returnsNormally,
      );
      for (final url in <String>[
        'https://example.test/{{baseUrl}}/book/1',
        'https://example.test/{{sourceKey}}/book/1',
        'https://example.test/{{Url()}}/book/1',
      ]) {
        expect(
          () => assertNoUnsupportedUrlTemplates(url, phase: 'detail'),
          throwsA(
            isA<ParserException>()
                .having((e) => e.kind, 'kind', ParserErrorKind.invalidFormat)
                .having((e) => e.message, 'message', contains('未接入'))
                .having(
                  (e) => e.message,
                  'message',
                  isNot(contains('example.test')),
                ),
          ),
          reason: url,
        );
      }
    });
  });
}
