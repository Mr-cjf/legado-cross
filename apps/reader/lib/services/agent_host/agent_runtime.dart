import 'dart:convert';

import 'agent_host_errors.dart';

enum AgentRuntimeSource { env, downloaded, pathDev }

enum AgentRuntimeVerification { verified, unverified }

final class ResolvedRuntime {
  const ResolvedRuntime({
    required this.source,
    required this.platform,
    required this.arch,
    required this.executablePath,
    required this.version,
    this.distributionVersion,
    required this.verification,
  });

  final AgentRuntimeSource source;

  final String platform;

  final String arch;

  final String executablePath;

  final String version;

  final String? distributionVersion;

  final AgentRuntimeVerification verification;

  @override
  bool operator ==(Object other) =>
      other is ResolvedRuntime &&
      other.source == source &&
      other.platform == platform &&
      other.arch == arch &&
      other.executablePath == executablePath &&
      other.version == version &&
      other.distributionVersion == distributionVersion &&
      other.verification == verification;

  @override
  int get hashCode => Object.hash(
        source,
        platform,
        arch,
        executablePath,
        version,
        distributionVersion,
        verification,
      );
}

const Set<String> _knownRuntimeManifestKeys = <String>{
  'schemaVersion',
  'distributionVersion',
  'runtimeVersion',
  'platform',
  'arch',
  'artifact',
  'entry',
  'companions',
  'payload',
  'unpacked',
  'licenses',
  'source',
};

final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');
final RegExp _windowsDrivePattern = RegExp(r'^[A-Za-z]:');

AgentHostException _invalidManifest(String message, {Object? cause}) =>
    AgentHostException(AgentHostErrorCode.invalidConfig, message, cause: cause);

Map<String, Object?> _requireMap(Object? value, String field) {
  if (value is! Map) throw _invalidManifest('$field must be an object');
  final out = <String, Object?>{};
  for (final entry in value.entries) {
    if (entry.key is! String) {
      throw _invalidManifest('$field keys must be strings');
    }
    out[entry.key as String] = entry.value;
  }
  return out;
}

List<Object?> _requireList(Object? value, String field) {
  if (value is! List) throw _invalidManifest('$field must be a list');
  return value;
}

String _requireString(Object? value, String field) {
  if (value is! String) throw _invalidManifest('$field must be a string');
  return value;
}

int _requireInt(Object? value, String field) {
  if (value is! int) throw _invalidManifest('$field must be an integer');
  return value;
}

int? _optionalInt(Object? value, String field) {
  if (value == null) return null;
  return _requireInt(value, field);
}

final class AgentRuntimeArtifact {
  const AgentRuntimeArtifact({
    required this.kind,
    required this.packageName,
    required this.version,
    required this.fileName,
    required this.url,
    required this.sizeBytes,
    required this.sha256,
  });

  final String kind;

  final String packageName;

  final String version;

  final String fileName;

  final String url;

  final int sizeBytes;

  final String sha256;

  @override
  bool operator ==(Object other) =>
      other is AgentRuntimeArtifact &&
      other.kind == kind &&
      other.packageName == packageName &&
      other.version == version &&
      other.fileName == fileName &&
      other.url == url &&
      other.sizeBytes == sizeBytes &&
      other.sha256 == sha256;

  @override
  int get hashCode => Object.hash(
        kind,
        packageName,
        version,
        fileName,
        url,
        sizeBytes,
        sha256,
      );
}

final class AgentRuntimeEntry {
  const AgentRuntimeEntry({
    required this.path,
    required this.sizeBytes,
    required this.sha256,
  });

  final String path;

  final int sizeBytes;

  final String sha256;

  @override
  bool operator ==(Object other) =>
      other is AgentRuntimeEntry &&
      other.path == path &&
      other.sizeBytes == sizeBytes &&
      other.sha256 == sha256;

  @override
  int get hashCode => Object.hash(path, sizeBytes, sha256);
}

final class AgentRuntimePayloadFile {
  const AgentRuntimePayloadFile({
    required this.path,
    this.sizeBytes,
    this.sha256,
  });

  final String path;

  final int? sizeBytes;

  final String? sha256;

  @override
  bool operator ==(Object other) =>
      other is AgentRuntimePayloadFile &&
      other.path == path &&
      other.sizeBytes == sizeBytes &&
      other.sha256 == sha256;

  @override
  int get hashCode => Object.hash(path, sizeBytes, sha256);
}

