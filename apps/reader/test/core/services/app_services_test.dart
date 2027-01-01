import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/contracts/source_web_view.dart';
import 'package:legado_cross/core/engine/isolate_js_evaluator.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/verify_search_keywords.dart';
import 'package:legado_cross/core/services/services.dart';
import 'package:legado_cross/core/services/source_diagnostic_store.dart';

import '../parser/parser_test_support.dart';

BookSource _source() => BookSource.fromJson(<String, dynamic>{
  'bookSourceUrl': testSourceUrl,
  'bookSourceName': '集成源',
  'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
  'ruleSearch': <String, dynamic>{
    'bookList': '.result',
    'name': 'h3@text',
    'bookUrl': 'h3@href',
  },
});

/// 浏览器人机验证 fake 宿主（仅实现验证契约）。
class _FakeBrowserAwaitHost implements SourceBrowserAwaitHost {
  @override
  bool get supportsBrowserAwait => true;

  @override
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  ) async {
    return const SourceBrowserAwaitResult();
  }

  @override
  void cancelBrowserAwait() {}
}

/// 只实现渲染契约的 fake WebView（不实现 [SourceBrowserAwaitHost]）。
class _FakeWebView implements SourceWebView {
  bool closed = false;

  @override
  bool get isSupported => true;

  @override
  Future<SourceWebViewResult> render(SourceWebViewRequest request) {
    throw UnimplementedError();
  }

  @override
  void close() {
    closed = true;
  }
}

/// 同时实现渲染与验证契约的 fake WebView（模拟 AndroidSourceWebView）。
class _FakeWebViewAndAwaitHost implements SourceWebView, SourceBrowserAwaitHost {
  @override
  bool get isSupported => true;

  @override
  bool get supportsBrowserAwait => true;

  @override
  Future<SourceWebViewResult> render(SourceWebViewRequest request) {
    throw UnimplementedError();
  }

  @override
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  ) async {
    return const SourceBrowserAwaitResult();
  }

  @override
  void cancelBrowserAwait() {}

  @override
  void close() {}
}

