import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/reader_download/reader_download_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(kReaderDownloadChannelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Object? platformError;

  setUp(() {
    calls.clear();
    platformError = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final error = platformError;
      if (error != null) throw error;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('通道名与方法名是约定值', () {
    expect(kReaderDownloadChannelName, 'legado/reader_download');
    expect(kReaderDownloadStartForegroundMethod, 'startForeground');
    expect(kReaderDownloadUpdateProgressMethod, 'updateProgress');
    expect(kReaderDownloadStopMethod, 'stop');
  });

  test('Android：startForeground / updateProgress / stop 转发到原生通道', () async {
    final bridge = ReaderDownloadBridge(
      platform: TargetPlatform.android,
      channel: channel,
    );
    expect(bridge.isSupported, isTrue);

    await bridge.startForeground(bookId: 'b1', title: '测试书', total: 10);
    await bridge.updateProgress(bookId: 'b1', title: '测试书', total: 10, done: 3);
    await bridge.stop(bookId: 'b1');

    expect(calls.map((call) => call.method).toList(), <String>[
      'startForeground',
      'updateProgress',
      'stop',
    ]);
    expect(calls[0].arguments, <String, Object?>{
      'bookId': 'b1',
      'title': '测试书',
      'total': 10,
    });
    expect(calls[1].arguments, <String, Object?>{
      'bookId': 'b1',
      'title': '测试书',
      'total': 10,
      'done': 3,
    });
    expect(calls[2].arguments, <String, Object?>{'bookId': 'b1'});
  });

  test('非 Android 平台：全部空操作，不调用原生通道', () async {
    for (final platform in <TargetPlatform>[
      TargetPlatform.iOS,
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    ]) {
      final bridge = ReaderDownloadBridge(platform: platform, channel: channel);
      expect(bridge.isSupported, isFalse);
      await bridge.startForeground(bookId: 'b1', title: '测试书', total: 10);
      await bridge.updateProgress(
        bookId: 'b1',
        title: '测试书',
        total: 10,
        done: 1,
      );
      await bridge.stop(bookId: 'b1');
    }
    expect(calls, isEmpty);
  });

  test('Android：原生报错被吞掉，不向外抛出', () async {
    platformError = PlatformException(code: 'notificationDenied');
    final bridge = ReaderDownloadBridge(
      platform: TargetPlatform.android,
      channel: channel,
    );

    await expectLater(
      bridge.startForeground(bookId: 'b1', title: '测试书', total: 2),
      completes,
    );
    await expectLater(
      bridge.updateProgress(bookId: 'b1', title: '测试书', total: 2, done: 1),
      completes,
    );
    await expectLater(bridge.stop(bookId: 'b1'), completes);

    expect(calls, hasLength(3), reason: '每次调用都真的尝试过原生通道');
  });

  test('Android：原生未实现（无处理器）时同样不抛出', () async {
    messenger.setMockMethodCallHandler(channel, null);
    final bridge = ReaderDownloadBridge(
      platform: TargetPlatform.android,
      channel: channel,
    );

    await expectLater(
      bridge.startForeground(bookId: 'b1', title: '测试书', total: 2),
      completes,
    );
    await expectLater(bridge.stop(bookId: 'b1'), completes);
  });
}
