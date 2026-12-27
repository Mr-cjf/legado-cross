/// `cookie` 全局最小桥（`cookie.getCookie` / `setCookie` / `removeCookie`）测试。
///
/// 覆盖：
/// - 复用 [CookieStore]（getCookieHeader / saveFromResponse / clear）；
/// - JS 侧读写删的往返与 `baseUrl` 回退；
/// - 未注入 CookieStore 时不静默成功；
/// - `createDefaultAppServices` 默认装配的 JS 求值器与 HTTP 共用同一 CookieStore，
///   且 `SourceParser` 的 header `@js` / URL 选项 `bodyJs` 两条已有 JS 路径都能读到。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/services/services.dart';

import '../parser/parser_test_support.dart';

/// 记录调用的 fake CookieStore，用于确认桥接原样复用接口方法。
class _RecordingCookieStore implements CookieStore {
  _RecordingCookieStore([this.header]);

  String? header;
  final List<String> savedHeaders = <String>[];
  final List<String> saveUrls = <String>[];
  final List<String> clearedUrls = <String>[];

  @override
  String? getCookieHeader(String url) => header;

  @override
  void saveFromResponse(String url, List<String> setCookieHeaders) {
    saveUrls.add(url);
    savedHeaders.addAll(setCookieHeaders);
  }

  @override
  void clear(String url) {
    clearedUrls.add(url);
    header = null;
  }
}

