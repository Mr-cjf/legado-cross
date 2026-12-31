/// 应用更新下载引擎：Range 断点续传、资产身份化分片缓存、长度与 SHA-256 校验、
/// 取消与超时控制。
///
/// 设计要点：
/// - 分片（`.part`）与元数据（`.part.json`）按资产身份（平台 + 版本 + tag +
///   资产名）命名并缓存；身份变化或长度不符时清理旧分片。
/// - 续传请求以已有分片长度为起点，并携带保存的 `ETag` 作为 `If-Range`。
/// - 206 需满足 `rangeStart == offset` 且 `totalLength == release.sizeBytes` 才追加；
///   200 忽略 Range 时截断重头写；416 且分片长度等于资产大小时直接进入校验；
///   ETag 变化时丢弃旧分片并从头重下。
/// - 建连/响应头等待超时 15s，单次下载总超时 10min；进度按字节数与时间节流。
/// - 显式取消立即中止请求、关闭流并删除分片；断网/超时/协议错误保留分片供续传；
///   长度不符与 SHA-256 校验失败清理分片。
/// - 长度 + SHA-256 全部通过后原子重命名 `.part` 为正式资产文件，安装前由服务层
///   再次调用 [appUpdateFileMatchesRelease] 复验。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'app_update_models.dart';
import 'app_update_transport.dart';

/// 建连/响应头/元数据等调度等待超时。
const Duration appUpdateOpenTimeout = Duration(seconds: 15);

/// 单次下载总超时。
const Duration appUpdateDownloadTimeout = Duration(minutes: 10);

/// 进度回调节流字节阈值。
const int appUpdateProgressChunkBytes = 64 * 1024;

/// 进度回调节流时间间隔（毫秒）。
const int appUpdateProgressIntervalMs = 200;

const String _partSuffix = '.part';
const String _metaSuffix = '.part.json';

/// 资产身份：平台 + 版本（三段号 + build）+ tag + 资产名。
String appUpdateAssetIdentity({
  required AppUpdatePlatform platform,
  required AppRelease release,
  required String assetName,
}) =>
    '${platform.name}|${release.version.version}|'
    '${release.version.build ?? ''}|${release.tag}|$assetName';

String _identityHash(String identity) =>
    sha256.convert(utf8.encode(identity)).toString().substring(0, 16);

String _joinPath(String directory, String name) {
  final separator = Platform.pathSeparator;
  var base = directory;
  while (base.length > 1 &&
      (base.endsWith(separator) ||
          base.endsWith('/') ||
          base.endsWith('\\'))) {
    base = base.substring(0, base.length - 1);
  }
  if (base.isEmpty) return '$separator$name';
  return '$base$separator$name';
}

String _normalizePath(String path) =>
    File(path).absolute.uri.normalizePath().toFilePath();

