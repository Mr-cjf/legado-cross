/// 「浏览器」tab 核心 widget 测试：默认 AI 开关关、交给 DSH 入队、不支持平台占位。
///
/// 全程离线：不创建真实 InAppWebView（注入假视图与假页面控制器），不联网、
/// 不调用模型。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/browser_webview.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/platform/platform_capabilities.dart';
import 'package:legado_cross/core/platform/platform_id.dart';
import 'package:legado_cross/features/reader/presentation/browser/browser_tab.dart';
import 'package:legado_cross/services/browser/browser_service.dart';
import 'package:material_ui/material_ui.dart';

const String _pageUrl = 'https://www.mohai-books.example/';
const String _pageTitle = '墨海书城 · 免费小说阅读';

const String _snapshotJson =
    '{"url":"$_pageUrl","title":"$_pageTitle","readyState":"complete",'
    '"text":"示例正文","forms":[],"links":[]}';

/// 不依赖平台通道的页面控制器：快照直接返回固定 JSON。
class _FakeController extends BrowserWebViewController {
  _FakeController(CookieStore store) : super(cookieStore: store);

  int loadCalls = 0;

  @override
  Future<void> loadUrl(String rawUrl) async {
    loadCalls++;
    reportLoadStarted(rawUrl);
    reportLoadStop(rawUrl, pageTitle: _pageTitle);
  }

  @override
  Future<Object?> evaluateJavascript(String js) async => _snapshotJson;
}

PlatformCapabilities _supportedCaps() =>
    PlatformCapabilities.forPlatform(PlatformId.windows);

Widget _host({
  required BrowserService browser,
  required CookieStore store,
  required BrowserWebViewController controller,
  PlatformCapabilities? capabilities,
}) {
  return MaterialApp(
    home: Scaffold(
      body: BrowserTab(
        browser: browser,
        cookieStore: store,
        capabilities: capabilities ?? _supportedCaps(),
        controller: controller,
        browserViewBuilder: (context, controller) => const SizedBox.shrink(),
      ),
    ),
  );
}

void main() {
  group('normalizeBrowserAddress', () {
    test('缺协议补 https://，保留 http/https 原协议', () {
      expect(
        normalizeBrowserAddress('example.com/book'),
        'https://example.com/book',
      );
      expect(
        normalizeBrowserAddress('http://example.org/a'),
        'http://example.org/a',
      );
      expect(normalizeBrowserAddress('example.com'), 'https://example.com');
    });

    test('非 http/https 与空输入内联报错', () {
      expect(
        () => normalizeBrowserAddress('ftp://www.mohai-books.example/'),
        throwsA(isA<BrowserAddressException>()),
      );
      expect(
        () => normalizeBrowserAddress(''),
        throwsA(isA<BrowserAddressException>()),
      );
      expect(
        () => normalizeBrowserAddress('javascript:alert(1)'),
        throwsA(isA<BrowserAddressException>()),
      );
    });
  });

  testWidgets('默认 AI 开关关：takeOver 生效，开关与已加载页可见', (tester) async {
    final store = InMemoryCookieStore();
    final controller = _FakeController(store);
    final browser = BrowserService();
    addTearDown(() {
      browser.dispose();
      controller.dispose();
    });

    await tester.pumpWidget(
      _host(browser: browser, store: store, controller: controller),
    );
    controller.reportLoadStop(_pageUrl, pageTitle: _pageTitle);
    await tester.pump();

    // 默认关：BrowserService 处于接管态（AI 操作以 aiPaused 被拒）。
    expect(browser.aiPaused, isTrue);
    final toggle = tester.widget<Switch>(
      find.byKey(const ValueKey<String>('browser-ai-switch')),
    );
    expect(toggle.value, isFalse);

    // 已加载：页面标题显示，主按钮可用。
    expect(find.text(_pageTitle), findsOneWidget);
    final handoff = tester.widget<FilledButton>(
      find.byKey(const ValueKey<String>('browser-handoff')),
    );
    expect(handoff.onPressed, isNotNull);

    // 开关打开 → resumeAi。
    await tester.tap(find.byKey(const ValueKey<String>('browser-ai-switch')));
    await tester.pump();
    expect(browser.aiPaused, isFalse);
  });

  testWidgets('点击「交给 DSH 生成书源」：取快照入队并显示 SnackBar', (tester) async {
    final store = InMemoryCookieStore();
    final controller = _FakeController(store);
    final browser = BrowserService();
    addTearDown(() {
      browser.dispose();
      controller.dispose();
    });

    await tester.pumpWidget(
      _host(browser: browser, store: store, controller: controller),
    );
    controller.reportLoadStop(_pageUrl, pageTitle: _pageTitle);
    await tester.pump();

    expect(browser.listPendingRequests(), isEmpty);
    await tester.tap(find.byKey(const ValueKey<String>('browser-handoff')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final requests = browser.listPendingRequests();
    expect(requests, hasLength(1));
    expect(requests.single.kind, PendingBrowserRequestKind.makeSource);
    expect(requests.single.url, _pageUrl);
    expect(requests.single.title, _pageTitle);
    expect(requests.single.text, '示例正文');
    expect(
      find.text('已交给 DSH，在 AI 助手里让它读取浏览器请求'),
      findsOneWidget,
    );
    // 待办胶囊出现。
    expect(find.byKey(const ValueKey<String>('browser-queue-chip')), findsOneWidget);

    // 让 SnackBar 计时器结束，避免测试结束时仍有挂起的 Timer。
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('不支持平台（Linux planned）显示占位提示', (tester) async {
    final store = InMemoryCookieStore();
    final controller = _FakeController(store);
    final browser = BrowserService();
    addTearDown(() {
      browser.dispose();
      controller.dispose();
    });

    await tester.pumpWidget(
      _host(
        browser: browser,
        store: store,
        controller: controller,
        capabilities: PlatformCapabilities.forPlatform(PlatformId.linux),
      ),
    );

    expect(
      find.byKey(const ValueKey<String>('browser-unsupported-platform')),
      findsOneWidget,
    );
    expect(find.text('当前平台暂不支持内嵌浏览器'), findsOneWidget);
    // 未接入控制器、未改接待办。
    expect(browser.isAttached, isFalse);
    expect(browser.listPendingRequests(), isEmpty);
  });
}
