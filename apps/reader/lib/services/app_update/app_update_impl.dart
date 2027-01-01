/// 应用更新生产实现：
/// - Android：应用内下载（Range 断点续传）+ 系统安装器；
/// - Windows / macOS / Linux：应用内下载 + 退出后替换（desktop flow）；
/// - iOS：仅发布页外链（无应用内资产）。
///
/// 平台原生能力通过 MethodChannel `legado/app_update` 调用；所有面向 UI 的
/// 错误均转换为简明中文 [AppUpdateException]，不暴露原始异常、本地路径或
/// 原始平台消息。构造时不联网、不访问磁盘。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_update_catalog.dart';
import 'app_update_desktop.dart';
import 'app_update_downloader.dart';
import 'app_update_models.dart';
import 'app_update_transport.dart';

const MethodChannel _channel = MethodChannel('legado/app_update');
const String _updateDirName = 'app_updates';

/// 系统级 URI 打开器（打开浏览器 / 发布页）。
typedef SystemUriOpener = Future<void> Function(Uri uri);

/// 解压桌面更新归档。
typedef DesktopArchiveExtractor =
    Future<void> Function({
      required AppUpdatePlatform platform,
      required String archivePath,
      required Directory stagingDir,
    });

/// 校验桌面更新暂存目录布局。
typedef DesktopLayoutValidator =
    Future<DesktopStagedUpdate> Function({
      required AppUpdatePlatform platform,
      required Directory stagingDir,
    });

/// 写入并分离启动替换脚本。
typedef DesktopApplyLauncher =
    Future<DesktopApplyScript> Function({
      required DesktopApplyRequest request,
      required String scriptPath,
    });

/// 清理桌面更新工作目录/结果文件。
typedef DesktopWorkDirCleaner = Future<void> Function(Directory supportDir);

// ---------------------------------------------------------------------------
// 公共辅助
// ---------------------------------------------------------------------------

/// 读取当前应用版本（`currentVersion` 无参）。
Future<AppVersion> _readCurrentVersion() async {
  Object? raw;
  try {
    raw = await _channel.invokeMethod<Object?>('currentVersion');
  } on PlatformException {
    throw const AppUpdateException('无法读取当前版本信息');
  } on MissingPluginException {
    throw const AppUpdateException('无法读取当前版本信息');
  }
  if (raw is Map) {
    final version = raw['version'];
    final build = raw['build'];
    if (version is String &&
        isValidAppVersionTriple(version) &&
        build is int &&
        build >= 0) {
      return AppVersion(version, build);
    }
  }
  throw const AppUpdateException('无法读取当前版本信息');
}

String _platformErrorMessage(String code, String fallback) {
  switch (code) {
    case appUpdateVersionMismatchCode:
      return '更新版本校验失败，请重新下载';
    case appUpdateHashMismatchCode:
      return '安装包校验失败，请重新下载';
    case 'signatureMismatch':
      return '安装包签名不一致，无法覆盖安装';
    case appUpdateInvalidPackageCode:
      return '安装包无效，请重新下载';
    case 'settingsUnavailable':
      return '无法打开安装权限设置，请稍后重试';
    case 'downloadUnavailable':
      return '无法打开下载页面，请稍后重试';
    case 'invalidUrl':
    case 'openFailed':
      return '无法打开发布页面，请稍后重试';
    case 'installerUnavailable':
    default:
      return fallback;
  }
}

/// 校验 [release] 的资产信息与 [platform] 契约；返回该平台资产名。
String _validateRelease(AppRelease release, AppUpdatePlatform platform) {
  final assetName = platform.assetName;
  if (assetName == null) {
    throw const AppUpdateException('更新包信息无效');
  }
  final build = release.version.build;
  if (!isValidAppVersionTriple(release.version.version) ||
      (build != null && build <= 0) ||
      !isLowerHexSha256(release.sha256) ||
      release.sizeBytes <= 0 ||
      release.sizeBytes > appUpdateMaxAssetSizeBytes ||
      !isOfficialAppUpdateAssetUri(release.url, release.tag, assetName)) {
    throw const AppUpdateException('更新包信息无效');
  }
  return assetName;
}

