/// 应用内更新（手动检查 / 应用内下载 / 打开系统安装）公共数据模型与接口。
///
/// 仅供阅读器更新流程使用；不涉及外部文档、书源或 Agent 运行时更新。
library;

import '../../core/platform/platform_id.dart';

/// 支持应用更新（应用内更新或发布页外链）的平台。
enum AppUpdatePlatform { android, windows, macos, linux, ios }

/// 平台的更新安装方式。
enum AppUpdateInstallMethod {
  /// 应用内下载后调起系统安装器（Android）。
  inAppInstaller,

  /// 应用内下载并校验后替换桌面包/安装目录（Windows / macOS / Linux）。
  desktopReplace,

  /// 不提供应用内资产，仅打开官方发布页（iOS）。
  externalReleasePage,
}

/// 版本比较策略。
enum AppUpdateVersionStrategy {
  /// Android：三段版本递增时 build 必须同步递增；三段相同时仅 build 更大才算更新。
  androidBuildIncrement,

  /// 其它平台：semver 三段 + build。
  semverBuild,
}

/// 平台能力与官方资产名契约；供 catalog / transport / impl 共用。
extension AppUpdatePlatformCapabilities on AppUpdatePlatform {
  /// 该平台的应用内下载资产名；iOS 无应用内资产，返回 `null`。
  String? get assetName => switch (this) {
    AppUpdatePlatform.android => 'legado-cross-android.apk',
    AppUpdatePlatform.windows => 'legado-cross-windows-x64.zip',
    AppUpdatePlatform.macos => 'legado-cross-macos-universal.zip',
    AppUpdatePlatform.linux => 'legado-cross-linux-x64.tar.gz',
    AppUpdatePlatform.ios => null,
  };

  /// 资产在错误提示中的中文名；iOS 无资产，返回 `null`。
  String? get assetLabel => switch (this) {
    AppUpdatePlatform.android => 'Android 安装包',
    AppUpdatePlatform.windows => 'Windows 压缩包',
    AppUpdatePlatform.macos => 'macOS 压缩包',
    AppUpdatePlatform.linux => 'Linux 压缩包',
    AppUpdatePlatform.ios => null,
  };

  /// 安装方式。
  AppUpdateInstallMethod get installMethod => switch (this) {
    AppUpdatePlatform.android => AppUpdateInstallMethod.inAppInstaller,
    AppUpdatePlatform.windows ||
    AppUpdatePlatform.macos ||
    AppUpdatePlatform.linux => AppUpdateInstallMethod.desktopReplace,
    AppUpdatePlatform.ios => AppUpdateInstallMethod.externalReleasePage,
  };

  /// 版本比较策略。
  AppUpdateVersionStrategy get versionStrategy => switch (this) {
    AppUpdatePlatform.android => AppUpdateVersionStrategy.androidBuildIncrement,
    AppUpdatePlatform.windows ||
    AppUpdatePlatform.macos ||
    AppUpdatePlatform.linux ||
    AppUpdatePlatform.ios => AppUpdateVersionStrategy.semverBuild,
  };

  /// 是否提供应用内下载资产（iOS 仅发布页外链）。
  bool get hasInAppAsset => assetName != null;
}

/// 将平台标志映射为 [AppUpdatePlatform]；均不匹配时返回 `null`。
AppUpdatePlatform? appUpdatePlatformFromFlags({
  required bool isAndroid,
  required bool isWindows,
  required bool isMacOS,
  required bool isLinux,
  required bool isIOS,
}) {
  if (isAndroid) return AppUpdatePlatform.android;
  if (isWindows) return AppUpdatePlatform.windows;
  if (isMacOS) return AppUpdatePlatform.macos;
  if (isLinux) return AppUpdatePlatform.linux;
  if (isIOS) return AppUpdatePlatform.ios;
  return null;
}

/// 将归一化平台标识桥接为领域枚举 [AppUpdatePlatform]。
///
/// 映射：android / ios / windows / macos / linux 一一对应；鸿蒙
/// （[PlatformId.ohos]）与未识别平台（[PlatformId.unknown]）返回 `null`，
/// 与原未识别行为一致（鸿蒙后续接入 AGC 更新时再扩展枚举与映射）。
AppUpdatePlatform? appUpdatePlatformFromPlatformId(PlatformId platform) =>
    switch (platform) {
      PlatformId.android => AppUpdatePlatform.android,
      PlatformId.ios => AppUpdatePlatform.ios,
      PlatformId.windows => AppUpdatePlatform.windows,
      PlatformId.macos => AppUpdatePlatform.macos,
      PlatformId.linux => AppUpdatePlatform.linux,
      PlatformId.ohos || PlatformId.unknown => null,
    };

