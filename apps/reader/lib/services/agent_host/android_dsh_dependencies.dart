import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'agent_host_errors.dart';
import 'android_npm_archive.dart';

/// 单次安装允许的最大依赖包数量（含 nested 依赖）。
const int androidDshDependenciesMaxPackages = 1024;

/// 允许配置的最大并发安装数。
const int androidDshDependenciesMaxConcurrency = 8;

/// 默认并发安装数（位于 5–8 的合理区间）。
const int androidDshDependenciesDefaultConcurrency = 6;

/// 默认网络失败重试次数（不含首次尝试）。
const int androidDshDependenciesDefaultRetries = 2;

/// 单包安装的默认超时时间。
const Duration androidDshDependenciesDefaultTimeout = Duration(minutes: 5);

/// 默认重试等待基数（第 n 次重试等待 `retryDelay * n`）。
const Duration androidDshDependenciesDefaultRetryDelay =
    Duration(milliseconds: 250);

const String _officialNpmHost = 'registry.npmjs.org';
const String _mainPackagePath = 'node_modules/@deepseek-ai/dsh';
const String _nodeModulesSegment = 'node_modules';
const int _maxPathLength = 1024;
const int _maxSegmentLength = 255;
const int _maxPackageNameLength = 214;
const int _maxVersionLength = 256;
const int _maxUriLength = 2048;
const int _maxRetriesLimit = 5;

final RegExp _controlCharPattern = RegExp(r'[\x00-\x1F\x7F]');
final RegExp _unscopedNamePattern = RegExp(r'^[a-z0-9][a-z0-9._-]*$');
final RegExp _scopedNamePattern = RegExp(
  r'^@([a-z0-9][a-z0-9._-]*)/([a-z0-9][a-z0-9._-]*)$',
);
final RegExp _semverPattern = RegExp(
  r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)'
  r'(?:-((?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*)'
  r'(?:\.(?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*))*))?'
  r'(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$',
);
final RegExp _sha512SriPattern = RegExp(r'^sha512-([A-Za-z0-9+/]{86}==)$');
final RegExp _windowsDrivePattern = RegExp(r'^[A-Za-z]:');
final RegExp _illegalSegmentCharPattern = RegExp(r'[<>:"|?*]');
final RegExp _driveOnlyPattern = RegExp(r'^[A-Za-z]:$');
final RegExp _driveRootPattern = RegExp(r'^[A-Za-z]:[\\/]$');

final Set<String> _windowsReservedNames = <String>{
  'CON',
  'PRN',
  'AUX',
  'NUL',
  for (var i = 1; i <= 9; i++) 'COM$i',
  for (var i = 1; i <= 9; i++) 'LPT$i',
};

/// 底层单包下载/校验/解包函数签名，与 [AndroidNpmArchive.install] 一致。
///
/// 测试可注入该函数在真实磁盘上模拟下载与解包，无需联网。
typedef AndroidDshPackageInstaller = Future<void> Function({
  required String packageName,
  required String version,
  required Uri uri,
  required String integrity,
  required Directory destination,
  void Function(int received, int? total)? onProgress,
});

