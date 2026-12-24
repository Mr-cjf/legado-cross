import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'android_dsh_catalog.dart';
import 'runtime_release_catalog.dart';

/// 内嵌 Android `@deepseek-ai/dsh` 闭包锁文件（`assets/dsh/android-dsh-lock.json`）。
///
/// 锁文件是随应用发布的只读资产，描述基线主包（版本、完整性、解包大小）、
/// 入口与精确依赖闭包。`schemaVersion` 固定为 1：
///
/// ```json
/// {
///   "schemaVersion": 1,
///   "nodeVersion": "24.24.0",
///   "baseline": {"version": "0.3.0-rc.3", "integrity": "sha512-...", "unpackedBytes": 10885572},
///   "entry": "lib/bin.js",
///   "dependencies": {"@deepseek-ai/dsh-base": "0.3.0-rc.3"},
///   "optionalDependencies": {},
///   "packages": [
///     {
///       "path": "node_modules/@deepseek-ai/dsh-base",
///       "name": "@deepseek-ai/dsh-base",
///       "version": "0.3.0-rc.3",
///       "uri": "https://registry.npmjs.org/@deepseek-ai/dsh-base/-/dsh-base-0.3.0-rc.3.tgz",
///       "integrity": "sha512-..."
///     }
///   ]
/// }
/// ```
///
/// 锁文件允许携带额外元数据（例如说明排除了哪些原生包、生成时间等），解析时
/// 忽略未知字段。`packages` 的路径安全与完整性由安装器再次校验；这里只做 JSON
/// 结构、数量上限（1024）与基本格式校验。应用内资产被视为可信。
///
/// 升级规则：仅当锁文件基线依赖中某个 `@deepseek-ai/dsh-*` 包的 pin 恰好等于
/// `baseline.version` 时，才允许（并要求）新主包把它提升到目标版本；其余依赖
/// （包括 pin 不等于基线版本的 `@deepseek-ai/dsh-*`）必须与锁文件严格一致。
///
/// 校验只读取元数据，绝不会执行 `package.json` 中的 `scripts`。
final class AndroidDshLock {
  AndroidDshLock._({
    required this._lockHash,
    required this._nodeVersion,
    required this._baseline,
    required this._entry,
    required this._dependencies,
    required this._optionalDependencies,
    required this._packages,
  });

  /// 锁文件在 Flutter assets 中的固定路径。
  static const String assetPath = 'assets/dsh/android-dsh-lock.json';

  /// 当前支持的锁文件 schema 版本。
  static const int schemaVersion = 1;

  /// `packages` 数组允许的最大条目数。
  static const int maxPackages = 1024;

  static const String _packageName = '@deepseek-ai/dsh';
  static const String _binName = 'dsh';

  final String _lockHash;
  final String _nodeVersion;
  final RuntimeRelease _baseline;
  final String _entry;
  final Map<String, String> _dependencies;
  final Map<String, String> _optionalDependencies;
  final List<dynamic> _packages;

  /// 原始锁文件文本的 SHA-256（UTF-8 字节、小写十六进制）。
  String get lockHash => _lockHash;

  /// 基线主包的 [RuntimeRelease]（`RuntimeRelease.androidNpm`）。
  RuntimeRelease get baseline => _baseline;

  /// 主包入口相对路径（官方 `bin.dsh`，即 `lib/bin.js`）。
  String get entry => _entry;

  /// 锁文件内的包清单（只读数组，元素也是只读对象）。
  List<dynamic> get packages => _packages;

  /// 解析并校验锁文件 JSON 文本；任何结构/格式错误抛 [FormatException]。
  factory AndroidDshLock.parse(String text) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const FormatException('android dsh lock must be valid JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('android dsh lock must be a JSON object');
    }

    final rawSchemaVersion = decoded['schemaVersion'];
    if (rawSchemaVersion is! int || rawSchemaVersion != schemaVersion) {
      throw FormatException(
        'android dsh lock schemaVersion must be $schemaVersion',
      );
    }

