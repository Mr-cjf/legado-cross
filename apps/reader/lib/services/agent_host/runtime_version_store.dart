import 'dart:convert';
import 'dart:io';

import 'agent_host_errors.dart';
import 'agent_host_layout.dart';
import 'agent_runtime.dart';
import 'runtime_release_catalog.dart';

/// 内嵌 dsh runtime 独立更新的持久版本存储。
///
/// 负责在打包基线 [baseline] 之上记录已验证的活动版本与前一版本，并在
/// 启动时按以下顺序定位：
/// 1. 非空 `LEGADO_DSH_PATH`：有效文件 → env 运行时；已设置但无效 → 抛
///    `runtimeEnvironmentPathInvalid`（不回退）。
/// 2. 仅当 [platform]/[arch] 与 [baseline] 完全一致时介入：
///    a. 持久活动版本（经 [AgentRuntimeInstaller.findInstalled] 整树校验）；
///    b. 持久前一版本（同上）；
///    c. 打包基线 fallback（[fallback] 处理）。
/// 3. 平台/架构不一致时直接委托 [fallback]。
///
/// 状态文件位于 [AgentHostLayout.rootDirectory] 下，与 `runtimes/` 版本目录
/// 分离；不自动删除任何已安装版本目录。状态写入采用临时文件 + 备份文件的
/// 原子替换，主文件截断/损坏/崩溃缺失时可从备份恢复上一份已验证状态。
final class RuntimeVersionStore implements AgentRuntimeLocator {
  RuntimeVersionStore({
    required this._layout,
    required this._baseline,
    required this._installer,
    required this._fallback,
    Map<String, String>? environment,
    String? platform,
    String? arch,
  }) : _environment = environment ?? Platform.environment,
       platform = platform ?? _defaultPlatform(),
       arch = arch ?? _defaultArch();

  /// 指定 runtime 可执行文件的环境变量名。
  static const String environmentPathKey = 'LEGADO_DSH_PATH';

  /// 状态文件名（位于 [AgentHostLayout.rootDirectory] 下）。
  static const String stateFileName = 'runtime-state.v1.json';

  static const int _stateSchemaVersion = 1;

  final AgentHostLayout _layout;
  final AgentRuntimeManifest _baseline;
  final AgentRuntimeInstaller _installer;
  final AgentRuntimeLocator _fallback;
  final Map<String, String> _environment;

  final String platform;
  final String arch;

  int _tempCounter = 0;

  /// 打包基线 manifest。
  AgentRuntimeManifest get baseline => _baseline;

  /// 状态主文件路径（平台分隔符）。
  String get stateFile =>
      _toLocalPath(_joinPath(_layout.rootDirectory, stateFileName));

  /// 状态备份文件路径。
  String get stateBackupFile => '$stateFile.bak';

  bool get _supportedHere =>
      _baseline.platform == platform && _baseline.arch == arch;

  @override
  Future<ResolvedRuntime?> locate() async {
    final environmentRuntime = await _resolveEnvironment();
    if (environmentRuntime != null) return environmentRuntime;

    if (!_supportedHere) return _fallback.locate();

    final verifier = _Verifier(this);
    final resolution = await _resolveManagedState(verifier);
    final effective = resolution.effective;
    if (effective.verified && effective.runtime != null) {
      // 升级 App 自带基线为更高版本时 effective 退回基线（未核验），
      // 不降级使用旧持久版本。
      return effective.runtime;
    }
    return _fallback.locate();
  }

