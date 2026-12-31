import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpException, SocketException;

import 'android_dsh_catalog.dart';

/// 官方 registry 主机（只允许 HTTPS 默认端口）。
const String _registryHost = 'registry.npmjs.org';

/// dsh 子包名前缀。
const String _dshSubpackagePrefix = '@deepseek-ai/dsh-';

/// 升级解析默认值。
const int androidDshUpgradeMaxPackages = 1024;
const int androidDshUpgradeMaxConcurrency = 8;
const int androidDshUpgradeDefaultConcurrency = 6;
const int androidDshUpgradeDefaultRetries = 2;
const Duration androidDshUpgradeDefaultRetryDelay = Duration(milliseconds: 250);
const Duration androidDshUpgradeDefaultRequestTimeout = Duration(seconds: 20);
const Duration androidDshUpgradeDefaultTotalTimeout = Duration(minutes: 10);
const int androidDshUpgradeMaxMetadataBytes = 4 * 1024 * 1024;

final RegExp _canonicalVersionPattern = RegExp(
  r'^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})'
  r'(?:-rc\.(0|[1-9][0-9]{0,8}))?$',
);

final RegExp _dshSubpackagePattern = RegExp(
  r'^@deepseek-ai/dsh-[a-z0-9][a-z0-9._-]*$',
);

final RegExp _packageSegmentPattern = RegExp(r'^[a-z0-9][a-z0-9._-]*$');

/// registry 依赖范围允许字符（拒绝 git/file/link/alias 等非 registry 形式）。
final RegExp _registrySpecPattern = RegExp(r'^[0-9A-Za-z*^~<>=|.+ \-]+$');

bool _isCanonicalVersion(String value) =>
    _canonicalVersionPattern.hasMatch(value);

bool _isDshSubpackageName(String name) {
  if (name.length > 214) return false;
  if (!_dshSubpackagePattern.hasMatch(name)) return false;
  if (name.endsWith('.')) return false;
  if (name.contains('..')) return false;
  return true;
}

bool _isValidPackageName(String name) {
  if (name.isEmpty || name.length > 214) return false;
  if (name.startsWith('@')) {
    final slash = name.indexOf('/');
    if (slash <= 1 || slash != name.lastIndexOf('/')) return false;
    final scope = name.substring(1, slash);
    final base = name.substring(slash + 1);
    if (!_packageSegmentPattern.hasMatch(scope)) return false;
    if (!_packageSegmentPattern.hasMatch(base)) return false;
    if (base.endsWith('.') || base.contains('..')) return false;
    return true;
  }
  if (!_packageSegmentPattern.hasMatch(name)) return false;
  if (name.endsWith('.') || name.contains('..')) return false;
  return true;
}

/// 校验依赖值是否为 registry 可解析的 semver 范围/精确版本，拒绝链接与别名。
bool _isRegistrySpec(String value) {
  if (value.isEmpty || value.length > 128) return false;
  if (value != value.trim()) return false;
  if (!_registrySpecPattern.hasMatch(value)) return false;
  if (value.contains('..')) return false;
  if (value == '*' || value == 'x' || value == 'X') return true;
  if (!RegExp(r'[0-9]').hasMatch(value)) return false;
  for (final alternative in value.split('||')) {
    if (alternative.trim().isEmpty) return false;
  }
  return true;
}

/// 解析 npm 锁路径 `node_modules/...`，返回路径末端包名；不安全或非法返回 null。
String? _pathPackageName(String path) {
  if (path.isEmpty || path.length > 1024) return null;
  if (path.startsWith('/') || path.endsWith('/')) return null;
  if (path.contains('\\')) return null;
  for (final code in path.codeUnits) {
    if (code < 0x20 || code == 0x7f) return null;
  }
  final segments = path.split('/');
  if (segments.isEmpty || segments.first != 'node_modules') return null;
  var index = 1;
  String? lastName;
  while (index < segments.length) {
    final segment = segments[index];
    if (segment.isEmpty || segment == '.' || segment == '..') return null;
    if (segment.startsWith('@')) {
      if (index + 1 >= segments.length) return null;
      final name = segments[index + 1];
      if (name.isEmpty || name == '.' || name == '..') return null;
      lastName = '$segment/$name';
      index += 2;
    } else {
      lastName = segment;
      index += 1;
    }
  }
  return lastName;
}

String _canonicalTarballUrl(String name, String version) {
  final unscoped = name.startsWith('@')
      ? name.substring(name.indexOf('/') + 1)
      : name;
  return 'https://$_registryHost/$name/-/$unscoped-$version.tgz';
}