Directory _updateDirectory(Directory baseDir) =>
    Directory('${baseDir.path}${Platform.pathSeparator}$_updateDirName');

String _joinPath(String directory, String name) {
  final separator = Platform.pathSeparator;
  var base = directory;
  while (base.length > 1 &&
      (base.endsWith(separator) ||
          base.endsWith('/') ||
          base.endsWith('\\'))) {
    base = base.substring(0, base.length - 1);
  }
  if (base.isEmpty) return '$separator$name';
  return '$base$separator$name';
}

String _parentDirectory(String path) {
  final separator = Platform.pathSeparator;
  final normalized = path.replaceAll('\\', '/').replaceAll('/', separator);
  final index = normalized.lastIndexOf(separator);
  if (index <= 0) return normalized;
  return normalized.substring(0, index);
}

/// 从可执行文件路径推出 macOS `.app` 应用包路径。
String? _macOsAppBundlePath(String executablePath) {
  final plistPath = macOsInfoPlistPathFromExecutable(executablePath);
  if (plistPath == null) return null;
  const suffix = '/Contents/Info.plist';
  if (!plistPath.endsWith(suffix)) return null;
  final appPath = plistPath.substring(0, plistPath.length - suffix.length);
  return appPath.isEmpty ? null : appPath;
}

({String targetPath, String executablePath}) _desktopInstallTargets(
  AppUpdatePlatform platform,
  String resolvedExecutable,
) {
  final executable = resolvedExecutable.trim();
  if (executable.isEmpty) {
    throw const DesktopUpdateException('无法确定当前应用位置');
  }
  switch (platform) {
    case AppUpdatePlatform.windows:
      final installDir = _parentDirectory(executable);
      return (
        targetPath: installDir,
        executablePath: _joinPath(installDir, desktopWindowsExecutableName),
      );
    case AppUpdatePlatform.macos:
      final appPath = _macOsAppBundlePath(executable);
      if (appPath == null) {
        throw const DesktopUpdateException('无法确定当前应用位置');
      }
      final contents = _joinPath(appPath, 'Contents');
      final macosDir = _joinPath(contents, 'MacOS');
      return (
        targetPath: appPath,
        executablePath: _joinPath(macosDir, desktopPosixExecutableName),
      );
    case AppUpdatePlatform.linux:
      final installDir = _parentDirectory(executable);
      return (
        targetPath: installDir,
        executablePath: _joinPath(installDir, desktopPosixExecutableName),
      );
    case AppUpdatePlatform.android:
    case AppUpdatePlatform.ios:
      throw const DesktopUpdateException('当前平台不支持桌面更新');
  }
}

Future<void> _defaultSystemUriOpener(
  AppUpdatePlatform platform,
  Uri uri,
) async {
  final url = uri.toString();
  switch (platform) {
    case AppUpdatePlatform.windows:
      await Process.start('cmd', <String>['/c', 'start', '', url]);
    case AppUpdatePlatform.macos:
      await Process.start('open', <String>[url]);
    case AppUpdatePlatform.linux:
      await Process.start(
        'xdg-open',
        <String>[url],
        mode: ProcessStartMode.detached,
      );
    case AppUpdatePlatform.android:
    case AppUpdatePlatform.ios:
      throw StateError('unsupported platform');
  }
}

Future<void> _openUriWithSystem(
  SystemUriOpener opener,
  Uri uri,
  String failureMessage,
) async {
  try {
    await opener(uri);
  } catch (_) {
    throw AppUpdateException(failureMessage);
  }
}

// ---------------------------------------------------------------------------
// Android
// ---------------------------------------------------------------------------