    final rawNodeVersion = decoded['nodeVersion'];
    if (rawNodeVersion is! String ||
        rawNodeVersion != androidEmbeddedNodeVersion) {
      throw FormatException(
        'android dsh lock nodeVersion must be $androidEmbeddedNodeVersion',
      );
    }

    final baseline = _parseBaseline(decoded['baseline']);

    final rawEntry = decoded['entry'];
    if (rawEntry is! String || !_isSafeRelativePath(rawEntry)) {
      throw const FormatException(
        'android dsh lock entry must be a safe relative path',
      );
    }

    final dependencies = _parseDependencyMap(
      decoded['dependencies'],
      'dependencies',
    );
    if (dependencies.isEmpty) {
      throw const FormatException(
        'android dsh lock dependencies must not be empty',
      );
    }
    final optionalDependencies = _parseDependencyMap(
      decoded['optionalDependencies'],
      'optionalDependencies',
    );
    final packages = _parsePackages(decoded['packages']);

    final lockHash = sha256.convert(utf8.encode(text)).toString();
    return AndroidDshLock._(
      lockHash: lockHash,
      nodeVersion: rawNodeVersion,
      baseline: baseline,
      entry: rawEntry,
      dependencies: dependencies,
      optionalDependencies: optionalDependencies,
      packages: packages,
    );
  }

  /// 从 `rootBundle` 读取 [assetPath] 并解析。
  static Future<AndroidDshLock> load() async {
    final text = await rootBundle.loadString(assetPath);
    return AndroidDshLock.parse(text);
  }

  /// 校验主包 `package.json` 元数据是否与 [release] 和本锁文件一致。
  ///
  /// 检查项：包名、版本（等于 `release.runtimeVersion`）、MIT 许可证、
  /// `engines.node` 可被内嵌 Node 满足、`bin` 入口、`dependencies` /
  /// `optionalDependencies` 精确闭包、拒绝 `bundledDependencies`。
  ///
  /// 内部 `@deepseek-ai/dsh-*` 依赖只有在锁文件基线中 pin 等于基线版本时才允许
  /// 提升到 `release.runtimeVersion`；其他条目必须严格不变。
  ///
  /// 不会读取或执行 `package.json` 中的 `scripts`。
  void validatePackageJson(Map<String, dynamic> json, RuntimeRelease release) {
    if (!release.isAndroidNpm) {
      throw ArgumentError.value(
        release,
        'release',
        'must be an Android npm release',
      );
    }
    release.validate();

    // 只校验元数据，不接触 scripts。
    if (json.containsKey('bundledDependencies') ||
        json.containsKey('bundleDependencies')) {
      throw const FormatException(
        'package.json must not declare bundledDependencies',
      );
    }
    if (json['name'] != _packageName) {
      throw const FormatException('package.json name must be $_packageName');
    }
    if (json['version'] != release.runtimeVersion) {
      throw FormatException(
        'package.json version must be ${release.runtimeVersion} '
        '(got "${json['version']}")',
      );
    }
    if (json['license'] != 'MIT') {
      throw const FormatException('package.json license must be MIT');
    }

    final engines = json['engines'];
    if (engines is! Map) {
      throw const FormatException('package.json engines must be an object');
    }
    final enginesNode = engines['node'];
    if (enginesNode is! String || enginesNode.isEmpty) {
      throw const FormatException(
        'package.json engines.node must be a non-empty string',
      );
    }
    if (!_satisfiesRange(_nodeVersion, enginesNode)) {
      throw FormatException(
        'package.json engines.node "$enginesNode" is not satisfied by '
        'embedded Node $_nodeVersion',
      );
    }

    final bin = json['bin'];
    if (bin is! Map || bin.length != 1 || bin[_binName] != _entry) {
      throw FormatException(
        'package.json bin must be exactly {"$_binName": "$_entry"}',
      );
    }

    final actualDependencies = _readPackageDependencyMap(
      json,
      'dependencies',
      required: true,
    );
    _validateClosure(
      _dependencies,
      actualDependencies,
      release.runtimeVersion,
      'dependencies',
    );
    final actualOptionalDependencies = _readPackageDependencyMap(
      json,
      'optionalDependencies',
      required: false,
    );
    _validateClosure(
      _optionalDependencies,
      actualOptionalDependencies,
      release.runtimeVersion,
      'optionalDependencies',
    );
  }

  /// 判断候选主包 [package] 的 `dependencies` / `optionalDependencies`
  /// 是否满足与本锁文件相同的升级兼容规则。
  bool isCompatible(AndroidDshPackage package) {
    return _matchesClosure(
          _dependencies,
          package.dependencies,
          package.version,
        ) &&
        _matchesClosure(
          _optionalDependencies,
          package.optionalDependencies,
          package.version,
        );
  }

  static RuntimeRelease _parseBaseline(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      throw const FormatException(
        'android dsh lock baseline must be an object',
      );
    }
    final version = raw['version'];
    final integrity = raw['integrity'];
    final unpackedBytes = raw['unpackedBytes'];
    if (version is! String || version.isEmpty) {
      throw const FormatException(
        'android dsh lock baseline.version must be a non-empty string',
      );
    }
    if (integrity is! String || integrity.isEmpty) {
      throw const FormatException(
        'android dsh lock baseline.integrity must be a non-empty string',
      );
    }
    if (unpackedBytes is! int || unpackedBytes < 0) {
      throw const FormatException(
        'android dsh lock baseline.unpackedBytes must be a non-negative integer',
      );
    }
    final release = RuntimeRelease.androidNpm(
      version: version,
      integrity: integrity,
      unpackedBytes: unpackedBytes,
    );
    try {
      release.validate();
    } on FormatException catch (error) {
      throw FormatException(
        'android dsh lock baseline is invalid: ${error.message}',
      );
    }
    return release;
  }

  static Map<String, String> _parseDependencyMap(Object? raw, String field) {
    if (raw is! Map<String, dynamic>) {
      throw FormatException('android dsh lock $field must be an object');
    }
    final result = <String, String>{};
    for (final entry in raw.entries) {
      final value = entry.value;
      if (entry.key.isEmpty || value is! String || value.isEmpty) {
        throw FormatException(
          'android dsh lock $field must map package names to non-empty '
          'version ranges',
        );
      }
      result[entry.key] = value;
    }
    return Map<String, String>.unmodifiable(result);
  }

  static List<dynamic> _parsePackages(Object? raw) {
    if (raw is! List) {
      throw const FormatException('android dsh lock packages must be an array');
    }
    if (raw.isEmpty) {
      throw const FormatException(
        'android dsh lock packages must not be empty',
      );
    }
    if (raw.length > maxPackages) {
      throw FormatException(
        'android dsh lock packages must contain at most $maxPackages entries',
      );
    }
    final result = <dynamic>[];
    final seenPaths = <String>{};
    for (var index = 0; index < raw.length; index++) {
      final item = raw[index];
      if (item is! Map<String, dynamic>) {
        throw FormatException(
          'android dsh lock packages[$index] must be an object',
        );
      }
      final path = _requirePackageString(item, 'path', index);
      final name = _requirePackageString(item, 'name', index);
      final version = _requirePackageString(item, 'version', index);
      final uri = _requirePackageString(item, 'uri', index);
      final integrity = _requirePackageString(item, 'integrity', index);

      if (!_isSafePackagePath(path)) {
        throw FormatException(
          'android dsh lock packages[$index].path is not a safe '
          'node_modules path',
        );
      }
      if (!_isPackageName(name)) {
        throw FormatException(
          'android dsh lock packages[$index].name is not a valid package name',
        );
      }
      if (!_semVerPattern.hasMatch(version)) {
        throw FormatException(
          'android dsh lock packages[$index].version must be a semver version',
        );
      }
      final parsedUri = Uri.tryParse(uri);
      if (parsedUri == null ||
          parsedUri.scheme != 'https' ||
          parsedUri.host.isEmpty ||
          parsedUri.userInfo.isNotEmpty) {
        throw FormatException(
          'android dsh lock packages[$index].uri must be an https URL',
        );
      }
      if (!AndroidDshPackage.isValidIntegrity(integrity)) {
        throw FormatException(
          'android dsh lock packages[$index].integrity must be a canonical '
          'sha512 SRI',
        );
      }
      if (!seenPaths.add(path)) {
        throw FormatException(
          'android dsh lock packages contains duplicate path "$path"',
        );
      }
      result.add(
        Map<String, dynamic>.unmodifiable(Map<String, dynamic>.of(item)),
      );
    }
    return List<dynamic>.unmodifiable(result);
  }

  static String _requirePackageString(
    Map<String, dynamic> item,
    String field,
    int index,
  ) {
    final value = item[field];
    if (value is! String || value.isEmpty) {
      throw FormatException(
        'android dsh lock packages[$index].$field must be a non-empty string',
      );
    }
    return value;
  }

  static Map<String, String> _readPackageDependencyMap(
    Map<String, dynamic> json,
    String field, {
    required bool required,
  }) {
    if (!json.containsKey(field)) {
      if (required) {
        throw FormatException('package.json $field is required');
      }
      return const <String, String>{};
    }
    final raw = json[field];
    if (raw is! Map) {
      throw FormatException('package.json $field must be an object');
    }
    final result = <String, String>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String || key.isEmpty || value is! String || value.isEmpty) {
        throw FormatException(
          'package.json $field must map package names to non-empty '
          'version ranges',
        );
      }
      result[key] = value;
    }
    return result;
  }

  void _validateClosure(
    Map<String, String> expected,
    Map<String, String> actual,
    String targetVersion,
    String field,
  ) {
    for (final entry in expected.entries) {
      final expectedValue = _expectedDependencyValue(
        entry.key,
        entry.value,
        targetVersion,
      );
      final actualValue = actual[entry.key];
      if (actualValue == null) {
        throw FormatException('package.json $field is missing ${entry.key}');
      }
      if (actualValue != expectedValue) {
        throw FormatException(
          'package.json $field["${entry.key}"] must be "$expectedValue" '
          '(got "$actualValue")',
        );
      }
    }
    for (final name in actual.keys) {
      if (!expected.containsKey(name)) {
        throw FormatException(
          'package.json $field contains unexpected dependency $name',
        );
      }
    }
  }

  bool _matchesClosure(
    Map<String, String> expected,
    Map<String, String> actual,
    String targetVersion,
  ) {
    if (expected.length != actual.length) return false;
    for (final entry in expected.entries) {
      final expectedValue = _expectedDependencyValue(
        entry.key,
        entry.value,
        targetVersion,
      );
      if (actual[entry.key] != expectedValue) return false;
    }
    return true;
  }

  String _expectedDependencyValue(
    String name,
    String pin,
    String targetVersion,
  ) {
    if (name.startsWith('@deepseek-ai/dsh-') &&
        pin == _baseline.runtimeVersion) {
      return targetVersion;
    }
    return pin;
  }
}

