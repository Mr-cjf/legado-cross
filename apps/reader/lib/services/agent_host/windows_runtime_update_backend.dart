import 'agent_host.dart';
import 'runtime_release_catalog.dart';
import 'runtime_installer_impl.dart';
import 'runtime_release_installer.dart';
import 'runtime_update_backend.dart';
import 'runtime_version_store.dart';

/// stage 阶段的可注入签名（生产使用 [RuntimeReleaseInstaller.stage]）。
typedef RuntimeReleaseStager = Future<AgentRuntimeManifest> Function(
  RuntimeRelease release, {
  void Function(AgentRuntimeInstallProgress progress)? onProgress,
});

/// Windows 桌面 runtime 更新后端。
///
/// 仅管理 App 安装的已验证 `win`/`x64` downloaded runtime：
/// - env / pathDev / 未验证 / 非 win x64 来源不检查更新（[check] 返回 null）、
///   不允许 stage / activate；
/// - 只接受比当前（无当前时以 [baseline] 为基准）更新的版本，不降级，
///   拒绝非 `win`/`x64` release；
/// - [check] 只查询 [RuntimeReleaseCatalog.latest]，不下载也不改状态；
/// - [stage] 经 [RuntimeReleaseInstaller.stage] 安装并校验，记住 manifest 与
///   candidate，但不切换 active；
/// - [activate] 要求 candidate 与已 stage 一致，并再次
///   [AgentRuntimeInstaller.findInstalled] 校验，失败不改变 active；
/// - [locate] / [previous] / [rollback] 委托 [RuntimeVersionStore]；
/// - 已过期的 stage（active 已不早于 staged 版本、来源变为非托管、
///   candidate 复验失败、activate 成功、rollback 成功、再次 stage 替换）会被清除。
final class WindowsRuntimeUpdateBackend implements RuntimeUpdateBackend {
  WindowsRuntimeUpdateBackend({
    required AgentHostLayout layout,
    required AgentRuntimeManifest baseline,
    required AgentRuntimeInstaller installer,
    required AgentRuntimeLocator fallback,
    RuntimeReleaseCatalog? catalog,
    RuntimeVersionStore? store,
    RuntimeReleaseInstaller? releaseInstaller,
    RuntimeReleaseStager? stageRelease,
    AgentRuntimeDownloader? downloader,
    Map<String, String>? environment,
  })  : _baseline = baseline,
        _installer = installer,
        _catalog = catalog ?? PyPiRuntimeReleaseCatalog(),
        _store = store ??
            RuntimeVersionStore(
              layout: layout,
              baseline: baseline,
              installer: installer,
              fallback: fallback,
              environment: environment,
              platform: supportedPlatform,
              arch: supportedArch,
            ),
        _stageRelease = stageRelease ??
            (releaseInstaller ??
                    RuntimeReleaseInstaller(
                      layout: layout,
                      baseline: baseline,
                      downloader: downloader,
                    ))
                .stage;

  static const String supportedPlatform = 'win';
  static const String supportedArch = 'x64';

  final AgentRuntimeManifest _baseline;
  final AgentRuntimeInstaller _installer;
  final RuntimeReleaseCatalog _catalog;
  final RuntimeVersionStore _store;
  final RuntimeReleaseStager _stageRelease;

  AgentRuntimeManifest? _stagedManifest;
  ResolvedRuntime? _stagedCandidate;

  @override
  bool get isMobile => false;

  @override
  Future<ResolvedRuntime?> locate() => _store.locate();

  @override
  Future<RuntimeRelease?> check(ResolvedRuntime current) async {
    _pruneExpiredStage(current);
    if (!_isManaged(current)) return null;
    final release = await _catalog.latest(
      platform: supportedPlatform,
      arch: supportedArch,
      currentVersion: current.version,
    );
    if (release == null) return null;
    if (!_isWindowsX64(release.platform, release.arch)) return null;
    release.validate();
    if (compareRuntimeVersions(release.runtimeVersion, current.version) <= 0) {
      return null;
    }
    return release;
  }

