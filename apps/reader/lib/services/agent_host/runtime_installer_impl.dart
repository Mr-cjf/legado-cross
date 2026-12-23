import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'agent_host_errors.dart';
import 'agent_host_layout.dart';
import 'agent_runtime.dart';
import 'zip_extract.dart';

/// runtime 制品下载抽象（测试可注入 fake）。
abstract interface class AgentRuntimeDownloader {
  /// 将 [uri] 下载到 [destinationFilePath]；收到字节数超过
  /// [expectedSizeBytes] 立即中止并抛
  /// `AgentRuntimeException(runtimeDownloadFailed, ...)`；网络/IO 错误同样
  /// 包装为 `runtimeDownloadFailed`。
  Future<void> download(
    Uri uri,
    String destinationFilePath, {
    required int expectedSizeBytes,
    void Function(int received, int totalBytes)? onProgress,
  });
}

/// 基于 `dart:io` [HttpClient] 的默认下载器。
///
/// 跟随重定向 ≤ [maxRedirects] 次、连接超时 [connectTimeout]；流式写入目标
/// 文件并在失败时删除半成品；进度回调节流（每 ≥64 KiB 或 ≥200 ms 一次）。
final class HttpAgentRuntimeDownloader implements AgentRuntimeDownloader {
  HttpAgentRuntimeDownloader({
    this.connectTimeout = const Duration(seconds: 30),
    this.maxRedirects = 5,
    this.totalTimeout,
    this.redirectAllowed,
  });

  final Duration connectTimeout;
  final int maxRedirects;

  /// 整体下载超时（含连接与流式传输）；null 表示不额外限制（原行为）。
  final Duration? totalTimeout;

  /// 重定向目标校验；返回 false 时拒绝该跳转。null 表示沿用默认
  /// http(s)/非降级校验（原行为）。
  final bool Function(Uri uri)? redirectAllowed;

  static const int _progressByteThreshold = 64 * 1024;
  static const Duration _progressInterval = Duration(milliseconds: 200);

  @override
  Future<void> download(
    Uri uri,
    String destinationFilePath, {
    required int expectedSizeBytes,
    void Function(int received, int totalBytes)? onProgress,
  }) async {
    final client = HttpClient()..connectionTimeout = connectTimeout;
    IOSink? sink;
    var createdFile = false;
    var timedOut = false;
    Timer? timeoutTimer;
    if (totalTimeout != null) {
      timeoutTimer = Timer(totalTimeout!, () {
        timedOut = true;
        client.close(force: true);
      });
    }
    try {
      HttpClientResponse response;
      var currentUri = uri;
      var redirects = 0;
      while (true) {
        final request = await client.getUrl(currentUri);
        request.followRedirects = false;
        final candidate = await request.close();
        if (candidate.isRedirect) {
          final location =
              candidate.headers.value(HttpHeaders.locationHeader);
          await candidate.drain<void>();
          final next = location == null || location.isEmpty
              ? null
              : currentUri.resolve(location);
          final scheme = next?.scheme;
          // 禁止 https→http 降级、非 http(s) 目标与跳数超限。
          if (next == null ||
              (scheme != 'https' && scheme != 'http') ||
              next.host.isEmpty ||
              (currentUri.scheme == 'https' && scheme != 'https')) {
            throw AgentRuntimeException(
              AgentHostErrorCode.runtimeDownloadFailed,
              'runtime download redirect rejected: $location',
            );
          }
          redirects++;
          if (redirects > maxRedirects) {
            throw AgentRuntimeException(
              AgentHostErrorCode.runtimeDownloadFailed,
              'runtime download exceeded $maxRedirects redirects',
            );
          }
          final allowed = redirectAllowed;
          if (allowed != null && !allowed(next)) {
            throw AgentRuntimeException(
              AgentHostErrorCode.runtimeDownloadFailed,
              'runtime download redirect rejected: $location',
            );
          }
          currentUri = next;
          continue;
        }
        response = candidate;
        break;
      }
      if (response.statusCode != HttpStatus.ok) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeDownloadFailed,
          'runtime download failed with HTTP status ${response.statusCode}',
        );
      }
      sink = File(destinationFilePath).openWrite();
      createdFile = true;
      var received = 0;
      var lastReportedBytes = 0;
      var lastReportedAt = DateTime.now();
      onProgress?.call(0, expectedSizeBytes);
      await for (final chunk in response) {
        received += chunk.length;
        if (received > expectedSizeBytes) {
          throw AgentRuntimeException(
            AgentHostErrorCode.runtimeDownloadFailed,
            'runtime download exceeded expected size $expectedSizeBytes bytes',
          );
        }
        sink.add(chunk);
        final now = DateTime.now();
        if (received - lastReportedBytes >= _progressByteThreshold ||
            now.difference(lastReportedAt) >= _progressInterval) {
          lastReportedBytes = received;
          lastReportedAt = now;
          onProgress?.call(received, expectedSizeBytes);
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (received != expectedSizeBytes) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeDownloadFailed,
          'runtime download size mismatch: expected $expectedSizeBytes, '
          'got $received',
        );
      }
      onProgress?.call(received, expectedSizeBytes);
    } on AgentRuntimeException {
      await _closeQuietly(sink);
      if (createdFile) await _deleteFileQuietly(destinationFilePath);
      rethrow;
    } catch (error) {
      await _closeQuietly(sink);
      if (createdFile) await _deleteFileQuietly(destinationFilePath);
      if (timedOut) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeDownloadFailed,
          'runtime download timed out after ${totalTimeout!.inMilliseconds} ms',
          cause: error,
        );
      }
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'runtime download failed: $error',
        cause: error,
      );
    } finally {
      timeoutTimer?.cancel();
      client.close(force: true);
    }
  }
}