bool _isSafeRelativePath(String path) {
  if (path.isEmpty ||
      path.startsWith('/') ||
      path.contains('\\') ||
      path.contains('\u0000')) {
    return false;
  }
  for (final segment in path.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') return false;
  }
  return true;
}

bool _isSafePackagePath(String path) {
  if (!path.startsWith('node_modules/')) return false;
  if (!_isSafeRelativePath(path)) return false;
  return true;
}

bool _isPackageName(String name) {
  if (name.isEmpty ||
      name.contains('\\') ||
      name.contains('\u0000') ||
      name.contains(' ')) {
    return false;
  }
  final segments = name.split('/');
  if (name.startsWith('@')) {
    return segments.length == 2 &&
        segments[0].length > 1 &&
        segments[1].isNotEmpty &&
        segments[1] != '.' &&
        segments[1] != '..';
  }
  return segments.length == 1 && name != '.' && name != '..';
}

final RegExp _semVerPattern = RegExp(
  r'^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$',
);
final RegExp _rangeNumberPattern = RegExp(r'^\d+$');
final RegExp _prereleaseIdentifierPattern = RegExp(
  r'^[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*$',
);
const List<String> _comparatorOperators = <String>[
  '>=',
  '<=',
  '>',
  '<',
  '=',
  '^',
  '~',
];