  @override
  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    if (!_isWindowsX64(release.platform, release.arch)) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'unsupported runtime release platform/arch: '
        '${release.platform}/${release.arch}',
      );
    }
    release.validate();

    final current = await _store.locate();
    _pruneExpiredStage(current);
    if (current != null && !_isManaged(current)) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'cannot update a non App-managed runtime '
        '(source: ${current.source.name}, '
        'verification: ${current.verification.name}, '
        'platform: ${current.platform}-${current.arch})',
      );
    }
    final baseVersion = current?.version ?? _baseline.runtimeVersion;
    if (compareRuntimeVersions(release.runtimeVersion, baseVersion) <= 0) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'runtime release ${release.runtimeVersion} is not newer than '
        '$baseVersion',
      );
    }

    final manifest = await _stageRelease(release, onProgress: onProgress);
    if (!_isWindowsX64(manifest.platform, manifest.arch) ||
        manifest.runtimeVersion != release.runtimeVersion ||
        manifest.distributionVersion != release.distributionVersion) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'staged manifest does not match release ${release.runtimeVersion}',
      );
    }
    final candidate = await _installer.findInstalled(manifest);
    if (candidate == null ||
        !_isManaged(candidate) ||
        candidate.version != release.runtimeVersion) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'staged runtime ${release.runtimeVersion} failed verification',
      );
    }
    _stagedManifest = manifest;
    _stagedCandidate = candidate;
    return candidate;
  }

  @override
  Future<void> activate(ResolvedRuntime candidate) async {
    final manifest = _stagedManifest;
    final staged = _stagedCandidate;
    if (manifest == null || staged == null) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'no staged runtime to activate',
      );
    }
    if (staged != candidate) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'candidate does not match the staged runtime ${staged.version}',
      );
    }

    final current = await _store.locate();
    if (_stageExpired(current)) {
      _clearStage();
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'staged runtime ${staged.version} is stale',
      );
    }

    final reinstalled = await _installer.findInstalled(manifest);
    if (reinstalled == null ||
        reinstalled != candidate ||
        !_isManaged(reinstalled)) {
      _clearStage();
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'staged runtime ${staged.version} failed re-verification',
      );
    }

    // store.activate 失败时不清理 stage（可重试），active 保持不变。
    await _store.activate(manifest);
    _clearStage();
  }

  @override
  Future<ResolvedRuntime?> previous() async {
    if (!await _isManagedCurrent()) return null;
    return _store.previous();
  }

  @override
  Future<ResolvedRuntime?> rollback() async {
    if (!await _isManagedCurrent()) return null;
    final result = await _store.rollback();
    if (result != null) _clearStage();
    return result;
  }

  /// 当前生效来源必须是 App 管理的已验证 win/x64 下载版本；env（含无效
  /// `LEGADO_DSH_PATH`）或 pathDev 等外部来源不允许检查更新，也不允许
  /// 查看/执行回退，避免把持久化的旧版本误激活。
  Future<bool> _isManagedCurrent() async {
    final ResolvedRuntime? current;
    try {
      current = await _store.locate();
    } on AgentHostException {
      return false;
    }
    return current != null && _isManaged(current);
  }

  bool _stageExpired(ResolvedRuntime? current) {
    final staged = _stagedCandidate;
    if (staged == null) return true;
    if (current == null) return false;
    if (!_isManaged(current)) return true;
    return compareRuntimeVersions(staged.version, current.version) <= 0;
  }

  void _pruneExpiredStage(ResolvedRuntime? current) {
    if (_stagedCandidate == null) return;
    if (_stageExpired(current)) _clearStage();
  }

  void _clearStage() {
    _stagedManifest = null;
    _stagedCandidate = null;
  }

  static bool _isWindowsX64(String platform, String arch) =>
      platform == supportedPlatform && arch == supportedArch;

  static bool _isManaged(ResolvedRuntime runtime) =>
      runtime.source == AgentRuntimeSource.downloaded &&
      runtime.verification == AgentRuntimeVerification.verified &&
      runtime.platform == supportedPlatform &&
      runtime.arch == supportedArch;
}