bool _isCanonicalTarballUrl(String value, String name, String version) {
  if (value != _canonicalTarballUrl(name, version)) return false;
  final uri = Uri.tryParse(value);
  if (uri == null) return false;
  if (uri.scheme != 'https' || uri.host != _registryHost) return false;
  if (uri.hasPort || uri.hasQuery || uri.hasFragment) return false;
  if (uri.userInfo.isNotEmpty) return false;
  return true;
}

/// 构造子包版本元数据 URI：
/// `https://registry.npmjs.org/@deepseek-ai%2F<name>/<version>`。
Uri _versionMetadataUri(String packageName, String version) {
  if (!_isDshSubpackageName(packageName)) {
    throw FormatException('invalid dsh subpackage name: "$packageName"');
  }
  if (!_isCanonicalVersion(version)) {
    throw FormatException('invalid dsh version: "$version"');
  }
  final encoded = packageName.replaceFirst('/', '%2F');
  return Uri.parse('https://$_registryHost/$encoded/$version');
}

// ---------------------------------------------------------------------------
// semver（仅用于 engines.node 检查，与 catalog 的范围语义保持一致）
// ---------------------------------------------------------------------------

final RegExp _semVerPattern = RegExp(
  r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)'
  r'(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?'
  r'(?:\+[0-9A-Za-z.-]+)?$',
);
final RegExp _rangeNumberPattern = RegExp(r'^(0|[1-9][0-9]*)$');
final RegExp _wildcardPattern = RegExp(r'^[xX*]$');

final class _SemVer {
  const _SemVer(this.major, this.minor, this.patch, this.preRelease);

  final int major;
  final int minor;
  final int patch;
  final List<String> preRelease;

  bool get isPreRelease => preRelease.isNotEmpty;

  static _SemVer? tryParse(String text) {
    var raw = text;
    if (raw.startsWith('v') || raw.startsWith('V')) raw = raw.substring(1);
    final match = _semVerPattern.firstMatch(raw);
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3)!);
    if (major == null || minor == null || patch == null) return null;
    final pre = match.group(4);
    return _SemVer(
      major,
      minor,
      patch,
      pre == null ? const <String>[] : pre.split('.'),
    );
  }

  int compareTo(_SemVer other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);
    if (preRelease.isEmpty && other.preRelease.isEmpty) return 0;
    if (preRelease.isEmpty) return 1;
    if (other.preRelease.isEmpty) return -1;
    final count = preRelease.length < other.preRelease.length
        ? preRelease.length
        : other.preRelease.length;
    for (var i = 0; i < count; i++) {
      final a = preRelease[i];
      final b = other.preRelease[i];
      final an = int.tryParse(a);
      final bn = int.tryParse(b);
      if (an != null && bn != null) {
        if (an != bn) return an.compareTo(bn);
      } else if (an != null) {
        return -1;
      } else if (bn != null) {
        return 1;
      } else {
        final result = a.compareTo(b);
        if (result != 0) return result;
      }
    }
    return preRelease.length.compareTo(other.preRelease.length);
  }

  bool sameTuple(_SemVer other) =>
      major == other.major && minor == other.minor && patch == other.patch;
}

final class _PartialVersion {
  const _PartialVersion(this.major, this.minor, this.patch, this.preRelease);

  final int? major;
  final int? minor;
  final int? patch;
  final List<String> preRelease;

  _SemVer get lower => _SemVer(major ?? 0, minor ?? 0, patch ?? 0, preRelease);
}

_PartialVersion? _parsePartialVersion(String text) {
  var raw = text;
  if (raw.startsWith('v') || raw.startsWith('V')) raw = raw.substring(1);
  final plus = raw.indexOf('+');
  if (plus >= 0) raw = raw.substring(0, plus);
  var preRelease = const <String>[];
  final dash = raw.indexOf('-');
  if (dash >= 0) {
    final preText = raw.substring(dash + 1);
    if (preText.isEmpty) return null;
    preRelease = preText.split('.');
    for (final id in preRelease) {
      if (id.isEmpty) return null;
    }
    raw = raw.substring(0, dash);
  }
  final parts = raw.split('.');
  if (parts.isEmpty || parts.length > 3) return null;
  final values = <int?>[];
  var wildcard = false;
  for (final part in parts) {
    if (_wildcardPattern.hasMatch(part)) {
      wildcard = true;
      values.add(null);
    } else {
      if (wildcard) return null;
      if (!_rangeNumberPattern.hasMatch(part)) return null;
      final number = int.tryParse(part);
      if (number == null) return null;
      values.add(number);
    }
  }
  if (preRelease.isNotEmpty) {
    if (values.length != 3 || values.any((value) => value == null)) return null;
  }
  return _PartialVersion(
    values.isNotEmpty ? values[0] : null,
    values.length > 1 ? values[1] : null,
    values.length > 2 ? values[2] : null,
    preRelease,
  );
}

final class _Comparator {
  const _Comparator(this.operator, this.version);

  final String operator;
  final _SemVer version;