  /// 激活 [candidate]：
  /// - 仅 [platform]/[arch] 与基线一致时允许；
  /// - 候选清单一律先按基线结构校验（同包/平台/架构、固定 entry/companions
  ///   与 payload 相对路径、dist-info 版本替换、官方 HTTPS 来源/文件名、
  ///   合法版本、size/hash）；
  /// - 仅当候选严格新于「已验证当前版本与基线中的较高者」；
  /// - 必须实际通过 [AgentRuntimeInstaller.findInstalled] 整树校验；
  /// - 记录前一版本（含打包基线）并原子持久化。
  Future<void> activate(AgentRuntimeManifest candidate) async {
    if (!_supportedHere) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'runtime update is not supported on $platform/$arch '
        '(baseline is ${_baseline.platform}/${_baseline.arch})',
      );
    }
    try {
      _validateAgainstBaseline(candidate);
    } on AgentRuntimeException {
      rethrow;
    } catch (error) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'candidate runtime manifest rejected: $error',
        cause: error,
      );
    }

    final verifier = _Verifier(this);
    // 有效运行版本：核验 current，否则核验 previous，且任何时候不低于 baseline。
    final resolution = await _resolveManagedState(verifier);
    final previousManifest = resolution.effective.manifest;
    if (compareRuntimeVersions(
          candidate.runtimeVersion,
          previousManifest.runtimeVersion,
        ) <=
        0) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'candidate runtime ${candidate.runtimeVersion} is not newer than '
        'verified current ${previousManifest.runtimeVersion}',
      );
    }

    final verifiedCandidate = await verifier.verify(candidate);
    if (verifiedCandidate == null) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'candidate runtime ${candidate.runtimeVersion} failed installer '
        'verification',
      );
    }

    await _writeState(
      _RuntimeState(current: candidate, previous: previousManifest),
    );
  }

  /// 返回可回退的上一版本（不改变状态）；无可用前版返回 null。
  Future<ResolvedRuntime?> previous() async {
    if (!_supportedHere) return null;
    final verifier = _Verifier(this);
    final resolution = await _resolveManagedState(verifier);
    final target = await _resolveRollbackTarget(verifier, resolution);
    return target?.runtime;
  }

  /// 显式回退至更低、可用且不低于基线的版本并持久化；无可用前版返回 null。
  ///
  /// 被弃用的旧当前版本不会留在主备任一状态文件中；成功回退后主文件与备份
  /// 均写入同一目标状态，冷启动从任一文件恢复都不会回到弃用版本。
  Future<ResolvedRuntime?> rollback() async {
    if (!_supportedHere) return null;
    final verifier = _Verifier(this);
    final resolution = await _resolveManagedState(verifier);
    final target = await _resolveRollbackTarget(verifier, resolution);
    if (target == null) return null;
    await _writeState(
      _RuntimeState(current: target.manifest, previous: null),
      mirrorBackup: true,
    );
    return target.runtime;
  }

  Future<ResolvedRuntime?> _resolveEnvironment() async {
    final environmentPath = _environment[environmentPathKey];
    if (environmentPath == null || environmentPath.trim().isEmpty) {
      return null;
    }
    final type = await FileSystemEntity.type(environmentPath);
    if (type != FileSystemEntityType.file) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeEnvironmentPathInvalid,
        '$environmentPathKey does not point to an existing file: '
        '$environmentPath',
      );
    }
    return ResolvedRuntime(
      source: AgentRuntimeSource.env,
      platform: platform,
      arch: arch,
      executablePath: environmentPath,
      version: 'unknown',
      distributionVersion: null,
      verification: AgentRuntimeVerification.unverified,
    );
  }

  /// 单次操作内统一解析有效运行版本：
  /// 先核验 current，失败才核验 previous；两者均不可用或低于基线时退回
  /// baseline（未核验，仅作为版本下限）。同一 manifest 在单次操作内至多
  /// 通过 [verifier] 核验一次。
  Future<_RuntimeResolution> _resolveManagedState(_Verifier verifier) async {
    final state = await _readState();

    _VerifiedRuntime? verifiedCurrent;
    final currentManifest = state?.current;
    if (currentManifest != null) {
      final runtime = await verifier.verify(currentManifest);
      if (runtime != null) {
        verifiedCurrent = _VerifiedRuntime(currentManifest, runtime);
      }
    }

    _VerifiedRuntime? verifiedPrevious;
    if (verifiedCurrent == null) {
      final previousManifest = state?.previous;
      if (previousManifest != null) {
        final runtime = await verifier.verify(previousManifest);
        if (runtime != null) {
          verifiedPrevious = _VerifiedRuntime(previousManifest, runtime);
        }
      }
    }

    final candidate = verifiedCurrent ?? verifiedPrevious;
    final _EffectiveRuntime effective;
    if (candidate != null &&
        compareRuntimeVersions(
              _baseline.runtimeVersion,
              candidate.runtime.version,
            ) <=
            0) {
      effective = _EffectiveRuntime(
        manifest: candidate.manifest,
        runtime: candidate.runtime,
        verified: true,
      );
    } else {
      effective = _EffectiveRuntime(
        manifest: _baseline,
        runtime: null,
        verified: false,
      );
    }

    return _RuntimeResolution(state: state, effective: effective);
  }

  /// 回退目标必须：可经 installer 核验、严格低于有效运行版本、且不低于
  /// 打包基线；不会返回实际正在运行的版本或更高版本。
  Future<_RollbackTarget?> _resolveRollbackTarget(
    _Verifier verifier,
    _RuntimeResolution resolution,
  ) async {
    final state = resolution.state;
    if (state == null) return null;
    final effective = resolution.effective;
    if (!effective.verified) {
      // 实际回退位置已是基线（版本下限），不存在更低且不低于基线的版本。
      return null;
    }
    final runningVersion = effective.manifest.runtimeVersion;

    final previousManifest = state.previous;
    if (previousManifest != null && previousManifest != effective.manifest) {
      final previousRuntime = await verifier.verify(previousManifest);
      if (previousRuntime != null &&
          _isValidRollbackTarget(previousRuntime.version, runningVersion)) {
        return _RollbackTarget(previousManifest, previousRuntime);
      }
    }

    final baselineRuntime = await verifier.verify(_baseline);
    if (baselineRuntime != null &&
        _isValidRollbackTarget(baselineRuntime.version, runningVersion)) {
      return _RollbackTarget(_baseline, baselineRuntime);
    }
    return null;
  }

  bool _isValidRollbackTarget(String targetVersion, String runningVersion) {
    return compareRuntimeVersions(targetVersion, _baseline.runtimeVersion) >=
            0 &&
        compareRuntimeVersions(targetVersion, runningVersion) < 0;
  }

  /// 先 validate 再对照基线校验；失败抛
  /// [AgentRuntimeException]（`runtimeVerificationFailed`）。
  void _validateAgainstBaseline(AgentRuntimeManifest manifest) {
    manifest.validate();
    final baseline = _baseline;
    if (manifest.platform != platform ||
        manifest.arch != arch ||
        manifest.platform != baseline.platform ||
        manifest.arch != baseline.arch) {
      _reject(
        'manifest platform/arch ${manifest.platform}/${manifest.arch} does not '
        'match ${baseline.platform}/${baseline.arch}',
      );
    }

    final uri = Uri.tryParse(manifest.artifact.url);
    if (uri == null) _reject('artifact.url is not a valid URI');
    final release = RuntimeRelease(
      runtimeVersion: manifest.runtimeVersion,
      distributionVersion: manifest.distributionVersion,
      platform: manifest.platform,
      arch: manifest.arch,
      uri: uri,
      sizeBytes: manifest.artifact.sizeBytes,
      sha256: manifest.artifact.sha256,
    );
    try {
      release.validate();
    } catch (error) {
      _reject('runtime release rejected: $error', cause: error);
    }
    if (manifest.artifact.fileName != release.fileName) {
      _reject(
        'artifact.fileName must be official wheel name ${release.fileName}',
      );
    }

    if (manifest.artifact.kind != baseline.artifact.kind ||
        manifest.artifact.packageName != baseline.artifact.packageName) {
      _reject('artifact must describe the same package as the baseline');
    }
    if (manifest.artifact.version != manifest.distributionVersion) {
      _reject(
        'artifact.version ${manifest.artifact.version} must equal '
        'distributionVersion ${manifest.distributionVersion}',
      );
    }
    if (manifest.source.registry != baseline.source.registry ||
        manifest.source.indexUrl != baseline.source.indexUrl) {
      _reject('manifest source must match the official baseline source');
    }

    if (manifest.entry.path != baseline.entry.path) {
      _reject('entry.path must stay fixed: ${manifest.entry.path}');
    }
    if (manifest.companions.length != baseline.companions.length) {
      _reject('companions count must match the baseline');
    }
    for (var i = 0; i < baseline.companions.length; i++) {
      if (manifest.companions[i].path != baseline.companions[i].path) {
        _reject(
          'companions[$i].path must stay fixed: '
          '${manifest.companions[i].path}',
        );
      }
    }

    if (manifest.payload.length != baseline.payload.length) {
      _reject('payload file count must match the baseline');
    }
    final fromDistribution = baseline.distributionVersion;
    final toDistribution = manifest.distributionVersion;
    for (var i = 0; i < baseline.payload.length; i++) {
      final expected = _replaceDistributionVersion(
        baseline.payload[i].path,
        fromDistribution,
        toDistribution,
      );
      if (manifest.payload[i].path != expected) {
        _reject(
          'payload[$i].path must stay fixed ($expected): '
          '${manifest.payload[i].path}',
        );
      }
    }
    final expectedLicensePath = _replaceDistributionVersion(
      baseline.licenses.licensePath,
      fromDistribution,
      toDistribution,
    );
    if (manifest.licenses.licensePath != expectedLicensePath) {
      _reject('licenses.licensePath must stay fixed ($expectedLicensePath)');
    }
    final expectedNoticesPath = _replaceDistributionVersion(
      baseline.licenses.thirdPartyNoticesPath,
      fromDistribution,
      toDistribution,
    );
    if (manifest.licenses.thirdPartyNoticesPath != expectedNoticesPath) {
      _reject(
        'licenses.thirdPartyNoticesPath must stay fixed ($expectedNoticesPath)',
      );
    }
  }

  String _replaceDistributionVersion(
    String path,
    String fromDistribution,
    String toDistribution,
  ) {
    if (fromDistribution == toDistribution) return path;
    final from = '-$fromDistribution.dist-info';
    if (!path.contains(from)) return path;
    return path.replaceAll(from, '-$toDistribution.dist-info');
  }

  Never _reject(String message, {Object? cause}) {
    throw AgentRuntimeException(
      AgentHostErrorCode.runtimeVerificationFailed,
      message,
      cause: cause,
    );
  }

  /// 经 installer 整树校验 manifest；并交叉核对返回来源、平台、版本与
  /// 可执行路径，不信任任意自定义 executablePath。
  Future<ResolvedRuntime?> _verifyInstalled(
    AgentRuntimeManifest manifest,
  ) async {
    try {
      manifest.validate();
      if (!_isSafeSegment(manifest.platform) ||
          !_isSafeSegment(manifest.arch) ||
          !_isSafeSegment(manifest.runtimeVersion)) {
        return null;
      }
      final resolved = await _installer.findInstalled(manifest);
      if (resolved == null) return null;
      if (resolved.source != AgentRuntimeSource.downloaded ||
          resolved.verification != AgentRuntimeVerification.verified) {
        return null;
      }
      if (resolved.platform != manifest.platform ||
          resolved.arch != manifest.arch ||
          resolved.version != manifest.runtimeVersion ||
          resolved.distributionVersion != manifest.distributionVersion) {
        return null;
      }
      final expectedPath = _expectedExecutablePath(manifest);
      if (_normalizePath(resolved.executablePath) !=
          _normalizePath(expectedPath)) {
        return null;
      }
      return resolved;
    } catch (_) {
      return null;
    }
  }

  String _expectedExecutablePath(AgentRuntimeManifest manifest) {
    final directory = _toLocalPath(
      _layout.runtimeDirectory(
        manifest.platform,
        manifest.arch,
        manifest.runtimeVersion,
      ),
    );
    final separator = Platform.pathSeparator;
    var base = directory;
    while (base.length > 1 && base.endsWith(separator)) {
      base = base.substring(0, base.length - 1);
    }
    final relative = manifest.entry.path.replaceAll('/', separator);
    if (base.isEmpty) return relative;
    if (base == separator) return '$base$relative';
    return '$base$separator$relative';
  }

  bool _isSafeSegment(String segment) =>
      segment.isNotEmpty &&
      segment != '.' &&
      segment != '..' &&
      !segment.contains('/') &&
      !segment.contains(r'\') &&
      !segment.contains('\u0000');

  // ---------------------------------------------------------------------------
  // 状态持久化：主文件 + 备份文件，临时文件原子替换。
  // ---------------------------------------------------------------------------

  Future<_RuntimeState?> _readState() async {
    final primary = await _tryReadStateFile(stateFile);
    if (primary != null) return primary;
    return _tryReadStateFile(stateBackupFile);
  }

  Future<_RuntimeState?> _tryReadStateFile(String path) async {
    try {
      final type = await FileSystemEntity.type(path);
      if (type != FileSystemEntityType.file) return null;
      final text = await File(path).readAsString();
      final decoded = jsonDecode(text);
      if (decoded is! Map) return null;
      final map = <String, Object?>{};
      for (final entry in decoded.entries) {
        if (entry.key is! String) return null;
        map[entry.key as String] = entry.value;
      }
      if (map['schemaVersion'] != _stateSchemaVersion) return null;
      final current = _decodeStateManifest(map['current']);
      var previous = _decodeStateManifest(map['previous']);
      if (current == null && previous == null) return null;
      if (current != null && previous != null) {
        try {
          if (compareRuntimeVersions(
                previous.runtimeVersion,
                current.runtimeVersion,
              ) >=
              0) {
            previous = null;
          }
        } on FormatException {
          previous = null;
        }
      }
      return _RuntimeState(current: current, previous: previous);
    } catch (_) {
      return null;
    }
  }

  AgentRuntimeManifest? _decodeStateManifest(Object? raw) {
    if (raw is! Map) return null;
    try {
      final map = <String, Object?>{};
      for (final entry in raw.entries) {
        if (entry.key is! String) return null;
        map[entry.key as String] = entry.value;
      }
      final manifest = AgentRuntimeManifest.fromJson(map);
      _validateAgainstBaseline(manifest);
      return manifest;
    } catch (_) {
      return null;
    }
  }

  /// 原子持久化状态。
  ///
  /// - 普通写入（activate）：备份轮换为旧主文件的有效状态，再原子换入新主文件；
  /// - [mirrorBackup]（rollback）：主文件与备份都写入同一目标状态，避免弃用
  ///   的旧当前版本留在备份中被冷启动恢复。
  ///
  /// 所有替换都先保留目标旧文件（重命名为 `.old`）再换入临时文件，换入失败
  /// 时恢复旧文件；绝不先删除目标导致不可恢复。
  Future<void> _writeState(
    _RuntimeState state, {
    bool mirrorBackup = false,
  }) async {
    final current = state.current;
    if (current == null) {
      throw AgentStoreException('runtime state requires a current manifest');
    }
    _validateAgainstBaseline(current);
    final previous = state.previous;
    if (previous != null) _validateAgainstBaseline(previous);

    final payload = const JsonEncoder.withIndent('  ')
        .convert(<String, Object?>{
          'schemaVersion': _stateSchemaVersion,
          'current': current.toJson(),
          'previous': previous?.toJson(),
        });

    final path = stateFile;
    final backup = stateBackupFile;
    final tempPrimary = File('$path.${_tempSuffix()}.tmp');
    final tempBackup = File('$backup.${_tempSuffix()}.tmp');
    try {
      await File(path).parent.create(recursive: true);
      final primaryType = await FileSystemEntity.type(path);
      if (primaryType != FileSystemEntityType.notFound &&
          primaryType != FileSystemEntityType.file) {
        throw FileSystemException(
          'runtime state path is not a regular file',
          path,
        );
      }

      await tempPrimary.writeAsString(payload, flush: true);
      await _checkTempStateFile(tempPrimary);

      if (mirrorBackup) {
        // 先写备份再换主文件：
        // - 备份写失败：主文件保持旧状态，操作失败无副作用；
        // - 备份成功但主文件换入前中断：主文件仍为旧状态（或缺失时由备份
        //   恢复为回退目标），不会恢复被弃用版本；
        // - 主文件换入失败：恢复旧主文件，主文件仍可正常读取。
        await tempBackup.writeAsString(payload, flush: true);
        await _checkTempStateFile(tempBackup);
        await _swapFile(tempBackup, backup);
        await _swapFile(tempPrimary, path);
      } else {
        if (primaryType == FileSystemEntityType.file) {
          // 仅在主文件当前为有效状态时轮换备份，避免用损坏内容覆盖可用备份。
          final existing = await _tryReadStateFile(path);
          if (existing != null && existing.current != null) {
            await tempBackup.writeAsBytes(
              await File(path).readAsBytes(),
              flush: true,
            );
            await _swapFile(tempBackup, backup);
          }
        }
        await _swapFile(tempPrimary, path);
      }
    } on AgentRuntimeException {
      rethrow;
    } on AgentStoreException {
      rethrow;
    } catch (error) {
      throw AgentStoreException(
        'failed to persist runtime state: $error',
        cause: error,
      );
    } finally {
      await _deleteQuietly(tempPrimary);
      await _deleteQuietly(tempBackup);
    }
  }

  Future<void> _checkTempStateFile(File temp) async {
    final decoded = jsonDecode(await temp.readAsString());
    if (decoded is! Map) {
      throw const FormatException('temporary runtime state is not an object');
    }
  }

  /// 保留旧目标的原子换入：目标存在时先重命名为 `.old`，再换入新文件；换入
  /// 失败把旧文件放回目标。成功后清理 `.old`。不使用「删除目标再重命名」。
  Future<void> _swapFile(File temp, String targetPath) async {
    final targetType = await FileSystemEntity.type(targetPath);
    if (targetType == FileSystemEntityType.notFound) {
      await temp.rename(targetPath);
      return;
    }
    if (targetType != FileSystemEntityType.file) {
      throw FileSystemException(
        'state target is not a regular file',
        targetPath,
      );
    }
    final oldPath = '$targetPath.${_tempSuffix()}.old';
    await File(targetPath).rename(oldPath);
    try {
      await temp.rename(targetPath);
    } catch (_) {
      // 换入失败：恢复旧目标文件，保留旧版本可恢复。
      try {
        if (await FileSystemEntity.type(targetPath) ==
            FileSystemEntityType.notFound) {
          await File(oldPath).rename(targetPath);
        }
      } catch (_) {
        // 恢复失败时旧文件仍保留在 oldPath，不删除。
      }
      rethrow;
    }
    await _deleteQuietly(File(oldPath));
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 清理是 best-effort。
    }
  }

  String _tempSuffix() =>
      '${DateTime.now().microsecondsSinceEpoch}_${_tempCounter++}';

  String _toLocalPath(String path) {
    final separator = Platform.pathSeparator;
    return path.replaceAll('/', separator).replaceAll(r'\', separator);
  }

  String _joinPath(String base, String name) {
    var root = base.replaceAll(r'\', '/');
    while (root.length > 1 && root.endsWith('/')) {
      root = root.substring(0, root.length - 1);
    }
    if (root.isEmpty) return name;
    if (root == '/') return '/$name';
    return '$root/$name';
  }

  String _normalizePath(String path) => path.replaceAll(r'\', '/');
}

final class _RuntimeState {
  const _RuntimeState({required this.current, required this.previous});

  final AgentRuntimeManifest? current;
  final AgentRuntimeManifest? previous;
}

/// 单次公开操作内的 installer 校验缓存（不跨操作复用）：同一 manifest 最多
/// 调用一次 [AgentRuntimeInstaller.findInstalled]。
final class _Verifier {
  _Verifier(this._store);

  final RuntimeVersionStore _store;
  final Map<AgentRuntimeManifest, Future<ResolvedRuntime?>> _cache =
      <AgentRuntimeManifest, Future<ResolvedRuntime?>>{};

  Future<ResolvedRuntime?> verify(AgentRuntimeManifest manifest) {
    final existing = _cache[manifest];
    if (existing != null) return existing;
    final future = _store._verifyInstalled(manifest);
    _cache[manifest] = future;
    return future;
  }
}

final class _VerifiedRuntime {
  const _VerifiedRuntime(this.manifest, this.runtime);

  final AgentRuntimeManifest manifest;
  final ResolvedRuntime runtime;
}

final class _EffectiveRuntime {
  const _EffectiveRuntime({
    required this.manifest,
    required this.runtime,
    required this.verified,
  });

  /// 有效运行版本对应的 manifest；[verified] 为 false 时为打包基线下限。
  final AgentRuntimeManifest manifest;
  final ResolvedRuntime? runtime;
  final bool verified;
}

final class _RuntimeResolution {
  const _RuntimeResolution({required this.state, required this.effective});

  final _RuntimeState? state;
  final _EffectiveRuntime effective;
}

final class _RollbackTarget {
  const _RollbackTarget(this.manifest, this.runtime);

  final AgentRuntimeManifest manifest;
  final ResolvedRuntime runtime;
}

String _defaultPlatform() {
  if (Platform.isWindows) return 'win';
  if (Platform.isLinux) return 'linux';
  if (Platform.isMacOS) return 'macos';
  return Platform.operatingSystem;
}

String _defaultArch() {
  final version = Platform.version.toLowerCase();
  if (version.contains('arm64') || version.contains('aarch64')) {
    return 'arm64';
  }
  return 'x64';
}
