/// 应用更新生产实现：Android（应用内下载校验 + 系统安装器）与
/// Windows（打开官方 ZIP 下载页）。
///
/// 平台原生能力通过 MethodChannel `legado/app_update` 调用；所有面向 UI 的
/// 错误均转换为简明中文 [AppUpdateException]，不暴露原始异常、本地路径或
/// 原始平台消息。构造时不联网、不访问磁盘。
library;

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_update_catalog.dart';
import 'app_update_models.dart';
import 'app_update_transport.dart';

const MethodChannel _channel = MethodChannel('legado/app_update');
const String _updateDirName = 'app_updates';
const int _progressChunkBytes = 64 * 1024;
const int _progressIntervalMs = 200;

/// 读取当前应用版本（`currentVersion` 无参）。
Future<AppVersion> _readCurrentVersion() async {
  Object? raw;
  try {
    raw = await _channel.invokeMethod<Object?>('currentVersion');
  } on PlatformException {
    throw const AppUpdateException('无法读取当前版本信息');
  } on MissingPluginException {
    throw const AppUpdateException('无法读取当前版本信息');
  }
  if (raw is Map) {
    final version = raw['version'];
    final build = raw['build'];
    if (version is String &&
        isValidAppVersionTriple(version) &&
        build is int &&
        build >= 0) {
      return AppVersion(version, build);
    }
  }
  throw const AppUpdateException('无法读取当前版本信息');
}

String _platformErrorMessage(String code, String fallback) {
  switch (code) {
    case 'versionMismatch':
      return '更新版本校验失败，请重新下载';
    case 'hashMismatch':
      return '安装包校验失败，请重新下载';
    case 'signatureMismatch':
      return '安装包签名不一致，无法覆盖安装';
    case 'invalidPackage':
      return '安装包无效，请重新下载';
    case 'settingsUnavailable':
      return '无法打开安装权限设置，请稍后重试';
    case 'downloadUnavailable':
      return '无法打开下载页面，请稍后重试';
    case 'installerUnavailable':
    default:
      return fallback;
  }
}

void _validateRelease(AppRelease release, AppUpdatePlatform platform) {
  final assetName = platform == AppUpdatePlatform.android
      ? appUpdateAndroidAssetName
      : appUpdateWindowsAssetName;
  final build = release.version.build;
  if (!isValidAppVersionTriple(release.version.version) ||
      (build != null && build <= 0) ||
      !isLowerHexSha256(release.sha256) ||
      release.sizeBytes <= 0 ||
      release.sizeBytes > appUpdateMaxAssetSizeBytes ||
      !isOfficialAppUpdateAssetUri(release.url, release.tag, assetName)) {
    throw const AppUpdateException('更新包信息无效');
  }
}

final class _DigestSink implements Sink<Digest> {
  String? _value;

  String? get value => _value;

  @override
  void add(Digest data) {
    _value = data.toString();
  }

  @override
  void close() {}
}

final class _ActiveAndroidDownload {
  final Completer<void> done = Completer<void>();
  bool cancelled = false;
  AppUpdateException? error;
  StreamSubscription<List<int>>? subscription;
  AppUpdateDownloadResponse? response;

  void fail(AppUpdateException exception) {
    error ??= exception;
    _finish();
  }

  void cancel() {
    cancelled = true;
    _finish();
  }

  void succeed() => _finish();

  void _finish() {
    if (!done.isCompleted) done.complete();
  }
}

Future<bool> _apkMatchesRelease(File apk, AppRelease release) async {
  try {
    if (!await apk.exists()) return false;
    if (await apk.length() != release.sizeBytes) return false;
    final digestSink = _DigestSink();
    final hasher = sha256.startChunkedConversion(digestSink);
    await for (final chunk in apk.openRead()) {
      hasher.add(chunk);
    }
    hasher.close();
    return digestSink.value == release.sha256;
  } catch (_) {
    return false;
  }
}

/// 同进程内按真实安装包目标路径互斥的下载租约：同一缓存文件同一时刻只允许
/// 一个任务持有；只有租约持有者才能创建和清理对应的 `.part`。
final Map<String, Object> _downloadLeases = <String, Object>{};

