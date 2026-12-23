import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'agent_host_errors.dart';
import 'agent_host_layout.dart';
import 'agent_runtime.dart';
import 'runtime_installer_impl.dart';
import 'runtime_release_catalog.dart';
import 'zip_extract.dart';

const String _releasePlatform = 'win';
const String _releaseArch = 'x64';
const String _wheelSuffix = '-py3-none-win_amd64.whl';
const String _officialReleaseHost = 'files.pythonhosted.org';
const int _defaultUnpackedLimitBytes = 512 * 1024 * 1024;
const int _minimumUnpackedLimitBytes = 64 * 1024 * 1024;

final RegExp _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');
final RegExp _safeVersionPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]*$');
final RegExp _distInfoDirPattern = RegExp(
  r'^([a-z0-9_]+)-([A-Za-z0-9._+]+)\.dist-info$',
);
final RegExp _packageNameSeparatorPattern = RegExp(r'[-_.]+');
final RegExp _pep440Pattern = RegExp(
  r'^v?(\d+(?:[._-]\d+)*)(?:[._-]?(a|alpha|b|beta|c|rc|pre|preview)[._-]?(\d+))?'
  r'(?:[._-]?(post|rev|r)[._-]?(\d+))?(?:[._-]?dev[._-]?(\d+))?'
  r'(?:\+([a-z0-9._-]+))?$',
  caseSensitive: false,
);
final RegExp _mitWordPattern = RegExp(
  r'(?<![A-Za-z])MIT(?![A-Za-z])',
  caseSensitive: false,
);
final RegExp _hexBytePattern = RegExp(r'^[0-9a-fA-F]{2}$');
// PyPI files.pythonhosted.org URL 的摘要段按 2/2/60 拆分为目录与文件名段。
final RegExp _hexDigestPattern = RegExp(r'^[0-9a-fA-F]{60}$');

final Random _suffixRandom = Random.secure();
int _suffixCounter = 0;

String _randomSuffix() {
  final time = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final noise = _suffixRandom.nextInt(1 << 30).toRadixString(36);
  final counter = (_suffixCounter++).toRadixString(36);
  return '$time$noise$counter';
}

AgentRuntimeException _verificationError(String message, [Object? cause]) =>
    AgentRuntimeException(
      AgentHostErrorCode.runtimeVerificationFailed,
      message,
      cause: cause,
    );

/// 独立 runtime 版本更新安装器：把官方 PyPI 新版 wheel 安装为独立的
/// 版本候选目录（`runtimes/win-x64/<runtimeVersion>/`），返回可用于
/// [AgentRuntimeInstaller.findInstalled] 再次校验的版本特定 manifest。
///
/// 仅接受经 [RuntimeRelease.validate] 的 Windows x64 官方 wheel，且版本
/// 必须严格新于打包基线 [baseline]；不覆盖旧版本、当前版本或已存在的
/// 目标版本目录。下载的制品在解析前按 release 清单校验尺寸与 sha256，
/// 随后在 isolate 中安全解包到 staging，并复用
/// [DefaultAgentRuntimeInstaller.installFromStaged] 的精确树校验与原子落位。
/// 目标版本目录已存在时，先用本次已校验 wheel 生成的 manifest 经
/// [AgentRuntimeInstaller.findInstalled] 做整树核对：完全一致才复用并清理
/// staging，否则保留目录并报错提示清理该版本后重试。
final class RuntimeReleaseInstaller {
  RuntimeReleaseInstaller({
    required this._layout,
    required AgentRuntimeManifest baseline,
    AgentRuntimeDownloader? downloader,
    this.downloadTimeout = const Duration(minutes: 10),
    int? maxUnpackedBytes,
  })  : _baseline = baseline,
        _downloader = downloader ??
            HttpAgentRuntimeDownloader(
              totalTimeout: downloadTimeout,
              redirectAllowed: _isOfficialReleaseRedirect,
            ),
        _maxUnpackedBytes =
            maxUnpackedBytes ?? _defaultMaxUnpackedBytes(baseline);

  final AgentHostLayout _layout;
  final AgentRuntimeManifest _baseline;
  final AgentRuntimeDownloader _downloader;
  final Duration downloadTimeout;
  final int _maxUnpackedBytes;
  final Map<String, Future<AgentRuntimeManifest>> _inFlight =
      <String, Future<AgentRuntimeManifest>>{};

