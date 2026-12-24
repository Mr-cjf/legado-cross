import 'dart:async';
import 'dart:io';

import 'agent_host.dart';
import 'android_dsh_state.dart';
import 'runtime_release_catalog.dart';
import 'runtime_update_backend.dart';

/// Android 内嵌 dsh 的发行包管理（由平台侧实现）。
///
/// 只处理官方 `@deepseek-ai/dsh` npm 发行包（`android`/`js`），安装目录固定为
/// `layout.runtimeDirectory('android', 'js', version)`。
abstract interface class AndroidDshPackages {
  /// 离线固定首装元数据：APK 内置目录里的官方 dsh 发行包。
  Future<RuntimeRelease> baseline();

  /// 官方源上比 [currentVersion] 可用的最新发行包；无更新或不可达时返回
  /// null。实现可自行过滤预发布版本。
  Future<RuntimeRelease?> latest(String currentVersion);

  /// 查找并校验本地已安装的 [release]；未安装或本地验证失败时返回 null
  /// （也可抛错）。
  Future<ResolvedRuntime?> findInstalled(RuntimeRelease release);

  /// 下载并解包 [release] 到其版本目录，返回解包后的运行时（入口与校验结果
  /// 由后端再次复核）。
  Future<ResolvedRuntime> install(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  });
}

final class _StagedAndroidRuntime {
  const _StagedAndroidRuntime({required this.release, required this.runtime});

  final RuntimeRelease release;
  final ResolvedRuntime runtime;
}

/// Android 单 APK 内嵌 dsh 的更新后端。
///
/// 仅管理 App 安装的已验证 `android`/`js` downloaded runtime：
/// - 不实现 [MobileRuntimeBackend]：无需配对，[isMobile] 只表示移动端平台；
/// - [locate] 委托 [ensureInstalled]：空状态按 [AndroidDshPackages.baseline]
///   首装离线基线；已有 pin 且验证通过时直接返回（离线可用）；
/// - 当前 pin 的本地验证失败时，只按同一 pin 重新安装修复，不降级、不回退
///   基线，也不自动切到其它版本；
/// - [check] 只查询 [AndroidDshPackages.latest]，拒绝降级与 stable -> rc，
///   不下载也不改状态；
/// - [stage] 只下载/解包/校验并记住 candidate，不切换 active；
/// - [activate] 仅激活已 stage 且再次校验通过的 candidate，写入
///   `{current: candidate, previous: 旧 pin}`；
/// - [previous] 返回上一 pin 对应运行时（不激活）；[rollback] 激活上一 pin
///   并清空 previous（单次回退）；
/// - 所有有副作用的操作经进程内互斥队列串行执行；状态写入与回读确认见
///   [AndroidDshStateStore]。
final class AndroidEmbeddedRuntimeBackend implements EmbeddedAndroidRuntime {
  AndroidEmbeddedRuntimeBackend({
    required this.layout,
    required this.packages,
    AndroidDshStateStore? stateStore,
  }) : _stateStore = stateStore ?? AndroidDshStateStore(layout: layout);

  static const String supportedPlatform = 'android';
  static const String supportedArch = 'js';

  static final RegExp _canonicalVersion = RegExp(
    r'^(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})\.'
    r'(?:0|[1-9][0-9]{0,8})(?:-rc\.(?:0|[1-9][0-9]{0,8}))?$',
  );
  static final RegExp _controlChars = RegExp(r'[\u0000-\u001F\u007F]');

  final AgentHostLayout layout;
  final AndroidDshPackages packages;
  final AndroidDshStateStore _stateStore;

  Future<void> _queue = Future<void>.value();
  _StagedAndroidRuntime? _staged;

  @override
  bool get isMobile => true;

  /// 与 [ensureInstalled] 等价：解析当前应使用的运行时。
  @override
  Future<ResolvedRuntime?> locate() => ensureInstalled();

  @override
  Future<ResolvedRuntime> ensureInstalled({
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) => _serialize(() => _ensureInstalled(onProgress));

  @override
  Future<RuntimeRelease?> check(ResolvedRuntime current) =>
      _serialize(() => _check(current));

  @override
  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) => _serialize(() => _stage(release, onProgress));