void main() {
  const baseUrl = 'https://example.test/search?q=abc&page=1';

  group('cookie 全局桥（JsInterpreterEvaluator）', () {
    test('getCookie 返回 CookieStore 现有请求头', () async {
      final store = InMemoryCookieStore()
        ..saveFromResponse('https://example.test/', <String>[
          'sid=abc; Path=/',
          'lang=zh; Path=/',
        ]);
      final evaluator = JsInterpreterEvaluator(cookieStore: store);

      final result = await evaluator.evaluate(
        'cookie.getCookie("https://example.test/search?q=abc")',
        context: const RuleContext(baseUrl: baseUrl),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['sid=abc; lang=zh']);
    });

    test('getCookie 无 Cookie 时返回空字符串（当前实现策略）', () async {
      final evaluator = JsInterpreterEvaluator(
        cookieStore: InMemoryCookieStore(),
      );

      final empty = await evaluator.evaluate(
        'cookie.getCookie("https://example.test/none")',
        context: const RuleContext(baseUrl: baseUrl),
      );
      expect(empty.diagnostics, isEmpty);
      expect(empty.values, isEmpty);

      final typed = await evaluator.evaluate(
        'cookie.getCookie("https://example.test/none") === "" ? "empty" : "other"',
        context: const RuleContext(baseUrl: baseUrl),
      );
      expect(typed.values, <String>['empty']);
    });

    test('setCookie 写入后可被后续 getCookie 与 HTTP 侧读取', () async {
      final store = InMemoryCookieStore();
      final evaluator = JsInterpreterEvaluator(cookieStore: store);

      final write = await evaluator.evaluate(
        'cookie.setCookie("https://example.test/", "token=t1; Path=/")',
        context: const RuleContext(baseUrl: baseUrl),
      );
      expect(write.diagnostics, isEmpty);

      // 与 HTTP 客户端使用的是同一个 CookieStore 接口。
      expect(store.getCookieHeader('https://example.test/any'), 'token=t1');
      final read = await evaluator.evaluate(
        'cookie.getCookie("https://example.test/any")',
        context: const RuleContext(baseUrl: baseUrl),
      );
      expect(read.values, <String>['token=t1']);
    });

    test('setCookie 当前策略：value 按单条 Set-Cookie 行交给 saveFromResponse', () async {
      final store = _RecordingCookieStore('old=1');
      final evaluator = JsInterpreterEvaluator(cookieStore: store);

      await evaluator.evaluate(
        'cookie.setCookie("https://example.test/app", "a=1; Path=/app")',
        context: const RuleContext(baseUrl: baseUrl),
      );

      expect(store.saveUrls, <String>['https://example.test/app']);
      expect(store.savedHeaders, <String>['a=1; Path=/app']);
    });

    test('setCookie 复用 Set-Cookie 属性解析（Path 生效）', () async {
      final store = InMemoryCookieStore();
      final evaluator = JsInterpreterEvaluator(cookieStore: store);

      await evaluator.evaluate(
        'cookie.setCookie("https://example.test/app/x", "a=1; Path=/app")',
        context: const RuleContext(baseUrl: baseUrl),
      );

      expect(store.getCookieHeader('https://example.test/app/y'), 'a=1');
      expect(store.getCookieHeader('https://example.test/other'), isNull);
    });

    test('removeCookie 清除该 URL 的 Cookie', () async {
      final store = InMemoryCookieStore()
        ..saveFromResponse('https://example.test/', <String>[
          'sid=abc; Path=/',
        ]);
      final evaluator = JsInterpreterEvaluator(cookieStore: store);

      final result = await evaluator.evaluate(
        'cookie.removeCookie("https://example.test/");'
        'cookie.getCookie("https://example.test/")',
        context: const RuleContext(baseUrl: baseUrl),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, isEmpty);
      expect(store.getCookieHeader('https://example.test/'), isNull);
    });

    test('removeCookie 调用 CookieStore.clear', () async {
      final store = _RecordingCookieStore('sid=abc');
      final evaluator = JsInterpreterEvaluator(cookieStore: store);

      await evaluator.evaluate(
        'cookie.removeCookie("https://example.test/")',
        context: const RuleContext(baseUrl: baseUrl),
      );

      expect(store.clearedUrls, <String>['https://example.test/']);
    });

    test('url 省略时回退当前规则的 baseUrl', () async {
      final store = InMemoryCookieStore()
        ..saveFromResponse('https://example.test/', <String>[
          'sid=abc; Path=/',
        ]);
      final evaluator = JsInterpreterEvaluator(cookieStore: store);

      final read = await evaluator.evaluate(
        'cookie.getCookie()',
        context: const RuleContext(baseUrl: baseUrl),
      );
      expect(read.values, <String>['sid=abc']);

      await evaluator.evaluate(
        'cookie.setCookie("", "extra=2; Path=/")',
        context: const RuleContext(baseUrl: baseUrl),
      );
      expect(
        store.getCookieHeader('https://example.test/'),
        'sid=abc; extra=2',
      );
    });

    test('未注入 CookieStore 时不提供 cookie 全局对象（不静默成功）', () async {
      const evaluator = JsInterpreterEvaluator();

      final result = await evaluator.evaluate(
        'cookie.getCookie("https://example.test/")',
        context: const RuleContext(baseUrl: baseUrl),
      );

      expect(result.values, isEmpty);
      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.jsException),
      );
    });
  });

  group('cookie 桥的服务装配与 SourceParser JS 路径', () {
    test('createDefaultAppServices 默认 JS 求值器与 HTTP 共用同一 CookieStore', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1':
            '<div class="result"><h3><a href="/book/1">示例书籍</a></h3></div>',
      });
      final services = createDefaultAppServices(innerHttpClient: http);
      addTearDown(services.close);
      services.cookieStore.saveFromResponse('https://example.test/', <String>[
        'sid=abc; Path=/',
      ]);

      final source = BookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': 'https://example.test',
        'bookSourceName': '测试源',
        'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
        'header': '@js:({"X-Cookie": cookie.getCookie(baseUrl)})',
        'ruleSearch': <String, dynamic>{
          'bookList': '.result',
          'name': 'h3 a@text',
          'bookUrl': 'h3 a@href',
        },
      });

      final books = await services.parser.search(source, 'abc');

      expect(books.single.name, '示例书籍');
      expect(http.requests.single.headers['X-Cookie'], 'sid=abc');
    });

    test('URL 选项 bodyJs 路径同样能访问 cookie 桥', () async {
      const bodyJs =
          'cookie.setCookie(baseUrl, "bjs=1; Path=/");'
          '"<div class=\\"result\\"><h3><a href=\\"/book/1\\">"'
          ' + cookie.getCookie(baseUrl) + "</a></h3></div>"';
      final searchUrl =
          'https://example.test/search?q={{key}}&page={{page}},'
          '{"bodyJs":${jsonEncode(bodyJs)}}';
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1': '<html>raw</html>',
      });
      final services = createDefaultAppServices(innerHttpClient: http);
      addTearDown(services.close);

      final source = searchSource(
        searchUrl: searchUrl,
        ruleSearch: <String, dynamic>{
          'bookList': '.result',
          'name': 'h3 a@text',
          'bookUrl': 'h3 a@href',
        },
      );

      final books = await services.parser.search(source, 'abc');

      expect(books.single.name, 'bjs=1');
      expect(
        services.cookieStore.getCookieHeader('https://example.test/'),
        'bjs=1',
      );
    });
  });
}