/// Android 生产实现：应用内下载到 `cacheDir/app_updates/legado-cross-android.apk`
/// → 长度与 SHA-256 校验 → 校验后调原生 `installApk`（FileProvider 缓存路径）。
final class AndroidAppUpdateService implements AppUpdateService {
  AndroidAppUpdateService({
    AppUpdateTransport? transport,
    Future<Directory> Function()? temporaryDirectoryProvider,
    Duration downloadTimeout = appUpdateDownloadTimeout,
    Duration openTimeout = appUpdateOpenTimeout,
  }) : _transport = transport ?? HttpAppUpdateTransport(),
       _temporaryDirectoryProvider =
           temporaryDirectoryProvider ?? getTemporaryDirectory,
       _downloader = AppUpdateDownloader(
         transport: transport,
         openTimeout: openTimeout,
         downloadTimeout: downloadTimeout,
       );

  final AppUpdateTransport _transport;
  final Future<Directory> Function() _temporaryDirectoryProvider;
  final AppUpdateDownloader _downloader;

  late final AppUpdateCatalog _catalog = AppUpdateCatalog(
    platform: AppUpdatePlatform.android,
    transport: _transport,
  );

  @override
  AppUpdatePlatform get platform => AppUpdatePlatform.android;

  @override
  Future<AppVersion> currentVersion() => _readCurrentVersion();

  @override
  Future<AppRelease?> check(AppVersion current) => _catalog.check(current);

  Future<Directory> _resolveUpdateDirectory(String failureMessage) async {
    Directory tempDir;
    try {
      tempDir = await _temporaryDirectoryProvider();
    } catch (_) {
      throw AppUpdateException(failureMessage);
    }
    return _updateDirectory(tempDir);
  }

  @override
  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {
    _validateRelease(release, AppUpdatePlatform.android);
    final directory = await _resolveUpdateDirectory('无法获取临时目录，无法下载更新');
    await _downloader.download(
      platform: AppUpdatePlatform.android,
      release: release,
      directory: directory,
      assetName: appUpdateAndroidAssetName,
      onProgress: onProgress,
    );
  }

  @override
  void cancelDownload() => _downloader.cancelDownload();

  @override
  Future<AppInstallStatus> install(AppRelease release) async {
    _validateRelease(release, AppUpdatePlatform.android);
    final directory = await _resolveUpdateDirectory('无法获取临时目录，无法安装更新');
    final apkPath = _joinPath(directory.path, appUpdateAndroidAssetName);
    if (_downloader.isDownloading ||
        AppUpdateDownloader.isLeaseHeld(apkPath)) {
      throw const AppUpdateException('请等待下载完成后再安装');
    }
    final apk = File(apkPath);
    bool exists;
    try {
      exists = await apk.exists();
    } catch (_) {
      exists = false;
    }
    if (!exists) {
      throw const AppUpdateException('尚未下载安装包，请先下载更新');
    }
    if (!await appUpdateFileMatchesRelease(apk, release)) {
      throw const AppUpdateException(
        '安装包校验失败，请重新下载',
        code: appUpdateHashMismatchCode,
      );
    }
    Object? result;
    try {
      result = await _channel.invokeMethod<Object?>(
        'installApk',
        <String, Object?>{
          'version': release.version.version,
          'build': release.version.build,
          'sha256': release.sha256,
        },
      );
    } on PlatformException catch (error) {
      throw AppUpdateException(
        _platformErrorMessage(error.code, '无法打开系统安装器，请稍后重试'),
        // 保留原生错误码：versionMismatch / hashMismatch / invalidPackage 等
        // 确定性校验失败重试必然再次失败，由上层决定不再自动重试。
        code: error.code,
      );
    } on MissingPluginException {
      throw const AppUpdateException('无法打开系统安装器，请稍后重试');
    }
    if (result == 'permissionRequired') {
      return AppInstallStatus.permissionRequired;
    }
    if (result == 'installerOpened') {
      return AppInstallStatus.installerOpened;
    }
    throw const AppUpdateException('无法打开系统安装器，请稍后重试');
  }

