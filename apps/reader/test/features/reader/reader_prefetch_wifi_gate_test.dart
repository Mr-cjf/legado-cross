/// 仅 WiFi 预加载门控（`ReaderSettings.preloadWifiOnly`）验证：
/// - 门控只作用于 ReaderController.prefetchAfter（正文与图片预加载），不影响
///   当前章加载与整本下载；
/// - 非 WiFi 且开关开启时连正文预取也不触发；
/// - 探测失败 / 超时 / 异常一律放行（fail-open）。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/platform/network_type_probe.dart';
import 'package:legado_cross/features/reader/data/reader_content_repository.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';

final DateTime _fixedNow = DateTime.fromMillisecondsSinceEpoch(1700000000000);

final BookshelfBook _book = BookshelfBook(
  id: BookshelfBook.networkId('https://text.test', 'https://text.test/book/1'),
  title: '雾港来信',
  author: '林舟',
  origin: BookOrigin.network,
  sourceUrl: 'https://text.test',
  bookUrl: 'https://text.test/book/1',
  addedAt: _fixedNow,
);

class _RecordingContentRepository extends ReaderContentRepository {
  _RecordingContentRepository(ReaderStorage storage) : super(storage: storage);

  final List<({int count, int imageCount})> calls =
      <({int count, int imageCount})>[];

  @override
  Future<void> prefetchAfter(
    ContentBookRef ref,
    int currentIndex, {
    required int count,
    int imageCount = 0,
  }) async {
    calls.add((count: count, imageCount: imageCount));
  }
}

class _GateController extends ReaderController {
  _GateController({
    required super.storage,
    required this.repository,
    super.isWifiOrUnknown,
  });

  final _RecordingContentRepository repository;

  @override
  ReaderContentRepository get content => repository;
}

Future<
  ({
    _GateController controller,
    _RecordingContentRepository repository,
    List<int> probeCalls,
  })