  Future<AgentRuntimeManifest> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) {
    final _ReleasePlan plan;
    try {
      plan = _ReleasePlan.from(release: release, baseline: _baseline);
    } catch (error, stackTrace) {
      return Future<AgentRuntimeManifest>.error(error, stackTrace);
    }
    final key = '${plan.platform}/${plan.arch}/${plan.runtimeVersion}/'
        '${plan.distributionVersion}/${plan.sha256}/${plan.sizeBytes}/${plan.uri}';
    final existing = _inFlight[key];
    if (existing != null) return existing;
    late final Future<AgentRuntimeManifest> tracked;
    tracked = _stage(plan, onProgress).whenComplete(() {
      if (identical(_inFlight[key], tracked)) _inFlight.remove(key);
    });
    _inFlight[key] = tracked;
    return tracked;
  }

  Future<AgentRuntimeManifest> _stage(
    _ReleasePlan plan,
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  ) async {
    final targetDirectory = _localize(
      _layout.runtimeDirectory(plan.platform, plan.arch, plan.runtimeVersion),
    );

    final suffix = _randomSuffix();
    final downloadsDirectory = _localize(_layout.downloadsDirectory);
    final runtimesDirectory = _localize(_layout.runtimesDirectory);
    final parentDirectory = _joinLocal(
      runtimesDirectory,
      '${plan.platform}-${plan.arch}',
    );
    final partPath = _joinLocal(
      downloadsDirectory,
      '${plan.fileName}.$suffix.part',
    );
    final stagingPath = _joinLocal(
      parentDirectory,
      '.staging-${plan.runtimeVersion}-$suffix',
    );
    final installer = DefaultAgentRuntimeInstaller(
      layout: _layout,
      manifest: _baseline,
      downloader: _downloader,
    );
    var committed = false;
    try {
      try {
        await Directory(downloadsDirectory).create(recursive: true);
        await Directory(runtimesDirectory).create(recursive: true);
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to create runtime directories: $error',
          cause: error,
        );
      }

      // 1) 下载到独立临时文件，限制整体超时。
      onProgress?.call(
        AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.downloading,
          receivedBytes: 0,
          totalBytes: plan.sizeBytes,
        ),
      );
      final downloadFuture = _downloader.download(
        plan.uri,
        partPath,
        expectedSizeBytes: plan.sizeBytes,
        onProgress: (received, total) => onProgress?.call(
          AgentRuntimeInstallProgress(
            phase: AgentRuntimeInstallPhase.downloading,
            receivedBytes: received,
            totalBytes: total,
          ),
        ),
      );
      try {
        await downloadFuture.timeout(downloadTimeout);
      } on TimeoutException catch (error) {
        downloadFuture
            .whenComplete(() => _deleteFileQuietly(partPath))
            .ignore();
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeDownloadFailed,
          'runtime download timed out after ${downloadTimeout.inMilliseconds} ms',
          cause: error,
        );
      } on AgentRuntimeException {
        rethrow;
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeDownloadFailed,
          'runtime download failed: $error',
          cause: error,
        );
      }

      // 2) 解析前先按 release（PyPI 最新清单）校验制品尺寸与 sha256。
      onProgress?.call(
        const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.verifyingArtifact,
        ),
      );
      final artifactProblem = await _verifyArtifact(
        partPath,
        expectedSize: plan.sizeBytes,
        expectedSha256: plan.sha256,
      );
      if (artifactProblem != null) {
        throw _verificationError(
          'runtime artifact verification failed: $artifactProblem',
        );
      }

      // 3) 在 isolate 中安全解包到 staging，并计算落位文件哈希、读取 METADATA。
      onProgress?.call(
        const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.extracting,
        ),
      );
      try {
        await Directory(stagingPath).create(recursive: true);
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to create runtime staging directory: $error',
          cause: error,
        );
      }
      final zipPath = partPath;
      final stagingDirectory = stagingPath;
      final includePaths = plan.payloadPaths;
      final maxUnpackedBytes = _maxUnpackedBytes;
      final metadataPath = plan.metadataPath;
      final Map<String, Object?> extraction;
      try {
        extraction = await Isolate.run(
          () => _extractReleaseWheel(<String, Object?>{
            'zipPath': zipPath,
            'stagingPath': stagingDirectory,
            'includePaths': includePaths,
            'maxUnpackedBytes': maxUnpackedBytes,
            'metadataPath': metadataPath,
          }),
        );
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to extract runtime archive: $error',
          cause: error,
        );
      }
      if (extraction['ok'] != true) {
        final kind = extraction['kind'] as String? ?? 'install';
        final message = extraction['message'] as String? ?? 'unknown error';
        if (kind == 'zip') {
          throw _verificationError('runtime archive rejected: $message');
        }
        if (kind == 'metadata' || kind == 'verification') {
          throw _verificationError('runtime payload verification failed: $message');
        }
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to extract runtime archive: $message',
        );
      }
      final files = _parseExtractionFiles(
        extraction['files'],
        plan.payloadPaths,
      );
      final metadataText = extraction['metadata'];
      if (metadataText is! String) {
        throw _verificationError('METADATA could not be read as text');
      }
      _validateMetadata(metadataText, plan: plan);
      final manifest = _buildManifest(plan, files);

      // 4) 目标不存在时复用精确树校验 + 原子落位（不重复下载、不重复解包）；
      // 目标已存在时绝不覆盖/删除或信任它：仅用本次已校验 wheel 构造的
      // manifest 对既有目录做整树核对，完全一致才复用。
      final targetType = await _entityType(
        targetDirectory,
        followLinks: false,
      );
      if (targetType == FileSystemEntityType.notFound) {
        await installer.installFromStaged(
          manifest,
          stagingPath,
          onProgress: onProgress,
        );
        committed = true;
        return manifest;
      }
      if (targetType != FileSystemEntityType.directory) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'existing runtime path for ${plan.runtimeVersion} is not a regular '
          'directory ($targetType); remove that version and retry: '
          '$targetDirectory',
        );
      }
      onProgress?.call(
        const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.verifyingPayload,
        ),
      );
      final existing = await installer.findInstalled(manifest);
      if (existing == null) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'existing runtime directory for ${plan.runtimeVersion} failed '
          'integrity verification (missing, modified, or unexpected files, or '
          'links); remove that version directory and retry: $targetDirectory',
        );
      }
      await _deleteDirectoryQuietly(stagingPath);
      committed = true;
      onProgress?.call(
        AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.completed,
          receivedBytes: plan.sizeBytes,
          totalBytes: plan.sizeBytes,
        ),
      );
      return manifest;
    } on AgentRuntimeException {
      rethrow;
    } catch (error) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'runtime install failed: $error',
        cause: error,
      );
    } finally {
      await _deleteFileQuietly(partPath);
      if (!committed) {
        await _deleteDirectoryQuietly(stagingPath);
        await _deleteDirectoryIfEmptyQuietly(parentDirectory);
      }
    }
  }

  AgentRuntimeManifest _buildManifest(
    _ReleasePlan plan,
    Map<String, _FileDigest> files,
  ) {
    _FileDigest digestOf(String path) {
      final digest = files[path];
      if (digest == null) {
        throw _verificationError(
          'runtime payload is missing required file: $path',
        );
      }
      return digest;
    }

    var totalBytes = 0;
    final payload = <Map<String, Object?>>[];
    for (final path in plan.payloadPaths) {
      final digest = digestOf(path);
      totalBytes += digest.sizeBytes;
      payload.add(<String, Object?>{
        'path': path,
        'sizeBytes': digest.sizeBytes,
        'sha256': digest.sha256,
      });
    }
    final entry = digestOf(plan.entryPath);
    final companions = <Map<String, Object?>>[
      for (final path in plan.companionPaths)
        <String, Object?>{
          'path': path,
          'sizeBytes': digestOf(path).sizeBytes,
          'sha256': digestOf(path).sha256,
        },
    ];
    final json = <String, Object?>{
      'schemaVersion': plan.schemaVersion,
      'distributionVersion': plan.distributionVersion,
      'runtimeVersion': plan.runtimeVersion,
      'platform': plan.platform,
      'arch': plan.arch,
      'artifact': <String, Object?>{
        'kind': plan.artifactKind,
        'packageName': plan.packageName,
        'version': plan.distributionVersion,
        'fileName': plan.fileName,
        'url': plan.uri.toString(),
        'sizeBytes': plan.sizeBytes,
        'sha256': plan.sha256,
      },
      'entry': <String, Object?>{
        'path': plan.entryPath,
        'sizeBytes': entry.sizeBytes,
        'sha256': entry.sha256,
      },
      'companions': companions,
      'payload': payload,
      'unpacked': <String, Object?>{
        'totalBytes': totalBytes,
        'fileCount': plan.payloadPaths.length,
      },
      'licenses': <String, Object?>{
        'expression': 'MIT',
        'licensePath': plan.licensePath,
        'thirdPartyNoticesPath': plan.thirdPartyNoticesPath,
      },
      'source': <String, Object?>{
        'registry': plan.registry,
        'indexUrl': plan.indexUrl,
      },
    };
    try {
      final manifest = AgentRuntimeManifest.fromJson(json);
      manifest.validate();
      return manifest;
    } on AgentHostException catch (error) {
      throw _verificationError(
        'generated runtime manifest is invalid: ${error.message}',
        error,
      );
    }
  }
}

