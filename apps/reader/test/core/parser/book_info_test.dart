import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/js_reading_context.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _bookUrl = 'https://example.test/book/1';
const String _bookHtml = '<html><body><div class="info">detail</div></body></html>';

RuleHandler _infoHandler() {
  return (request) {
    if (request.rule == '.info') {
      return request.content == _bookHtml
          ? one('info-container')
          : const RuleResponse();
    }
    // 后续规则必须作用在 init 的结果上。
    if (request.content != 'info-container') return const RuleResponse();
    switch (request.rule) {
      case 'h1@text':
        return one('示例书籍');
      case '.author@text':
        return one('作者甲');
      case '#intro@text':
        return one('这是简介');
      case '.kind@text':
        return one('玄幻');
      case '.latest@text':
        return one('最新章节');
      case '.time@text':
        return one('2026-12-01');
      case 'img@src':
        return one('/cover/1.jpg');
      case 'a.toc@href':
        return one('/toc/1');
      case '.count@text':
        return one('12万字');
      case '.rename@text':
        return one('1');
      case '.download@href':
        return many(<String>['/dl/1.txt', 'https://cdn.example.test/2.txt']);
      default:
        return const RuleResponse();
    }
  };
}

void main() {
  group('SourceParser.bookInfo', () {
    test('正常详情：init 规则生效，全部字段解析并解析相对 URL', () async {
      final http = FakeSourceHttpClient(<String, Object>{_bookUrl: _bookHtml});
      final engine = FakeRuleEngine(_infoHandler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final info = await parser.bookInfo(bookInfoSource(), _bookUrl);

      expect(info.name, '示例书籍');
      expect(info.author, '作者甲');
      expect(info.intro, '这是简介');
      expect(info.kind, '玄幻');
      expect(info.lastChapter, '最新章节');
      expect(info.updateTime, '2026-12-01');
      expect(info.coverUrl, 'https://example.test/cover/1.jpg');
      expect(info.tocUrl, 'https://example.test/toc/1');
      expect(info.wordCount, '12万字');
      expect(info.canReName, isTrue);
      expect(info.downloadUrls, <String>[
        'https://example.test/dl/1.txt',
        'https://cdn.example.test/2.txt',
      ]);
      expect(info.bookUrl, _bookUrl);

      final initRequest = engine.requestsFor('.info').single;
      expect(initRequest.content, _bookHtml);
      expect(initRequest.mode, RuleResultMode.first);
      final nameRequest = engine.requestsFor('h1@text').single;
      expect(nameRequest.content, 'info-container');
      expect(nameRequest.context.baseUrl, _bookUrl);
      expect(nameRequest.context.sourceKey, testSourceUrl);
      // 旧调用方未传 book / fallbackName：详情阶段不注入伪造的 book 快照。
      expect(nameRequest.context.book, isNull);
      final downloadRequest = engine.requestsFor('.download@href').single;
      expect(downloadRequest.mode, RuleResultMode.all);
    });

    test('ruleBookInfo 求值注入调用方 book 快照（{{book.name}} / {{book.coverUrl}}）', () async {
      final http = FakeSourceHttpClient(<String, Object>{_bookUrl: _bookHtml});
      final engine = FakeRuleEngine((request) {
        final book = request.context.book;
        if (request.rule == '{{book.name}}') {
          return one(book?['name'] as String? ?? '');
        }
        if (request.rule == '{{book.coverUrl}}') {
          return one(book?['coverUrl'] as String? ?? '');
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final bridge = buildJsBookBridge(
        book: const BookInfo(
          name: '缓存书名',
          author: '作者乙',
          bookUrl: _bookUrl,
          tocUrl: 'https://example.test/toc/cached',
          coverUrl: 'https://img.example.test/cover/1.jpg',
        ),
      );
      // 书籍快照补齐 coverUrl 投影。
      expect(bridge['coverUrl'], 'https://img.example.test/cover/1.jpg');

      final info = await parser.bookInfo(
        bookInfoSource(
          ruleBookInfo: <String, dynamic>{
            'name': '{{book.name}}',
            'coverUrl': '{{book.coverUrl}}',
          },
        ),
        _bookUrl,
        book: bridge,
      );

      expect(info.name, '缓存书名');
      expect(info.coverUrl, 'https://img.example.test/cover/1.jpg');
      final nameRequest = engine.requestsFor('{{book.name}}').single;
      expect(nameRequest.context.book?['name'], '缓存书名');
      expect(
        nameRequest.context.book?['coverUrl'],
        'https://img.example.test/cover/1.jpg',
      );
    });

    test('未传 book 且 fallbackName 非空时退化为 {name: fallbackName}', () async {
      final http = FakeSourceHttpClient(<String, Object>{_bookUrl: _bookHtml});
      final engine = FakeRuleEngine((request) {
        if (request.rule == '{{book.name}}') {
          return one(request.context.book?['name'] as String? ?? '未注入 book');
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final info = await parser.bookInfo(
        bookInfoSource(
          ruleBookInfo: <String, dynamic>{
            'name': '{{book.name}}',
            'tocUrl': 'a.toc@href',
          },
        ),
        _bookUrl,
        fallbackName: '  回退书名  ',
      );

      expect(info.name, '回退书名');
      expect(
        engine.requestsFor('{{book.name}}').single.context.book,
        <String, dynamic>{'name': '回退书名'},
      );
    });

    test('未配置 tocUrl 时回退为详情页 URL，canReName 0 为 false', () async {
      final http = FakeSourceHttpClient(<String, Object>{_bookUrl: _bookHtml});
      final engine = FakeRuleEngine((request) {
        if (request.rule == 'h1@text') return one('仅名称');
        if (request.rule == '.rename@text') return one('0');
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final info = await parser.bookInfo(
        bookInfoSource(
          ruleBookInfo: <String, dynamic>{
            'name': 'h1@text',
            'canReName': '.rename@text',
          },
        ),
        _bookUrl,
      );

      expect(info.name, '仅名称');
      expect(info.author, '');
      expect(info.tocUrl, _bookUrl);
      expect(info.canReName, isFalse);
      expect(info.downloadUrls, isEmpty);
    });

    test('缺少 bookUrl 抛 ruleMissing 且不发请求', () async {
      final http = FakeSourceHttpClient(<String, Object>{});
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.bookInfo(bookInfoSource(), '  '),
      );
      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.phase, 'bookInfo');
      expect(error.field, 'bookUrl');
      expect(http.requests, isEmpty);
    });

    test('缺少 ruleBookInfo.name 抛 ruleMissing 且不发请求', () async {
      final http = FakeSourceHttpClient(<String, Object>{});
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.bookInfo(
          bookInfoSource(ruleBookInfo: <String, dynamic>{'author': '.a@text'}),
          _bookUrl,
        ),
      );
      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.phase, 'bookInfo');
      expect(error.field, 'ruleBookInfo.name');
      expect(http.requests, isEmpty);
    });

    test('init 规则无结果抛 emptyResult（含规则信息）', () async {
      final http = FakeSourceHttpClient(<String, Object>{_bookUrl: _bookHtml});
      final engine = FakeRuleEngine((_) => const RuleResponse());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.bookInfo(bookInfoSource(), _bookUrl),
      );
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.phase, 'bookInfo');
      expect(error.field, 'ruleBookInfo.init');
      expect(error.rule, '.info');
      expect(error.url, _bookUrl);
    });

    test('name 规则无结果抛 emptyResult', () async {
      final http = FakeSourceHttpClient(<String, Object>{_bookUrl: _bookHtml});
      final engine = FakeRuleEngine((request) {
        if (request.rule == '.info') return one('info-container');
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.bookInfo(bookInfoSource(), _bookUrl),
      );
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.phase, 'bookInfo');
      expect(error.field, 'ruleBookInfo.name');
      expect(error.rule, 'h1@text');
      expect(error.url, _bookUrl);
    });

    test('status 规则解析连载状态；未配置 status 时为空串', () async {
      final http = FakeSourceHttpClient(<String, Object>{_bookUrl: _bookHtml});
      final engine = FakeRuleEngine((request) {
        if (request.rule == 'h1@text') return one('状态书');
        if (request.rule == '.status@text') return one('连载中');
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final info = await parser.bookInfo(
        bookInfoSource(
          ruleBookInfo: <String, dynamic>{
            'name': 'h1@text',
            'author': '.author@text',
            'status': '.status@text',
          },
        ),
        _bookUrl,
      );
      expect(info.status, '连载中');
      expect(info.author, '');
      expect(engine.requestsFor('.status@text'), hasLength(1));

      final noStatus = await parser.bookInfo(
        bookInfoSource(
          ruleBookInfo: <String, dynamic>{'name': 'h1@text'},
        ),
        _bookUrl,
      );
      expect(noStatus.status, '');
    });

    test('HTTP 失败抛 http 错误（phase=bookInfo）', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _bookUrl: const SourceResponse(
          url: _bookUrl,
          statusCode: 503,
          body: 'unavailable',
        ),
      });
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.bookInfo(bookInfoSource(), _bookUrl),
      );
      expect(error.kind, ParserErrorKind.http);
      expect(error.phase, 'bookInfo');
      expect(error.statusCode, 503);
      expect(error.url, _bookUrl);
    });
  });
}