/// 安卓内嵌 DSH 的纯 Dart 依赖提取安装器。
///
/// 读取锁文件数组（npm v3 布局），把每个依赖包通过 [AndroidNpmArchive]
/// 按官方 registry 链接与 SHA-512 SRI 校验下载并解包到 [install] 的 `root`：
/// - `packages` 元素形如
///   `{"path":"node_modules/foo[/node_modules/bar...]","name":"foo",
///   "version":"1.2.3","uri":"https://registry.npmjs.org/foo/-/foo-1.2.3.tgz",
///   "integrity":"sha512-..."}`；
/// - `path` 必须是 npm v3 标准路径，支持 scope（`@scope/name`）与 nested，
///   且 `name` 必须等于 `path` 末包名；
/// - 拒绝非官方源、非法目录、控制符、重复路径、链接与既有目标，不覆盖任何
///   文件；禁止写入主包 `node_modules/@deepseek-ai/dsh` 本身，但允许在该
///   目录下安装 nested 依赖；
/// - 支持父包已安装（磁盘上已有真实目录）或父包在本次列表中（先按父包深度
///   从浅到深安装）；嵌套包的父包既不在列表也不在磁盘时拒绝；
/// - 最多 [maxPackages] 个包（默认 1024）；按 [maxConcurrency]（默认 6，
///   最多 8）并发安装同一深度；网络抖动按 [maxRetries] 有限重试；
/// - 单包安装受 [packageTimeout] 限制；失败或超时会等待所有已启动的写操作
///   结束、不再启动新任务后再抛出首个错误；
/// - 不执行任何安装脚本、不写入锁文件或用户数据，包内原始文件（含许可证）
///   原样保留；
/// - [onProgress] 以 `(已完成数, 总数)` 报告进度（开始报告 `(0, total)`）。
final class AndroidDshDependencies {
  AndroidDshDependencies({
    AndroidNpmArchive? archive,
    AndroidDshPackageInstaller? packageInstaller,
    this.maxConcurrency = androidDshDependenciesDefaultConcurrency,
    this.maxRetries = androidDshDependenciesDefaultRetries,
    this.retryDelay = androidDshDependenciesDefaultRetryDelay,
    this.packageTimeout = androidDshDependenciesDefaultTimeout,
    int maxPackages = androidDshDependenciesMaxPackages,
  })  : _installPackage =
            packageInstaller ?? (archive ?? AndroidNpmArchive()).install,
        _maxPackages = maxPackages {
    if (maxConcurrency < 1 ||
        maxConcurrency > androidDshDependenciesMaxConcurrency) {
      throw ArgumentError.value(
        maxConcurrency,
        'maxConcurrency',
        'must be between 1 and $androidDshDependenciesMaxConcurrency',
      );
    }
    if (maxRetries < 0 || maxRetries > _maxRetriesLimit) {
      throw ArgumentError.value(
        maxRetries,
        'maxRetries',
        'must be between 0 and $_maxRetriesLimit',
      );
    }
    if (retryDelay < Duration.zero) {
      throw ArgumentError.value(retryDelay, 'retryDelay', 'must not be negative');
    }
    if (packageTimeout <= Duration.zero) {
      throw ArgumentError.value(
        packageTimeout,
        'packageTimeout',
        'must be positive',
      );
    }
    if (maxPackages <= 0 || maxPackages > androidDshDependenciesMaxPackages) {
      throw ArgumentError.value(
        maxPackages,
        'maxPackages',
        'must be between 1 and $androidDshDependenciesMaxPackages',
      );
    }
  }

  final AndroidDshPackageInstaller _installPackage;
  final int _maxPackages;

  /// 同一父包深度内允许的最大并发安装数（1–8）。
  final int maxConcurrency;

  /// 网络抖动时的最大重试次数（不含首次尝试）。
  final int maxRetries;

  /// 重试等待基数；第 n 次重试前等待 `retryDelay * n`。
  final Duration retryDelay;

  /// 单个包安装（含下载、校验、解包）的超时上限。
  final Duration packageTimeout;

