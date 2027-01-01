import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/presentation/source_login_link.dart';

const MethodChannel _channel = MethodChannel('legado/source_login_link');

const String _openedText = '已交给外部浏览器打开；登录状态不会自动同步。';
const String _unsupportedText = '当前平台不支持外部登录页。';

BookSource _source({
  String bookSourceUrl = 'https://www.example.com/',
  String? loginUrl,
}) => BookSource(bookSourceUrl: bookSourceUrl, loginUrl: loginUrl);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 模拟原生外部登录页通道；用例结束卸载 handler，避免影响其它用例。
  void mockChannel(Future<Object?> Function(MethodCall call) handler) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, handler);
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  }

  void usePlatform(TargetPlatform platform) {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
  }

  test('android 下同源 https 书源返回链接，并把地址交给外部浏览器打开', () async {
    usePlatform(TargetPlatform.android);
    final calls = <MethodCall>[];
    mockChannel((call) async {
      calls.add(call);
      return true;
    });

    final link = SourceLoginLink.fromSource(
      _source(loginUrl: 'https://www.example.com/login'),
    );

    expect(link, isNotNull);
    expect(link!.sourceUrl, 'https://www.example.com/');
    expect(link.url, 'https://www.example.com/login');
    expect(link.toString(), 'SourceLoginLink([redacted])');
    expect(await link.open(), _openedText);
    expect(calls, hasLength(1));
    expect(calls.single.method, 'open');
    expect(calls.single.arguments, <String, Object?>{
      'sourceUrl': 'https://www.example.com/',
      'url': 'https://www.example.com/login',
    });
  });

  test('android 下通道返回 false 或抛异常时给出脱敏失败文案', () async {
    usePlatform(TargetPlatform.android);

    mockChannel((call) async => false);
    final refused = SourceLoginLink.fromSource(
      _source(loginUrl: 'https://www.example.com/login'),
    );
    expect(await refused!.open(), '无法打开登录页，请检查是否已安装浏览器。');

    mockChannel((call) async => throw PlatformException(code: 'blocked'));
    expect(await refused.open(), '登录页未能打开，可能被安全检查拦截或没有可用浏览器。');
  });

  test('linux 下能力门禁关闭：不返回链接', () {
    usePlatform(TargetPlatform.linux);
    expect(
      SourceLoginLink.fromSource(
        _source(loginUrl: 'https://www.example.com/login'),
      ),
      isNull,
    );
  });

  test('切到不支持的平台后 open() 返回不支持文案', () async {
    usePlatform(TargetPlatform.android);
    final link = SourceLoginLink.fromSource(
      _source(loginUrl: 'https://www.example.com/login'),
    );
    expect(link, isNotNull);

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(await link!.open(), _unsupportedText);
  });
}
