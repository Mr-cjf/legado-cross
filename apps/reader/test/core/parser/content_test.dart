import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/models/rules.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _chapterUrl = 'https://example.test/chapter/1';
const String _chapterHtml = '<html><body><h1>第一章</h1><div id="content">正文</div></body></html>';

void main() {
  group('SourceParser.content', () {
    test('正文解析：多段合并、subContent 追加、replaceRegex 替换', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: _chapterHtml,
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == 'h1@text') return one('第一章 标题');
        if (request.rule == '#content@html') {
          return many(<String>['第一段广告内容', '第二段']);
        }
        if (request.rule == '.sub@html') return one('附言');
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final result = await parser.content(contentSource(), _chapterUrl);

      expect(result.title, '第一章 标题');
      expect(result.content, '第一段内容\n第二段\n附言');
      expect(result.pages, <String>[_chapterUrl]);

      final contentRequest = engine.requestsFor('#content@html').single;
      expect(contentRequest.mode, RuleResultMode.all);
      expect(contentRequest.content, _chapterHtml);
      expect(contentRequest.context.baseUrl, _chapterUrl);
      expect(contentRequest.context.sourceKey, testSourceUrl);
      final subRequest = engine.requestsFor('.sub@html').single;
      expect(subRequest.mode, RuleResultMode.all);
    });

    test('nextContentUrl 分页：拼接多页正文、阻止循环、title 只取首页', () async {
      const page2Url = 'https://example.test/chapter/2';
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: 'page1',
        page2Url: 'page2',
      });
      final engine = FakeRuleEngine((request) {
        if (request.content == 'page1') {
          if (request.rule == 'h1@text') return one('第一章');
          if (request.rule == '#content@html') return many(<String>['第一页']);
          if (request.rule == 'a.next@href') return one('/chapter/2');
        }
        if (request.content == 'page2') {
          if (request.rule == '#content@html') return many(<String>['第二页']);
          if (request.rule == 'a.next@href') return one(_chapterUrl);
        }
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final result = await parser.content(contentSource(), _chapterUrl);

      expect(http.requests.map((r) => r.url).toList(), <String>[
        _chapterUrl,
        page2Url,
      ]);
      expect(result.pages, <String>[_chapterUrl, page2Url]);
      expect(result.title, '第一章');
      expect(result.content, '第一页\n第二页');
      expect(engine.requestsFor('h1@text'), hasLength(1));
    });

    test('content 为空时回退 contentBatch，并按 maxBatchSize 截断', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: _chapterHtml,
      });
      final engine = FakeRuleEngine((request) {
        if (request.rule == '.batch@html') {
          return many(<String>['b1', 'b2', 'b3', 'b4', 'b5']);
        }
        return const RuleResponse();
      });
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
      );

      final result = await parser.content(
        contentSource(
          ruleContent: <String, dynamic>{
            'content': '#content@html',
            'contentBatch': '.batch@html',
            'maxBatchSize': 3,
          },
        ),
        _chapterUrl,
      );

      expect(result.content, 'b1\nb2\nb3');
      expect(result.pages, <String>[_chapterUrl]);
      final batchRequest = engine.requestsFor('.batch@html').single;
      expect(batchRequest.mode, RuleResultMode.all);
    });

    test('contentBatch 未配置 maxBatchSize 时按上限 50 截断', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: _chapterHtml,
      });
      final values = List<String>.generate(55, (i) => 'b${i + 1}');
      final engine = FakeRuleEngine((request) {
        if (request.rule == '.batch@html') return many(values);
        return const RuleResponse();
      });
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final result = await parser.content(
        contentSource(
          ruleContent: <String, dynamic>{
            'content': '#content@html',
            'contentBatch': '.batch@html',
          },
        ),
        _chapterUrl,
      );

      final lines = result.content.split('\n');
      expect(lines, hasLength(ContentRule.maxBatchSizeLimit));
      expect(lines.first, 'b1');
      expect(lines.last, 'b50');
    });

    test('effectiveMaxBatchSize 收敛到 [1, 50]', () {
      expect(SourceParser.effectiveMaxBatchSize(const ContentRule()), 50);
      expect(
        SourceParser.effectiveMaxBatchSize(const ContentRule(maxBatchSize: 100)),
        50,
      );
      expect(
        SourceParser.effectiveMaxBatchSize(const ContentRule(maxBatchSize: 3)),
        3,
      );
      expect(
        SourceParser.effectiveMaxBatchSize(const ContentRule(maxBatchSize: 0)),
        1,
      );
      expect(
        SourceParser.effectiveMaxBatchSize(const ContentRule(maxBatchSize: -2)),
        1,
      );
    });

    test('正文规则无结果且无 contentBatch 抛 emptyResult', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: _chapterHtml,
      });
      final engine = FakeRuleEngine((_) => const RuleResponse());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.content(
          contentSource(
            ruleContent: <String, dynamic>{'content': '#content@html'},
          ),
          _chapterUrl,
        ),
      );
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.phase, 'content');
      expect(error.field, 'ruleContent.content');
      expect(error.rule, '#content@html');
      expect(error.url, _chapterUrl);
    });

    test('缺少 ruleContent.content 抛 ruleMissing 且不发请求', () async {
      final http = FakeSourceHttpClient(<String, Object>{});
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.content(
          contentSource(ruleContent: <String, dynamic>{'title': 'h1@text'}),
          _chapterUrl,
        ),
      );
      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.phase, 'content');
      expect(error.field, 'ruleContent.content');
      expect(http.requests, isEmpty);
    });

    test('缺少 chapterUrl 抛 ruleMissing 且不发请求', () async {
      final http = FakeSourceHttpClient(<String, Object>{});
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.content(contentSource(), '  '),
      );
      expect(error.kind, ParserErrorKind.ruleMissing);
      expect(error.phase, 'content');
      expect(error.field, 'chapterUrl');
      expect(http.requests, isEmpty);
    });

    test('HTTP 失败抛 http 错误（phase=content）', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _chapterUrl: const SourceResponse(
          url: _chapterUrl,
          statusCode: 500,
          body: 'server error',
        ),
      });
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      final error = await captureParserException(
        () => parser.content(contentSource(), _chapterUrl),
      );
      expect(error.kind, ParserErrorKind.http);
      expect(error.phase, 'content');
      expect(error.statusCode, 500);
      expect(error.url, _chapterUrl);
    });

    group('replaceRegex 形式', () {
      Future<String> runWith(String replaceRegex, String rawContent) async {
        final http = FakeSourceHttpClient(<String, Object>{
          _chapterUrl: _chapterHtml,
        });
        final engine = FakeRuleEngine((request) {
          if (request.rule == '#content@html') return one(rawContent);
          return const RuleResponse();
        });
        final parser = SourceParser(ruleEngine: engine, httpClient: http);
        final result = await parser.content(
          contentSource(
            ruleContent: <String, dynamic>{
              'content': '#content@html',
              'replaceRegex': replaceRegex,
            },
          ),
          _chapterUrl,
        );
        return result.content;
      }

      test('/pattern/d 形式删除匹配', () async {
        expect(await runWith('/广告/d', '含广告文本'), '含文本');
      });

      test('##pattern##replacement 形式替换', () async {
        expect(await runWith('##foo##bar', 'foo1 foo'), 'bar1 bar');
      });

      test('##pattern## 形式删除匹配', () async {
        expect(await runWith('##广告##', '含广告文本'), '含文本');
      });

      test('/pattern/i 忽略大小写', () async {
        expect(await runWith('/abc/i', 'xABCy'), 'xy');
      });

      test('非法正则抛 invalidFormat（含规则原文）', () async {
        final http = FakeSourceHttpClient(<String, Object>{
          _chapterUrl: _chapterHtml,
        });
        final engine = FakeRuleEngine((request) {
          if (request.rule == '#content@html') return one('正文');
          return const RuleResponse();
        });
        final parser = SourceParser(ruleEngine: engine, httpClient: http);

        final error = await captureParserException(
          () => parser.content(
            contentSource(
              ruleContent: <String, dynamic>{
                'content': '#content@html',
                'replaceRegex': '##[##',
              },
            ),
            _chapterUrl,
          ),
        );
        expect(error.kind, ParserErrorKind.invalidFormat);
        expect(error.phase, 'content');
        expect(error.field, 'ruleContent.replaceRegex');
        expect(error.rule, '##[##');
      });
    });

    group('正文 HTML → 分段纯文本', () {
      test('@html 取到的 div/p 标签正文转成段落文本，replaceRegex 仍生效', () async {
        final http = FakeSourceHttpClient(<String, Object>{
          _chapterUrl: _chapterHtml,
        });
        final engine = FakeRuleEngine((request) {
          if (request.rule == 'id.art-content@html') {
            return one(
              '<div id="art-content" class="content">'
              '<div class="transcode-is-sb">'
              '<p>第一段广告内容</p><p>第二段&amp;内容</p>'
              '</div></div>',
            );
          }
          if (request.rule == '.sub@html') return one('<p>附言</p>');
          return const RuleResponse();
        });
        final parser = SourceParser(ruleEngine: engine, httpClient: http);

        final result = await parser.content(
          contentSource(
            ruleContent: <String, dynamic>{
              'content': 'id.art-content@html',
              'subContent': '.sub@html',
              'replaceRegex': '##广告##',
            },
          ),
          _chapterUrl,
        );

        expect(result.content, '第一段内容\n第二段&内容\n附言');
        expect(result.content, isNot(contains('<')));
        expect(result.content, isNot(contains('<div')));
        expect(result.content, isNot(contains('<p')));
        expect(result.blocks, isEmpty);
      });

      test('纯文本正文含比较符不被当作 HTML 删除', () async {
        final http = FakeSourceHttpClient(<String, Object>{
          _chapterUrl: _chapterHtml,
        });
        final engine = FakeRuleEngine((request) {
          if (request.rule == '#content@html') {
            return one('若 a<b 且 c>d 成立，则结论保持原样');
          }
          return const RuleResponse();
        });
        final parser = SourceParser(ruleEngine: engine, httpClient: http);

        final result = await parser.content(
          contentSource(
            ruleContent: <String, dynamic>{'content': '#content@html'},
          ),
          _chapterUrl,
        );

        expect(result.content, '若 a<b 且 c>d 成立，则结论保持原样');
      });
    });

    group('正文里的字面 Unicode 转义', () {
      Future<String> runWith(String rawContent, {String? replaceRegex}) async {
        final http = FakeSourceHttpClient(<String, Object>{
          _chapterUrl: _chapterHtml,
        });
        final engine = FakeRuleEngine((request) {
          if (request.rule == '#content@html') return one(rawContent);
          return const RuleResponse();
        });
        final parser = SourceParser(ruleEngine: engine, httpClient: http);
        final result = await parser.content(
          contentSource(
            ruleContent: <String, dynamic>{
              'content': '#content@html',
              'replaceRegex': ?replaceRegex,
            },
          ),
          _chapterUrl,
        );
        return result.content;
      }

      test('纯文本正文含 \\uXXXX 时解码为正常字符，其它转义保留', () async {
        final content = await runWith(
          r'\u7b2c\u4e00\u6bb5\u3002\n\u7b2c\u4e8c\u6bb5\u3002',
        );
        expect(content, '第一段。\\n第二段。');
        expect(content, isNot(contains(r'\u')));
      });

      test('\\u003cbr\\u003e 解码后按 HTML 标签清洗为分段', () async {
        final content = await runWith(
          r'\u7b2c\u4e00\u6bb5\u3002\u003cbr /\u003e\u7b2c\u4e8c\u6bb5\u3002',
        );
        expect(content, '第一段。\n第二段。');
        expect(content, isNot(contains('<br')));
        expect(content, isNot(contains(r'\u')));
      });

      test('代理对与 \\u{...} 码点写法在正文中解码', () async {
        final content = await runWith(r'表情\uD83D\uDE00与\u{1F601}。');
        expect(content, '表情😀与😁。');
      });

      test('replaceRegex 在解码后的正文上执行', () async {
        final content = await runWith(
          r'\u7b2c\u4e00\u6bb5\u5e7f\u544a\u3002\u6b63\u6587',
          replaceRegex: '##广告##',
        );
        expect(content, '第一段。正文');
      });
    });
  });
}