  @override
  Future<void> openInstallSettings() async {
    try {
      await _channel.invokeMethod<void>('openInstallSettings');
    } on PlatformException catch (error) {
      throw AppUpdateException(
        _platformErrorMessage(error.code, '无法打开安装权限设置，请稍后重试'),
      );
    } on MissingPluginException {
      throw const AppUpdateException('无法打开安装权限设置，请稍后重试');
    }
  }

  @override
  Future<void> openDownload(AppRelease release) async {
    throw const AppUpdateException('当前平台不支持打开下载页面');
  }
}

// ---------------------------------------------------------------------------
// 桌面更新流程（Windows / macOS / Linux 共用）
// ---------------------------------------------------------------------------

final class _DesktopUpdateFlow {
  _DesktopUpdateFlow({
    required this.platform,
    required Future<Directory> Function() supportDirectoryProvider,
    required String Function() resolvedExecutablePathProvider,
    required int Function() processIdProvider,
    required AppUpdateDownloader downloader,
    required DesktopArchiveExtractor extractArchive,
    required DesktopLayoutValidator validateLayout,
    required DesktopApplyLauncher startApply,
    required DesktopWorkDirCleaner clearApplyResult,
    required DesktopWorkDirCleaner cleanupWorkDirs,
  }) :
       // ignore: prefer_initializing_formals
       _supportDirectoryProvider = supportDirectoryProvider,
       // ignore: prefer_initializing_formals
       _resolvedExecutablePathProvider = resolvedExecutablePathProvider,
       // ignore: prefer_initializing_formals
       _processIdProvider = processIdProvider,
       // ignore: prefer_initializing_formals
       _downloader = downloader,
       // ignore: prefer_initializing_formals
       _extractArchive = extractArchive,
       // ignore: prefer_initializing_formals
       _validateLayout = validateLayout,
       // ignore: prefer_initializing_formals
       _startApply = startApply,
       // ignore: prefer_initializing_formals
       _clearApplyResult = clearApplyResult,
       // ignore: prefer_initializing_formals
       _cleanupWorkDirs = cleanupWorkDirs;

  final AppUpdatePlatform platform;
  final Future<Directory> Function() _supportDirectoryProvider;
  final String Function() _resolvedExecutablePathProvider;
  final int Function() _processIdProvider;
  final AppUpdateDownloader _downloader;
  final DesktopArchiveExtractor _extractArchive;
  final DesktopLayoutValidator _validateLayout;
  final DesktopApplyLauncher _startApply;
  final DesktopWorkDirCleaner _clearApplyResult;
  final DesktopWorkDirCleaner _cleanupWorkDirs;

  String get _assetName => platform.assetName!;

  Future<Directory> _resolveSupportDirectory(String failureMessage) async {
    try {
      return await _supportDirectoryProvider();
    } catch (_) {
      throw AppUpdateException(failureMessage);
    }
  }

  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {
    _validateRelease(release, platform);
    final supportDir = await _resolveSupportDirectory('无法获取更新目录，无法下载更新');
    final directory = Directory(desktopUpdateRootPath(supportDir));
    await _downloader.download(
      platform: platform,
      release: release,
      directory: directory,
      assetName: _assetName,
      onProgress: onProgress,
    );
  }

  void cancelDownload() => _downloader.cancelDownload();

