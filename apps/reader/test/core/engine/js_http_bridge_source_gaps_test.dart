/// `java.connect` 三个缺口回归：书源请求头继承、Cookie 开关透传、3xx 逐跳重定向。
///
/// 覆盖：
/// - 书源静态请求头（如 User-Agent / Referer / X-Requested-With）继承到
///   `java.connect` / `java.ajax`，与桥接层白名单取交集；白名单外/敏感/CRLF/
///   超长的书源头静默剔除；
/// - `java.ajax(url,{json})` 的 Legado 尾随 URL 选项串：`,` 之后按 JSON 对象
///   解析，`headers` 经白名单过滤后作为本次请求头转发；URL 主体不带选项串；
///   非法 JSON 选项降级为整条 URL 处理；无选项串的旧用法行为不变；
/// - `get` / `post` 显式请求头经白名单校验后覆盖同名书源头，敏感头/CRLF/
///   超长仍直接拒绝且不发请求；
/// - 书源 `enabledCookieJar` 透传到每一跳：`true` 保存 `Set-Cookie` 且下一跳
///   可见，`false` 不保存新 Cookie 但仍附带已有 Cookie；
/// - 3xx 由桥接层逐跳处理（最多 5 跳）：相对/绝对 Location、循环拒绝、
///   304/无 Location 拒绝、跨主机/协议/端口跟随、userinfo 与私网拒绝、每跳
///   不固定 DNS IP、超时与请求预算不重置、响应体上限；
/// - 跨源请求与跨主机重定向放开（与 Legado `java.ajax` 一致），私网/本机
///   目标仍以 `private_network_denied` 拒绝。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/engine/js_http_bridge.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import '../parser/parser_test_support.dart';

/// 公网 IP 字面量：桥静态校验通过且不需要 DNS 解析。
const String _host = 'https://93.184.216.34';
const String _connectUrl = '$_host/so';
const String _ua =
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/127.0.0.0 Mobile Safari/537.36';

/// 离线 fake HTTP 客户端：模拟 `DartIoSourceHttpClient` 的 Cookie 行为。
///
/// 每次请求先读取共享 [cookieStore] 的 Cookie 头（记录到 [cookieHeaders]），
/// 再按 [SourceRequest.enabledCookieJar] 决定是否保存响应 `Set-Cookie`。
class _StubHttpClient implements SourceHttpClient {
  _StubHttpClient({
    Map<String, Object>? routes,
    this.cookieStore,
    this.delay = const <String, Duration>{},
  }) : routes = routes ?? <String, Object>{};

  final Map<String, Object> routes;
  final InMemoryCookieStore? cookieStore;
  final Map<String, Duration> delay;
  final List<SourceRequest> requests = <SourceRequest>[];
  final List<String?> cookieHeaders = <String?>[];

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    requests.add(request);
    cookieHeaders.add(cookieStore?.getCookieHeader(request.url));
    final wait = delay[request.url];
    if (wait != null) {
      await Future<void>.delayed(wait);
    }
    final entry = routes[request.url];
    if (entry == null) {
      return SourceResponse(
        url: request.url,
        statusCode: 404,
        body: 'not found',
      );
    }
    if (entry is Exception || entry is Error) {
      throw entry;
    }
    if (entry is SourceResponse) {
      if (request.enabledCookieJar && entry.setCookieHeaders.isNotEmpty) {
        cookieStore?.saveFromResponse(request.url, entry.setCookieHeaders);
      }
      if (entry.url.isNotEmpty) return entry;
      return SourceResponse(
        url: request.url,
        statusCode: entry.statusCode,
        body: entry.body,
        headers: entry.headers,
        setCookieHeaders: entry.setCookieHeaders,
        contentType: entry.contentType,
        charset: entry.charset,
        bodyBytes: entry.bodyBytes,
      );
    }
    return SourceResponse(
      url: request.url,
      statusCode: 200,
      body: entry as String,
    );
  }

  @override
  void close() {}
}

SourceResponse _redirect(String location, {int status = 302}) => SourceResponse(
  url: '',
  statusCode: status,
  body: '',
  headers: <String, String>{'Location': location},
);

SourceResponse _textResponse(
  String body, {
  List<String> setCookieHeaders = const <String>[],
}) => SourceResponse(
  url: '',
  statusCode: 200,
  body: body,
  setCookieHeaders: setCookieHeaders,
);

Matcher _bridgeError(String code) => throwsA(
  isA<JsHttpBridgeException>().having((error) => error.code, 'code', code),
);