final class _ReleasePlan {
  const _ReleasePlan({
    required this.runtimeVersion,
    required this.distributionVersion,
    required this.platform,
    required this.arch,
    required this.uri,
    required this.sizeBytes,
    required this.sha256,
    required this.fileName,
    required this.packageName,
    required this.artifactKind,
    required this.schemaVersion,
    required this.registry,
    required this.indexUrl,
    required this.entryPath,
    required this.companionPaths,
    required this.payloadPaths,
    required this.metadataPath,
    required this.licensePath,
    required this.thirdPartyNoticesPath,
  });

  final String runtimeVersion;
  final String distributionVersion;
  final String platform;
  final String arch;
  final Uri uri;
  final int sizeBytes;
  final String sha256;
  final String fileName;
  final String packageName;
  final String artifactKind;
  final int schemaVersion;
  final String registry;
  final String indexUrl;
  final String entryPath;
  final List<String> companionPaths;
  final List<String> payloadPaths;
  final String metadataPath;
  final String licensePath;
  final String thirdPartyNoticesPath;

  static _ReleasePlan from({
    required RuntimeRelease release,
    required AgentRuntimeManifest baseline,
  }) {
    try {
      release.validate();
    } catch (error) {
      throw _verificationError('runtime release rejected: $error', error);
    }
    try {
      baseline.validate();
    } on AgentHostException catch (error) {
      throw _verificationError(
        'packaged runtime manifest is invalid: ${error.message}',
        error,
      );
    }
    if (baseline.schemaVersion != 1 ||
        baseline.platform != _releasePlatform ||
        baseline.arch != _releaseArch) {
      throw _verificationError(
        'packaged runtime manifest must be win/x64 schemaVersion 1',
      );
    }
    if (release.platform != _releasePlatform ||
        release.arch != _releaseArch ||
        release.platform != baseline.platform ||
        release.arch != baseline.arch) {
      throw _verificationError(
        'unsupported runtime release platform/arch: '
        '${release.platform}/${release.arch}',
      );
    }

    final runtimeVersion = release.runtimeVersion;
    _checkVersionSegment(runtimeVersion, 'runtimeVersion');
    _checkVersionSegment(baseline.runtimeVersion, 'baseline runtimeVersion');
    final distributionVersion = release.distributionVersion;
    if (distributionVersion.trim() != distributionVersion) {
      throw _verificationError(
        'distributionVersion must not have surrounding whitespace',
      );
    }
    final canonicalDistribution = _canonicalVersion(distributionVersion);
    if (canonicalDistribution == null ||
        canonicalDistribution != distributionVersion) {
      throw _verificationError(
        'distributionVersion must be a canonical PEP 440 version: '
        '"$distributionVersion"',
      );
    }
    final int comparison;
    try {
      comparison = compareRuntimeVersions(
        runtimeVersion,
        baseline.runtimeVersion,
      );
    } catch (error) {
      throw _verificationError(
        'failed to compare runtime versions: $error',
        error,
      );
    }
    if (comparison <= 0) {
      throw _verificationError(
        'runtime release $runtimeVersion is not newer than packaged baseline '
        '${baseline.runtimeVersion}',
      );
    }
    if (!_sha256HexPattern.hasMatch(release.sha256)) {
      throw _verificationError(
        'runtime release sha256 must be 64 lowercase hex chars',
      );
    }
    if (release.sizeBytes <= 0) {
      throw _verificationError('runtime release sizeBytes must be positive');
    }

    final baselineLicensePath = baseline.licenses.licensePath;
    final baselineNoticesPath = baseline.licenses.thirdPartyNoticesPath;
    if (baseline.licenses.expression.trim().toUpperCase() != 'MIT') {
      throw _verificationError('packaged runtime license expression must be MIT');
    }
    final baselineDistInfo = baselineLicensePath.split('/').first;
    final distInfoMatch = _distInfoDirPattern.firstMatch(baselineDistInfo);
    if (distInfoMatch == null) {
      throw _verificationError(
        'packaged runtime license path has an unsupported dist-info root: '
        '$baselineLicensePath',
      );
    }
    final distName = distInfoMatch.group(1)!;
    final distInfoVersion = _canonicalVersion(distInfoMatch.group(2)!);
    final baselineCanonical = _canonicalVersion(baseline.distributionVersion);
    final baselinePackageDistName = baseline.artifact.packageName
        .trim()
        .toLowerCase()
        .replaceAll(_packageNameSeparatorPattern, '_');
    if (distName != baselinePackageDistName) {
      throw _verificationError(
        'packaged runtime dist-info name does not match packageName: $distName',
      );
    }
    if (distInfoVersion == null ||
        baselineCanonical == null ||
        distInfoVersion != baselineCanonical) {
      throw _verificationError(
        'packaged runtime dist-info version does not match distributionVersion: '
        '$baselineDistInfo',
      );
    }
    if (baseline.artifact.fileName !=
        '$distName-${baseline.distributionVersion}$_wheelSuffix') {
      throw _verificationError(
        'packaged runtime manifest has unexpected artifact fileName: '
        '${baseline.artifact.fileName}',
      );
    }
    if (baselineLicensePath != '$baselineDistInfo/licenses/LICENSE' ||
        baselineNoticesPath !=
            '$baselineDistInfo/licenses/THIRD_PARTY_NOTICES.md') {
      throw _verificationError(
        'packaged runtime manifest has an unexpected license layout',
      );
    }

    final expectedFileName =
        '$distName-$distributionVersion$_wheelSuffix';
    final fileName = release.fileName;
    if (fileName != expectedFileName) {
      throw _verificationError(
        'runtime release wheel file name mismatch: expected '
        '$expectedFileName, got $fileName',
      );
    }
    final uri = release.uri;
    if (!_isOfficialReleaseUri(uri, fileName)) {
      throw _verificationError(
        'runtime release uri must be an official HTTPS files.pythonhosted.org '
        'wheel URL: $uri',
      );
    }

    final entryPath = baseline.entry.path;
    if (!entryPath.endsWith('.exe') || entryPath.contains('.dist-info/')) {
      throw _verificationError(
        'packaged runtime entry path is not a runtime executable: $entryPath',
      );
    }
    final entryBaseName = entryPath.split('/').last;
    final entryPrefix = entryBaseName.substring(
      0,
      entryBaseName.length - '.exe'.length,
    );
    final companionPaths = <String>[];
    for (final companion in baseline.companions) {
      final path = companion.path;
      if (!path.endsWith('.exe') || path.contains('.dist-info/')) {
        throw _verificationError(
          'packaged runtime companion path is not a runtime executable: $path',
        );
      }
      companionPaths.add(path);
    }
    if (companionPaths.isEmpty ||
        !companionPaths.any(
          (path) => path.split('/').last == '$entryPrefix-rg.exe',
        )) {
      throw _verificationError(
        'packaged runtime manifest is missing the -rg.exe companion',
      );
    }

    final newDistInfo = '$distName-$distributionVersion.dist-info';
    final metadataPath = '$newDistInfo/METADATA';
    final licensePath = '$newDistInfo/licenses/LICENSE';
    final thirdPartyNoticesPath =
        '$newDistInfo/licenses/THIRD_PARTY_NOTICES.md';

    const allowedDistInfoRelative = <String>{
      'METADATA',
      'licenses/LICENSE',
      'licenses/THIRD_PARTY_NOTICES.md',
    };
    final mappedBaselinePayload = <String>[];
    final mappedBaselineSet = <String>{};
    for (final file in baseline.payload) {
      final raw = file.path;
      final String mapped;
      if (raw == baselineDistInfo || raw.startsWith('$baselineDistInfo/')) {
        final relative = raw == baselineDistInfo
            ? ''
            : raw.substring(baselineDistInfo.length + 1);
        if (!allowedDistInfoRelative.contains(relative)) {
          throw _verificationError(
            'packaged runtime manifest references unexpected dist-info '
            'payload file: $raw',
          );
        }
        mapped = '$newDistInfo/$relative';
      } else {
        if (raw.contains('.dist-info/')) {
          throw _verificationError(
            'packaged runtime manifest references unexpected dist-info path: '
            '$raw',
          );
        }
        mapped = raw;
      }
      if (mappedBaselineSet.add(mapped)) mappedBaselinePayload.add(mapped);
    }
    final requiredPaths = <String>[
      entryPath,
      ...companionPaths,
      metadataPath,
      licensePath,
      thirdPartyNoticesPath,
    ];
    for (final required in requiredPaths) {
      if (!mappedBaselineSet.contains(required)) {
        throw _verificationError(
          'packaged runtime manifest payload is missing required path: '
          '$required',
        );
      }
    }

    return _ReleasePlan(
      runtimeVersion: runtimeVersion,
      distributionVersion: distributionVersion,
      platform: release.platform,
      arch: release.arch,
      uri: uri,
      sizeBytes: release.sizeBytes,
      sha256: release.sha256,
      fileName: fileName,
      packageName: baseline.artifact.packageName,
      artifactKind: baseline.artifact.kind,
      schemaVersion: baseline.schemaVersion,
      registry: baseline.source.registry,
      indexUrl: baseline.source.indexUrl,
      entryPath: entryPath,
      companionPaths: List<String>.unmodifiable(companionPaths),
      payloadPaths: List<String>.unmodifiable(mappedBaselinePayload),
      metadataPath: metadataPath,
      licensePath: licensePath,
      thirdPartyNoticesPath: thirdPartyNoticesPath,
    );
  }
}

