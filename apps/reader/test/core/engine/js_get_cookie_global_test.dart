/// 顶层全局函数 `getCookie(url[, key])` 测试（魔丸小说 jsLib 场景）。
///
/// 覆盖：
/// - 顶层脚本 `getCookie(baseUrl)` 返回 Cookie 请求头（与 `cookie.getCookie`
///   同语义），无 Cookie 返回空串；
/// - 缺省 / 空串 `url` 回退当前规则 `baseUrl`；
/// - 第二参数（Legado 的 tag/key 形态）被忽略，仍按 URL 语义读取；
/// - jsLib 里 `function Api(){ return this.getCookie(baseUrl); }`，规则脚本
///   调用 `Api()` 返回 Cookie 头（普通函数调用时 `this` = globalThis）；
/// - jsLib 预检允许函数体调用 getCookie，且库声明同名函数按保留名拒绝；
/// - 未注入 CookieStore 时不提供 `getCookie`（与 `cookie` 对象一致）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/engine/js_library_scope.dart';

const String _baseUrl = 'https://example.test/search?q=abc&page=1';

/// 魔丸小说 jsLib 的复现形态：普通函数里经 `this` 调顶层 `getCookie`。
const String _mowanLibrary = r'''
function Api() {
  return this.getCookie(baseUrl);
}
''';

InMemoryCookieStore _seededStore() => InMemoryCookieStore()
  ..saveFromResponse('https://example.test/', <String>[
    'sid=abc; Path=/',
    'lang=zh; Path=/',
  ]);

void main() {
  group('全局 getCookie（JsInterpreterEvaluator）', () {
    test('getCookie(baseUrl) 返回 Cookie 请求头', () async {
      final evaluator = JsInterpreterEvaluator(cookieStore: _seededStore());

      final result = await evaluator.evaluate(
        'getCookie(baseUrl)',
        context: const RuleContext(baseUrl: _baseUrl),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['sid=abc; lang=zh']);
    });

    test('url 缺省回退 baseUrl，无 Cookie 返回空串', () async {
      final evaluator = JsInterpreterEvaluator(cookieStore: _seededStore());

      final fallback = await evaluator.evaluate(
        'getCookie()',
        context: const RuleContext(baseUrl: _baseUrl),
      );
      expect(fallback.diagnostics, isEmpty);
      expect(fallback.values, <String>['sid=abc; lang=zh']);

      final emptyStore = JsInterpreterEvaluator(
        cookieStore: InMemoryCookieStore(),
      );
      final empty = await emptyStore.evaluate(
        'getCookie("https://example.test/none") === "" ? "empty" : "other"',
        context: const RuleContext(baseUrl: _baseUrl),
      );
      expect(empty.diagnostics, isEmpty);
      expect(empty.values, <String>['empty']);
    });

    test('第二参数（tag/key 形态）被忽略，仍按 URL 语义读取', () async {
      final evaluator = JsInterpreterEvaluator(cookieStore: _seededStore());

      final result = await evaluator.evaluate(
        'getCookie("https://example.test/", "tag")',
        context: const RuleContext(baseUrl: _baseUrl),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['sid=abc; lang=zh']);
    });

    test('jsLib 的 Api() 经 this.getCookie 返回 Cookie 头（魔丸场景）', () async {
      final evaluator = JsInterpreterEvaluator(cookieStore: _seededStore());

      final result = await evaluator.evaluate(
        'Api()',
        context: const RuleContext(baseUrl: _baseUrl, jsLib: _mowanLibrary),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['sid=abc; lang=zh']);
    });

    test('未注入 CookieStore 时不提供 getCookie（与 cookie 一致）', () async {
      const evaluator = JsInterpreterEvaluator();

      final result = await evaluator.evaluate(
        'getCookie("https://example.test/")',
        context: const RuleContext(baseUrl: _baseUrl),
      );

      expect(result.values, isEmpty);
      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.jsException),
      );
    });
  });

  group('jsLib 预检与全局 getCookie', () {
    test('jsLib 函数体调用 getCookie 通过预检', () {
      final wrapped = JsLibraryScope.wrap(_mowanLibrary);

      expect(wrapped.ok, isTrue, reason: wrapped.message);
      expect(wrapped.identifiers, <String>['Api']);
      expect(JsLibraryScope.hasReservedIdentifiers(wrapped), isFalse);
    });

    test('jsLib 声明同名 getCookie 按保留名拒绝', () {
      final wrapped = JsLibraryScope.wrap('function getCookie(e) { return e; }');

      expect(wrapped.ok, isTrue, reason: wrapped.message);
      expect(JsLibraryScope.hasReservedIdentifiers(wrapped), isTrue);
    });
  });
}