JsHttpBridge _clientBridge({
  required _StubHttpClient client,
  String base = 'https://example.com',
  Duration timeout = const Duration(seconds: 5),
  int maxRequests = JsHttpBridge.defaultMaxRequestsPerEvaluation,
  int maxResponseBytes = JsHttpBridge.defaultMaxResponseBytes,
  JsHttpHostResolver? resolver,
  Map<String, String> sourceHeaders = const <String, String>{},
  bool enabledCookieJar = false,
}) => JsHttpBridge.forClient(
  client: client,
  baseUri: Uri.parse(base),
  sourceKey: 'test-source',
  timeout: timeout,
  maxRequestsPerEvaluation: maxRequests,
  maxResponseBytes: maxResponseBytes,
  hostResolver: resolver ?? (_) async => <String>['93.184.216.34'],
  sourceHeaders: sourceHeaders,
  enabledCookieJar: enabledCookieJar,
);

Future<Object?> _ajax(JsHttpBridge bridge, String url) =>
    bridge.bridgeFor('ajax')(<Object?>[url]);

void main() {
  group('书源请求头继承', () {
    test('java.connect 与 java.ajax 继承书源静态 User-Agent', () async {
      final http = _StubHttpClient(
        routes: <String, Object>{_connectUrl: 'ok', '$_host/ajax': 'ajax-ok'},
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        '(async () => {'
        '  const r = await java.connect("$_connectUrl");'
        '  const a = await java.ajax("$_host/ajax");'
        '  return r.getBody() + "|" + a;'
        '})()',
        context: const RuleContext(
          baseUrl: _host,
          sourceUrl: _host,
          sourceHeaders: <String, String>{'User-Agent': _ua},
        ),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ok|ajax-ok']);
      expect(http.requests, hasLength(2));
      for (final request in http.requests) {
        expect(request.headers, <String, String>{'user-agent': _ua});
      }
    });

    test('书源静态头与白名单取交集，Referer/X-Requested-With 透传，敏感/CRLF/超长项一律不透传', () async {
      final longValue = 'a' * (JsHttpBridge.maxRequestHeaderLength + 1);
      final http = _StubHttpClient(routes: <String, Object>{_connectUrl: 'ok'});
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        '(async () => (await java.connect("$_connectUrl")).getBody())()',
        context: RuleContext(
          baseUrl: _host,
          sourceUrl: _host,
          sourceHeaders: <String, String>{
            'User-Agent': _ua,
            'Accept': 'text/html',
            'Cache-Control': longValue,
            'Accept-Encoding': 'gzip',
            'Accept-Language': 'zh\r\nX-Injected: 1',
            'Referer': 'https://other.example/',
            'X-Requested-With': 'XMLHttpRequest',
            'Cookie': 'sid=leak',
            'Authorization': 'Bearer leak',
            'X-Custom': 'v',
          },
        ),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ok']);
      // 仅白名单内的合法项外发：User-Agent / Accept / Referer / X-Requested-With。
      expect(http.requests.single.headers, <String, String>{
        'user-agent': _ua,
        'accept': 'text/html',
        'referer': 'https://other.example/',
        'x-requested-with': 'XMLHttpRequest',
      });
    });

    test('get 显式请求头覆盖书源同名头，敏感/CRLF/超长仍直接拒绝', () async {
      final http = _StubHttpClient(routes: <String, Object>{_connectUrl: 'ok'});
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      const context = RuleContext(
        baseUrl: _host,
        sourceUrl: _host,
        sourceHeaders: <String, String>{'User-Agent': _ua},
      );

      final override = await evaluator.evaluate(
        '(async () => {'
        '  const r = await java.get("$_connectUrl", {"User-Agent": "Override"});'
        '  return r.body();'
        '})()',
        context: context,
      );
      expect(override.diagnostics, isEmpty);
      expect(override.values, <String>['ok']);
      expect(http.requests.single.headers, <String, String>{
        'user-agent': 'Override',
      });

      Future<String> attempt(String headersJs) async {
        final result = await evaluator.evaluate(
          '(async () => {'
          '  try {'
          '    await java.get("$_connectUrl", $headersJs);'
          '    return "accepted";'
          '  } catch (e) {'
          '    return "rejected:" + e.code;'
          '  }'
          '})()',
          context: context,
        );
        expect(result.values, hasLength(1));
        return result.values.single;
      }

      final longValue = 'a' * (JsHttpBridge.maxRequestHeaderLength + 1);
      expect(
        await attempt('{"Cookie": "sid=leak"}'),
        'rejected:E_PERMISSION_DENIED',
      );
      expect(
        await attempt('{"Authorization": "Bearer leak"}'),
        'rejected:E_PERMISSION_DENIED',
      );
      expect(
        await attempt('{"User-Agent": "UA\\r\\nX-Injected: 1"}'),
        'rejected:E_PERMISSION_DENIED',
      );
      expect(
        await attempt('{"User-Agent": "$longValue"}'),
        'rejected:E_PERMISSION_DENIED',
      );
      // 拒绝的显式头请求不会发出（只保留前面 override 的 1 次）。
      expect(http.requests, hasLength(1));
    });
  });

  group('java.ajax URL 选项串与请求头转发', () {
    test('解析 url,{headers} 选项串：URL 去掉选项串，Referer/X-Requested-With/Accept 转发', () async {
      const targetPath = '/modules/article/ajax2.php?aid=1&id=2';
      final http = _StubHttpClient(
        routes: <String, Object>{'$_host$targetPath': 'chapter-body'},
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      const optionJson =
          '{"headers":{"Referer":"$_host/123.html","Accept":"*/*",'
          '"X-Requested-With":"XMLHttpRequest"}}';
      final result = await evaluator.evaluate(
        "(async () => java.ajax('$_host$targetPath,$optionJson'))()",
        context: const RuleContext(
          baseUrl: '$_host/123.html',
          sourceUrl: _host,
          sourceHeaders: <String, String>{'User-Agent': _ua},
        ),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['chapter-body']);
      final request = http.requests.single;
      expect(request.url, '$_host$targetPath');
      expect(request.headers, <String, String>{
        'user-agent': _ua,
        'referer': '$_host/123.html',
        'accept': '*/*',
        'x-requested-with': 'XMLHttpRequest',
      });
    });

    test('选项串 headers 经白名单过滤：敏感头与白名单外头静默剔除，不拒绝整条调用', () async {
      const targetPath = '/ajax2.php?aid=1';
      final http = _StubHttpClient(
        routes: <String, Object>{'$_host$targetPath': 'ok'},
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      const optionJson =
          '{"headers":{"Referer":"$_host/123.html","Cookie":"sid=leak",'
          '"Authorization":"Bearer leak","X-Custom":"v",'
          '"User-Agent":"Option-UA"}}';
      final result = await evaluator.evaluate(
        "(async () => java.ajax('$_host$targetPath,$optionJson'))()",
        context: const RuleContext(
          baseUrl: _host,
          sourceUrl: _host,
          sourceHeaders: <String, String>{'User-Agent': _ua},
        ),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ok']);
      expect(http.requests.single.headers, <String, String>{
        'referer': '$_host/123.html',
        'user-agent': 'Option-UA',
      });
    });

    test('选项串 Referer 大小写不敏感覆盖书源静态 Referer', () async {
      const targetPath = '/ajax2.php?aid=4';
      final http = _StubHttpClient(
        routes: <String, Object>{'$_host$targetPath': 'ok'},
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      const optionJson = '{"headers":{"referer":"$_host/123.html"}}';
      final result = await evaluator.evaluate(
        "(async () => java.ajax('$_host$targetPath,$optionJson'))()",
        context: const RuleContext(
          baseUrl: _host,
          sourceUrl: _host,
          sourceHeaders: <String, String>{
            'Referer': 'https://source.example/',
          },
        ),
      );

      expect(result.values, <String>['ok']);
      expect(http.requests.single.headers['referer'], '$_host/123.html');
    });

    test('选项串缺 Referer 时用 baseUri 兜底', () async {
      const targetPath = '/ajax2.php?aid=2';
      final http = _StubHttpClient(
        routes: <String, Object>{'$_host$targetPath': 'ok'},
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      const optionJson = '{"headers":{"Accept":"*/*"}}';
      final result = await evaluator.evaluate(
        "(async () => java.ajax('$_host$targetPath,$optionJson'))()",
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.values, <String>['ok']);
      expect(http.requests.single.headers, <String, String>{
        'accept': '*/*',
        'referer': _host,
      });
    });

    test('选项串缺 Referer 且书源静态 Referer 存在时，不覆盖书源 Referer', () async {
      const targetPath = '/ajax2.php?aid=3';
      final http = _StubHttpClient(
        routes: <String, Object>{'$_host$targetPath': 'ok'},
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      const optionJson = '{"headers":{"Accept":"*/*"}}';
      final result = await evaluator.evaluate(
        "(async () => java.ajax('$_host$targetPath,$optionJson'))()",
        context: const RuleContext(
          baseUrl: _host,
          sourceUrl: _host,
          sourceHeaders: <String, String>{
            'Referer': 'https://source.example/',
          },
        ),
      );

      expect(result.values, <String>['ok']);
      expect(http.requests.single.headers['referer'], 'https://source.example/');
    });

    test('无选项串旧用法回归：URL 原样（含查询逗号），不追加 Referer', () async {
      const targetPath = '/ajax2.php?aid=1,2';
      final http = _StubHttpClient(
        routes: <String, Object>{'$_host$targetPath': 'ajax-ok'},
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        '(async () => java.ajax("$_host$targetPath"))()',
        context: const RuleContext(
          baseUrl: _host,
          sourceUrl: _host,
          sourceHeaders: <String, String>{'User-Agent': _ua},
        ),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['ajax-ok']);
      expect(http.requests.single.url, '$_host$targetPath');
      expect(http.requests.single.headers, <String, String>{'user-agent': _ua});
    });

    test('选项串非法 JSON 时降级为整条 URL，不抛解析异常', () async {
      final invalid = '$_host/ajax2.php?a=1,{not-json}';
      final target =
          Uri.parse(_host).resolveUri(Uri.tryParse(invalid)!).toString();
      final http = _StubHttpClient(routes: <String, Object>{target: 'raw-url'});
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        "(async () => java.ajax('$invalid'))()",
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['raw-url']);
      expect(http.requests.single.url, target);
    });

    test('端到端：token 脚本 + eval + 带 headers 选项串的正文请求', () async {
      const tokenUrl = '$_host/scripts/chapter.js.php?url=/ajax2.php&id=1';
      const bodyUrl = '$_host/modules/article/ajax2.php?aid=1&id=2';
      final http = _StubHttpClient(
        routes: <String, Object>{
          tokenUrl: 'var token = "abc";',
          bodyUrl: '正文内容',
        },
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final script = '''
(async () => {
  const tokenScript = await java.ajax("$tokenUrl");
  eval(tokenScript);
  const target = "$bodyUrl";
  return await java.ajax(target + ',{"headers":{"Referer":"' + baseUrl + '","Accept":"*/*","X-Requested-With":"XMLHttpRequest"}}');
})()
''';
      final result = await evaluator.evaluate(
        script,
        context: const RuleContext(
          baseUrl: '$_host/123.html',
          sourceUrl: _host,
          sourceHeaders: <String, String>{'User-Agent': _ua},
        ),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['正文内容']);
      expect(http.requests, hasLength(2));
      expect(http.requests[0].url, tokenUrl);
      expect(http.requests[0].headers, <String, String>{'user-agent': _ua});
      expect(http.requests[1].url, bodyUrl);
      expect(http.requests[1].headers, <String, String>{
        'user-agent': _ua,
        'referer': '$_host/123.html',
        'accept': '*/*',
        'x-requested-with': 'XMLHttpRequest',
      });
    });
  });

  group('Cookie 开关透传', () {
    test('enabledCookieJar=true：Set-Cookie 写入、下一跳与后续请求可见', () async {
      final store = InMemoryCookieStore();
      final http = _StubHttpClient(
        routes: <String, Object>{
          '$_host/start': SourceResponse(
            url: '',
            statusCode: 302,
            body: '',
            headers: const <String, String>{'Location': '/step'},
            setCookieHeaders: const <String>['sid=1; Path=/'],
          ),
          '$_host/step': _textResponse(
            'step',
            setCookieHeaders: const <String>['tag=2; Path=/'],
          ),
          '$_host/next': 'next',
        },
        cookieStore: store,
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        '(async () => {'
        '  const a = await java.connect("/start");'
        '  const b = await java.connect("/next");'
        '  return a.getBody() + "|" + b.getBody();'
        '})()',
        context: const RuleContext(
          baseUrl: _host,
          sourceUrl: _host,
          sourceEnabledCookieJar: true,
        ),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['step|next']);
      expect(http.requests.map((request) => request.url).toList(), <String>[
        '$_host/start',
        '$_host/step',
        '$_host/next',
      ]);
      expect(
        http.requests.every((request) => request.enabledCookieJar),
        isTrue,
      );
      // 第一跳无 Cookie；重定向下一跳已带首跳写入的 sid；后续请求带齐两条。
      expect(http.cookieHeaders, <String?>[null, 'sid=1', 'sid=1; tag=2']);
      expect(store.getCookieHeader('$_host/any'), 'sid=1; tag=2');
    });

    test('enabledCookieJar=false：不写新 Cookie，但仍附带已有 Cookie', () async {
      final store = InMemoryCookieStore();
      store.saveFromResponse(_host, <String>['a=1; Path=/']);
      final http = _StubHttpClient(
        routes: <String, Object>{
          '$_host/start': SourceResponse(
            url: '',
            statusCode: 302,
            body: '',
            headers: const <String, String>{'Location': '/step'},
            setCookieHeaders: const <String>['sid=2; Path=/'],
          ),
          '$_host/step': _textResponse(
            'done',
            setCookieHeaders: const <String>['tag=3; Path=/'],
          ),
        },
        cookieStore: store,
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        '(async () => (await java.connect("/start")).getBody())()',
        context: const RuleContext(
          baseUrl: _host,
          sourceUrl: _host,
          sourceEnabledCookieJar: false,
        ),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['done']);
      expect(
        http.requests.every((request) => !request.enabledCookieJar),
        isTrue,
      );
      expect(http.cookieHeaders, <String?>['a=1', 'a=1']);
      expect(store.getCookieHeader('$_host/any'), 'a=1');
    });

    test('forClient 透传书源静态头与 enabledCookieJar', () async {
      final client = _StubHttpClient(
        routes: <String, Object>{'https://example.com/a': 'ok'},
      );
      final bridge = _clientBridge(
        client: client,
        sourceHeaders: const <String, String>{
          'User-Agent': 'Source-UA',
          'Accept-Encoding': 'gzip',
          'Cookie': 'sid=leak',
        },
        enabledCookieJar: true,
      );

      expect(await _ajax(bridge, 'https://example.com/a'), 'ok');
      final request = client.requests.single;
      expect(request.headers, <String, String>{'user-agent': 'Source-UA'});
      expect(request.enabledCookieJar, isTrue);
    });
  });

  group('3xx 逐跳重定向（桥接层）', () {
    test('相对与绝对 Location 逐跳成功，每跳保持不固定 IP/无代理/不自动跟随', () async {
      final client = _StubHttpClient(
        routes: <String, Object>{
          'https://example.com/a': _redirect('/b'),
          'https://example.com/b': _redirect(
            'https://example.com/c',
            status: 301,
          ),
          'https://example.com/c': 'final-body',
        },
      );
      final bridge = _clientBridge(client: client);

      expect(await _ajax(bridge, 'https://example.com/a'), 'final-body');
      expect(client.requests.map((request) => request.url).toList(), <String>[
        'https://example.com/a',
        'https://example.com/b',
        'https://example.com/c',
      ]);
      for (final request in client.requests) {
        expect(request.followRedirects, isFalse);
        expect(request.proxy, isNull);
        expect(request.dnsIp, isNull);
        expect(request.dnsIps, isNull);
      }
    });

    test('最多 5 跳：5 次重定向成功，第 6 次拒绝', () async {
      Map<String, Object> chain(int redirects) {
        final routes = <String, Object>{};
        for (var i = 0; i < redirects; i++) {
          routes['https://example.com/r$i'] = _redirect('/r${i + 1}');
        }
        routes['https://example.com/r$redirects'] = 'ok';
        return routes;
      }

      final okClient = _StubHttpClient(routes: chain(5));
      final okBridge = _clientBridge(client: okClient);
      expect(await _ajax(okBridge, 'https://example.com/r0'), 'ok');
      expect(okClient.requests, hasLength(6));

      final deniedClient = _StubHttpClient(routes: chain(6));
      final deniedBridge = _clientBridge(client: deniedClient);
      await expectLater(
        _ajax(deniedBridge, 'https://example.com/r0'),
        _bridgeError('redirect_denied'),
      );
      // 第 6 个重定向响应到达后拒绝，r6 不再发出。
      expect(deniedClient.requests, hasLength(6));
      expect(deniedClient.requests.last.url, 'https://example.com/r5');
    });

    test('循环重定向拒绝', () async {
      final client = _StubHttpClient(
        routes: <String, Object>{
          'https://example.com/a': _redirect('/b'),
          'https://example.com/b': _redirect('/a'),
        },
      );
      final bridge = _clientBridge(client: client);

      await expectLater(
        _ajax(bridge, 'https://example.com/a'),
        _bridgeError('redirect_denied'),
      );
      expect(client.requests, hasLength(2));
    });

    test('304 与无 Location 的 3xx 一律拒绝', () async {
      final notModified = _StubHttpClient(
        routes: <String, Object>{
          'https://example.com/a': const SourceResponse(
            url: '',
            statusCode: 304,
            body: '',
          ),
        },
      );
      await expectLater(
        _ajax(_clientBridge(client: notModified), 'https://example.com/a'),
        _bridgeError('redirect_denied'),
      );
      expect(notModified.requests, hasLength(1));

      final noLocation = _StubHttpClient(
        routes: <String, Object>{
          'https://example.com/a': const SourceResponse(
            url: '',
            statusCode: 302,
            body: '',
          ),
        },
      );
      await expectLater(
        _ajax(_clientBridge(client: noLocation), 'https://example.com/a'),
        _bridgeError('redirect_denied'),
      );
      expect(noLocation.requests, hasLength(1));
    });

    test('跨主机/协议/端口的跳转目标按正常重定向跟随', () async {
      const cases = <String, String>{
        'https://other.com/x': 'https://other.com/x',
        'http://example.com/x': 'http://example.com/x',
        'https://example.com:8443/x': 'https://example.com:8443/x',
        '//cdn.example.net/x': 'https://cdn.example.net/x',
      };
      for (final entry in cases.entries) {
        final client = _StubHttpClient(
          routes: <String, Object>{
            'https://example.com/a': _redirect(entry.key),
            entry.value: 'cross-origin-body',
          },
        );
        expect(
          await _ajax(_clientBridge(client: client), 'https://example.com/a'),
          'cross-origin-body',
          reason: entry.key,
        );
        expect(
          client.requests.map((request) => request.url).toList(),
          <String>['https://example.com/a', entry.value],
          reason: entry.key,
        );
      }
    });

    test('userinfo/私网/scheme 的跳转目标一律拒绝', () async {
      const locations = <String>[
        'https://user:pass@example.com/x',
        'https://127.0.0.1/x',
        'https://10.0.0.5/x',
        'http://localhost/x',
        'javascript:alert(1)',
        'ftp://example.com/x',
      ];
      for (final location in locations) {
        final client = _StubHttpClient(
          routes: <String, Object>{
            'https://example.com/a': _redirect(location),
          },
        );
        await expectLater(
          _ajax(_clientBridge(client: client), 'https://example.com/a'),
          _bridgeError('redirect_denied'),
          reason: location,
        );
        expect(client.requests, hasLength(1), reason: location);
      }
    });

    test('跨主机循环重定向仍拒绝，不会无限跟随', () async {
      final client = _StubHttpClient(
        routes: <String, Object>{
          'https://example.com/a': _redirect('https://other.com/b'),
          'https://other.com/b': _redirect('https://example.com/a'),
        },
      );

      await expectLater(
        _ajax(_clientBridge(client: client), 'https://example.com/a'),
        _bridgeError('redirect_denied'),
      );
      expect(client.requests, hasLength(2));
    });

    test('重定向不调用注入解析器：后续私网结果不拦截且不固定 IP', () async {
      var calls = 0;
      final client = _StubHttpClient(
        routes: <String, Object>{
          'https://example.com/a': _redirect('/b'),
          'https://example.com/b': 'done',
        },
      );
      final bridge = _clientBridge(
        client: client,
        resolver: (_) async {
          calls++;
          return <String>['93.184.216.34', '10.0.0.5'];
        },
      );

      expect(await _ajax(bridge, 'https://example.com/a'), 'done');
      // 桥不保存也不调用注入的解析器（不 pin、不预校验）。
      expect(calls, 0);
      expect(client.requests, hasLength(2));
      expect(client.requests.map((request) => request.url).toList(), <String>[
        'https://example.com/a',
        'https://example.com/b',
      ]);
      for (final request in client.requests) {
        expect(request.dnsIp, isNull);
        expect(request.dnsIps, isNull);
      }
    });

    test('首跳不调用注入解析器：私网结果不拦截且不固定 IP', () async {
      var calls = 0;
      final client = _StubHttpClient(
        routes: <String, Object>{'https://example.com/a': 'ok'},
      );
      final bridge = _clientBridge(
        client: client,
        resolver: (_) async {
          calls++;
          return <String>['10.0.0.5'];
        },
      );

      expect(await _ajax(bridge, 'https://example.com/a'), 'ok');
      expect(calls, 0);
      expect(client.requests, hasLength(1));
      expect(client.requests.single.dnsIp, isNull);
      expect(client.requests.single.dnsIps, isNull);
    });

    test('超时预算跨跳不重置：后续跳剩余时间更小，超限归为 timeout', () async {
      final quick = _StubHttpClient(
        routes: <String, Object>{'$_host/a': _redirect('/b'), '$_host/b': 'ok'},
        delay: <String, Duration>{'$_host/a': const Duration(milliseconds: 60)},
      );
      final quickBridge = _clientBridge(
        client: quick,
        base: _host,
        timeout: const Duration(seconds: 5),
      );
      expect(await _ajax(quickBridge, '$_host/a'), 'ok');
      expect(quick.requests, hasLength(2));
      expect(quick.requests[1].timeout, lessThan(quick.requests[0].timeout));
      expect(quick.requests[1].timeout, lessThan(const Duration(seconds: 5)));

      final slow = _StubHttpClient(
        routes: <String, Object>{'$_host/a': _redirect('/b'), '$_host/b': 'ok'},
        delay: <String, Duration>{
          '$_host/a': const Duration(milliseconds: 40),
          '$_host/b': const Duration(milliseconds: 140),
        },
      );
      final slowBridge = _clientBridge(
        client: slow,
        base: _host,
        timeout: const Duration(milliseconds: 100),
      );
      await expectLater(_ajax(slowBridge, '$_host/a'), _bridgeError('timeout'));
      expect(slow.requests, hasLength(2));
      // 等待模拟传输的定时器结束，避免测试结束时残留挂起定时器。
      await Future<void>.delayed(const Duration(milliseconds: 160));
    });

    test('请求预算跨跳计数：超预算拒绝，未超预算成功', () async {
      final denied = _StubHttpClient(
        routes: <String, Object>{
          'https://example.com/a': _redirect('/b'),
          'https://example.com/b': _redirect('/c'),
          'https://example.com/c': 'ok',
        },
      );
      await expectLater(
        _ajax(
          _clientBridge(client: denied, maxRequests: 2),
          'https://example.com/a',
        ),
        _bridgeError('request_limit'),
      );
      expect(denied.requests, hasLength(2));

      final allowed = _StubHttpClient(
        routes: <String, Object>{
          'https://example.com/a': _redirect('/b'),
          'https://example.com/b': 'ok',
        },
      );
      expect(
        await _ajax(
          _clientBridge(client: allowed, maxRequests: 2),
          'https://example.com/a',
        ),
        'ok',
      );
      expect(allowed.requests, hasLength(2));
    });

    test('响应体上限同样约束重定向后的最终响应', () async {
      final client = _StubHttpClient(
        routes: <String, Object>{
          'https://example.com/a': _redirect('/b'),
          'https://example.com/b': 'x' * 11,
        },
      );
      final bridge = _clientBridge(client: client, maxResponseBytes: 10);

      await expectLater(
        _ajax(bridge, 'https://example.com/a'),
        _bridgeError('response_too_large'),
      );
    });
  });

  group('拒绝原因的诊断码与 reasonCode', () {
    Matcher denied(String code, String diagnosticCode) => throwsA(
      isA<JsHttpBridgeException>()
          .having((error) => error.code, 'code', code)
          .having((error) => error.reasonCode, 'reasonCode', code)
          .having(
            (error) => error.diagnosticCode,
            'diagnosticCode',
            diagnosticCode,
          ),
    );

    test('解析器抛出异常不被调用：请求正常发出且不固定 IP', () async {
      var calls = 0;
      final client = _StubHttpClient(
        routes: <String, Object>{'https://example.com/a': 'ok'},
      );
      final bridge = _clientBridge(
        client: client,
        resolver: (_) async {
          calls++;
          throw const SocketException('dns failed');
        },
      );

      expect(await _ajax(bridge, 'https://example.com/a'), 'ok');
      expect(calls, 0);
      expect(client.requests, hasLength(1));
      expect(client.requests.single.dnsIp, isNull);
      expect(client.requests.single.dnsIps, isNull);
    });

    test('解析器返回空名单不被调用：请求正常发出且不固定 IP', () async {
      var calls = 0;
      final client = _StubHttpClient(
        routes: <String, Object>{'https://example.com/a': 'ok'},
      );
      final bridge = _clientBridge(
        client: client,
        resolver: (_) async {
          calls++;
          return <String>[];
        },
      );

      expect(await _ajax(bridge, 'https://example.com/a'), 'ok');
      expect(calls, 0);
      expect(client.requests, hasLength(1));
      expect(client.requests.single.dnsIp, isNull);
      expect(client.requests.single.dnsIps, isNull);
    });

    test('解析器返回私网地址不被调用：请求正常发出且不固定 IP', () async {
      var calls = 0;
      final client = _StubHttpClient(
        routes: <String, Object>{'https://example.com/a': 'ok'},
      );
      final bridge = _clientBridge(
        client: client,
        resolver: (_) async {
          calls++;
          return <String>['93.184.216.34', '10.0.0.5'];
        },
      );

      expect(await _ajax(bridge, 'https://example.com/a'), 'ok');
      expect(calls, 0);
      expect(client.requests, hasLength(1));
      expect(client.requests.single.dnsIp, isNull);
      expect(client.requests.single.dnsIps, isNull);
    });

    test('私网/本机目标仍拒绝：private_network_denied → E_PERMISSION_DENIED', () async {
      const targets = <String>[
        'http://127.0.0.1/a',
        'http://localhost/a',
        'http://10.0.0.5/a',
        'http://192.168.1.1/a',
        'http://[::1]/a',
      ];
      for (final target in targets) {
        final client = _StubHttpClient();
        final bridge = _clientBridge(client: client);

        await expectLater(
          _ajax(bridge, target),
          denied('private_network_denied', RuleDiagnosticCode.permissionDenied),
          reason: target,
        );
        expect(client.requests, isEmpty, reason: target);
      }
    });

    test('重定向到私网目标仍拒绝：redirect_denied → E_PERMISSION_DENIED', () async {
      final client = _StubHttpClient(
        routes: <String, Object>{
          'https://example.com/a': _redirect('https://127.0.0.1/b'),
        },
      );
      final bridge = _clientBridge(client: client);

      await expectLater(
        _ajax(bridge, 'https://example.com/a'),
        denied('redirect_denied', RuleDiagnosticCode.permissionDenied),
      );
      expect(client.requests, hasLength(1));
    });

    test('请求预算超限：request_limit → E_RESOURCE_LIMIT', () async {
      final client = _StubHttpClient(
        routes: <String, Object>{
          'https://example.com/a': 'ok',
          'https://example.com/b': 'ok',
        },
      );
      final bridge = _clientBridge(client: client, maxRequests: 1);

      expect(await _ajax(bridge, 'https://example.com/a'), 'ok');
      await expectLater(
        _ajax(bridge, 'https://example.com/b'),
        denied('request_limit', RuleDiagnosticCode.resourceLimit),
      );
    });

    test('evaluator 收集的拒绝诊断携带 reasonCode（redirect_denied）', () async {
      final http = _StubHttpClient(
        routes: <String, Object>{
          '$_host/a': _redirect('https://127.0.0.1/b'),
        },
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        '(async () => {'
        '  try {'
        '    await java.connect("/a");'
        '    return "ok";'
        '  } catch (e) {'
        '    return "err:" + e.code;'
        '  }'
        '})()',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.values, <String>['err:E_PERMISSION_DENIED']);
      final deniedDiagnostic = result.diagnostics.firstWhere(
        (d) => d.code == RuleDiagnosticCode.permissionDenied,
      );
      expect(deniedDiagnostic.reasonCode, 'redirect_denied');
      expect(deniedDiagnostic.member, 'connect');
    });
  });

  group('evaluator / parser 集成', () {
    test('java.connect 逐跳跟随 3xx 并返回最终响应', () async {
      final http = _StubHttpClient(
        routes: <String, Object>{
          '$_host/start': _redirect('/dir/final'),
          '$_host/dir/final': 'final-body',
        },
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        '(async () => {'
        '  const r = await java.connect("/start");'
        '  return r.getBody() + "|" + r.code() + "|" + r.url;'
        '})()',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['final-body|200|$_host/dir/final']);
      expect(http.requests, hasLength(2));
    });

    test('java.ajax 跨源请求成功（不再因主机不同拒绝）', () async {
      const target = 'https://cdn.example.net/api/chapters';
      final http = _StubHttpClient(
        routes: <String, Object>{target: 'cross-origin-body'},
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        '(async () => java.ajax("$target"))()',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['cross-origin-body']);
      expect(http.requests.single.url, target);
    });

    test('java.ajax 跨主机 302 重定向成功并返回最终正文', () async {
      const finalUrl = 'https://cdn.example.net/final';
      final http = _StubHttpClient(
        routes: <String, Object>{
          '$_host/start': _redirect(finalUrl),
          finalUrl: 'redirected-body',
        },
      );
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final result = await evaluator.evaluate(
        '(async () => java.ajax("/start"))()',
        context: const RuleContext(baseUrl: _host, sourceUrl: _host),
      );

      expect(result.diagnostics, isEmpty);
      expect(result.values, <String>['redirected-body']);
      expect(http.requests.map((request) => request.url).toList(), <String>[
        '$_host/start',
        finalUrl,
      ]);
    });

    test(
      'SourceParser 把书源 header / enabledCookieJar 透传到 java.connect',
      () async {
        final store = InMemoryCookieStore();
        final http = _StubHttpClient(
          routes: <String, Object>{
            _connectUrl: _textResponse(
              'ok',
              setCookieHeaders: const <String>['sid=icu; Path=/'],
            ),
          },
          cookieStore: store,
        );
        final evaluator = JsInterpreterEvaluator(
          httpClient: http,
          cookieStore: store,
        );
        final parser = SourceParser(
          ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
          httpClient: http,
          jsEvaluator: evaluator,
        );
        final source = BookSource.fromJson(<String, dynamic>{
          'bookSourceUrl': _host,
          'bookSourceName': 'Icu 占位源',
          'header': '{"User-Agent": "$_ua", "Accept-Encoding": "gzip"}',
          'enabledCookieJar': true,
          'exploreUrl':
              '<js>(async () => { await java.connect("/so");'
              ' return "[{\\"title\\":\\"分类\\",\\"url\\":\\"/list/{{page}}.html\\"}]";'
              ' })()</js>',
        });

        expect(await parser.parseExploreUrlAsync(source), hasLength(1));
        final request = http.requests.single;
        expect(request.headers['user-agent'], _ua);
        expect(request.headers.containsKey('accept-encoding'), isFalse);
        expect(request.enabledCookieJar, isTrue);
        expect(http.cookieHeaders.single, isNull);
        expect(store.getCookieHeader('$_host/any'), 'sid=icu');
      },
    );
  });
}