void _checkVersionSegment(String value, String label) {
  if (value.isEmpty ||
      value == '.' ||
      value == '..' ||
      !_safeVersionPattern.hasMatch(value)) {
    throw _verificationError('unsafe $label path segment: "$value"');
  }
}

bool _isOfficialReleaseUri(Uri uri, String fileName) {
  if (uri.scheme != 'https' ||
      uri.host != _officialReleaseHost ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.query.isNotEmpty ||
      uri.fragment.isNotEmpty) {
    return false;
  }
  final segments = uri.pathSegments;
  if (segments.length != 5 || segments[0] != 'packages') {
    return false;
  }
  if (!_hexBytePattern.hasMatch(segments[1]) ||
      !_hexBytePattern.hasMatch(segments[2]) ||
      !_hexDigestPattern.hasMatch(segments[3]) ||
      segments[4] != fileName) {
    return false;
  }
  return uri.path ==
      '/packages/${segments[1]}/${segments[2]}/${segments[3]}/${segments[4]}';
}

bool _isOfficialReleaseRedirect(Uri uri) {
  return uri.scheme == 'https' &&
      uri.host == _officialReleaseHost &&
      uri.port == 443 &&
      uri.userInfo.isEmpty &&
      uri.query.isEmpty &&
      uri.fragment.isEmpty;
}

