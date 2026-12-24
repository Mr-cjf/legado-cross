import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'agent_host_errors.dart';

const int _defaultMaxDownloadBytes = 128 * 1024 * 1024;
const int _defaultMaxUnpackedBytes = 256 * 1024 * 1024;
const int _defaultMaxFileCount = 20000;
const int _defaultMaxSingleFileBytes = 64 * 1024 * 1024;

const int _progressByteThreshold = 64 * 1024;
const Duration _progressInterval = Duration(milliseconds: 200);

const int _tarBlockSize = 512;
const int _fileChunkSize = 64 * 1024;
const int _maxPaxHeaderBytes = 1024 * 1024;
const int _maxLongNameBytes = 4096;
const int _maxPathLength = 1024;
const int _maxSegmentLength = 255;
const int _maxPackageJsonBytes = 4 * 1024 * 1024;

const String _officialNpmHost = 'registry.npmjs.org';
const String _packagePrefix = 'package/';
const String _packageRoot = 'package';

/// 只有官方 dsh 主包在总超时内做一次有限下载重试；其他包（子包）不重试。
const String _retryableMainPackageName = '@deepseek-ai/dsh';

/// `mode` 字段中的 setuid/setgid 位（八进制 06000）。
const int _setuidSetgidMask = 0xC00;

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
final RegExp _sha512SriTokenPattern = RegExp(r'^sha512-([A-Za-z0-9+/]{86}==)$');
final RegExp _windowsDrivePattern = RegExp(r'^[A-Za-z]:');
final RegExp _illegalSegmentCharPattern = RegExp(r'[<>:"|?*]');
final RegExp _driveRootPattern = RegExp(r'^[A-Za-z]:[\\/]$');
final RegExp _driveOnlyPattern = RegExp(r'^[A-Za-z]:$');

final Set<String> _windowsReservedNames = <String>{
  'CON',
  'PRN',
  'AUX',
  'NUL',
  for (var i = 1; i <= 9; i++) 'COM$i',
  for (var i = 1; i <= 9; i++) 'LPT$i',
};

const List<String> _nativeArtifactSuffixes = <String>[
  '.node',
  '.dll',
  '.exe',
  '.dylib',
  '.a',
  '.lib',
  '.o',
  '.obj',
  '.pdb',
  '.sym',
];

final Random _suffixRandom = Random.secure();
int _suffixCounter = 0;

String _randomSuffix() {
  final time = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final noise = _suffixRandom.nextInt(1 << 30).toRadixString(36);
  final counter = (_suffixCounter++).toRadixString(36);
  return '$time$noise$counter';
}

/// 安卓内嵌 Node 运行时加载官方 npm 纯脚本包用的安全下载/校验/解包器。
///
/// 仅接受 `https://registry.npmjs.org/<name>/-/<unscopedName>-<version>.tgz`
/// 的精确官方链接（scoped 包如 `@deepseek-ai/dsh` 的路径为
/// `/@deepseek-ai/dsh/-/dsh-<version>.tgz`），拒绝其他协议、主机、端口、
/// 编码变体、查询/片段与重定向。下载结果必须匹配调用方给出的 npm
/// `sha512-...` SRI 完整性值才会进入解包阶段。
///
/// 解包只接受 npm 发布的 POSIX ustar（含 PAX/GNU 长文件名扩展）tar.gz：
/// - 只允许 `package/` 前缀下的普通文件与目录，落盘时去掉该前缀；
/// - 拒绝路径穿越、绝对路径、反斜杠、盘符、控制符、非法/非正规段、
///   Windows 保留名、重复或大小写冲突条目、符号链接、硬链接、设备/FIFO
///   与未知条目类型；
/// - 拒绝 `.so`（含 `.so.<版本>`）、`.node`、`.dll`、`.exe` 等原生制品与符号；
/// - 流式限制下载字节数、解压总字节数、条目总数、单文件大小与总耗时；
/// - 不执行任何安装脚本；解包后校验 `package.json` 的 `name`/`version`。
///
/// 解包在 [Isolate.run] 中执行，网络与解压都不阻塞 UI 线程。`destination`
/// 必须不存在，其父目录由调用方提供（可信临时目录，与目标同卷）；本类只在
/// 父目录内创建本次专用的临时文件与暂存目录，成功后重命名为 `destination`，
/// 失败时只清理本次创建的内容。
final class AndroidNpmArchive {
  AndroidNpmArchive({
    HttpClient Function()? httpClientFactory,
    this.connectTimeout = const Duration(seconds: 30),
    this.totalTimeout = const Duration(minutes: 5),
    int maxDownloadBytes = _defaultMaxDownloadBytes,
    int maxUnpackedBytes = _defaultMaxUnpackedBytes,
    int maxFileCount = _defaultMaxFileCount,
    int maxSingleFileBytes = _defaultMaxSingleFileBytes,
  })  : _httpClientFactory = httpClientFactory ?? HttpClient.new,
        _maxDownloadBytes = maxDownloadBytes,
        _maxUnpackedBytes = maxUnpackedBytes,
        _maxFileCount = maxFileCount,
        _maxSingleFileBytes = maxSingleFileBytes {
    if (maxDownloadBytes <= 0) {
      throw ArgumentError.value(maxDownloadBytes, 'maxDownloadBytes', 'must be positive');
    }
    if (maxUnpackedBytes <= 0) {
      throw ArgumentError.value(maxUnpackedBytes, 'maxUnpackedBytes', 'must be positive');
    }
    if (maxFileCount <= 0) {
      throw ArgumentError.value(maxFileCount, 'maxFileCount', 'must be positive');
    }
    if (maxSingleFileBytes <= 0) {
      throw ArgumentError.value(maxSingleFileBytes, 'maxSingleFileBytes', 'must be positive');
    }
  }