String _downloadLeaseKey(String targetPath) {
  final normalized = File(targetPath).absolute.uri.normalizePath().toFilePath();
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

/// Android 生产实现：应用内下载 `.part` → 长度与 SHA-256 校验 → 原子替换。
///
/// 同一目标缓存文件同一时刻仅允许一个下载任务；失败/取消/超时清理自己的 `.part`。
final class AndroidAppUpdateService implements AppUpdateService {
  AndroidAppUpdateService({
    AppUpdateTransport? transport,
    Future<Directory> Function()? temporaryDirectoryProvider,
    Duration downloadTimeout = const Duration(minutes: 10),
  }) : _transport = transport ?? HttpAppUpdateTransport(),
       _temporaryDirectoryProvider =
           temporaryDirectoryProvider ?? getTemporaryDirectory,
       _downloadTimeout = downloadTimeout {
    if (downloadTimeout <= Duration.zero) {
      throw ArgumentError.value(
        downloadTimeout,
        'downloadTimeout',
        'must be positive',
      );
    }
  }

  final AppUpdateTransport _transport;
  final Future<Directory> Function() _temporaryDirectoryProvider;
  final Duration _downloadTimeout;
  late final AppUpdateCatalog _catalog = AppUpdateCatalog(
    platform: AppUpdatePlatform.android,
    transport: _transport,
  );

  _ActiveAndroidDownload? _activeDownload;

  @override
  AppUpdatePlatform get platform => AppUpdatePlatform.android;

  @override
  Future<AppVersion> currentVersion() => _readCurrentVersion();

  @override
  Future<AppRelease?> check(AppVersion current) => _catalog.check(current);

  @override
  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {
    _validateRelease(release, AppUpdatePlatform.android);
    if (_activeDownload != null) {
      throw const AppUpdateException('已有下载任务在进行中');
    }
    final active = _ActiveAndroidDownload();
    _activeDownload = active;
    StreamSubscription<List<int>>? subscription;
    AppUpdateDownloadResponse? response;
    IOSink? sink;
    Timer? timeoutTimer;
    String? partPath;
    String? ownedLeaseKey;
    Object? ownedLeaseToken;
    var committed = false;
    try {
      Directory tempDir;
      try {
        tempDir = await _temporaryDirectoryProvider();
      } catch (_) {
        throw const AppUpdateException('无法获取临时目录，无法下载更新');
      }
      if (active.cancelled) throw const AppUpdateException('下载已取消');
      final updateDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}$_updateDirName',
      );
      final targetPath =
          '${updateDir.path}${Platform.pathSeparator}$appUpdateAndroidAssetName';
      partPath = '$targetPath.part';
      // 同进程内按真实目标路径互斥（覆盖多个服务实例）；未取得租约不触碰 .part。
      final leaseKey = _downloadLeaseKey(targetPath);
      if (_downloadLeases.containsKey(leaseKey)) {
        throw const AppUpdateException('已有下载任务在进行中');
      }
      final leaseToken = Object();
      _downloadLeases[leaseKey] = leaseToken;
      ownedLeaseKey = leaseKey;
      ownedLeaseToken = leaseToken;
      try {
        await updateDir.create(recursive: true);
      } catch (_) {
        throw const AppUpdateException('保存安装包失败，请检查存储空间');
      }
      if (active.cancelled) throw const AppUpdateException('下载已取消');

      void abortStream() {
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

      // 等待建连/跳转时，取消或超时会通过 active.done 立即结束等待，不阻塞重试；
      // 迟到的响应在回调里直接释放，迟到的错误被忽略，且不触碰下一次任务状态。
      final openResult = Completer<AppUpdateDownloadResponse>();
      var openHandedOff = false;
      var openAbandoned = false;
      void closeLateResponse(AppUpdateDownloadResponse late) {
        unawaited(late.close().then<void>((_) {}, onError: (Object _) {}));
      }

      AppUpdateException mapOpenFailure(Object error) {
        if (error is AppUpdateTransportException) {
          if (error.kind == AppUpdateTransportErrorKind.timeout) {
            return const AppUpdateException('下载超时，请稍后重试');
          }
          if (error.kind == AppUpdateTransportErrorKind.network) {
            return const AppUpdateException('下载失败，请检查网络后重试');
          }
          return const AppUpdateException('下载失败，请稍后重试');
        }
        if (error is AppUpdateException) return error;
        return const AppUpdateException('下载失败，请稍后重试');
      }

      unawaited(
        _transport
            .openDownload(release.url)
            .then<void>(
              (late) {
                // active.done 已先完成（取消/超时）时 Future.any 已选定 null，
                // 即使回调先于等待方恢复执行也必须释放迟到响应。
                if (openHandedOff || openAbandoned || active.done.isCompleted) {
                  closeLateResponse(late);
                  return;
                }
                openHandedOff = true;
                openResult.complete(late);
              },
              onError: (Object error, StackTrace stackTrace) {
                if (openHandedOff || openAbandoned || active.done.isCompleted) {
                  return;
                }
                openHandedOff = true;
                openResult.completeError(mapOpenFailure(error), stackTrace);
              },
            ),
      );

      // 超时覆盖建连、跳转与流式下载全过程。
      timeoutTimer = Timer(_downloadTimeout, () {
        active.fail(const AppUpdateException('下载超时，请稍后重试'));
        abortStream();
      });

      AppUpdateDownloadResponse? resolvedOpen;
      try {
        resolvedOpen = await Future.any<AppUpdateDownloadResponse?>(
          <Future<AppUpdateDownloadResponse?>>[
            openResult.future,
            active.done.future.then<AppUpdateDownloadResponse?>((_) => null),
          ],
        );
      } catch (error) {
        openAbandoned = true;
        if (active.cancelled) throw const AppUpdateException('下载已取消');
        final failure =
            active.error ??
            (error is AppUpdateException
                ? error
                : const AppUpdateException('下载失败，请稍后重试'));
        throw failure;
      }
      if (resolvedOpen == null) {
        // 取消或超时先到：立即结束等待，迟到结果由回调释放。
        openAbandoned = true;
        if (active.cancelled) throw const AppUpdateException('下载已取消');
        throw active.error ?? const AppUpdateException('下载失败，请稍后重试');
      }
      final AppUpdateDownloadResponse opened = resolvedOpen;
      response = opened;
      active.response = opened;
      if (active.cancelled) throw const AppUpdateException('下载已取消');
      final openTimeout = active.error;
      if (openTimeout != null) throw openTimeout;
      if (opened.statusCode != HttpStatus.ok) {
        throw const AppUpdateException('下载失败，请稍后重试');
      }
      final declaredLength = opened.contentLength;
      if (declaredLength != null && declaredLength != release.sizeBytes) {
        throw const AppUpdateException('下载文件大小不符，已取消');
      }
      final partFile = File(partPath);
      try {
        sink = partFile.openWrite();
      } catch (_) {
        throw const AppUpdateException('保存安装包失败，请检查存储空间');
      }
      final digestSink = _DigestSink();
      final hasher = sha256.startChunkedConversion(digestSink);
      var hasherClosed = false;
      var received = 0;
      var lastReportedBytes = 0;
      final stopwatch = Stopwatch()..start();
      var lastReportedMs = 0;
      void reportProgress(int value) {
        try {
          onProgress(value, release.sizeBytes);
        } catch (_) {
          // UI 回调异常不影响下载本身。
        }
      }

      reportProgress(0);
      subscription = opened.body.listen(
        (chunk) {
          if (active.done.isCompleted) return;
          received += chunk.length;
          if (received > release.sizeBytes) {
            active.fail(const AppUpdateException('下载文件大小不符，已取消'));
            abortStream();
            return;
          }
          try {
            sink!.add(chunk);
          } catch (_) {
            active.fail(const AppUpdateException('保存安装包失败，请检查存储空间'));
            abortStream();
            return;
          }
          if (!hasherClosed) hasher.add(chunk);
          final nowMs = stopwatch.elapsedMilliseconds;
          if (received - lastReportedBytes >= _progressChunkBytes ||
              nowMs - lastReportedMs >= _progressIntervalMs) {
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
      timeoutTimer.cancel();
      timeoutTimer = null;
      final finishedSub = subscription;
      subscription = null;
      active.subscription = null;
      try {
        await finishedSub.cancel();
      } catch (_) {}

      if (active.cancelled) throw const AppUpdateException('下载已取消');
      final failure = active.error;
      if (failure != null) throw failure;

      try {
        await sink.flush();
        await sink.close();
        sink = null;
      } catch (_) {
        throw const AppUpdateException('保存安装包失败，请检查存储空间');
      }
      hasher.close();
      hasherClosed = true;
      if (received != release.sizeBytes) {
        throw const AppUpdateException('下载文件大小不符，已取消');
      }
      if (digestSink.value != release.sha256) {
        throw const AppUpdateException('安装包校验失败，请重新下载');
      }
      if (active.cancelled) throw const AppUpdateException('下载已取消');

      // 只有长度与 SHA-256 全部通过后才替换正式安装包。
      // 优先直接 rename：POSIX（Android）上是原子替换，旧缓存即使已被系统
      // 安装器校验流程设为只读也能成功替换；rename 无法覆盖时再删除旧缓存重试。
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
      reportProgress(received);
    } finally {
      timeoutTimer?.cancel();
      final unfinishedSub = subscription;
      if (unfinishedSub != null) {
        try {
          await unfinishedSub.cancel();
        } catch (_) {}
      }
      final activeResponse = response;
      if (activeResponse != null) {
        try {
          await activeResponse.close();
        } catch (_) {}
      }
      final openSink = sink;
      if (openSink != null) {
        try {
          await openSink.flush();
        } catch (_) {}
        try {
          await openSink.close();
        } catch (_) {}
      }
      // 只有取得租约的任务才能清理 .part，避免误删其它实例的临时文件。
      final leaseKey = ownedLeaseKey;
      final leaseToken = ownedLeaseToken;
      if (leaseKey != null &&
          leaseToken != null &&
          identical(_downloadLeases[leaseKey], leaseToken)) {
        if (!committed && partPath != null) {
          try {
            final part = File(partPath);
            if (await part.exists()) await part.delete();
          } catch (_) {}
        }
        _downloadLeases.remove(leaseKey);
      }
      if (identical(_activeDownload, active)) _activeDownload = null;
    }
  }

  @override
  void cancelDownload() {
    final active = _activeDownload;
    if (active == null) return;
    active.cancel();
    final sub = active.subscription;
    active.subscription = null;
    if (sub != null) {
      unawaited(sub.cancel().then<void>((_) {}, onError: (Object _) {}));
    }
    final response = active.response;
    active.response = null;
    if (response != null) {
      unawaited(response.close().then<void>((_) {}, onError: (Object _) {}));
    }
  }

  @override
  Future<AppInstallStatus> install(AppRelease release) async {
    _validateRelease(release, AppUpdatePlatform.android);
    if (_activeDownload != null) {
      throw const AppUpdateException('请等待下载完成后再安装');
    }
    Directory tempDir;
    try {
      tempDir = await _temporaryDirectoryProvider();
    } catch (_) {
      throw const AppUpdateException('无法获取临时目录，无法安装更新');
    }
    final apk = File(
      '${tempDir.path}${Platform.pathSeparator}$_updateDirName'
      '${Platform.pathSeparator}$appUpdateAndroidAssetName',
    );
    bool exists;
    try {
      exists = await apk.exists();
    } catch (_) {
      exists = false;
    }
    if (!exists) {
      throw const AppUpdateException('尚未下载安装包，请先下载更新');
    }
    if (!await _apkMatchesRelease(apk, release)) {
      throw const AppUpdateException('安装包校验失败，请重新下载');
    }
    Object? result;
    try {
      result = await _channel.invokeMethod<Object?>(
        'installApk',
        <String, Object?>{
          'version': release.version.version,
          'build': release.version.build,
          'sha256': release.sha256,
        },
      );
    } on PlatformException catch (error) {
      throw AppUpdateException(
        _platformErrorMessage(error.code, '无法打开系统安装器，请稍后重试'),
      );
    } on MissingPluginException {
      throw const AppUpdateException('无法打开系统安装器，请稍后重试');
    }
    if (result == 'permissionRequired') {
      return AppInstallStatus.permissionRequired;
    }
    if (result == 'installerOpened') {
      return AppInstallStatus.installerOpened;
    }
    throw const AppUpdateException('无法打开系统安装器，请稍后重试');
  }

  @override
  Future<void> openInstallSettings() async {
    try {
      await _channel.invokeMethod<void>('openInstallSettings');
    } on PlatformException catch (error) {
      throw AppUpdateException(
        _platformErrorMessage(error.code, '无法打开安装权限设置，请稍后重试'),
      );
    } on MissingPluginException {
      throw const AppUpdateException('无法打开安装权限设置，请稍后重试');
    }
  }

  @override
  Future<void> openDownload(AppRelease release) async {
    throw const AppUpdateException('当前平台不支持打开下载页面');
  }
}

/// Windows 生产实现：只打开官方 ZIP 下载页，不在应用内下载。
final class WindowsAppUpdateService implements AppUpdateService {
  WindowsAppUpdateService({AppUpdateTransport? transport})
    : _transport = transport ?? HttpAppUpdateTransport();

  final AppUpdateTransport _transport;
  late final AppUpdateCatalog _catalog = AppUpdateCatalog(
    platform: AppUpdatePlatform.windows,
    transport: _transport,
  );

  @override
  AppUpdatePlatform get platform => AppUpdatePlatform.windows;

  @override
  Future<AppVersion> currentVersion() => _readCurrentVersion();

  @override
  Future<AppRelease?> check(AppVersion current) => _catalog.check(current);

  @override
  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {
    throw const AppUpdateException('Windows 版本请打开官方下载页面获取更新');
  }

  @override
  void cancelDownload() {}

  @override
  Future<AppInstallStatus> install(AppRelease release) async {
    await openDownload(release);
    return AppInstallStatus.installerOpened;
  }

  @override
  Future<void> openInstallSettings() async {
    throw const AppUpdateException('当前平台不支持安装权限设置');
  }

  @override
  Future<void> openDownload(AppRelease release) async {
    _validateRelease(release, AppUpdatePlatform.windows);
    try {
      await _channel.invokeMethod<void>('openDownload', <String, Object?>{
        'url': release.url.toString(),
      });
    } on PlatformException catch (error) {
      throw AppUpdateException(
        _platformErrorMessage(error.code, '无法打开下载页面，请稍后重试'),
      );
    } on MissingPluginException {
      throw const AppUpdateException('无法打开下载页面，请稍后重试');
    }
  }
}