String _normalizePackageName(String value) =>
    value.trim().toLowerCase().replaceAll(_packageNameSeparatorPattern, '-');

String? _canonicalVersion(String raw) {
  final value = raw.trim();
  final match = _pep440Pattern.firstMatch(value);
  if (match == null) return null;
  final numbers = match.group(1)!.replaceAll(RegExp(r'[._-]+'), '.');
  final preLabel = match.group(2);
  final preNumber = match.group(3);
  final postLabel = match.group(4);
  final postNumber = match.group(5);
  final devNumber = match.group(6);
  final local = match.group(7);
  final buffer = StringBuffer(numbers);
  if (preLabel != null && preNumber != null) {
    final normalizedPre = switch (preLabel.toLowerCase()) {
      'alpha' => 'a',
      'beta' => 'b',
      'c' || 'pre' || 'preview' => 'rc',
      _ => preLabel.toLowerCase(),
    };
    buffer
      ..write(normalizedPre)
      ..write(int.parse(preNumber));
  }
  if (postLabel != null && postNumber != null) {
    buffer
      ..write('.post')
      ..write(int.parse(postNumber));
  }
  if (devNumber != null) {
    buffer
      ..write('.dev')
      ..write(int.parse(devNumber));
  }
  if (local != null) {
    buffer
      ..write('+')
      ..write(local.toLowerCase());
  }
  return buffer.toString();
}