  final HttpClient Function() _httpClientFactory;

  /// 建立连接与等待响应头的上限。
  final Duration connectTimeout;

  /// 整个安装（下载 + 校验 + 解包）的总时限。
  final Duration totalTimeout;

  final int _maxDownloadBytes;
  final int _maxUnpackedBytes;
  final int _maxFileCount;
  final int _maxSingleFileBytes;

  /// 下载、校验并解包官方 npm 包到 [destination]。
  ///
  /// [destination] 必须不存在；其父目录必须已存在且由调用方作为可信临时
  /// 目录提供。成功后 [destination] 即去掉 `package/` 前缀的完整包目录。
  /// 仅 `@deepseek-ai/dsh` 主包在总超时内对暂时性网络读取中断/截断与
  /// HTTP 429/503 做至多一次重试（新临时文件从头下载，不续拼）；SRI 不匹配、
  /// 地址错误、其他 HTTP 状态、超时与本地磁盘错误不重试。
  /// 参数/链接/完整性值非法抛 [AgentHostException]（`invalidArgument`）；
  /// 下载失败或超时抛 `AgentRuntimeException(runtimeDownloadFailed, ...)`；
  /// SRI 不匹配、归档损坏或安全校验失败抛
  /// `AgentRuntimeException(runtimeVerificationFailed, ...)`；本地解包/落位
  /// 失败抛 `AgentRuntimeException(runtimeInstallFailed, ...)`。
  Future<void> install({
    required String packageName,
    required String version,
    required Uri uri,
    required String integrity,
    required Directory destination,
    void Function(int received, int? total)? onProgress,
  }) async {
    final unscopedName = _validatePackageName(packageName);
    _validateVersion(version);
    _validateOfficialUri(
      packageName: packageName,
      unscopedName: unscopedName,
      version: version,
      uri: uri,
    );
    final expectedDigests = _parseSha512Integrity(integrity);

    final destinationPath = _normalizeDestinationPath(destination.path);
    final parentPath = Directory(destinationPath).parent.path;
    final deadline = DateTime.now().add(totalTimeout);

    if (await _entityType(destinationPath) != FileSystemEntityType.notFound) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'destination already exists: $destinationPath',
      );
    }
    if (await _entityType(parentPath) != FileSystemEntityType.directory) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'destination parent must be an existing directory',
      );
    }

    // 在可信父目录内为本次安装分配独占的暂存目录与临时下载文件。
    String stagingPath = '';
    String tgzPath = '';
    var allocated = false;
    for (var attempt = 0; attempt < 8; attempt++) {
      final suffix = _randomSuffix();
      stagingPath = _joinLocal(parentPath, '.android_npm_archive_$suffix');
      tgzPath = '$stagingPath.tgz';
      if (await _entityType(stagingPath) == FileSystemEntityType.notFound &&
          await _entityType(tgzPath) == FileSystemEntityType.notFound) {
        allocated = true;
        break;
      }
    }
    if (!allocated) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'failed to allocate a unique npm archive staging path',
      );
    }

    var stagingCreated = false;
    var committed = false;
    try {
      try {
        await Directory(stagingPath).create();
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to create npm archive staging directory',
          cause: error,
        );
      }
      stagingCreated = true;

      // 1) 下载 + 流式 sha512 校验（超过限制或 SRI 不匹配立即拒绝）。
      await _downloadTarball(
        packageName: packageName,
        uri: uri,
        partPath: tgzPath,
        expectedDigests: expectedDigests,
        deadline: deadline,
        onProgress: onProgress,
      );

      // 2) 在独立 isolate 中流式解压、校验 tar 安全与 package.json。
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException('npm package installation timed out', totalTimeout);
      }
      final args = <String, Object?>{
        'tgzPath': tgzPath,
        'stagingPath': stagingPath,
        'packageName': packageName,
        'version': version,
        'maxUnpackedBytes': _maxUnpackedBytes,
        'maxFileCount': _maxFileCount,
        'maxSingleFileBytes': _maxSingleFileBytes,
      };
      final Map<String, Object?> extraction;
      try {
        extraction = await Isolate.run(() => _extractNpmTarball(args)).timeout(remaining);
      } on TimeoutException catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'npm tarball extraction timed out after ${totalTimeout.inMilliseconds} ms',
          cause: error,
        );
      }
      if (extraction['ok'] != true) {
        final kind = extraction['kind'] as String? ?? 'install';
        final message = extraction['message'] as String? ?? 'unknown error';
        if (kind == 'verification') {
          throw AgentRuntimeException(
            AgentHostErrorCode.runtimeVerificationFailed,
            'npm tarball rejected: $message',
          );
        }
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to extract npm tarball: $message',
        );
      }

      // 3) 目标在安装期间不得被其他方创建，再原子落位。
      if (await _entityType(destinationPath) != FileSystemEntityType.notFound) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'destination appeared during installation: $destinationPath',
        );
      }
      try {
        await Directory(stagingPath).rename(destinationPath);
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to move npm package into destination',
          cause: error,
        );
      }
      committed = true;
    } on AgentHostException {
      rethrow;
    } on TimeoutException catch (error) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'npm package installation timed out after ${totalTimeout.inMilliseconds} ms',
        cause: error,
      );
    } catch (error) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'npm package installation failed: $error',
        cause: error,
      );
    } finally {
      await _deleteFileQuietly(tgzPath);
      if (stagingCreated && !committed) {
        await _deleteDirectoryQuietly(stagingPath);
      }
    }
  }

  Future<void> _downloadTarball({
    required String packageName,
    required Uri uri,
    required String partPath,
    required List<List<int>> expectedDigests,
    required DateTime deadline,
    required void Function(int received, int? total)? onProgress,
  }) async {
    final allowRetry = packageName == _retryableMainPackageName;
    var attempt = 0;
    while (true) {
      attempt++;
      try {
        await _downloadTarballOnce(
          uri: uri,
          partPath: partPath,
          expectedDigests: expectedDigests,
          deadline: deadline,
          onProgress: onProgress,
        );
        return;
      } on _RetryableDownloadException catch (error) {
        if (!allowRetry || attempt >= 2) {
          throw AgentRuntimeException(
            AgentHostErrorCode.runtimeDownloadFailed,
            error.message,
            cause: error.cause,
          );
        }
        // 在现有总超时内只重试一次；下一次尝试会新建 client 并从头写新的
        // 临时文件（清零长度、重新计算 sha512 与进度），不续拼已收到的数据。
        _remainingTimeout(deadline);
      }
    }
  }

  Future<void> _downloadTarballOnce({
    required Uri uri,
    required String partPath,
    required List<List<int>> expectedDigests,
    required DateTime deadline,
    required void Function(int received, int? total)? onProgress,
  }) async {
    // 每次尝试都从空文件开始（不续拼上一次尝试残留的部分数据）。
    await _deleteFileQuietly(partPath);
    final client = _httpClientFactory();
    client.connectionTimeout = connectTimeout;
    client.autoUncompress = false;
    IOSink? sink;
    StreamIterator<List<int>>? iterator;
    try {
      final request = await client
          .getUrl(uri)
          .timeout(_boundedTimeout(connectTimeout, deadline));
      request.followRedirects = false;
      request.maxRedirects = 0;
      // 不复用连接（client 每次新建并在结束时强制关闭）；不要发 `Connection: close`，
      // 部分 CDN 在慢速下载时收到该头会提前断开连接。
      request.persistentConnection = true;
      request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'legado-cross-android-npm-archive',
      );
      final response = await request
          .close()
          .timeout(_boundedTimeout(connectTimeout, deadline));
      if (response.statusCode != HttpStatus.ok) {
        await _discardResponse(response);
        final status = response.statusCode;
        if (status == HttpStatus.tooManyRequests ||
            status == HttpStatus.serviceUnavailable) {
          throw _RetryableDownloadException(
            'npm tarball download failed with HTTP status $status',
            null,
          );
        }
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeDownloadFailed,
          'npm tarball download failed with HTTP status $status',
        );
      }
      if (response.redirects.isNotEmpty) {
        await _discardResponse(response);
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeDownloadFailed,
          'npm tarball download redirect is not allowed',
        );
      }
      final declaredLength = response.contentLength;
      if (declaredLength > _maxDownloadBytes) {
        await _discardResponse(response);
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeDownloadFailed,
          'npm tarball exceeds the download limit of $_maxDownloadBytes bytes',
        );
      }
      final total = declaredLength >= 0 ? declaredLength : null;

      final collector = _DigestCollector();
      final hashConversion = sha512.startChunkedConversion(collector);
      sink = File(partPath).openWrite();
      iterator = StreamIterator<List<int>>(response);
      var received = 0;
      var lastReportedBytes = 0;
      var lastReportedAt = DateTime.now();
      onProgress?.call(0, total);
      while (true) {
        final hasNext = await iterator
            .moveNext()
            .timeout(_remainingTimeout(deadline));
        if (!hasNext) break;
        final chunk = iterator.current;
        received += chunk.length;
        if (received > _maxDownloadBytes) {
          throw AgentRuntimeException(
            AgentHostErrorCode.runtimeDownloadFailed,
            'npm tarball exceeds the download limit of $_maxDownloadBytes bytes',
          );
        }
        sink.add(chunk);
        hashConversion.add(chunk);
        final now = DateTime.now();
        if (received - lastReportedBytes >= _progressByteThreshold ||
            now.difference(lastReportedAt) >= _progressInterval) {
          lastReportedBytes = received;
          lastReportedAt = now;
          onProgress?.call(received, total);
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      hashConversion.close();
      if (declaredLength >= 0 && received != declaredLength) {
        throw _RetryableDownloadException(
          'npm tarball download is truncated: expected $declaredLength bytes, '
          'got $received',
          null,
        );
      }
      onProgress?.call(received, total);
      final actual = collector.value;
      if (actual == null || !_matchesAnyDigest(actual.bytes, expectedDigests)) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'npm tarball integrity verification failed (sha512 SRI mismatch)',
        );
      }
    } on AgentHostException {
      rethrow;
    } on _RetryableDownloadException {
      rethrow;
    } on TimeoutException catch (error) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'npm tarball download timed out after ${totalTimeout.inMilliseconds} ms',
        cause: error,
      );
    } on HttpException catch (error) {
      // 请求/响应读取阶段的瞬时网络中断（如连接被对端关闭、重置）。
      throw _RetryableDownloadException(
        'npm tarball download failed: $error',
        error,
      );
    } on SocketException catch (error) {
      throw _RetryableDownloadException(
        'npm tarball download failed: $error',
        error,
      );
    } catch (error) {
      // 其余错误（超限、TLS 失败、本地磁盘/文件系统错误等）不重试。
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'npm tarball download failed: $error',
        cause: error,
      );
    } finally {
      if (iterator != null) {
        try {
          await iterator.cancel();
        } catch (_) {
          // 清理阶段的取消失败不影响主结论。
        }
      }
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {
          // 清理阶段的关闭失败不影响主结论。
        }
      }
      client.close(force: true);
    }
  }

  Duration _remainingTimeout(DateTime deadline) {
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException('npm package installation timed out', totalTimeout);
    }
    return remaining;
  }

  Duration _boundedTimeout(Duration cap, DateTime deadline) {
    final remaining = _remainingTimeout(deadline);
    return remaining < cap ? remaining : cap;
  }
}