/// 当前运行平台；无法识别时返回 `null`。
AppUpdatePlatform? currentAppUpdatePlatform() =>
    appUpdatePlatformFromPlatformId(platformIdForCurrent());

/// 应用版本：三段 [version]（`MAJOR.MINOR.PATCH`）+ 可选 [build]。
class AppVersion {
  const AppVersion(this.version, this.build);

  /// 三段版本号，如 `1.0.1`。
  final String version;

  /// 构建号（Android versionCode / Windows 构建号）；未知时为 `null`。
  final int? build;

  @override
  bool operator ==(Object other) =>
      other is AppVersion && other.version == version && other.build == build;

  @override
  int get hashCode => Object.hash(version, build);

  @override
  String toString() => build == null ? version : '$version+$build';
}

final RegExp _appVersionTriplePattern = RegExp(r'^(\d+)\.(\d+)\.(\d+)$');

/// 官方仓库信息（用于构造发布页地址）。
const String appUpdateRepositoryOwner = 'Mr-cjf';
const String appUpdateRepositoryName = 'legado-cross';

/// 构造 GitHub release tag 页面地址。
String appUpdateReleasePageUrl(String tag) =>
    'https://github.com/$appUpdateRepositoryOwner/$appUpdateRepositoryName/releases/tag/$tag';

/// 构造 GitHub release tag 页面 [Uri]。
Uri appUpdateReleasePageUri(String tag) =>
    Uri.parse(appUpdateReleasePageUrl(tag));

(int, int, int)? _parseAppVersionTriple(String version) {
  final match = _appVersionTriplePattern.firstMatch(version);
  if (match == null) return null;
  return (
    int.parse(match.group(1)!),
    int.parse(match.group(2)!),
    int.parse(match.group(3)!),
  );
}

int _compareAppVersionTriples((int, int, int) a, (int, int, int) b) {
  if (a.$1 != b.$1) return a.$1.compareTo(b.$1);
  if (a.$2 != b.$2) return a.$2.compareTo(b.$2);
  return a.$3.compareTo(b.$3);
}

/// 判断 [candidate] 是否比 [current] 更新。
///
/// 语义与原 `AppUpdateCatalog._isNewerThanCurrent` 一致：
/// - 三段版本更低：不更新；
/// - 三段版本相同：仅当双方 build 均已知且候选 build 更大才算更新；
/// - 三段版本更高：Android 在双方 build 均已知且候选 build 未递增时抛
///   [AppUpdateException]（新版本构建号未递增，无法安装更新），其它平台算更新。
///
/// 当前版本无效（三段格式不合法或 build 为负）抛
/// `AppUpdateException('当前版本信息无效')`；候选版本无效抛
/// `AppUpdateException('更新版本信息无效')`。
bool isAppUpdateNewer({
  required AppUpdatePlatform platform,
  required AppVersion candidate,
  required AppVersion current,
}) {
  final currentBuild = current.build;
  if (currentBuild != null && currentBuild < 0) {
    throw const AppUpdateException('当前版本信息无效');
  }
  final currentTriple = _parseAppVersionTriple(current.version);
  if (currentTriple == null) {
    throw const AppUpdateException('当前版本信息无效');
  }
  final candidateBuild = candidate.build;
  if (candidateBuild != null && candidateBuild < 0) {
    throw const AppUpdateException('更新版本信息无效');
  }
  final candidateTriple = _parseAppVersionTriple(candidate.version);
  if (candidateTriple == null) {
    throw const AppUpdateException('更新版本信息无效');
  }

  final comparison = _compareAppVersionTriples(candidateTriple, currentTriple);
  if (comparison < 0) return false;
  if (comparison == 0) {
    return candidateBuild != null &&
        currentBuild != null &&
        candidateBuild > currentBuild;
  }
  if (platform.versionStrategy ==
          AppUpdateVersionStrategy.androidBuildIncrement &&
      candidateBuild != null &&
      currentBuild != null &&
      candidateBuild <= currentBuild) {
    throw const AppUpdateException('新版本构建号未递增，无法安装更新');
  }
  return true;
}

/// 一个可用的官方发行版。
class AppRelease {
  const AppRelease({
    required this.version,
    required this.tag,
    required this.url,
    required this.sizeBytes,
    required this.sha256,
  });

