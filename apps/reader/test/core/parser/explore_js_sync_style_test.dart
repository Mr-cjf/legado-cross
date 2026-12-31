/// 同步写法 exploreUrl 脚本回归：`java.connect(...).getBody()` 经自动 await
/// 注入后，真实求值器 + Fake 客户端/浏览器宿主经 `parseExploreUrlAsync`
/// 解析出分类（≥2）。
///
/// 仅使用占位公网 IP 与样例 HTML，不含真实书源名称或 URL。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/source_web_view.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _host = 'https://93.184.216.34';

const String _html =
    '<html><body>'
    '<div class="tab-title">最新</div>'
    '<div class="tab-group"><a href="/all/1">'
    '<span class="tab-tag">全部</span></a></div>'
    '<div class="tab-title">小说</div>'
    '<div class="tab-group"><a href="/xs/1">'
    '<span class="tab-tag">分类A</span></a></div>'
    '<div class="tab-group"><a href="/xs/2">'
    '<span class="tab-tag">分类B</span></a></div>'
    '<div class="tab-title">完</div>'
    '<div class="tab-group"><a href="/w/1">'
    '<span class="tab-tag">分类C</span></a></div>'
    '</body></html>';

/// 占位浏览器人机验证宿主：只记录调用，不联网。
class _FakeAwaitHost implements SourceWebView, SourceBrowserAwaitHost {
  int openCalls = 0;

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
    openCalls++;
    return const SourceBrowserAwaitResult(cookieHeader: 'token=abc');
  }

  @override
  void cancelBrowserAwait() {}

  @override
  void close() {}
}

/// 同步写法（无显式 await、非 async 函数）的 explore 脚本。
String _syncScript({bool withBrowserAwait = false}) =>
    'var baseUrl = "$_host";\n'
    'var html = java.connect(baseUrl + "/so").getBody();\n'
    '${withBrowserAwait ? "java.startBrowserAwait(baseUrl + '/verify', '人机验证');\n" : ''}'
    'if (!html) { html = ""; }\n'
    'var doc = org.jsoup.Jsoup.parse(html);\n'
    'var titles = doc.select(".tab-title");\n'
    'var results = [];\n'
    'var cur = titles.get(1).nextElementSibling();\n'
    'while (cur != null && !cur.hasClass("tab-title")) {\n'
    '  if (cur.hasClass("tab-group")) {\n'
    '    var links = cur.select("a");\n'
    '    for (var j = 0; j < links.size(); j++) {\n'
    '      var link = links.get(j);\n'
    '      var tag = link.selectFirst("span.tab-tag");\n'
    '      results.push({title: tag != null ? tag.text().trim() : "", '
    'url: link.attr("href") + "/{{page}}", style: {}});\n'
    '    }\n'
    '  }\n'
    '  cur = cur.nextElementSibling();\n'
    '}\n'
    'JSON.stringify(results);';

JsInterpreterEvaluator _evaluator(_FakeAwaitHost host) =>
    JsInterpreterEvaluator(
      cookieStore: InMemoryCookieStore(),
      httpClient: FakeSourceHttpClient(<String, Object>{'$_host/so': _html}),
      webView: host,
      enableToast: true,
      enableJsoup: true,
    );

BookSource _source(String script) => BookSource.fromJson(<String, dynamic>{
  'bookSourceUrl': _host,
  'bookSourceName': '占位测试源',
  'exploreUrl': '<js>$script</js>',
});

SourceParser _parser(JsInterpreterEvaluator evaluator) => SourceParser(
  ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
  httpClient: FakeSourceHttpClient(<String, Object>{'$_host/so': _html}),
  jsEvaluator: evaluator,
);

void main() {
  test('同步写法 java.connect(...).getBody() 的 explore 脚本解析出分类', () async {
    final host = _FakeAwaitHost();
    final parser = _parser(_evaluator(host));

    final categories = await parser.parseExploreUrlAsync(
      _source(_syncScript()),
    );

    expect(categories.length, greaterThanOrEqualTo(2));
    expect(categories.map((c) => c.title), <String>['分类A', '分类B']);
    expect(categories.first.url, '/xs/1/{{page}}');
  });

  test('同步写法 startBrowserAwait 在 explore 脚本中等待完成后继续', () async {
    final host = _FakeAwaitHost();
    final parser = _parser(_evaluator(host));

    final categories = await parser.parseExploreUrlAsync(
      _source(_syncScript(withBrowserAwait: true)),
    );

    expect(host.openCalls, 1);
    expect(categories.length, greaterThanOrEqualTo(2));
  });

  test('IIFE 包裹的同步写法脚本同样自动转换并解析出分类', () async {
    final host = _FakeAwaitHost();
    final parser = _parser(_evaluator(host));
    final body = _syncScript().replaceFirst(
      'JSON.stringify(results);',
      'return JSON.stringify(results);',
    );
    final script =
        '(function(){ try { $body } catch (e) { return "" + e; } })();';

    final categories = await parser.parseExploreUrlAsync(_source(script));

    expect(categories.length, greaterThanOrEqualTo(2));
    expect(categories.map((c) => c.title), <String>['分类A', '分类B']);
  });
}