String _leaseKey(String targetPath) {
  final normalized = _normalizePath(targetPath);
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

String _pathKey(String path) {
  final normalized = _normalizePath(path);
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

final class _DigestSink implements Sink<Digest> {
  String? value;

  @override
  void add(Digest data) {
    value = data.toString();
  }

  @override
  void close() {}
}

/// 把传输层异常映射为面向 UI 的中文 [AppUpdateException]。
AppUpdateException appUpdateDownloadError(Object error) {
  if (error is AppUpdateException) return error;
  if (error is AppUpdateTransportException) {
    if (error.kind == AppUpdateTransportErrorKind.timeout) {
      return const AppUpdateException('下载超时，请稍后重试');
    }
    if (error.kind == AppUpdateTransportErrorKind.network) {
      return const AppUpdateException('下载失败，请检查网络后重试');
    }
  }
  return const AppUpdateException('下载失败，请稍后重试');
}

/// 校验本地文件是否与 [release] 的长度与 SHA-256 完全一致（安装前复验）。
Future<bool> appUpdateFileMatchesRelease(File file, AppRelease release) async {
  try {
    if (!await file.exists()) return false;
    if (await file.length() != release.sizeBytes) return false;
    final digestSink = _DigestSink();
    final hasher = sha256.startChunkedConversion(digestSink);
    await for (final chunk in file.openRead()) {
      hasher.add(chunk);
    }
    hasher.close();
    return digestSink.value == release.sha256;
  } catch (_) {
    return false;
  }
}

final class _ActiveDownload {
  final Completer<void> done = Completer<void>();
  bool cancelled = false;
  bool cleanupPart = false;
  AppUpdateException? error;
  StreamSubscription<List<int>>? subscription;
  AppUpdateRangeResponse? response;

  void fail(AppUpdateException exception, {bool cleanup = false}) {
    error ??= exception;
    if (cleanup) cleanupPart = true;
    if (!done.isCompleted) done.complete();
  }

  void cancel() {
    cancelled = true;
    cleanupPart = true;
    if (!done.isCompleted) done.complete();
  }

  void succeed() {
    if (!done.isCompleted) done.complete();
  }
}

/// 同进程内按真实目标路径互斥的下载租约：同一缓存文件同一时刻只允许一个任务。
final Map<String, Object> _downloadLeases = <String, Object>{};

/// 应用更新下载引擎（每次只承载一个下载任务；取消/超时/续传语义见库文档）。
final class AppUpdateDownloader {
  AppUpdateDownloader({
    AppUpdateTransport? transport,
    Duration openTimeout = appUpdateOpenTimeout,
    Duration downloadTimeout = appUpdateDownloadTimeout,
  }) : _transport = transport ?? HttpAppUpdateTransport(),
       _openTimeout = openTimeout,
       _downloadTimeout = downloadTimeout {
    if (openTimeout <= Duration.zero) {
      throw ArgumentError.value(openTimeout, 'openTimeout', 'must be positive');
    }
    if (downloadTimeout <= Duration.zero) {
      throw ArgumentError.value(
        downloadTimeout,
        'downloadTimeout',
        'must be positive',
      );
    }
  }

  final AppUpdateTransport _transport;
  final Duration _openTimeout;
  final Duration _downloadTimeout;

  _ActiveDownload? _activeDownload;

  /// 是否有下载任务正在进行。
  bool get isDownloading => _activeDownload != null;

  /// 指定目标路径当前是否被同进程任意下载任务持有。
  static bool isLeaseHeld(String targetPath) =>
      _downloadLeases.containsKey(_leaseKey(targetPath));

  /// 下载并校验 [release] 的应用内资产到 `directory/assetName`。
  ///
  /// [onProgress] 汇报已接收字节数与资产总字节数（含续传起点）；失败抛
  /// [AppUpdateException]（中文消息，含 manager 映射所需关键词）。
  Future<File> download({
    required AppUpdatePlatform platform,
    required AppRelease release,
    required Directory directory,
    required String assetName,
    required void Function(int received, int total) onProgress,
  }) async {
    if (_activeDownload != null) {
      throw const AppUpdateException('已有下载任务在进行中');
    }
    final active = _ActiveDownload();
    _activeDownload = active;

    final identity = appUpdateAssetIdentity(
      platform: platform,
      release: release,
      assetName: assetName,
    );
    final identityHash = _identityHash(identity);
    final targetPath = _joinPath(directory.path, assetName);
    final partPath = '$targetPath.$identityHash$_partSuffix';
    final metaPath = '$partPath.json';
    final partFile = File(partPath);
    final metaFile = File(metaPath);

    String? ownedLeaseKey;
    Object? ownedLeaseToken;
    var committed = false;
    Timer? totalTimer;
    StreamSubscription<List<int>>? subscription;
    AppUpdateRangeResponse? response;
    IOSink? sink;

    void reportProgress(int received) {
      try {
        onProgress(received, release.sizeBytes);
      } catch (_) {
        // UI 回调异常不影响下载本身。
      }
    }

    try {
      // 同进程按真实目标路径互斥（覆盖多个服务实例）；未取得租约不触碰分片。
      final leaseKey = _leaseKey(targetPath);
      if (_downloadLeases.containsKey(leaseKey)) {
        throw const AppUpdateException('已有下载任务在进行中');
      }
      final leaseToken = Object();
      _downloadLeases[leaseKey] = leaseToken;
      ownedLeaseKey = leaseKey;
      ownedLeaseToken = leaseToken;

      try {
        await directory.create(recursive: true);
      } catch (_) {
        throw const AppUpdateException('保存安装包失败，请检查存储空间');
      }
      if (active.cancelled) throw const AppUpdateException('下载已取消');

      await _cleanupStaleShards(
        directory,
        keepPaths: <String>{_pathKey(partPath), _pathKey(metaPath)},
      );

      var offset = 0;
      try {
        if (await partFile.exists()) offset = await partFile.length();
      } catch (_) {
        offset = 0;
      }
      var meta = await _readMeta(metaPath, identity);
      var etag = meta.etag;
      if (!meta.valid) {
        await _deleteFile(partFile);
        await _deleteFile(metaFile);
        offset = 0;
        etag = null;
      } else if (offset == 0) {
        // 没有可续传的分片：清理元数据，从零开始。
        await _deleteFile(metaFile);
        etag = null;
      } else if (offset > release.sizeBytes) {
        await _deleteFile(partFile);
        await _deleteFile(metaFile);
        offset = 0;
        etag = null;
      }
      if (active.cancelled) throw const AppUpdateException('下载已取消');
      reportProgress(offset);

      // 单次下载总超时：覆盖建连、跳转与流式写入（校验/重命名在本地完成）。
      totalTimer = Timer(_downloadTimeout, () {
        active.fail(const AppUpdateException('下载超时，请稍后重试'));
        _abortStream(active);
      });

      var needVerifyOnly = false;
      var restarted = false;
      while (true) {
        if (active.cancelled) throw const AppUpdateException('下载已取消');
        final opened = await _openRange(
          uri: release.url,
          start: offset,
          ifRange: offset > 0 ? etag : null,
          active: active,
        );

        if (opened.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
          await _closeQuietly(opened);
          if (offset == release.sizeBytes && await partFile.exists()) {
            needVerifyOnly = true;
            break;
          }
          active.cleanupPart = true;
          throw const AppUpdateException('下载文件大小不符，已取消');
        }

        FileMode mode;
        if (opened.statusCode == HttpStatus.ok) {
          final total = opened.totalLength;
          if (total != null && total != release.sizeBytes) {
            await _closeQuietly(opened);
            active.cleanupPart = true;
            throw const AppUpdateException('下载文件大小不符，已取消');
          }
          // 服务器忽略 Range 或 If-Range 命中失败：截断重头写。
          offset = 0;
          mode = FileMode.write;
          final responseEtag = opened.etag;
          if (responseEtag != null && responseEtag.length <= 256) {
            etag = responseEtag;
          }
          await _deleteFile(partFile);
        } else if (opened.statusCode == HttpStatus.partialContent) {
          if (opened.rangeStart != offset) {
            await _closeQuietly(opened);
            throw const AppUpdateException('下载失败，请稍后重试');
          }
          if (opened.totalLength != release.sizeBytes) {
            await _closeQuietly(opened);
            active.cleanupPart = true;
            throw const AppUpdateException('下载文件大小不符，已取消');
          }
          final responseEtag = opened.etag;
          if (offset > 0 &&
              etag != null &&
              responseEtag != null &&
              responseEtag != etag) {
            // ETag 变化：服务器仍按旧偏移返回分片，丢弃旧分片并从头重下。
            await _closeQuietly(opened);
            await _deleteFile(partFile);
            await _deleteFile(metaFile);
            if (restarted) {
              throw const AppUpdateException('下载失败，请稍后重试');
            }
            restarted = true;
            offset = 0;
            etag = null;
            continue;
          }
          if (responseEtag != null && responseEtag.length <= 256) {
            etag = responseEtag;
          }
          mode = offset > 0 ? FileMode.append : FileMode.write;
        } else {
          await _closeQuietly(opened);
          throw const AppUpdateException('下载失败，请稍后重试');
        }

        // 在流式写入前落盘元数据，保证中断后仍能按身份与 ETag 续传。
        await _writeMeta(
          metaPath,
          identity: identity,
          etag: etag,
          size: release.sizeBytes,
          sha256: release.sha256,
        );
        if (active.cancelled) {
          await _closeQuietly(opened);
          throw const AppUpdateException('下载已取消');
        }

        try {
          sink = partFile.openWrite(mode: mode);
        } catch (_) {
          await _closeQuietly(opened);
          throw const AppUpdateException('保存安装包失败，请检查存储空间');
        }
        response = opened;
        active.response = opened;

        var received = offset;
        var lastReportedBytes = received;
        final stopwatch = Stopwatch()..start();
        var lastReportedMs = 0;
        reportProgress(received);
        subscription = opened.body.listen(
          (chunk) {
            if (active.done.isCompleted) return;
            received += chunk.length;
            if (received > release.sizeBytes) {
              active.fail(
                const AppUpdateException('下载文件大小不符，已取消'),
                cleanup: true,
              );
              _abortStream(active);
              return;
            }
            try {
              sink!.add(chunk);
            } catch (_) {
              active.fail(const AppUpdateException('保存安装包失败，请检查存储空间'));
              _abortStream(active);
              return;
            }
            final nowMs = stopwatch.elapsedMilliseconds;
            if (received - lastReportedBytes >= appUpdateProgressChunkBytes ||
                nowMs - lastReportedMs >= appUpdateProgressIntervalMs) {
              lastReportedBytes = received;
              lastReportedMs = nowMs;
              reportProgress(received);
            }
          },
          onError: (Object _) {
            active.fail(const AppUpdateException('下载失败，请检查网络后重试'));
          },
          onDone: active.succeed,
          cancelOnError: true,
        );
        active.subscription = subscription;

        await active.done.future;
        stopwatch.stop();
        totalTimer?.cancel();
        totalTimer = null;
        final finishedSub = subscription;
        subscription = null;
        active.subscription = null;
        try {
          await finishedSub.cancel();
        } catch (_) {}
        final finishedResponse = response;
        response = null;
        active.response = null;
        try {
          await finishedResponse.close();
        } catch (_) {}

        if (active.cancelled) throw const AppUpdateException('下载已取消');
        final failure = active.error;
        if (failure != null) throw failure;

        final openSink = sink;
        sink = null;
        try {
          await openSink.flush();
          await openSink.close();
        } catch (_) {
          throw const AppUpdateException('保存安装包失败，请检查存储空间');
        }
        if (received != release.sizeBytes) {
          active.cleanupPart = true;
          throw const AppUpdateException('下载文件大小不符，已取消');
        }
        reportProgress(received);
        break;
      }

      // 长度 + SHA-256 校验通过后才原子替换正式资产文件。
      int actualLength;
      try {
        actualLength = await partFile.length();
      } catch (_) {
        actualLength = -1;
      }
      if (!await partFile.exists() || actualLength != release.sizeBytes) {
        active.cleanupPart = true;
        throw const AppUpdateException('下载文件大小不符，已取消');
      }
      if (!needVerifyOnly && active.cancelled) {
        throw const AppUpdateException('下载已取消');
      }
      if (!await appUpdateFileMatchesRelease(partFile, release)) {
        active.cleanupPart = true;
        throw const AppUpdateException('安装包校验失败，请重新下载');
      }
      if (active.cancelled) throw const AppUpdateException('下载已取消');

      final target = File(targetPath);
      try {
        try {
          await partFile.rename(targetPath);
        } on FileSystemException {
          if (!await target.exists()) rethrow;
          await target.delete();
          await partFile.rename(targetPath);
        }
      } catch (_) {
        throw const AppUpdateException('保存安装包失败，请检查存储空间');
      }
      committed = true;
      await _deleteFile(metaFile);
      reportProgress(release.sizeBytes);
      return target;
    } finally {
      totalTimer?.cancel();
      final unfinishedSub = subscription ?? active.subscription;
      active.subscription = null;
      if (unfinishedSub != null) {
        try {
          await unfinishedSub.cancel();
        } catch (_) {}
      }
      final pendingResponse = response ?? active.response;
      active.response = null;
      if (pendingResponse != null) {
        try {
          await pendingResponse.close();
        } catch (_) {}
      }
      final openSink = sink;
      sink = null;
      if (openSink != null) {
        try {
          await openSink.flush();
        } catch (_) {}
        try {
          await openSink.close();
        } catch (_) {}
      }
      final leaseKey = ownedLeaseKey;
      final leaseToken = ownedLeaseToken;
      if (leaseKey != null &&
          leaseToken != null &&
          identical(_downloadLeases[leaseKey], leaseToken)) {
        if (!committed && (active.cancelled || active.cleanupPart)) {
          await _deleteFile(partFile);
          await _deleteFile(metaFile);
        }
        _downloadLeases.remove(leaseKey);
      }
      if (identical(_activeDownload, active)) _activeDownload = null;
    }
  }

  /// 取消正在进行的下载：中止请求、关闭流并删除分片；无下载进行时为空操作。
  void cancelDownload() {
    final active = _activeDownload;
    if (active == null) return;
    active.cancel();
    _abortStream(active);
  }

  Future<AppUpdateRangeResponse> _openRange({
    required Uri uri,
    required int start,
    required String? ifRange,
    required _ActiveDownload active,
  }) async {
    final openResult = Completer<AppUpdateRangeResponse>();
    var handedOff = false;
    var abandoned = false;
    void closeLate(AppUpdateRangeResponse late) {
      unawaited(late.close().then<void>((_) {}, onError: (Object _) {}));
    }

    final openTimer = Timer(_openTimeout, () {
      active.fail(const AppUpdateException('下载超时，请稍后重试'));
    });

    Future<AppUpdateRangeResponse> future;
    try {
      future = _transport.openDownloadRange(uri, start: start, ifRange: ifRange);
    } catch (error) {
      openTimer.cancel();
      throw appUpdateDownloadError(error);
    }
    unawaited(
      future.then<void>(
        (late) {
          if (handedOff || abandoned || active.done.isCompleted) {
            closeLate(late);
            return;
          }
          handedOff = true;
          openResult.complete(late);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (handedOff || abandoned || active.done.isCompleted) return;
          handedOff = true;
          openResult.completeError(appUpdateDownloadError(error), stackTrace);
        },
      ),
    );

    try {
      final resolved = await Future.any<AppUpdateRangeResponse?>(
        <Future<AppUpdateRangeResponse?>>[
          openResult.future,
          active.done.future.then<AppUpdateRangeResponse?>((_) => null),
        ],
      );
      if (resolved == null) {
        abandoned = true;
        if (active.cancelled) throw const AppUpdateException('下载已取消');
        throw active.error ?? const AppUpdateException('下载失败，请稍后重试');
      }
      if (active.cancelled) {
        abandoned = true;
        closeLate(resolved);
        throw const AppUpdateException('下载已取消');
      }
      final failure = active.error;
      if (failure != null) {
        abandoned = true;
        closeLate(resolved);
        throw failure;
      }
      return resolved;
    } on AppUpdateException {
      abandoned = true;
      rethrow;
    } catch (error) {
      abandoned = true;
      if (active.cancelled) throw const AppUpdateException('下载已取消');
      final failure = active.error;
      if (failure != null) throw failure;
      throw appUpdateDownloadError(error);
    } finally {
      openTimer.cancel();
    }
  }

  void _abortStream(_ActiveDownload active) {
    final sub = active.subscription;
    active.subscription = null;
    if (sub != null) {
      unawaited(sub.cancel().then<void>((_) {}, onError: (Object _) {}));
    }
    final resp = active.response;
    active.response = null;
    if (resp != null) {
      unawaited(resp.close().then<void>((_) {}, onError: (Object _) {}));
    }
  }
}

Future<void> _closeQuietly(AppUpdateRangeResponse response) async {
  try {
    await response.close();
  } catch (_) {}
}

Future<void> _deleteFile(File file) async {
  try {
    if (await file.exists()) await file.delete();
  } catch (_) {}
}

Future<void> _cleanupStaleShards(
  Directory directory, {
  required Set<String> keepPaths,
}) async {
  try {
    if (!await directory.exists()) return;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final path = entity.path;
      if (!path.endsWith(_partSuffix) && !path.endsWith(_metaSuffix)) continue;
      if (keepPaths.contains(_pathKey(path))) continue;
      try {
        await entity.delete();
      } catch (_) {}
    }
  } catch (_) {}
}

Future<({bool valid, String? etag})> _readMeta(
  String metaPath,
  String identity,
) async {
  try {
    final file = File(metaPath);
    if (!await file.exists()) return (valid: false, etag: null);
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) return (valid: false, etag: null);
    if (decoded['identity'] != identity) return (valid: false, etag: null);
    final etagRaw = decoded['etag'];
    String? etag;
    if (etagRaw is String && etagRaw.isNotEmpty && etagRaw.length <= 256) {
      etag = etagRaw;
    }
    return (valid: true, etag: etag);
  } catch (_) {
    return (valid: false, etag: null);
  }
}

Future<void> _writeMeta(
  String metaPath, {
  required String identity,
  required String? etag,
  required int size,
  required String sha256,
}) async {
  try {
    final file = File(metaPath);
    final parent = file.parent;
    if (!await parent.exists()) await parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode(<String, Object?>{
        'identity': identity,
        'etag': etag,
        'size': size,
        'sha256': sha256,
      }),
      flush: true,
    );
  } catch (_) {
    // 元数据写入失败只影响续传效率，不阻断下载。
  }
}