  /// 外链型发行（iOS）：无应用内资产，仅携带官方发布页地址。
  ///
  /// [url] 为官方 release tag 页面地址，[sizeBytes] 为 0、[sha256] 为空串；
  /// [hasDownloadAsset] 返回 `false`。
  factory AppRelease.externalReleasePage({
    required AppVersion version,
    required String tag,
  }) => AppRelease(
    version: version,
    tag: tag,
    url: appUpdateReleasePageUri(tag),
    sizeBytes: 0,
    sha256: '',
  );

  final AppVersion version;

  /// 已校验合法性的 GitHub release tag。
  final String tag;

  /// 官方 `https://github.com/.../releases/download/<tag>/<asset>` 地址；外链型
  /// 发行为官方 release tag 页面地址。
  final Uri url;

  /// 资产字节数（应用内资产必须为正且在合理上限内；外链型发行为 0）。
  final int sizeBytes;

  /// 资产 SHA-256，64 位小写十六进制；外链型发行为空串。
  final String sha256;

  /// 是否存在需要下载与校验的应用内资产；外链型发行（iOS）为 `false`。
  bool get hasDownloadAsset => sizeBytes > 0 && sha256.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is AppRelease &&
      other.version == version &&
      other.tag == tag &&
      other.url == url &&
      other.sizeBytes == sizeBytes &&
      other.sha256 == sha256;

  @override
  int get hashCode => Object.hash(version, tag, url, sizeBytes, sha256);

  @override
  String toString() => 'AppRelease($version,$tag,$sizeBytes,$sha256)';
}

/// `install` 的返回值（Android 原生侧语义）。
enum AppInstallStatus {
  /// 尚未授予“安装未知应用”权限，UI 应引导用户手动打开设置。
  permissionRequired,

  /// 已调起系统安装器。
  installerOpened,
}

/// 平台错误码：安装包与目标版本不一致（原生 `installApk` 的版本校验失败）。
const String appUpdateVersionMismatchCode = 'versionMismatch';

/// 平台错误码：安装包 SHA-256 与目标发行版不一致。
const String appUpdateHashMismatchCode = 'hashMismatch';

/// 平台错误码：安装包不可用 / 无法校验（文件缺失、不可读、格式无效等）。
const String appUpdateInvalidPackageCode = 'invalidPackage';

/// 错误码：更新检查的全部元数据源都不可用（403/429 限流、网络失败等），
/// 或最后回退源（可能陈旧）无法确认是否已是最新。
///
/// 上层据此显示「更新服务暂时受限，请稍后重试」，不会误报「已是最新」。
const String appUpdateServiceLimitedCode = 'serviceLimited';

/// 面向 UI 的更新异常；[message] 为简明中文，不包含原始异常、路径或密钥。
class AppUpdateException implements Exception {
  const AppUpdateException(this.message, {this.code});

  final String message;

  /// 机器可读错误码，供上层区分「重试必然再次失败」的确定性失败。
  ///
  /// 取自原生平台错误码（如 [appUpdateVersionMismatchCode]）或本地校验失败码；
  /// 未知时为 `null`（此时按可重试处理）。不用于展示，也不写入持久化状态。
  final String? code;

  @override
  String toString() => code == null
      ? 'AppUpdateException: $message'
      : 'AppUpdateException($code): $message';
}

/// 应用更新服务（公共接口，由 `createAppUpdateService()` 按平台创建）。
abstract interface class AppUpdateService {
  AppUpdatePlatform get platform;

  /// 读取当前运行中的应用版本。
  Future<AppVersion> currentVersion();

  /// 检查是否有比 [current] 更高的官方发行版；没有更新返回 `null`。
  ///
  /// 网络/数据错误抛 [AppUpdateException]（不返回 `null`，避免误报最新版）。
  Future<AppRelease?> check(AppVersion current);

  /// 下载并校验 [release]；全部成功后才会替换正式安装包。
  ///
  /// [onProgress] 汇报已接收字节数与总字节数。下载失败/取消/超时后清理临时
  /// 文件并抛 [AppUpdateException]，可再次调用重试。
  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  });

  /// 打开系统安装器（Android）或官方下载页（Windows）。
  Future<AppInstallStatus> install(AppRelease release);

  /// 打开“安装未知应用”权限设置（Android）。
  Future<void> openInstallSettings();

  /// 打开官方下载页面（Windows）。
  Future<void> openDownload(AppRelease release);

  /// 取消正在进行的下载并清理临时文件；无下载进行时为空操作。
  void cancelDownload();
}