  /// 从 [root] 按 [packages] 安装依赖。
  ///
  /// [root] 必须是调用方创建的真实目录（不能是链接），其中可以已有主包
  /// `node_modules/@deepseek-ai/dsh` 或其它已安装父包；不会修改主包本体。
  /// 校验失败抛 `AgentHostException(invalidArgument, ...)`；超时抛
  /// `AgentRuntimeException(runtimeDownloadFailed, ...)`；底层下载/校验/
  /// 安装错误原样向上抛出（重试耗尽后）。
  Future<void> install({
    required Directory root,
    required List<dynamic> packages,
    void Function(int completed, int total)? onProgress,
  }) async {
    final rootPath = _normalizeRootPath(root);
    final rootType = await _entityType(rootPath);
    if (rootType == FileSystemEntityType.link) {
      throw _invalid('dependency root must not be a symbolic link');
    }
    if (rootType != FileSystemEntityType.directory) {
      throw _invalid('dependency root must be an existing directory');
    }
    if (packages.length > _maxPackages) {
      throw _invalid(
        'too many dependency packages: ${packages.length} exceeds limit '
        '$_maxPackages',
      );
    }

    final parsed = <_DependencyPackage>[];
    final seenPaths = <String>{};
    for (var i = 0; i < packages.length; i++) {
      final pkg = _parsePackage(packages[i], i);
      if (!seenPaths.add(pkg.path.toLowerCase())) {
        throw _invalid('duplicate dependency path: ${pkg.path}');
      }
      parsed.add(pkg);
    }
    await _validateExistingPaths(rootPath, parsed, seenPaths);
    if (parsed.isEmpty) return;

    final total = parsed.length;
    final byDepth = <int, List<_DependencyPackage>>{};
    for (final pkg in parsed) {
      byDepth.putIfAbsent(pkg.depth, () => <_DependencyPackage>[]).add(pkg);
    }
    final depths = byDepth.keys.toList()..sort();

    var completed = 0;
    var failed = false;
    Object? failure;
    StackTrace? failureStack;

    onProgress?.call(0, total);

    for (final depth in depths) {
      if (failed) break;
      final group = byDepth[depth]!;
      final workerCount =
          group.length < maxConcurrency ? group.length : maxConcurrency;
      var nextIndex = 0;

      Future<void> worker() async {
        while (true) {
          if (failed || nextIndex >= group.length) return;
          final pkg = group[nextIndex++];
          try {
            await _installOne(rootPath, pkg);
          } catch (error, stackTrace) {
            if (!failed) {
              failed = true;
              failure = error;
              failureStack = stackTrace;
            }
            return;
          }
          completed++;
          onProgress?.call(completed, total);
        }
      }

      // 等待本深度所有已启动的写入结束；失败后不再启动后续深度。
      await Future.wait(<Future<void>>[
        for (var i = 0; i < workerCount; i++) worker(),
      ]);
    }

    if (failed) {
      Error.throwWithStackTrace(failure!, failureStack!);
    }
  }

  Future<void> _installOne(String rootPath, _DependencyPackage pkg) async {
    final destinationPath = _joinLocal(rootPath, pkg.path);
    final destination = Directory(destinationPath);
    var attempt = 0;
    while (true) {
      try {
        await _ensureParentDirectories(rootPath, pkg.pathSegments);
        final existingType = await _entityType(destinationPath);
        if (existingType != FileSystemEntityType.notFound) {
          throw AgentRuntimeException(
            AgentHostErrorCode.runtimeInstallFailed,
            'dependency destination already exists: ${pkg.path}',
          );
        }
        await _runAttempt(pkg, destination);
        return;
      } catch (error) {
        final canRetry = attempt < maxRetries &&
            _isRetryable(error) &&
            await _entityType(destinationPath) ==
                FileSystemEntityType.notFound;
        if (!canRetry) rethrow;
        attempt++;
        if (retryDelay > Duration.zero) {
          await Future<void>.delayed(retryDelay * attempt);
        }
      }
    }
  }

