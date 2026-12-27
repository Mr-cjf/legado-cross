import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/js_evaluator.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

/// 记录每次求值入参并按 [handler] 返回结果的 fake JS 求值器。
class _FakeJsEvaluator implements JsEvaluator {
  _FakeJsEvaluator(this.handler);

  final JsEvaluationResult Function(
    String script,
    Object? content,
    RuleContext context,
  )
  handler;

  final List<({String script, Object? content, RuleContext context})> calls =
      <({String script, Object? content, RuleContext context})>[];

  @override
  Future<JsEvaluationResult> evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
  }) async {
    calls.add((script: script, content: content, context: context));
    return handler(script, content, context);
  }
}

const String _searchUrlWithBodyJs =
    'https://example.test/search?q={{key}}&page={{page}},'
    '{"bodyJs":"result.replace(\'RAW\', \'NEW\')"}';

void main() {
  group('SourceParser bodyJs（URL 选项响应体二次处理）', () {
    test('search：脚本收到原响应文本并返回变换后内容供规则解析', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': 'RAW response body',
      });
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => JsEvaluationResult(
          values: <String>[content.toString().replaceAll('RAW', 'NEW')],
        ),
      );
      final engine = FakeRuleEngine(
        keyedRules(<String, Object>{
          '.result': 'item-1',
          'h3@text': '变换后书名',
          'h3@href': '/book/1',
        }),
      );
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        jsEvaluator: evaluator,
      );
      final source = searchSource(searchUrl: _searchUrlWithBodyJs);

      final books = await parser.search(source, 'abc');

      expect(books.single.name, '变换后书名');
      final call = evaluator.calls.single;
      expect(call.script, "result.replace('RAW', 'NEW')");
      expect(call.content, 'RAW response body');
      expect(call.context.baseUrl, 'https://example.test/search?q=abc&page=1');
      expect(call.context.sourceKey, testSourceUrl);
      // 交给 search 规则的 body 已是 bodyJs 返回值。
      expect(engine.requestsFor('.result').single.content, 'NEW response body');
      // 请求本身 body 未受影响。
      expect(http.requests.single.body, isNull);
      expect(
        http.requests.single.url,
        'https://example.test/search?q=abc&page=1',
      );
    });

    test('POST body 与 bodyJs 共存：请求体原样发送、响应变换后交搜索规则解析', () async {
      const searchUrl =
          'https://example.test/search?q={{key}}&page={{page}},'
          '{"method":"POST","body":"payload",'
          '"bodyJs":"result.replace(\'RAW\', \'NEW\')"}';
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': 'RAW response body',
      });
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => JsEvaluationResult(
          values: <String>[content.toString().replaceAll('RAW', 'NEW')],
        ),
      );
      final engine = FakeRuleEngine(
        keyedRules(<String, Object>{
          '.result': 'item-1',
          'h3@text': '变换后书名',
          'h3@href': '/book/1',
        }),
      );
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        jsEvaluator: evaluator,
      );
      final source = searchSource(searchUrl: searchUrl);

      final books = await parser.search(source, 'abc');

      expect(books.single.name, '变换后书名');
      // 请求侧：POST + 原始请求体 payload 原样发送，不受 bodyJs 影响。
      final request = http.requests.single;
      expect(request.url, 'https://example.test/search?q=abc&page=1');
      expect(request.method, 'POST');
      expect(request.body, 'payload');
      // 响应侧：bodyJs evaluator 收到原始 HTTP 响应，结果交给搜索规则解析。
      final call = evaluator.calls.single;
      expect(call.script, "result.replace('RAW', 'NEW')");
      expect(call.content, 'RAW response body');
      expect(call.context.baseUrl, 'https://example.test/search?q=abc&page=1');
      expect(call.context.sourceKey, testSourceUrl);
      expect(engine.requestsFor('.result').single.content, 'NEW response body');
    });

    test('JS error：抛出 ParserException 且不继续解析规则', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': 'RAW response body',
      });
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => const JsEvaluationResult(
          diagnostics: <JsDiagnostic>[
            JsDiagnostic(
              code: RuleDiagnosticCode.jsException,
              message: '[js] JS 执行失败: boom',
              capability: 'js',
            ),
          ],
        ),
      );
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        jsEvaluator: evaluator,
      );
      final source = searchSource(searchUrl: _searchUrlWithBodyJs);

      final error = await captureParserException(
        () => parser.search(source, 'abc'),
      );

      expect(error.field, 'bodyJs');
      expect(error.phase, 'search');
      expect(error.outcome, RuleOutcome.executionError);
      expect(error.kind, ParserErrorKind.ruleEvaluation);
      expect(error.rule, "result.replace('RAW', 'NEW')");
      expect(error.message, contains('boom'));
      expect(engine.requests, isEmpty);
    });

    test('脚本无结果：抛出明确 ParserException 且不继续解析', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': 'RAW response body',
      });
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => const JsEvaluationResult(),
      );
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        jsEvaluator: evaluator,
      );
      final source = searchSource(searchUrl: _searchUrlWithBodyJs);

      final error = await captureParserException(
        () => parser.search(source, 'abc'),
      );

      expect(error.field, 'bodyJs');
      expect(error.phase, 'search');
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(error.message, contains('未返回'));
      expect(engine.requests, isEmpty);
    });

    test('脚本返回空字符串：空串作为响应体交给后续规则，downstream 无命中返回空结果', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': 'RAW response body',
      });
      final evaluator = _FakeJsEvaluator(
        (script, content, context) =>
            const JsEvaluationResult(values: <String>['']),
      );
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        jsEvaluator: evaluator,
      );
      final source = searchSource(searchUrl: _searchUrlWithBodyJs);

      final error = await captureParserException(
        () => parser.search(source, 'abc'),
      );

      // 空串已作为响应体传给后续规则，报错来自 bookList 规则自然无命中，
      // 而非 bodyJs 自身报 emptyResult。
      expect(error.field, 'ruleSearch.bookList');
      expect(error.kind, ParserErrorKind.emptyResult);
      expect(engine.requestsFor('.result').single.content, '');
    });

    test('脚本返回空字符串：downstream 规则仍按空串响应体解析', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': 'RAW response body',
      });
      final evaluator = _FakeJsEvaluator(
        (script, content, context) =>
            const JsEvaluationResult(values: <String>['']),
      );
      final engine = FakeRuleEngine(
        keyedRules(<String, Object>{
          '.result': 'item-1',
          'h3@text': '空响应体书名',
          'h3@href': '/book/1',
        }),
      );
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        jsEvaluator: evaluator,
      );
      final source = searchSource(searchUrl: _searchUrlWithBodyJs);

      final books = await parser.search(source, 'abc');

      expect(books.single.name, '空响应体书名');
      expect(evaluator.calls.single.content, 'RAW response body');
      expect(engine.requestsFor('.result').single.content, '');
    });

    test('未注入 JsEvaluator：报能力缺失且不继续解析', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': 'RAW response body',
      });
      final engine = FakeRuleEngine(keyedRules(<String, Object>{}));
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final source = searchSource(searchUrl: _searchUrlWithBodyJs);

      final error = await captureParserException(
        () => parser.search(source, 'abc'),
      );

      expect(error.field, 'bodyJs');
      expect(error.outcome, RuleOutcome.capabilityUnsupported);
      expect(engine.requests, isEmpty);
    });

    test('bodyJs 为空或纯空白：按未配置处理，不报 invalidFormat、不调用 evaluator，原响应继续走规则', () async {
      for (final value in <String>['', '   ']) {
        final http = FakeSourceHttpClient(<String, Object>{
          'https://example.test/search?q=abc&page=1': 'RAW response body',
        });
        final evaluator = _FakeJsEvaluator(
          (script, content, context) => throw StateError('不应调用 bodyJs'),
        );
        final engine = FakeRuleEngine(
          keyedRules(<String, Object>{
            '.result': 'item-1',
            'h3@text': '原始响应书名',
            'h3@href': '/book/1',
          }),
        );
        final parser = SourceParser(
          ruleEngine: engine,
          httpClient: http,
          jsEvaluator: evaluator,
        );
        final source = searchSource(
          searchUrl:
              'https://example.test/search?q={{key}}&page={{page}},'
              '{"bodyJs":"$value"}',
        );

        final books = await parser.search(source, 'abc');

        expect(books.single.name, '原始响应书名', reason: 'bodyJs="$value"');
        expect(evaluator.calls, isEmpty, reason: 'bodyJs="$value" 不应调用求值器');
        expect(
          engine.requestsFor('.result').single.content,
          'RAW response body',
          reason: 'bodyJs="$value" 时原响应继续交给规则',
        );
      }
    });

    test('bodyJs 为空且未注入 JsEvaluator：不报能力缺失，正常走规则', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': 'RAW response body',
      });
      final engine = FakeRuleEngine(
        keyedRules(<String, Object>{
          '.result': 'item-1',
          'h3@text': '原始响应书名',
          'h3@href': '/book/1',
        }),
      );
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final source = searchSource(
        searchUrl:
            'https://example.test/search?q={{key}}&page={{page}},'
            '{"bodyJs":""}',
      );

      final books = await parser.search(source, 'abc');

      expect(books.single.name, '原始响应书名');
      expect(engine.requestsFor('.result').single.content, 'RAW response body');
    });

    test('HTTP 成功响应 body 为空或纯空白且配置了 bodyJs：仍执行脚本，result 收到原始空/空白文本', () async {
      for (final raw in <String>['', '   ']) {
        final http = FakeSourceHttpClient(<String, Object>{
          'https://example.test/search?q=abc&page=1': raw,
        });
        final evaluator = _FakeJsEvaluator(
          (script, content, context) => JsEvaluationResult(
            values: <String>['<div class="result">$content</div>'],
          ),
        );
        final engine = FakeRuleEngine(
          keyedRules(<String, Object>{
            '.result': 'item-1',
            'h3@text': '空响应书名',
            'h3@href': '/book/1',
          }),
        );
        final parser = SourceParser(
          ruleEngine: engine,
          httpClient: http,
          jsEvaluator: evaluator,
        );
        final source = searchSource(searchUrl: _searchUrlWithBodyJs);

        final books = await parser.search(source, 'abc');

        expect(books.single.name, '空响应书名', reason: 'raw="${raw.replaceAll(' ', '_')}"');
        expect(evaluator.calls.single.content, raw);
        expect(
          engine.requestsFor('.result').single.content,
          '<div class="result">$raw</div>',
        );
      }
    });

    test('content：分页每页各自以原响应执行 bodyJs 后再解析', () async {
      const chapterUrl =
          'https://example.test/chapter/1,{"bodyJs":"result.replace(\'RAW\', \'NEW\')"}';
      const page2Url =
          'https://example.test/chapter/2,{"bodyJs":"result.replace(\'RAW\', \'NEW\')"}';
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/chapter/1': 'RAW page1',
        'https://example.test/chapter/2': 'RAW page2',
      });
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => JsEvaluationResult(
          values: <String>[content.toString().replaceAll('RAW', 'NEW')],
        ),
      );
      final engine = FakeRuleEngine((request) {
        if (request.content == 'NEW page1') {
          if (request.rule == 'h1@text') return one('第一章');
          if (request.rule == '#content@html') return many(<String>['第一页']);
          if (request.rule == 'a.next@href') return one(page2Url);
        }
        if (request.content == 'NEW page2') {
          if (request.rule == '#content@html') return many(<String>['第二页']);
        }
        return const RuleResponse();
      });
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        jsEvaluator: evaluator,
      );

      final result = await parser.content(contentSource(), chapterUrl);

      expect(evaluator.calls.map((c) => c.content).toList(), <String>[
        'RAW page1',
        'RAW page2',
      ]);
      expect(result.content, '第一页\n第二页');
      expect(result.title, '第一章');
    });

    test('toc：目录页响应同样经 bodyJs 变换后解析', () async {
      const tocUrl =
          'https://example.test/toc,{"bodyJs":"result.replace(\'RAW\', \'NEW\')"}';
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/toc': 'RAW toc',
      });
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => JsEvaluationResult(
          values: <String>[content.toString().replaceAll('RAW', 'NEW')],
        ),
      );
      final engine = FakeRuleEngine((request) {
        if (request.rule == 'a@text') return one('第一章');
        if (request.rule == 'a@href') return one('/c/1');
        if (request.content == 'NEW toc' && request.rule == 'li.chapter') {
          return many(<String>[
            '<li class="chapter"><a href="/c/1">第一章</a></li>',
          ]);
        }
        return const RuleResponse();
      });
      final parser = SourceParser(
        ruleEngine: engine,
        httpClient: http,
        jsEvaluator: evaluator,
      );

      final result = await parser.toc(tocSource(), tocUrl);

      expect(evaluator.calls.single.content, 'RAW toc');
      expect(result.chapters.single.title, '第一章');
      expect(result.chapters.single.url, 'https://example.test/c/1');
    });
  });
}