/// runtime 安装/校验默认实现。
///
/// 目录布局来自 [AgentHostLayout]：目标目录
/// `runtimes/<platform>-<arch>/<runtimeVersion>/`，临时下载
/// `downloads/<fileName>.<rand>.part`，解包暂存
/// `runtimes/<platform>-<arch>/.staging-<version>-<rand>`。
/// 不自动升级；不删除 `downloads` 以外的其他版本目录。
final class DefaultAgentRuntimeInstaller implements AgentRuntimeInstaller {
  DefaultAgentRuntimeInstaller({
    required this._layout,
    required AgentRuntimeManifest manifest,
    AgentRuntimeDownloader? downloader,
  })  : defaultManifest = manifest,
        _downloader = downloader ?? HttpAgentRuntimeDownloader();

  final AgentHostLayout _layout;

  /// 构造时提供的默认 manifest；接口方法仍以传入的 manifest 为准。
  final AgentRuntimeManifest defaultManifest;

  final AgentRuntimeDownloader _downloader;
  final Random _random = Random();
  final Map<AgentRuntimeManifest, Future<void>> _inFlight =
      Map<AgentRuntimeManifest, Future<void>>.identity();

  @override
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest) async {
    try {
      _validateManifestSegments(manifest);
      final root = _toLocalPath(
        _layout.runtimeDirectory(
          manifest.platform,
          manifest.arch,
          manifest.runtimeVersion,
        ),
      );
      // 根目录本身也不能是符号链接/junction，否则会校验到链接目标。
      if (await _safeType(root, followLinks: false) !=
          FileSystemEntityType.directory) {
        return null;
      }
      final problem = await _verifyTree(manifest, root);
      if (problem != null) return null;
      return ResolvedRuntime(
        source: AgentRuntimeSource.downloaded,
        platform: manifest.platform,
        arch: manifest.arch,
        executablePath: _joinLocal(root, manifest.entry.path),
        version: manifest.runtimeVersion,
        distributionVersion: manifest.distributionVersion,
        verification: AgentRuntimeVerification.verified,
      );
    } catch (_) {
      // 任何校验/IO 失败均视为未安装（不删除目录）。
      return null;
    }
  }

  /// 并发保护：同一 manifest 实例（identical）已有 install 进行时复用同一个
  /// future（共享结果，进度回调仅属于发起首个 install 的调用者）；不同
  /// manifest 实例即使内容相等也各自独立，不会错误复用；结束后复位，可重试。
  @override
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) {
    return _trackInstall(manifest, () => _install(manifest, onProgress));
  }

  /// 将调用方已安全解包到 [stagingPath] 的目录按 [manifest] 执行与 [install]
  /// 相同的精确树校验并原子落位（不下载、不解包）。
  ///
  /// 目标版本目录已存在时拒绝覆盖（抛 `runtimeInstallFailed`），不改动其他
  /// 版本目录。失败时会尽力清理 [stagingPath]。
  Future<void> installFromStaged(
    AgentRuntimeManifest manifest,
    String stagingPath, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) {
    return _trackInstall(
      manifest,
      () => _installFromStaged(manifest, stagingPath, onProgress),
    );
  }

  Future<void> _trackInstall(
    AgentRuntimeManifest manifest,
    Future<void> Function() action,
  ) {
    final existing = _inFlight[manifest];
    if (existing != null) return existing;
    late final Future<void> tracked;
    tracked = action().whenComplete(() {
      if (identical(_inFlight[manifest], tracked)) {
        _inFlight.remove(manifest);
      }
    });
    _inFlight[manifest] = tracked;
    return tracked;
  }

  Future<void> _install(
    AgentRuntimeManifest manifest,
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  ) async {
    // 幂等：已校验通过则直接返回，不再下载。
    if (await findInstalled(manifest) != null) return;
    await _performInstall(manifest, onProgress);
  }

  Future<void> _performInstall(
    AgentRuntimeManifest manifest,
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  ) async {
    _validateManifestSegments(manifest);
    final artifact = manifest.artifact;
    final uri = Uri.tryParse(artifact.url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeDownloadFailed,
        'runtime artifact url must be an absolute https URL',
      );
    }

    final suffix = _randomSuffix();
    final downloadsDirectory = _toLocalPath(_layout.downloadsDirectory);
    final runtimesDirectory = _toLocalPath(_layout.runtimesDirectory);
    final parentDirectory = _joinLocal(
      runtimesDirectory,
      '${manifest.platform}-${manifest.arch}',
    );
    final partPath = _joinLocal(
      downloadsDirectory,
      '${artifact.fileName}.$suffix.part',
    );
    final stagingPath = _joinLocal(
      parentDirectory,
      '.staging-${manifest.runtimeVersion}-$suffix',
    );
    final targetPath = _toLocalPath(
      _layout.runtimeDirectory(
        manifest.platform,
        manifest.arch,
        manifest.runtimeVersion,
      ),
    );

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

      // 1) 下载到 .part
      onProgress?.call(
        AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.downloading,
          receivedBytes: 0,
          totalBytes: artifact.sizeBytes,
        ),
      );
      try {
        await _downloader.download(
          uri,
          partPath,
          expectedSizeBytes: artifact.sizeBytes,
          onProgress: (received, totalBytes) {
            onProgress?.call(
              AgentRuntimeInstallProgress(
                phase: AgentRuntimeInstallPhase.downloading,
                receivedBytes: received,
                totalBytes: totalBytes,
              ),
            );
          },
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

      // 2) 校验制品 size + sha256
      onProgress?.call(
        const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.verifyingArtifact,
        ),
      );
      final artifactProblem = await _fileMismatch(
        partPath,
        expectedSize: artifact.sizeBytes,
        expectedSha256: artifact.sha256,
      );
      if (artifactProblem != null) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'runtime artifact verification failed: $artifactProblem',
        );
      }

      // 3) 按清单 include 解包到 staging（zip 格式/安全失败 → 校验失败）
      onProgress?.call(
        const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.extracting,
        ),
      );
      final includePaths = <String>{
        manifest.entry.path,
        for (final companion in manifest.companions) companion.path,
        for (final file in manifest.payload) file.path,
        manifest.licenses.licensePath,
        manifest.licenses.thirdPartyNoticesPath,
      };
      final unpackedLimit = manifest.unpackedTotalBytes;
      try {
        await Directory(stagingPath).create(recursive: true);
        final zipBytes = await File(partPath).readAsBytes();
        extractZipBytes(
          zipBytes,
          stagingPath,
          include: includePaths.contains,
          maxTotalUncompressedBytes:
              unpackedLimit == null ? null : unpackedLimit * 2,
        );
      } on ZipFormatException catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'runtime archive rejected: ${error.message}',
          cause: error,
        );
      } on FileSystemException catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to extract runtime archive: $error',
          cause: error,
        );
      }

      // 4) 校验 staging 内 entry / companions / payload / 许可文件
      onProgress?.call(
        const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.verifyingPayload,
        ),
      );
      final payloadProblem = await _verifyTree(manifest, stagingPath);
      if (payloadProblem != null) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'runtime payload verification failed: $payloadProblem',
        );
      }

      // 5) 原子落位：旧目录先移开，staging rename 到目标，成功后清理
      await _commitStaging(
        manifest,
        stagingPath,
        parentDirectory,
        targetPath,
        suffix,
        replaceExisting: true,
      );
      await _deleteFileQuietly(partPath);
      onProgress?.call(
        AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.completed,
          receivedBytes: artifact.sizeBytes,
          totalBytes: artifact.sizeBytes,
        ),
      );
    } on AgentRuntimeException {
      await _cleanupInstall(stagingPath, partPath);
      rethrow;
    } catch (error) {
      await _cleanupInstall(stagingPath, partPath);
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'runtime install failed: $error',
        cause: error,
      );
    }
  }

  Future<void> _installFromStaged(
    AgentRuntimeManifest manifest,
    String stagingPath,
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  ) async {
    _validateManifestSegments(manifest);
    final suffix = _randomSuffix();
    final runtimesDirectory = _toLocalPath(_layout.runtimesDirectory);
    final parentDirectory = _joinLocal(
      runtimesDirectory,
      '${manifest.platform}-${manifest.arch}',
    );
    final targetPath = _toLocalPath(
      _layout.runtimeDirectory(
        manifest.platform,
        manifest.arch,
        manifest.runtimeVersion,
      ),
    );
    try {
      if (await _safeType(stagingPath, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'runtime staging directory is missing: $stagingPath',
        );
      }
      if (await _safeType(targetPath) != FileSystemEntityType.notFound) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'runtime target already exists: ${manifest.runtimeVersion}',
        );
      }
      onProgress?.call(
        const AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.verifyingPayload,
        ),
      );
      final payloadProblem = await _verifyTree(manifest, stagingPath);
      if (payloadProblem != null) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeVerificationFailed,
          'runtime payload verification failed: $payloadProblem',
        );
      }
      await _commitStaging(
        manifest,
        stagingPath,
        parentDirectory,
        targetPath,
        suffix,
        replaceExisting: false,
      );
      onProgress?.call(
        AgentRuntimeInstallProgress(
          phase: AgentRuntimeInstallPhase.completed,
          receivedBytes: manifest.artifact.sizeBytes,
          totalBytes: manifest.artifact.sizeBytes,
        ),
      );
    } on AgentRuntimeException {
      await _deleteDirectoryQuietly(stagingPath);
      rethrow;
    } catch (error) {
      await _deleteDirectoryQuietly(stagingPath);
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'runtime install failed: $error',
        cause: error,
      );
    }
  }

  Future<void> _commitStaging(
    AgentRuntimeManifest manifest,
    String stagingPath,
    String parentDirectory,
    String targetPath,
    String suffix, {
    required bool replaceExisting,
  }) async {
    if (!replaceExisting) {
      if (await _safeType(targetPath) != FileSystemEntityType.notFound) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'runtime target already exists: ${manifest.runtimeVersion}',
        );
      }
      try {
        await Directory(stagingPath).rename(targetPath);
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to move runtime into place: $error',
          cause: error,
        );
      }
      return;
    }

    Directory? previousDirectory;
    final targetType = await _safeType(targetPath);
    if (targetType == FileSystemEntityType.directory) {
      final oldPath = _joinLocal(
        parentDirectory,
        '.old-${manifest.runtimeVersion}-$suffix',
      );
      try {
        await Directory(targetPath).rename(oldPath);
        previousDirectory = Directory(oldPath);
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to move existing runtime aside: $error',
          cause: error,
        );
      }
    } else if (targetType != FileSystemEntityType.notFound) {
      try {
        await File(targetPath).delete();
      } catch (error) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'failed to remove conflicting runtime path: $error',
          cause: error,
        );
      }
    }
    try {
      await Directory(stagingPath).rename(targetPath);
    } catch (error) {
      if (previousDirectory != null) {
        try {
          await previousDirectory.rename(targetPath);
        } catch (_) {
          // 恢复旧目录失败时尽力而为，不掩盖原始安装错误。
        }
      }
      throw AgentRuntimeException(
        AgentHostErrorCode.runtimeInstallFailed,
        'failed to move runtime into place: $error',
        cause: error,
      );
    }
    if (previousDirectory != null) {
      await _deleteDirectoryQuietly(previousDirectory.path);
    }
  }

  void _validateManifestSegments(AgentRuntimeManifest manifest) {
    for (final segment in <String>[
      manifest.platform,
      manifest.arch,
      manifest.runtimeVersion,
    ]) {
      if (segment.isEmpty ||
          segment == '.' ||
          segment == '..' ||
          segment.contains('/') ||
          segment.contains('\\') ||
          segment.contains('\u0000')) {
        throw AgentRuntimeException(
          AgentHostErrorCode.runtimeInstallFailed,
          'unsafe runtime path segment in manifest: "$segment"',
        );
      }
    }
  }

  String _randomSuffix() {
    final time = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final noise = _random.nextInt(1 << 30).toRadixString(36);
    return '$time$noise';
  }
}