  bool matches(_SemVer candidate) {
    final result = candidate.compareTo(version);
    switch (operator) {
      case '>=':
        return result >= 0;
      case '>':
        return result > 0;
      case '<=':
        return result <= 0;
      case '<':
        return result < 0;
      case '=':
        return result == 0;
    }
    return false;
  }
}

List<_Comparator>? _parseAlternative(String alternative) {
  var text = alternative.trim();
  if (text.isEmpty) return null;
  text = text.replaceAll(RegExp(r'(>=|<=|>|<|=|\^|~)\s+'), r'$1');
  final hyphen = RegExp(r'^(\S+)\s+-\s+(\S+)$').firstMatch(text);
  if (hyphen != null) {
    final left = _parsePartialVersion(hyphen.group(1)!);
    final right = _parsePartialVersion(hyphen.group(2)!);
    if (left == null || right == null) return null;
    final comparators = <_Comparator>[];
    if (left.major != null) {
      comparators.add(_Comparator('>=', left.lower));
    }
    if (right.major != null) {
      if (right.minor == null) {
        comparators.add(
          _Comparator('<', _SemVer(right.major! + 1, 0, 0, const <String>[])),
        );
      } else if (right.patch == null) {
        comparators.add(
          _Comparator(
            '<',
            _SemVer(right.major!, right.minor! + 1, 0, const <String>[]),
          ),
        );
      } else {
        comparators.add(_Comparator('<=', right.lower));
      }
    }
    return comparators;
  }
  final comparators = <_Comparator>[];
  for (final token in text.split(RegExp(r'\s+'))) {
    if (token.isEmpty) continue;
    var op = '';
    var rest = token;
    for (final candidate in const <String>[
      '>=',
      '<=',
      '^',
      '~',
      '>',
      '<',
      '=',
    ]) {
      if (token.startsWith(candidate)) {
        op = candidate;
        rest = token.substring(candidate.length);
        break;
      }
    }
    if (rest.isEmpty) return null;
    final partial = _parsePartialVersion(rest);
    if (partial == null) return null;
    if (partial.major == null) {
      if (op == '' ||
          op == '=' ||
          op == '>=' ||
          op == '<=' ||
          op == '^' ||
          op == '~') {
        continue;
      }
      return null;
    }
    switch (op) {
      case '':
      case '=':
        if (partial.minor == null) {
          comparators.add(
            _Comparator('>=', _SemVer(partial.major!, 0, 0, const <String>[])),
          );
          comparators.add(
            _Comparator(
              '<',
              _SemVer(partial.major! + 1, 0, 0, const <String>[]),
            ),
          );
        } else if (partial.patch == null) {
          comparators.add(
            _Comparator(
              '>=',
              _SemVer(partial.major!, partial.minor!, 0, const <String>[]),
            ),
          );
          comparators.add(
            _Comparator(
              '<',
              _SemVer(partial.major!, partial.minor! + 1, 0, const <String>[]),
            ),
          );
        } else {
          comparators.add(_Comparator('=', partial.lower));
        }
      case '>=':
        comparators.add(_Comparator('>=', partial.lower));
      case '>':
        if (partial.minor == null) {
          comparators.add(
            _Comparator(
              '>=',
              _SemVer(partial.major! + 1, 0, 0, const <String>[]),
            ),
          );
        } else if (partial.patch == null) {
          comparators.add(
            _Comparator(
              '>=',
              _SemVer(partial.major!, partial.minor! + 1, 0, const <String>[]),
            ),
          );
        } else {
          comparators.add(_Comparator('>', partial.lower));
        }
      case '<=':
        if (partial.minor == null) {
          comparators.add(
            _Comparator(
              '<',
              _SemVer(partial.major! + 1, 0, 0, const <String>[]),
            ),
          );
        } else if (partial.patch == null) {
          comparators.add(
            _Comparator(
              '<',
              _SemVer(partial.major!, partial.minor! + 1, 0, const <String>[]),
            ),
          );
        } else {
          comparators.add(_Comparator('<=', partial.lower));
        }
      case '<':
        comparators.add(_Comparator('<', partial.lower));
      case '^':
        {
          final lower = partial.lower;
          final _SemVer upper;
          if (partial.major! > 0) {
            upper = _SemVer(partial.major! + 1, 0, 0, const <String>[]);
          } else if (partial.minor == null) {
            upper = const _SemVer(1, 0, 0, <String>[]);
          } else if (partial.minor! > 0) {
            upper = _SemVer(0, partial.minor! + 1, 0, const <String>[]);
          } else if (partial.patch == null) {
            upper = const _SemVer(0, 1, 0, <String>[]);
          } else {
            upper = _SemVer(0, 0, partial.patch! + 1, const <String>[]);
          }
          comparators.add(_Comparator('>=', lower));
          comparators.add(_Comparator('<', upper));
        }
      case '~':
        {
          final lower = partial.lower;
          final _SemVer upper;
          if (partial.minor == null) {
            upper = _SemVer(partial.major! + 1, 0, 0, const <String>[]);
          } else {
            upper = _SemVer(
              partial.major!,
              partial.minor! + 1,
              0,
              const <String>[],
            );
          }
          comparators.add(_Comparator('>=', lower));
          comparators.add(_Comparator('<', upper));
        }
      default:
        return null;
    }
  }
  return comparators;
}