final class AgentRuntimeLicenses {
  const AgentRuntimeLicenses({
    required this.expression,
    required this.licensePath,
    required this.thirdPartyNoticesPath,
  });

  final String expression;

  final String licensePath;

  final String thirdPartyNoticesPath;

  @override
  bool operator ==(Object other) =>
      other is AgentRuntimeLicenses &&
      other.expression == expression &&
      other.licensePath == licensePath &&
      other.thirdPartyNoticesPath == thirdPartyNoticesPath;

  @override
  int get hashCode =>
      Object.hash(expression, licensePath, thirdPartyNoticesPath);
}

final class AgentRuntimeSourceInfo {
  const AgentRuntimeSourceInfo({
    required this.registry,
    required this.indexUrl,
    this.uploadedAt,
  });

  final String registry;

  final String indexUrl;

  final DateTime? uploadedAt;

  @override
  bool operator ==(Object other) =>
      other is AgentRuntimeSourceInfo &&
      other.registry == registry &&
      other.indexUrl == indexUrl &&
      other.uploadedAt == uploadedAt;

  @override
  int get hashCode => Object.hash(registry, indexUrl, uploadedAt);
}

final class AgentRuntimeManifest {
  const AgentRuntimeManifest({
    required this.schemaVersion,
    required this.distributionVersion,
    required this.runtimeVersion,
    required this.platform,
    required this.arch,
    required this.artifact,
    required this.entry,
    required this.companions,
    required this.payload,
    required this.licenses,
    required this.source,
    this.unpackedTotalBytes,
    this.unpackedFileCount,
    this.extra = const <String, Object?>{},
  });

  final int schemaVersion;

  final String distributionVersion;

  final String runtimeVersion;

  final String platform;

  final String arch;

  final AgentRuntimeArtifact artifact;

  final AgentRuntimeEntry entry;

  final List<AgentRuntimeEntry> companions;

  final List<AgentRuntimePayloadFile> payload;

  final int? unpackedTotalBytes;

  final int? unpackedFileCount;

  final AgentRuntimeLicenses licenses;

  final AgentRuntimeSourceInfo source;

  /// 已知键之外的顶层字段（toJson 平铺保留，已知键优先）。
  final Map<String, Object?> extra;