Future<String?> _verifyTree(
  AgentRuntimeManifest manifest,
  String root,
) async {
  final checked = <String>{};
  var problem = await _fileMismatch(
    _joinLocal(root, manifest.entry.path),
    expectedSize: manifest.entry.sizeBytes,
    expectedSha256: manifest.entry.sha256,
  );
  if (problem != null) return 'entry: $problem';
  checked.add(manifest.entry.path);

  for (final companion in manifest.companions) {
    problem = await _fileMismatch(
      _joinLocal(root, companion.path),
      expectedSize: companion.sizeBytes,
      expectedSha256: companion.sha256,
    );
    if (problem != null) return 'companion: $problem';
    checked.add(companion.path);
  }

  for (final file in manifest.payload) {
    // entry / companions 已按更严格约束校验过同一路径，跳过重复哈希。
    if (checked.contains(file.path)) continue;
    problem = await _fileMismatch(
      _joinLocal(root, file.path),
      expectedSize: file.sizeBytes,
      expectedSha256: file.sha256,
    );
    if (problem != null) return 'payload: $problem';
    checked.add(file.path);
  }

  final payloadByPath = <String, AgentRuntimePayloadFile>{
    for (final file in manifest.payload) file.path: file,
  };
  for (final licensePath in <String>[
    manifest.licenses.licensePath,
    manifest.licenses.thirdPartyNoticesPath,
  ]) {
    final location = _joinLocal(root, licensePath);
    if (await _safeType(location, followLinks: false) !=
        FileSystemEntityType.file) {
      return 'missing license file: $licensePath';
    }
    // 许可文件若也在 payload 清单中声明了尺寸/哈希，同样必须逐项核对。
    final payloadFile = payloadByPath[licensePath];
    if (payloadFile != null && !checked.contains(licensePath)) {
      problem = await _fileMismatch(
        location,
        expectedSize: payloadFile.sizeBytes,
        expectedSha256: payloadFile.sha256,
      );
      if (problem != null) return 'license: $problem';
      checked.add(licensePath);
    }
  }

  // 解包目录的文件集合必须与清单完全一致：多余文件（如 DLL side-load）、
  // 多余空目录或符号链接一律视为校验失败。
  final expectedFiles = <String>{
    manifest.entry.path,
    for (final companion in manifest.companions) companion.path,
    for (final file in manifest.payload) file.path,
    manifest.licenses.licensePath,
    manifest.licenses.thirdPartyNoticesPath,
  };
  final expectedDirectories = <String>{};
  for (final path in expectedFiles) {
    final segments = path.split('/');
    for (var i = 1; i < segments.length; i++) {
      expectedDirectories.add(segments.sublist(0, i).join('/'));
    }
  }
  final expectedPrefix = root.endsWith('/') || root.endsWith('\\')
      ? root
      : '$root${Platform.pathSeparator}';
  try {
    await for (final entity
        in Directory(root).list(recursive: true, followLinks: false)) {
      final relative = entity.path
          .substring(expectedPrefix.length)
          .replaceAll('\\', '/');
      if (entity is Link) {
        return 'symlink in runtime tree: $relative';
      }
      if (entity is Directory) {
        if (!expectedDirectories.contains(relative)) {
          return 'unexpected directory in runtime tree: $relative';
        }
        continue;
      }
      if (entity is! File) continue;
      if (!expectedFiles.contains(relative)) {
        return 'unexpected file in runtime tree: $relative';
      }
    }
  } catch (error) {
    return 'unreadable runtime tree $root: $error';
  }
  return null;
}