  @override
  Future<void> activate(ResolvedRuntime candidate) =>
      _serialize(() => _activate(candidate));

  @override
  Future<ResolvedRuntime?> previous() => _serialize(_previous);

  @override
  Future<ResolvedRuntime?> rollback() => _serialize(_rollback);

  Future<T> _serialize<T>(Future<T> Function() action) async {
    final previous = _queue;
    final done = Completer<void>();
    _queue = done.future;
    try {
      await previous;
      return await action();
    } finally {
      done.complete();
    }
  }

  Future<ResolvedRuntime> _ensureInstalled(
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  ) async {
    final state = await _stateStore.read();
    final currentPin = state.current;
    if (currentPin != null) {
      final installed = await _probe(currentPin);
      if (installed != null) return installed;
      // 当前版本本地验证失败：只允许按同一 pin 重新安装修复，不降级、
      // 不回退基线；状态文件保持不变。
      return _installVerified(
        currentPin,
        onProgress: onProgress,
        operation: 'repair',
      );
    }
    final baseline = _requireAndroidRelease(
      await _loadBaseline(),
      context: 'baseline',
      code: AgentHostErrorCode.runtimeVerificationFailed,
    );
    final existing = await _probe(baseline);
    if (existing != null) {
      // 本地已有与基线一致且验证通过的安装（如上次写入状态失败）：只补写状态。
      await _stateStore.write(
        AndroidDshState(current: baseline),
        operation: 'first install',
        mirrorBackup: true,
      );
      return existing;
    }
    final installed = await _installVerified(
      baseline,
      onProgress: onProgress,
      operation: 'first install',
    );
    await _stateStore.write(
      AndroidDshState(current: baseline),
      operation: 'first install',
      mirrorBackup: true,
    );
    return installed;
  }