  Future<AppInstallStatus> install(AppRelease release) async {
    _validateRelease(release, platform);
    final supportDir = await _resolveSupportDirectory('无法获取更新目录，无法安装更新');
    final archivePath = _joinPath(
      desktopUpdateRootPath(supportDir),
      _assetName,
    );
    if (_downloader.isDownloading ||
        AppUpdateDownloader.isLeaseHeld(archivePath)) {
      throw const AppUpdateException('请等待下载完成后再安装');
    }
    final archive = File(archivePath);
    bool exists;
    try {
      exists = await archive.exists();
    } catch (_) {
      exists = false;
    }
    if (!exists) {
      throw const AppUpdateException('尚未下载更新包，请先下载更新');
    }
    if (!await appUpdateFileMatchesRelease(archive, release)) {
      throw const AppUpdateException(
        '安装包校验失败，请重新下载',
        code: appUpdateHashMismatchCode,
      );
    }

    // 清理上一次残留的暂存/备份与结果文件，避免误读旧 apply_result。
    try {
      await _cleanupWorkDirs(supportDir);
    } catch (_) {}
    try {
      await _clearApplyResult(supportDir);
    } catch (_) {}

    final stagingDir = Directory(desktopUpdateStagingPath(supportDir));
    final DesktopStagedUpdate staged;
    try {
      await _extractArchive(
        platform: platform,
        archivePath: archivePath,
        stagingDir: stagingDir,
      );
      staged = await _validateLayout(platform: platform, stagingDir: stagingDir);
    } on AppUpdateException {
      rethrow;
    } on DesktopUpdateException catch (error) {
      throw AppUpdateException(error.message);
    } catch (_) {
      throw const AppUpdateException('无法解压更新包，请重新下载');
    }

    final processId = _processIdProvider();
    if (processId <= 0) {
      throw const AppUpdateException('无法启动更新替换程序，请稍后重试');
    }
    try {
      final targets = _desktopInstallTargets(
        platform,
        _resolvedExecutablePathProvider(),
      );
      final request = DesktopApplyRequest(
        platform: platform,
        appPid: processId,
        stagingDir: stagingDir.path,
        targetPath: targets.targetPath,
        backupDir: desktopUpdateBackupPath(supportDir),
        executablePath: targets.executablePath,
        resultPath: desktopApplyResultPath(supportDir),
        stagedAppName: staged.appBundleName,
      );
      await _startApply(
        request: request,
        scriptPath: desktopApplyScriptPath(supportDir, platform: platform),
      );
    } on AppUpdateException {
      rethrow;
    } on DesktopUpdateException catch (error) {
      throw AppUpdateException(error.message);
    } catch (_) {
      throw const AppUpdateException('无法启动更新替换程序，请稍后重试');
    }
    // manager 仅有 permissionRequired / installerOpened 两种状态（models 不可改）；
    // 桌面替换脚本已分离启动，应用退出后由脚本完成替换，返回 installerOpened。
    return AppInstallStatus.installerOpened;
  }
}

// ---------------------------------------------------------------------------
// Windows
// ---------------------------------------------------------------------------

/// Windows 生产实现：版本读取与下载页走原生通道；应用内下载 zip 后走
/// desktop flow（解压 → 布局校验 → 生成替换脚本并分离启动）。
final class WindowsAppUpdateService implements AppUpdateService {
  WindowsAppUpdateService({
    AppUpdateTransport? transport,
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
  }) : _transport = transport ?? HttpAppUpdateTransport(),
       _supportDirectoryProvider =
           supportDirectoryProvider ?? getApplicationSupportDirectory,
       _currentVersionProvider = currentVersionProvider ?? _readCurrentVersion,
       _resolvedExecutablePathProvider =
           resolvedExecutablePathProvider ?? (() => Platform.resolvedExecutable),
       _processIdProvider = processIdProvider ?? (() => pid),
       _downloader =
           downloader ??
           AppUpdateDownloader(
             transport: transport,
             openTimeout: openTimeout,
             downloadTimeout: downloadTimeout,
           ),
       _extractArchive = extractArchive ?? extractDesktopUpdateArchive,
       _validateLayout = validateLayout ?? validateDesktopStagingLayout,
       _startApply = startApply ?? startDesktopApply,
       _clearApplyResult = clearApplyResultProvider ?? clearApplyResult,
       _cleanupWorkDirs = cleanupWorkDirsProvider ?? cleanupDesktopUpdateWorkDirs,
       _uriOpener =
           uriOpener ??
           ((uri) => _defaultSystemUriOpener(AppUpdatePlatform.windows, uri));

