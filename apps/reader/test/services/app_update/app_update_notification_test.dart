/// 应用更新管理器 × 通知服务集成测试：
/// - 下载进度按 500ms / 1% 节流调用 `showProgress`；
/// - 进入校验转 indeterminate；完成 → `showComplete`；失败 → `showFailed`；
/// - 取消 / 清理 → `dismiss`；原生 `cancelRequested` 触发取消下载。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_manager.dart';
import 'package:legado_cross/services/app_update/app_update_notifier.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';
import 'package:legado_cross/services/app_update/app_update_store.dart';

/// 测试用合法 SHA-256（64 位小写十六进制）。
final String testSha = List<String>.filled(64, 'a').join();

/// 可控时钟。
class FakeClock {
  FakeClock(this.now);

  DateTime now;

  DateTime call() => now;

  void advance(Duration duration) {
    now = now.add(duration);
  }
}

/// 手动触发的假计时器。
class ManualTimer implements AppUpdateTimerHandle {
  ManualTimer(this.delay, this.callback);

  final Duration delay;
  final void Function() callback;
  bool cancelled = false;

  @override
  void cancel() {
    cancelled = true;
  }

  void fire() {
    if (cancelled) return;
    cancelled = true;
    callback();
  }
}

/// 统一创建并记录手动计时器。
class ManualTimers {
  final List<ManualTimer> timers = <ManualTimer>[];

  AppUpdateTimerHandle create(Duration duration, void Function() callback) {
    final timer = ManualTimer(duration, callback);
    timers.add(timer);
    return timer;
  }
}

/// 可控的假更新服务。
class FakeAppUpdateService implements AppUpdateService {
  @override
  AppUpdatePlatform get platform => AppUpdatePlatform.android;

  AppVersion currentVersionValue = const AppVersion('1.0.0', 1);
  AppRelease? checkResult;

  Future<void> Function(
    AppRelease release,
    void Function(int received, int total) onProgress,
  )?
  onDownload;

  int cancelDownloadCalls = 0;

  @override
  Future<AppVersion> currentVersion() async => currentVersionValue;

  @override
  Future<AppRelease?> check(AppVersion current) async => checkResult;

  @override
  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {
    final handler = onDownload;
    if (handler != null) {
      await handler(release, onProgress);
      return;
    }
    onProgress(release.sizeBytes, release.sizeBytes);
  }

  @override
  void cancelDownload() {
    cancelDownloadCalls++;
  }

  @override
  Future<AppInstallStatus> install(AppRelease release) async =>
      AppInstallStatus.installerOpened;

  @override
  Future<void> openInstallSettings() async {}

  @override
  Future<void> openDownload(AppRelease release) async {}
}