bool _satisfiesRange(String versionText, String rangeText) {
  final version = _SemVer.tryParse(versionText);
  if (version == null) return false;
  for (final alternative in rangeText.split('||')) {
    final comparators = _parseAlternative(alternative);
    if (comparators == null) return false;
    if (comparators.isEmpty) {
      if (!version.isPreRelease) return true;
      continue;
    }
    if (!comparators.every((comparator) => comparator.matches(version))) {
      continue;
    }
    if (version.isPreRelease) {
      final allowed = comparators.any(
        (comparator) =>
            comparator.version.isPreRelease &&
            comparator.version.sameTuple(version),
      );
      if (!allowed) continue;
    }
    return true;
  }
  return false;
}

// ---------------------------------------------------------------------------
// 基线锁条目解析与目标元数据校验
// ---------------------------------------------------------------------------

Map<String, String> _parseBaselineDependencies(
  Object? raw,
  String field,
  String baselineVersion,
  String targetVersion,
) {
  if (raw == null) return <String, String>{};
  if (raw is! Map) {
    throw FormatException('$field must be an object');
  }
  final result = <String, String>{};
  for (final entry in raw.entries) {
    final name = entry.key;
    final pin = entry.value;
    if (name is! String || name.isEmpty || !_isValidPackageName(name)) {
      throw FormatException('$field contains an invalid package name');
    }
    if (pin is! String || pin.isEmpty) {
      throw FormatException('$field.$name must be a non-empty string');
    }
    if (name.startsWith(_dshSubpackagePrefix)) {
      if (!_isDshSubpackageName(name)) {
        throw FormatException('$field.$name is not a valid dsh subpackage');
      }
      if (!_isCanonicalVersion(pin)) {
        throw FormatException(
          '$field.$name must be an exact canonical version pin (got "$pin")',
        );
      }
      result[name] = pin == baselineVersion ? targetVersion : pin;
    } else {
      if (!_isRegistrySpec(pin)) {
        throw FormatException('$field.$name has unsupported specifier "$pin"');
      }
      result[name] = pin;
    }
  }
  return result;
}

final class _Target {
  _Target({
    required this.index,
    required this.path,
    required this.name,
    required this.dependencies,
    required this.optionalDependencies,
    required this.peerDependencies,
  });

  final int index;
  final String path;
  final String name;
  final Map<String, String> dependencies;
  final Map<String, String> optionalDependencies;
  final Map<String, String> peerDependencies;
}

final class _ManifestVerifier {
  _ManifestVerifier(this.target, this.version, this.nodeVersion);

  final _Target target;
  final String version;
  final String nodeVersion;

  Never _reject(String reason) => throw AndroidDshCatalogException(
    'dsh subpackage ${target.name}@$version rejected: $reason',
  );

