/// 应用内更新（手动检查 / 应用内下载 / 打开系统安装）公共数据模型与接口。
///
/// 仅供阅读器更新流程使用；不涉及外部文档、书源或 Agent 运行时更新。
library;

/// 支持应用内更新的平台。
enum AppUpdatePlatform { android, windows }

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

/// 一个可用的官方发行版。
class AppRelease {
  const AppRelease({
    required this.version,
    required this.tag,
    required this.url,
    required this.sizeBytes,
    required this.sha256,
  });

  final AppVersion version;

  /// 已校验合法性的 GitHub release tag。
  final String tag;

  /// 官方 `https://github.com/.../releases/download/<tag>/<asset>` 地址。
  final Uri url;

  /// 资产字节数（必须为正且在合理上限内）。
  final int sizeBytes;

  /// 资产 SHA-256，64 位小写十六进制。
  final String sha256;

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

/// 面向 UI 的更新异常；[message] 为简明中文，不包含原始异常、路径或密钥。
class AppUpdateException implements Exception {
  const AppUpdateException(this.message);

  final String message;

  @override
  String toString() => 'AppUpdateException: $message';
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