  /// 解析并校验 manifest JSON 文本；任何失败统一抛
  /// [AgentHostException]（`AgentHostErrorCode.invalidConfig`）。
  static AgentRuntimeManifest parse(String jsonText) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException catch (error) {
      throw _invalidManifest('runtime manifest is not valid JSON', cause: error);
    }
    if (decoded is! Map) {
      throw _invalidManifest('runtime manifest must be a JSON object');
    }
    final map = <String, Object?>{};
    for (final entry in decoded.entries) {
      if (entry.key is! String) {
        throw _invalidManifest('runtime manifest keys must be strings');
      }
      map[entry.key as String] = entry.value;
    }
    return AgentRuntimeManifest.fromJson(map);
  }

  factory AgentRuntimeManifest.fromJson(Map<String, Object?> json) {
    final schemaVersion = _requireInt(json['schemaVersion'], 'schemaVersion');
    final distributionVersion =
        _requireString(json['distributionVersion'], 'distributionVersion');
    final runtimeVersion =
        _requireString(json['runtimeVersion'], 'runtimeVersion');
    final platform = _requireString(json['platform'], 'platform');
    final arch = _requireString(json['arch'], 'arch');

    final artifactMap = _requireMap(json['artifact'], 'artifact');
    final artifact = AgentRuntimeArtifact(
      kind: _requireString(artifactMap['kind'], 'artifact.kind'),
      packageName:
          _requireString(artifactMap['packageName'], 'artifact.packageName'),
      version: _requireString(artifactMap['version'], 'artifact.version'),
      fileName: _requireString(artifactMap['fileName'], 'artifact.fileName'),
      url: _requireString(artifactMap['url'], 'artifact.url'),
      sizeBytes: _requireInt(artifactMap['sizeBytes'], 'artifact.sizeBytes'),
      sha256: _requireString(artifactMap['sha256'], 'artifact.sha256'),
    );

    final entry = _entryFromJson(json['entry'], 'entry');
    final companions = <AgentRuntimeEntry>[
      for (final raw in _requireList(json['companions'], 'companions'))
        _entryFromJson(raw, 'companions'),
    ];
    final payload = <AgentRuntimePayloadFile>[
      for (final raw in _requireList(json['payload'], 'payload'))
        _payloadFileFromJson(raw),
    ];

    int? unpackedTotalBytes;
    int? unpackedFileCount;
    final rawUnpacked = json['unpacked'];
    if (rawUnpacked != null) {
      final unpackedMap = _requireMap(rawUnpacked, 'unpacked');
      unpackedTotalBytes =
          _optionalInt(unpackedMap['totalBytes'], 'unpacked.totalBytes');
      unpackedFileCount =
          _optionalInt(unpackedMap['fileCount'], 'unpacked.fileCount');
    }

    final licensesMap = _requireMap(json['licenses'], 'licenses');
    final licenses = AgentRuntimeLicenses(
      expression: _requireString(licensesMap['expression'], 'licenses.expression'),
      licensePath:
          _requireString(licensesMap['licensePath'], 'licenses.licensePath'),
      thirdPartyNoticesPath: _requireString(
        licensesMap['thirdPartyNoticesPath'],
        'licenses.thirdPartyNoticesPath',
      ),
    );

    final sourceMap = _requireMap(json['source'], 'source');
    DateTime? uploadedAt;
    final rawUploadedAt = sourceMap['uploadedAt'];
    if (rawUploadedAt != null) {
      if (rawUploadedAt is! String) {
        throw _invalidManifest('source.uploadedAt must be a string');
      }
      uploadedAt = DateTime.tryParse(rawUploadedAt)?.toUtc();
      if (uploadedAt == null) {
        throw _invalidManifest('source.uploadedAt must be an ISO-8601 timestamp');
      }
    }
    final source = AgentRuntimeSourceInfo(
      registry: _requireString(sourceMap['registry'], 'source.registry'),
      indexUrl: _requireString(sourceMap['indexUrl'], 'source.indexUrl'),
      uploadedAt: uploadedAt,
    );

    final extra = <String, Object?>{};
    final rawExtra = json['extra'];
    if (rawExtra is Map) {
      for (final entry in rawExtra.entries) {
        final key = entry.key;
        if (key is! String) {
          throw _invalidManifest('extra keys must be strings');
        }
        if (_knownRuntimeManifestKeys.contains(key) || key == 'extra') continue;
        extra[key] = entry.value;
      }
    } else if (rawExtra != null) {
      throw _invalidManifest('extra must be an object');
    }
    for (final entry in json.entries) {
      if (_knownRuntimeManifestKeys.contains(entry.key) ||
          entry.key == 'extra') {
        continue;
      }
      extra[entry.key] = entry.value;
    }

    final manifest = AgentRuntimeManifest(
      schemaVersion: schemaVersion,
      distributionVersion: distributionVersion,
      runtimeVersion: runtimeVersion,
      platform: platform,
      arch: arch,
      artifact: artifact,
      entry: entry,
      companions: companions,
      payload: payload,
      unpackedTotalBytes: unpackedTotalBytes,
      unpackedFileCount: unpackedFileCount,
      licenses: licenses,
      source: source,
      extra: extra,
    );
    manifest.validate();
    return manifest;
  }

  Map<String, Object?> toJson() {
    final result = <String, Object?>{
      'schemaVersion': schemaVersion,
      'distributionVersion': distributionVersion,
      'runtimeVersion': runtimeVersion,
      'platform': platform,
      'arch': arch,
      'artifact': <String, Object?>{
        'kind': artifact.kind,
        'packageName': artifact.packageName,
        'version': artifact.version,
        'fileName': artifact.fileName,
        'url': artifact.url,
        'sizeBytes': artifact.sizeBytes,
        'sha256': artifact.sha256,
      },
      'entry': <String, Object?>{
        'path': entry.path,
        'sizeBytes': entry.sizeBytes,
        'sha256': entry.sha256,
      },
      'companions': <Map<String, Object?>>[
        for (final companion in companions)
          <String, Object?>{
            'path': companion.path,
            'sizeBytes': companion.sizeBytes,
            'sha256': companion.sha256,
          },
      ],
      'payload': <Map<String, Object?>>[
        for (final file in payload)
          <String, Object?>{
            'path': file.path,
            if (file.sizeBytes != null) 'sizeBytes': file.sizeBytes,
            if (file.sha256 != null) 'sha256': file.sha256,
          },
      ],
      if (unpackedTotalBytes != null || unpackedFileCount != null)
        'unpacked': <String, Object?>{
          'totalBytes': unpackedTotalBytes,
          'fileCount': unpackedFileCount,
        },
      'licenses': <String, Object?>{
        'expression': licenses.expression,
        'licensePath': licenses.licensePath,
        'thirdPartyNoticesPath': licenses.thirdPartyNoticesPath,
      },
      'source': <String, Object?>{
        'registry': source.registry,
        'indexUrl': source.indexUrl,
        if (source.uploadedAt != null)
          'uploadedAt': source.uploadedAt!.toUtc().toIso8601String(),
      },
    };
    for (final entry in extra.entries) {
      if (_knownRuntimeManifestKeys.contains(entry.key) || entry.key == 'extra') {
        continue;
      }
      result[entry.key] = entry.value;
    }
    return result;
  }

  /// 校验 manifest 语义（parse/fromJson/validate 抛同一 `invalidConfig`）。
  void validate() {
    _check(schemaVersion == 1, 'schemaVersion must be 1');
    _check(distributionVersion.trim().isNotEmpty,
        'distributionVersion must not be empty');
    _check(runtimeVersion.trim().isNotEmpty,
        'runtimeVersion must not be empty');
    _check(platform.trim().isNotEmpty, 'platform must not be empty');
    _check(arch.trim().isNotEmpty, 'arch must not be empty');

    final url = Uri.tryParse(artifact.url);
    _check(
      url != null &&
          url.isAbsolute &&
          url.scheme == 'https' &&
          url.host.isNotEmpty,
      'artifact.url must be an absolute https URL',
    );
    _check(
      artifact.fileName.isNotEmpty &&
          artifact.fileName != '.' &&
          artifact.fileName != '..' &&
          !artifact.fileName.contains('/') &&
          !artifact.fileName.contains(r'\'),
      'artifact.fileName must not contain path separators',
    );
    _checkSha256(artifact.sha256, 'artifact.sha256');
    _check(artifact.sizeBytes > 0, 'artifact.sizeBytes must be positive');

    _checkSafeRelativePath(entry.path, 'entry.path');
    _checkSha256(entry.sha256, 'entry.sha256');
    _check(entry.sizeBytes > 0, 'entry.sizeBytes must be positive');

    for (var i = 0; i < companions.length; i++) {
      final companion = companions[i];
      _checkSafeRelativePath(companion.path, 'companions[$i].path');
      _checkSha256(companion.sha256, 'companions[$i].sha256');
      _check(companion.sizeBytes > 0, 'companions[$i].sizeBytes must be positive');
    }

    for (var i = 0; i < payload.length; i++) {
      final file = payload[i];
      _checkSafeRelativePath(file.path, 'payload[$i].path');
      final sizeBytes = file.sizeBytes;
      if (sizeBytes != null) {
        _check(sizeBytes > 0, 'payload[$i].sizeBytes must be positive');
      }
      final sha256 = file.sha256;
      if (sha256 != null) {
        _checkSha256(sha256, 'payload[$i].sha256');
      }
    }

    _checkSafeRelativePath(licenses.licensePath, 'licenses.licensePath');
    _checkSafeRelativePath(
      licenses.thirdPartyNoticesPath,
      'licenses.thirdPartyNoticesPath',
    );
    // extra 不得覆盖已知键；解析/toJson 已过滤/让位，validate 不因此失败。
  }

  void _checkSha256(String value, String field) {
    _check(_sha256Pattern.hasMatch(value), '$field must be 64 lowercase hex chars');
  }

  void _checkSafeRelativePath(String path, String field) {
    _check(path.isNotEmpty, '$field must not be empty');
    _check(!path.contains(r'\'), '$field must not contain backslashes');
    _check(!path.startsWith('/'), '$field must be a relative path');
    _check(!_windowsDrivePattern.hasMatch(path), '$field must be a relative path');
    for (final segment in path.split('/')) {
      _check(segment != '..', '$field must not contain ".." segments');
    }
  }

  void _check(bool condition, String message) {
    if (!condition) throw _invalidManifest(message);
  }

  @override
  bool operator ==(Object other) =>
      other is AgentRuntimeManifest &&
      other.schemaVersion == schemaVersion &&
      other.distributionVersion == distributionVersion &&
      other.runtimeVersion == runtimeVersion &&
      other.platform == platform &&
      other.arch == arch &&
      other.artifact == artifact &&
      other.entry == entry &&
      _listEquals(other.companions, companions) &&
      _listEquals(other.payload, payload) &&
      other.unpackedTotalBytes == unpackedTotalBytes &&
      other.unpackedFileCount == unpackedFileCount &&
      other.licenses == licenses &&
      other.source == source &&
      _deepEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(
        schemaVersion,
        distributionVersion,
        runtimeVersion,
        platform,
        arch,
        artifact,
        entry,
        Object.hashAll(companions),
        Object.hashAll(payload),
        unpackedTotalBytes,
        unpackedFileCount,
        licenses,
        source,
        _deepHash(extra),
      );
}

AgentRuntimeEntry _entryFromJson(Object? raw, String field) {
  final map = _requireMap(raw, field);
  return AgentRuntimeEntry(
    path: _requireString(map['path'], '$field.path'),
    sizeBytes: _requireInt(map['sizeBytes'], '$field.sizeBytes'),
    sha256: _requireString(map['sha256'], '$field.sha256'),
  );
}

AgentRuntimePayloadFile _payloadFileFromJson(Object? raw) {
  final map = _requireMap(raw, 'payload[]');
  return AgentRuntimePayloadFile(
    path: _requireString(map['path'], 'payload[].path'),
    sizeBytes: _optionalInt(map['sizeBytes'], 'payload[].sizeBytes'),
    sha256: map['sha256'] == null
        ? null
        : _requireString(map['sha256'], 'payload[].sha256'),
  );
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _deepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key)) return false;
      if (!_deepEquals(entry.value, b[entry.key])) return false;
    }
    return true;
  }
  return a == b;
}

