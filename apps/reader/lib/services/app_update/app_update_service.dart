/// 应用内更新的统一公共入口：数据模型、服务接口、可注入传输抽象与生产实现。
///
/// 外部只应从本文件导入；`createAppUpdateService()` 按平台返回生产实例
/// （Android / Windows / macOS / Linux / iOS）。构造不联网。
library;

import 'dart:io';

import 'app_update_downloader.dart';
import 'app_update_impl.dart';
import 'app_update_models.dart';
import 'app_update_transport.dart';

export 'app_update_catalog.dart';
export 'app_update_desktop.dart';
export 'app_update_downloader.dart';
export 'app_update_impl.dart'
    show
        AndroidAppUpdateService,
        DesktopAppUpdateService,
        DesktopArchiveExtractor,
        DesktopApplyLauncher,
        DesktopLayoutValidator,
        DesktopWorkDirCleaner,
        IosAppUpdateService,
        SystemUriOpener,
        WindowsAppUpdateService;
export 'app_update_models.dart';
export 'app_update_transport.dart';

/// 创建当前平台的更新服务；不支持的平台返回 `null`。构造不联网。
///
/// [platform] 可显式覆盖当前运行平台（供测试与平台能力验证）；其余参数用于
/// 注入传输、目录与桌面替换流程依赖，默认使用生产实现。
AppUpdateService? createAppUpdateService({
  AppUpdatePlatform? platform,
  AppUpdateTransport? transport,
  Future<Directory> Function()? temporaryDirectoryProvider,
  Future<Directory> Function()? supportDirectoryProvider,
  Future<AppVersion> Function()? currentVersionProvider,
  String Function()? resolvedExecutablePathProvider,
  int Function()? processIdProvider,
  AppUpdateDownloader? downloader,
  DesktopArchiveExtractor? extractArchive,
  DesktopLayoutValidator? validateLayout,
  DesktopApplyLauncher? startApply,
  DesktopWorkDirCleaner? clearApplyResultProvider,
  DesktopWorkDirCleaner? cleanupWorkDirsProvider,
  SystemUriOpener? uriOpener,
  Duration openTimeout = appUpdateOpenTimeout,
  Duration downloadTimeout = appUpdateDownloadTimeout,
}) {
  final target = platform ?? currentAppUpdatePlatform();
  if (target == null) return null;
  switch (target) {
    case AppUpdatePlatform.android:
      return AndroidAppUpdateService(
        transport: transport,
        temporaryDirectoryProvider: temporaryDirectoryProvider,
        openTimeout: openTimeout,
        downloadTimeout: downloadTimeout,
      );
    case AppUpdatePlatform.windows:
      return WindowsAppUpdateService(
        transport: transport,
        supportDirectoryProvider: supportDirectoryProvider,
        currentVersionProvider: currentVersionProvider,
        resolvedExecutablePathProvider: resolvedExecutablePathProvider,
        processIdProvider: processIdProvider,
        downloader: downloader,
        extractArchive: extractArchive,
        validateLayout: validateLayout,
        startApply: startApply,
        clearApplyResultProvider: clearApplyResultProvider,
        cleanupWorkDirsProvider: cleanupWorkDirsProvider,
        uriOpener: uriOpener,
        openTimeout: openTimeout,
        downloadTimeout: downloadTimeout,
      );
    case AppUpdatePlatform.macos:
    case AppUpdatePlatform.linux:
      return DesktopAppUpdateService(
        platform: target,
        transport: transport,
        supportDirectoryProvider: supportDirectoryProvider,
        currentVersionProvider: currentVersionProvider,
        resolvedExecutablePathProvider: resolvedExecutablePathProvider,
        processIdProvider: processIdProvider,
        downloader: downloader,
        extractArchive: extractArchive,
        validateLayout: validateLayout,
        startApply: startApply,
        clearApplyResultProvider: clearApplyResultProvider,
        cleanupWorkDirsProvider: cleanupWorkDirsProvider,
        uriOpener: uriOpener,
        openTimeout: openTimeout,
        downloadTimeout: downloadTimeout,
      );
    case AppUpdatePlatform.ios:
      return IosAppUpdateService(transport: transport);
  }
}
