import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/js_evaluator.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';
import 'package:legado_cross/core/services/services.dart';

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

BookSource _source(String? exploreUrl) => BookSource.fromJson(<String, dynamic>{
  'bookSourceUrl': testSourceUrl,
  'bookSourceName': '发现异步源',
  'exploreUrl': ?exploreUrl,
});

SourceParser _parser(JsEvaluator? evaluator) => SourceParser(
  ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
  httpClient: FakeSourceHttpClient(<String, Object>{}),
  jsEvaluator: evaluator,
);

const String _jsonCategories =
    '[{"title":"玄幻","url":"/list/xuanhuan/{{page}}.html",'
    '"style":{"layout_flexGrow":1}},'
    '{"title":"分隔行"}]';

void main() {
  group('SourceParser.parseExploreUrlAsync', () {
    test('<js> 脚本返回 JSON 分类数组并解析 title/url/style', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => const JsEvaluationResult(
          values: <String>[_jsonCategories],
        ),
      );
      final parser = _parser(evaluator);

      final categories = await parser.parseExploreUrlAsync(
        _source('<js>buildCategories()</js>'),
      );

      expect(categories, hasLength(2));
      expect(categories[0].title, '玄幻');
      expect(categories[0].url, '/list/xuanhuan/{{page}}.html');
      expect(categories[0].style, <String, dynamic>{'layout_flexGrow': 1});
      expect(categories[0].pageUrl(3), '/list/xuanhuan/3.html');
      expect(categories[1].title, '分隔行');
      // 脚本被剥离 <js> 包装后再求值。
      expect(evaluator.calls.single.script, 'buildCategories()');
      expect(evaluator.calls.single.context.baseUrl, testSourceUrl);
      expect(evaluator.calls.single.context.sourceKey, testSourceUrl);
    });

    test('书源 loginUrl 透传到 RuleContext.sourceLoginUrl', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) =>
            const JsEvaluationResult(values: <String>[_jsonCategories]),
      );
      final parser = _parser(evaluator);
      final source = BookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': testSourceUrl,
        'bookSourceName': '发现登录源',
        'loginUrl': 'https://example.test/login',
        'exploreUrl': '<js>buildCategories()</js>',
      });

      await parser.parseExploreUrlAsync(source);

      expect(
        evaluator.calls.single.context.sourceLoginUrl,
        'https://example.test/login',
      );
    });

    test('书源未配置 loginUrl 时 RuleContext.sourceLoginUrl 为 null', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) =>
            const JsEvaluationResult(values: <String>[_jsonCategories]),
      );
      final parser = _parser(evaluator);

      await parser.parseExploreUrlAsync(_source('<js>buildCategories()</js>'));

      expect(evaluator.calls.single.context.sourceLoginUrl, isNull);
    });

    test('@js: 前缀剥离后求值并解析返回的分类', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) =>
            const JsEvaluationResult(values: <String>[_jsonCategories]),
      );
      final parser = _parser(evaluator);

      final categories = await parser.parseExploreUrlAsync(
        _source('@js:buildCategories()'),
      );

      expect(categories, hasLength(2));
      expect(categories.first.title, '玄幻');
      expect(evaluator.calls.single.script, 'buildCategories()');
    });

    test('真实求值器：<js> 脚本 JSON.stringify 返回分类数组', () async {
      final parser = _parser(const JsInterpreterEvaluator());

      final categories = await parser.parseExploreUrlAsync(
        _source(
          '<js>JSON.stringify([{"title":"都市","url":"/list/dushi/{{page}}.html"}])</js>',
        ),
      );

      expect(categories, hasLength(1));
      expect(categories.single.title, '都市');
      expect(categories.single.url, '/list/dushi/{{page}}.html');
    });

    test('JS 返回空时回退静态提取 G/B/W 条目', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) =>
            const JsEvaluationResult(values: <String>['   ']),
      );
      final parser = _parser(evaluator);

      final categories = await parser.parseExploreUrlAsync(
        _source('<js>G("分组"); B("玄幻","/list/xuanhuan/{{page}}.html");</js>'),
      );

      expect(categories, hasLength(2));
      expect(categories.first.isGroupHeader, isTrue);
      expect(categories[1].title, '玄幻');
      expect(categories[1].url, '/list/xuanhuan/{{page}}.html');
      expect(evaluator.calls, hasLength(1));
    });

    test('JS 抛错时回退静态提取 G/B/W 条目', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => const JsEvaluationResult(
          diagnostics: <JsDiagnostic>[
            JsDiagnostic(
              code: RuleDiagnosticCode.jsException,
              message: '[js] 脚本执行失败',
              capability: 'js',
            ),
          ],
        ),
      );
      final parser = _parser(evaluator);

      final categories = await parser.parseExploreUrlAsync(
        _source('<js>G("分组"); B("玄幻","/list/xuanhuan/{{page}}.html");</js>'),
      );

      expect(categories, hasLength(2));
      expect(categories[1].title, '玄幻');
      expect(evaluator.calls, hasLength(1));
    });

    test('JS 抛错且静态提取也失败时抛出原 JS 诊断错误', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => const JsEvaluationResult(
          diagnostics: <JsDiagnostic>[
            JsDiagnostic(
              code: RuleDiagnosticCode.jsException,
              message: '[js] 脚本执行失败',
              capability: 'js',
            ),
          ],
        ),
      );
      final parser = _parser(evaluator);

      await expectLater(
        parser.parseExploreUrlAsync(_source('<js>throw new Error("boom")</js>')),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.ruleEvaluation)
              .having((e) => e.field, 'field', 'exploreUrl')
              .having((e) => e.message, 'message', contains('脚本执行失败')),
        ),
      );
    });

    test('@js: 伴随宿主拒绝诊断但返回合法 JSON 时仍优先采用结果', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => const JsEvaluationResult(
          values: <String>[_jsonCategories],
          diagnostics: <JsDiagnostic>[
            JsDiagnostic(
              code: RuleDiagnosticCode.permissionDenied,
              message: '[js] java.put 被拒绝',
              capability: 'js',
              member: 'put',
            ),
          ],
        ),
      );
      final parser = _parser(evaluator);

      final categories = await parser.parseExploreUrlAsync(
        _source('@js:buildCategories()'),
      );

      // 宿主诊断只降级为日志，不否决脚本返回的合法分类数据。
      expect(categories, hasLength(2));
      expect(categories[0].title, '玄幻');
      expect(categories[1].title, '分隔行');
      expect(evaluator.calls.single.script, 'buildCategories()');
    });

    test('有诊断且返回值不是可用分类时仍抛出诊断错误', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => const JsEvaluationResult(
          values: <String>['err:E_HTTP'],
          diagnostics: <JsDiagnostic>[
            JsDiagnostic(
              code: RuleDiagnosticCode.http,
              message: '[http] 请求失败',
              capability: 'js',
            ),
          ],
        ),
      );
      final parser = _parser(evaluator);

      await expectLater(
        parser.parseExploreUrlAsync(_source('<js>java.connect("/x")</js>')),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.http)
              .having(
                (e) => e.diagnostic?.code,
                'code',
                RuleDiagnosticCode.http,
              ),
        ),
      );
    });

    test('未注入 JS 引擎时回退静态提取，仍无条目则报能力未接入', () async {
      final parser = _parser(null);

      final categories = await parser.parseExploreUrlAsync(
        _source('<js>G("分组"); B("玄幻","/list/xuanhuan/{{page}}.html");</js>'),
      );
      expect(categories, hasLength(2));

      await expectLater(
        parser.parseExploreUrlAsync(_source('<js>var a = 1;</js>')),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.ruleEvaluation)
              .having((e) => e.field, 'field', 'exploreUrl'),
        ),
      );
    });

    test('非动态 exploreUrl 仍走同步解析且不调用 JS 求值器', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) => throw StateError('不应求值'),
      );
      final parser = _parser(evaluator);

      final categories = await parser.parseExploreUrlAsync(
        _source(_jsonCategories),
      );

      expect(categories, hasLength(2));
      expect(categories.first.title, '玄幻');
      expect(evaluator.calls, isEmpty);
    });

    test('缺失 exploreUrl 抛 ruleMissing', () async {
      final parser = _parser(const JsInterpreterEvaluator());

      await expectLater(
        parser.parseExploreUrlAsync(_source(null)),
        throwsA(
          isA<ParserException>()
              .having((e) => e.kind, 'kind', ParserErrorKind.ruleMissing)
              .having((e) => e.field, 'field', 'exploreUrl'),
        ),
      );
    });

    test('javascript: 前缀同样剥离并求值', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) =>
            const JsEvaluationResult(values: <String>[_jsonCategories]),
      );
      final parser = _parser(evaluator);

      final categories = await parser.parseExploreUrlAsync(
        _source('javascript:buildCategories()'),
      );

      expect(categories, hasLength(2));
      expect(evaluator.calls.single.script, 'buildCategories()');
    });

    test('@js 返回空分类数组时报「脚本返回空分类列表」而非未配置', () async {
      final evaluator = _FakeJsEvaluator(
        (script, content, context) =>
            const JsEvaluationResult(values: <String>['[]']),
      );
      final parser = _parser(evaluator);

      await expectLater(
        parser.parseExploreUrlAsync(_source('@js:buildCategories()')),
        throwsA(
          isA<ParserException>()
              .having(
                (e) => e.diagnostic?.code,
                'code',
                RuleDiagnosticCode.noMatch,
              )
              .having((e) => e.field, 'field', 'exploreUrl')
              .having((e) => e.message, 'message', contains('返回空分类列表'))
              .having((e) => e.message, 'message', isNot(contains('未配置任何分类'))),
        ),
      );
    });

    test('默认装配的求值器已开启 enableJsoup 与 enableToast', () async {
      final services = createDefaultAppServices();
      addTearDown(services.close);

      final evaluator = services.parser.jsEvaluator;
      expect(evaluator, isA<JsInterpreterEvaluator>());
      final interpreter = evaluator! as JsInterpreterEvaluator;
      expect(interpreter.enableJsoup, isTrue);
      expect(interpreter.enableToast, isTrue);
    });
  });
}