  Map<String, dynamic> verify(String text) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw AndroidDshCatalogException(
        'dsh metadata for ${target.name}@$version is not valid JSON',
        cause: error,
      );
    }
    if (decoded is! Map) _reject('metadata must be a JSON object');
    final raw = <String, Object?>{};
    for (final entry in decoded.entries) {
      final key = entry.key;
      if (key is! String) _reject('metadata keys must be strings');
      raw[key] = entry.value;
    }
    if (raw['name'] != target.name) _reject('name mismatch');
    if (raw['version'] != version) _reject('version mismatch');
    if (raw['license'] != 'MIT') _reject('license must be MIT');
    if (raw.containsKey('deprecated') && raw['deprecated'] != null) {
      final deprecated = raw['deprecated'];
      if (deprecated is! String || deprecated.isNotEmpty) {
        _reject('deprecated package is not allowed');
      }
    }
    for (final key in const <String>[
      'bundledDependencies',
      'bundleDependencies',
    ]) {
      if (!raw.containsKey(key)) continue;
      final value = raw[key];
      final emptyList = value is List && value.isEmpty;
      if (value != null && !emptyList && value != false) {
        _reject('bundled dependencies are not allowed');
      }
    }
    final dist = raw['dist'];
    if (dist is! Map) _reject('dist must be an object');
    final tarball = dist['tarball'];
    if (tarball is! String) _reject('dist.tarball must be a string');
    if (!_isCanonicalTarballUrl(tarball, target.name, version)) {
      _reject('dist.tarball must be the canonical HTTPS registry URL');
    }
    final integrity = dist['integrity'];
    if (integrity is! String ||
        !AndroidDshPackage.isValidIntegrity(integrity)) {
      _reject('dist.integrity must be a canonical sha512 SRI');
    }
    for (final field in const <String>['unpackedSize', 'fileCount']) {
      if (!dist.containsKey(field) || dist[field] == null) continue;
      final value = dist[field];
      if (value is! int || value <= 0) {
        _reject('dist.$field must be a positive integer');
      }
    }
    for (final field in const <String>['os', 'cpu']) {
      if (!raw.containsKey(field) || raw[field] == null) continue;
      final value = raw[field];
      if (value is! List) _reject('$field must be a list');
      if (value.isNotEmpty) _reject('$field restrictions are not allowed');
    }
    if (raw.containsKey('engines') && raw['engines'] != null) {
      final engines = raw['engines'];
      if (engines is! Map) _reject('engines must be an object');
      for (final entry in engines.entries) {
        final key = entry.key;
        if (key is! String || key.isEmpty) {
          _reject('engines keys must be non-empty strings');
        }
        final value = entry.value;
        if (value is! String || value.isEmpty) {
          _reject('engines.$key must be a non-empty string');
        }
        if (key == 'node' && !_satisfiesRange(nodeVersion, value)) {
          _reject(
            'engines.node "$value" is not satisfied by Node $nodeVersion',
          );
        }
      }
    }

    final dependencies = _parseManifestDependencies(
      raw['dependencies'],
      'dependencies',
    );
    final optionalDependencies = _parseManifestDependencies(
      raw['optionalDependencies'],
      'optionalDependencies',
    );
    final peerDependencies = _parseManifestDependencies(
      raw['peerDependencies'],
      'peerDependencies',
    );
    // peerDependenciesMeta 是可选元数据，锁条目未携带基线值；仅做结构校验。
    _parsePeerDependenciesMeta(raw['peerDependenciesMeta'], peerDependencies);

    _verifyOptionalAware(
      'dependencies',
      target.dependencies,
      target.optionalDependencies,
      dependencies,
      optionalDependencies,
    );
    _verifyPeerDependencies(peerDependencies);

    return <String, dynamic>{
      'path': target.path,
      'name': target.name,
      'version': version,
      'uri': tarball,
      'integrity': integrity,
      'license': 'MIT',
      'dependencies': dependencies,
      'optionalDependencies': optionalDependencies,
      'peerDependencies': peerDependencies,
    };
  }

  Map<String, String> _parseManifestDependencies(Object? raw, String field) {
    if (raw == null) return <String, String>{};
    if (raw is! Map) _reject('$field must be an object');
    final result = <String, String>{};
    for (final entry in raw.entries) {
      final name = entry.key;
      final spec = entry.value;
      if (name is! String || name.isEmpty || !_isValidPackageName(name)) {
        _reject('$field contains an invalid package name');
      }
      if (spec is! String || spec.isEmpty) {
        _reject('$field.$name must be a non-empty string');
      }
      if (name.startsWith(_dshSubpackagePrefix)) {
        if (!_isDshSubpackageName(name)) {
          _reject('$field.$name is not a valid dsh subpackage');
        }
        if (!_isCanonicalVersion(spec)) {
          _reject('$field.$name must be an exact canonical version pin');
        }
      } else if (!_isRegistrySpec(spec)) {
        _reject('$field.$name has unsupported specifier "$spec"');
      }
      result[name] = spec;
    }
    return result;
  }

  Map<String, Map<String, bool>>? _parsePeerDependenciesMeta(
    Object? raw,
    Map<String, String> peerDependencies,
  ) {
    if (raw == null) return null;
    if (raw is! Map) _reject('peerDependenciesMeta must be an object');
    final result = <String, Map<String, bool>>{};
    for (final entry in raw.entries) {
      final name = entry.key;
      if (name is! String || !_isValidPackageName(name)) {
        _reject('peerDependenciesMeta contains an invalid package name');
      }
      if (!peerDependencies.containsKey(name)) {
        _reject('peerDependenciesMeta.$name is not a declared peer dependency');
      }
      final value = entry.value;
      if (value is! Map) {
        _reject('peerDependenciesMeta.$name must be an object');
      }
      var optional = false;
      for (final metaEntry in value.entries) {
        if (metaEntry.key != 'optional') {
          _reject(
            'peerDependenciesMeta.$name has unsupported key "${metaEntry.key}"',
          );
        }
        final flag = metaEntry.value;
        if (flag is! bool) {
          _reject('peerDependenciesMeta.$name.optional must be a boolean');
        }
        optional = flag;
      }
      result[name] = <String, bool>{'optional': optional};
    }
    return result;
  }

  void _verifyPeerDependencies(Map<String, String> actual) {
    if (actual.length != target.peerDependencies.length) {
      _reject('peerDependencies changed');
    }
    for (final entry in actual.entries) {
      final expected = target.peerDependencies[entry.key];
      if (expected == null) {
        _reject('peerDependencies.${entry.key} is a new peer dependency');
      }
      if (expected != entry.value) {
        _reject(
          'peerDependencies.${entry.key} changed from "$expected" to "${entry.value}"',
        );
      }
    }
  }

  /// 比对 dependencies/optionalDependencies 并集：
  /// - 只允许基线为 [baselineVersion] 的 dsh-* 内部 pin 被替换为新版本；
  /// - 兼容 npm lock 对 optional 重叠去重（manifest 同时列出时，锁只保留其一）。
  void _verifyOptionalAware(
    String field,
    Map<String, String> expectedDep,
    Map<String, String> expectedOpt,
    Map<String, String> actualDep,
    Map<String, String> actualOpt,
  ) {
    for (final entry in actualDep.entries) {
      final name = entry.key;
      final value = entry.value;
      final expectedRequired = expectedDep[name];
      final expectedOptional = expectedOpt[name];
      if (expectedRequired == null && expectedOptional == null) {
        _reject('$field.$name is a new dependency');
      }
      if (expectedRequired != null && expectedRequired != value) {
        _reject('$field.$name changed from "$expectedRequired" to "$value"');
      }
      if (expectedOptional != null && expectedOptional != value) {
        _reject('$field.$name changed from "$expectedOptional" to "$value"');
      }
      if (expectedRequired == null && actualOpt[name] != value) {
        _reject('$field.$name must stay optional');
      }
    }
    for (final entry in actualOpt.entries) {
      final name = entry.key;
      final value = entry.value;
      final expectedRequired = expectedDep[name];
      final expectedOptional = expectedOpt[name];
      if (expectedRequired == null && expectedOptional == null) {
        _reject('$field.$name is a new dependency');
      }
      if (expectedRequired != null && expectedRequired != value) {
        _reject('$field.$name changed from "$expectedRequired" to "$value"');
      }
      if (expectedOptional != null && expectedOptional != value) {
        _reject('$field.$name changed from "$expectedOptional" to "$value"');
      }
      if (expectedOptional == null && actualDep[name] != value) {
        _reject('$field.$name must stay required');
      }
    }
    for (final entry in expectedDep.entries) {
      if (actualDep[entry.key] != entry.value) {
        _reject('$field.${entry.key} is missing or changed');
      }
    }
    for (final entry in expectedOpt.entries) {
      if (actualOpt[entry.key] != entry.value) {
        _reject('$field.${entry.key} is missing or changed');
      }
    }
  }
}