String _validatePackageName(String packageName) {
  if (packageName.isEmpty ||
      packageName.length > 214 ||
      _controlCharPattern.hasMatch(packageName) ||
      packageName.contains('\\') ||
      packageName.contains('..') ||
      packageName.trim() != packageName) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'invalid npm package name',
    );
  }
  final scoped = _scopedNamePattern.firstMatch(packageName);
  if (scoped != null) {
    final scope = scoped.group(1)!;
    final name = scoped.group(2)!;
    if (scope.endsWith('.') || name.endsWith('.')) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'invalid npm package name',
      );
    }
    return name;
  }
  if (_unscopedNamePattern.hasMatch(packageName) && !packageName.endsWith('.')) {
    return packageName;
  }
  throw AgentHostException(
    AgentHostErrorCode.invalidArgument,
    'invalid npm package name',
  );
}

void _validateVersion(String version) {
  if (version.isEmpty ||
      version.length > 256 ||
      _controlCharPattern.hasMatch(version) ||
      !_semverPattern.hasMatch(version)) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'invalid npm package version',
    );
  }
}

void _validateOfficialUri({
  required String packageName,
  required String unscopedName,
  required String version,
  required Uri uri,
}) {
  if (uri.scheme != 'https') {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'npm tarball uri must use https',
    );
  }
  if (uri.host != _officialNpmHost) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'npm tarball uri must use the official npm registry host',
    );
  }
  if (uri.userInfo.isNotEmpty) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'npm tarball uri must not contain user info',
    );
  }
  final canonical =
      'https://$_officialNpmHost/$packageName/-/$unscopedName-$version.tgz';
  if (uri.hasQuery ||
      uri.hasFragment ||
      uri.port != 443 ||
      uri.path != '/$packageName/-/$unscopedName-$version.tgz' ||
      uri.toString() != canonical) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'npm tarball uri must exactly match $canonical',
    );
  }
}