int _defaultMaxUnpackedBytes(AgentRuntimeManifest baseline) {
  final unpacked = baseline.unpackedTotalBytes;
  if (unpacked != null && unpacked > 0) {
    final scaled = unpacked * 2;
    return scaled > _minimumUnpackedLimitBytes
        ? scaled
        : _minimumUnpackedLimitBytes;
  }
  return _defaultUnpackedLimitBytes;
}

void _validateMetadata(String rawText, {required _ReleasePlan plan}) {
  var text = rawText;
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  final lines = text.split('\n').map((line) {
    return line.endsWith('\r') ? line.substring(0, line.length - 1) : line;
  }).toList();
  final headers = <String, List<String>>{};
  String? currentKey;
  for (final line in lines) {
    if (line.isEmpty) break;
    if (line.startsWith(' ') || line.startsWith('\t')) {
      if (currentKey == null) {
        throw _verificationError('METADATA has an orphan continuation line');
      }
      final values = headers[currentKey]!;
      values[values.length - 1] = '${values.last} ${line.trim()}'.trim();
      continue;
    }
    final colon = line.indexOf(':');
    if (colon <= 0) {
      throw _verificationError('METADATA header line is malformed: $line');
    }
    final key = line.substring(0, colon).trim().toLowerCase();
    if (key.isEmpty) {
      throw _verificationError('METADATA header key is empty');
    }
    final value = line.substring(colon + 1).trim();
    headers.putIfAbsent(key, () => <String>[]).add(value);
    currentKey = key;
  }

  final names = headers['name'];
  if (names == null || names.isEmpty) {
    throw _verificationError('METADATA is missing Name');
  }
  final normalizedNames = names.map(_normalizePackageName).toSet();
  if (normalizedNames.length != 1 ||
      normalizedNames.single != _normalizePackageName(plan.packageName)) {
    throw _verificationError(
      'METADATA Name does not match package ${plan.packageName}',
    );
  }
  final versions = headers['version'];
  if (versions == null || versions.isEmpty) {
    throw _verificationError('METADATA is missing Version');
  }
  final canonicalVersions = <String>{};
  for (final value in versions) {
    final canonical = _canonicalVersion(value);
    if (canonical == null) {
      throw _verificationError('METADATA Version is invalid: "$value"');
    }
    canonicalVersions.add(canonical);
  }
  if (canonicalVersions.length != 1 ||
      canonicalVersions.single != plan.distributionVersion) {
    throw _verificationError(
      'METADATA Version does not match ${plan.distributionVersion}',
    );
  }

  final expressions = headers['license-expression'] ?? const <String>[];
  final licenseValues = headers['license'] ?? const <String>[];
  final classifiers = headers['classifier'] ?? const <String>[];
  final bool licenseOk;
  if (expressions.isNotEmpty) {
    licenseOk = expressions.every((value) => value.trim().toLowerCase() == 'mit');
  } else if (licenseValues.isNotEmpty) {
    licenseOk = licenseValues.any(_mitWordPattern.hasMatch);
  } else {
    licenseOk = classifiers.any(
      (value) =>
          value.toLowerCase().contains('license :: osi approved :: mit license'),
    );
  }
  if (!licenseOk) {
    throw _verificationError('METADATA license must be MIT');
  }
}

