/// JS 宿主桥（`cache.*` / `java.*` 同步桥 / `source` 快照）在
/// [JsInterpreterEvaluator] 默认全局与服务装配中的接入测试。
///
/// 覆盖：
/// - 默认 evaluator 注入 `java.base64Encode` / `java.base64Decode` /
///   `java.encodeURI`，且 `java.log` 仍在；
/// - 默认注入 `cache.*`，按 `RuleContext.sourceKey` 分区，同一 evaluator
///   实例内多次求值共享；
/// - 默认注入 `source` 只读快照，`getKey()` / `variable` / `header` 取自
///   [RuleContext] 的 `sourceUrl` / `sourceVariable` / `sourceHeaders`，
///   页面 `baseUrl` 与内部 `sourceKey` 各自独立；
/// - `createDefaultAppServices` 默认装配让规则引擎与 `SourceParser` 共享同一
///   evaluator 与同一份 `cache.*`，同时保留 Cookie 桥；
/// - 未实现边界（`java.ajax`）仍以诊断返回，不静默成功。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/engine/in_memory_js_host_cache.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/services/services.dart';

import '../parser/parser_test_support.dart';

void main() {
  group('JsInterpreterEvaluator 默认全局注入', () {
    test('java 同步桥与 java.log 同时可用', () async {
      const evaluator = JsInterpreterEvaluator();
      final result = await evaluator.evaluate(
        'java.log("hi");'
        'java.base64Encode("书") + "|" + java.encodeURI("a b+")',
        context: const RuleContext(baseUrl: 'https://example.test/'),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.logs, <String>['hi']);
      expect(result.values, <String>['5Lmm|a%20b+']);
    });

    test('java 桥的参数形态拒绝会产出诊断而非静默成功', () async {
      const evaluator = JsInterpreterEvaluator();
      final result = await evaluator.evaluate(
        'java.base64Encode("a", "UTF-8")',
        context: const RuleContext(baseUrl: 'https://example.test/'),
      );
      expect(result.values, isEmpty);
      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.capabilityUnsupported),
      );
    });

    test('未实现的 java.ajax 仍返回诊断（不实现异步网络）', () async {
      const evaluator = JsInterpreterEvaluator();
      final result = await evaluator.evaluate(
        'java.ajax("https://example.test/api")',
        context: const RuleContext(baseUrl: 'https://example.test/'),
      );
      expect(result.values, isEmpty);
      expect(result.diagnostics, isNotEmpty);
    });

    test('cache 默认注入并按 sourceKey 分区，同一实例多次求值共享', () async {
      final cache = InMemoryJsHostCache();
      final evaluator = JsInterpreterEvaluator(jsHostCache: cache);

      final write = await evaluator.evaluate(
        'cache.putMemory("token", "v1"); cache.getFromMemory("token")',
        context: const RuleContext(baseUrl: 'https://a.test/', sourceKey: 'src-a'),
      );
      expect(write.diagnostics, isEmpty);
      expect(write.values, <String>['v1']);

      final read = await evaluator.evaluate(
        'cache.getFromMemory("token")',
        context: const RuleContext(baseUrl: 'https://a.test/x', sourceKey: 'src-a'),
      );
      expect(read.values, <String>['v1']);

      final other = await evaluator.evaluate(
        'cache.getFromMemory("token") === null ? "miss" : "hit"',
        context: const RuleContext(baseUrl: 'https://b.test/', sourceKey: 'src-b'),
      );
      expect(other.values, <String>['miss']);

      final remove = await evaluator.evaluate(
        'cache.deleteMemory("token");'
        'cache.getFromMemory("token") === null ? "gone" : "still"',
        context: const RuleContext(baseUrl: 'https://a.test/', sourceKey: 'src-a'),
      );
      expect(remove.values, <String>['gone']);
    });

    test('cache 超限拒绝会进入诊断（脱敏，无键名）', () async {
      final cache = InMemoryJsHostCache(maxValueLength: 2);
      final evaluator = JsInterpreterEvaluator(jsHostCache: cache);
      final result = await evaluator.evaluate(
        'cache.putMemory("k", "long-value")',
        context: const RuleContext(baseUrl: 'https://a.test/', sourceKey: 'src-a'),
      );
      expect(result.values, isEmpty);
      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.resourceLimit),
      );
      expect(
        result.diagnostics.every((d) => !d.message.contains('long-value')),
        isTrue,
      );
    });

    test('source 快照取自 RuleContext 的 sourceUrl / sourceVariable / sourceHeaders', () async {
      const evaluator = JsInterpreterEvaluator();
      final result = await evaluator.evaluate(
        'source.getKey() + "|" + source.bookSourceUrl + "|"'
        ' + source.getVariable() + "|" + source.baseUrl + "|"'
        ' + source.sourceKey + "|" + source.header',
        context: const RuleContext(
          baseUrl: 'https://page.test/chapter-1',
          sourceKey: 'internal-key-1',
          sourceUrl: 'https://real-source.test/source.json',
          sourceVariable: '{"k":1}',
          sourceHeaders: <String, String>{
            'User-Agent': 'UA',
            'Cookie': 'sid=leak',
            'Authorization': 'Bearer leak',
          },
        ),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>[
        'https://real-source.test/source.json'
            '|https://real-source.test/source.json'
            '|{"k":1}'
            '|https://page.test/chapter-1'
            '|internal-key-1'
            '|{"User-Agent":"UA"}',
      ]);
    });

    test('RuleContext 缺书源快照时 source 回退到 sourceKey，variable 为 null', () async {
      const evaluator = JsInterpreterEvaluator();
      final result = await evaluator.evaluate(
        'source.getKey() + "|"'
        ' + (source.getVariable() === null ? "null" : "set") + "|"'
        ' + source.header',
        context: const RuleContext(
          baseUrl: 'https://page.test/',
          sourceKey: 'https://fallback.test/',
        ),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>[
        'https://fallback.test/|null|{}',
      ]);
    });

    test('source 桥保持只读：无写入成员', () async {
      const evaluator = JsInterpreterEvaluator();
      final result = await evaluator.evaluate(
        'typeof source.setVariable + "/" + typeof source.putVariable',
        context: const RuleContext(
          baseUrl: 'https://page.test/',
          sourceKey: 'https://real.test/',
        ),
      );
      expect(result.values, <String>['undefined/undefined']);
    });

    test('cookie 桥与新增全局共存（保持 Cookie 能力）', () async {
      final store = InMemoryCookieStore()
        ..saveFromResponse('https://example.test/', <String>['sid=abc; Path=/']);
      final evaluator = JsInterpreterEvaluator(cookieStore: store);
      final result = await evaluator.evaluate(
        'cookie.getCookie("https://example.test/") + "|" + java.encodeURI("x y")',
        context: const RuleContext(baseUrl: 'https://example.test/'),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['sid=abc|x%20y']);
    });
  });

  group('createDefaultAppServices 共享 evaluator 与 cache', () {
    test('同一服务实例内规则 JS 与 parser bodyJs 共享 cache 分区', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1':
            '<div class="result"><h3><a href="/book/1">示例书籍</a></h3></div>',
      });
      final services = createDefaultAppServices(innerHttpClient: http);
      addTearDown(services.close);

      // parser 的 bodyJs 写入 cache（sourceKey = 书源 bookSourceUrl）。
      final bodyJs = 'cache.putMemory("tok", "t1"); result';
      final source = searchSource(
        searchUrl:
            'https://example.test/search?q={{key}}&page={{page}},'
            '{"bodyJs":${jsonEncode(bodyJs)}}',
        ruleSearch: <String, dynamic>{
          'bookList': '.result',
          'name': 'h3 a@text',
          'bookUrl': 'h3 a@href',
        },
      );
      final books = await services.parser.search(source, 'abc');
      expect(books.single.name, '示例书籍');

      // 同一 services 的规则引擎读取同一分区，说明共享同一 evaluator/cache。
      final read = await services.ruleEngine.evaluate(
        RuleRequest(
          rule: '@js:cache.getFromMemory("tok")',
          content: '',
          context: const RuleContext(
            baseUrl: 'https://example.test/search?q=abc&page=1',
            sourceKey: 'https://example.test',
          ),
        ),
      );
      expect(read.values, <String>['t1']);
    });

    test('默认装配下 source 快照来自真实书源字段（header 只含公开项）', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.test/search?q=abc&page=1':
            '<div class="result"><h3><a href="/book/1">示例书籍</a></h3></div>',
      });
      final services = createDefaultAppServices(innerHttpClient: http);
      addTearDown(services.close);

      final bodyJs =
          '"<div class=\\"result\\"><h3><a href=\\"/book/1\\">"'
          ' + source.getKey() + "|" + source.getVariable() + "|" + source.header'
          ' + "</a></h3></div>"';
      final source = BookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': 'https://example.test',
        'bookSourceName': '测试源',
        'variable': '{"sg":"xs"}',
        'header': '{"User-Agent":"UA","Cookie":"sid=leak"}',
        'searchUrl': 'https://example.test/search?q={{key}}&page={{page}},'
            '{"bodyJs":${jsonEncode(bodyJs)}}',
        'ruleSearch': <String, dynamic>{
          'bookList': '.result',
          'name': 'h3 a@text',
          'bookUrl': 'h3 a@href',
        },
      });

      final books = await services.parser.search(source, 'abc');

      // bodyJs 把 `source` 快照写进响应体，规则再从响应体中取回，因此这条
      // 断言同时覆盖：快照来自真实书源字段、`header` 只含公开项（Cookie 被滤除）。
      expect(
        books.single.name,
        'https://example.test|{"sg":"xs"}|{"User-Agent":"UA"}',
      );
      // 请求头仍按既有行为合并公开项。
      expect(
        http.requests.single.headers['User-Agent'],
        'UA',
      );
    });
  });
}
