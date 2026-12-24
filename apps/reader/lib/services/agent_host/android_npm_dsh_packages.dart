import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'agent_host_errors.dart';
import 'agent_host_layout.dart';
import 'agent_runtime.dart';
import 'android_dsh_catalog.dart';
import 'android_dsh_dependencies.dart';
import 'android_dsh_lock.dart';
import 'android_dsh_tree.dart';
import 'android_dsh_upgrade.dart';
import 'android_embedded_runtime_backend.dart';
import 'android_npm_archive.dart';
import 'runtime_release_catalog.dart';

/// 官方 npm 包名。
const String _mainPackageName = '@deepseek-ai/dsh';

/// payload 内主包相对路径（与 AndroidNpmArchive 的解包落位约定一致）。
const String _mainPackageRelative = 'node_modules/@deepseek-ai/dsh';

/// payload 目录名（位于 `<runtimeDirectory>/payload`）。
const String _payloadDirectoryName = 'payload';

/// 版本目录内元数据文件名。
const String _metadataFileName = 'metadata.json';

/// 元数据格式版本。
const int _metadataSchemaVersion = 1;

/// 运行时平台/架构标签。
const String _runtimePlatform = 'android';
const String _runtimeArch = 'js';

/// 规范版本号：`MAJOR.MINOR.PATCH` 或 `MAJOR.MINOR.PATCH-rc.N`。
final RegExp _canonicalVersionPattern = RegExp(
  r'^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})'
  r'(?:-rc\.(0|[1-9][0-9]{0,8}))?$',
);

final RegExp _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');

/// 包内必需文件（主包内相对路径）。
const List<String> _requiredMainPackageFiles = <String>[
  'package.json',
  'LICENSE',
  'lib/profile-boot.js',
];

/// 主包入口相对路径由锁文件提供，必须是安全的包内相对路径。
bool _isSafeRelativePath(String value) {
  if (value.isEmpty) return false;
  if (value.startsWith('/') || value.startsWith('\\')) return false;
  if (value.contains('\\') || value.contains('\u0000')) return false;
  for (final segment in value.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') return false;
  }
  return true;
}

String _joinLocal(String directory, String relativePath) {
  final base = directory.replaceAll('\\', '/');
  final trimmedBase =
      base.length > 1 && base.endsWith('/') ? base.substring(0, base.length - 1) : base;
  return '$trimmedBase/$relativePath'.replaceAll('/', Platform.pathSeparator);
}

String _toLocalPath(String path) {
  final separator = Platform.pathSeparator;
  return path.replaceAll('/', separator).replaceAll('\\', separator);
}

Future<FileSystemEntityType> _entityType(
  String path, {
  bool followLinks = true,
}) async {
  try {
    return await FileSystemEntity.type(path, followLinks: followLinks);
  } on FileSystemException {
    return FileSystemEntityType.notFound;
  }
}

/// 递归删除我们自建的临时/备份目录，忽略清理失败。
Future<void> _deleteDirectoryQuietly(String path) async {
  final type = await _entityType(path, followLinks: false);
  try {
    if (type == FileSystemEntityType.link) {
      await Link(path).delete();
    } else if (type == FileSystemEntityType.directory) {
      await Directory(path).delete(recursive: true);
    }
  } catch (_) {
    // 清理失败不覆盖原始错误；残留的临时目录不影响其他版本。
  }
}

String _randomSuffix() {
  final random = Random.secure();
  final a = random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
  final b = random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
  return '$a$b';
}

/// 锁文件的只读视图，用于隔离 [AndroidDshLock] 的加载与测试注入。
abstract interface class AndroidDshLockView {
  RuntimeRelease get baseline;

  List<dynamic> get packages;

  String get lockHash;

  String get entry;

  bool isCompatible(AndroidDshPackage package);

  void validatePackageJson(Map<String, dynamic> json, RuntimeRelease release);
}

final class _AndroidDshLockAdapter implements AndroidDshLockView {
  const _AndroidDshLockAdapter(this._lock);

  final AndroidDshLock _lock;

  @override
  RuntimeRelease get baseline => _lock.baseline;

  @override
  List<dynamic> get packages => _lock.packages;

  @override
  String get lockHash => _lock.lockHash;

  @override
  String get entry => _lock.entry;

