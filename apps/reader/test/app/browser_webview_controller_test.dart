/// `BrowserWebViewController` 纯状态逻辑测试（不创建 InAppWebView、不联网）：
/// 加载成功/失败状态机、失败后忽略 onLoadStop、快照解析。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/browser_webview.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';

class _SnapshotController extends BrowserWebViewController {
  _SnapshotController() : super(cookieStore: InMemoryCookieStore());

  String? lastEvaluated;

  @override
  Future<Object?> evaluateJavascript(String js) async {
    lastEvaluated = js;
    return '{"url":"https://www.mohai-books.example/","title":"墨海书城",'
        '"readyState":"complete","text":"示例正文","forms":[],"links":[]}';
  }
}

void main() {
  test('加载成功：onLoadStop 进入 loaded 且可交给 DSH', () {
    final controller = _SnapshotController();
    addTearDown(controller.dispose);

    controller.reportLoadStarted('https://www.mohai-books.example/');
    expect(controller.phase, BrowserLoadPhase.loading);

    controller.reportLoadStop(
      'https://www.mohai-books.example/',
      pageTitle: '墨海书城 · 免费小说阅读',
    );
    expect(controller.phase, BrowserLoadPhase.loaded);
    expect(controller.canHandoff, isTrue);
    expect(controller.title, '墨海书城 · 免费小说阅读');
    expect(controller.failure, isNull);
  });

  test('收到主文档错误后 onLoadStop 不再把页面置为成功', () {
    final controller = _SnapshotController();
    addTearDown(controller.dispose);

    controller.reportLoadStarted('https://fail.example.com/');
    controller.reportLoadFailed(
      const BrowserLoadFailure(
        url: 'https://fail.example.com/',
        code: 'ERR_NAME_NOT_RESOLVED',
        description: 'name not resolved',
      ),
    );
    expect(controller.phase, BrowserLoadPhase.failed);
    expect(controller.canHandoff, isFalse);
    expect(controller.failure?.detail, 'ERR_NAME_NOT_RESOLVED · fail.example.com');

    // 平台在错误页后仍可能回调 onLoadStop：必须被忽略。
    controller.reportLoadStop('https://fail.example.com/');
    expect(controller.phase, BrowserLoadPhase.failed);
    expect(controller.canHandoff, isFalse);
  });

  test('HTTP >= 400 失败详情展示 HTTP 状态码', () {
    final controller = _SnapshotController();
    addTearDown(controller.dispose);

    controller.reportLoadFailed(
      const BrowserLoadFailure(
        url: 'https://www.mohai-books.example/404',
        code: 'HTTP 404',
        httpStatusCode: 404,
      ),
    );
    expect(controller.failure?.detail, 'HTTP 404 · www.mohai-books.example');
  });

  test('snapshot 执行 SNAPSHOT_JS 并解析为 BrowserSnapshot', () async {
    final controller = _SnapshotController();
    addTearDown(controller.dispose);
    controller.reportLoadStop(
      'https://www.mohai-books.example/',
      pageTitle: '墨海书城',
    );

    final snapshot = await controller.snapshot();
    expect(controller.lastEvaluated, contains('document.title'));
    expect(snapshot.url, 'https://www.mohai-books.example/');
    expect(snapshot.title, '墨海书城');
    expect(snapshot.text, '示例正文');
    expect(snapshot.forms, isEmpty);
    expect(snapshot.links, isEmpty);
  });
}