int _deepHash(Object? value) {
  if (value is List) return Object.hashAll(value.map(_deepHash));
  if (value is Map) {
    return Object.hashAllUnordered(
      value.entries.map((entry) => Object.hash(entry.key, _deepHash(entry.value))),
    );
  }
  return value.hashCode;
}

/// runtime 定位接口（由 7D 实现）。
abstract interface class AgentRuntimeLocator {
  /// ① 环境变量 `LEGADO_DSH_PATH`（若设置）：存在且为文件 →
  /// `ResolvedRuntime(source: env, verification: unverified)`；已设置但无效 →
  /// 抛 [AgentRuntimeException]（`runtimeEnvironmentPathInvalid`），不回退。
  /// ② 已校验下载 runtime（`runtimes/<platform>-<arch>/<version>/`）经
  /// [AgentRuntimeInstaller.findInstalled] 验证通过 →
  /// `ResolvedRuntime(source: downloaded, verification: verified)`。
  /// ③ 开发期 PATH 中的 `dsh` →
  /// `ResolvedRuntime(source: pathDev, verification: unverified, version: 'unknown')`。
  ///
  /// 都不可用返回 null。
  Future<ResolvedRuntime?> locate();
}

enum AgentRuntimeInstallPhase {
  downloading,
  verifyingArtifact,
  extracting,
  verifyingPayload,
  completed,
}