final class _LockSemVer implements Comparable<_LockSemVer> {
  const _LockSemVer(this.major, this.minor, this.patch, [this.prerelease = '']);

  final int major;
  final int minor;
  final int patch;
  final String prerelease;

  @override
  int compareTo(_LockSemVer other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);
    if (prerelease == other.prerelease) return 0;
    if (prerelease.isEmpty) return 1;
    if (other.prerelease.isEmpty) return -1;
    final left = prerelease.split('.');
    final right = other.prerelease.split('.');
    final length = left.length < right.length ? left.length : right.length;
    for (var i = 0; i < length; i++) {
      final a = int.tryParse(left[i]);
      final b = int.tryParse(right[i]);
      final int order;
      if (a != null && b != null) {
        order = a.compareTo(b);
      } else if (a != null) {
        order = -1;
      } else if (b != null) {
        order = 1;
      } else {
        order = left[i].compareTo(right[i]);
      }
      if (order != 0) return order;
    }
    return left.length.compareTo(right.length);
  }
}

_LockSemVer? _parseLockSemVer(String value) {
  final match = _semVerPattern.firstMatch(value);
  if (match == null) return null;
  final major = int.tryParse(match.group(1)!);
  final minor = int.tryParse(match.group(2)!);
  final patch = int.tryParse(match.group(3)!);
  if (major == null || minor == null || patch == null) return null;
  return _LockSemVer(major, minor, patch, match.group(4) ?? '');
}