>
_setUp({bool wifiOnly = true, WifiOrUnknownProbe? probe}) async {
  final storage = InMemoryReaderStorage();
  final repository = _RecordingContentRepository(storage);
  final probeCalls = <int>[];
  final controller = _GateController(
    storage: storage,
    repository: repository,
    isWifiOrUnknown: () {
      probeCalls.add(1);
      return (probe ?? () async => true)();
    },
  );
  addTearDown(controller.dispose);
  await controller.load();
  await controller.updateSettings(
    controller.settings.copyWith(preloadWifiOnly: wifiOnly),
  );
  return (
    controller: controller,
    repository: repository,
    probeCalls: probeCalls,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ReaderController.prefetchAfter 仅 WiFi 门控', () {
    test('preloadWifiOnly=false：不探测，照常预取正文与图片参数', () async {
      final env = await _setUp(wifiOnly: false, probe: () async => false);
      await env.controller.prefetchAfter(_book, 0);

      expect(env.probeCalls, isEmpty, reason: '开关关闭时不检测网络');
      expect(env.repository.calls, <({int count, int imageCount})>[
        (count: 1, imageCount: 2),
      ]);
    });

    test('preloadWifiOnly=true + 非 WiFi：正文与图片预取一并跳过', () async {
      final env = await _setUp(wifiOnly: true, probe: () async => false);
      await env.controller.prefetchAfter(_book, 0);

      expect(env.probeCalls, hasLength(1));
      expect(env.repository.calls, isEmpty, reason: '非 WiFi 时连正文预取也不触发');
    });

    test('preloadWifiOnly=true + WiFi：照常预取', () async {
      final env = await _setUp(wifiOnly: true, probe: () async => true);
      await env.controller.prefetchAfter(_book, 0);

      expect(env.probeCalls, hasLength(1));
      expect(env.repository.calls, <({int count, int imageCount})>[
        (count: 1, imageCount: 2),
      ]);
    });

    test('preloadWifiOnly=true + 探测异步抛异常：放行（fail-open）', () async {
      final env = await _setUp(
        wifiOnly: true,
        probe: () async => throw StateError('probe failed'),
      );
      await env.controller.prefetchAfter(_book, 0);

      expect(env.repository.calls, hasLength(1));
    });

    test('preloadWifiOnly=true + 探测同步抛异常：放行（fail-open）', () async {
      final env = await _setUp(
        wifiOnly: true,
        probe: () => throw StateError('sync probe failed'),
      );
      await env.controller.prefetchAfter(_book, 0);

      expect(env.repository.calls, hasLength(1));
    });

    test('preloadWifiOnly=true + 探测超时：放行（fail-open）', () async {
      final env = await _setUp(
        wifiOnly: true,
        probe: () => Completer<bool>().future,
      );
      await env.controller.prefetchAfter(_book, 0);

      expect(env.repository.calls, hasLength(1));
    });

    test('preloadChapterCount=0：不探测也不预取', () async {
      final env = await _setUp(wifiOnly: true, probe: () async => false);
      await env.controller.updateSettings(
        env.controller.settings.copyWith(preloadChapterCount: 0),
      );
      await env.controller.prefetchAfter(_book, 0);

      expect(env.probeCalls, isEmpty);
      expect(env.repository.calls, isEmpty);
    });

    test('整本下载运行中：不预取也不探测（与开关无关）', () async {
      final env = await _setUp(wifiOnly: true, probe: () async => true);
      env.controller.downloadRunning = (_) => true;
      await env.controller.prefetchAfter(_book, 0);

      expect(env.probeCalls, isEmpty);
      expect(env.repository.calls, isEmpty);
    });
  });

  group('NetworkTypeProbe', () {
    const channel = MethodChannel('test/network_type_probe');
    late TestDefaultBinaryMessenger messenger;

    setUp(() {
      messenger = TestDefaultBinaryMessengerBinding
          .instance
          .defaultBinaryMessenger;
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('非 Android 平台直接放行，不访问通道', () async {
      final probe = NetworkTypeProbe(channel: channel, isAndroid: () => false);
      expect(await probe.isWifiOrUnknown(), isTrue);
    });

    test('Android：原生返回 WiFi → true', () async {
      String? method;
      messenger.setMockMethodCallHandler(channel, (call) async {
        method = call.method;
        return true;
      });
      final probe = NetworkTypeProbe(channel: channel, isAndroid: () => true);
      expect(await probe.isWifiOrUnknown(), isTrue);
      expect(method, 'isWifi');
    });

    test('Android：原生返回非 WiFi → false', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => false);
      final probe = NetworkTypeProbe(channel: channel, isAndroid: () => true);
      expect(await probe.isWifiOrUnknown(), isFalse);
    });

    test('Android：原生返回 null（无法判断）→ true', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      final probe = NetworkTypeProbe(channel: channel, isAndroid: () => true);
      expect(await probe.isWifiOrUnknown(), isTrue);
    });

    test('Android：通道缺失（MissingPluginException）→ true', () async {
      final probe = NetworkTypeProbe(channel: channel, isAndroid: () => true);
      expect(await probe.isWifiOrUnknown(), isTrue);
    });

    test('Android：原生抛 PlatformException → true', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'boom'),
      );
      final probe = NetworkTypeProbe(channel: channel, isAndroid: () => true);
      expect(await probe.isWifiOrUnknown(), isTrue);
    });

    test('Android：原生超时 → true', () async {
      final never = Completer<bool>();
      messenger.setMockMethodCallHandler(channel, (call) => never.future);
      final probe = NetworkTypeProbe(
        channel: channel,
        timeout: const Duration(milliseconds: 20),
        isAndroid: () => true,
      );
      expect(await probe.isWifiOrUnknown(), isTrue);
    });

    test('平台判断自身抛异常 → true', () async {
      final probe = NetworkTypeProbe(
        channel: channel,
        isAndroid: () => throw StateError('platform failed'),
      );
      expect(await probe.isWifiOrUnknown(), isTrue);
    });
  });
}