  final AppUpdateTransport _transport;
  final Future<Directory> Function() _supportDirectoryProvider;
  final Future<AppVersion> Function() _currentVersionProvider;
  final String Function() _resolvedExecutablePathProvider;
  final int Function() _processIdProvider;
  final AppUpdateDownloader _downloader;
  final DesktopArchiveExtractor _extractArchive;
  final DesktopLayoutValidator _validateLayout;
  final DesktopApplyLauncher _startApply;
  final DesktopWorkDirCleaner _clearApplyResult;
  final DesktopWorkDirCleaner _cleanupWorkDirs;
  final SystemUriOpener _uriOpener;

  late final AppUpdateCatalog _catalog = AppUpdateCatalog(
    platform: AppUpdatePlatform.windows,
    transport: _transport,
  );

  late final _DesktopUpdateFlow _flow = _DesktopUpdateFlow(
    platform: AppUpdatePlatform.windows,
    supportDirectoryProvider: _supportDirectoryProvider,
    resolvedExecutablePathProvider: _resolvedExecutablePathProvider,
    processIdProvider: _processIdProvider,
    downloader: _downloader,
    extractArchive: _extractArchive,
    validateLayout: _validateLayout,
    startApply: _startApply,
    clearApplyResult: _clearApplyResult,
    cleanupWorkDirs: _cleanupWorkDirs,
  );

  @override
  AppUpdatePlatform get platform => AppUpdatePlatform.windows;

  @override
  Future<AppVersion> currentVersion() => _currentVersionProvider();

  @override
  Future<AppRelease?> check(AppVersion current) => _catalog.check(current);

  @override
  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) => _flow.download(release, onProgress: onProgress);

  @override
  void cancelDownload() => _flow.cancelDownload();

  @override
  Future<AppInstallStatus> install(AppRelease release) => _flow.install(release);

  @override
  Future<void> openInstallSettings() async {
    throw const AppUpdateException('当前平台不支持安装权限设置');
  }

  @override
  Future<void> openDownload(AppRelease release) async {
    _validateRelease(release, AppUpdatePlatform.windows);
    try {
      await _channel.invokeMethod<void>('openDownload', <String, Object?>{
        'url': release.url.toString(),
      });
      return;
    } on PlatformException catch (error) {
      throw AppUpdateException(
        _platformErrorMessage(error.code, '无法打开下载页面，请稍后重试'),
      );
    } on MissingPluginException {
      // 原生通道不可用时退回系统默认浏览器打开（保留兜底）。
    }
    await _openUriWithSystem(
      _uriOpener,
      release.url,
      '无法打开下载页面，请稍后重试',
    );
  }

  /// 打开官方 release tag 页面：优先尝试原生 `openReleasePage` 通道；
  /// 当前 Windows 原生通道未实现该方法（`NotImplemented`），自动退回系统
  /// 默认浏览器（等价 ShellExecuteW 打开 URL）。
  Future<void> openReleasePage(AppRelease release) async {
    if (!isValidAppReleaseTag(release.tag)) {
      throw const AppUpdateException('更新包信息无效');
    }
    final uri = appUpdateReleasePageUri(release.tag);
    try {
      await _channel.invokeMethod<void>('openReleasePage', <String, Object?>{
        'url': uri.toString(),
      });
      return;
    } on PlatformException catch (error) {
      throw AppUpdateException(
        _platformErrorMessage(error.code, '无法打开发布页面，请稍后重试'),
      );
    } on MissingPluginException {
      // 原生未实现：退回系统默认浏览器。
    }
    await _openUriWithSystem(
      _uriOpener,
      uri,
      '无法打开发布页面，请稍后重试',
    );
  }
}

// ---------------------------------------------------------------------------
// macOS / Linux
// ---------------------------------------------------------------------------

