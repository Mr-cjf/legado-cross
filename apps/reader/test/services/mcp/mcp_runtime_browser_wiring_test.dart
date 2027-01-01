import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/services/browser/browser_service.dart';

class _NoopBrowserController extends BrowserPageController {
  @override
  Future<void> loadUrl(String url) async {}

  @override
  Future<Object?> evaluateJavascript(String js) async => null;
}

void main() {
  test('AppRuntime.create 装配 BrowserService，close 时释放', () async {
    final temp = await Directory.systemTemp.createTemp(
      'legado_mcp_browser_runtime_',
    );
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final runtime = await AppRuntime.create(
      dataDirectory: temp.path,
      platformOverride: AppRuntimePlatform.windowsX64,
    );
    final browser = runtime.services.browser;
    expect(browser, isNotNull);
    expect(browser!.isAttached, isFalse);
    expect(browser.aiPaused, isFalse);
    expect(runtime.services.draftService, isNotNull);

    await runtime.close();
    // AppRuntime.close → ServiceHost.close → AppServices.close 释放浏览器服务。
    expect(
      () => browser.attachController(_NoopBrowserController()),
      throwsA(
        isA<BrowserException>().having(
          (error) => error.code,
          'code',
          BrowserErrorCode.closed,
        ),
      ),
    );
  });
}