void main() {
  test('createDefaultAppServices 组装全部默认服务', () async {
    final services = createDefaultAppServices();
    addTearDown(services.close);

    expect(services.repository, isNotNull);
    expect(services.validator, isNotNull);
    expect(services.ruleEngine, isNotNull);
    expect(services.cookieStore, isNotNull);
    expect(services.httpLogStore, isNotNull);
    expect(services.httpClient, isA<LoggingSourceHttpClient>());
    expect(services.parser, isNotNull);
    expect(services.debugger, isNotNull);
    expect(services.checker, isNotNull);
    expect(await services.repository.getAll(), isEmpty);
  });

  test('createDefaultAppServices 默认提供 SourceDiagnosticStore', () {
    final services = createDefaultAppServices();
    addTearDown(services.close);

    expect(services.diagnosticStore, isA<SourceDiagnosticStore>());
  });

  test('withHostServices 透传同一个 diagnosticStore', () {
    final seeded = createDefaultAppServices();
    final host = seeded.withHostServices();
    addTearDown(host.close);

    expect(host.diagnosticStore, same(seeded.diagnosticStore));
  });

  test('默认校验关键词为空串，装配后的 SourceChecker 从词表取词', () {
    const config = AppServicesConfig();
    expect(config.checkerSearchKeyword, '');

    final services = createDefaultAppServices();
    addTearDown(services.close);

    expect(kVerifySearchKeywords, contains(services.checker.searchKeyword));
  });

  test('可传入配置、初始书源与注入的 HTTP 客户端 / 规则引擎', () async {
    final http = FakeSourceHttpClient(<String, Object>{
      'https://example.test/search?q=abc&page=1': '<html>search</html>',
    });
    final engine = FakeRuleEngine(
      keyedRules(<String, Object>{
        '.result': <String>['item-1'],
        'h3@text': '集成书籍',
        'h3@href': '/book/1',
      }),
    );
    final services = createDefaultAppServices(
      config: const AppServicesConfig(
        httpLogCapacity: 5,
        httpLogRecording: true,
        checkerSearchKeyword: 'abc',
      ),
      initialSources: <BookSource>[_source()],
      innerHttpClient: http,
      ruleEngine: engine,
    );
    addTearDown(services.close);

    expect(services.httpLogStore.maxEntries, 5);
    expect(services.httpLogStore.recording, isTrue);
    final source = await services.repository.getByUrl(testSourceUrl);
    expect(source, isNotNull);

    final books = await services.parser.search(source!, 'abc');
    expect(books.single.name, '集成书籍');
    expect(services.httpLogStore.length, 1);

    final debug = await services.debugger.run(
      bookSourceUrl: testSourceUrl,
      key: 'abc',
    );
    expect(debug.state, SourceDebugger.stateDone);
    expect(debug.text, contains('集成书籍'));

    final report = await services.checker.check(<String>[testSourceUrl]);
    expect(report.passed.single.bookSourceUrl, testSourceUrl);

    expect(services.httpLogStore.length, 3);
    expect(
      services.httpLogStore.list().first.url,
      'https://example.test/search?q=abc&page=1',
    );
  });

  test('httpLogRecording=false 时装饰器不记录日志', () async {
    final http = FakeSourceHttpClient(<String, Object>{});
    final services = createDefaultAppServices(
      config: const AppServicesConfig(httpLogRecording: false),
      innerHttpClient: http,
    );
    addTearDown(services.close);

    await services.httpClient.send(
      const SourceRequest(url: 'https://example.test/x'),
    );
    expect(services.httpLogStore.length, 0);
  });

  test('默认装配使用进程内 JS 求值器（inProcess）', () async {
    final services = createDefaultAppServices();
    addTearDown(services.close);

    expect(services.parser.jsEvaluator, isA<JsInterpreterEvaluator>());
  });

  test('withHostServices 复制装配并继承自建求值器的关闭句柄与规则变量', () async {
    final seeded = createDefaultAppServices(
      config: const AppServicesConfig(
        jsEvaluationMode: JsEvaluationMode.worker,
      ),
    );
    final host = seeded.withHostServices();
    addTearDown(host.close);

    // 规则变量与自建 JS 求值器必须随复制保留。
    expect(host.ruleVariables, isNotNull);
    expect(host.ruleVariables, same(seeded.ruleVariables));
    expect(host.parser, same(seeded.parser));

    final evaluator = host.parser.jsEvaluator!;
    final before = await evaluator.evaluate(
      '1+1',
      context: const RuleContext(),
    );
    expect(before.diagnostics, isEmpty);
    expect(before.values, <String>['2']);

    // 副本的 close 会关闭自建求值器（原装配登记的关闭句柄随复制继承）。
    host.close();
    final after = await evaluator.evaluate(
      '1+1',
      context: const RuleContext(),
    );
    expect(
      after.diagnostics.map((d) => d.code),
      contains(RuleDiagnosticCode.cancelled),
    );
    expect(after.values, isEmpty);
  });

  test('jsEvaluationMode=worker 时装配 IsolateJsEvaluator', () async {
    final services = createDefaultAppServices(
      config: const AppServicesConfig(
        jsEvaluationMode: JsEvaluationMode.worker,
      ),
    );
    addTearDown(services.close);

    final evaluator = services.parser.jsEvaluator;
    expect(evaluator, isA<IsolateJsEvaluator>());
    final result = await evaluator!.evaluate(
      '1+1',
      context: const RuleContext(),
    );
    expect(result.diagnostics, isEmpty);
    expect(result.values, <String>['2']);
  });

  test('显式 browserAwaitHost 优先，cookieStore 与显式宿主的透传给 parser', () {
    final explicit = _FakeBrowserAwaitHost();
    final webView = _FakeWebViewAndAwaitHost();
    final services = createDefaultAppServices(
      webView: webView,
      browserAwaitHost: explicit,
    );
    addTearDown(services.close);

    expect(services.parser.browserAwaitHost, same(explicit));
    expect(services.parser.cookieStore, same(services.cookieStore));
  });

  test('未显式注入 browserAwaitHost 时从 webView 兜底复用并透传 cookieStore', () {
    final webView = _FakeWebViewAndAwaitHost();
    final services = createDefaultAppServices(webView: webView);
    addTearDown(services.close);

    expect(services.parser.browserAwaitHost, same(webView));
    expect(services.parser.cookieStore, same(services.cookieStore));
  });

  test('webView 不实现 SourceBrowserAwaitHost 时 parser.browserAwaitHost 为 null', () {
    final services = createDefaultAppServices(webView: _FakeWebView());
    addTearDown(services.close);

    expect(services.parser.browserAwaitHost, isNull);
    expect(services.parser.cookieStore, same(services.cookieStore));
  });

  test('显式 browserAwaitHost 同时下发给默认 JS 求值器（inProcess 与 worker）', () {
    final explicit = _FakeBrowserAwaitHost();
    final inProcess = createDefaultAppServices(browserAwaitHost: explicit);
    addTearDown(inProcess.close);
    final inProcessEvaluator = inProcess.parser.jsEvaluator;
    expect(inProcessEvaluator, isA<JsInterpreterEvaluator>());
    expect(
      (inProcessEvaluator! as JsInterpreterEvaluator).browserAwaitHost,
      same(explicit),
    );

    final worker = createDefaultAppServices(
      browserAwaitHost: explicit,
      config: const AppServicesConfig(
        jsEvaluationMode: JsEvaluationMode.worker,
      ),
    );
    addTearDown(worker.close);
    final workerEvaluator = worker.parser.jsEvaluator;
    expect(workerEvaluator, isA<IsolateJsEvaluator>());
    expect(
      (workerEvaluator! as IsolateJsEvaluator).browserAwaitHost,
      same(explicit),
    );
  });

  test('未显式注入 browserAwaitHost 时 webView 兜底也下发给默认 JS 求值器', () {
    final webView = _FakeWebViewAndAwaitHost();
    final services = createDefaultAppServices(webView: webView);
    addTearDown(services.close);

    final evaluator = services.parser.jsEvaluator;
    expect(evaluator, isA<JsInterpreterEvaluator>());
    expect(
      (evaluator! as JsInterpreterEvaluator).browserAwaitHost,
      same(webView),
    );
  });
}