Map<String, _FileDigest> _parseExtractionFiles(
  Object? raw,
  List<String> expectedPaths,
) {
  if (raw is! List) {
    throw _verificationError('runtime extraction result is malformed');
  }
  final result = <String, _FileDigest>{};
  for (final item in raw) {
    if (item is! Map) {
      throw _verificationError('runtime extraction entry is malformed');
    }
    final path = item['path'];
    final sizeBytes = item['sizeBytes'];
    final sha256 = item['sha256'];
    if (path is! String ||
        sizeBytes is! int ||
        sizeBytes <= 0 ||
        sha256 is! String ||
        !_sha256HexPattern.hasMatch(sha256)) {
      throw _verificationError('runtime extraction digest is malformed');
    }
    if (result.containsKey(path)) {
      throw _verificationError('runtime extraction returned duplicate: $path');
    }
    result[path] = _FileDigest(sizeBytes: sizeBytes, sha256: sha256);
  }
  for (final path in expectedPaths) {
    if (!result.containsKey(path)) {
      throw _verificationError(
        'runtime payload is missing required file: $path',
      );
    }
  }
  if (result.length != expectedPaths.length) {
    throw _verificationError('runtime extraction returned unexpected files');
  }
  return result;
}

Future<String?> _verifyArtifact(
  String path, {
  required int expectedSize,
  required String expectedSha256,
}) async {
  final Map<String, Object?> result;
  try {
    result = await Isolate.run(() => _hashFileWorker(path));
  } catch (error) {
    return 'artifact hash failed: $error';
  }
  if (result['ok'] != true) {
    return 'unreadable artifact: ${result['message']}';
  }
  final size = result['sizeBytes'];
  final sha = result['sha256'];
  if (size != expectedSize) {
    return 'size mismatch: expected $expectedSize, got $size';
  }
  if (sha != expectedSha256) {
    return 'sha256 mismatch: expected $expectedSha256, got $sha';
  }
  return null;
}

Map<String, Object?> _hashFileWorker(String path) {
  try {
    final digest = _hashFileSync(path);
    return <String, Object?>{
      'ok': true,
      'sizeBytes': digest.sizeBytes,
      'sha256': digest.sha256,
    };
  } catch (error) {
    return <String, Object?>{'ok': false, 'message': '$error'};
  }
}