  @override
  bool isCompatible(AndroidDshPackage package) => _lock.isCompatible(package);

  @override
  void validatePackageJson(Map<String, dynamic> json, RuntimeRelease release) =>
      _lock.validatePackageJson(json, release);
}

typedef AndroidDshLockLoader = Future<AndroidDshLockView> Function();

typedef AndroidDshCatalogCheck = Future<AndroidDshPackage?> Function(
  String currentVersion,
);

typedef AndroidDshCatalogGetVersion = Future<AndroidDshPackage> Function(
  String version,
);

typedef AndroidDshUpgradeResolver = Future<List<dynamic>> Function({
  required List<dynamic> packages,
  required String baselineVersion,
  required String version,
  void Function(int completed, int total)? onProgress,
});

typedef AndroidDshDependenciesInstaller = Future<void> Function({
  required Directory root,
  required List<dynamic> packages,
  void Function(int completed, int total)? onProgress,
});

typedef AndroidNpmArchiveInstaller = Future<void> Function({
  required String packageName,
  required String version,
  required Uri uri,
  required String integrity,
  required Directory destination,
  void Function(int received, int? total)? onProgress,
});

typedef AndroidDshTreeHasher = Future<String> Function(Directory root);

Future<AndroidDshLockView> _loadDefaultLock() async =>
    _AndroidDshLockAdapter(await AndroidDshLock.load());

Future<String> _defaultTreeHasher(Directory root) => androidDshTreeHash(root);

/// Android 单 APK 内嵌 dsh 宿主的 npm 运行时包管理。
///
/// - [baseline]：只读 APK 内置锁文件，不访问在线元数据；
/// - [latest]：经 [AndroidDshCatalog.check] 查询可升级版本并过滤不兼容候选；
/// - [findInstalled]：纯离线复查目标目录（metadata、主包 package.json、
///   必需文件与 payload 全树指纹），不调用 catalog；
/// - [install]：基线版本只依赖锁文件，非基线版本安装前按版本重新比对官方
///   元数据并经 [AndroidDshUpgrade.resolve] 解析子包；下载/解包/依赖安装
///   全部在目标版本同卷临时目录内完成，校验通过后原子替换目标目录。
final class AndroidNpmDshPackages implements AndroidDshPackages {
  factory AndroidNpmDshPackages({
    required AgentHostLayout layout,
    AndroidDshLockLoader? lockLoader,
    AndroidDshCatalog? catalog,
    AndroidDshCatalogCheck? catalogCheck,
    AndroidDshCatalogGetVersion? catalogGetVersion,
    AndroidDshUpgrade? upgrade,
    AndroidDshUpgradeResolver? upgradeResolver,
    AndroidDshDependencies? dependencies,
    AndroidDshDependenciesInstaller? dependenciesInstaller,
    AndroidNpmArchive? archive,
    AndroidNpmArchiveInstaller? archiveInstaller,
    AndroidDshTreeHasher? treeHasher,
  }) {
    final resolvedCatalog =
        (catalogCheck == null || catalogGetVersion == null)
            ? (catalog ?? AndroidDshCatalog())
            : null;
    final resolvedUpgrade =
        upgradeResolver == null ? (upgrade ?? AndroidDshUpgrade()) : null;
    final resolvedDependencies = dependenciesInstaller == null
        ? (dependencies ?? AndroidDshDependencies())
        : null;
    final resolvedArchive =
        archiveInstaller == null ? (archive ?? AndroidNpmArchive()) : null;
    return AndroidNpmDshPackages._(
      layout,
      lockLoader ?? _loadDefaultLock,
      catalogCheck ?? resolvedCatalog!.check,
      catalogGetVersion ?? resolvedCatalog!.getVersion,
      upgradeResolver ?? resolvedUpgrade!.resolve,
      dependenciesInstaller ?? resolvedDependencies!.install,
      archiveInstaller ?? resolvedArchive!.install,
      treeHasher ?? _defaultTreeHasher,
    );
  }

  AndroidNpmDshPackages._(
    this.layout,
    this._lockLoader,
    this._catalogCheck,
    this._catalogGetVersion,
    this._upgradeResolver,
    this._dependenciesInstaller,
    this._archiveInstaller,
    this._treeHasher,
  );