/// Android 单 APK 内嵌 dsh 的版本升级解析器。
///
/// 输入 APK 内置锁的 `packages` 数组，输出供 [AndroidDshDependencies] 使用
/// 的新 `packages` 数组：
/// - [baselineVersion] == [version] 时仅复制数组，不访问网络、不校验条目；
/// - 否则只对 `@deepseek-ai/dsh-*` 且锁内 `version` 等于 [baselineVersion]
///   的子包重新获取对应 [version] 的官方 registry 元数据，并做严格透明校验：
///   canonical HTTPS tarball、严格 sha512 SRI、MIT 许可、禁止弃用/平台限制/
///   打包依赖/新依赖/未知依赖范围；依赖图只允许原本指向 [baselineVersion]
///   的 dsh-* exact pin 替换为 [version]；
/// - 非 dsh 第三方包以及版本不等于基线的条目原样保留。
///
/// 批次并发默认 6（上限 8），单包有限重试（默认 2），单请求超时默认 20s，
/// 整批共享截止时间默认 10min（可自定义 [totalTimeout]），包数上限 1024。
/// 任何校验或网络失败均抛 [AndroidDshCatalogException]。
final class AndroidDshUpgrade {
  AndroidDshUpgrade({
    AndroidDshMetadataTransport? transport,
    this.maxConcurrency = androidDshUpgradeDefaultConcurrency,
    this.maxRetries = androidDshUpgradeDefaultRetries,
    this.retryDelay = androidDshUpgradeDefaultRetryDelay,
    this.requestTimeout = androidDshUpgradeDefaultRequestTimeout,
    this.totalTimeout = androidDshUpgradeDefaultTotalTimeout,
    int maxPackages = androidDshUpgradeMaxPackages,
    this.nodeVersion = androidEmbeddedNodeVersion,
  }) : transport = transport ?? HttpAndroidDshMetadataTransport(),
       _maxPackages = maxPackages {
    if (maxConcurrency < 1 ||
        maxConcurrency > androidDshUpgradeMaxConcurrency) {
      throw ArgumentError.value(
        maxConcurrency,
        'maxConcurrency',
        'must be between 1 and $androidDshUpgradeMaxConcurrency',
      );
    }
    if (maxRetries < 0 || maxRetries > 5) {
      throw ArgumentError.value(
        maxRetries,
        'maxRetries',
        'must be between 0 and 5',
      );
    }
    if (retryDelay < Duration.zero) {
      throw ArgumentError.value(
        retryDelay,
        'retryDelay',
        'must not be negative',
      );
    }
    if (requestTimeout <= Duration.zero) {
      throw ArgumentError.value(
        requestTimeout,
        'requestTimeout',
        'must be positive',
      );
    }
    if (totalTimeout <= Duration.zero) {
      throw ArgumentError.value(
        totalTimeout,
        'totalTimeout',
        'must be positive',
      );
    }
    if (maxPackages < 1 || maxPackages > androidDshUpgradeMaxPackages) {
      throw ArgumentError.value(
        maxPackages,
        'maxPackages',
        'must be between 1 and $androidDshUpgradeMaxPackages',
      );
    }
    if (_SemVer.tryParse(nodeVersion) == null) {
      throw ArgumentError.value(
        nodeVersion,
        'nodeVersion',
        'must be a semver version',
      );
    }
  }

