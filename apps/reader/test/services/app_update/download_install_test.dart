import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';

import 'app_update_test_support.dart';

const MethodChannel updateChannel = MethodChannel('legado/app_update');

Matcher throwsUpdate(String message) => throwsA(
  isA<AppUpdateException>().having(
    (error) => error.message,
    'message',
    message,
  ),
);

TestDefaultBinaryMessenger get messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late List<MethodCall> channelCalls;
  late Future<Object?> Function(MethodCall call) channelHandler;

  late String updateDirPath;
  late String apkPath;
  late String partPath;

  AndroidAppUpdateService buildService({
    required AppUpdateTransport transport,
    Duration downloadTimeout = const Duration(minutes: 10),
  }) => AndroidAppUpdateService(
    transport: transport,
    temporaryDirectoryProvider: () async => tempDir,
    downloadTimeout: downloadTimeout,
  );

  Future<void> writeApk(List<int> bytes) async {
    await Directory(updateDirPath).create(recursive: true);
    await File(apkPath).writeAsBytes(bytes, flush: true);
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('legado_app_update_test_');
    updateDirPath = '${tempDir.path}${Platform.pathSeparator}app_updates';
    apkPath = '$updateDirPath${Platform.pathSeparator}$androidAsset';
    partPath = '$apkPath.part';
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

  group('Android 下载', () {
    test('下载成功：校验进度、写入正式 APK 并清理 .part', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-1.0.1');
      final release = androidReleaseFor(payload);
      final response = TestDownloadResponse(
        contentLength: payload.length,
        body: chunkedBytes(payload, chunkSize: 5),
      );
      final transport = ScriptedTransport();
      transport.download = (_) async => response;
      final service = buildService(transport: transport);
      final progress = <(int, int)>[];

      await service.download(
        release,
        onProgress: (received, total) => progress.add((received, total)),
      );

      expect(transport.downloadCalls, <Uri>[release.url]);
      expect(response.closeCalls, 1);
      expect(progress, isNotEmpty);
      expect(progress.first, (0, payload.length));
      expect(progress.last, (payload.length, payload.length));
      expect(
        progress.every((entry) => entry.$2 == payload.length),
        isTrue,
        reason: '进度总数应为 release 声明的字节数',
      );
      expect(File(apkPath).readAsBytesSync(), payload);
      expect(File(partPath).existsSync(), isFalse);
    });

    test('下载成功会替换已有安装包与残留 .part', () async {
      final payload = utf8Bytes('new-apk-content-0123456789');
      final release = androidReleaseFor(payload);
      await writeApk(utf8Bytes('old-apk'));
      await File(partPath).writeAsBytes(utf8Bytes('stale-part'), flush: true);

      final transport = ScriptedTransport();
      transport.download = (_) async => TestDownloadResponse(
        contentLength: payload.length,
        body: Stream<List<int>>.value(payload),
      );
      final service = buildService(transport: transport);

      await service.download(release, onProgress: (_, _) {});

      expect(File(apkPath).readAsBytesSync(), payload);
      expect(File(partPath).existsSync(), isFalse);
    });

    test('替换已被原生校验设为只读的旧安装包，且只读状态不影响下一次下载', () async {
      final oldPayload = utf8Bytes('old-apk-content');
      final newPayload = utf8Bytes('new-apk-content-after-readonly');
      final oldRelease = androidReleaseFor(oldPayload);
      final newRelease = androidReleaseFor(
        newPayload,
        version: '1.0.2',
        build: 3,
        tag: 'v1.0.2+3',
      );
      await writeApk(oldPayload);
      // 模拟 Android 原生 AppUpdateChannel.verify 对候选 APK 调用 setReadOnly()。
      final chmod = await Process.run('chmod', <String>['444', apkPath]);
      expect(chmod.exitCode, 0, reason: '测试环境应支持 chmod');

      channelHandler = (call) async =>
          call.method == 'installApk' ? 'installerOpened' : null;
      final transport = ScriptedTransport();
      transport.download = (_) async => TestDownloadResponse(
        contentLength: newPayload.length,
        body: Stream<List<int>>.value(newPayload),
      );
      final service = buildService(transport: transport);

      // 原生设置只读后，Dart 侧校验安装包与再次安装仍正常。
      expect(
        await service.install(oldRelease),
        AppInstallStatus.installerOpened,
      );
      expect(
        await service.install(oldRelease),
        AppInstallStatus.installerOpened,
      );

      // 下一次下载可直接原子替换只读旧缓存。
      await service.download(newRelease, onProgress: (_, _) {});
      expect(File(apkPath).readAsBytesSync(), newPayload);
      expect(File(partPath).existsSync(), isFalse);
    }, skip: Platform.isWindows ? '只读文件替换依赖 POSIX 语义（Android/Linux）' : null);

    test('下载失败后清理 .part，可重试并成功', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-retry');
      final release = androidReleaseFor(payload);
      final firstResponse = ManualDownloadResponse();
      final transport = ScriptedTransport();
      transport.download = (_) async => firstResponse;
      final service = buildService(transport: transport);

      final first = service.download(release, onProgress: (_, _) {});
      await waitUntil(
        () => transport.downloadCalls.isNotEmpty,
        reason: '等待首次下载开始',
      );
      firstResponse.add(payload.sublist(0, 6));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      firstResponse.addError(const SocketException('connection reset'));

      await expectLater(first, throwsUpdate('下载失败，请检查网络后重试'));
      expect(File(partPath).existsSync(), isFalse);
      expect(File(apkPath).existsSync(), isFalse);

      transport.download = (_) async => TestDownloadResponse(
        contentLength: payload.length,
        body: Stream<List<int>>.value(payload),
      );
      await service.download(release, onProgress: (_, _) {});
      expect(File(apkPath).readAsBytesSync(), payload);
      expect(File(partPath).existsSync(), isFalse);
    });

    test('响应流比声明长度短：报错并清理 .part，不产生正式安装包', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      transport.download = (_) async => TestDownloadResponse(
        contentLength: null,
        body: chunkedBytes(payload.sublist(0, payload.length - 1)),
      );
      final service = buildService(transport: transport);

      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('下载文件大小不符，已取消'),
      );
      expect(File(partPath).existsSync(), isFalse);
      expect(File(apkPath).existsSync(), isFalse);
    });

    test('响应流超出声明长度：中途报错并清理 .part', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final manual = ManualDownloadResponse();
      final transport = ScriptedTransport();
      transport.download = (_) async => manual;
      final service = buildService(transport: transport);

      final future = service.download(release, onProgress: (_, _) {});
      manual.add(payload);
      manual.add(<int>[1, 2, 3]);

      await expectLater(future, throwsUpdate('下载文件大小不符，已取消'));
      expect(manual.closeCalls, greaterThanOrEqualTo(1));
      expect(File(partPath).existsSync(), isFalse);
      expect(File(apkPath).existsSync(), isFalse);
    });

    test('contentLength 与 release 大小不符：不写入即报错', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final response = TestDownloadResponse(
        contentLength: payload.length + 1,
        body: Stream<List<int>>.value(payload),
      );
      final transport = ScriptedTransport();
      transport.download = (_) async => response;
      final service = buildService(transport: transport);

      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('下载文件大小不符，已取消'),
      );
      expect(response.closeCalls, 1);
      expect(File(partPath).existsSync(), isFalse);
      expect(File(apkPath).existsSync(), isFalse);
    });

    test('内容 SHA-256 不匹配：报错并清理 .part', () async {
      final payload = utf8Bytes('0123456789abcdef');
      final tampered = utf8Bytes('fedcba9876543210');
      expect(payload.length, tampered.length);
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      transport.download = (_) async => TestDownloadResponse(
        contentLength: tampered.length,
        body: Stream<List<int>>.value(tampered),
      );
      final service = buildService(transport: transport);

      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('安装包校验失败，请重新下载'),
      );
      expect(File(partPath).existsSync(), isFalse);
      expect(File(apkPath).existsSync(), isFalse);
    });

    test('下载流中途出错：报错并清理 .part', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final manual = ManualDownloadResponse();
      final transport = ScriptedTransport();
      transport.download = (_) async => manual;
      final service = buildService(transport: transport);

      final future = service.download(release, onProgress: (_, _) {});
      manual.add(payload.sublist(0, 4));
      manual.addError(StateError('socket closed'));

      await expectLater(future, throwsUpdate('下载失败，请检查网络后重试'));
      expect(File(partPath).existsSync(), isFalse);
      expect(File(apkPath).existsSync(), isFalse);
    });

    test('非 200 响应：报错且不产生临时文件', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final response = TestDownloadResponse(
        statusCode: 500,
        contentLength: 0,
        body: Stream<List<int>>.value(<int>[]),
      );
      final transport = ScriptedTransport();
      transport.download = (_) async => response;
      final service = buildService(transport: transport);

      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('下载失败，请稍后重试'),
      );
      expect(response.closeCalls, 1);
      expect(File(partPath).existsSync(), isFalse);
    });

    test('传输异常映射为简明中文提示', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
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
        transport.download = (_) async =>
            throw AppUpdateTransportException(entry.key);
        final service = buildService(transport: transport);
        await expectLater(
          service.download(release, onProgress: (_, _) {}),
          throwsUpdate(entry.value),
          reason: entry.key.name,
        );
        expect(File(partPath).existsSync(), isFalse);
      }
    });

    test('传输层抛出未知异常时不泄露原始信息', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      transport.download = (_) async =>
          throw StateError('raw path C:\\secret\\cache');
      final service = buildService(transport: transport);

      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('下载失败，请稍后重试'),
      );
    });

    test('取消下载：报错、清理 .part、不产生正式安装包', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final manual = ManualDownloadResponse();
      var opened = false;
      final transport = ScriptedTransport();
      transport.download = (_) async {
        opened = true;
        return manual;
      };
      final service = buildService(transport: transport);

      final future = service.download(release, onProgress: (_, _) {});
      await waitUntil(() => opened, reason: '等待下载开始');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      manual.add(payload.sublist(0, 4));
      service.cancelDownload();

      await expectLater(future, throwsUpdate('下载已取消'));
      expect(manual.closeCalls, greaterThanOrEqualTo(1));
      expect(File(partPath).existsSync(), isFalse);
      expect(File(apkPath).existsSync(), isFalse);
      // 取消后再次 cancelDownload 是安全的空操作。
      service.cancelDownload();
    });

    test('同一时刻已有下载任务时拒绝并发下载', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final manual = ManualDownloadResponse();
      final transport = ScriptedTransport();
      var opened = false;
      transport.download = (_) async {
        opened = true;
        return manual;
      };
      final service = buildService(transport: transport);

      final first = service.download(release, onProgress: (_, _) {});
      await waitUntil(() => opened, reason: '等待下载开始');
      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('已有下载任务在进行中'),
      );

      service.cancelDownload();
      await expectLater(first, throwsUpdate('下载已取消'));
      expect(transport.downloadCalls.length, 1);

      // 前一个任务结束后可重新下载。
      transport.download = (_) async => TestDownloadResponse(
        contentLength: payload.length,
        body: Stream<List<int>>.value(payload),
      );
      await service.download(release, onProgress: (_, _) {});
      expect(File(apkPath).readAsBytesSync(), payload);
    });

    test('下载超时：报错、关闭响应并清理 .part', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final manual = ManualDownloadResponse();
      final transport = ScriptedTransport();
      transport.download = (_) async => manual;
      final service = buildService(
        transport: transport,
        downloadTimeout: const Duration(milliseconds: 60),
      );

      final future = service.download(release, onProgress: (_, _) {});
      await expectLater(future, throwsUpdate('下载超时，请稍后重试'));
      expect(manual.closeCalls, greaterThanOrEqualTo(1));
      expect(File(partPath).existsSync(), isFalse);
      expect(File(apkPath).existsSync(), isFalse);
    });

    test('临时目录不可用时给出明确提示且不发起下载', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      final service = AndroidAppUpdateService(
        transport: transport,
        temporaryDirectoryProvider: () async => throw StateError('no temp dir'),
      );

      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('无法获取临时目录，无法下载更新'),
      );
      expect(transport.downloadCalls, isEmpty);
    });

    test('非法 release 信息直接拒绝，不发起下载', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      transport.download = (_) async => throw StateError('不应被调用');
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
      expect(transport.downloadCalls, isEmpty);
      expect(File(apkPath).existsSync(), isFalse);
    });

    test('释放临时目录失败但回调抛异常不影响下载完成', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload');
      final release = androidReleaseFor(payload);
      final transport = ScriptedTransport();
      transport.download = (_) async => TestDownloadResponse(
        contentLength: payload.length,
        body: Stream<List<int>>.value(payload),
      );
      final service = buildService(transport: transport);

      await service.download(
        release,
        onProgress: (_, _) => throw StateError('ui'),
      );
      expect(File(apkPath).readAsBytesSync(), payload);
    });
  });

  group('Android 下载竞态与多实例', () {
    test('open 等待期间取消立即结束，迟到响应释放且不影响重试', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-new');
      final release = androidReleaseFor(payload);
      final pending = Completer<AppUpdateDownloadResponse>();
      final transport = ScriptedTransport();
      transport.download = (_) => pending.future;
      final service = buildService(transport: transport);

      final first = service.download(release, onProgress: (_, _) {});
      await waitUntil(
        () => transport.downloadCalls.length == 1,
        reason: '等待 open 调用',
      );

      service.cancelDownload();
      await expectLater(
        first,
        throwsUpdate('下载已取消'),
      ).timeout(const Duration(seconds: 2));
      expect(File(partPath).existsSync(), isFalse);
      expect(File(apkPath).existsSync(), isFalse);

      // 取消后随即重试：不应被未完成的 openDownload 占用。
      transport.download = (_) async => TestDownloadResponse(
        contentLength: payload.length,
        body: Stream<List<int>>.value(payload),
      );
      await service.download(release, onProgress: (_, _) {});
      expect(File(apkPath).readAsBytesSync(), payload);
      expect(File(partPath).existsSync(), isFalse);

      // 第一次的迟到响应稍后到达：被释放，不污染新下载。
      final late = ManualDownloadResponse(contentLength: payload.length);
      pending.complete(late);
      await waitUntil(() => late.closeCalls == 1, reason: '迟到响应应被释放');
      expect(File(apkPath).readAsBytesSync(), payload);
      expect(File(partPath).existsSync(), isFalse);
    });

    test('取消与 open 完成同刻到达：迟到响应仍被释放且可重试', () async {
      final payload = utf8Bytes('legado-cross-android-apk-same-tick-ok');
      final release = androidReleaseFor(payload);
      final pending = Completer<AppUpdateDownloadResponse>();
      final transport = ScriptedTransport();
      transport.download = (_) => pending.future;
      final service = buildService(transport: transport);

      final first = service.download(release, onProgress: (_, _) {});
      await waitUntil(
        () => transport.downloadCalls.length == 1,
        reason: '等待 open 调用',
      );

      // 同一同步轮次内先取消、随后响应立即到达。
      final late = ManualDownloadResponse(contentLength: payload.length);
      service.cancelDownload();
      pending.complete(late);
      await expectLater(
        first,
        throwsUpdate('下载已取消'),
      ).timeout(const Duration(seconds: 2));
      await waitUntil(() => late.closeCalls == 1, reason: '迟到响应应被释放');
      expect(File(partPath).existsSync(), isFalse);
      expect(File(apkPath).existsSync(), isFalse);

      transport.download = (_) async => TestDownloadResponse(
        contentLength: payload.length,
        body: Stream<List<int>>.value(payload),
      );
      await service.download(release, onProgress: (_, _) {});
      expect(File(apkPath).readAsBytesSync(), payload);
      expect(File(partPath).existsSync(), isFalse);
    });

    test('取消与 open 报错同刻到达：错误被处理且不占用重试', () async {
      final payload = utf8Bytes('legado-cross-android-apk-same-tick-error');
      final release = androidReleaseFor(payload);
      final pending = Completer<AppUpdateDownloadResponse>();
      final transport = ScriptedTransport();
      transport.download = (_) => pending.future;
      final service = buildService(transport: transport);

      final first = service.download(release, onProgress: (_, _) {});
      await waitUntil(
        () => transport.downloadCalls.length == 1,
        reason: '等待 open 调用',
      );

      service.cancelDownload();
      pending.completeError(
        const AppUpdateTransportException(AppUpdateTransportErrorKind.network),
      );
      await expectLater(
        first,
        throwsUpdate('下载已取消'),
      ).timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      transport.download = (_) async => TestDownloadResponse(
        contentLength: payload.length,
        body: Stream<List<int>>.value(payload),
      );
      await service.download(release, onProgress: (_, _) {});
      expect(File(apkPath).readAsBytesSync(), payload);
      expect(File(partPath).existsSync(), isFalse);
    });

    test('open 期间取消后迟到的连接错误被处理且不占用重试', () async {
      final payload = utf8Bytes('legado-cross-android-apk-payload-late-error');
      final release = androidReleaseFor(payload);
      final pending = Completer<AppUpdateDownloadResponse>();
      final transport = ScriptedTransport();
      transport.download = (_) => pending.future;
      final service = buildService(transport: transport);

      final first = service.download(release, onProgress: (_, _) {});
      await waitUntil(
        () => transport.downloadCalls.length == 1,
        reason: '等待 open 调用',
      );
      service.cancelDownload();
      await expectLater(
        first,
        throwsUpdate('下载已取消'),
      ).timeout(const Duration(seconds: 2));

      // 迟到的错误：应被吞掉（未处理的异步错误会让测试失败）。
      pending.completeError(
        const AppUpdateTransportException(AppUpdateTransportErrorKind.network),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));

      transport.download = (_) async => TestDownloadResponse(
        contentLength: payload.length,
        body: Stream<List<int>>.value(payload),
      );
      await service.download(release, onProgress: (_, _) {});
      expect(File(apkPath).readAsBytesSync(), payload);
      expect(File(partPath).existsSync(), isFalse);
    });

    test('open 期间超时立即结束：迟到响应释放、清理 .part、可重试', () async {
      final payload = utf8Bytes(
        'legado-cross-android-apk-payload-timeout-open',
      );
      final release = androidReleaseFor(payload);
      final pending = Completer<AppUpdateDownloadResponse>();
      final transport = ScriptedTransport();
      transport.download = (_) => pending.future;
      final service = buildService(
        transport: transport,
        downloadTimeout: const Duration(milliseconds: 80),
      );

      await expectLater(
        service.download(release, onProgress: (_, _) {}),
        throwsUpdate('下载超时，请稍后重试'),
      ).timeout(const Duration(seconds: 2));
      expect(File(partPath).existsSync(), isFalse);
      expect(File(apkPath).existsSync(), isFalse);

      // 超时后迟到响应被释放，不影响下一次重试。
      final late = TestDownloadResponse(
        contentLength: payload.length,
        body: Stream<List<int>>.value(payload.sublist(0, 3)),
      );
      pending.complete(late);
      await waitUntil(() => late.closeCalls == 1, reason: '迟到响应应被释放');

      transport.download = (_) async => TestDownloadResponse(
        contentLength: payload.length,
        body: Stream<List<int>>.value(payload),
      );
      await service.download(release, onProgress: (_, _) {});
      expect(File(apkPath).readAsBytesSync(), payload);
      expect(File(partPath).existsSync(), isFalse);
    });

    test('两个实例同一目标路径互斥：拒绝并发且不误删持有者的 .part', () async {
      final payload = utf8Bytes(
        'legado-cross-android-apk-payload-two-instances',
      );
      final release = androidReleaseFor(payload);
      final manual = ManualDownloadResponse(contentLength: payload.length);
      final transportA = ScriptedTransport();
      transportA.download = (_) async => manual;
      final transportB = ScriptedTransport();
      final serviceA = buildService(transport: transportA);
      final serviceB = buildService(transport: transportB);

      final futureA = serviceA.download(release, onProgress: (_, _) {});
      await waitUntil(
        () => transportA.downloadCalls.length == 1,
        reason: '等待 A 打开',
      );
      manual.add(payload.sublist(0, 5));
      await waitUntil(
        () => File(partPath).existsSync(),
        reason: 'A 应已创建 .part',
      );

      await expectLater(
        serviceB.download(release, onProgress: (_, _) {}),
        throwsUpdate('已有下载任务在进行中'),
      );
      expect(transportB.downloadCalls, isEmpty);
      expect(
        File(partPath).existsSync(),
        isTrue,
        reason: '被拒绝的 B 不得清理 A 的 .part',
      );

      serviceA.cancelDownload();
      await expectLater(futureA, throwsUpdate('下载已取消'));
      expect(File(partPath).existsSync(), isFalse);

      // 租约释放后 B 可正常下载同一目标路径。
      transportB.download = (_) async => TestDownloadResponse(
        contentLength: payload.length,
        body: Stream<List<int>>.value(payload),
      );
      await serviceB.download(release, onProgress: (_, _) {});
      expect(File(apkPath).readAsBytesSync(), payload);
      expect(File(partPath).existsSync(), isFalse);
    });

    test('两个实例在不同临时目录可并行下载，互不影响', () async {
      final payloadA = utf8Bytes('legado-cross-apk-instance-a');
      final payloadB = utf8Bytes('legado-cross-apk-instance-b');
      final releaseA = androidReleaseFor(payloadA);
      final releaseB = androidReleaseFor(
        payloadB,
        version: '1.0.2',
        build: 3,
        tag: 'v1.0.2+3',
      );
      final pendingA = Completer<AppUpdateDownloadResponse>();
      final transportA = ScriptedTransport();
      transportA.download = (_) => pendingA.future;
      final serviceA = buildService(transport: transportA);

      final otherTemp = await Directory.systemTemp.createTemp(
        'legado_app_update_other_',
      );
      addTearDown(() async {
        if (await otherTemp.exists()) await otherTemp.delete(recursive: true);
      });
      final otherApk = File(
        '${otherTemp.path}${Platform.pathSeparator}app_updates'
        '${Platform.pathSeparator}$androidAsset',
      );
      final transportB = ScriptedTransport();
      transportB.download = (_) async => TestDownloadResponse(
        contentLength: payloadB.length,
        body: Stream<List<int>>.value(payloadB),
      );
      final serviceB = AndroidAppUpdateService(
        transport: transportB,
        temporaryDirectoryProvider: () async => otherTemp,
      );

      final futureA = serviceA.download(releaseA, onProgress: (_, _) {});
      await waitUntil(
        () => transportA.downloadCalls.length == 1,
        reason: '等待 A 打开',
      );

      await serviceB.download(releaseB, onProgress: (_, _) {});
      expect(otherApk.readAsBytesSync(), payloadB);

      serviceA.cancelDownload();
      await expectLater(futureA, throwsUpdate('下载已取消'));
      expect(File(partPath).existsSync(), isFalse);
    });
  });

  group('Android 安装', () {
    final payload = utf8Bytes('legado-cross-android-apk-payload');
    final release = androidReleaseFor(payload);

    test('安装包存在且校验通过：调用 installApk 并返回状态', () async {
      await writeApk(payload);
      for (final entry in <String, AppInstallStatus>{
        'permissionRequired': AppInstallStatus.permissionRequired,
        'installerOpened': AppInstallStatus.installerOpened,
      }.entries) {
        channelHandler = (call) async => entry.key;
        channelCalls.clear();
        final service = buildService(transport: ScriptedTransport());

        final status = await service.install(release);

        expect(status, entry.value);
        expect(channelCalls.length, 1);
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
      final service = buildService(transport: ScriptedTransport());

      final status = await service.install(noBuild);

      expect(status, AppInstallStatus.installerOpened);
      final args = channelCalls.single.arguments as Map<Object?, Object?>;
      expect(args.containsKey('build'), isTrue);
      expect(args['build'], isNull);
      expect(args['version'], '1.0.1');
    });

    test('尚未下载安装包时报错且不调用原生', () async {
      final service = buildService(transport: ScriptedTransport());

      await expectLater(
        service.install(release),
        throwsUpdate('尚未下载安装包，请先下载更新'),
      );
      expect(channelCalls, isEmpty);
    });

    test('本地安装包长度或 SHA-256 不匹配时报错且不调用原生', () async {
      await writeApk(utf8Bytes('tampered-apk'));
      final service = buildService(transport: ScriptedTransport());

      await expectLater(
        service.install(release),
        throwsUpdate('安装包校验失败，请重新下载'),
      );
      expect(channelCalls, isEmpty);

      // 长度一致但内容不同。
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
      final manual = ManualDownloadResponse();
      final transport = ScriptedTransport();
      transport.download = (_) async => manual;
      final service = buildService(transport: transport);

      final downloading = service.download(release, onProgress: (_, _) {});
      await expectLater(service.install(release), throwsUpdate('请等待下载完成后再安装'));

      service.cancelDownload();
      await expectLater(downloading, throwsUpdate('下载已取消'));
      expect(channelCalls, isEmpty);
    });

    test('临时目录不可用时的安装提示', () async {
      final service = AndroidAppUpdateService(
        transport: ScriptedTransport(),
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
      final service = buildService(transport: ScriptedTransport());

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
        final service = buildService(transport: ScriptedTransport());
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
      final service = buildService(transport: ScriptedTransport());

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
        url: Uri.parse(
          'https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.1+2/$windowsAsset',
        ),
        sizeBytes: release.sizeBytes,
        sha256: release.sha256,
      );
      final service = buildService(transport: ScriptedTransport());

      await expectLater(service.install(invalid), throwsUpdate('更新包信息无效'));
      expect(channelCalls, isEmpty);
    });
  });
}
