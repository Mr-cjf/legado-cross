/// `java.startBrowserAwait(url, title)` 浏览器人机验证桥测试。
///
/// 覆盖：
/// - 成功路径：fake 宿主返回 Cookie 头，桥拆行写入 CookieStore，返回 null；
/// - 用户取消 / 超时映射为 `E_CANCELLED` / `E_TIMEOUT`；
/// - 宿主缺失或平台不支持以 `E_CAPABILITY_UNSUPPORTED` 拒绝；
/// - 非 2 参签名、非字符串 URL、标题超限与跨源 URL 的拒绝；
/// - JS Promise 流：`java.startBrowserAwait` 经 evaluator 绑定后可 await，
///   失败时 JS catch 得到稳定错误码。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_web_view.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/engine/js_browser_await_bridge.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';

/// 公网 IP 字面量：同源校验通过且不联网。
const String _sourceUrl = 'https://93.184.216.34';

/// 浏览器人机验证 fake 宿主：同时实现渲染契约以便注入 evaluator。
class _FakeAwaitHost implements SourceWebView, SourceBrowserAwaitHost {
  _FakeAwaitHost({this.supports = true, this.error, this.cookieHeader});

  final bool supports;
  final SourceWebViewException? error;
  final String? cookieHeader;

  int openCalls = 0;
  int cancelCalls = 0;
  String? lastUrl;
  String? lastTitle;

  @override
  bool get isSupported => true;

  @override
  bool get supportsBrowserAwait => supports;

  @override
  Future<SourceWebViewResult> render(SourceWebViewRequest request) {
    throw UnimplementedError();
  }

  @override
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  ) async {
    openCalls++;
    lastUrl = request.url;
    lastTitle = request.title;
    final error = this.error;
    if (error != null) throw error;
    return SourceBrowserAwaitResult(cookieHeader: cookieHeader);
  }

  @override
  void cancelBrowserAwait() {
    cancelCalls++;
  }

  @override
  void close() {}
}

/// 只实现验证契约的统一宿主 fake（不实现 [SourceWebView]，模拟桌面统一宿主）。
class _HostOnly implements SourceBrowserAwaitHost {
  _HostOnly({this.supports = true, this.cookieHeader});

  final bool supports;
  final String? cookieHeader;
  int openCalls = 0;

  @override
  bool get supportsBrowserAwait => supports;

  @override
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  ) async {
    openCalls++;
    return SourceBrowserAwaitResult(cookieHeader: cookieHeader);
  }

  @override
  void cancelBrowserAwait() {}
}