/// 返回不匹配原因；匹配返回 null（IO 异常也转为不匹配原因，不抛）。
Future<String?> _fileMismatch(
  String path, {
  int? expectedSize,
  String? expectedSha256,
}) async {
  try {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      return 'missing file: $path';
    }
    final file = File(path);
    int? length;
    if (expectedSize != null || expectedSha256 != null) {
      length = await file.length();
    }
    if (expectedSize != null && length != expectedSize) {
      return 'size mismatch for $path: expected $expectedSize, got $length';
    }
    if (expectedSha256 != null) {
      // 大文件（如 runtime 主程序）放到独立 isolate 中计算哈希，避免阻塞
      // UI/事件循环；尺寸与 sha256 核对口径不变。
      final actual = length! >= _isolateHashThresholdBytes
          ? await Isolate.run(() => _sha256OfFileSync(path))
          : (await sha256.bind(file.openRead()).first).toString();
      if (actual != expectedSha256) {
        return 'sha256 mismatch for $path: expected $expectedSha256, '
            'got $actual';
      }
    }
    return null;
  } catch (error) {
    return 'unreadable file $path: $error';
  }
}

const int _isolateHashThresholdBytes = 1024 * 1024;

String _sha256OfFileSync(String path) {
  final raf = File(path).openSync();
  try {
    final collector = _DigestCollector();
    final conversion = sha256.startChunkedConversion(collector);
    final buffer = Uint8List(64 * 1024);
    while (true) {
      final read = raf.readIntoSync(buffer);
      if (read <= 0) break;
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
    return digest.toString();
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

Future<FileSystemEntityType> _safeType(
  String path, {
  bool followLinks = true,
}) async {
  try {
    return await FileSystemEntity.type(path, followLinks: followLinks);
  } catch (_) {
    return FileSystemEntityType.notFound;
  }
}

Future<void> _cleanupInstall(String stagingPath, String partPath) async {
  await _deleteDirectoryQuietly(stagingPath);
  await _deleteFileQuietly(partPath);
}

Future<void> _deleteFileQuietly(String path) async {
  try {
    final file = File(path);
    if (await file.exists()) await file.delete();
  } catch (_) {
    // 清理是 best-effort。
  }
}

Future<void> _deleteDirectoryQuietly(String path) async {
  try {
    final directory = Directory(path);
    if (await directory.exists()) await directory.delete(recursive: true);
  } catch (_) {
    // 清理是 best-effort。
  }
}

Future<void> _closeQuietly(IOSink? sink) async {
  if (sink == null) return;
  try {
    await sink.close();
  } catch (_) {
    // 清理是 best-effort。
  }
}

String _toLocalPath(String path) {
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
