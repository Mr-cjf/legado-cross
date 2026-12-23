import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _tocUrl = 'https://example.test/toc/1';
const String _tocHtml = '<html><body><ul class="chapters">list</ul></body></html>';

RuleHandler _singlePageHandler() {
  final items = <String, Map<String, String>>{
    'ch-1': <String, String>{
      'a@text': '第一章',
      'a@href': '/chapter/1',
      '.time@text': '2026-12-01',
    },
    'ch-2': <String, String>{
      'a@text': '第二章',
      'a@href': '/chapter/2',
      '.vip@text': '1',
      '.pay@text': '0',
    },
    'ch-3': <String, String>{
      'a@text': '第三卷',
      'a@href': '/chapter/3',
      '.volume@text': '1',
    },
  };
  return (request) {
    if (request.rule == 'li.chapter' && request.content == _tocHtml) {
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
  group('SourceParser.toc', () {
    test('单页目录：解析章节列表与各标志位', () async {
      final http = FakeSourceHttpClient(<String, Object>{_tocUrl: _tocHtml});
      final engine = FakeRuleEngine(_singlePageHandler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final result = await parser.toc(tocSource(), _tocUrl);

      expect(result.pages, <String>[_tocUrl]);
      expect(result.chapters, hasLength(3));

      final first = result.chapters[0];
      expect(first.index, 0);
      expect(first.title, '第一章');
      expect(first.url, 'https://example.test/chapter/1');
      expect(first.isVolume, isFalse);
      expect(first.isVip, isFalse);
      expect(first.isPay, isFalse);
      expect(first.updateTime, '2026-12-01');

      final second = result.chapters[1];
      expect(second.index, 1);
      expect(second.title, '第二章');
      expect(second.isVip, isTrue);
      expect(second.isPay, isFalse);
      expect(second.updateTime, '');

      final third = result.chapters[2];
      expect(third.index, 2);
      expect(third.title, '第三卷');
      expect(third.isVolume, isTrue);
      expect(third.url, 'https://example.test/chapter/3');

      final listRequest = engine.requestsFor('li.chapter').single;
      expect(listRequest.mode, RuleResultMode.all);
      expect(listRequest.content, _tocHtml);
      expect(listRequest.context.baseUrl, _tocUrl);
      expect(listRequest.context.sourceKey, testSourceUrl);

      final nameRequest = engine.requestsFor('a@text').first;
      expect(nameRequest.content, 'ch-1');
      expect(nameRequest.mode, RuleResultMode.first);
      final nextRequest = engine.requestsFor('a.next@href').single;
      expect(nextRequest.mode, RuleResultMode.all);
    });

    test('nextTocUrl 分页：拼接多页章节并阻止循环抓取', () async {
      const page2Url = 'https://example.test/toc/2.html';
      final http = FakeSourceHttpClient(<String, Object>{
        _tocUrl: 'page1',
        page2Url: 'page2',
      });
      final engine = FakeRuleEngine((request) {
        if (request.content == 'page1') {
          if (request.rule == 'li.chapter') return many(<String>['p1-c1']);
          if (request.rule == 'a.next@href') return one('/toc/2.html');
        }
        if (request.content == 'page2') {
          if (request.rule == 'li.chapter') return many(<String>['p2-c1']);
          // 指回已抓取的第一页，应停止。
          if (request.rule == 'a.next@href') return one(_tocUrl);
        }
        if (request.content == 'p1-c1') {
          if (request.rule == 'a@text') return one('第一页章');
          if (request.rule == 'a@href') return one('/c/1');
        }
        if (request.content == 'p2-c1') {
          if (request.rule == 'a@text') return one('第二页章');
          if (request.rule == 'a@href') return one('/c/2');
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final result = await parser.toc(tocSource(), _tocUrl);

      expect(http.requests.map((r) => r.url).toList(), <String>[
        _tocUrl,
        page2Url,
      ]);
      expect(result.pages, <String>[_tocUrl, page2Url]);
      expect(result.chapters, hasLength(2));
      expect(result.chapters[0].title, '第一页章');
      expect(result.chapters[0].url, 'https://example.test/c/1');
      expect(result.chapters[1].index, 1);
      expect(result.chapters[1].title, '第二页章');
      expect(result.chapters[1].url, 'https://example.test/c/2');
    });

    test('maxPages 限制分页抓取页数', () async {
      const page2Url = 'https://example.test/toc/2.html';
      const page3Url = 'https://example.test/toc/3.html';
      final http = FakeSourceHttpClient(<String, Object>{
        _tocUrl: 'page1',
        page2Url: 'page2',
        page3Url: 'page3',
      });
      final engine = FakeRuleEngine((request) {
        if (request.content == 'page1') {
          if (request.rule == 'li.chapter') return many(<String>['c1']);
          if (request.rule == 'a.next@href') return one(page2Url);
        }
        if (request.content == 'page2') {
          if (request.rule == 'li.chapter') return many(<String>['c2']);
          if (request.rule == 'a.next@href') return one(page3Url);
        }
        if (request.content == 'page3') {
          if (request.rule == 'li.chapter') return many(<String>['c3']);
        }
        if (request.content == 'c1') {
          if (request.rule == 'a@text') return one('章一');
          if (request.rule == 'a@href') return one('/c/1');
        }
        if (request.content == 'c2') {
          if (request.rule == 'a@text') return one('章二');
          if (request.rule == 'a@href') return one('/c/2');
        }
        if (request.content == 'c3') {
          if (request.rule == 'a@text') return one('章三');
          if (request.rule == 'a@href') return one('/c/3');
        }
        return const RuleResponse();
      });
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        maxPages: 2,
      );

      final result = await parser.toc(tocSource(), _tocUrl);

      expect(http.requests.map((r) => r.url).toList(), <String>[
        _tocUrl,
        page2Url,
      ]);
      expect(result.pages, hasLength(2));
      expect(result.chapters.map((c) => c.title).toList(), <String>['章一', '章二']);
    });

    test('未配置 chapterList 时整页作为章节容器', () async {
      final http = FakeSourceHttpClient(<String, Object>{_tocUrl: 'single-page'});
      final engine = FakeRuleEngine((request) {
        if (request.content == 'single-page') {
          if (request.rule == 'a@text') return one('唯一章');
          if (request.rule == 'a@href') return one('/c/1');
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final result = await parser.toc(
        tocSource(
          ruleToc: <String, dynamic>{
            'chapterName': 'a@text',
            'chapterUrl': 'a@href',
          },
        ),
        _tocUrl,
      );

      expect(result.chapters, hasLength(1));
      expect(result.chapters.single.title, '唯一章');
      expect(result.chapters.single.url, 'https://example.test/c/1');
      expect(
        engine.requests.where((r) => r.rule == 'li.chapter'),
        isEmpty,
      );
    });

    test('chapterList 无结果抛 emptyResult（含规则信息）', () async {
      final http = FakeSourceHttpClient(<String, Object>{_tocUrl: _tocHtml});
      final engine = FakeRuleEngine((_) => const RuleResponse());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.toc(tocSource(), _tocUrl),
      );
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.phase, 'toc');
      expect(error.field, 'ruleToc.chapterList');
      expect(error.rule, 'li.chapter');
      expect(error.url, _tocUrl);
    });

    test('条目缺少 chapterName 抛 emptyResult（定位条目序号）', () async {
      final http = FakeSourceHttpClient(<String, Object>{_tocUrl: _tocHtml});
      final engine = FakeRuleEngine((request) {
        if (request.rule == 'li.chapter') return many(<String>['ch-1', 'ch-2']);
        if (request.content == 'ch-1') {
          if (request.rule == 'a@text') return one('第一章');
          if (request.rule == 'a@href') return one('/c/1');
        }
        if (request.content == 'ch-2') {
          if (request.rule == 'a@href') return one('/c/2');
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.toc(tocSource(), _tocUrl),
      );
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.phase, 'toc');
      expect(error.field, 'ruleToc.chapterName');
      expect(error.rule, 'a@text');
      expect(error.message, contains('第 2 个条目'));
    });

    test('缺少 chapterUrl 规则抛 ruleMissing', () async {
      final http = FakeSourceHttpClient(<String, Object>{_tocUrl: _tocHtml});
      final engine = FakeRuleEngine((request) {
        if (request.rule == 'li.chapter') return many(<String>['ch-1']);
        if (request.content == 'ch-1' && request.rule == 'a@text') {
          return one('第一章');
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.toc(
          tocSource(
            ruleToc: <String, dynamic>{
              'chapterList': 'li.chapter',
              'chapterName': 'a@text',
            },
          ),
          _tocUrl,
        ),
      );
      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.phase, 'toc');
      expect(error.field, 'ruleToc.chapterUrl');
    });

    test('目录分页第二页 HTTP 失败抛 http 错误（含失败页 URL）', () async {
      const page2Url = 'https://example.test/toc/2.html';
      final http = FakeSourceHttpClient(<String, Object>{
        _tocUrl: 'page1',
        page2Url: const SourceResponse(
          url: page2Url,
          statusCode: 500,
          body: 'server error',
        ),
      });
      final engine = FakeRuleEngine((request) {
        if (request.content == 'page1') {
          if (request.rule == 'li.chapter') return many(<String>['c1']);
          if (request.rule == 'a.next@href') return one(page2Url);
        }
        if (request.content == 'c1') {
          if (request.rule == 'a@text') return one('章一');
          if (request.rule == 'a@href') return one('/c/1');
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.toc(tocSource(), _tocUrl),
      );
      expect(error.kind, ParserErrorKind.http);
      expect(error.phase, 'toc');
      expect(error.statusCode, 500);
      expect(error.url, page2Url);
    });

    test('缺少 tocUrl 抛 ruleMissing 且不发请求', () async {
      final http = FakeSourceHttpClient(<String, Object>{});
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.toc(tocSource(), '  '),
      );
      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.phase, 'toc');
      expect(error.field, 'tocUrl');
      expect(http.requests, isEmpty);
    });
  });
}