final class _LockPartialVersion {
  const _LockPartialVersion(
    this.major,
    this.minor,
    this.patch,
    this.prerelease,
  );

  final int? major;
  final int? minor;
  final int? patch;
  final String prerelease;

  bool get isAny => major == null;

  bool get isComplete => major != null && minor != null && patch != null;

  _LockSemVer get lower =>
      _LockSemVer(major ?? 0, minor ?? 0, patch ?? 0, prerelease);

  _LockSemVer get nextUpper {
    final majorValue = major!;
    if (minor == null) return _LockSemVer(majorValue + 1, 0, 0);
    if (patch == null) return _LockSemVer(majorValue, minor! + 1, 0);
    return _LockSemVer(majorValue, minor!, patch! + 1);
  }

  _LockSemVer get caretUpper {
    final majorValue = major!;
    if (majorValue > 0) return _LockSemVer(majorValue + 1, 0, 0);
    final minorValue = minor;
    if (minorValue == null) return const _LockSemVer(1, 0, 0);
    if (minorValue > 0) return _LockSemVer(0, minorValue + 1, 0);
    final patchValue = patch;
    if (patchValue == null) return const _LockSemVer(0, 1, 0);
    return _LockSemVer(0, 0, patchValue + 1);
  }

  _LockSemVer get tildeUpper {
    final majorValue = major!;
    if (minor == null) return _LockSemVer(majorValue + 1, 0, 0);
    return _LockSemVer(majorValue, minor! + 1, 0);
  }
}

