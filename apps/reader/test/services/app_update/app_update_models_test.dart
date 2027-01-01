import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/platform/platform_id.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';

Matcher throwsUpdate(String message) => throwsA(
  isA<AppUpdateException>().having(
    (error) => error.message,
    'message',
    message,
  ),
);

void main() {
  group('AppUpdatePlatform 枚举', () {
    test('包含五端且保留 android / windows 现有命名', () {
      expect(AppUpdatePlatform.values, <AppUpdatePlatform>[
        AppUpdatePlatform.android,
        AppUpdatePlatform.windows,
        AppUpdatePlatform.macos,
        AppUpdatePlatform.linux,
        AppUpdatePlatform.ios,
      ]);
    });
  });

  group('平台能力与资产契约', () {
    test('每平台资产名', () {
      expect(AppUpdatePlatform.android.assetName, 'legado-cross-android.apk');
      expect(
        AppUpdatePlatform.windows.assetName,
        'legado-cross-windows-x64.zip',
      );
      expect(
        AppUpdatePlatform.macos.assetName,
        'legado-cross-macos-universal.zip',
      );
      expect(
        AppUpdatePlatform.linux.assetName,
        'legado-cross-linux-x64.tar.gz',
      );
      expect(AppUpdatePlatform.ios.assetName, isNull);
    });

    test('android / windows 资产名与 transport 常量一致', () {
      expect(AppUpdatePlatform.android.assetName, appUpdateAndroidAssetName);
      expect(AppUpdatePlatform.windows.assetName, appUpdateWindowsAssetName);
    });

    test('安装方式', () {
      expect(
        AppUpdatePlatform.android.installMethod,
        AppUpdateInstallMethod.inAppInstaller,
      );
      expect(
        AppUpdatePlatform.windows.installMethod,
        AppUpdateInstallMethod.desktopReplace,
      );
      expect(
        AppUpdatePlatform.macos.installMethod,
        AppUpdateInstallMethod.desktopReplace,
      );
      expect(
        AppUpdatePlatform.linux.installMethod,
        AppUpdateInstallMethod.desktopReplace,
      );
      expect(
        AppUpdatePlatform.ios.installMethod,
        AppUpdateInstallMethod.externalReleasePage,
      );
    });

    test('版本比较策略：Android 用 build 递增，其它平台 semver+build', () {
      expect(
        AppUpdatePlatform.android.versionStrategy,
        AppUpdateVersionStrategy.androidBuildIncrement,
      );
      for (final platform in <AppUpdatePlatform>[
        AppUpdatePlatform.windows,
        AppUpdatePlatform.macos,
        AppUpdatePlatform.linux,
        AppUpdatePlatform.ios,
      ]) {
        expect(
          platform.versionStrategy,
          AppUpdateVersionStrategy.semverBuild,
          reason: platform.name,
        );
      }
    });

    test('仅 iOS 没有应用内资产', () {
      expect(AppUpdatePlatform.android.hasInAppAsset, isTrue);
      expect(AppUpdatePlatform.windows.hasInAppAsset, isTrue);
      expect(AppUpdatePlatform.macos.hasInAppAsset, isTrue);
      expect(AppUpdatePlatform.linux.hasInAppAsset, isTrue);
      expect(AppUpdatePlatform.ios.hasInAppAsset, isFalse);
    });

    test('资产中文名：保留 Android / Windows 现有文案，iOS 为 null', () {
      expect(AppUpdatePlatform.android.assetLabel, 'Android 安装包');
      expect(AppUpdatePlatform.windows.assetLabel, 'Windows 压缩包');
      expect(AppUpdatePlatform.macos.assetLabel, 'macOS 压缩包');
      expect(AppUpdatePlatform.linux.assetLabel, 'Linux 压缩包');
      expect(AppUpdatePlatform.ios.assetLabel, isNull);
    });
  });

  group('当前平台检测', () {
    test('五个平台标志分别映射到对应枚举', () {
      expect(
        appUpdatePlatformFromFlags(
          isAndroid: true,
          isWindows: false,
          isMacOS: false,
          isLinux: false,
          isIOS: false,
        ),
        AppUpdatePlatform.android,
      );
      expect(
        appUpdatePlatformFromFlags(
          isAndroid: false,
          isWindows: true,
          isMacOS: false,
          isLinux: false,
          isIOS: false,
        ),
        AppUpdatePlatform.windows,
      );
      expect(
        appUpdatePlatformFromFlags(
          isAndroid: false,
          isWindows: false,
          isMacOS: true,
          isLinux: false,
          isIOS: false,
        ),
        AppUpdatePlatform.macos,
      );
      expect(
        appUpdatePlatformFromFlags(
          isAndroid: false,
          isWindows: false,
          isMacOS: false,
          isLinux: true,
          isIOS: false,
        ),
        AppUpdatePlatform.linux,
      );
      expect(
        appUpdatePlatformFromFlags(
          isAndroid: false,
          isWindows: false,
          isMacOS: false,
          isLinux: false,
          isIOS: true,
        ),
        AppUpdatePlatform.ios,
      );
    });

    test('未知平台返回 null', () {
      expect(
        appUpdatePlatformFromFlags(
          isAndroid: false,
          isWindows: false,
          isMacOS: false,
          isLinux: false,
          isIOS: false,
        ),
        isNull,
      );
    });

    test('PlatformId 桥接：五端映射到对应枚举', () {
      expect(
        appUpdatePlatformFromPlatformId(PlatformId.android),
        AppUpdatePlatform.android,
      );
      expect(
        appUpdatePlatformFromPlatformId(PlatformId.ios),
        AppUpdatePlatform.ios,
      );
      expect(
        appUpdatePlatformFromPlatformId(PlatformId.windows),
        AppUpdatePlatform.windows,
      );
      expect(
        appUpdatePlatformFromPlatformId(PlatformId.macos),
        AppUpdatePlatform.macos,
      );
      expect(
        appUpdatePlatformFromPlatformId(PlatformId.linux),
        AppUpdatePlatform.linux,
      );
    });

    test('PlatformId 桥接：ohos 与 unknown 返回 null', () {
      expect(appUpdatePlatformFromPlatformId(PlatformId.ohos), isNull);
      expect(appUpdatePlatformFromPlatformId(PlatformId.unknown), isNull);
    });

    test('currentAppUpdatePlatform 经 platformIdForCurrent 桥接', () {
      expect(
        currentAppUpdatePlatform(),
        appUpdatePlatformFromPlatformId(platformIdForCurrent()),
      );
    });

    test('currentAppUpdatePlatform 与 dart:io Platform 标志一致', () {
      final expected = Platform.isAndroid
          ? AppUpdatePlatform.android
          : Platform.isWindows
          ? AppUpdatePlatform.windows
          : Platform.isMacOS
          ? AppUpdatePlatform.macos
          : Platform.isLinux
          ? AppUpdatePlatform.linux
          : Platform.isIOS
          ? AppUpdatePlatform.ios
          : null;
      expect(currentAppUpdatePlatform(), expected);
    });
  });

  group('发布页 URL', () {
    test('构造 GitHub release tag 页面地址', () {
      expect(
        appUpdateReleasePageUrl('v1.2.3'),
        'https://github.com/Mr-cjf/legado-cross/releases/tag/v1.2.3',
      );
    });

    test('Uri 版本与字符串版本一致', () {
      final uri = appUpdateReleasePageUri('v1.2.3');
      expect(
        uri,
        Uri.parse('https://github.com/Mr-cjf/legado-cross/releases/tag/v1.2.3'),
      );
      expect(uri.scheme, 'https');
      expect(uri.host, 'github.com');
      expect(uri.path, '/Mr-cjf/legado-cross/releases/tag/v1.2.3');
    });

    test('仓库常量与现有官方仓库一致', () {
      expect(appUpdateRepositoryOwner, 'Mr-cjf');
      expect(appUpdateRepositoryName, 'legado-cross');
    });
  });

  group('版本比较', () {
    const android = AppUpdatePlatform.android;
    const windows = AppUpdatePlatform.windows;

    test('候选三段版本更高时更新', () {
      expect(
        isAppUpdateNewer(
          platform: android,
          candidate: const AppVersion('1.0.2', 3),
          current: const AppVersion('1.0.1', 2),
        ),
        isTrue,
      );
      expect(
        isAppUpdateNewer(
          platform: windows,
          candidate: const AppVersion('1.1.0', 1),
          current: const AppVersion('1.0.9', 9),
        ),
        isTrue,
      );
    });

    test('候选三段版本更低时不更新', () {
      expect(
        isAppUpdateNewer(
          platform: android,
          candidate: const AppVersion('1.0.0', 99),
          current: const AppVersion('1.0.1', 1),
        ),
        isFalse,
      );
      expect(
        isAppUpdateNewer(
          platform: windows,
          candidate: const AppVersion('0.9.9', 99),
          current: const AppVersion('1.0.0', 1),
        ),
        isFalse,
      );
    });

    test('三段版本相同时仅 build 更大才算更新', () {
      expect(
        isAppUpdateNewer(
          platform: android,
          candidate: const AppVersion('1.0.1', 3),
          current: const AppVersion('1.0.1', 2),
        ),
        isTrue,
      );
      expect(
        isAppUpdateNewer(
          platform: android,
          candidate: const AppVersion('1.0.1', 2),
          current: const AppVersion('1.0.1', 2),
        ),
        isFalse,
      );
      expect(
        isAppUpdateNewer(
          platform: windows,
          candidate: const AppVersion('1.0.1', 1),
          current: const AppVersion('1.0.1', 2),
        ),
        isFalse,
      );
    });

    test('三段版本相同且任一方 build 未知时不更新', () {
      expect(
        isAppUpdateNewer(
          platform: android,
          candidate: const AppVersion('1.0.1', 2),
          current: const AppVersion('1.0.1', null),
        ),
        isFalse,
      );
      expect(
        isAppUpdateNewer(
          platform: windows,
          candidate: const AppVersion('1.0.1', null),
          current: const AppVersion('1.0.1', 2),
        ),
        isFalse,
      );
    });

    test('Android 三段版本递增但 build 未递增时拒绝', () {
      expect(
        () => isAppUpdateNewer(
          platform: android,
          candidate: const AppVersion('1.0.2', 2),
          current: const AppVersion('1.0.1', 2),
        ),
        throwsUpdate('新版本构建号未递增，无法安装更新'),
      );
      expect(
        () => isAppUpdateNewer(
          platform: android,
          candidate: const AppVersion('1.0.2', 1),
          current: const AppVersion('1.0.1', 2),
        ),
        throwsUpdate('新版本构建号未递增，无法安装更新'),
      );
    });

    test('Android 三段版本递增且 build 未知时按现有语义允许更新', () {
      expect(
        isAppUpdateNewer(
          platform: android,
          candidate: const AppVersion('1.0.2', null),
          current: const AppVersion('1.0.1', 2),
        ),
        isTrue,
      );
      expect(
        isAppUpdateNewer(
          platform: android,
          candidate: const AppVersion('1.0.2', 3),
          current: const AppVersion('1.0.1', null),
        ),
        isTrue,
      );
    });

    test('桌面平台三段版本递增时不要求 build 递增', () {
      for (final platform in <AppUpdatePlatform>[
        AppUpdatePlatform.windows,
        AppUpdatePlatform.macos,
        AppUpdatePlatform.linux,
        AppUpdatePlatform.ios,
      ]) {
        expect(
          isAppUpdateNewer(
            platform: platform,
            candidate: const AppVersion('1.0.2', 1),
            current: const AppVersion('1.0.1', 9),
          ),
          isTrue,
          reason: platform.name,
        );
      }
    });

    test('当前版本无效时抛出当前版本信息无效', () {
      expect(
        () => isAppUpdateNewer(
          platform: android,
          candidate: const AppVersion('1.0.2', 3),
          current: const AppVersion('1.0', 2),
        ),
        throwsUpdate('当前版本信息无效'),
      );
      expect(
        () => isAppUpdateNewer(
          platform: windows,
          candidate: const AppVersion('1.0.2', 3),
          current: const AppVersion('1.0.1', -1),
        ),
        throwsUpdate('当前版本信息无效'),
      );
    });

    test('候选版本无效时抛出更新版本信息无效', () {
      expect(
        () => isAppUpdateNewer(
          platform: android,
          candidate: const AppVersion('v1.0.2', 3),
          current: const AppVersion('1.0.1', 2),
        ),
        throwsUpdate('更新版本信息无效'),
      );
      expect(
        () => isAppUpdateNewer(
          platform: windows,
          candidate: const AppVersion('1.0.2', -1),
          current: const AppVersion('1.0.1', 2),
        ),
        throwsUpdate('更新版本信息无效'),
      );
    });
  });

  group('AppRelease 兼容性', () {
    test('现有五字段构造与相等比较保持不变', () {
      final url = Uri.parse(
        'https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.1/legado-cross-android.apk',
      );
      final release = AppRelease(
        version: const AppVersion('1.0.1', 2),
        tag: 'v1.0.1',
        url: url,
        sizeBytes: 123,
        sha256:
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
      );
      expect(
        release,
        AppRelease(
          version: const AppVersion('1.0.1', 2),
          tag: 'v1.0.1',
          url: url,
          sizeBytes: 123,
          sha256: '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
        ),
      );
    });
  });
}