/// macOS / Linux 生产实现：版本由桌面读取（macOS Info.plist / Linux 编译期
/// 版本定义），下载与应用内替换走 desktop flow，发布页/下载页经系统命令打开。
final class DesktopAppUpdateService implements AppUpdateService {
  DesktopAppUpdateService({
    required AppUpdatePlatform platform,
    AppUpdateTransport? transport,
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
  }) : _platform = platform,
       _transport = transport ?? HttpAppUpdateTransport(),
       _supportDirectoryProvider =
           supportDirectoryProvider ?? getApplicationSupportDirectory,
       // ignore: prefer_initializing_formals
       _currentVersionProvider = currentVersionProvider,
       _resolvedExecutablePathProvider =
           resolvedExecutablePathProvider ?? (() => Platform.resolvedExecutable),
       _processIdProvider = processIdProvider ?? (() => pid),
       _downloader =
           downloader ??
           AppUpdateDownloader(
             transport: transport,
             openTimeout: openTimeout,
             downloadTimeout: downloadTimeout,
           ),
       _extractArchive = extractArchive ?? extractDesktopUpdateArchive,
       _validateLayout = validateLayout ?? validateDesktopStagingLayout,
       _startApply = startApply ?? startDesktopApply,
       _clearApplyResult = clearApplyResultProvider ?? clearApplyResult,
       _cleanupWorkDirs = cleanupWorkDirsProvider ?? cleanupDesktopUpdateWorkDirs,
       _uriOpener =
           uriOpener ?? ((uri) => _defaultSystemUriOpener(platform, uri)) {
    if (platform != AppUpdatePlatform.macos &&
        platform != AppUpdatePlatform.linux) {
      throw ArgumentError.value(platform, 'platform', 'must be macOS or Linux');
    }
  }

  final AppUpdatePlatform _platform;
  final AppUpdateTransport _transport;
  final Future<Directory> Function() _supportDirectoryProvider;
  final Future<AppVersion> Function()? _currentVersionProvider;
  final String Function() _resolvedExecutablePathProvider;
  final int Function() _processIdProvider;
  final AppUpdateDownloader _downloader;
  final DesktopArchiveExtractor _extractArchive;
  final DesktopLayoutValidator _validateLayout;
  final DesktopApplyLauncher _startApply;
  final DesktopWorkDirCleaner _clearApplyResult;
  final DesktopWorkDirCleaner _cleanupWorkDirs;
  final SystemUriOpener _uriOpener;

  late final AppUpdateCatalog _catalog = AppUpdateCatalog(
    platform: _platform,
    transport: _transport,
  );

  late final _DesktopUpdateFlow _flow = _DesktopUpdateFlow(
    platform: _platform,
    supportDirectoryProvider: _supportDirectoryProvider,
    resolvedExecutablePathProvider: _resolvedExecutablePathProvider,
    processIdProvider: _processIdProvider,
    downloader: _downloader,
    extractArchive: _extractArchive,
    validateLayout: _validateLayout,
    startApply: _startApply,
    clearApplyResult: _clearApplyResult,
    cleanupWorkDirs: _cleanupWorkDirs,
  );

  @override
  AppUpdatePlatform get platform => _platform;

  @override
  Future<AppVersion> currentVersion() async {
    final provided = _currentVersionProvider;
    if (provided != null) {
      try {
        return await provided();
      } catch (_) {
        throw const AppUpdateException('无法读取当前版本信息');
      }
    }
    try {
      return await readDesktopAppVersion(
        platform: _platform,
        executablePath: _resolvedExecutablePathProvider(),
      );
    } on DesktopUpdateException {
      throw const AppUpdateException('无法读取当前版本信息');
    }
  }

  @override
  Future<AppRelease?> check(AppVersion current) => _catalog.check(current);

  @override
  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) => _flow.download(release, onProgress: onProgress);

  @override
  void cancelDownload() => _flow.cancelDownload();

  @override
  Future<AppInstallStatus> install(AppRelease release) => _flow.install(release);

  @override
  Future<void> openInstallSettings() async {
    throw const AppUpdateException('当前平台不支持安装权限设置');
  }

  @override
  Future<void> openDownload(AppRelease release) async {
    _validateRelease(release, _platform);
    await openReleasePage(release);
  }

  /// macOS / Linux 无原生通道：经系统命令（`open` / `xdg-open`）打开官方
  /// release tag 页面；命令不可用或失败时抛出中文错误。
  Future<void> openReleasePage(AppRelease release) async {
    if (!isValidAppReleaseTag(release.tag)) {
      throw const AppUpdateException('更新包信息无效');
    }
    await _openUriWithSystem(
      _uriOpener,
      appUpdateReleasePageUri(release.tag),
      '无法打开发布页面，请稍后重试',
    );
  }
}

