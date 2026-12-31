import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_manager.dart';
import 'package:legado_cross/services/app_update/app_update_models.dart';
import 'package:legado_cross/services/app_update/app_update_scheduler.dart';
import 'package:legado_cross/services/app_update/app_update_store.dart';

import 'app_update_manager_test.dart'
    show FakeAppUpdateService, FakeClock, ManualTimers, testRelease;

void main() {
  late Directory tempDir;
  late AppUpdateStore store;
  late FakeClock clock;
  late ManualTimers managerTimers;
  late ManualTimers schedulerTimers;
  late FakeAppUpdateService service;
  late AppUpdateManager manager;
  late List<AppUpdateScheduler> createdSchedulers;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'app_update_scheduler_test_',
    );
    store = AppUpdateStore(supportDir: tempDir);
    clock = FakeClock(DateTime.utc(2027, 1, 1, 12));
    managerTimers = ManualTimers();
    schedulerTimers = ManualTimers();
    service = FakeAppUpdateService();
    createdSchedulers = <AppUpdateScheduler>[];
    manager = AppUpdateManager(
      service: service,
      store: store,
      now: clock.call,
      timerFactory: managerTimers.create,
    );
    await manager.initialize();
  });

  tearDown(() async {
    for (final scheduler in createdSchedulers) {
      scheduler.dispose();
    }
    await manager.flushPersistence();
    manager.dispose();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  AppUpdateScheduler newScheduler({
    Duration interval = const Duration(hours: 24),
    Duration initialDelay = const Duration(seconds: 3),
  }) {
    final scheduler = AppUpdateScheduler(
      manager: manager,
      interval: interval,
      initialDelay: initialDelay,
      now: clock.call,
      timerFactory: schedulerTimers.create,
    );
    createdSchedulers.add(scheduler);
    return scheduler;
  }

  group('默认参数与状态', () {
    test('默认 24h 周期与 3s 首检延迟', () {
      final scheduler = newScheduler();
      expect(scheduler.interval, const Duration(hours: 24));
      expect(scheduler.initialDelay, const Duration(seconds: 3));
      expect(appUpdateSchedulerInterval, const Duration(hours: 24));
      expect(appUpdateSchedulerInitialDelay, const Duration(seconds: 3));
      expect(scheduler.isStarted, isFalse);
      expect(scheduler.isDisposed, isFalse);
      expect(scheduler.now, clock.now);
      expect(schedulerTimers.activeCount, 0);
    });
  });

  group('周期调度', () {
    test('start 延迟 3s 首检，之后每 24h 自动检查且不自动下载', () async {
      service.checkResult = testRelease();
      final scheduler = newScheduler();
      scheduler.start();
      expect(scheduler.isStarted, isTrue);
      expect(schedulerTimers.activeCount, 1);
      final firstTimer = schedulerTimers.lastActive;
      expect(firstTimer.delay, const Duration(seconds: 3));
      expect(service.checkCalls, 0);

      clock.advance(const Duration(seconds: 3));
      firstTimer.fire();
      await pumpEventQueue();
      expect(service.checkCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.newVersionPrompt, isTrue);
      expect(service.downloadCalls, 0);
      expect(schedulerTimers.activeCount, 1);
      expect(schedulerTimers.lastActive.delay, const Duration(hours: 24));

      final secondTimer = schedulerTimers.lastActive;
      clock.advance(const Duration(hours: 24));
      secondTimer.fire();
      await pumpEventQueue();
      expect(service.checkCalls, 2);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.newVersionPrompt, isFalse);
      expect(service.downloadCalls, 0);
      expect(schedulerTimers.lastActive.delay, const Duration(hours: 24));
    });

    test('start 幂等，重复调用不重复排程', () {
      final scheduler = newScheduler();
      scheduler.start();
      scheduler.start();
      expect(schedulerTimers.timers.length, 1);
      expect(schedulerTimers.activeCount, 1);
    });

    test('可注入 interval 与 initialDelay', () async {
      service.checkResult = testRelease();
      final scheduler = newScheduler(
        interval: const Duration(hours: 1),
        initialDelay: const Duration(seconds: 5),
      );
      scheduler.start();
      expect(schedulerTimers.lastActive.delay, const Duration(seconds: 5));
      clock.advance(const Duration(seconds: 5));
      schedulerTimers.lastActive.fire();
      await pumpEventQueue();
      expect(service.checkCalls, 1);
      expect(schedulerTimers.lastActive.delay, const Duration(hours: 1));
    });

    test('dispose 取消计时器，之后不再自动检查或响应恢复', () async {
      service.checkResult = testRelease();
      final scheduler = newScheduler();
      scheduler.start();
      final timer = schedulerTimers.lastActive;
      scheduler.dispose();
      expect(scheduler.isDisposed, isTrue);
      expect(scheduler.isStarted, isFalse);
      expect(timer.active, isFalse);
      expect(schedulerTimers.activeCount, 0);

      clock.advance(const Duration(seconds: 3));
      timer.fire();
      await pumpEventQueue();
      expect(service.checkCalls, 0);

      scheduler.start();
      scheduler.onAppResumed();
      await pumpEventQueue();
      expect(schedulerTimers.activeCount, 0);
      expect(service.checkCalls, 0);
    });
  });

  group('前台恢复', () {
    test('onAppResumed 触发 maybeAutoCheck 并遵守 24h 节流', () async {
      service.checkResult = testRelease();
      final scheduler = newScheduler();
      scheduler.onAppResumed();
      await pumpEventQueue();
      expect(service.checkCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(schedulerTimers.activeCount, 0);

      clock.advance(const Duration(hours: 1));
      scheduler.onAppResumed();
      await pumpEventQueue();
      expect(service.checkCalls, 1);

      clock.advance(const Duration(hours: 23));
      scheduler.onAppResumed();
      await pumpEventQueue();
      expect(service.checkCalls, 2);
      expect(manager.newVersionPrompt, isFalse);
      expect(service.downloadCalls, 0);
    });

    test('onAppResumed 触发到期重试且不重置 retryCount', () async {
      service.checkResult = testRelease();
      await manager.checkNow(manual: true);
      expect(manager.phase, AppUpdateManagerPhase.available);
      service.onDownload = (release, onProgress) async {
        if (service.downloadCalls == 1) {
          throw const AppUpdateException('下载失败，请检查网络后重试');
        }
        onProgress(release.sizeBytes, release.sizeBytes);
      };
      await manager.download();
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(manager.nextRetryAt, clock.now.add(const Duration(seconds: 2)));
      expect(managerTimers.activeCount, 1);

      final scheduler = newScheduler();
      scheduler.onAppResumed();
      await pumpEventQueue();
      expect(service.downloadCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(managerTimers.activeCount, 1);

      clock.advance(const Duration(seconds: 2));
      scheduler.onAppResumed();
      await pumpEventQueue();
      expect(service.downloadCalls, 2);
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(managerTimers.activeCount, 0);
    });
  });
}