  final AndroidDshMetadataTransport transport;
  final int maxConcurrency;
  final int maxRetries;
  final Duration retryDelay;
  final Duration requestTimeout;
  final Duration totalTimeout;
  final int _maxPackages;
  final String nodeVersion;

  /// 返回与 [packages] 等长、同顺序的新列表；不修改输入条目。
  Future<List<dynamic>> resolve({
    required List<dynamic> packages,
    required String baselineVersion,
    required String version,
    void Function(int completed, int total)? onProgress,
  }) async {
    if (!_isCanonicalVersion(baselineVersion)) {
      throw FormatException('invalid dsh baseline version: "$baselineVersion"');
    }
    if (!_isCanonicalVersion(version)) {
      throw FormatException('invalid dsh version: "$version"');
    }
    if (packages.length > _maxPackages) {
      throw FormatException(
        'too many packages: ${packages.length} exceeds maximum $_maxPackages',
      );
    }
    if (version == baselineVersion) {
      return List<dynamic>.of(packages);
    }

    final targets = <_Target>[];
    final targetByIndex = <int, _Target>{};
    final seenPaths = <String>{};
    for (var index = 0; index < packages.length; index++) {
      final raw = packages[index];
      if (raw is! Map) {
        throw FormatException('package entry #$index must be an object');
      }
      final path = raw['path'];
      final name = raw['name'];
      if (path is! String || path.isEmpty) {
        throw FormatException(
          'package entry #$index path must be a non-empty string',
        );
      }
      if (name is! String || name.isEmpty || !_isValidPackageName(name)) {
        throw FormatException(
          'package entry #$index has an invalid package name',
        );
      }
      if (_pathPackageName(path) != name) {
        throw FormatException(
          'package entry #$index path does not match package name: $path',
        );
      }
      if (!seenPaths.add(path.toLowerCase())) {
        throw FormatException('duplicate package path: $path');
      }
      if (!name.startsWith(_dshSubpackagePrefix)) continue;
      if (!_isDshSubpackageName(name)) {
        throw FormatException(
          'package entry #$index is not a valid dsh subpackage: $name',
        );
      }
      final entryVersion = raw['version'];
      if (entryVersion is! String || entryVersion.isEmpty) {
        throw FormatException(
          'package entry #$index version must be a non-empty string',
        );
      }
      if (entryVersion != baselineVersion) continue;
      final target = _Target(
        index: index,
        path: path,
        name: name,
        dependencies: _parseBaselineDependencies(
          raw['dependencies'],
          'dependencies',
          baselineVersion,
          version,
        ),
        optionalDependencies: _parseBaselineDependencies(
          raw['optionalDependencies'],
          'optionalDependencies',
          baselineVersion,
          version,
        ),
        peerDependencies: _parseBaselineDependencies(
          raw['peerDependencies'],
          'peerDependencies',
          baselineVersion,
          version,
        ),
      );
      targets.add(target);
      targetByIndex[index] = target;
    }

    final total = targets.length;
    final resolved = <int, Map<String, dynamic>>{};
    if (total == 0) {
      onProgress?.call(0, 0);
      return List<dynamic>.of(packages);
    }
    // 使用单调时钟计量整批预算：墙钟可能跳变，且 Windows 上 DateTime.now()
    // 只有毫秒级粒度；Stopwatch 为微秒级单调时间，避免预算被拉长或提前耗尽。
    final batchClock = Stopwatch()..start();
    var nextIndex = 0;
    var completed = 0;
    var aborted = false;
    onProgress?.call(0, total);

    Future<void> worker() async {
      while (!aborted) {
        final index = nextIndex;
        if (index >= total) return;
        nextIndex = index + 1;
        final target = targets[index];
        try {
          final text = await _fetchManifestText(
            target,
            version,
            batchClock,
            isAborted: () => aborted,
          );
          final entry = _ManifestVerifier(
            target,
            version,
            nodeVersion,
          ).verify(text);
          // 首个失败已把整批标记为 aborted：在途 worker 稍后返回时不得再回写
          // 进度或结果，避免失败批次出现“晚到成功”的进度与条目。
          if (aborted) return;
          resolved[target.index] = entry;
          completed++;
          onProgress?.call(completed, total);
        } catch (_) {
          aborted = true;
          rethrow;
        }
      }
    }

    final workerCount = total < maxConcurrency ? total : maxConcurrency;
    await Future.wait(
      List<Future<void>>.generate(workerCount, (_) => worker()),
      eagerError: true,
    );

    final output = <dynamic>[];
    for (var index = 0; index < packages.length; index++) {
      final target = targetByIndex[index];
      if (target == null) {
        output.add(packages[index]);
      } else {
        output.add(resolved[index]);
      }
    }
    return output;
  }

