import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';

import 'app_update_test_support.dart';

const MethodChannel updateChannel = MethodChannel('legado/app_update');

Matcher throwsUpdate(String message) => throwsA(
  isA<AppUpdateException>().having(
    (error) => error.message,
    'message',
    message,
  ),
);

Matcher throwsTransportKind(AppUpdateTransportErrorKind kind) => throwsA(
  isA<AppUpdateTransportException>().having(
    (error) => error.kind,
    'kind',
    kind,
  ),
);

TestDefaultBinaryMessenger get messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

String repeat(String unit, int count) =>
    List<String>.filled(count, unit).join();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final payload = utf8Bytes('legado-cross-windows-zip');
  final release = windowsReleaseFor(payload);

  late List<MethodCall> channelCalls;
  late Future<Object?> Function(MethodCall call) channelHandler;

  setUp(() {
    channelCalls = <MethodCall>[];
    channelHandler = (_) async => null;
    messenger.setMockMethodCallHandler(updateChannel, (call) async {
      channelCalls.add(call);
      return channelHandler(call);
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(updateChannel, null);
  });

  group('当前版本读取', () {
    test('读取并解析 currentVersion 返回的版本与构建号', () async {
      channelHandler = (call) async => <String, Object?>{
        'version': '1.0.1',
        'build': 2,
      };
      final service = AndroidAppUpdateService(transport: ScriptedTransport());

      final version = await service.currentVersion();

      expect(version.version, '1.0.1');
      expect(version.build, 2);
      expect(channelCalls.single.method, 'currentVersion');
      expect(channelCalls.single.arguments, isNull);
    });

    test('原生返回非法结构或失败时抛出中文错误', () async {
      final invalidResults = <Object?>[
        <String, Object?>{'version': '1.0', 'build': 2},
        <String, Object?>{'version': '1.0.1'},
        <String, Object?>{'version': '1.0.1', 'build': '2'},
        <String, Object?>{'version': '1.0.1', 'build': -1},
        <String, Object?>{'version': 101, 'build': 2},
        null,
        'raw',
      ];
      for (final result in invalidResults) {
        channelHandler = (_) async => result;
        final service = AndroidAppUpdateService(transport: ScriptedTransport());
        await expectLater(
          service.currentVersion(),
          throwsUpdate('无法读取当前版本信息'),
          reason: '$result',
        );
      }

      channelHandler = (_) async =>
          throw PlatformException(code: 'boom', message: 'raw');
      final failed = AndroidAppUpdateService(transport: ScriptedTransport());
      await expectLater(failed.currentVersion(), throwsUpdate('无法读取当前版本信息'));

      messenger.setMockMethodCallHandler(updateChannel, null);
      final missing = WindowsAppUpdateService(transport: ScriptedTransport());
      await expectLater(missing.currentVersion(), throwsUpdate('无法读取当前版本信息'));
    });
  });

  group('Android 安装权限设置', () {
    test('打开设置调用 openInstallSettings 无参并返回', () async {
      final service = AndroidAppUpdateService(transport: ScriptedTransport());
      await service.openInstallSettings();
      expect(channelCalls.single.method, 'openInstallSettings');
      expect(channelCalls.single.arguments, isNull);
    });

    test('打开设置失败时映射为中文提示', () async {
      channelHandler = (_) async => throw PlatformException(
        code: 'settingsUnavailable',
        message: 'raw settings failure',
      );
      final service = AndroidAppUpdateService(transport: ScriptedTransport());
      await expectLater(
        service.openInstallSettings(),
        throwsUpdate('无法打开安装权限设置，请稍后重试'),
      );

      messenger.setMockMethodCallHandler(updateChannel, null);
      await expectLater(
        service.openInstallSettings(),
        throwsUpdate('无法打开安装权限设置，请稍后重试'),
      );
    });
  });

  group('Windows 服务', () {
    test('platform 为 windows', () {
      final service = WindowsAppUpdateService(transport: ScriptedTransport());
      expect(service.platform, AppUpdatePlatform.windows);
    });

    test('openDownload 通过原生通道打开官方 ZIP 地址', () async {
      final service = WindowsAppUpdateService(transport: ScriptedTransport());

      await service.openDownload(release);

      expect(channelCalls.single.method, 'openDownload');
      expect(channelCalls.single.arguments, <String, Object?>{
        'url': release.url.toString(),
      });
    });

    test('openDownload 拒绝非法 release 且不调用原生', () async {
      final service = WindowsAppUpdateService(transport: ScriptedTransport());
      final androidUrl = AppRelease(
        version: release.version,
        tag: release.tag,
        url: Uri.parse(appUpdateAssetUrl(release.tag, androidAsset)),
        sizeBytes: release.sizeBytes,
        sha256: release.sha256,
      );

      await expectLater(
        service.openDownload(androidUrl),
        throwsUpdate('更新包信息无效'),
      );
      expect(channelCalls, isEmpty);
    });

    test('openDownload 失败时映射为中文提示', () async {
      channelHandler = (_) async => throw PlatformException(
        code: 'downloadUnavailable',
        message: 'raw open failure',
      );
      final service = WindowsAppUpdateService(transport: ScriptedTransport());
      await expectLater(
        service.openDownload(release),
        throwsUpdate('无法打开下载页面，请稍后重试'),
      );

      channelHandler = (_) async => throw PlatformException(code: 'unknown');
      await expectLater(
        service.openDownload(release),
        throwsUpdate('无法打开下载页面，请稍后重试'),
      );

      messenger.setMockMethodCallHandler(updateChannel, null);
      await expectLater(
        service.openDownload(release),
        throwsUpdate('无法打开下载页面，请稍后重试'),
      );
    });

    test('install 等价于打开官方下载页并返回 installerOpened', () async {
      final service = WindowsAppUpdateService(transport: ScriptedTransport());

      final status = await service.install(release);

      expect(status, AppInstallStatus.installerOpened);
      expect(channelCalls.single.method, 'openDownload');
    });

    test('Windows 不支持应用内下载与安装权限设置', () async {
      final service = WindowsAppUpdateService(transport: ScriptedTransport());
      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('Windows 版本请打开官方下载页面获取更新'),
      );
      await expectLater(
        service.openInstallSettings(),
        throwsUpdate('当前平台不支持安装权限设置'),
      );
      service.cancelDownload();
    });
  });

  group('createAppUpdateService', () {
    test('按当前平台返回生产实例或 null，构造不联网', () {
      final service = createAppUpdateService();
      if (Platform.isAndroid) {
        expect(service, isA<AndroidAppUpdateService>());
        expect(service!.platform, AppUpdatePlatform.android);
      } else if (Platform.isWindows) {
        expect(service, isA<WindowsAppUpdateService>());
        expect(service!.platform, AppUpdatePlatform.windows);
      } else {
        expect(service, isNull);
      }
    });
  });

  group('传输校验纯函数', () {
    test('release tag 合法性', () {
      final valid = <String>[
        'v1.0.1+2',
        'preview-2594e5c',
        '1',
        'A_b.c-d+e',
        repeat('a', 100),
      ];
      for (final tag in valid) {
        expect(isValidAppReleaseTag(tag), isTrue, reason: tag);
      }

      final invalid = <String>[
        '',
        repeat('a', 101),
        '-v1.0.1',
        '.v1.0.1',
        'v1..0',
        'v1.0.1/evil',
        'v1 0',
        '标签',
        'v1.0.1?x=1',
      ];
      for (final tag in invalid) {
        expect(isValidAppReleaseTag(tag), isFalse, reason: tag);
      }
    });

    test('三段版本与 SHA-256 格式', () {
      expect(isValidAppVersionTriple('1.0.0'), isTrue);
      expect(isValidAppVersionTriple('10.20.30'), isTrue);
      for (final bad in <String>[
        '1.0',
        '1.0.0.0',
        'v1.0.0',
        ' 1.0.0',
        '1.0.0 ',
        'a.b.c',
        '',
      ]) {
        expect(isValidAppVersionTriple(bad), isFalse, reason: bad);
      }
      expect(isLowerHexSha256(repeat('a', 64)), isTrue);
      expect(isLowerHexSha256(repeat('A', 64)), isFalse);
      expect(isHexSha256(repeat('A', 64)), isTrue);
      expect(isLowerHexSha256(repeat('a', 63)), isFalse);
    });

    test('官方资产地址与元数据地址白名单', () {
      final apkUrl = Uri.parse(appUpdateAssetUrl('v1.0.1+2', androidAsset));
      final zipUrl = Uri.parse(appUpdateAssetUrl('v1.0.1+2', windowsAsset));
      final sumsUrl = Uri.parse(appUpdateAssetUrl('v1.0.1+2', sumsAsset));

      expect(
        isOfficialAppUpdateAssetUri(apkUrl, 'v1.0.1+2', androidAsset),
        isTrue,
      );
      expect(
        isOfficialAppUpdateAssetUri(apkUrl, 'v1.0.2', androidAsset),
        isFalse,
      );
      expect(isAllowedAppUpdateDownloadStartUri(apkUrl), isTrue);
      expect(isAllowedAppUpdateDownloadStartUri(zipUrl), isTrue);
      expect(isAllowedAppUpdateDownloadStartUri(sumsUrl), isFalse);
      expect(
        isAllowedAppUpdateDownloadStartUri(
          Uri.parse(
            'https://github.com/Mr-cjf/legado-cross/releases/download/bad..tag/$androidAsset',
          ),
        ),
        isFalse,
      );

      expect(isAllowedAppUpdateMetadataUri(appUpdateReleasesUri), isTrue);
      expect(
        isAllowedAppUpdateMetadataUri(appUpdatePreviewFallbackUri),
        isTrue,
      );
      expect(isAllowedAppUpdateMetadataUri(sumsUrl), isTrue);
      expect(isAllowedAppUpdateMetadataUri(apkUrl), isFalse);
      expect(
        isAllowedAppUpdateMetadataUri(
          Uri.parse('https://evil.example/releases'),
        ),
        isFalse,
      );
    });

    test('下载重定向仅允许官方 HTTPS assets hosts（允许查询串）', () {
      for (final host in appUpdateDownloadRedirectHosts) {
        expect(
          isAllowedAppUpdateDownloadRedirectUri(
            Uri.parse('https://$host/path/file.apk?X-Amz-Signature=abc'),
          ),
          isTrue,
          reason: host,
        );
        expect(
          isAllowedAppUpdateDownloadRedirectUri(Uri.parse('http://$host/file')),
          isFalse,
          reason: '$host http',
        );
        expect(
          isAllowedAppUpdateDownloadRedirectUri(
            Uri.parse('https://user@$host/file'),
          ),
          isFalse,
          reason: '$host userinfo',
        );
        expect(
          isAllowedAppUpdateDownloadRedirectUri(
            Uri.parse('https://$host/file#frag'),
          ),
          isFalse,
          reason: '$host fragment',
        );
        expect(
          isAllowedAppUpdateDownloadRedirectUri(
            Uri.parse('https://$host:8443/file'),
          ),
          isFalse,
          reason: '$host port',
        );
      }
      expect(
        isAllowedAppUpdateDownloadRedirectUri(
          Uri.parse(
            'https://evil.example/release-assets.githubusercontent.com',
          ),
        ),
        isFalse,
      );
      expect(
        isAllowedAppUpdateDownloadRedirectUri(
          Uri.parse(
            'https://release-assets.githubusercontent.com.evil.example/file',
          ),
        ),
        isFalse,
      );
    });

    test('HttpAppUpdateTransport 构造参数校验', () {
      expect(
        () => HttpAppUpdateTransport(metadataTimeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => HttpAppUpdateTransport(downloadHeadersTimeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => HttpAppUpdateTransport(maxMetadataBytes: 0),
        throwsArgumentError,
      );
      expect(
        () => HttpAppUpdateTransport(
          maxMetadataBytes: appUpdateMaxMetadataBytes + 1,
        ),
        throwsArgumentError,
      );
      expect(
        () => HttpAppUpdateTransport(maxDownloadRedirects: -1),
        throwsArgumentError,
      );
      expect(HttpAppUpdateTransport(), isA<AppUpdateTransport>());
    });

    test('默认传输实现拒绝未在白名单中的地址且不发起网络请求', () async {
      final transport = HttpAppUpdateTransport();
      await expectLater(
        transport.fetchMetadata(Uri.parse('https://evil.example/releases')),
        throwsTransportKind(AppUpdateTransportErrorKind.protocol),
      );
      await expectLater(
        transport.fetchMetadata(
          Uri.parse(appUpdateAssetUrl('v1.0.1+2', androidAsset)),
        ),
        throwsTransportKind(AppUpdateTransportErrorKind.protocol),
      );
      await expectLater(
        transport.openDownload(Uri.parse('https://evil.example/$androidAsset')),
        throwsTransportKind(AppUpdateTransportErrorKind.protocol),
      );
      await expectLater(
        transport.openDownload(
          Uri.parse(appUpdateAssetUrl('v1.0.1+2', sumsAsset)),
        ),
        throwsTransportKind(AppUpdateTransportErrorKind.protocol),
      );
      await expectLater(
        transport.openDownload(
          Uri.parse(
            'https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.1+2/$androidAsset?x=1',
          ),
        ),
        throwsTransportKind(AppUpdateTransportErrorKind.protocol),
      );
    });
  });
}