/// 构造一个合法的测试发行版。
AppRelease testRelease({
  String version = '1.1.0',
  int? build = 2,
  String tag = 'v1.1.0+2',
  int sizeBytes = 4096,
}) => AppRelease(
  version: AppVersion(version, build),
  tag: tag,
  url: Uri.parse(appUpdateAssetUrl(tag, appUpdateAndroidAssetName)),
  sizeBytes: sizeBytes,
  sha256: testSha,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(kAppUpdateNotificationChannelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final codec = const StandardMethodCodec();

  late Directory tempDir;
  late AppUpdateStore store;
  late FakeClock clock;
  late ManualTimers timers;
  late FakeAppUpdateService service;
  late List<MethodCall> calls;
  late AppUpdateManager manager;

  /// 模拟原生侧 `invokeMethod('cancelRequested')`。
  Future<void> deliverCancelRequested() async {
    await messenger.handlePlatformMessage(
      kAppUpdateNotificationChannelName,
      codec.encodeMethodCall(const MethodCall('cancelRequested')),
      (_) {},
    );
  }

  List<String> methodNames() => calls.map((call) => call.method).toList();

  List<Map<Object?, Object?>> argsOf(String method) => calls
      .where((call) => call.method == method)
      .map((call) => call.arguments as Map<Object?, Object?>)
      .toList();

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'app_update_notification_test_',
    );
    store = AppUpdateStore(supportDir: tempDir);
    clock = FakeClock(DateTime.utc(2027, 1, 1, 12));
    timers = ManualTimers();
    service = FakeAppUpdateService();
    calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    manager = AppUpdateManager(
      service: service,
      store: store,
      now: clock.call,
      timerFactory: timers.create,
      exitApp: (code) {},
      supportDirectoryProvider: () async => tempDir,
      notifier: AppUpdateNotifier(channel: channel),
    );
  });

  tearDown(() async {
    await manager.flushPersistence();
    manager.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<void> prepareDownload() async {
    service.checkResult = testRelease();
    await manager.initialize();
    await manager.checkNow();
    expect(manager.phase, AppUpdateManagerPhase.available);
    calls.clear();
  }

  test('下载进度按 500ms / 1% 节流，进入校验转 indeterminate', () async {
    await prepareDownload();
    service.onDownload = (release, onProgress) async {
      onProgress(1024, release.sizeBytes); // 25%：首次变化，立即通知
      clock.advance(const Duration(milliseconds: 100));
      onProgress(1050, release.sizeBytes); // 变化 <1%、<500ms：合并
      clock.advance(const Duration(milliseconds: 100));
      onProgress(1060, release.sizeBytes); // 变化 <1%、<500ms：合并
      clock.advance(const Duration(milliseconds: 600));
      onProgress(1070, release.sizeBytes); // 超过 500ms：刷新
      onProgress(1075, release.sizeBytes); // 变化 <1%、<500ms：合并
      onProgress(release.sizeBytes, release.sizeBytes); // 100% → 校验中
    };

    await manager.download();
    await pumpEventQueue();

    expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
    expect(methodNames(), <String>[
      'showProgress', // 开始下载（0%）
      'showProgress', // 25%
      'showProgress', // 约 26%（超过 500ms）
      'showProgress', // 校验中（indeterminate）
      'showComplete', // 下载完成
    ]);

    final progressArgs = argsOf('showProgress');
    expect(progressArgs[0]['title'], '正在下载更新');
    expect(progressArgs[0]['body'], contains('v1.1.0+2'));
    expect(progressArgs[0]['body'], contains('0%'));
    expect(progressArgs[0]['progress'], 0.0);
    expect(progressArgs[0]['indeterminate'], isFalse);
    expect(progressArgs[0]['cancellable'], isTrue);

    expect(progressArgs[1]['progress'], closeTo(0.25, 0.0001));
    expect(progressArgs[1]['body'], contains('25%'));

    expect(progressArgs[2]['progress'], closeTo(1070 / 4096, 0.0001));
    expect(progressArgs[2]['body'], contains('26%'));

    expect(progressArgs[3]['indeterminate'], isTrue);
    expect(progressArgs[3]['progress'], isNull);
    expect(progressArgs[3]['body'], contains('v1.1.0+2'));
    expect(progressArgs[3]['title'], '正在校验更新');

    final completeArgs = argsOf('showComplete').single;
    expect(completeArgs['title'], '更新已下载完成');
    expect(completeArgs['body'], contains('v1.1.0+2'));
  });

  test('下载完成显示完成通知', () async {
    await prepareDownload();

    await manager.download();
    await pumpEventQueue();

    final complete = argsOf('showComplete').single;
    expect(complete['body'], contains('v1.1.0+2'));
    expect(complete['body'], contains('已下载完成'));
    expect(methodNames().last, 'showComplete');
  });

  test('下载失败显示失败通知（含版本与原因）', () async {
    await prepareDownload();
    service.onDownload = (release, onProgress) async {
      onProgress(1024, release.sizeBytes);
      throw const AppUpdateException('下载更新失败，请检查网络后重试');
    };

    await manager.download();
    await pumpEventQueue();

    expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
    final failed = argsOf('showFailed').single;
    expect(failed['title'], '更新下载失败');
    expect(failed['body'], contains('v1.1.0+2'));
    expect(failed['body'], contains('下载更新失败，请检查网络后重试'));
    expect(methodNames().last, 'showFailed');
  });

  test('取消下载清除通知', () async {
    await prepareDownload();
    final gate = Completer<void>();
    service.onDownload = (release, onProgress) async {
      onProgress(1024, release.sizeBytes);
      await gate.future;
    };

    final downloading = manager.download();
    await pumpEventQueue();
    expect(methodNames(), contains('showProgress'));
    expect(argsOf('showProgress').any((args) => args['progress'] == 0.0), isTrue);

    await manager.cancelDownload();
    await pumpEventQueue();

    expect(manager.phase, AppUpdateManagerPhase.cancelled);
    expect(methodNames().last, 'dismiss');
    expect(methodNames(), isNot(contains('showComplete')));

    gate.complete();
    await downloading;
  });

  test('原生 cancelRequested 触发取消下载并清除通知', () async {
    await prepareDownload();
    final gate = Completer<void>();
    service.onDownload = (release, onProgress) async {
      onProgress(1024, release.sizeBytes);
      await gate.future;
    };

    final downloading = manager.download();
    await pumpEventQueue();
    expect(service.cancelDownloadCalls, 0);

    await deliverCancelRequested();
    await pumpEventQueue();

    expect(service.cancelDownloadCalls, 1);
    expect(manager.phase, AppUpdateManagerPhase.cancelled);
    expect(methodNames().last, 'dismiss');

    gate.complete();
    await downloading;
  });
}