  Future<void> _ensureParentDirectories(
    String rootPath,
    List<String> segments,
  ) async {
    final rootType = await _entityType(rootPath);
    if (rootType == FileSystemEntityType.link) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'dependency root must not be a symbolic link',
      );
    }
    if (rootType != FileSystemEntityType.directory) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'dependency root must be an existing directory',
      );
    }
    var current = rootPath;
    for (var i = 0; i < segments.length - 1; i++) {
      current = _joinLocal(current, segments[i]);
      final type = await _entityType(current);
      if (type == FileSystemEntityType.directory) continue;
      if (type == FileSystemEntityType.link) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'dependency path contains a symbolic link',
        );
      }
      if (type != FileSystemEntityType.notFound) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'dependency path conflicts with a non-directory entry',
        );
      }
      try {
        await Directory(current).create();
      } catch (error) {
        final retryType = await _entityType(current);
        if (retryType == FileSystemEntityType.directory) continue;
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to create dependency directory',
          cause: error,
        );
      }
    }
  }

  Future<void> _runAttempt(
    _DependencyPackage pkg,
    Directory destination,
  ) async {
    final installer = _installPackage;
    final completer = Completer<void>();
    var timedOut = false;
    final future = Future<void>.sync(
      () => installer(
        packageName: pkg.name,
        version: pkg.version,
        uri: pkg.uri,
        integrity: pkg.integrity,
        destination: destination,
      ),
    );
    future.then(
      (_) {
        if (!completer.isCompleted) completer.complete();
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    final timer = Timer(packageTimeout, () {
      if (completer.isCompleted) return;
      timedOut = true;
      completer.completeError(
        AgentRuntimeException(
          AgentHostErrorCode.runtimeDownloadFailed,
          'dependency ${pkg.name}@${pkg.version} timed out after '
          '${packageTimeout.inMilliseconds} ms',
          cause: TimeoutException(
            'dependency installation timed out',
            packageTimeout,
          ),
        ),
      );
    });
    try {
      await completer.future;
    } finally {
      timer.cancel();
      if (timedOut) {
        // 超时后底层写入可能仍在进行，等待其真正结束再返回/重试。
        try {
          await future;
        } catch (_) {
          // 超时后的底层结果不再改变主结论。
        }
      }
    }
  }
}

final class _DependencyPackage {
  _DependencyPackage({
    required this.path,
    required this.pathSegments,
    required this.packagePaths,
    required this.name,
    required this.version,
    required this.uri,
    required this.integrity,
  });

  final String path;
  final List<String> pathSegments;

  /// 从外到内的包路径前缀（如 `node_modules/a`、
  /// `node_modules/a/node_modules/b`）。
  final List<String> packagePaths;
  final String name;
  final String version;
  final Uri uri;
  final String integrity;

  int get depth => packagePaths.length;

  String? get parentPackagePath =>
      packagePaths.length > 1 ? packagePaths[packagePaths.length - 2] : null;
}

AgentHostException _invalid(String message) =>
    AgentHostException(AgentHostErrorCode.invalidArgument, message);

_DependencyPackage _parsePackage(Object? raw, int index) {
  if (raw is! Map) {
    throw _invalid('dependency entry #$index must be an object');
  }
  final path = _requireStringField(raw, 'path', index);
  final name = _requireStringField(raw, 'name', index);
  final version = _requireStringField(raw, 'version', index);
  final uriText = _requireStringField(raw, 'uri', index);
  final integrity = _requireStringField(raw, 'integrity', index);

  final parsedPath = _parsePath(path);
  _validatePackageName(name);
  if (parsedPath.lastPackageName != name) {
    throw _invalid(
      'dependency entry #$index name "$name" does not match path package '
      'name "${parsedPath.lastPackageName}"',
    );
  }
  if (path == _mainPackagePath) {
    throw _invalid(
      'dependency path must not target the main package $_mainPackagePath',
    );
  }
  _validateVersion(version);
  final uri = _validateOfficialUri(
    name: name,
    version: version,
    uriText: uriText,
  );
  _validateIntegrity(integrity);

  return _DependencyPackage(
    path: path,
    pathSegments: parsedPath.segments,
    packagePaths: parsedPath.packagePaths,
    name: name,
    version: version,
    uri: uri,
    integrity: integrity,
  );
}

String _requireStringField(Map<dynamic, dynamic> raw, String key, int index) {
  final value = raw[key];
  if (value is! String || value.isEmpty) {
    throw _invalid(
      'dependency entry #$index field "$key" must be a non-empty string',
    );
  }
  return value;
}

({
  List<String> segments,
  List<String> packagePaths,
  String lastPackageName,
}) _parsePath(String path) {
  if (path.length > _maxPathLength) {
    throw _invalid('dependency path is too long');
  }
  if (_controlCharPattern.hasMatch(path)) {
    throw _invalid('dependency path contains control characters');
  }
  if (path.contains('\\')) {
    throw _invalid('dependency path contains a backslash');
  }
  if (path.startsWith('/') || _windowsDrivePattern.hasMatch(path)) {
    throw _invalid('dependency path must be relative');
  }
  if (path.endsWith('/')) {
    throw _invalid('dependency path must not end with "/"');
  }
  final segments = path.split('/');
  for (final segment in segments) {
    _validatePathSegment(segment);
  }
  if (segments.length < 2 || segments[0] != _nodeModulesSegment) {
    throw _invalid('dependency path must start with node_modules/');
  }

  final packagePaths = <String>[];
  var cursor = 1;
  String? lastPackageName;
  while (true) {
    if (cursor >= segments.length) {
      throw _invalid('dependency path ends with an incomplete package name');
    }
    final String packageName;
    if (segments[cursor].startsWith('@')) {
      if (cursor + 1 >= segments.length) {
        throw _invalid('dependency path has an incomplete scoped package name');
      }
      packageName = '${segments[cursor]}/${segments[cursor + 1]}';
      cursor += 2;
    } else {
      packageName = segments[cursor];
      cursor += 1;
    }
    _validatePackageName(
      packageName,
      context: 'npm package name in dependency path',
    );
    packagePaths.add(segments.sublist(0, cursor).join('/'));
    lastPackageName = packageName;
    if (cursor == segments.length) break;
    if (segments[cursor] != _nodeModulesSegment) {
      throw _invalid(
        'dependency path must alternate package names with node_modules',
      );
    }
    cursor += 1;
    if (cursor == segments.length) {
      throw _invalid('dependency path ends with a trailing node_modules');
    }
  }

  return (
    segments: segments,
    packagePaths: packagePaths,
    lastPackageName: lastPackageName,
  );
}

void _validatePathSegment(String segment) {
  if (segment.isEmpty) {
    throw _invalid('dependency path contains an empty segment');
  }
  if (segment.length > _maxSegmentLength) {
    throw _invalid('dependency path segment is too long');
  }
  if (segment == '.' || segment == '..') {
    throw _invalid('dependency path contains a traversal segment');
  }
  if (segment.endsWith('.') || segment.endsWith(' ')) {
    throw _invalid('dependency path segment has a trailing dot or space');
  }
  if (segment.startsWith(' ')) {
    throw _invalid('dependency path segment has leading whitespace');
  }
  if (_illegalSegmentCharPattern.hasMatch(segment)) {
    throw _invalid(
      'dependency path segment contains characters not allowed on all platforms',
    );
  }
  final stem = segment.split('.').first.toUpperCase();
  if (_windowsReservedNames.contains(stem)) {
    throw _invalid('dependency path uses a reserved device name');
  }
}

String _validatePackageName(
  String value, {
  String context = 'npm package name',
}) {
  if (value.isEmpty ||
      value.length > _maxPackageNameLength ||
      _controlCharPattern.hasMatch(value) ||
      value.contains('\\') ||
      value.contains('..') ||
      value.trim() != value) {
    throw _invalid('invalid $context');
  }
  final scoped = _scopedNamePattern.firstMatch(value);
  if (scoped != null) {
    final scope = scoped.group(1)!;
    final name = scoped.group(2)!;
    if (scope.endsWith('.') || name.endsWith('.')) {
      throw _invalid('invalid $context');
    }
    return name;
  }
  if (_unscopedNamePattern.hasMatch(value) && !value.endsWith('.')) {
    return value;
  }
  throw _invalid('invalid $context');
}

void _validateVersion(String version) {
  if (version.isEmpty ||
      version.length > _maxVersionLength ||
      _controlCharPattern.hasMatch(version) ||
      !_semverPattern.hasMatch(version)) {
    throw _invalid('invalid npm package version');
  }
}

Uri _validateOfficialUri({
  required String name,
  required String version,
  required String uriText,
}) {
  if (uriText.length > _maxUriLength ||
      _controlCharPattern.hasMatch(uriText) ||
      uriText.trim() != uriText) {
    throw _invalid('dependency uri is invalid');
  }
  final unscoped = name.startsWith('@')
      ? name.substring(name.indexOf('/') + 1)
      : name;
  final canonical =
      'https://$_officialNpmHost/$name/-/$unscoped-$version.tgz';
  final uri = Uri.tryParse(uriText);
  if (uri == null ||
      uriText != canonical ||
      uri.scheme != 'https' ||
      uri.host != _officialNpmHost ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.path != '/$name/-/$unscoped-$version.tgz') {
    throw _invalid('dependency uri must be the official npm tarball URL $canonical');
  }
  return uri;
}

void _validateIntegrity(String integrity) {
  final match = _sha512SriPattern.firstMatch(integrity);
  if (match == null) {
    throw _invalid('dependency integrity must be canonical sha512 SRI');
  }
  final digestText = match.group(1)!;
  final List<int> bytes;
  try {
    bytes = base64.decode(digestText);
  } on FormatException {
    throw _invalid('dependency integrity must be canonical sha512 SRI');
  }
  if (bytes.length != 64 || base64.encode(bytes) != digestText) {
    throw _invalid('dependency integrity must be canonical sha512 SRI');
  }
}

Future<void> _validateExistingPaths(
  String rootPath,
  List<_DependencyPackage> parsed,
  Set<String> allPaths,
) async {
  for (final pkg in parsed) {
    // 已有祖先必须是真实目录（拒绝链接、文件等非常规条目）。
    var current = rootPath;
    for (var i = 0; i < pkg.pathSegments.length - 1; i++) {
      current = _joinLocal(current, pkg.pathSegments[i]);
      final type = await _entityType(current);
      if (type == FileSystemEntityType.notFound) break;
      if (type == FileSystemEntityType.link) {
        throw _invalid('dependency path contains a symbolic link: ${pkg.path}');
      }
      if (type != FileSystemEntityType.directory) {
        throw _invalid(
          'dependency path conflicts with a non-directory entry: ${pkg.path}',
        );
      }
    }
    // 目标本身不得已存在（不覆盖任何文件/目录）。
    final destinationPath = _joinLocal(rootPath, pkg.path);
    if (await _entityType(destinationPath) != FileSystemEntityType.notFound) {
      throw _invalid('dependency destination already exists: ${pkg.path}');
    }
    // 嵌套包的父包必须在本次列表中，或已作为真实目录安装在磁盘上。
    final parentPath = pkg.parentPackagePath;
    if (parentPath != null && !allPaths.contains(parentPath.toLowerCase())) {
      final parentType = await _entityType(_joinLocal(rootPath, parentPath));
      if (parentType == FileSystemEntityType.link) {
        throw _invalid(
          'dependency parent package is a symbolic link: $parentPath',
        );
      }
      if (parentType != FileSystemEntityType.directory) {
        throw _invalid(
          'dependency parent package is not installed: $parentPath',
        );
      }
    }
  }
}

bool _isRetryable(Object error) {
  if (error is TimeoutException) return true;
  if (error is IOException) return true;
  if (error is AgentHostException) {
    return error.code == AgentHostErrorCode.runtimeDownloadFailed;
  }
  return false;
}

String _normalizeRootPath(Directory root) {
  final raw = root.path;
  if (raw.isEmpty ||
      _controlCharPattern.hasMatch(raw) ||
      raw.trim() != raw) {
    throw _invalid('invalid dependency root path');
  }
  var path = root.absolute.path;
  while (path.length > 1 &&
      (path.endsWith('/') || path.endsWith('\\'))) {
    final candidate = path.substring(0, path.length - 1);
    if (_driveOnlyPattern.hasMatch(candidate)) break;
    path = candidate;
  }
  if (path == '/' ||
      path == '\\' ||
      _driveRootPattern.hasMatch(path) ||
      _driveOnlyPattern.hasMatch(path)) {
    throw _invalid('dependency root must not be a filesystem root');
  }
  return path;
}

Future<FileSystemEntityType> _entityType(String path) async {
  try {
    return await FileSystemEntity.type(path, followLinks: false);
  } catch (_) {
    return FileSystemEntityType.notFound;
  }
}

String _joinLocal(String directory, String relativePath) {
  final separator = Platform.pathSeparator;
  var base = directory;
  while (base.length > 1 &&
      (base.endsWith(separator) ||
          base.endsWith('/') ||
          base.endsWith('\\'))) {
    final candidate = base.substring(0, base.length - 1);
    if (_driveOnlyPattern.hasMatch(candidate)) break;
    base = candidate;
  }
  final relative = relativePath.replaceAll('/', separator);
  if (base.isEmpty) return relative;
  if (base == separator) return '$base$relative';
  return '$base$separator$relative';
}