List<List<int>> _parseSha512Integrity(String integrity) {
  final tokens = integrity
      .trim()
      .split(RegExp(r'\s+'))
      .where((token) => token.isNotEmpty)
      .toList(growable: false);
  if (tokens.isEmpty) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'integrity must contain at least one sha512 SRI token',
    );
  }
  final digests = <List<int>>[];
  for (final token in tokens) {
    final match = _sha512SriTokenPattern.firstMatch(token);
    if (match == null) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'integrity must contain only sha512 SRI tokens',
      );
    }
    final List<int> bytes;
    try {
      bytes = base64.decode(match.group(1)!);
    } on FormatException {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'integrity contains an invalid base64 digest',
      );
    }
    if (bytes.length != 64) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'integrity digest must be a 64-byte sha512 value',
      );
    }
    digests.add(bytes);
  }
  return digests;
}

String _normalizeDestinationPath(String rawPath) {
  if (rawPath.isEmpty ||
      _controlCharPattern.hasMatch(rawPath) ||
      rawPath.trim() != rawPath) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'invalid destination path',
    );
  }
  var path = Directory(rawPath).absolute.path;
  while (path.length > 1 &&
      (path.endsWith(Platform.pathSeparator) ||
          path.endsWith('/') ||
          path.endsWith('\\'))) {
    final candidate = path.substring(0, path.length - 1);
    if (_driveOnlyPattern.hasMatch(candidate)) break;
    path = candidate;
  }
  if (path == '/' ||
      path == '\\' ||
      _driveRootPattern.hasMatch(path) ||
      _driveOnlyPattern.hasMatch(path)) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'destination must not be a filesystem root',
    );
  }
  return path;
}

bool _matchesAnyDigest(List<int> actual, List<List<int>> expected) {
  for (final candidate in expected) {
    if (candidate.length != actual.length) continue;
    var difference = 0;
    for (var i = 0; i < actual.length; i++) {
      difference |= actual[i] ^ candidate[i];
    }
    if (difference == 0) return true;
  }
  return false;
}