Map<String, Object?> _extractReleaseWheel(Map<String, Object?> args) {
  final zipPath = args['zipPath']! as String;
  final stagingPath = args['stagingPath']! as String;
  final includePaths = (args['includePaths']! as List).cast<String>();
  final maxUnpackedBytes = args['maxUnpackedBytes']! as int;
  final metadataPath = args['metadataPath']! as String;
  final includeSet = includePaths.toSet();

  final Uint8List zipBytes;
  try {
    zipBytes = File(zipPath).readAsBytesSync();
  } catch (error) {
    return <String, Object?>{
      'ok': false,
      'kind': 'install',
      'message': '$error',
    };
  }
  try {
    extractZipBytes(
      zipBytes,
      stagingPath,
      include: includeSet.contains,
      maxTotalUncompressedBytes: maxUnpackedBytes,
    );
  } on ZipFormatException catch (error) {
    return <String, Object?>{
      'ok': false,
      'kind': 'zip',
      'message': error.message,
    };
  } catch (error) {
    return <String, Object?>{
      'ok': false,
      'kind': 'install',
      'message': '$error',
    };
  }

  final files = <Map<String, Object?>>[];
  for (final path in includePaths) {
    final localPath = _joinLocal(stagingPath, path);
    final type = FileSystemEntity.typeSync(localPath, followLinks: false);
    if (type != FileSystemEntityType.file) {
      return <String, Object?>{
        'ok': false,
        'kind': 'verification',
        'message': 'missing required runtime file: $path',
      };
    }
    try {
      final digest = _hashFileSync(localPath);
      files.add(<String, Object?>{
        'path': path,
        'sizeBytes': digest.sizeBytes,
        'sha256': digest.sha256,
      });
    } catch (error) {
      return <String, Object?>{
        'ok': false,
        'kind': 'install',
        'message': '$error',
      };
    }
  }

  final String metadataText;
  try {
    metadataText = utf8.decode(
      File(_joinLocal(stagingPath, metadataPath)).readAsBytesSync(),
    );
  } on FormatException catch (error) {
    return <String, Object?>{
      'ok': false,
      'kind': 'metadata',
      'message': 'METADATA is not valid UTF-8: ${error.message}',
    };
  } catch (error) {
    return <String, Object?>{
      'ok': false,
      'kind': 'install',
      'message': '$error',
    };
  }
  return <String, Object?>{
    'ok': true,
    'files': files,
    'metadata': metadataText,
  };
}

final class _FileDigest {
  const _FileDigest({required this.sizeBytes, required this.sha256});

  final int sizeBytes;
  final String sha256;
}

({int sizeBytes, String sha256}) _hashFileSync(String path) {
  final raf = File(path).openSync();
  try {
    final collector = _DigestCollector();
    final conversion = sha256.startChunkedConversion(collector);
    final buffer = Uint8List(64 * 1024);
    var total = 0;
    while (true) {
      final read = raf.readIntoSync(buffer);
      if (read <= 0) break;
      total += read;
      if (read == buffer.length) {
        conversion.add(buffer);
      } else {
        conversion.add(Uint8List.sublistView(buffer, 0, read));
      }
    }
    conversion.close();
    final digest = collector.value;
    if (digest == null) {
      throw StateError('sha256 digest was not produced');
    }
    return (sizeBytes: total, sha256: digest.toString());
  } finally {
    raf.closeSync();
  }
}

final class _DigestCollector implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

String _localize(String path) {
  final separator = Platform.pathSeparator;
  return path.replaceAll('/', separator).replaceAll('\\', separator);
}

String _joinLocal(String directory, String relativePath) {
  final separator = Platform.pathSeparator;
  var base = directory;
  while (base.length > 1 && base.endsWith(separator)) {
    base = base.substring(0, base.length - 1);
  }
  final relative = relativePath.replaceAll('/', separator);
  if (base.isEmpty) return relative;
  if (base == separator) return '$base$relative';
  return '$base$separator$relative';
}

Future<FileSystemEntityType> _entityType(
  String path, {
  bool followLinks = true,
}) async {
  try {
    return await FileSystemEntity.type(path, followLinks: followLinks);
  } catch (_) {
    return FileSystemEntityType.notFound;
  }
}

Future<void> _deleteFileQuietly(String path) async {
  try {
    final file = File(path);
    if (await file.exists()) await file.delete();
  } catch (_) {
    // 清理失败不影响主流程结论。
  }
}

Future<void> _deleteDirectoryQuietly(String path) async {
  try {
    final directory = Directory(path);
    if (await directory.exists()) await directory.delete(recursive: true);
  } catch (_) {
    // 清理失败不影响主流程结论。
  }
}

Future<void> _deleteDirectoryIfEmptyQuietly(String path) async {
  try {
    final directory = Directory(path);
    if (await directory.exists() && await directory.list().isEmpty) {
      await directory.delete();
    }
  } catch (_) {
    // 清理失败不影响主流程结论。
  }
}
