import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';

import 'app_update_test_support.dart';

const MethodChannel updateChannel = MethodChannel('legado/app_update');

Matcher throwsUpdate(String message) => throwsA(
  isA<AppUpdateException>().having((error) => error.message, 'message', message),
);

Matcher throwsTransportKind(AppUpdateTransportErrorKind kind) => throwsA(
  isA<AppUpdateTransportException>().having((error) => error.kind, 'kind', kind),
);

TestDefaultBinaryMessenger get messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

String repeat(String unit, int count) => List<String>.filled(count, unit).join();

/// 默认让静态清单源不可用（404）：这些用例聚焦平台服务与 API / preview 路径。
ScriptedTransport testTransport({Map<String, Object>? metadata}) {
  final transport = ScriptedTransport(metadata: metadata);
  transport.setMetadataJson(appUpdateReleasesManifestUri, '', statusCode: 404);
  return transport;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late List<MethodCall> channelCalls;
  late Future<Object?> Function(MethodCall call) channelHandler;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('legado_app_update_plat_');
    channelCalls = <MethodCall>[];
    channelHandler = (_) async => null;
    messenger.setMockMethodCallHandler(updateChannel, (call) async {
      channelCalls.add(call);
      return channelHandler(call);
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(updateChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('当前版本读取', () {
    test('Android/Windows 读取并解析 currentVersion 返回的版本与构建号', () async {
      channelHandler = (call) async => <String, Object?>{
        'version': '1.0.1',
        'build': 2,
      };
      for (final service in <AppUpdateService>[
        AndroidAppUpdateService(transport: testTransport()),
        WindowsAppUpdateService(transport: testTransport()),
      ]) {
        channelCalls.clear();
        final version = await service.currentVersion();
        expect(version.version, '1.0.1');
        expect(version.build, 2);
        expect(channelCalls.single.method, 'currentVersion');
        expect(channelCalls.single.arguments, isNull);
      }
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
        final service = AndroidAppUpdateService(transport: testTransport());
        await expectLater(
          service.currentVersion(),
          throwsUpdate('无法读取当前版本信息'),
          reason: '$result',
        );
      }

      channelHandler = (_) async =>
          throw PlatformException(code: 'boom', message: 'raw');
      final failed = AndroidAppUpdateService(transport: testTransport());
      await expectLater(
        failed.currentVersion(),
        throwsUpdate('无法读取当前版本信息'),
      );

      messenger.setMockMethodCallHandler(updateChannel, null);
      final missing = WindowsAppUpdateService(transport: testTransport());
      await expectLater(
        missing.currentVersion(),
        throwsUpdate('无法读取当前版本信息'),
      );
    });

    test('桌面端版本读取：注入提供者生效，默认读取失败映射为中文错误', () async {
      final injected = createAppUpdateService(
        platform: AppUpdatePlatform.macos,
        currentVersionProvider: () async => const AppVersion('2.3.4', 7),
      )!;
      final version = await injected.currentVersion();
      expect(version.version, '2.3.4');
      expect(version.build, 7);

      final fallback = createAppUpdateService(
        platform: AppUpdatePlatform.linux,
        currentVersionProvider: () async =>
            throw const DesktopUpdateException('boom'),
      )!;
      await expectLater(
        fallback.currentVersion(),
        throwsUpdate('无法读取当前版本信息'),
      );
    });

    test('iOS 读取并解析 currentVersion 字符串（shortVersion+build）', () async {
      channelHandler = (call) async => '1.0.1+2';
      final service = IosAppUpdateService(transport: testTransport());
      final version = await service.currentVersion();
      expect(version.version, '1.0.1');
      expect(version.build, 2);
      expect(channelCalls.single.method, 'currentVersion');
      expect(channelCalls.single.arguments, isNull);

      channelHandler = (_) async => '1.0.1';
      final noBuild = await service.currentVersion();
      expect(noBuild.version, '1.0.1');
      expect(noBuild.build, isNull);
    });

    test('iOS 版本字符串非法或读取失败时抛出中文错误', () async {
      final service = IosAppUpdateService(transport: testTransport());
      final invalid = <Object?>[
        '1.0+2',
        '1.0.1+',
        '1.0.1+x',
        '1.0.1+-1',
        'v1.0.1+2',
        '',
        42,
        null,
        <String, Object?>{'version': '1.0.1', 'build': 2},
      ];
      for (final result in invalid) {
        channelHandler = (_) async => result;
        await expectLater(
          service.currentVersion(),
          throwsUpdate('无法读取当前版本信息'),
          reason: '$result',
        );
      }

      channelHandler = (_) async =>
          throw PlatformException(code: 'boom', message: 'raw');
      await expectLater(
        service.currentVersion(),
        throwsUpdate('无法读取当前版本信息'),
      );

      messenger.setMockMethodCallHandler(updateChannel, null);
      await expectLater(
        service.currentVersion(),
        throwsUpdate('无法读取当前版本信息'),
      );
    });
  });

  group('Android 安装权限设置', () {
    test('打开设置调用 openInstallSettings 无参并返回', () async {
      final service = AndroidAppUpdateService(transport: testTransport());
      await service.openInstallSettings();
      expect(channelCalls.single.method, 'openInstallSettings');
      expect(channelCalls.single.arguments, isNull);
    });

    test('打开设置失败时映射为中文提示', () async {
      channelHandler = (_) async => throw PlatformException(
        code: 'settingsUnavailable',
        message: 'raw settings failure',
      );
      final service = AndroidAppUpdateService(transport: testTransport());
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

  group('Windows 服务 · 除安装按钮外的原生能力', () {
    final payload = utf8Bytes('legado-cross-windows-zip');
    final release = windowsReleaseFor(payload);

    test('platform 为 windows', () {
      final service = WindowsAppUpdateService(transport: testTransport());
      expect(service.platform, AppUpdatePlatform.windows);
    });

    test('openDownload 通过原生通道打开官方 ZIP 地址', () async {
      var openerCalled = false;
      final service = WindowsAppUpdateService(
        transport: testTransport(),
        uriOpener: (uri) async => openerCalled = true,
      );

      await service.openDownload(release);

      expect(channelCalls.single.method, 'openDownload');
      expect(channelCalls.single.arguments, <String, Object?>{
        'url': release.url.toString(),
      });
      expect(openerCalled, isFalse);
    });

    test('openDownload 渠道错误映射为中文提示', () async {
      channelHandler = (_) async => throw PlatformException(
        code: 'downloadUnavailable',
        message: 'raw open failure',
      );
      final service = WindowsAppUpdateService(transport: testTransport());
      await expectLater(
        service.openDownload(release),
        throwsUpdate('无法打开下载页面，请稍后重试'),
      );

      channelHandler = (_) async => throw PlatformException(code: 'unknown');
      await expectLater(
        service.openDownload(release),
        throwsUpdate('无法打开下载页面，请稍后重试'),
      );
    });

    test('openDownload 原生通道不可用时退回系统浏览器兜底', () async {
      final opened = <Uri>[];
      messenger.setMockMethodCallHandler(updateChannel, null);
      final service = WindowsAppUpdateService(
        transport: testTransport(),
        uriOpener: (uri) async => opened.add(uri),
      );

      await service.openDownload(release);

      expect(opened, <Uri>[release.url]);
    });

    test('openDownload 拒绝非法 release 且不调用原生与兜底', () async {
      var openerCalled = false;
      final service = WindowsAppUpdateService(
        transport: testTransport(),
        uriOpener: (uri) async => openerCalled = true,
      );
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
      expect(openerCalled, isFalse);
    });

    test('openReleasePage 复用原生通道；未实现时退回系统浏览器', () async {
      final service = WindowsAppUpdateService(
        transport: testTransport(),
        uriOpener: (uri) async => fail('原生通道成功时不应走兜底'),
      );

      await service.openReleasePage(release);

      expect(channelCalls.single.method, 'openReleasePage');
      expect(channelCalls.single.arguments, <String, Object?>{
        'url': appUpdateReleasePageUri(release.tag).toString(),
      });
    });

    test('openReleasePage 渠道错误映射为中文提示', () async {
      channelHandler = (_) async =>
          throw PlatformException(code: 'invalidUrl', message: 'raw');
      final service = WindowsAppUpdateService(
        transport: testTransport(),
        uriOpener: (uri) async => fail('渠道报错不应走兜底'),
      );
      await expectLater(
        service.openReleasePage(release),
        throwsUpdate('无法打开发布页面，请稍后重试'),
      );

      channelHandler = (_) async =>
          throw PlatformException(code: 'openFailed', message: 'raw');
      await expectLater(
        service.openReleasePage(release),
        throwsUpdate('无法打开发布页面，请稍后重试'),
      );
    });

    test('openReleasePage 原生未实现时退回系统浏览器', () async {
      final opened = <Uri>[];
      messenger.setMockMethodCallHandler(updateChannel, null);
      final service = WindowsAppUpdateService(
        transport: testTransport(),
        uriOpener: (uri) async => opened.add(uri),
      );

      await service.openReleasePage(release);

      expect(opened, <Uri>[appUpdateReleasePageUri(release.tag)]);
    });

    test('openReleasePage 拒绝非法 tag 且不调用原生', () async {
      final service = WindowsAppUpdateService(transport: testTransport());
      final invalid = AppRelease.externalReleasePage(
        version: const AppVersion('1.0.1', 2),
        tag: 'bad..tag',
      );
      await expectLater(
        service.openReleasePage(invalid),
        throwsUpdate('更新包信息无效'),
      );
      expect(channelCalls, isEmpty);
    });

    test('Windows 不支持安装权限设置', () async {
      final service = WindowsAppUpdateService(transport: testTransport());
      await expectLater(
        service.openInstallSettings(),
        throwsUpdate('当前平台不支持安装权限设置'),
      );
    });
  });

  group('macOS / Linux 服务', () {
    final payload = utf8Bytes('legado-cross-desktop');
    final macosRelease = macosReleaseFor(payload);
    final linuxRelease = linuxReleaseFor(payload);

    test('platform 与资产能力矩阵', () {
      final macos = createAppUpdateService(
        platform: AppUpdatePlatform.macos,
        supportDirectoryProvider: () async => tempDir,
      )!;
      final linux = createAppUpdateService(
        platform: AppUpdatePlatform.linux,
        supportDirectoryProvider: () async => tempDir,
      )!;
      expect(macos, isA<DesktopAppUpdateService>());
      expect(macos.platform, AppUpdatePlatform.macos);
      expect(linux, isA<DesktopAppUpdateService>());
      expect(linux.platform, AppUpdatePlatform.linux);
      expect(AppUpdatePlatform.macos.assetName, macosAsset);
      expect(AppUpdatePlatform.linux.assetName, linuxAsset);
      expect(AppUpdatePlatform.macos.hasInAppAsset, isTrue);
      expect(AppUpdatePlatform.linux.hasInAppAsset, isTrue);
    });

    test('openReleasePage 经系统命令机制打开官方发布页', () async {
      final opened = <Uri>[];
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.macos,
        supportDirectoryProvider: () async => tempDir,
        uriOpener: (uri) async => opened.add(uri),
      )! as DesktopAppUpdateService;
      await service.openReleasePage(macosRelease);
      expect(opened, <Uri>[appUpdateReleasePageUri(macosRelease.tag)]);

      final openedLinux = <Uri>[];
      final linux = createAppUpdateService(
        platform: AppUpdatePlatform.linux,
        supportDirectoryProvider: () async => tempDir,
        uriOpener: (uri) async => openedLinux.add(uri),
      )! as DesktopAppUpdateService;
      await linux.openReleasePage(linuxRelease);
      expect(openedLinux, <Uri>[appUpdateReleasePageUri(linuxRelease.tag)]);
    });

    test('openDownload 委托系统机制打开官方发布页', () async {
      final opened = <Uri>[];
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.linux,
        supportDirectoryProvider: () async => tempDir,
        uriOpener: (uri) async => opened.add(uri),
      )!;
      await service.openDownload(linuxRelease);
      expect(opened, <Uri>[appUpdateReleasePageUri(linuxRelease.tag)]);
    });

    test('系统打开命令失败时映射为中文提示', () async {
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.macos,
        supportDirectoryProvider: () async => tempDir,
        uriOpener: (uri) async => throw StateError('raw'),
      )! as DesktopAppUpdateService;
      await expectLater(
        service.openReleasePage(macosRelease),
        throwsUpdate('无法打开发布页面，请稍后重试'),
      );
      await expectLater(
        service.openDownload(macosRelease),
        throwsUpdate('无法打开发布页面，请稍后重试'),
      );
    });

    test('openDownload / openReleasePage 拒绝非法 release', () async {
      final opened = <Uri>[];
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.linux,
        supportDirectoryProvider: () async => tempDir,
        uriOpener: (uri) async => opened.add(uri),
      )! as DesktopAppUpdateService;
      final wrongAsset = AppRelease(
        version: linuxRelease.version,
        tag: linuxRelease.tag,
        url: Uri.parse(appUpdateAssetUrl(linuxRelease.tag, windowsAsset)),
        sizeBytes: linuxRelease.sizeBytes,
        sha256: linuxRelease.sha256,
      );
      await expectLater(
        service.openDownload(wrongAsset),
        throwsUpdate('更新包信息无效'),
      );
      await expectLater(
        service.openReleasePage(
          AppRelease.externalReleasePage(
            version: const AppVersion('1.0.1', 2),
            tag: 'bad..tag',
          ),
        ),
        throwsUpdate('更新包信息无效'),
      );
      expect(opened, isEmpty);
    });

    test('非 macOS/Linux 平台构造 DesktopAppUpdateService 抛 ArgumentError', () {
      expect(
        () => DesktopAppUpdateService(platform: AppUpdatePlatform.android),
        throwsArgumentError,
      );
      expect(
        () => DesktopAppUpdateService(platform: AppUpdatePlatform.windows),
        throwsArgumentError,
      );
    });
  });

  group('iOS 服务', () {
    final expectedRelease = AppRelease.externalReleasePage(
      version: const AppVersion('1.0.2', null),
      tag: 'preview-1234abc',
    );

    String iosMetadataBody({String tag = 'preview-1234abc', String version = '1.0.2'}) =>
        jsonEncode(<Object?>[
          releaseJson(
            tag: tag,
            body: '<!-- legado-cross-version: $version -->',
            prerelease: true,
            assets: const <Object?>[],
          ),
        ]);

    test('platform 为 ios 且无应用内资产', () {
      final service = IosAppUpdateService(transport: testTransport());
      expect(service.platform, AppUpdatePlatform.ios);
      expect(AppUpdatePlatform.ios.assetName, isNull);
      expect(AppUpdatePlatform.ios.hasInAppAsset, isFalse);
      expect(expectedRelease.hasDownloadAsset, isFalse);
      expect(expectedRelease.sizeBytes, 0);
      expect(expectedRelease.sha256, isEmpty);
    });

    test('检查更新：仅版本标记 + 官方预览 tag，无资产要求', () async {
      final transport = testTransport();
      transport.setMetadataJson(appUpdateReleasesUri, iosMetadataBody());
      final service = IosAppUpdateService(transport: transport);

      final release = await service.check(const AppVersion('1.0.1', 2));

      expect(release, expectedRelease);
      expect(release!.hasDownloadAsset, isFalse);
      expect(release.url, appUpdateReleasePageUri('preview-1234abc'));
      expect(transport.metadataCalls, <Uri>[
        appUpdateReleasesManifestUri,
        appUpdateReleasesUri,
      ]);
    });

    test('检查更新：无更高版本时返回 null', () async {
      final transport = testTransport();
      transport.setMetadataJson(appUpdateReleasesUri, iosMetadataBody());
      final service = IosAppUpdateService(transport: transport);
      expect(await service.check(const AppVersion('1.0.2', 2)), isNull);
    });

    test('检查更新：非预览 tag 或缺少版本标记时报错', () async {
      final transport = testTransport();
      transport.setMetadataJson(
        appUpdateReleasesUri,
        iosMetadataBody(tag: 'v1.0.2+2'),
      );
      final nonPreview = IosAppUpdateService(transport: transport);
      await expectLater(
        nonPreview.check(const AppVersion('1.0.1', 2)),
        throwsUpdate('新版本标签信息无效'),
      );

      final transport2 = testTransport();
      transport2.setMetadataJson(
        appUpdateReleasesUri,
        jsonEncode(<Object?>[
          releaseJson(
            tag: 'preview-1234abc',
            body: 'no marker here',
            prerelease: true,
            assets: const <Object?>[],
          ),
        ]),
      );
      final noMarker = IosAppUpdateService(transport: transport2);
      await expectLater(
        noMarker.check(const AppVersion('1.0.1', 2)),
        throwsUpdate('无法识别发布版本信息'),
      );
    });

    test('不支持应用内下载与安装', () async {
      final service = IosAppUpdateService(transport: testTransport());
      await expectLater(
        service.download(expectedRelease, onProgress: (_, _) {}),
        throwsUpdate('当前平台不支持应用内下载'),
      );
      await expectLater(
        service.install(expectedRelease),
        throwsUpdate('当前平台不支持应用内安装'),
      );
      await expectLater(
        service.openInstallSettings(),
        throwsUpdate('当前平台不支持安装权限设置'),
      );
      service.cancelDownload();
    });

    test('openReleasePage 经原生通道打开官方发布页', () async {
      final service = IosAppUpdateService(transport: testTransport());

      await service.openReleasePage(expectedRelease);

      expect(channelCalls.single.method, 'openReleasePage');
      expect(
        channelCalls.single.arguments,
        appUpdateReleasePageUri('preview-1234abc').toString(),
      );

      channelCalls.clear();
      await service.openDownload(expectedRelease);
      expect(channelCalls.single.method, 'openReleasePage');
    });

    test('openReleasePage 拒绝非预览 tag 或非官方地址且不调用原生', () async {
      final service = IosAppUpdateService(transport: testTransport());
      final nonPreview = AppRelease.externalReleasePage(
        version: const AppVersion('1.0.2', null),
        tag: 'v1.0.2+2',
      );
      await expectLater(
        service.openReleasePage(nonPreview),
        throwsUpdate('更新包信息无效'),
      );
      final wrongUrl = AppRelease(
        version: const AppVersion('1.0.2', null),
        tag: 'preview-1234abc',
        url: Uri.parse('https://evil.example/releases/tag/preview-1234abc'),
        sizeBytes: 0,
        sha256: '',
      );
      await expectLater(
        service.openReleasePage(wrongUrl),
        throwsUpdate('更新包信息无效'),
      );
      expect(channelCalls, isEmpty);
    });

    test('openReleasePage 渠道错误或不支持时映射为中文提示', () async {
      final service = IosAppUpdateService(transport: testTransport());
      for (final code in <String>['invalidUrl', 'openFailed', 'other']) {
        channelHandler = (_) async =>
            throw PlatformException(code: code, message: 'raw');
        await expectLater(
          service.openReleasePage(expectedRelease),
          throwsUpdate('无法打开发布页面，请稍后重试'),
          reason: code,
        );
      }

      messenger.setMockMethodCallHandler(updateChannel, null);
      await expectLater(
        service.openReleasePage(expectedRelease),
        throwsUpdate('无法打开发布页面，请稍后重试'),
      );
    });
  });

  group('createAppUpdateService 五端工厂', () {
    test('按平台返回对应实现并暴露平台与资产能力', () {
      final services = <AppUpdatePlatform, AppUpdateService?>{
        AppUpdatePlatform.android: createAppUpdateService(
          platform: AppUpdatePlatform.android,
          transport: testTransport(),
        ),
        AppUpdatePlatform.windows: createAppUpdateService(
          platform: AppUpdatePlatform.windows,
          transport: testTransport(),
          supportDirectoryProvider: () async => tempDir,
        ),
        AppUpdatePlatform.macos: createAppUpdateService(
          platform: AppUpdatePlatform.macos,
          transport: testTransport(),
          supportDirectoryProvider: () async => tempDir,
        ),
        AppUpdatePlatform.linux: createAppUpdateService(
          platform: AppUpdatePlatform.linux,
          transport: testTransport(),
          supportDirectoryProvider: () async => tempDir,
        ),
        AppUpdatePlatform.ios: createAppUpdateService(
          platform: AppUpdatePlatform.ios,
          transport: testTransport(),
        ),
      };
      for (final entry in services.entries) {
        expect(entry.value, isNotNull, reason: entry.key.name);
        expect(entry.value!.platform, entry.key, reason: entry.key.name);
      }
      expect(services[AppUpdatePlatform.android], isA<AndroidAppUpdateService>());
      expect(services[AppUpdatePlatform.windows], isA<WindowsAppUpdateService>());
      expect(services[AppUpdatePlatform.macos], isA<DesktopAppUpdateService>());
      expect(services[AppUpdatePlatform.linux], isA<DesktopAppUpdateService>());
      expect(services[AppUpdatePlatform.ios], isA<IosAppUpdateService>());

      // 能力矩阵：有应用内资产的平台与仅外链平台。
      expect(services[AppUpdatePlatform.android]!.platform.assetName, androidAsset);
      expect(services[AppUpdatePlatform.windows]!.platform.assetName, windowsAsset);
      expect(services[AppUpdatePlatform.macos]!.platform.assetName, macosAsset);
      expect(services[AppUpdatePlatform.linux]!.platform.assetName, linuxAsset);
      expect(services[AppUpdatePlatform.ios]!.platform.assetName, isNull);
    });

    test('构造不联网：无任何传输调用', () {
      final transport = testTransport();
      for (final platform in AppUpdatePlatform.values) {
        createAppUpdateService(
          platform: platform,
          transport: transport,
          supportDirectoryProvider: () async => tempDir,
          temporaryDirectoryProvider: () async => tempDir,
        );
      }
      expect(transport.metadataCalls, isEmpty);
      expect(transport.downloadCalls, isEmpty);
      expect(transport.rangeDownloadCalls, isEmpty);
    });

    test('不传 platform 时按运行平台返回实例或 null', () {
      final service = createAppUpdateService(transport: testTransport());
      if (Platform.isAndroid) {
        expect(service, isA<AndroidAppUpdateService>());
      } else if (Platform.isWindows) {
        expect(service, isA<WindowsAppUpdateService>());
      } else if (Platform.isMacOS) {
        expect(service, isA<DesktopAppUpdateService>());
        expect(service!.platform, AppUpdatePlatform.macos);
      } else if (Platform.isLinux) {
        expect(service, isA<DesktopAppUpdateService>());
        expect(service!.platform, AppUpdatePlatform.linux);
      } else if (Platform.isIOS) {
        expect(service, isA<IosAppUpdateService>());
      } else {
        expect(service, isNull);
      }
    });

    test('当前运行平台识别与平台枚举一致', () {
      final current = currentAppUpdatePlatform();
      if (Platform.isAndroid) {
        expect(current, AppUpdatePlatform.android);
      } else if (Platform.isWindows) {
        expect(current, AppUpdatePlatform.windows);
      } else if (Platform.isMacOS) {
        expect(current, AppUpdatePlatform.macos);
      } else if (Platform.isLinux) {
        expect(current, AppUpdatePlatform.linux);
      } else if (Platform.isIOS) {
        expect(current, AppUpdatePlatform.ios);
      }
    });

    test('桌面端下载引擎支持注入下载器实例', () {
      final shared = AppUpdateDownloader(transport: testTransport());
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.linux,
        supportDirectoryProvider: () async => tempDir,
        downloader: shared,
      );
      expect(service, isNotNull);
      // 通过 cancelDownload 无副作用验证可用（无活动下载时为空操作）。
      service!.cancelDownload();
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
        isAllowedAppUpdateMetadataUri(appUpdateReleasesManifestUri),
        isTrue,
      );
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