Future<void> _discardResponse(HttpClientResponse response) async {
  try {
    final subscription = response.listen((_) {}, onError: (Object _) {});
    await subscription.cancel();
  } catch (_) {
    // 丢弃响应时的连接异常不影响主流程结论。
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
  while (base.length > 1 && base.endsWith(separator)) {
    base = base.substring(0, base.length - 1);
  }
  final relative = relativePath.replaceAll('/', separator);
  if (base.isEmpty) return relative;
  if (base == separator) return '$base$relative';
  return '$base$separator$relative';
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

/// 单次下载尝试中可重试的瞬时失败（读取中断、截断、HTTP 429/503）。
final class _RetryableDownloadException implements Exception {
  _RetryableDownloadException(this.message, this.cause);

  final String message;
  final Object? cause;

  @override
  String toString() => 'RetryableDownloadException: $message';
}

/// tar.gz 格式或解包安全校验失败（由调用方映射为
/// `AgentRuntimeException(runtimeVerificationFailed, ...)`）。
final class _TarFormatException implements Exception {
  _TarFormatException(this.message);

  final String message;

  @override
  String toString() => 'TarFormatException: $message';
}

/// 在独立 isolate 中解包并校验 npm tgz；返回可跨 isolate 传递的结果表。
Future<Map<String, Object?>> _extractNpmTarball(Map<String, Object?> args) async {
  final tgzPath = args['tgzPath'] as String;
  final stagingPath = args['stagingPath'] as String;
  final packageName = args['packageName'] as String;
  final version = args['version'] as String;
  final maxUnpackedBytes = args['maxUnpackedBytes'] as int;
  final maxFileCount = args['maxFileCount'] as int;
  final maxSingleFileBytes = args['maxSingleFileBytes'] as int;
  try {
    await _extractTarGzToDirectory(
      tgzPath: tgzPath,
      stagingPath: stagingPath,
      maxUnpackedBytes: maxUnpackedBytes,
      maxFileCount: maxFileCount,
      maxSingleFileBytes: maxSingleFileBytes,
    );
    _verifyPackageJson(
      stagingPath,
      packageName: packageName,
      version: version,
    );
    return <String, Object?>{'ok': true};
  } on _TarFormatException catch (error) {
    return <String, Object?>{
      'ok': false,
      'kind': 'verification',
      'message': error.message,
    };
  } catch (error) {
    return <String, Object?>{
      'ok': false,
      'kind': 'install',
      'message': '$error',
    };
  }
}

Future<void> _extractTarGzToDirectory({
  required String tgzPath,
  required String stagingPath,
  required int maxUnpackedBytes,
  required int maxFileCount,
  required int maxSingleFileBytes,
}) async {
  final maxStreamBytes = maxUnpackedBytes +
      maxFileCount * (_tarBlockSize * 2) +
      _maxPaxHeaderBytes +
      4096;
  final rawStream = File(tgzPath).openRead();
  final gzipStream = rawStream.transform(gzip.decoder);
  final reader = _TarStreamReader(
    StreamIterator<List<int>>(gzipStream),
    maxStreamBytes: maxStreamBytes,
  );
  try {
    await _readTar(
      reader,
      stagingPath,
      maxUnpackedBytes: maxUnpackedBytes,
      maxFileCount: maxFileCount,
      maxSingleFileBytes: maxSingleFileBytes,
    );
  } finally {
    // 必须等待取消完成，确保文件句柄已关闭（Windows 上否则无法删除 tgz）。
    await reader.cancel();
  }
}

Future<void> _readTar(
  _TarStreamReader reader,
  String stagingPath, {
  required int maxUnpackedBytes,
  required int maxFileCount,
  required int maxSingleFileBytes,
}) async {
  final seenFiles = <String>{};
  final seenDirs = <String>{};
  final explicitDirs = <String>{};
  var entryCount = 0;
  var totalBytes = 0;
  String? pendingPath;
  int? pendingSize;

  while (true) {
    final header = await reader.readExact(_tarBlockSize);
    if (_isZeroBlock(header)) {
      final second = await reader.readExact(_tarBlockSize);
      if (!_isZeroBlock(second)) {
        throw _TarFormatException('tar end-of-archive marker is invalid');
      }
      await reader.consumeTrailingZeros();
      break;
    }
    final storedChecksum = _parseOctal(header, 148, 8, field: 'chksum');
    var sum = 0;
    for (var i = 0; i < _tarBlockSize; i++) {
      sum += (i >= 148 && i < 156) ? 0x20 : header[i];
    }
    if (sum != storedChecksum) {
      throw _TarFormatException('tar header checksum mismatch');
    }
    if (header[257] != 0x75 ||
        header[258] != 0x73 ||
        header[259] != 0x74 ||
        header[260] != 0x61 ||
        header[261] != 0x72 ||
        (header[262] != 0x00 && header[262] != 0x20)) {
      throw _TarFormatException('tar entry is not POSIX ustar');
    }
    final mode = _parseOctal(header, 100, 8, field: 'mode');
    if ((mode & _setuidSetgidMask) != 0) {
      throw _TarFormatException('tar entry has setuid/setgid mode bits');
    }
    final typeFlag = header[156];

    // PAX 扩展头（per-file 'x' / global 'g'）与 GNU 长文件名（'L'）。
    if (typeFlag == 0x78 || typeFlag == 0x67) {
      final size = _parseOctal(header, 124, 12, field: 'size');
      if (size > _maxPaxHeaderBytes) {
        throw _TarFormatException('PAX extended header is too large');
      }
      final data = await reader.readExact(size);
      await reader.skip(_paddingFor(size));
      final records = _parsePaxRecords(data);
      if (typeFlag == 0x67) {
        for (final key in records.keys) {
          if (key == 'path' || key == 'linkpath' || key == 'size') {
            throw _TarFormatException(
              'PAX global header may not override $key',
            );
          }
        }
      } else {
        if (records.containsKey('linkpath')) {
          throw _TarFormatException('PAX linkpath is not allowed');
        }
        final path = records['path'];
        if (path != null) pendingPath = path;
        final sizeText = records['size'];
        if (sizeText != null) pendingSize = _parseDecimalSize(sizeText);
      }
      continue;
    }
    if (typeFlag == 0x4c) {
      final size = _parseOctal(header, 124, 12, field: 'size');
      if (size > _maxLongNameBytes) {
        throw _TarFormatException('GNU long name is too large');
      }
      final data = await reader.readExact(size);
      await reader.skip(_paddingFor(size));
      pendingPath = _decodeLongName(data);
      continue;
    }
    if (typeFlag == 0x4b) {
      throw _TarFormatException('GNU long link name is not allowed');
    }

    if (typeFlag == 0x31) {
      throw _TarFormatException('hard links are not allowed');
    }
    if (typeFlag == 0x32) {
      throw _TarFormatException('symbolic links are not allowed');
    }
    if (typeFlag == 0x33 ||
        typeFlag == 0x34 ||
        typeFlag == 0x36 ||
        typeFlag == 0x37) {
      throw _TarFormatException(
        'unsupported tar entry type (device, FIFO, or contiguous file)',
      );
    }
    final bool isDirectory;
    if (typeFlag == 0x35) {
      isDirectory = true;
    } else if (typeFlag == 0x30 || typeFlag == 0x00) {
      isDirectory = false;
    } else {
      throw _TarFormatException(
        'unknown tar entry type 0x${typeFlag.toRadixString(16)}',
      );
    }

    final name = _readStringField(header, 0, 100);
    final prefix = _readStringField(header, 345, 155);
    final rawPath = pendingPath ?? (prefix.isEmpty ? name : '$prefix/$name');
    var size = _parseOctal(header, 124, 12, field: 'size');
    if (pendingSize != null) size = pendingSize;
    pendingPath = null;
    pendingSize = null;

    if (isDirectory && size != 0) {
      throw _TarFormatException('tar directory entry must have size 0');
    }
    final validated = _validateTarPath(rawPath, isDirectory: isDirectory);
    entryCount++;
    if (entryCount > maxFileCount) {
      throw _TarFormatException(
        'tar entry count exceeded the limit of $maxFileCount',
      );
    }
    if (validated.isRoot) {
      continue;
    }
    final relative = validated.relative;
    final key = relative.toLowerCase();

    if (isDirectory) {
      if (seenFiles.contains(key)) {
        throw _TarFormatException(
          'tar directory conflicts with a file: $relative',
        );
      }
      if (!explicitDirs.add(key)) {
        throw _TarFormatException('duplicate tar directory entry: $relative');
      }
      await _ensureParentDirectories(
        stagingPath,
        relative,
        seenDirs,
        seenFiles,
      );
      seenDirs.add(key);
      try {
        await Directory(_joinLocal(stagingPath, relative)).create(recursive: true);
      } catch (error) {
        throw _TarFormatException('failed to create tar directory: $error');
      }
      continue;
    }

    if (size > maxSingleFileBytes) {
      throw _TarFormatException(
        'tar entry exceeds the single-file limit of $maxSingleFileBytes bytes',
      );
    }
    if (totalBytes + size > maxUnpackedBytes) {
      throw _TarFormatException(
        'tar contents exceed the unpacked size limit of $maxUnpackedBytes bytes',
      );
    }
    if (seenFiles.contains(key) || seenDirs.contains(key)) {
      throw _TarFormatException(
        'duplicate or conflicting tar entry: $relative',
      );
    }
    await _ensureParentDirectories(
      stagingPath,
      relative,
      seenDirs,
      seenFiles,
    );
    final targetPath = _joinLocal(stagingPath, relative);
    final sink = File(targetPath).openWrite();
    try {
      var remaining = size;
      while (remaining > 0) {
        final chunkSize = remaining < _fileChunkSize ? remaining : _fileChunkSize;
        final chunk = await reader.readExact(chunkSize);
        sink.add(chunk);
        remaining -= chunkSize;
      }
      await sink.flush();
      await sink.close();
    } catch (error) {
      try {
        await sink.close();
      } catch (_) {
        // 忽略关闭失败，保留原始错误。
      }
      rethrow;
    }
    await reader.skip(_paddingFor(size));
    seenFiles.add(key);
    totalBytes += size;
  }
  if (pendingPath != null || pendingSize != null) {
    throw _TarFormatException('tar ends with an unused extended header');
  }
}

Future<void> _ensureParentDirectories(
  String stagingPath,
  String relativePath,
  Set<String> seenDirs,
  Set<String> seenFiles,
) async {
  final segments = relativePath.split('/');
  var prefix = '';
  for (var i = 0; i < segments.length - 1; i++) {
    final segment = segments[i];
    prefix = prefix.isEmpty ? segment : '$prefix/$segment';
    final key = prefix.toLowerCase();
    if (seenFiles.contains(key)) {
      throw _TarFormatException(
        'tar entry path conflicts with a file: $prefix',
      );
    }
    if (seenDirs.add(key)) {
      await Directory(_joinLocal(stagingPath, prefix)).create(recursive: true);
    }
  }
}

({String relative, bool isRoot}) _validateTarPath(
  String rawPath, {
  required bool isDirectory,
}) {
  if (rawPath.isEmpty) {
    throw _TarFormatException('empty tar entry path');
  }
  if (rawPath.length > _maxPathLength) {
    throw _TarFormatException('tar entry path is too long');
  }
  if (_controlCharPattern.hasMatch(rawPath)) {
    throw _TarFormatException('tar entry path contains control characters');
  }
  if (rawPath.contains('\\')) {
    throw _TarFormatException('tar entry path contains a backslash');
  }
  if (rawPath.startsWith('/')) {
    throw _TarFormatException('absolute tar entry path is not allowed');
  }
  if (_windowsDrivePattern.hasMatch(rawPath)) {
    throw _TarFormatException('tar entry path contains a drive prefix');
  }
  var normalized = rawPath;
  if (isDirectory) {
    while (normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
  } else if (normalized.endsWith('/')) {
    throw _TarFormatException('file entry path must not end with "/"');
  }
  if (normalized.isEmpty) {
    throw _TarFormatException('empty tar entry path');
  }
  if (normalized == _packageRoot) {
    if (!isDirectory) {
      throw _TarFormatException('package root must be a directory');
    }
    return (relative: '', isRoot: true);
  }
  if (!normalized.startsWith(_packagePrefix)) {
    throw _TarFormatException('tar entry is outside package/: $rawPath');
  }
  final relative = normalized.substring(_packagePrefix.length);
  if (relative.isEmpty) {
    if (isDirectory) return (relative: '', isRoot: true);
    throw _TarFormatException('empty tar entry path');
  }
  final segments = relative.split('/');
  for (final segment in segments) {
    _validateSegment(segment);
  }
  if (!isDirectory) {
    _rejectNativeArtifact(segments.last);
  }
  return (relative: relative, isRoot: false);
}

void _validateSegment(String segment) {
  if (segment.isEmpty) {
    throw _TarFormatException('tar entry path contains an empty segment');
  }
  if (segment == '.' || segment == '..') {
    throw _TarFormatException('tar entry path contains a traversal segment');
  }
  if (segment.length > _maxSegmentLength) {
    throw _TarFormatException('tar entry path segment is too long');
  }
  if (segment.endsWith('.') || segment.endsWith(' ')) {
    throw _TarFormatException(
      'tar entry path segment has a trailing dot or space',
    );
  }
  if (segment.startsWith(' ')) {
    throw _TarFormatException(
      'tar entry path segment has leading whitespace',
    );
  }
  if (_illegalSegmentCharPattern.hasMatch(segment)) {
    throw _TarFormatException(
      'tar entry path segment contains characters not allowed on all platforms',
    );
  }
  final stem = segment.split('.').first.toUpperCase();
  if (_windowsReservedNames.contains(stem)) {
    throw _TarFormatException('tar entry path uses a reserved device name');
  }
}

void _rejectNativeArtifact(String fileName) {
  final lower = fileName.toLowerCase();
  if (lower.endsWith('.so') || lower.contains('.so.')) {
    throw _TarFormatException(
      'native artifact is not allowed: $fileName',
    );
  }
  for (final suffix in _nativeArtifactSuffixes) {
    if (lower.endsWith(suffix)) {
      throw _TarFormatException(
        'native artifact is not allowed: $fileName',
      );
    }
  }
}

bool _isZeroBlock(Uint8List block) {
  for (final byte in block) {
    if (byte != 0) return false;
  }
  return true;
}

int _paddingFor(int size) => (_tarBlockSize - (size % _tarBlockSize)) % _tarBlockSize;

int _parseOctal(
  Uint8List header,
  int start,
  int length, {
  required String field,
}) {
  var end = start + length;
  while (end > start && (header[end - 1] == 0 || header[end - 1] == 0x20)) {
    end--;
  }
  if (end == start) return 0;
  var value = 0;
  for (var i = start; i < end; i++) {
    final byte = header[i];
    if (byte < 0x30 || byte > 0x37) {
      throw _TarFormatException('tar $field is not a valid octal field');
    }
    value = (value << 3) | (byte - 0x30);
  }
  return value;
}

int _parseDecimalSize(String text) {
  if (text.isEmpty || text.length > 18) {
    throw _TarFormatException('invalid PAX size value');
  }
  for (final codeUnit in text.codeUnits) {
    if (codeUnit < 0x30 || codeUnit > 0x39) {
      throw _TarFormatException('invalid PAX size value');
    }
  }
  return int.parse(text);
}

String _readStringField(Uint8List header, int start, int length) {
  var end = start;
  final limit = start + length;
  while (end < limit && header[end] != 0) {
    end++;
  }
  if (end == start) return '';
  try {
    return utf8.decode(Uint8List.sublistView(header, start, end));
  } on FormatException {
    throw _TarFormatException('tar entry name is not valid UTF-8');
  }
}

String _decodeLongName(Uint8List data) {
  var end = data.length;
  for (var i = 0; i < data.length; i++) {
    if (data[i] == 0) {
      end = i;
      break;
    }
  }
  if (end == 0) {
    throw _TarFormatException('GNU long name is empty');
  }
  try {
    return utf8.decode(Uint8List.sublistView(data, 0, end));
  } on FormatException {
    throw _TarFormatException('GNU long name is not valid UTF-8');
  }
}

Map<String, String> _parsePaxRecords(Uint8List data) {
  final records = <String, String>{};
  var offset = 0;
  while (offset < data.length) {
    var cursor = offset;
    while (cursor < data.length && data[cursor] != 0x20) {
      final byte = data[cursor];
      if (byte < 0x30 || byte > 0x39) {
        throw _TarFormatException('invalid PAX record length');
      }
      cursor++;
    }
    if (cursor >= data.length || cursor == offset) {
      throw _TarFormatException('invalid PAX record');
    }
    final length = int.tryParse(
      ascii.decode(Uint8List.sublistView(data, offset, cursor)),
    );
    if (length == null || length <= 0) {
      throw _TarFormatException('invalid PAX record length');
    }
    final recordEnd = offset + length;
    if (recordEnd > data.length || recordEnd <= cursor + 2) {
      throw _TarFormatException('PAX record length is out of bounds');
    }
    if (data[recordEnd - 1] != 0x0a) {
      throw _TarFormatException('PAX record must end with a newline');
    }
    final body = Uint8List.sublistView(data, cursor + 1, recordEnd - 1);
    var equals = -1;
    for (var i = 0; i < body.length; i++) {
      if (body[i] == 0x3d) {
        equals = i;
        break;
      }
    }
    if (equals <= 0) {
      throw _TarFormatException('invalid PAX record');
    }
    final String key;
    final String value;
    try {
      key = utf8.decode(Uint8List.sublistView(body, 0, equals));
      value = utf8.decode(Uint8List.sublistView(body, equals + 1));
    } on FormatException {
      throw _TarFormatException('PAX record is not valid UTF-8');
    }
    records[key] = value;
    offset = recordEnd;
  }
  return records;
}

void _verifyPackageJson(
  String stagingPath, {
  required String packageName,
  required String version,
}) {
  final path = _joinLocal(stagingPath, 'package.json');
  final FileSystemEntityType type;
  try {
    type = FileSystemEntity.typeSync(path, followLinks: false);
  } catch (_) {
    throw _TarFormatException('package.json could not be inspected');
  }
  if (type != FileSystemEntityType.file) {
    throw _TarFormatException('package.json is missing');
  }
  final file = File(path);
  final int length;
  try {
    length = file.lengthSync();
  } catch (_) {
    throw _TarFormatException('package.json could not be read');
  }
  if (length > _maxPackageJsonBytes) {
    throw _TarFormatException('package.json is too large');
  }
  final bytes = file.readAsBytesSync();
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    throw _TarFormatException('package.json is not valid UTF-8');
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    throw _TarFormatException('package.json is not valid JSON');
  }
  if (decoded is! Map<String, dynamic>) {
    throw _TarFormatException('package.json must be a JSON object');
  }
  if (decoded['name'] != packageName) {
    throw _TarFormatException(
      'package.json name does not match the requested package',
    );
  }
  if (decoded['version'] != version) {
    throw _TarFormatException(
      'package.json version does not match the requested version',
    );
  }
}

/// 带字节上限的 tar 流读取器（底层为 gzip 解压流）。
final class _TarStreamReader {
  _TarStreamReader(this._iterator, {required this.maxStreamBytes});

  final StreamIterator<List<int>> _iterator;
  final int maxStreamBytes;

  Uint8List _buffer = Uint8List(0);
  int _position = 0;
  int _length = 0;
  int _totalStreamBytes = 0;
  bool _eof = false;

  Future<bool> _fill() async {
    if (_eof) return false;
    while (true) {
      final bool hasNext;
      try {
        hasNext = await _iterator.moveNext();
      } on FormatException catch (error) {
        throw _TarFormatException('invalid gzip stream: ${error.message}');
      }
      if (!hasNext) {
        _eof = true;
        return false;
      }
      final chunk = _iterator.current;
      if (chunk.isEmpty) continue;
      _totalStreamBytes += chunk.length;
      if (_totalStreamBytes > maxStreamBytes) {
        throw _TarFormatException(
          'uncompressed tar stream exceeded the limit of $maxStreamBytes bytes',
        );
      }
      final remaining = _length - _position;
      final next = Uint8List(remaining + chunk.length);
      if (remaining > 0) {
        next.setRange(0, remaining, _buffer, _position);
      }
      next.setRange(remaining, next.length, chunk, 0);
      _buffer = next;
      _position = 0;
      _length = next.length;
      return true;
    }
  }

  Future<Uint8List> readExact(int count) async {
    if (count == 0) return Uint8List(0);
    while (_length - _position < count) {
      if (!await _fill()) {
        throw _TarFormatException('unexpected end of tar stream');
      }
    }
    final result = Uint8List.sublistView(_buffer, _position, _position + count);
    _position += count;
    return result;
  }

  Future<void> skip(int count) async {
    var remaining = count;
    while (remaining > 0) {
      if (_length - _position == 0) {
        if (!await _fill()) {
          throw _TarFormatException('unexpected end of tar stream');
        }
      }
      final available = _length - _position;
      final step = remaining < available ? remaining : available;
      _position += step;
      remaining -= step;
    }
  }

  Future<void> consumeTrailingZeros() async {
    while (true) {
      for (var i = _position; i < _length; i++) {
        if (_buffer[i] != 0) {
          throw _TarFormatException(
            'tar contains non-zero data after the end-of-archive marker',
          );
        }
      }
      _position = _length;
      if (!await _fill()) return;
    }
  }

  Future<void> cancel() async {
    try {
      await _iterator.cancel();
    } catch (_) {
      // 取消时的异常不影响主流程结论。
    }
  }
}