void main() {
  group('JsBrowserAwaitBridge.handle', () {
    test('成功：Cookie 头拆行写入 CookieStore，返回 null', () async {
      final store = InMemoryCookieStore();
      final host = _FakeAwaitHost(cookieHeader: 'token=abc; sid=xyz');
      final codes = <String>[];
      final bridge = JsBrowserAwaitBridge(
        host: host,
        sourceUri: Uri.parse(_sourceUrl),
        cookieStore: store,
        onError: (code, member) => codes.add('$code|$member'),
      );

      final result = await bridge.handle(<Object?>[
        '$_sourceUrl/verify',
        '人机验证',
      ]);

      expect(result, isNull);
      expect(host.openCalls, 1);
      expect(host.lastUrl, '$_sourceUrl/verify');
      expect(host.lastTitle, '人机验证');
      expect(
        store.getCookieHeader('$_sourceUrl/verify'),
        'token=abc; sid=xyz',
      );
      expect(codes, isEmpty);
    });

    test('用户取消映射为 E_CANCELLED 并上报 onError', () async {
      final host = _FakeAwaitHost(
        error: const SourceWebViewException(
          SourceWebViewErrorCode.browserCancelled,
          '浏览器人机验证已取消',
        ),
      );
      final codes = <String>[];
      final bridge = JsBrowserAwaitBridge(
        host: host,
        sourceUri: Uri.parse(_sourceUrl),
        onError: (code, member) => codes.add('$code|$member'),
      );

      await expectLater(
        bridge.handle(<Object?>['$_sourceUrl/verify', '标题']),
        throwsA(
          isA<JsBrowserAwaitBridgeException>().having(
            (e) => e.code,
            'code',
            RuleDiagnosticCode.cancelled,
          ),
        ),
      );
      expect(codes, <String>[
        '${RuleDiagnosticCode.cancelled}|startBrowserAwait',
      ]);
    });

    test('超时映射为 E_TIMEOUT', () async {
      final host = _FakeAwaitHost(
        error: const SourceWebViewException(
          SourceWebViewErrorCode.browserTimeout,
          '浏览器人机验证超时',
        ),
      );
      final bridge = JsBrowserAwaitBridge(
        host: host,
        sourceUri: Uri.parse(_sourceUrl),
      );

      await expectLater(
        bridge.handle(<Object?>['$_sourceUrl/verify', '标题']),
        throwsA(
          isA<JsBrowserAwaitBridgeException>().having(
            (e) => e.code,
            'code',
            RuleDiagnosticCode.timeout,
          ),
        ),
      );
    });

    test('宿主为 null 时以 E_CAPABILITY_UNSUPPORTED 拒绝', () async {
      final bridge = JsBrowserAwaitBridge(
        host: null,
        sourceUri: Uri.parse(_sourceUrl),
      );

      await expectLater(
        bridge.handle(<Object?>['$_sourceUrl/verify', '标题']),
        throwsA(
          isA<JsBrowserAwaitBridgeException>().having(
            (e) => e.code,
            'code',
            RuleDiagnosticCode.capabilityUnsupported,
          ),
        ),
      );
    });

    test('平台不支持时以 E_CAPABILITY_UNSUPPORTED 拒绝', () async {
      final bridge = JsBrowserAwaitBridge(
        host: _FakeAwaitHost(supports: false),
        sourceUri: Uri.parse(_sourceUrl),
      );

      await expectLater(
        bridge.handle(<Object?>['$_sourceUrl/verify', '标题']),
        throwsA(
          isA<JsBrowserAwaitBridgeException>().having(
            (e) => e.code,
            'code',
            RuleDiagnosticCode.capabilityUnsupported,
          ),
        ),
      );
    });

    test('非 2 参签名以 E_CAPABILITY_UNSUPPORTED 拒绝', () async {
      final bridge = JsBrowserAwaitBridge(
        host: _FakeAwaitHost(),
        sourceUri: Uri.parse(_sourceUrl),
      );

      await expectLater(
        bridge.handle(<Object?>['$_sourceUrl/verify']),
        throwsA(
          isA<JsBrowserAwaitBridgeException>().having(
            (e) => e.code,
            'code',
            RuleDiagnosticCode.capabilityUnsupported,
          ),
        ),
      );
      await expectLater(
        bridge.handle(<Object?>[
          '$_sourceUrl/verify',
          '标题',
          'extra',
        ]),
        throwsA(
          isA<JsBrowserAwaitBridgeException>().having(
            (e) => e.code,
            'code',
            RuleDiagnosticCode.capabilityUnsupported,
          ),
        ),
      );
    });

    test('非字符串 URL 以 E_JS_EXCEPTION 拒绝', () async {
      final bridge = JsBrowserAwaitBridge(
        host: _FakeAwaitHost(),
        sourceUri: Uri.parse(_sourceUrl),
      );

      await expectLater(
        bridge.handle(<Object?>[123, '标题']),
        throwsA(
          isA<JsBrowserAwaitBridgeException>().having(
            (e) => e.code,
            'code',
            RuleDiagnosticCode.jsException,
          ),
        ),
      );
    });

    test('标题超限以 E_RESOURCE_LIMIT 拒绝', () async {
      final bridge = JsBrowserAwaitBridge(
        host: _FakeAwaitHost(),
        sourceUri: Uri.parse(_sourceUrl),
      );

      await expectLater(
        bridge.handle(<Object?>['$_sourceUrl/verify', 'x' * 257]),
        throwsA(
          isA<JsBrowserAwaitBridgeException>().having(
            (e) => e.code,
            'code',
            RuleDiagnosticCode.resourceLimit,
          ),
        ),
      );
    });

    test('跨源 URL 以 E_PERMISSION_DENIED 拒绝', () async {
      final host = _FakeAwaitHost();
      final bridge = JsBrowserAwaitBridge(
        host: host,
        sourceUri: Uri.parse(_sourceUrl),
      );

      await expectLater(
        bridge.handle(<Object?>['https://other.example.com/verify', '标题']),
        throwsA(
          isA<JsBrowserAwaitBridgeException>().having(
            (e) => e.code,
            'code',
            RuleDiagnosticCode.permissionDenied,
          ),
        ),
      );
      expect(host.openCalls, 0);
    });

    test('close 后调用以 E_CANCELLED 拒绝', () async {
      final bridge = JsBrowserAwaitBridge(
        host: _FakeAwaitHost(),
        sourceUri: Uri.parse(_sourceUrl),
      );
      bridge.close();

      await expectLater(
        bridge.handle(<Object?>['$_sourceUrl/verify', '标题']),
        throwsA(
          isA<JsBrowserAwaitBridgeException>().having(
            (e) => e.code,
            'code',
            RuleDiagnosticCode.cancelled,
          ),
        ),
      );
    });
  });

  group('JS Promise 流（evaluator 绑定）', () {
    test('java.startBrowserAwait 成功回写 Cookie 并继续执行', () async {
      final store = InMemoryCookieStore();
      final evaluator = JsInterpreterEvaluator(
        webView: _FakeAwaitHost(cookieHeader: 'token=abc'),
        cookieStore: store,
      );

      final result = await evaluator.evaluate(
        '(async () => {'
        '  await java.startBrowserAwait("$_sourceUrl/verify", "验证");'
        '  return "ok:" + cookie.getCookie("$_sourceUrl/verify");'
        '})()',
        context: const RuleContext(baseUrl: _sourceUrl, sourceUrl: _sourceUrl),
      );

      expect(result.values, <String>['ok:token=abc']);
    });

    test('平台不支持时 JS catch 得到 E_CAPABILITY_UNSUPPORTED', () async {
      final evaluator = JsInterpreterEvaluator(
        webView: _FakeAwaitHost(supports: false),
      );

      final result = await evaluator.evaluate(
        '(async () => {'
        '  try {'
        '    await java.startBrowserAwait("$_sourceUrl/verify", "验证");'
        '    return "resolved";'
        '  } catch (e) {'
        '    return "err:" + e.code;'
        '  }'
        '})()',
        context: const RuleContext(baseUrl: _sourceUrl, sourceUrl: _sourceUrl),
      );

      expect(result.values, <String>[
        'err:${RuleDiagnosticCode.capabilityUnsupported}',
      ]);
    });

    test('未注入 webView 时仍绑定并得到固定不支持错误', () async {
      const evaluator = JsInterpreterEvaluator();

      final result = await evaluator.evaluate(
        '(async () => {'
        '  try {'
        '    await java.startBrowserAwait("$_sourceUrl/verify", "验证");'
        '    return "resolved";'
        '  } catch (e) {'
        '    return "err:" + e.code;'
        '  }'
        '})()',
        context: const RuleContext(baseUrl: _sourceUrl, sourceUrl: _sourceUrl),
      );

      expect(result.values, <String>[
        'err:${RuleDiagnosticCode.capabilityUnsupported}',
      ]);
    });

    test('用户取消时 JS catch 得到 E_CANCELLED', () async {
      final evaluator = JsInterpreterEvaluator(
        webView: _FakeAwaitHost(
          error: const SourceWebViewException(
            SourceWebViewErrorCode.browserCancelled,
            '浏览器人机验证已取消',
          ),
        ),
      );

      final result = await evaluator.evaluate(
        '(async () => {'
        '  try {'
        '    await java.startBrowserAwait("$_sourceUrl/verify", "验证");'
        '    return "resolved";'
        '  } catch (e) {'
        '    return "err:" + e.code;'
        '  }'
        '})()',
        context: const RuleContext(baseUrl: _sourceUrl, sourceUrl: _sourceUrl),
      );

      expect(result.values, <String>['err:${RuleDiagnosticCode.cancelled}']);
    });

    test('browserAwaitHost 优先于 webView 自带的验证能力', () async {
      final hostOnly = _HostOnly(cookieHeader: 'token=host');
      final webView = _FakeAwaitHost(cookieHeader: 'token=webview');
      final evaluator = JsInterpreterEvaluator(
        webView: webView,
        browserAwaitHost: hostOnly,
        cookieStore: InMemoryCookieStore(),
      );

      final result = await evaluator.evaluate(
        '(async () => {'
        '  await java.startBrowserAwait("$_sourceUrl/verify", "验证");'
        '  return "ok";'
        '})()',
        context: const RuleContext(baseUrl: _sourceUrl, sourceUrl: _sourceUrl),
      );

      expect(result.values, <String>['ok']);
      expect(hostOnly.openCalls, 1);
      expect(webView.openCalls, 0);
    });

    test('只注入 browserAwaitHost（无 webView）时 JS 桥仍可用', () async {
      final hostOnly = _HostOnly(cookieHeader: 'token=host');
      final evaluator = JsInterpreterEvaluator(
        browserAwaitHost: hostOnly,
        cookieStore: InMemoryCookieStore(),
      );

      final result = await evaluator.evaluate(
        '(async () => {'
        '  await java.startBrowserAwait("$_sourceUrl/verify", "验证");'
        '  return "ok";'
        '})()',
        context: const RuleContext(baseUrl: _sourceUrl, sourceUrl: _sourceUrl),
      );

      expect(result.values, <String>['ok']);
      expect(hostOnly.openCalls, 1);
    });

    test('browserAwaitHost 声明平台不支持时仍得到 E_CAPABILITY_UNSUPPORTED', () async {
      final hostOnly = _HostOnly(supports: false);
      final evaluator = JsInterpreterEvaluator(browserAwaitHost: hostOnly);

      final result = await evaluator.evaluate(
        '(async () => {'
        '  try {'
        '    await java.startBrowserAwait("$_sourceUrl/verify", "验证");'
        '    return "resolved";'
        '  } catch (e) {'
        '    return "err:" + e.code;'
        '  }'
        '})()',
        context: const RuleContext(baseUrl: _sourceUrl, sourceUrl: _sourceUrl),
      );

      expect(result.values, <String>[
        'err:${RuleDiagnosticCode.capabilityUnsupported}',
      ]);
      expect(hostOnly.openCalls, 0);
    });
  });
}