  Future<String> _fetchManifestText(
    _Target target,
    String version,
    Stopwatch batchClock,
    {bool Function()? isAborted}
  ) async {
    final uri = _versionMetadataUri(target.name, version);
    Object? lastError;
    var attempts = 0;
    while (true) {
      // 整批已被首个失败标记为 aborted：在途 worker 不再发起新请求（含重试），
      // 避免首错之后仍产生额外网络工作；这不影响首错的即时抛出。
      if (isAborted?.call() ?? false) {
        throw AndroidDshCatalogException(
          'dsh metadata upgrade for ${target.name}@$version aborted '
          'after another target failed',
          cause: lastError,
        );
      }
      attempts++;
      final remaining = totalTimeout - batchClock.elapsed;
      if (remaining <= Duration.zero) {
        throw _totalTimeoutError(target, version, lastError);
      }
      // Dart 的 Timer 以毫秒为粒度截断（亚毫秒时长会立即触发），因此按整批
      // 剩余预算限定的请求可能在截止前不到 1ms 就抛出 TimeoutException；
      // 此时预算已视为耗尽，直接按整批超时失败，不再据此新发请求。
      final boundedByTotal = remaining < requestTimeout;
      final limit = boundedByTotal ? remaining : requestTimeout;
      try {
        final text = await transport.fetch(uri).timeout(limit);
        if (text.length > androidDshUpgradeMaxMetadataBytes) {
          throw AndroidDshCatalogException(
            'dsh metadata for ${target.name}@$version exceeded '
            '$androidDshUpgradeMaxMetadataBytes characters',
          );
        }
        return text;
      } on AndroidDshCatalogException catch (error) {
        if (!_isTransient(error.cause)) rethrow;
        lastError = error;
      } on TimeoutException catch (error) {
        lastError = error;
      } on SocketException catch (error) {
        lastError = error;
      } on HttpException catch (error) {
        lastError = error;
      }
      // 被整批剩余预算截断的请求一旦超时，说明整批预算已耗尽：不再重试。
      if (boundedByTotal && lastError is TimeoutException) {
        throw _totalTimeoutError(target, version, lastError);
      }
      if (attempts > maxRetries) break;
      final remainingBeforeRetry = totalTimeout - batchClock.elapsed;
      if (remainingBeforeRetry <= Duration.zero) break;
      var delay = retryDelay * attempts;
      if (delay > remainingBeforeRetry) delay = remainingBeforeRetry;
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      }
    }
    if (batchClock.elapsed >= totalTimeout) {
      throw _totalTimeoutError(target, version, lastError);
    }
    if (lastError is AndroidDshCatalogException) throw lastError;
    if (lastError is TimeoutException) {
      throw AndroidDshCatalogException(
        'dsh metadata request for ${target.name}@$version timed out '
        'after ${requestTimeout.inMilliseconds} ms',
        cause: lastError,
      );
    }
    throw AndroidDshCatalogException(
      'dsh metadata request for ${target.name}@$version failed',
      cause: lastError,
    );
  }

  AndroidDshCatalogException _totalTimeoutError(
    _Target target,
    String version,
    Object? lastError,
  ) => AndroidDshCatalogException(
    'dsh metadata upgrade for ${target.name}@$version timed out '
    'after ${totalTimeout.inMilliseconds} ms',
    cause: lastError ?? TimeoutException('dsh upgrade timed out', totalTimeout),
  );

  bool _isTransient(Object? error) =>
      error is SocketException ||
      error is HttpException ||
      error is TimeoutException;
}