final class AgentRuntimeInstallProgress {
  const AgentRuntimeInstallProgress({
    required this.phase,
    this.receivedBytes,
    this.totalBytes,
    this.message,
  });

  final AgentRuntimeInstallPhase phase;

  final int? receivedBytes;

  final int? totalBytes;

  final String? message;

  /// totalBytes > 0 且 receivedBytes 非空时为进度比例，否则 null。
  double? get fraction {
    final total = totalBytes;
    final received = receivedBytes;
    if (total == null || total <= 0 || received == null) return null;
    return received / total;
  }

  @override
  bool operator ==(Object other) =>
      other is AgentRuntimeInstallProgress &&
      other.phase == phase &&
      other.receivedBytes == receivedBytes &&
      other.totalBytes == totalBytes &&
      other.message == message;

  @override
  int get hashCode => Object.hash(phase, receivedBytes, totalBytes, message);
}

/// runtime 安装/校验接口（由 7D 实现）。
abstract interface class AgentRuntimeInstaller {
  /// 若下载 runtime 已存在且与 [manifest] 校验一致，返回其 [ResolvedRuntime]。
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest);

  /// 下载 wheel → 校验 size + sha256 → 解包 → 校验 entry/companions sha256
  /// 与许可文件存在 → 原子移入。失败抛 [AgentRuntimeException]
  /// （`runtimeDownloadFailed`/`runtimeVerificationFailed`/`runtimeInstallFailed`）。
  /// 不自动升级；v1 无取消。
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  });
}