  Future<RuntimeRelease?> _check(ResolvedRuntime current) async {
    _pruneStaleStage(current);
    if (!_isManaged(current)) return null;
    final RuntimeRelease? latest;
    try {
      latest = await packages.latest(current.version);
    } on AgentHostException {
      rethrow;
    } catch (error) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'failed to check android runtime updates: $error',
        cause: error,
      );
    }
    if (latest == null) return null;
    _requireAndroidRelease(
      latest,
      context: 'latest',
      code: AgentHostErrorCode.runtimeVerificationFailed,
    );
    if (compareRuntimeVersions(latest.runtimeVersion, current.version) <= 0) {
      return null;
    }
    if (_isStableToPrerelease(current.version, latest.runtimeVersion)) {
      return null;
    }
    return latest;
  }

  Future<ResolvedRuntime> _stage(
    RuntimeRelease release,
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  ) async {
    _requireAndroidRelease(
      release,
      context: 'stage',
      code: AgentHostErrorCode.runtimeInstallFailed,
    );
    final state = await _stateStore.read();
    final currentPin = state.current;
    final RuntimeRelease basePin;
    if (currentPin != null) {
      final current = await _probe(currentPin);
      if (current == null) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'current runtime ${currentPin.runtimeVersion} failed verification; '
          'repair it before staging an update',
        );
      }
      basePin = currentPin;
    } else {
      basePin = _requireAndroidRelease(
        await _loadBaseline(),
        context: 'baseline',
        code: AgentHostErrorCode.runtimeVerificationFailed,
      );
    }
    if (compareRuntimeVersions(release.runtimeVersion, basePin.runtimeVersion) <=
        0) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'runtime release ${release.runtimeVersion} is not newer than '
        '${basePin.runtimeVersion}',
      );
    }
    if (_isStableToPrerelease(basePin.runtimeVersion, release.runtimeVersion)) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'cannot stage prerelease ${release.runtimeVersion} over stable '
        '${basePin.runtimeVersion}',
      );
    }
    _clearStage();
    final candidate = await _installVerified(
      release,
      onProgress: onProgress,
      operation: 'stage',
    );
    _staged = _StagedAndroidRuntime(release: release, runtime: candidate);
    return candidate;
  }

  Future<void> _activate(ResolvedRuntime candidate) async {
    final staged = _staged;
    if (staged == null) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'no staged runtime to activate',
      );
    }
    if (staged.runtime != candidate) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'candidate does not match the staged runtime '
        '${staged.runtime.version}',
      );
    }
    final verified = await _probe(staged.release);
    if (verified == null || verified != candidate) {
      _clearStage();
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'staged runtime ${staged.release.runtimeVersion} failed '
        're-verification',
      );
    }
    final state = await _stateStore.read();
    final currentPin = state.current;
    if (currentPin != null) {
      if (currentPin == staged.release) {
        // 已经生效（如上次 activate 写入结果未确认）：视为成功。
        _clearStage();
        return;
      }
      final current = await _probe(currentPin);
      if (current == null) {
        // 当前 pin 已损坏：拒绝切换且保留 stage，避免从损坏状态误切版本。
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'current runtime ${currentPin.runtimeVersion} failed verification; '
          'repair it before activating ${staged.release.runtimeVersion}',
        );
      }
      if (compareRuntimeVersions(
            staged.release.runtimeVersion,
            currentPin.runtimeVersion,
          ) <=
          0) {
        _clearStage();
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'staged runtime ${staged.release.runtimeVersion} is not newer than '
          '${currentPin.runtimeVersion}',
        );
      }
    }
    // 写入失败（未提交或未确认）时保留 stage，便于重试。
    await _stateStore.write(
      AndroidDshState(current: staged.release, previous: currentPin),
      operation: 'activate ${staged.release.runtimeVersion}',
      mirrorBackup: true,
    );
    _clearStage();
  }

  Future<ResolvedRuntime?> _previous() async {
    final state = await _stateStore.read();
    final previousPin = state.previous;
    if (previousPin == null) return null;
    return _probe(previousPin);
  }

  Future<ResolvedRuntime?> _rollback() async {
    final state = await _stateStore.read();
    final previousPin = state.previous;
    if (previousPin == null) return null;
    final target = await _probe(previousPin);
    if (target == null) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'previous runtime ${previousPin.runtimeVersion} failed verification',
      );
    }
    await _stateStore.write(
      AndroidDshState(current: previousPin),
      operation: 'rollback ${previousPin.runtimeVersion}',
      mirrorBackup: true,
    );
    _clearStage();
    return target;
  }

  Future<RuntimeRelease> _loadBaseline() async {
    try {
      return await packages.baseline();
    } on AgentHostException {
      rethrow;
    } catch (error) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'failed to load baseline runtime release: $error',
        cause: error,
      );
    }
  }

  /// 校验 [release] 并安装、复核形状与本地验证；失败抛 [AgentHostException]。
  Future<ResolvedRuntime> _installVerified(
    RuntimeRelease release, {
    required void Function(AgentRuntimeInstallProgress progress)? onProgress,
    required String operation,
  }) async {
    final ResolvedRuntime installed;
    try {
      installed = await packages.install(release, onProgress: onProgress);
    } on AgentHostException {
      rethrow;
    } catch (error) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'failed to install runtime ${release.runtimeVersion} ($operation): '
        '$error',
        cause: error,
      );
    }
    final mismatch = _shapeMismatch(installed, release);
    if (mismatch != null) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'installed runtime ${release.runtimeVersion} is invalid ($operation): '
        '$mismatch',
      );
    }
    final verified = await _probe(release);
    if (verified == null) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'installed runtime ${release.runtimeVersion} failed verification '
        '($operation)',
      );
    }
    return verified;
  }

  /// 通过 [AndroidDshPackages.findInstalled] 复核 [release]；返回 null 表示
  /// 未安装、验证失败或形状不符。
  Future<ResolvedRuntime?> _probe(RuntimeRelease release) async {
    final ResolvedRuntime? installed;
    try {
      installed = await packages.findInstalled(release);
    } catch (_) {
      return null;
    }
    if (installed == null) return null;
    if (_shapeMismatch(installed, release) != null) return null;
    return installed;
  }

  RuntimeRelease _requireAndroidRelease(
    RuntimeRelease release, {
    required String context,
    required AgentHostErrorCode code,
  }) {
    try {
      release.validate();
    } on FormatException catch (error) {
      throw AgentRuntimeException(
        code,
        'invalid android runtime release ($context): ${error.message}',
        cause: error,
      );
    }
    if (!release.isAndroidNpm) {
      throw AgentRuntimeException(
        code,
        'unsupported runtime release platform/arch ($context): '
        '${release.platform}/${release.arch}',
      );
    }
    return release;
  }

  String? _shapeMismatch(ResolvedRuntime runtime, RuntimeRelease release) {
    if (runtime.source != AgentRuntimeSource.downloaded) {
      return 'source ${runtime.source.name}';
    }
    if (runtime.verification != AgentRuntimeVerification.verified) {
      return 'verification ${runtime.verification.name}';
    }
    if (runtime.platform != supportedPlatform ||
        runtime.arch != supportedArch) {
      return 'platform/arch ${runtime.platform}/${runtime.arch}';
    }
    if (runtime.version != release.runtimeVersion) {
      return 'version ${runtime.version}';
    }
    if (runtime.distributionVersion != release.distributionVersion) {
      return 'distributionVersion ${runtime.distributionVersion}';
    }
    if (release.runtimeVersion != release.distributionVersion) {
      return 'release version mismatch';
    }
    if (!_entryWithin(runtime.executablePath, release.runtimeVersion)) {
      return 'entry path outside runtime directory';
    }
    return null;
  }

  /// 入口必须在 `runtimes/android-js/<version>` 之下，且原始路径不含 `..`
  /// 段（拒绝路径穿越）。
  bool _entryWithin(String executablePath, String version) {
    if (!_canonicalVersion.hasMatch(version)) return false;
    if (_hasParentSegment(executablePath)) return false;
    final root = _normalizePath(
      layout.runtimeDirectory(supportedPlatform, supportedArch, version),
    );
    final entry = _normalizePath(executablePath);
    if (root == null || entry == null) return false;
    return _isWithin(entry, root);
  }

  bool _isManaged(ResolvedRuntime runtime) =>
      runtime.source == AgentRuntimeSource.downloaded &&
      runtime.verification == AgentRuntimeVerification.verified &&
      runtime.platform == supportedPlatform &&
      runtime.arch == supportedArch &&
      runtime.distributionVersion == runtime.version &&
      _entryWithin(runtime.executablePath, runtime.version);

  void _pruneStaleStage(ResolvedRuntime current) {
    final staged = _staged;
    if (staged == null) return;
    if (!_isManaged(current)) {
      _clearStage();
      return;
    }
    if (compareRuntimeVersions(
          staged.release.runtimeVersion,
          current.version,
        ) <=
        0) {
      _clearStage();
    }
  }

  void _clearStage() {
    _staged = null;
  }

  static bool _isStableToPrerelease(String from, String to) =>
      !from.contains('-') && to.contains('-');

  static bool _hasParentSegment(String raw) {
    if (raw.isEmpty || _controlChars.hasMatch(raw)) return true;
    final slashed = raw.replaceAll('\\', '/');
    return slashed.split('/').any((segment) => segment == '..');
  }

  /// 统一为正斜杠并折叠 `.`/`..`；非绝对路径、含控制字符或越出根返回 null。
  static String? _normalizePath(String raw) {
    if (raw.isEmpty || _controlChars.hasMatch(raw)) return null;
    final slashed = raw.replaceAll('\\', '/');
    final String prefix;
    final String rest;
    if (RegExp(r'^[A-Za-z]:/').hasMatch(slashed)) {
      prefix = slashed.substring(0, 3);
      rest = slashed.substring(3);
    } else if (slashed.startsWith('//')) {
      prefix = '//';
      rest = slashed.substring(2);
    } else if (slashed.startsWith('/')) {
      prefix = '/';
      rest = slashed.substring(1);
    } else {
      return null;
    }
    final segments = <String>[];
    for (final segment in rest.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (segments.isEmpty) return null;
        segments.removeLast();
        continue;
      }
      segments.add(segment);
    }
    return '$prefix${segments.join('/')}';
  }

  static bool _isWithin(String candidate, String root) {
    final c = _comparisonKey(candidate);
    final r = _comparisonKey(root);
    if (c == r) return false;
    final prefix = r.endsWith('/') ? r : '$r/';
    return c.startsWith(prefix);
  }

  static String _comparisonKey(String normalized) =>
      Platform.isWindows ? normalized.toLowerCase() : normalized;
}