  /// 同一目标目录的安装串行队列（避免并发写同一版本目录）。
  static final Map<String, Future<void>> _installQueues =
      <String, Future<void>>{};

  final AgentHostLayout layout;
  final AndroidDshLockLoader _lockLoader;
  final AndroidDshCatalogCheck _catalogCheck;
  final AndroidDshCatalogGetVersion _catalogGetVersion;
  final AndroidDshUpgradeResolver _upgradeResolver;
  final AndroidDshDependenciesInstaller _dependenciesInstaller;
  final AndroidNpmArchiveInstaller _archiveInstaller;
  final AndroidDshTreeHasher _treeHasher;

  Future<AndroidDshLockView>? _lockFuture;

  Future<AndroidDshLockView> _lock() async {
    final existing = _lockFuture;
    if (existing != null) return existing;
    final future = Future<AndroidDshLockView>.sync(_lockLoader);
    _lockFuture = future;
    try {
      return await future;
    } catch (_) {
      if (identical(_lockFuture, future)) _lockFuture = null;
      rethrow;
    }
  }

  @override
  Future<RuntimeRelease> baseline() async {
    final lock = await _lock();
    return _validatedRelease(lock.baseline);
  }

  @override
  Future<RuntimeRelease?> latest(String currentVersion) async {
    if (!_canonicalVersionPattern.hasMatch(currentVersion)) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        '当前 dsh 版本号无效：$currentVersion',
      );
    }
    final lock = await _lock();
    final AndroidDshPackage? candidate;
    try {
      candidate = await _catalogCheck(currentVersion);
    } on FormatException catch (error) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        '当前 dsh 版本号无效：$currentVersion',
        cause: error,
      );
    }
    if (candidate == null) return null;
    if (!lock.isCompatible(candidate)) return null;
    final release = RuntimeRelease.androidNpm(
      version: candidate.version,
      integrity: candidate.integrity,
      unpackedBytes: candidate.unpackedSize ?? 0,
    );
    _validatedRelease(release);
    if (compareRuntimeVersions(release.runtimeVersion, currentVersion) <= 0) {
      return null;
    }
    return release;
  }

  @override
  Future<ResolvedRuntime?> findInstalled(RuntimeRelease release) async {
    final validated = _validatedRelease(release);
    final targetPath = _targetPath(validated);
    return _serialized(targetPath, () async {
      final lock = await _lock();
      await _recoverBackupIfNeeded(
        release: validated,
        lock: lock,
        targetPath: targetPath,
        version: validated.runtimeVersion,
      );
      return _verifyInstalled(
        release: validated,
        lock: lock,
        targetPath: targetPath,
      );
    });
  }

  @override
  Future<ResolvedRuntime> install(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    final validated = _validatedRelease(release);
    final targetPath = _targetPath(validated);
    return _serialized(targetPath, () => _installLocked(
          validated,
          targetPath: targetPath,
          onProgress: onProgress,
        ));
  }

  Future<ResolvedRuntime> _installLocked(
    RuntimeRelease release, {
    required String targetPath,
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    final lock = await _lock();

    // 0) 若上次提交在替换窗口中断，按精确受控备份名恢复旧目录。
    await _recoverBackupIfNeeded(
      release: release,
      lock: lock,
      targetPath: targetPath,
      version: release.runtimeVersion,
    );

    // 1) 同版本已安装且校验通过：直接复用，不重新下载/联网。
    final existing = await _verifyInstalled(
      release: release,
      lock: lock,
      targetPath: targetPath,
    );
    if (existing != null) {
      onProgress?.call(AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.completed,
        message: 'dsh 运行时 ${release.runtimeVersion} 已安装并通过校验',
      ));
      return existing;
    }

    // 2) 基线版本只依赖锁文件；非基线版本安装前重新比对官方元数据。
    final bool isBaseline = release == lock.baseline;
    if (!isBaseline &&
        release.runtimeVersion == lock.baseline.runtimeVersion) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'dsh 版本 ${release.runtimeVersion} 与基线锁不一致',
      );
    }
    final RuntimeRelease authoritative;
    final List<dynamic> packages;
    if (isBaseline) {
      authoritative = release;
      packages = lock.packages;
    } else {
      onProgress?.call(const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.verifyingArtifact,
        message: '核对官方 dsh 元数据',
      ));
      final AndroidDshPackage pkg;
      try {
        pkg = await _catalogGetVersion(release.runtimeVersion);
      } on AgentHostException {
        rethrow;
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeDownloadFailed,
          '获取 dsh 官方元数据失败',
          cause: error,
        );
      }
      _verifyOfficialPackage(pkg, release, lock);
      authoritative = RuntimeRelease.androidNpm(
        version: pkg.version,
        integrity: pkg.integrity,
        unpackedBytes: pkg.unpackedSize ?? 0,
      );
      try {
        packages = await _upgradeResolver(
          packages: lock.packages,
          baselineVersion: lock.baseline.runtimeVersion,
          version: authoritative.runtimeVersion,
          onProgress: (completed, total) => onProgress?.call(
            AgentRuntimeInstallProgress(
              phase: AgentRuntimeInstallPhase.verifyingArtifact,
              message: '核对依赖 $completed/$total',
            ),
          ),
        );
      } on AgentHostException {
        rethrow;
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeDownloadFailed,
          '解析 dsh 依赖版本失败',
          cause: error,
        );
      }
    }

    // 3) 在目标版本同卷的临时目录内准备 payload 与 metadata。
    final runtimesParent = Directory(targetPath).parent.path;
    final stagingPath = _joinLocal(
      runtimesParent,
      '.dsh-install-${authoritative.runtimeVersion}-${_randomSuffix()}',
    );
    var committed = false;
    try {
      await _prepareParent(runtimesParent);
      await Directory(stagingPath).create();

      final payloadPath = _joinLocal(stagingPath, _payloadDirectoryName);
      final packageRoot = _joinLocal(payloadPath, _mainPackageRelative);
      // 先建父目录：AndroidNpmArchive 要求 destination 不存在且父目录已存在。
      await Directory(Directory(packageRoot).parent.path)
          .create(recursive: true);

      onProgress?.call(const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 0,
        message: '下载 dsh 主包',
      ));
      try {
        await _archiveInstaller(
          packageName: _mainPackageName,
          version: authoritative.runtimeVersion,
          uri: authoritative.uri,
          integrity: authoritative.npmIntegrity!,
          destination: Directory(packageRoot),
          onProgress: (received, total) => onProgress?.call(
            AgentRuntimeInstallProgress(
              phase: AgentRuntimeInstallPhase.downloading,
              receivedBytes: received,
              totalBytes: (total != null && total > 0) ? total : null,
              message: '下载 dsh 主包',
            ),
          ),
        );
      } on AgentHostException {
        rethrow;
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          '下载或解包 dsh 主包失败',
          cause: error,
        );
      }

      if (packages.isNotEmpty) {
        onProgress?.call(AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.extracting,
          message: '准备依赖 0/${packages.length}',
        ));
        try {
          await _dependenciesInstaller(
            root: Directory(payloadPath),
            packages: packages,
            onProgress: (completed, total) => onProgress?.call(
              AgentRuntimeInstallProgress(
                phase: AgentRuntimeInstallPhase.extracting,
                message: '准备依赖 $completed/$total',
              ),
            ),
          );
        } on AgentHostException {
          rethrow;
        } catch (error) {
          throw AgentRuntimeException(
            AgentHostErrorCode.runtimeInstallFailed,
            '安装 dsh 依赖失败',
            cause: error,
          );
        }
      }

      // 4) 校验主包 package.json、入口与必需文件，并计算 payload 全树指纹。
      onProgress?.call(const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.verifyingPayload,
        message: '验证运行时文件',
      ));
      final entryRelative = lock.entry;
      if (!_isSafeRelativePath(entryRelative)) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'dsh 主包入口路径无效',
        );
      }
      final Map<String, dynamic> packageJson;
      try {
        final decoded =
            jsonDecode(await File(_joinLocal(packageRoot, 'package.json'))
                .readAsString());
        if (decoded is! Map) {
          throw const FormatException('package.json 必须是对象');
        }
        packageJson = Map<String, dynamic>.from(decoded);
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'dsh 主包 package.json 无法读取',
          cause: error,
        );
      }
      try {
        lock.validatePackageJson(packageJson, authoritative);
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'dsh 主包 package.json 校验失败',
          cause: error,
        );
      }
      for (final relative in <String>[
        entryRelative,
        ..._requiredMainPackageFiles,
      ]) {
        final type =
            await _entityType(_joinLocal(packageRoot, relative), followLinks: false);
        if (type != FileSystemEntityType.file) {
          throw AgentRuntimeException(
            AgentHostErrorCode.runtimeVerificationFailed,
            'dsh 主包缺少必需文件：$relative',
          );
        }
      }
      final String treeHash;
      try {
        treeHash = await _treeHasher(Directory(payloadPath));
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'dsh 运行时文件校验失败',
          cause: error,
        );
      }
      if (!_sha256HexPattern.hasMatch(treeHash)) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'dsh 运行时文件指纹无效',
        );
      }

      final metadata = <String, Object?>{
        'schemaVersion': _metadataSchemaVersion,
        'release': authoritative.toJson(),
        'lockHash': lock.lockHash,
        'payloadTreeHash': treeHash,
      };
      await File(_joinLocal(stagingPath, _metadataFileName))
          .writeAsString(jsonEncode(metadata), flush: true);

      // 5) 原子替换目标目录（仅替换本版本目录，不动其他版本）。
      final backupPath = await _commitStaging(
        stagingPath: stagingPath,
        targetPath: targetPath,
        runtimesParent: runtimesParent,
        version: authoritative.runtimeVersion,
      );
      committed = true;

      // 6) 先验证新目录，通过后才删除旧目录备份；失败则恢复旧目录。
      ResolvedRuntime? installed;
      try {
        installed = await _verifyInstalled(
          release: authoritative,
          lock: lock,
          targetPath: targetPath,
        );
      } catch (_) {
        installed = null;
      }
      if (installed == null) {
        await _rollbackCommit(targetPath: targetPath, backupPath: backupPath);
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'dsh 运行时 ${authoritative.runtimeVersion} 安装后校验失败',
        );
      }
      if (backupPath != null) {
        await _deleteDirectoryQuietly(backupPath);
      }
      onProgress?.call(AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.completed,
        message: 'dsh 运行时 ${authoritative.runtimeVersion} 安装完成',
      ));
      return installed;
    } finally {
      if (!committed) {
        await _deleteDirectoryQuietly(stagingPath);
      }
    }
  }

  /// 纯离线复查目标版本目录；任何不一致返回 null。
  Future<ResolvedRuntime?> _verifyInstalled({
    required RuntimeRelease release,
    required AndroidDshLockView lock,
    required String targetPath,
  }) async {
    if (await _entityType(targetPath, followLinks: false) !=
        FileSystemEntityType.directory) {
      return null;
    }
    final metadataPath = _joinLocal(targetPath, _metadataFileName);
    if (await _entityType(metadataPath, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final Map<String, dynamic> metadata;
    try {
      final decoded = jsonDecode(await File(metadataPath).readAsString());
      if (decoded is! Map) return null;
      metadata = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return null;
    }
    if (metadata['schemaVersion'] != _metadataSchemaVersion) return null;
    final rawRelease = metadata['release'];
    if (rawRelease is! Map) return null;
    final RuntimeRelease storedRelease;
    try {
      storedRelease =
          RuntimeRelease.fromJson(Map<String, dynamic>.from(rawRelease));
    } catch (_) {
      return null;
    }
    if (storedRelease != release) return null;
    if (metadata['lockHash'] != lock.lockHash) return null;
    final storedTreeHash = metadata['payloadTreeHash'];
    if (storedTreeHash is! String ||
        !_sha256HexPattern.hasMatch(storedTreeHash)) {
      return null;
    }

    final payloadPath = _joinLocal(targetPath, _payloadDirectoryName);
    if (await _entityType(payloadPath, followLinks: false) !=
        FileSystemEntityType.directory) {
      return null;
    }
    final String actualTreeHash;
    try {
      actualTreeHash = await _treeHasher(Directory(payloadPath));
    } catch (_) {
      return null;
    }
    if (actualTreeHash != storedTreeHash) return null;

    final entryRelative = lock.entry;
    if (!_isSafeRelativePath(entryRelative)) return null;
    final packageRoot = _joinLocal(payloadPath, _mainPackageRelative);
    for (final relative in <String>[
      entryRelative,
      ..._requiredMainPackageFiles,
    ]) {
      final type = await _entityType(
        _joinLocal(packageRoot, relative),
        followLinks: false,
      );
      if (type != FileSystemEntityType.file) return null;
    }
    final Map<String, dynamic> packageJson;
    try {
      final decoded = jsonDecode(
        await File(_joinLocal(packageRoot, 'package.json')).readAsString(),
      );
      if (decoded is! Map) return null;
      packageJson = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return null;
    }
    try {
      lock.validatePackageJson(packageJson, release);
    } catch (_) {
      return null;
    }

    return ResolvedRuntime(
      source: AgentRuntimeSource.downloaded,
      platform: _runtimePlatform,
      arch: _runtimeArch,
      executablePath: _joinLocal(packageRoot, entryRelative),
      version: release.runtimeVersion,
      distributionVersion: release.runtimeVersion,
      verification: AgentRuntimeVerification.verified,
    );
  }

  /// 非基线版本安装前按版本重新比对官方元数据，拒绝未知来源。
  void _verifyOfficialPackage(
    AndroidDshPackage pkg,
    RuntimeRelease requested,
    AndroidDshLockView lock,
  ) {
    AgentRuntimeException reject(String reason) => AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'dsh ${requested.runtimeVersion} 官方元数据校验失败：$reason',
        );
    try {
      pkg.validate();
    } on FormatException catch (error) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'dsh ${requested.runtimeVersion} 官方元数据无效',
        cause: error,
      );
    }
    if (pkg.version != requested.runtimeVersion) {
      throw reject('版本不一致');
    }
    if (pkg.integrity != requested.npmIntegrity) {
      throw reject('完整性值不一致');
    }
    if (pkg.uri != requested.uri) {
      throw reject('来源地址不一致');
    }
    if ((pkg.unpackedSize ?? 0) != (requested.unpackedBytes ?? 0)) {
      throw reject('解包大小不一致');
    }
    if (!lock.isCompatible(pkg)) {
      throw reject('与当前锁文件不兼容');
    }
  }

  RuntimeRelease _validatedRelease(RuntimeRelease release) {
    try {
      release.validate();
    } on FormatException catch (error) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        'dsh 运行时版本信息无效：${error.message}',
        cause: error,
      );
    }
    if (!release.isAndroidNpm) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeVerificationFailed,
        '仅支持 Android JS 版 dsh 运行时',
      );
    }
    return release;
  }

  String _targetPath(RuntimeRelease release) => _toLocalPath(
        layout.runtimeDirectory(
          _runtimePlatform,
          _runtimeArch,
          release.runtimeVersion,
        ),
      );

  /// 确认 runtimes 父目录存在且为普通目录（拒绝链接/普通文件）。
  Future<void> _prepareParent(String runtimesParent) async {
    final type = await _entityType(runtimesParent, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      try {
        await Directory(runtimesParent).create(recursive: true);
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          '创建 dsh 运行时目录失败',
          cause: error,
        );
      }
    } else if (type != FileSystemEntityType.directory) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'dsh 运行时目录不可用（非普通目录）',
      );
    }
    if (await _entityType(runtimesParent, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'dsh 运行时目录不可用',
      );
    }
  }

  /// 精确受控的同版本备份名（替换旧目录时使用，替换中断后下次访问据此恢复）。
  String _backupPath(String runtimesParent, String version) =>
      _joinLocal(runtimesParent, '.dsh-old-$version');

  /// 备份内容核验：普通目录且含 payload 目录与 metadata 文件。
  ///
  /// 不跟随链接、不计算全树哈希（避免故障注入或损坏文件阻止恢复）。
  Future<bool> _looksLikeRuntimeBackup(String backupPath) async {
    if (await _entityType(backupPath, followLinks: false) !=
        FileSystemEntityType.directory) {
      return false;
    }
    if (await _entityType(
          _joinLocal(backupPath, _payloadDirectoryName),
          followLinks: false,
        ) !=
        FileSystemEntityType.directory) {
      return false;
    }
    return await _entityType(
          _joinLocal(backupPath, _metadataFileName),
          followLinks: false,
        ) ==
        FileSystemEntityType.file;
  }

  /// 下次访问（install/findInstalled，已在同版本串行区内）时处理精确备份名
  /// `.dsh-old-<version>` 下的旧目录：
  /// - 目标有效：残留备份是旧内容，仅删除普通目录备份；
  /// - 目标无效且备份核验为有效备份：删除已确认无效的普通目录目标后恢复备份；
  /// - 目标是链接/普通文件：不动；
  /// - 备份是链接/普通文件：不动；备份是受控名下的无效普通目录：清理以免阻塞重装。
  Future<void> _recoverBackupIfNeeded({
    required RuntimeRelease release,
    required AndroidDshLockView lock,
    required String targetPath,
    required String version,
  }) async {
    final runtimesParent = Directory(targetPath).parent.path;
    final backupPath = _backupPath(runtimesParent, version);
    final backupType = await _entityType(backupPath, followLinks: false);
    if (backupType == FileSystemEntityType.notFound) return;

    final targetType = await _entityType(targetPath, followLinks: false);
    final targetIsDirectory = targetType == FileSystemEntityType.directory;
    final targetValid = targetIsDirectory &&
        await _verifyInstalled(
              release: release,
              lock: lock,
              targetPath: targetPath,
            ) !=
            null;
    if (targetValid) {
      if (backupType == FileSystemEntityType.directory) {
        await _deleteDirectoryQuietly(backupPath);
      }
      return;
    }
    if (targetType == FileSystemEntityType.link ||
        targetType == FileSystemEntityType.file) {
      return;
    }
    if (!await _looksLikeRuntimeBackup(backupPath)) {
      if (backupType == FileSystemEntityType.directory) {
        await _deleteDirectoryQuietly(backupPath);
      }
      return;
    }
    if (targetIsDirectory) {
      await _deleteDirectoryQuietly(targetPath);
    }
    try {
      await Directory(backupPath).rename(targetPath);
    } catch (_) {
      // 恢复失败时保留备份，等待下次访问重试。
    }
  }

  /// 提交后验证失败：移除刚装入的新目录并恢复旧目录备份。
  Future<void> _rollbackCommit({
    required String targetPath,
    required String? backupPath,
  }) async {
    if (await _entityType(targetPath, followLinks: false) ==
        FileSystemEntityType.directory) {
      await _deleteDirectoryQuietly(targetPath);
    }
    if (backupPath == null) return;
    try {
      await Directory(backupPath).rename(targetPath);
    } catch (_) {
      // 恢复失败时保留备份，下次访问按精确备份名恢复。
    }
  }

  /// 将 staging 原子替换到目标版本目录，返回被移出的旧目录备份路径。
  ///
  /// 目标目录是普通目录（校验未通过的旧版本）时先移到精确备份名
  /// `.dsh-old-<version>`，成功后才由调用方在验证通过后删除；目标是链接或
  /// 普通文件时拒绝，不删除未经确认的内容。
  Future<String?> _commitStaging({
    required String stagingPath,
    required String targetPath,
    required String runtimesParent,
    required String version,
  }) async {
    final targetType = await _entityType(targetPath, followLinks: false);
    if (targetType == FileSystemEntityType.link ||
        targetType == FileSystemEntityType.file) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'dsh 运行时目标路径被非目录内容占用，拒绝替换',
      );
    }
    String? backupPath;
    if (targetType == FileSystemEntityType.directory) {
      backupPath = _backupPath(runtimesParent, version);
      try {
        await Directory(targetPath).rename(backupPath);
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          '移出损坏的 dsh 运行时目录失败',
          cause: error,
        );
      }
    }
    try {
      await Directory(stagingPath).rename(targetPath);
    } catch (error) {
      if (backupPath != null) {
        try {
          await Directory(backupPath).rename(targetPath);
        } catch (_) {
          // 恢复失败时保留备份目录，不删除旧内容。
        }
      }
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        '替换 dsh 运行时目录失败',
        cause: error,
      );
    }
    return backupPath;
  }

  Future<T> _serialized<T>(String key, Future<T> Function() action) async {
    final previous = _installQueues[key];
    final completer = Completer<void>();
    _installQueues[key] = completer.future;
    try {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {
          // 前一个安装的失败不影响后续排队者。
        }
      }
      return await action();
    } finally {
      if (!completer.isCompleted) completer.complete();
      if (identical(_installQueues[key], completer.future)) {
        _installQueues.remove(key);
      }
    }
  }
}