// ---------------------------------------------------------------------------
// iOS
// ---------------------------------------------------------------------------

/// iOS 生产实现：无应用内资产，仅版本读取、更新检测（版本标记 + tag）与
/// 通过原生通道打开官方发布页。
final class IosAppUpdateService implements AppUpdateService {
  IosAppUpdateService({
    AppUpdateTransport? transport,
    Future<Object?> Function()? currentVersionStringProvider,
  }) : _transport = transport ?? HttpAppUpdateTransport(),
       _currentVersionStringProvider =
           currentVersionStringProvider ?? _readIosCurrentVersionString;

  final AppUpdateTransport _transport;
  final Future<Object?> Function() _currentVersionStringProvider;

  late final AppUpdateCatalog _catalog = AppUpdateCatalog(
    platform: AppUpdatePlatform.ios,
    transport: _transport,
  );

  @override
  AppUpdatePlatform get platform => AppUpdatePlatform.ios;

  @override
  Future<AppVersion> currentVersion() async {
    Object? raw;
    try {
      raw = await _currentVersionStringProvider();
    } on AppUpdateException {
      rethrow;
    } catch (_) {
      throw const AppUpdateException('无法读取当前版本信息');
    }
    return _parseIosCurrentVersion(raw);
  }

  @override
  Future<AppRelease?> check(AppVersion current) => _catalog.check(current);

  @override
  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {
    throw const AppUpdateException('当前平台不支持应用内下载');
  }

  @override
  void cancelDownload() {}

  @override
  Future<AppInstallStatus> install(AppRelease release) async {
    throw const AppUpdateException('当前平台不支持应用内安装');
  }

  @override
  Future<void> openInstallSettings() async {
    throw const AppUpdateException('当前平台不支持安装权限设置');
  }

  @override
  Future<void> openDownload(AppRelease release) => openReleasePage(release);

  /// 通过原生通道 `openReleasePage` 打开官方发布页（仅允许受控预览 tag）。
  Future<void> openReleasePage(AppRelease release) async {
    if (!isValidAppPreviewTag(release.tag) ||
        release.url != appUpdateReleasePageUri(release.tag)) {
      throw const AppUpdateException('更新包信息无效');
    }
    try {
      await _channel.invokeMethod<void>(
        'openReleasePage',
        release.url.toString(),
      );
    } on PlatformException catch (error) {
      throw AppUpdateException(
        _platformErrorMessage(error.code, '无法打开发布页面，请稍后重试'),
      );
    } on MissingPluginException {
      throw const AppUpdateException('无法打开发布页面，请稍后重试');
    }
  }
}

Future<Object?> _readIosCurrentVersionString() async {
  try {
    return await _channel.invokeMethod<Object?>('currentVersion');
  } on PlatformException {
    throw const AppUpdateException('无法读取当前版本信息');
  } on MissingPluginException {
    throw const AppUpdateException('无法读取当前版本信息');
  }
}

AppVersion _parseIosCurrentVersion(Object? raw) {
  if (raw is String) {
    final text = raw.trim();
    final plus = text.indexOf('+');
    final versionPart = (plus >= 0 ? text.substring(0, plus) : text).trim();
    final buildPart = plus >= 0 ? text.substring(plus + 1).trim() : null;
    if (isValidAppVersionTriple(versionPart)) {
      int? build;
      if (buildPart != null) {
        build = int.tryParse(buildPart);
        if (build == null || build < 0) {
          throw const AppUpdateException('无法读取当前版本信息');
        }
      }
      return AppVersion(versionPart, build);
    }
  }
  throw const AppUpdateException('无法读取当前版本信息');
}