_LockPartialVersion? _parseLockPartialVersion(String value) {
  var text = value;
  final buildIndex = text.indexOf('+');
  if (buildIndex >= 0) text = text.substring(0, buildIndex);
  var prerelease = '';
  final dashIndex = text.indexOf('-');
  if (dashIndex >= 0) {
    prerelease = text.substring(dashIndex + 1);
    text = text.substring(0, dashIndex);
    if (!_prereleaseIdentifierPattern.hasMatch(prerelease)) return null;
  }
  final parts = text.split('.');
  if (parts.isEmpty || parts.length > 3) return null;
  final numbers = <int?>[];
  var seenWildcard = false;
  for (final part in parts) {
    if (part == 'x' || part == 'X' || part == '*') {
      seenWildcard = true;
      numbers.add(null);
      continue;
    }
    if (seenWildcard || !_rangeNumberPattern.hasMatch(part)) return null;
    final parsed = int.tryParse(part);
    if (parsed == null) return null;
    numbers.add(parsed);
  }
  final major = numbers[0];
  final minor = numbers.length > 1 ? numbers[1] : null;
  final patch = numbers.length > 2 ? numbers[2] : null;
  if (prerelease.isNotEmpty &&
      (major == null || minor == null || patch == null)) {
    return null;
  }
  return _LockPartialVersion(major, minor, patch, prerelease);
}

/// 判断具体版本是否满足 npm 风格范围（`||`、空白 AND、`^`、`~`、比较符）。
///
/// 与 `android_dsh_catalog.dart` 内部的范围判断保持一致；非法范围返回 `false`。
bool _satisfiesRange(String version, String range) {
  final target = _parseLockSemVer(version);
  if (target == null) return false;
  for (final alternative in range.split('||')) {
    if (_satisfiesAlternative(target, alternative.trim())) return true;
  }
  return false;
}

bool _satisfiesAlternative(_LockSemVer target, String alternative) {
  if (alternative.isEmpty) return false;
  final rawTokens = alternative.split(RegExp(r'\s+'));
  final tokens = <String>[];
  for (var i = 0; i < rawTokens.length; i++) {
    final token = rawTokens[i];
    if (token.isEmpty) continue;
    if (_comparatorOperators.contains(token)) {
      if (i + 1 >= rawTokens.length) return false;
      i++;
      tokens.add('$token${rawTokens[i]}');
    } else {
      tokens.add(token);
    }
  }
  if (tokens.isEmpty) return false;
  for (final token in tokens) {
    if (!_satisfiesComparator(target, token)) return false;
  }
  return true;
}

bool _satisfiesComparator(_LockSemVer target, String token) {
  if (token == '*' || token == 'x' || token == 'X') return true;
  var operator = '';
  for (final candidate in _comparatorOperators) {
    if (token.startsWith(candidate)) {
      operator = candidate;
      break;
    }
  }
  final partial = _parseLockPartialVersion(token.substring(operator.length));
  if (partial == null) return false;
  if (partial.isAny) {
    return operator.isEmpty ||
        operator == '=' ||
        operator == '^' ||
        operator == '~';
  }
  final lower = partial.lower;
  switch (operator) {
    case '':
    case '=':
      if (partial.isComplete) return target.compareTo(lower) == 0;
      return target.compareTo(lower) >= 0 &&
          target.compareTo(partial.nextUpper) < 0;
    case '>=':
      return target.compareTo(lower) >= 0;
    case '<':
      return target.compareTo(lower) < 0;
    case '>':
      if (partial.isComplete) return target.compareTo(lower) > 0;
      return target.compareTo(partial.nextUpper) >= 0;
    case '<=':
      if (partial.isComplete) return target.compareTo(lower) <= 0;
      return target.compareTo(partial.nextUpper) < 0;
    case '^':
      return target.compareTo(lower) >= 0 &&
          target.compareTo(partial.caretUpper) < 0;
    case '~':
      return target.compareTo(lower) >= 0 &&
          target.compareTo(partial.tildeUpper) < 0;
  }
  return false;
}
