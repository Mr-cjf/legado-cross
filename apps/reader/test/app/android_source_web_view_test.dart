import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/android_source_web_view.dart';

void main() {
  void usePlatform(TargetPlatform platform) {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
  }

  test('android 下 isSupported 与 supportsBrowserAwait 为 true', () {
    usePlatform(TargetPlatform.android);
    final view = AndroidSourceWebView();
    expect(view.isSupported, isTrue);
    expect(view.supportsBrowserAwait, isTrue);
  });

  test('非 android 平台 isSupported 为 false', () {
    for (final platform in const <TargetPlatform>[
      TargetPlatform.linux,
      TargetPlatform.windows,
      TargetPlatform.macOS,
      TargetPlatform.iOS,
    ]) {
      usePlatform(platform);
      final view = AndroidSourceWebView();
      expect(view.isSupported, isFalse, reason: '$platform 不支持书源 WebView');
      expect(view.supportsBrowserAwait, isFalse, reason: '$platform 不支持浏览器人机验证');
    }
  });
}
