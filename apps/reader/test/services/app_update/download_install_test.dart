import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';

import 'app_update_test_support.dart';

const MethodChannel updateChannel = MethodChannel('legado/app_update');

Matcher throwsUpdate(String message) => throwsA(
  isA<AppUpdateException>().having((error) => error.message, 'message', message),
);

TestDefaultBinaryMessenger get messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

String _sep() => Platform.pathSeparator;

String _join(String dir, String name) {
  var base = dir;
  final separator = _sep();
  while (base.length > 1 &&
      (base.endsWith(separator) ||
          base.endsWith('/') ||
          base.endsWith('\\'))) {
    base = base.substring(0, base.length - 1);
  }
  return '$base$separator$name';
}

List<File> partFilesIn(Directory directory) {
  if (!directory.existsSync()) return const <File>[];
  return directory
      .listSync()
      .whereType<File>()
      .where((file) => file.path.endsWith('.part'))
      .toList(growable: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory downloadDir;
  late List<MethodCall> channelCalls;
  late Future<Object?> Function(MethodCall call) channelHandler;

  Directory subDir(String name) => Directory(_join(tempDir.path, name));

  File targetFor(Directory dir, String assetName) =>
      File(_join(dir.path, assetName));

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('legado_app_update_test_');
    downloadDir = subDir('app_updates');
    channelCalls = <MethodCall>[];
    channelHandler = (_) async => null;
    messenger.setMockMethodCallHandler(updateChannel, (call) async {
      channelCalls.add(call);
      return channelHandler(call);
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(updateChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<File> runDownload(
    AppUpdateDownloader downloader,
    AppRelease release, {
    Directory? directory,
    String? assetName,
    void Function(int received, int total)? onProgress,
  }) => downloader.download(
    platform: AppUpdatePlatform.android,
    release: release,
    directory: directory ?? downloadDir,
    assetName: assetName ?? androidAsset,
    onProgress: onProgress ?? (_, _) {},
  );

  /// 首轮下载：响应推入前 [firstBytes] 字节后因断网中断，留下可续传分片。
  Future<ManualRangeResponse> leavePartialShard(
    AppUpdateDownloader downloader,
    ScriptedTransport transport,
    AppRelease release,
    List<int> payload, {
    required int firstBytes,
    String etag = 'W/"v1"',
    Directory? directory,
  }) async {
    final manual = ManualRangeResponse(
      statusCode: 206,
      rangeStart: 0,
      rangeEnd: payload.length - 1,
      totalLength: payload.length,
      etag: etag,
    );
    transport.rangeDownload = (uri, start, ifRange) async => manual;
    final dir = directory ?? downloadDir;
    final future = runDownload(downloader, release, directory: dir);
    await waitUntil(
      () => transport.rangeDownloadCalls.isNotEmpty,
      reason: '等待首次 Range 请求',
    );
    manual.add(payload.sublist(0, firstBytes));
    await waitUntil(
      () =>
          partFilesIn(dir).isNotEmpty &&
          partFilesIn(dir).first.lengthSync() == firstBytes,
      reason: '等待分片写入磁盘',
    );
    manual.addError(const SocketException('connection reset'));
    await expectLater(future, throwsUpdate('下载失败，请检查网络后重试'));
    return manual;
  }

  group('下载引擎 · 续传与响应语义', () {
    test('默认超时常量：建连/元数据 15s、单次下载 10min', () {
      expect(appUpdateOpenTimeout, const Duration(seconds: 15));
      expect(appUpdateDownloadTimeout, const Duration(minutes: 10));
    });

    test('206 续传：以下片长度与保存的 ETag 作为起点，追加后校验并原子落盘', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-resume-0123');
      const offset = 8;
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      final downloader = AppUpdateDownloader(transport: transport);

      await leavePartialShard(
        downloader,
        transport,
        release,
        payload,
        firstBytes: offset,
      );
      expect(partFilesIn(downloadDir), hasLength(1));
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);

      transport.rangeDownload = (uri, start, ifRange) async =>
          range206For(payload, start: start, etag: 'W/"v1"');
      final progress = <(int, int)>[];
      await runDownload(
        downloader,
        release,
        onProgress: (received, total) => progress.add((received, total)),
      );

      expect(transport.rangeDownloadCalls, hasLength(2));
      final resumeCall = transport.rangeDownloadCalls.last;
      expect(resumeCall.start, offset);
      expect(resumeCall.ifRange, 'W/"v1"');
      expect(resumeCall.uri, release.url);
      expect(progress.first, (offset, payload.length));
      expect(progress.last, (payload.length, payload.length));
      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payload);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('200 重下：服务器忽略 Range 时截断重头写并替换旧分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-200-rewrite');
      const offset = 6;
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      final downloader = AppUpdateDownloader(transport: transport);

      await leavePartialShard(
        downloader,
        transport,
        release,
        payload,
        firstBytes: offset,
      );

      transport.rangeDownload = (uri, start, ifRange) async =>
          range200For(payload, etag: 'W/"v2"');
      await runDownload(downloader, release);

      expect(transport.rangeDownloadCalls.last.start, offset);
      expect(transport.rangeDownloadCalls.last.ifRange, 'W/"v1"');
      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payload);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('416：分片长度等于资产大小时直接校验并完成', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-416-full');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      final downloader = AppUpdateDownloader(transport: transport);

      // 首轮：完整收到所有字节后流出错，分片达到完整长度但未完成。
      final manual = ManualRangeResponse(
        statusCode: 206,
        rangeStart: 0,
        rangeEnd: payload.length - 1,
        totalLength: payload.length,
        etag: 'W/"v1"',
      );
      transport.rangeDownload = (uri, start, ifRange) async => manual;
      final first = runDownload(downloader, release);
      await waitUntil(
        () => transport.rangeDownloadCalls.isNotEmpty,
        reason: '等待首次请求',
      );
      manual.add(payload);
      await waitUntil(
        () =>
            partFilesIn(downloadDir).isNotEmpty &&
            partFilesIn(downloadDir).first.lengthSync() == payload.length,
        reason: '分片应达到完整长度',
      );
      manual.addError(const SocketException('reset after body'));
      await expectLater(first, throwsUpdate('下载失败，请检查网络后重试'));
      expect(partFilesIn(downloadDir), hasLength(1));
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);

      late TestRangeResponse notSatisfiable;
      transport.rangeDownload = (uri, start, ifRange) async {
        notSatisfiable = range416For(totalLength: payload.length);
        return notSatisfiable;
      };
      await runDownload(downloader, release);

      expect(transport.rangeDownloadCalls.last.start, payload.length);
      expect(transport.rangeDownloadCalls.last.ifRange, 'W/"v1"');
      expect(notSatisfiable.closeCalls, 1);
      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payload);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('416：分片长度不足时拒绝并清理分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-416-reject');
      const offset = 5;
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      final downloader = AppUpdateDownloader(transport: transport);

      await leavePartialShard(
        downloader,
        transport,
        release,
        payload,
        firstBytes: offset,
      );

      late TestRangeResponse notSatisfiable;
      transport.rangeDownload = (uri, start, ifRange) async {
        notSatisfiable = range416For(totalLength: payload.length);
        return notSatisfiable;
      };
      await expectLater(
        runDownload(downloader, release),
        throwsUpdate('下载文件大小不符，已取消'),
      );
      expect(transport.rangeDownloadCalls.last.start, offset);
      expect(notSatisfiable.closeCalls, 1);
      expect(partFilesIn(downloadDir), isEmpty);
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);
    });

    test('ETag 变化：丢弃旧分片并从零重新请求', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-etag-change');
      const offset = 7;
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      final downloader = AppUpdateDownloader(transport: transport);

      await leavePartialShard(
        downloader,
        transport,
        release,
        payload,
        firstBytes: offset,
        etag: 'W/"v1"',
      );

      transport.rangeDownload = (uri, start, ifRange) async {
        if (start == 0) {
          return range206For(payload, start: 0, etag: 'W/"v2"');
        }
        return TestRangeResponse(
          statusCode: 206,
          contentRange: 'bytes $start-${payload.length - 1}/${payload.length}',
          rangeStart: start,
          rangeEnd: payload.length - 1,
          totalLength: payload.length,
          etag: 'W/"v2"',
          body: chunkedBytes(payload.sublist(start)),
        );
      };
      await runDownload(downloader, release);

      expect(transport.rangeDownloadCalls, hasLength(3));
      expect(transport.rangeDownloadCalls[1].start, offset);
      expect(transport.rangeDownloadCalls[1].ifRange, 'W/"v1"');
      expect(transport.rangeDownloadCalls[2].start, 0);
      expect(transport.rangeDownloadCalls[2].ifRange, isNull);
      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payload);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('206 的 rangeStart 与请求偏移不符：协议错误且不写入分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-bad-range');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      late TestRangeResponse response;
      transport.rangeDownload = (uri, start, ifRange) async {
        response = TestRangeResponse(
          statusCode: 206,
          contentRange: 'bytes 4-${payload.length - 1}/${payload.length}',
          rangeStart: 4,
          rangeEnd: payload.length - 1,
          totalLength: payload.length,
          etag: 'W/"v1"',
          body: Stream<List<int>>.value(payload.sublist(4)),
        );
        return response;
      };
      final downloader = AppUpdateDownloader(transport: transport);

      await expectLater(
        runDownload(downloader, release),
        throwsUpdate('下载失败，请稍后重试'),
      );
      expect(response.closeCalls, 1);
      expect(partFilesIn(downloadDir), isEmpty);
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);
    });

    test('206 的 totalLength 与 release 大小不符：拒绝并清理分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-bad-total');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      late TestRangeResponse response;
      transport.rangeDownload = (uri, start, ifRange) async {
        response = TestRangeResponse(
          statusCode: 206,
          contentRange: 'bytes 0-${payload.length - 1}/${payload.length + 1}',
          rangeStart: 0,
          rangeEnd: payload.length - 1,
          totalLength: payload.length + 1,
          etag: 'W/"v1"',
          body: Stream<List<int>>.value(payload),
        );
        return response;
      };
      final downloader = AppUpdateDownloader(transport: transport);

      await expectLater(
        runDownload(downloader, release),
        throwsUpdate('下载文件大小不符，已取消'),
      );
      expect(response.closeCalls, 1);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('200 的 contentLength 与 release 大小不符：拒绝且不产生分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-200-bad-len');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      late TestRangeResponse response;
      transport.rangeDownload = (uri, start, ifRange) async {
        response = range200For(payload, contentLength: payload.length + 1);
        return response;
      };
      final downloader = AppUpdateDownloader(transport: transport);

      await expectLater(
        runDownload(downloader, release),
        throwsUpdate('下载文件大小不符，已取消'),
      );
      expect(response.closeCalls, 1);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('响应体超出声明长度：中途报错并清理分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-overflow');
      final release = androidReleaseFor(payload);
      final manual = ManualRangeResponse(
        statusCode: 206,
        rangeStart: 0,
        rangeEnd: payload.length - 1,
        totalLength: payload.length,
        etag: 'W/"v1"',
      );
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async => manual;
      final downloader = AppUpdateDownloader(transport: transport);

      final future = runDownload(downloader, release);
      await waitUntil(
        () => transport.rangeDownloadCalls.isNotEmpty,
        reason: '等待请求',
      );
      manual.add(payload);
      manual.add(<int>[1, 2, 3]);

      await expectLater(future, throwsUpdate('下载文件大小不符，已取消'));
      expect(manual.closeCalls, greaterThanOrEqualTo(1));
      expect(partFilesIn(downloadDir), isEmpty);
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);
    });

    test('响应体短于声明长度：报错并清理分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-short');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async =>
          TestRangeResponse(
            statusCode: 206,
            rangeStart: 0,
            totalLength: payload.length,
            etag: 'W/"v1"',
            body: chunkedBytes(payload.sublist(0, payload.length - 1)),
          );
      final downloader = AppUpdateDownloader(transport: transport);

      await expectLater(
        runDownload(downloader, release),
        throwsUpdate('下载文件大小不符，已取消'),
      );
      expect(partFilesIn(downloadDir), isEmpty);
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);
    });

    test('非 200/206/416 状态码：报错且不产生分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-500');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      late TestRangeResponse response;
      transport.rangeDownload = (uri, start, ifRange) async {
        response = TestRangeResponse(
          statusCode: 500,
          totalLength: 0,
          body: const Stream<List<int>>.empty(),
        );
        return response;
      };
      final downloader = AppUpdateDownloader(transport: transport);

      await expectLater(
        runDownload(downloader, release),
        throwsUpdate('下载失败，请稍后重试'),
      );
      expect(response.closeCalls, 1);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('进度回调总数恒为 release 大小，且回调异常不影响完成', () async {
      final payload = utf8Bytes('legado-cross-android-apk-progress-0123456789');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async =>
          range206For(payload, start: start, etag: 'W/"v1"', chunkSize: 3);
      final downloader = AppUpdateDownloader(transport: transport);
      final progress = <(int, int)>[];

      await runDownload(
        downloader,
        release,
        onProgress: (received, total) => progress.add((received, total)),
      );

      expect(progress, isNotEmpty);
      expect(progress.first, (0, payload.length));
      expect(progress.last, (payload.length, payload.length));
      expect(progress.every((entry) => entry.$2 == payload.length), isTrue);
      var previous = -1;
      for (final entry in progress) {
        expect(entry.$1, greaterThanOrEqualTo(previous));
        previous = entry.$1;
      }

      // 回调抛异常不影响下载完成。
      final transport2 = ScriptedTransport();
      transport2.rangeDownload = (uri, start, ifRange) async =>
          range206For(payload, start: start, etag: 'W/"v1"');
      final downloader2 = AppUpdateDownloader(transport: transport2);
      await runDownload(
        downloader2,
        release,
        onProgress: (_, _) => throw StateError('ui'),
      );
      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payload);
    });
  });

  group('下载引擎 · 失败、超时与取消', () {
    test('SHA-256 校验失败：报错并清理分片', () async {
      final payload = utf8Bytes('0123456789abcdef0123456789abcdef');
      final tampered = utf8Bytes('fedcba9876543210fedcba9876543210');
      expect(payload.length, tampered.length);
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async =>
          range206For(tampered, etag: 'W/"v1"');
      final downloader = AppUpdateDownloader(transport: transport);

      await expectLater(
        runDownload(downloader, release),
        throwsUpdate('安装包校验失败，请重新下载'),
      );
      expect(partFilesIn(downloadDir), isEmpty);
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);
    });

    test('断网错误：保留分片供续传', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-offline');
      const offset = 9;
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      final downloader = AppUpdateDownloader(transport: transport);

      await leavePartialShard(
        downloader,
        transport,
        release,
        payload,
        firstBytes: offset,
      );

      final parts = partFilesIn(downloadDir);
      expect(parts, hasLength(1));
      expect(parts.single.lengthSync(), offset);
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);
    });

    test('下载总超时：报错、关闭响应并保留分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-timeout');
      const offset = 5;
      final release = androidReleaseFor(payload);
      final manual = ManualRangeResponse(
        statusCode: 206,
        rangeStart: 0,
        rangeEnd: payload.length - 1,
        totalLength: payload.length,
        etag: 'W/"v1"',
      );
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async => manual;
      final downloader = AppUpdateDownloader(
        transport: transport,
        // 总超时要覆盖「响应返回到首块落盘」的真实 IO 耗时，留足余量后
        // 再等它触发，避免慢机上超时先到、已推入的分块还没写进分片。
        downloadTimeout: const Duration(seconds: 1),
      );

      final future = runDownload(downloader, release);
      await waitUntil(
        () => transport.rangeDownloadCalls.isNotEmpty,
        reason: '等待请求',
      );
      manual.add(payload.sublist(0, offset));
      await waitUntil(
        () =>
            partFilesIn(downloadDir).isNotEmpty &&
            partFilesIn(downloadDir).first.lengthSync() == offset,
        reason: '等待分片写入磁盘',
      );

      await expectLater(
        future.timeout(const Duration(seconds: 5)),
        throwsUpdate('下载超时，请稍后重试'),
      );
      expect(manual.closeCalls, greaterThanOrEqualTo(1));
      final parts = partFilesIn(downloadDir);
      expect(parts, hasLength(1));
      expect(parts.single.lengthSync(), offset);
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);
      expect(downloader.isDownloading, isFalse);
    });

    test('建连超时：报错并释放迟到响应，不产生分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-open-timeout');
      final release = androidReleaseFor(payload);
      final pending = Completer<AppUpdateRangeResponse>();
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) => pending.future;
      final downloader = AppUpdateDownloader(
        transport: transport,
        openTimeout: const Duration(milliseconds: 60),
      );

      await expectLater(
        runDownload(downloader, release).timeout(const Duration(seconds: 2)),
        throwsUpdate('下载超时，请稍后重试'),
      );
      expect(partFilesIn(downloadDir), isEmpty);

      final late = range206For(payload, etag: 'W/"v1"');
      pending.complete(late);
      await waitUntil(
        () => late.closeCalls == 1,
        reason: '迟到响应应被释放',
      );
      expect(partFilesIn(downloadDir), isEmpty);
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);
    });

    test('显式取消：报错、关闭流并删除分片；重复取消是安全的空操作', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-cancel');
      const offset = 4;
      final release = androidReleaseFor(payload);
      final manual = ManualRangeResponse(
        statusCode: 206,
        rangeStart: 0,
        rangeEnd: payload.length - 1,
        totalLength: payload.length,
        etag: 'W/"v1"',
      );
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async => manual;
      final downloader = AppUpdateDownloader(transport: transport);

      final future = runDownload(downloader, release);
      await waitUntil(
        () => transport.rangeDownloadCalls.isNotEmpty,
        reason: '等待请求',
      );
      manual.add(payload.sublist(0, offset));
      await waitUntil(
        () =>
            partFilesIn(downloadDir).isNotEmpty &&
            partFilesIn(downloadDir).first.lengthSync() == offset,
        reason: '等待分片写入',
      );

      downloader.cancelDownload();
      await expectLater(
        future.timeout(const Duration(seconds: 2)),
        throwsUpdate('下载已取消'),
      );
      expect(manual.closeCalls, greaterThanOrEqualTo(1));
      expect(partFilesIn(downloadDir), isEmpty);
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);

      downloader.cancelDownload();
      expect(downloader.isDownloading, isFalse);

      // 取消后可重新下载。
      final transport2 = ScriptedTransport();
      transport2.rangeDownload = (uri, start, ifRange) async =>
          range206For(payload, etag: 'W/"v2"');
      final downloader2 = AppUpdateDownloader(transport: transport2);
      await runDownload(downloader2, release);
      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payload);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('建连挂起时取消：立即结束并释放迟到响应，不占用下一次重试', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-cancel-open');
      final release = androidReleaseFor(payload);
      final pending = Completer<AppUpdateRangeResponse>();
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) => pending.future;
      final downloader = AppUpdateDownloader(transport: transport);

      final first = runDownload(downloader, release);
      await waitUntil(
        () => transport.rangeDownloadCalls.length == 1,
        reason: '等待 open 调用',
      );
      downloader.cancelDownload();
      await expectLater(
        first.timeout(const Duration(seconds: 2)),
        throwsUpdate('下载已取消'),
      );
      expect(partFilesIn(downloadDir), isEmpty);

      transport.rangeDownload = (uri, start, ifRange) async =>
          range206For(payload, etag: 'W/"v2"');
      await runDownload(downloader, release);
      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payload);

      final late = range206For(payload, etag: 'W/"v1"');
      pending.complete(late);
      await waitUntil(() => late.closeCalls == 1, reason: '迟到响应应被释放');
      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payload);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('传输异常映射为简明中文提示', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-transport');
      final release = androidReleaseFor(payload);
      final cases = <AppUpdateTransportErrorKind, String>{
        AppUpdateTransportErrorKind.timeout: '下载超时，请稍后重试',
        AppUpdateTransportErrorKind.network: '下载失败，请检查网络后重试',
        AppUpdateTransportErrorKind.protocol: '下载失败，请稍后重试',
        AppUpdateTransportErrorKind.invalidRedirect: '下载失败，请稍后重试',
        AppUpdateTransportErrorKind.tooLarge: '下载失败，请稍后重试',
      };
      for (final entry in cases.entries) {
        final transport = ScriptedTransport();
        transport.rangeDownload = (uri, start, ifRange) async =>
            throw AppUpdateTransportException(entry.key);
        final downloader = AppUpdateDownloader(transport: transport);
        await expectLater(
          runDownload(downloader, release),
          throwsUpdate(entry.value),
          reason: entry.key.name,
        );
        expect(partFilesIn(downloadDir), isEmpty);
      }
    });

    test('传输层未知异常不泄露原始信息', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-unknown');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async =>
          throw StateError('raw path C:\\secret\\cache');
      final downloader = AppUpdateDownloader(transport: transport);

      await expectLater(
        runDownload(downloader, release),
        throwsUpdate('下载失败，请稍后重试'),
      );
    });

    test('下载中再次发起下载被拒绝', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-busy');
      final release = androidReleaseFor(payload);
      final manual = ManualRangeResponse(
        statusCode: 206,
        rangeStart: 0,
        rangeEnd: payload.length - 1,
        totalLength: payload.length,
        etag: 'W/"v1"',
      );
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async => manual;
      final downloader = AppUpdateDownloader(transport: transport);

      final first = runDownload(downloader, release);
      await waitUntil(
        () => transport.rangeDownloadCalls.isNotEmpty,
        reason: '等待请求',
      );
      await expectLater(
        runDownload(downloader, release),
        throwsUpdate('已有下载任务在进行中'),
      );
      expect(transport.rangeDownloadCalls, hasLength(1));

      downloader.cancelDownload();
      await expectLater(
        first.timeout(const Duration(seconds: 2)),
        throwsUpdate('下载已取消'),
      );
    });
  });

  group('下载引擎 · 缓存清理与互斥', () {
    test('资产身份变化：清理旧身份分片，不误用旧分片', () async {
      final payloadA = utf8Bytes('old-version-payload-aaaaaaaaaaaaaaaa');
      final payloadB = utf8Bytes('new-version-payload-bbbbbbbbbbbbbbbb');
      final releaseA = androidReleaseFor(payloadA);
      final releaseB = androidReleaseFor(
        payloadB,
        version: '1.0.2',
        build: 3,
        tag: 'v1.0.2+3',
      );
      final transport = ScriptedTransport();
      final downloader = AppUpdateDownloader(transport: transport);

      await leavePartialShard(
        downloader,
        transport,
        releaseA,
        payloadA,
        firstBytes: 6,
      );
      expect(partFilesIn(downloadDir), hasLength(1));

      // 手工放置一个更旧的残留分片。
      await File(_join(downloadDir.path, '$androidAsset.deadbeef.part'))
          .writeAsBytes(utf8Bytes('stale-part'), flush: true);

      transport.rangeDownload = (uri, start, ifRange) async {
        expect(start, 0, reason: '身份变化后必须从零开始');
        expect(ifRange, isNull);
        return range206For(payloadB, start: 0, etag: 'W/"vB"');
      };
      await runDownload(downloader, releaseB);

      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payloadB);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('分片长度超过资产大小：丢弃分片并从头下载', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-oversize');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      final downloader = AppUpdateDownloader(transport: transport);

      // 首轮留下较长分片（使用一个更长的 release 大小）。
      final longPayload = utf8Bytes(
        'legado-cross-android-apk-payload-oversize-longer-than-release',
      );
      final longRelease = androidReleaseFor(longPayload);
      await leavePartialShard(
        downloader,
        transport,
        longRelease,
        longPayload,
        firstBytes: longPayload.length,
      );
      expect(partFilesIn(downloadDir), hasLength(1));

      // 相同身份？不同 release 长度 -> 身份不同，直接清理。
      transport.rangeDownload = (uri, start, ifRange) async =>
          range206For(payload, start: start, etag: 'W/"v1"');
      await runDownload(downloader, release);
      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payload);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('两个下载器指向同一目标路径：第二个被拒绝且不破坏持有者分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-two-downloaders');
      const offset = 5;
      final release = androidReleaseFor(payload);
      final manual = ManualRangeResponse(
        statusCode: 206,
        rangeStart: 0,
        rangeEnd: payload.length - 1,
        totalLength: payload.length,
        etag: 'W/"v1"',
      );
      final transportA = ScriptedTransport();
      transportA.rangeDownload = (uri, start, ifRange) async => manual;
      final transportB = ScriptedTransport();
      final downloaderA = AppUpdateDownloader(transport: transportA);
      final downloaderB = AppUpdateDownloader(transport: transportB);

      final futureA = runDownload(downloaderA, release);
      await waitUntil(
        () => transportA.rangeDownloadCalls.length == 1,
        reason: '等待 A 请求',
      );
      manual.add(payload.sublist(0, offset));
      await waitUntil(
        () =>
            partFilesIn(downloadDir).isNotEmpty &&
            partFilesIn(downloadDir).first.lengthSync() == offset,
        reason: '等待 A 分片写入',
      );

      await expectLater(
        runDownload(downloaderB, release),
        throwsUpdate('已有下载任务在进行中'),
      );
      expect(transportB.rangeDownloadCalls, isEmpty);
      expect(
        partFilesIn(downloadDir).single.lengthSync(),
        offset,
        reason: '被拒绝的 B 不得清理 A 的分片',
      );

      downloaderA.cancelDownload();
      await expectLater(
        futureA.timeout(const Duration(seconds: 2)),
        throwsUpdate('下载已取消'),
      );
      expect(partFilesIn(downloadDir), isEmpty);

      transportB.rangeDownload = (uri, start, ifRange) async =>
          range206For(payload, start: start, etag: 'W/"v2"');
      await runDownload(downloaderB, release);
      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payload);
    });

    test('不同临时目录可并行下载且互不影响', () async {
      final payloadA = utf8Bytes('legado-cross-apk-instance-a');
      final payloadB = utf8Bytes('legado-cross-apk-instance-b');
      final releaseA = androidReleaseFor(payloadA);
      final releaseB = androidReleaseFor(
        payloadB,
        version: '1.0.2',
        build: 3,
        tag: 'v1.0.2+3',
      );
      final pendingA = Completer<AppUpdateRangeResponse>();
      final transportA = ScriptedTransport();
      transportA.rangeDownload = (uri, start, ifRange) => pendingA.future;
      final downloaderA = AppUpdateDownloader(transport: transportA);

      final otherDir = subDir('other_app_updates');
      final transportB = ScriptedTransport();
      transportB.rangeDownload = (uri, start, ifRange) async =>
          range206For(payloadB, start: start, etag: 'W/"vB"');
      final downloaderB = AppUpdateDownloader(transport: transportB);

      final futureA = runDownload(downloaderA, releaseA);
      await waitUntil(
        () => transportA.rangeDownloadCalls.isNotEmpty,
        reason: '等待 A 请求',
      );

      await runDownload(
        downloaderB,
        releaseB,
        directory: otherDir,
      );
      expect(targetFor(otherDir, androidAsset).readAsBytesSync(), payloadB);

      downloaderA.cancelDownload();
      await expectLater(
        futureA.timeout(const Duration(seconds: 2)),
        throwsUpdate('下载已取消'),
      );
      expect(partFilesIn(downloadDir), isEmpty);
    });
  });

  group('Android 服务 · 下载与校验', () {
    AndroidAppUpdateService buildService({
      required AppUpdateTransport transport,
      Duration downloadTimeout = appUpdateDownloadTimeout,
      Duration openTimeout = appUpdateOpenTimeout,
      Future<Directory> Function()? temporaryDirectoryProvider,
    }) => AndroidAppUpdateService(
      transport: transport,
      temporaryDirectoryProvider:
          temporaryDirectoryProvider ?? () async => tempDir,
      downloadTimeout: downloadTimeout,
      openTimeout: openTimeout,
    );

    test('下载成功：写入 cacheDir/app_updates/legado-cross-android.apk 并清理分片', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-1.0.1');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      late TestRangeResponse response;
      transport.rangeDownload = (uri, start, ifRange) async {
        response = range206For(payload, start: start, etag: 'W/"v1"');
        return response;
      };
      final service = buildService(transport: transport);
      final progress = <(int, int)>[];

      await service.download(
        release,
        onProgress: (received, total) => progress.add((received, total)),
      );

      final apk = targetFor(downloadDir, androidAsset);
      expect(apk.readAsBytesSync(), payload);
      expect(transport.rangeDownloadCalls, hasLength(1));
      expect(transport.rangeDownloadCalls.single.uri, release.url);
      expect(transport.rangeDownloadCalls.single.start, 0);
      expect(transport.rangeDownloadCalls.single.ifRange, isNull);
      expect(response.closeCalls, 1);
      expect(progress.first, (0, payload.length));
      expect(progress.last, (payload.length, payload.length));
      expect(partFilesIn(downloadDir), isEmpty);
      expect(channelCalls, isEmpty, reason: '下载不应触达原生通道');
    });

    test('替换只读旧安装包，且只读状态不影响下一次下载', () async {
      final oldPayload = utf8Bytes('old-apk-content');
      final newPayload = utf8Bytes('new-apk-content-after-readonly');
      final newRelease = androidReleaseFor(
        newPayload,
        version: '1.0.2',
        build: 3,
        tag: 'v1.0.2+3',
      );
      final apk = targetFor(downloadDir, androidAsset);
      await downloadDir.create(recursive: true);
      await apk.writeAsBytes(oldPayload, flush: true);
      final chmod = await Process.run('chmod', <String>['444', apk.path]);
      expect(chmod.exitCode, 0, reason: '测试环境应支持 chmod');

      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async =>
          range206For(newPayload, start: start, etag: 'W/"v2"');
      final service = buildService(transport: transport);

      await service.download(newRelease, onProgress: (_, _) {});

      expect(apk.readAsBytesSync(), newPayload);
      expect(partFilesIn(downloadDir), isEmpty);
    }, skip: Platform.isWindows ? '只读文件替换依赖 POSIX 语义（Android/Linux）' : null);

    test('校验失败：报错并删除分片，不产生正式安装包', () async {
      final payload = utf8Bytes('0123456789abcdef');
      final tampered = utf8Bytes('fedcba9876543210');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async =>
          range206For(tampered, etag: 'W/"v1"');
      final service = buildService(transport: transport);

      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('安装包校验失败，请重新下载'),
      );
      expect(partFilesIn(downloadDir), isEmpty);
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);
    });

    test('临时目录不可用时给出明确提示且不发起下载', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      final service = buildService(
        transport: transport,
        temporaryDirectoryProvider: () async => throw StateError('no temp'),
      );

      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('无法获取临时目录，无法下载更新'),
      );
      expect(transport.rangeDownloadCalls, isEmpty);
    });

    test('非法 release 信息直接拒绝，不发起下载', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async =>
          throw StateError('不应被调用');
      final service = buildService(transport: transport);

      final invalidCases = <AppRelease>[
        AppRelease(
          version: release.version,
          tag: release.tag,
          url: Uri.parse('https://evil.example/$androidAsset'),
          sizeBytes: release.sizeBytes,
          sha256: release.sha256,
        ),
        AppRelease(
          version: release.version,
          tag: release.tag,
          url: Uri.parse(appUpdateAssetUrl(release.tag, windowsAsset)),
          sizeBytes: release.sizeBytes,
          sha256: release.sha256,
        ),
        AppRelease(
          version: release.version,
          tag: release.tag,
          url: release.url,
          sizeBytes: 0,
          sha256: release.sha256,
        ),
        AppRelease(
          version: release.version,
          tag: release.tag,
          url: release.url,
          sizeBytes: release.sizeBytes,
          sha256: 'ABC',
        ),
        AppRelease(
          version: const AppVersion('1.0.1', 0),
          tag: release.tag,
          url: release.url,
          sizeBytes: release.sizeBytes,
          sha256: release.sha256,
        ),
        AppRelease(
          version: const AppVersion('1.0', 2),
          tag: release.tag,
          url: release.url,
          sizeBytes: release.sizeBytes,
          sha256: release.sha256,
        ),
        AppRelease(
          version: release.version,
          tag: 'bad..tag',
          url: Uri.parse(appUpdateAssetUrl('bad..tag', androidAsset)),
          sizeBytes: release.sizeBytes,
          sha256: release.sha256,
        ),
      ];

      for (final invalid in invalidCases) {
        await expectLater(
          service.download(invalid, onProgress: (_, _) {}),
          throwsUpdate('更新包信息无效'),
        );
      }
      expect(transport.rangeDownloadCalls, isEmpty);
      expect(partFilesIn(downloadDir), isEmpty);
    });

    test('取消下载：报错、删除分片、不产生正式安装包', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-cancel');
      final release = androidReleaseFor(payload);
      final manual = ManualRangeResponse(
        statusCode: 206,
        rangeStart: 0,
        rangeEnd: payload.length - 1,
        totalLength: payload.length,
        etag: 'W/"v1"',
      );
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async => manual;
      final service = buildService(transport: transport);

      final future = service.download(release, onProgress: (_, _) {});
      await waitUntil(
        () => transport.rangeDownloadCalls.isNotEmpty,
        reason: '等待请求',
      );
      manual.add(payload.sublist(0, 4));
      await waitUntil(
        () => partFilesIn(downloadDir).isNotEmpty,
        reason: '等待分片创建',
      );
      service.cancelDownload();

      await expectLater(
        future.timeout(const Duration(seconds: 2)),
        throwsUpdate('下载已取消'),
      );
      expect(manual.closeCalls, greaterThanOrEqualTo(1));
      expect(partFilesIn(downloadDir), isEmpty);
      expect(targetFor(downloadDir, androidAsset).existsSync(), isFalse);
      service.cancelDownload();
    });

    test('同一时刻已有下载任务时拒绝并发下载，结束后可重试', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-concurrent');
      final release = androidReleaseFor(payload);
      final manual = ManualRangeResponse(
        statusCode: 206,
        rangeStart: 0,
        rangeEnd: payload.length - 1,
        totalLength: payload.length,
        etag: 'W/"v1"',
      );
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async => manual;
      final service = buildService(transport: transport);

      final first = service.download(release, onProgress: (_, _) {});
      await waitUntil(
        () => transport.rangeDownloadCalls.isNotEmpty,
        reason: '等待请求',
      );
      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('已有下载任务在进行中'),
      );
      expect(transport.rangeDownloadCalls, hasLength(1));

      service.cancelDownload();
      await expectLater(
        first.timeout(const Duration(seconds: 2)),
        throwsUpdate('下载已取消'),
      );

      transport.rangeDownload = (uri, start, ifRange) async =>
          range206For(payload, start: start, etag: 'W/"v2"');
      await service.download(release, onProgress: (_, _) {});
      expect(targetFor(downloadDir, androidAsset).readAsBytesSync(), payload);
    });

    test('Android 不支持打开下载页面', () async {
      final service = buildService(transport: ScriptedTransport());
      final release = androidReleaseFor(utf8Bytes('x'));
      await expectLater(
        service.openDownload(release),
        throwsUpdate('当前平台不支持打开下载页面'),
      );
    });
  });

  group('Android 服务 · 安装与原生通道', () {
    final payload = utf8Bytes('legado-cross-android-apk-payload');
    final release = androidReleaseFor(payload);

    Future<void> writeApk(List<int> bytes) async {
      await downloadDir.create(recursive: true);
      await targetFor(downloadDir, androidAsset).writeAsBytes(bytes, flush: true);
    }

    AndroidAppUpdateService buildService({
      Future<Directory> Function()? temporaryDirectoryProvider,
    }) => AndroidAppUpdateService(
      transport: ScriptedTransport(),
      temporaryDirectoryProvider:
          temporaryDirectoryProvider ?? () async => tempDir,
    );

    test('安装包存在且校验通过：调用 installApk 并返回状态', () async {
      await writeApk(payload);
      for (final entry in <String, AppInstallStatus>{
        'permissionRequired': AppInstallStatus.permissionRequired,
        'installerOpened': AppInstallStatus.installerOpened,
      }.entries) {
        channelHandler = (_) async => entry.key;
        channelCalls.clear();
        final service = buildService();

        final status = await service.install(release);

        expect(status, entry.value);
        expect(channelCalls, hasLength(1));
        expect(channelCalls.single.method, 'installApk');
        expect(channelCalls.single.arguments, <String, Object?>{
          'version': '1.0.1',
          'build': 2,
          'sha256': release.sha256,
        });
      }
    });

    test('release 无 build 时原样向原生传递 null', () async {
      final noBuild = androidReleaseFor(payload, build: null, tag: 'v1.0.1');
      await writeApk(payload);
      channelHandler = (_) async => 'installerOpened';
      final service = buildService();

      final status = await service.install(noBuild);

      expect(status, AppInstallStatus.installerOpened);
      final args = channelCalls.single.arguments as Map<Object?, Object?>;
      expect(args.containsKey('build'), isTrue);
      expect(args['build'], isNull);
      expect(args['version'], '1.0.1');
    });

    test('尚未下载安装包时报错且不调用原生', () async {
      final service = buildService();
      await expectLater(
        service.install(release),
        throwsUpdate('尚未下载安装包，请先下载更新'),
      );
      expect(channelCalls, isEmpty);
    });

    test('本地安装包长度或 SHA-256 不匹配时报错且不调用原生', () async {
      await writeApk(utf8Bytes('tampered-apk'));
      final service = buildService();
      await expectLater(
        service.install(release),
        throwsUpdate('安装包校验失败，请重新下载'),
      );
      expect(channelCalls, isEmpty);

      await writeApk(
        payload.map((byte) => byte ^ 0xFF).toList(growable: false),
      );
      await expectLater(
        service.install(release),
        throwsUpdate('安装包校验失败，请重新下载'),
      );
      expect(channelCalls, isEmpty);
    });

    test('下载进行中不允许安装', () async {
      await writeApk(payload);
      final manual = ManualRangeResponse(
        statusCode: 206,
        rangeStart: 0,
        rangeEnd: payload.length - 1,
        totalLength: payload.length,
        etag: 'W/"v1"',
      );
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async => manual;
      final service = AndroidAppUpdateService(
        transport: transport,
        temporaryDirectoryProvider: () async => tempDir,
      );

      final downloading = service.download(release, onProgress: (_, _) {});
      await waitUntil(
        () => transport.rangeDownloadCalls.isNotEmpty,
        reason: '等待请求',
      );
      await expectLater(
        service.install(release),
        throwsUpdate('请等待下载完成后再安装'),
      );
      service.cancelDownload();
      await expectLater(
        downloading.timeout(const Duration(seconds: 2)),
        throwsUpdate('下载已取消'),
      );
      expect(channelCalls, isEmpty);
    });

    test('临时目录不可用时的安装提示', () async {
      final service = buildService(
        temporaryDirectoryProvider: () async => throw StateError('no temp'),
      );
      await expectLater(
        service.install(release),
        throwsUpdate('无法获取临时目录，无法安装更新'),
      );
    });

    test('原生返回未知值时给出通用错误', () async {
      await writeApk(payload);
      channelHandler = (_) async => 'somethingElse';
      final service = buildService();
      await expectLater(
        service.install(release),
        throwsUpdate('无法打开系统安装器，请稍后重试'),
      );
    });

    test('原生 PlatformException 错误码映射为中文提示且不泄露原始消息', () async {
      await writeApk(payload);
      final cases = <String, String>{
        'versionMismatch': '更新版本校验失败，请重新下载',
        'hashMismatch': '安装包校验失败，请重新下载',
        'signatureMismatch': '安装包签名不一致，无法覆盖安装',
        'invalidPackage': '安装包无效，请重新下载',
        'installerUnavailable': '无法打开系统安装器，请稍后重试',
        'someOtherCode': '无法打开系统安装器，请稍后重试',
      };
      for (final entry in cases.entries) {
        channelHandler = (call) async => throw PlatformException(
          code: entry.key,
          message: 'raw native failure /data/user/0/secret',
        );
        final service = buildService();
        await expectLater(
          service.install(release),
          throwsUpdate(entry.value),
          reason: entry.key,
        );
      }
    });

    test('未注册原生实现时给出通用错误', () async {
      await writeApk(payload);
      messenger.setMockMethodCallHandler(updateChannel, null);
      final service = buildService();
      await expectLater(
        service.install(release),
        throwsUpdate('无法打开系统安装器，请稍后重试'),
      );
    });

    test('非法 release 信息直接拒绝且不调用原生', () async {
      await writeApk(payload);
      final invalid = AppRelease(
        version: release.version,
        tag: release.tag,
        url: Uri.parse(appUpdateAssetUrl(release.tag, windowsAsset)),
        sizeBytes: release.sizeBytes,
        sha256: release.sha256,
      );
      final service = buildService();
      await expectLater(
        service.install(invalid),
        throwsUpdate('更新包信息无效'),
      );
      expect(channelCalls, isEmpty);
    });
  });

  group('Windows / 桌面流程 · 下载与安装', () {
    final payload = utf8Bytes('legado-cross-windows-zip-payload-1.0.1');
    final release = windowsReleaseFor(payload);

    Future<({String archivePath, String installDir, String exePath})>
    prepareArchive(Directory supportDir, List<int> bytes) async {
      final root = desktopUpdateRootPath(supportDir);
      final archivePath = _join(root, windowsAsset);
      final file = File(archivePath);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
      final installDir = _join(tempDir.path, 'install');
      final exePath = _join(installDir, desktopWindowsExecutableName);
      return (archivePath: archivePath, installDir: installDir, exePath: exePath);
    }

    test('Windows 下载：写入 support 目录下的资产文件并汇报进度', () async {
      final supportDir = subDir('support');
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async =>
          range206For(payload, start: start, etag: 'W/"w1"');
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.windows,
        transport: transport,
        supportDirectoryProvider: () async => supportDir,
        resolvedExecutablePathProvider: () =>
            _join(_join(tempDir.path, 'install'), desktopWindowsExecutableName),
        processIdProvider: () => 4321,
      )!;

      final progress = <(int, int)>[];
      await service.download(
        release,
        onProgress: (received, total) => progress.add((received, total)),
      );

      final archive = File(
        _join(desktopUpdateRootPath(supportDir), windowsAsset),
      );
      expect(archive.readAsBytesSync(), payload);
      expect(progress.first, (0, payload.length));
      expect(progress.last, (payload.length, payload.length));
      expect(partFilesIn(archive.parent), isEmpty);
      expect(channelCalls, isEmpty, reason: '应用内下载不触达原生通道');
    });

    test('Windows 安装：cleanup → clear → extract → validate → apply 顺序与参数', () async {
      final supportDir = subDir('support');
      final prepared = await prepareArchive(supportDir, payload);
      final events = <String>[];
      String? extractedArchive;
      Directory? extractedStaging;
      DesktopStagedUpdate? validated;
      DesktopApplyRequest? applyRequest;
      String? applyScriptPath;
      final transport = ScriptedTransport();

      final service = createAppUpdateService(
        platform: AppUpdatePlatform.windows,
        transport: transport,
        supportDirectoryProvider: () async => supportDir,
        resolvedExecutablePathProvider: () => prepared.exePath,
        processIdProvider: () => 4321,
        cleanupWorkDirsProvider: (dir) async {
          events.add('cleanup');
          expect(dir.path, supportDir.path);
        },
        clearApplyResultProvider: (dir) async {
          events.add('clear');
          expect(dir.path, supportDir.path);
        },
        extractArchive:
            ({
              required AppUpdatePlatform platform,
              required String archivePath,
              required Directory stagingDir,
            }) async {
              events.add('extract');
              extractedArchive = archivePath;
              extractedStaging = stagingDir;
            },
        validateLayout:
            ({
              required AppUpdatePlatform platform,
              required Directory stagingDir,
            }) async {
              events.add('validate');
              validated = DesktopStagedUpdate(
                platform: platform,
                stagingDir: stagingDir,
                executablePath: _join(
                  stagingDir.path,
                  desktopWindowsExecutableName,
                ),
              );
              return validated!;
            },
        startApply:
            ({
              required DesktopApplyRequest request,
              required String scriptPath,
            }) async {
              events.add('apply');
              applyRequest = request;
              applyScriptPath = scriptPath;
              return DesktopApplyScript(
                platform: request.platform,
                scriptPath: scriptPath,
                scriptContent: 'echo apply',
                launcherExecutable: 'powershell',
                launcherArguments: const <String>[],
              );
            },
      )!;

      final status = await service.install(release);

      expect(status, AppInstallStatus.installerOpened);
      expect(events, <String>['cleanup', 'clear', 'extract', 'validate', 'apply']);
      expect(
        extractedArchive,
        prepared.archivePath,
        reason: '归档路径应为 supportDir/app_updates/<asset>',
      );
      expect(extractedStaging?.path, desktopUpdateStagingPath(supportDir));
      expect(validated?.platform, AppUpdatePlatform.windows);
      expect(applyRequest, isNotNull);
      final request = applyRequest!;
      expect(request.platform, AppUpdatePlatform.windows);
      expect(request.appPid, 4321);
      expect(request.stagingDir, desktopUpdateStagingPath(supportDir));
      expect(request.targetPath, prepared.installDir);
      expect(request.backupDir, desktopUpdateBackupPath(supportDir));
      expect(request.executablePath, prepared.exePath);
      expect(request.resultPath, desktopApplyResultPath(supportDir));
      expect(request.stagedAppName, isNull);
      expect(
        applyScriptPath,
        desktopApplyScriptPath(supportDir, platform: AppUpdatePlatform.windows),
      );
    });

    test('Windows 安装：清理失败不影响后续流程', () async {
      final supportDir = subDir('support');
      await prepareArchive(supportDir, payload);
      var extracted = false;
      var applied = false;
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.windows,
        supportDirectoryProvider: () async => supportDir,
        resolvedExecutablePathProvider: () =>
            _join(_join(tempDir.path, 'install'), desktopWindowsExecutableName),
        processIdProvider: () => 4321,
        cleanupWorkDirsProvider: (dir) async => throw StateError('cleanup'),
        clearApplyResultProvider: (dir) async => throw StateError('clear'),
        extractArchive:
            ({
              required AppUpdatePlatform platform,
              required String archivePath,
              required Directory stagingDir,
            }) async {
              extracted = true;
            },
        validateLayout:
            ({
              required AppUpdatePlatform platform,
              required Directory stagingDir,
            }) async => DesktopStagedUpdate(
              platform: platform,
              stagingDir: stagingDir,
              executablePath: _join(stagingDir.path, desktopWindowsExecutableName),
            ),
        startApply:
            ({
              required DesktopApplyRequest request,
              required String scriptPath,
            }) async {
              applied = true;
              return DesktopApplyScript(
                platform: request.platform,
                scriptPath: scriptPath,
                scriptContent: 'echo apply',
                launcherExecutable: 'powershell',
                launcherArguments: const <String>[],
              );
            },
      )!;

      final status = await service.install(release);
      expect(status, AppInstallStatus.installerOpened);
      expect(extracted, isTrue);
      expect(applied, isTrue);
    });

    test('Windows 安装：尚未下载时拒绝且不触碰替换流程', () async {
      final supportDir = subDir('support');
      final events = <String>[];
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.windows,
        supportDirectoryProvider: () async => supportDir,
        resolvedExecutablePathProvider: () =>
            _join(_join(tempDir.path, 'install'), desktopWindowsExecutableName),
        processIdProvider: () => 4321,
        cleanupWorkDirsProvider: (dir) async => events.add('cleanup'),
        clearApplyResultProvider: (dir) async => events.add('clear'),
        extractArchive:
            ({
              required AppUpdatePlatform platform,
              required String archivePath,
              required Directory stagingDir,
            }) async => events.add('extract'),
        validateLayout:
            ({
              required AppUpdatePlatform platform,
              required Directory stagingDir,
            }) async {
              events.add('validate');
              throw StateError('不应调用');
            },
        startApply:
            ({
              required DesktopApplyRequest request,
              required String scriptPath,
            }) async {
              events.add('apply');
              throw StateError('不应调用');
            },
      )!;

      await expectLater(
        service.install(release),
        throwsUpdate('尚未下载更新包，请先下载更新'),
      );
      expect(events, isEmpty);
    });

    test('Windows 安装：归档被篡改时校验失败且不触碰替换流程', () async {
      final supportDir = subDir('support');
      await prepareArchive(supportDir, utf8Bytes('tampered'));
      final events = <String>[];
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.windows,
        supportDirectoryProvider: () async => supportDir,
        resolvedExecutablePathProvider: () =>
            _join(_join(tempDir.path, 'install'), desktopWindowsExecutableName),
        processIdProvider: () => 4321,
        cleanupWorkDirsProvider: (dir) async => events.add('cleanup'),
        extractArchive:
            ({
              required AppUpdatePlatform platform,
              required String archivePath,
              required Directory stagingDir,
            }) async => events.add('extract'),
        validateLayout:
            ({
              required AppUpdatePlatform platform,
              required Directory stagingDir,
            }) async {
              events.add('validate');
              throw StateError('不应调用');
            },
        startApply:
            ({
              required DesktopApplyRequest request,
              required String scriptPath,
            }) async {
              events.add('apply');
              throw StateError('不应调用');
            },
      )!;

      await expectLater(
        service.install(release),
        throwsUpdate('安装包校验失败，请重新下载'),
      );
      expect(events, isEmpty);
    });

    test('Windows 安装：解压/校验/启动失败映射为中文错误', () async {
      final supportDir = subDir('support');
      await prepareArchive(supportDir, payload);

      AppUpdateService build({
        DesktopUpdateException? extractError,
        DesktopUpdateException? validateError,
        DesktopUpdateException? applyError,
      }) => createAppUpdateService(
        platform: AppUpdatePlatform.windows,
        supportDirectoryProvider: () async => supportDir,
        resolvedExecutablePathProvider: () =>
            _join(_join(tempDir.path, 'install'), desktopWindowsExecutableName),
        processIdProvider: () => 4321,
        cleanupWorkDirsProvider: (dir) async {},
        clearApplyResultProvider: (dir) async {},
        extractArchive:
            ({
              required AppUpdatePlatform platform,
              required String archivePath,
              required Directory stagingDir,
            }) async {
              if (extractError != null) throw extractError;
            },
        validateLayout:
            ({
              required AppUpdatePlatform platform,
              required Directory stagingDir,
            }) async {
              if (validateError != null) throw validateError;
              return DesktopStagedUpdate(
                platform: platform,
                stagingDir: stagingDir,
                executablePath: _join(
                  stagingDir.path,
                  desktopWindowsExecutableName,
                ),
              );
            },
        startApply:
            ({
              required DesktopApplyRequest request,
              required String scriptPath,
            }) async {
              if (applyError != null) throw applyError;
              return DesktopApplyScript(
                platform: request.platform,
                scriptPath: scriptPath,
                scriptContent: 'echo apply',
                launcherExecutable: 'powershell',
                launcherArguments: const <String>[],
              );
            },
      )!;

      await expectLater(
        build(
          extractError: const DesktopUpdateException('无法解压更新包，请检查压缩包'),
        ).install(release),
        throwsUpdate('无法解压更新包，请检查压缩包'),
      );
      await expectLater(
        build(
          validateError: const DesktopUpdateException('更新包内容不完整：缺少 legado_cross.exe'),
        ).install(release),
        throwsUpdate('更新包内容不完整：缺少 legado_cross.exe'),
      );
      await expectLater(
        build(
          applyError: const DesktopUpdateException('无法启动更新替换程序'),
        ).install(release),
        throwsUpdate('无法启动更新替换程序'),
      );
    });

    test('Windows 安装：下载进行中拒绝安装', () async {
      final supportDir = subDir('support');
      await prepareArchive(supportDir, payload);
      final transport = ScriptedTransport();
      final pending = ManualRangeResponse(
        statusCode: 206,
        rangeStart: 0,
        rangeEnd: payload.length - 1,
        totalLength: payload.length,
        etag: 'W/"w1"',
      );
      transport.rangeDownload = (uri, start, ifRange) async => pending;
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.windows,
        transport: transport,
        supportDirectoryProvider: () async => supportDir,
        resolvedExecutablePathProvider: () =>
            _join(_join(tempDir.path, 'install'), desktopWindowsExecutableName),
        processIdProvider: () => 4321,
        extractArchive:
            ({
              required AppUpdatePlatform platform,
              required String archivePath,
              required Directory stagingDir,
            }) async => throw StateError('不应调用'),
        validateLayout:
            ({
              required AppUpdatePlatform platform,
              required Directory stagingDir,
            }) async => throw StateError('不应调用'),
        startApply:
            ({
              required DesktopApplyRequest request,
              required String scriptPath,
            }) async => throw StateError('不应调用'),
      )!;

      final downloading = service.download(release, onProgress: (_, _) {});
      await waitUntil(
        () => transport.rangeDownloadCalls.isNotEmpty,
        reason: '等待下载请求',
      );
      await expectLater(
        service.install(release),
        throwsUpdate('请等待下载完成后再安装'),
      );
      service.cancelDownload();
      await expectLater(
        downloading.timeout(const Duration(seconds: 2)),
        throwsUpdate('下载已取消'),
      );
    });

    test('Windows 安装：应用可执行路径为空时报错', () async {
      final supportDir = subDir('support');
      await prepareArchive(supportDir, payload);
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.windows,
        supportDirectoryProvider: () async => supportDir,
        resolvedExecutablePathProvider: () => '',
        processIdProvider: () => 4321,
        cleanupWorkDirsProvider: (dir) async {},
        clearApplyResultProvider: (dir) async {},
        extractArchive:
            ({
              required AppUpdatePlatform platform,
              required String archivePath,
              required Directory stagingDir,
            }) async {},
        validateLayout:
            ({
              required AppUpdatePlatform platform,
              required Directory stagingDir,
            }) async => DesktopStagedUpdate(
              platform: platform,
              stagingDir: stagingDir,
              executablePath: _join(stagingDir.path, desktopWindowsExecutableName),
            ),
        startApply:
            ({
              required DesktopApplyRequest request,
              required String scriptPath,
            }) async => throw StateError('不应调用'),
      )!;

      await expectLater(
        service.install(release),
        throwsUpdate('无法确定当前应用位置'),
      );
    });

    test('Windows 不支持安装权限设置', () async {
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.windows,
      )!;
      await expectLater(
        service.openInstallSettings(),
        throwsUpdate('当前平台不支持安装权限设置'),
      );
    });
  });

  group('macOS / Linux 桌面流程', () {
    final payload = utf8Bytes('legado-cross-desktop-payload');
    final macosRelease = macosReleaseFor(payload);
    final linuxRelease = linuxReleaseFor(payload);

    Future<void> prepareArchive(Directory supportDir, String assetName) async {
      final path = _join(desktopUpdateRootPath(supportDir), assetName);
      final file = File(path);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(payload, flush: true);
    }

    test('macOS 安装：目标为 .app 包路径并透传 stagedAppName', () async {
      final supportDir = subDir('support');
      await prepareArchive(supportDir, macosAsset);
      final appPath = _join(
        _join(tempDir.path, 'Applications'),
        'legado_cross.app',
      );
      final executablePath = _join(
        _join(_join(appPath, 'Contents'), 'MacOS'),
        desktopPosixExecutableName,
      );
      DesktopApplyRequest? captured;
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.macos,
        supportDirectoryProvider: () async => supportDir,
        currentVersionProvider: () async => const AppVersion('1.0.1', 2),
        resolvedExecutablePathProvider: () => executablePath,
        processIdProvider: () => 4321,
        cleanupWorkDirsProvider: (dir) async {},
        clearApplyResultProvider: (dir) async {},
        extractArchive:
            ({
              required AppUpdatePlatform platform,
              required String archivePath,
              required Directory stagingDir,
            }) async {
              expect(platform, AppUpdatePlatform.macos);
              expect(archivePath, _join(desktopUpdateRootPath(supportDir), macosAsset));
            },
        validateLayout:
            ({
              required AppUpdatePlatform platform,
              required Directory stagingDir,
            }) async => DesktopStagedUpdate(
              platform: platform,
              stagingDir: stagingDir,
              executablePath: _join(
                _join(_join(_join(stagingDir.path, 'legado_cross.app'), 'Contents'), 'MacOS'),
                desktopPosixExecutableName,
              ),
              appBundleName: 'legado_cross.app',
            ),
        startApply:
            ({
              required DesktopApplyRequest request,
              required String scriptPath,
            }) async {
              captured = request;
              return DesktopApplyScript(
                platform: request.platform,
                scriptPath: scriptPath,
                scriptContent: 'sh apply',
                launcherExecutable: '/bin/sh',
                launcherArguments: const <String>[],
              );
            },
      )!;

      final status = await service.install(macosRelease);

      expect(status, AppInstallStatus.installerOpened);
      expect(captured, isNotNull);
      expect(captured!.platform, AppUpdatePlatform.macos);
      String normalized(String path) => path.replaceAll('\\', '/');
      expect(
        normalized(captured!.targetPath),
        normalized(appPath),
      );
      expect(
        normalized(captured!.executablePath),
        normalized(executablePath),
      );
      expect(captured!.stagedAppName, 'legado_cross.app');
      expect(captured!.appPid, 4321);
      expect(captured!.backupDir, desktopUpdateBackupPath(supportDir));
      expect(captured!.resultPath, desktopApplyResultPath(supportDir));
      expect(
        desktopApplyScriptPath(supportDir, platform: AppUpdatePlatform.macos),
        desktopApplyScriptPath(supportDir, platform: AppUpdatePlatform.macos),
      );
    });

    test('Linux 安装：目标为安装目录且 stagedAppName 为空', () async {
      final supportDir = subDir('support');
      await prepareArchive(supportDir, linuxAsset);
      final installDir = _join(tempDir.path, 'opt');
      final executablePath = _join(installDir, desktopPosixExecutableName);
      DesktopApplyRequest? captured;
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.linux,
        supportDirectoryProvider: () async => supportDir,
        currentVersionProvider: () async => const AppVersion('1.0.1', 2),
        resolvedExecutablePathProvider: () => executablePath,
        processIdProvider: () => 99,
        cleanupWorkDirsProvider: (dir) async {},
        clearApplyResultProvider: (dir) async {},
        extractArchive:
            ({
              required AppUpdatePlatform platform,
              required String archivePath,
              required Directory stagingDir,
            }) async {
              expect(platform, AppUpdatePlatform.linux);
            },
        validateLayout:
            ({
              required AppUpdatePlatform platform,
              required Directory stagingDir,
            }) async => DesktopStagedUpdate(
              platform: platform,
              stagingDir: stagingDir,
              executablePath: _join(stagingDir.path, desktopPosixExecutableName),
            ),
        startApply:
            ({
              required DesktopApplyRequest request,
              required String scriptPath,
            }) async {
              captured = request;
              return DesktopApplyScript(
                platform: request.platform,
                scriptPath: scriptPath,
                scriptContent: 'sh apply',
                launcherExecutable: '/bin/sh',
                launcherArguments: const <String>[],
              );
            },
      )!;

      final status = await service.install(linuxRelease);

      expect(status, AppInstallStatus.installerOpened);
      expect(captured!.platform, AppUpdatePlatform.linux);
      expect(captured!.targetPath, installDir);
      expect(captured!.executablePath, executablePath);
      expect(captured!.stagedAppName, isNull);
      expect(captured!.appPid, 99);
    });

    test('Linux 下载：写入 support 目录下的资产文件', () async {
      final supportDir = subDir('support');
      final transport = ScriptedTransport();
      transport.rangeDownload = (uri, start, ifRange) async =>
          range206For(payload, start: start, etag: 'W/"l1"');
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.linux,
        transport: transport,
        supportDirectoryProvider: () async => supportDir,
        resolvedExecutablePathProvider: () =>
            _join(_join(tempDir.path, 'opt'), desktopPosixExecutableName),
        processIdProvider: () => 99,
      )!;

      await service.download(linuxRelease, onProgress: (_, _) {});

      final archive = File(_join(desktopUpdateRootPath(supportDir), linuxAsset));
      expect(archive.readAsBytesSync(), payload);
      expect(partFilesIn(archive.parent), isEmpty);
    });

    test('macOS / Linux 安装包被篡改时拒绝', () async {
      final supportDir = subDir('support');
      final path = _join(desktopUpdateRootPath(supportDir), linuxAsset);
      final file = File(path);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(utf8Bytes('tampered'), flush: true);
      final service = createAppUpdateService(
        platform: AppUpdatePlatform.linux,
        supportDirectoryProvider: () async => supportDir,
        resolvedExecutablePathProvider: () =>
            _join(_join(tempDir.path, 'opt'), desktopPosixExecutableName),
        processIdProvider: () => 99,
        cleanupWorkDirsProvider: (dir) async => throw StateError('不应调用'),
        extractArchive:
            ({
              required AppUpdatePlatform platform,
              required String archivePath,
              required Directory stagingDir,
            }) async => throw StateError('不应调用'),
        validateLayout:
            ({
              required AppUpdatePlatform platform,
              required Directory stagingDir,
            }) async => throw StateError('不应调用'),
        startApply:
            ({
              required DesktopApplyRequest request,
              required String scriptPath,
            }) async => throw StateError('不应调用'),
      )!;

      await expectLater(
        service.install(linuxRelease),
        throwsUpdate('安装包校验失败，请重新下载'),
      );
    });
  });
}
