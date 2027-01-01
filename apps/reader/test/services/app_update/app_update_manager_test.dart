import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_desktop.dart'
    show desktopApplyResultPath;
import 'package:legado_cross/services/app_update/app_update_manager.dart';
import 'package:legado_cross/services/app_update/app_update_models.dart';
import 'package:legado_cross/services/app_update/app_update_retry.dart';
import 'package:legado_cross/services/app_update/app_update_store.dart';
import 'package:legado_cross/services/app_update/app_update_transport.dart';

/// 64 位小写十六进制假 SHA-256（仅测试用）。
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

  bool get active => !cancelled;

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

  int get activeCount => timers.where((timer) => timer.active).length;

  ManualTimer get lastActive => timers.lastWhere((timer) => timer.active);
}

/// 可控的假更新服务：记录每次调用，并允许按脚本返回成功/失败/进度。
class FakeAppUpdateService implements AppUpdateService {
  FakeAppUpdateService({this.platform = AppUpdatePlatform.android});

  @override
  final AppUpdatePlatform platform;

  AppVersion currentVersionValue = const AppVersion('1.0.0', 1);
  Object? currentVersionError;
  int currentVersionCalls = 0;

  Future<AppRelease?> Function(AppVersion current)? onCheck;
  AppRelease? checkResult;
  Object? checkError;
  int checkCalls = 0;
  final List<AppVersion> checkedVersions = <AppVersion>[];

  Future<void> Function(
    AppRelease release,
    void Function(int received, int total) onProgress,
  )?
  onDownload;
  int downloadCalls = 0;
  final List<AppRelease> downloadedReleases = <AppRelease>[];
  void Function()? onCancelDownload;
  int cancelDownloadCalls = 0;

  Future<AppInstallStatus> Function(AppRelease release)? onInstall;
  AppInstallStatus installResult = AppInstallStatus.installerOpened;
  Object? installError;
  int installCalls = 0;
  final List<AppRelease> installedReleases = <AppRelease>[];

  Future<void> Function()? onOpenInstallSettings;
  Object? openInstallSettingsError;
  int openInstallSettingsCalls = 0;

  Future<void> Function(AppRelease release)? onOpenDownload;
  Object? openDownloadError;
  int openDownloadCalls = 0;
  final List<AppRelease> openedDownloads = <AppRelease>[];

  @override
  Future<AppVersion> currentVersion() async {
    currentVersionCalls++;
    final error = currentVersionError;
    if (error != null) throw error;
    return currentVersionValue;
  }

  @override
  Future<AppRelease?> check(AppVersion current) async {
    checkCalls++;
    checkedVersions.add(current);
    final handler = onCheck;
    if (handler != null) return handler(current);
    final error = checkError;
    if (error != null) throw error;
    return checkResult;
  }

  @override
  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {
    downloadCalls++;
    downloadedReleases.add(release);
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
    onCancelDownload?.call();
  }

  @override
  Future<AppInstallStatus> install(AppRelease release) async {
    installCalls++;
    installedReleases.add(release);
    final handler = onInstall;
    if (handler != null) return handler(release);
    final error = installError;
    if (error != null) throw error;
    return installResult;
  }

  @override
  Future<void> openInstallSettings() async {
    openInstallSettingsCalls++;
    final handler = onOpenInstallSettings;
    if (handler != null) {
      await handler();
      return;
    }
    final error = openInstallSettingsError;
    if (error != null) throw error;
  }

  @override
  Future<void> openDownload(AppRelease release) async {
    openDownloadCalls++;
    openedDownloads.add(release);
    final handler = onOpenDownload;
    if (handler != null) {
      await handler(release);
      return;
    }
    final error = openDownloadError;
    if (error != null) throw error;
  }
}

/// 构造一个合法的测试发行版。
AppRelease testRelease({
  String version = '1.1.0',
  int? build = 2,
  String tag = 'v1.1.0+2',
  int sizeBytes = 4096,
  AppUpdatePlatform platform = AppUpdatePlatform.android,
}) {
  final assetName = platform.assetName ?? appUpdateAndroidAssetName;
  return AppRelease(
    version: AppVersion(version, build),
    tag: tag,
    url: Uri.parse(appUpdateAssetUrl(tag, assetName)),
    sizeBytes: sizeBytes,
    sha256: testSha,
  );
}

void main() {
  late Directory tempDir;
  late AppUpdateStore store;
  late FakeClock clock;
  late ManualTimers timers;
  late FakeAppUpdateService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('app_update_manager_test_');
    store = AppUpdateStore(supportDir: tempDir);
    clock = FakeClock(DateTime.utc(2027, 1, 1, 12));
    timers = ManualTimers();
    service = FakeAppUpdateService();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  AppUpdateManager createManager({
    Future<void> Function(Uri uri)? openReleasePageHandler,
    AppUpdateExitApp? exitApp,
    Future<Directory> Function()? supportDirectoryProvider,
    AppUpdateProcessRunner? processRunner,
  }) => AppUpdateManager(
    service: service,
    store: store,
    now: clock.call,
    timerFactory: timers.create,
    openReleasePageHandler: openReleasePageHandler,
    // 默认注入 no-op，避免测试进程被桌面安装的退出回调终止。
    exitApp: exitApp ?? (code) {},
    supportDirectoryProvider: supportDirectoryProvider,
    processRunner: processRunner,
  );

  Future<void> disposeManager(AppUpdateManager manager) async {
    await manager.flushPersistence();
    manager.dispose();
  }

  Future<AppUpdatePersistedState?> persistedState() async {
    final result = await store.load();
    return result.state;
  }

  /// 写入桌面替换脚本的结果文件（apply_result.json）。
  Future<void> writeApplyResult({
    required String status,
    String error = '',
  }) async {
    final file = File(desktopApplyResultPath(tempDir));
    await file.parent.create(recursive: true);
    await file.writeAsString(
      '{"status":"$status","error":"$error",'
      '"at":${DateTime.utc(2027, 1, 1, 12).millisecondsSinceEpoch}}',
    );
  }

  AppUpdatePersistedState stateWith({
    String? phase,
    String? operation,
    int retryCount = 0,
    DateTime? nextRetryAt,
    int receivedBytes = 0,
    DateTime? lastCheckedAt,
    String? lastPromptedTag,
    String? errorCode,
    String version = '1.1.0',
    int build = 2,
    String tag = 'v1.1.0+2',
    int assetSize = 4096,
    AppUpdatePlatform platform = AppUpdatePlatform.android,
    bool userDownloadAuthorized = true,
  }) => AppUpdatePersistedState(
    platform: platform.name,
    version: version,
    build: build,
    tag: tag,
    assetName: platform.assetName ?? appUpdateAndroidAssetName,
    assetSize: assetSize,
    assetSha256: testSha,
    receivedBytes: receivedBytes,
    phase: phase,
    operation: operation,
    userDownloadAuthorized: userDownloadAuthorized,
    retryCount: retryCount,
    nextRetryAt: nextRetryAt,
    lastCheckedAt: lastCheckedAt,
    lastPromptedTag: lastPromptedTag,
    errorCode: errorCode,
  );

  Future<AppUpdateManager> managerWithAvailable({int sizeBytes = 4096}) async {
    service.checkResult = testRelease(sizeBytes: sizeBytes);
    final manager = createManager();
    await manager.initialize();
    await manager.checkNow(manual: true);
    expect(manager.phase, AppUpdateManagerPhase.available);
    return manager;
  }

  Future<AppUpdateManager> managerWithDownloaded({int sizeBytes = 4096}) async {
    final manager = await managerWithAvailable(sizeBytes: sizeBytes);
    await manager.download();
    expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
    return manager;
  }

  group('初始化与持久化恢复', () {
    test('空存储初始化进入 idle 且无计时器', () async {
      final manager = createManager();
      await manager.initialize();
      expect(manager.initialized, isTrue);
      expect(manager.phase, AppUpdateManagerPhase.idle);
      expect(manager.release, isNull);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(manager.errorMessage, isNull);
      expect(manager.newVersionPrompt, isFalse);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });

    test('initialize 幂等且不重复恢复', () async {
      await store.save(stateWith(phase: 'installerOpened'));
      final manager = createManager();
      await manager.initialize();
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.installerOpened);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });

    test('恢复待确认安装与外链结果状态', () async {
      final cases = <(String, AppUpdateManagerPhase)>[
        ('readyToInstall', AppUpdateManagerPhase.readyToInstall),
        ('permissionRequired', AppUpdateManagerPhase.permissionRequired),
        ('installerOpened', AppUpdateManagerPhase.installerOpened),
        ('releasePageOpened', AppUpdateManagerPhase.releasePageOpened),
      ];
      for (final entry in cases) {
        await store.save(stateWith(phase: entry.$1));
        final manager = createManager();
        await manager.initialize();
        expect(manager.phase, entry.$2, reason: entry.$1);
        expect(manager.release, testRelease(), reason: entry.$1);
        expect(manager.retryCount, 0, reason: entry.$1);
        expect(manager.nextRetryAt, isNull, reason: entry.$1);
        expect(timers.activeCount, 0, reason: entry.$1);
        expect(
          manager.hasDownloadedRelease,
          entry.$1 != 'releasePageOpened',
          reason: entry.$1,
        );
        await disposeManager(manager);
      }
    });

    test('重启后自动继续未完成的下载（downloading）', () async {
      await store.save(
        stateWith(
          phase: 'downloading',
          operation: 'download',
          retryCount: 1,
          receivedBytes: 2048,
        ),
      );
      final manager = createManager();
      await manager.initialize();
      await pumpEventQueue();
      expect(service.downloadCalls, 1);
      expect(service.downloadedReleases.single, testRelease());
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(manager.release, testRelease());
      expect(manager.bytesReceived, 4096);
      expect(manager.totalBytes, 4096);
      expect(manager.pendingOperation, isNull);
      expect(manager.nextRetryAt, isNull);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });

    test('重启后自动继续未完成的校验（verifying）', () async {
      await store.save(
        stateWith(
          phase: 'verifying',
          operation: 'download',
          receivedBytes: 4096,
        ),
      );
      final manager = createManager();
      await manager.initialize();
      await pumpEventQueue();
      expect(service.downloadCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(manager.bytesReceived, 4096);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });

    test('重启续传不重置 retryCount：续传失败消耗下一次预算', () async {
      final t0 = clock.now;
      await store.save(
        stateWith(
          phase: 'downloading',
          operation: 'download',
          retryCount: 1,
          receivedBytes: 2048,
        ),
      );
      service.onDownload = (release, onProgress) async {
        throw const AppUpdateException('下载失败，请检查网络后重试');
      };
      final manager = createManager();
      await manager.initialize();
      await pumpEventQueue();
      expect(service.downloadCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 2);
      expect(manager.nextRetryAt, t0.add(const Duration(seconds: 5)));
      expect(manager.pendingOperation, AppUpdateOperation.download);
      expect(manager.errorMessage, '下载失败，请检查网络后重试');
      expect(timers.activeCount, 1);
      expect(timers.lastActive.delay, const Duration(seconds: 5));
      await disposeManager(manager);
    });

    test('重启时 downloading 但未授权下载：回到 available 不续传', () async {
      await store.save(
        stateWith(
          phase: 'downloading',
          operation: 'download',
          receivedBytes: 2048,
          userDownloadAuthorized: false,
        ),
      );
      final manager = createManager();
      await manager.initialize();
      await pumpEventQueue();
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.release, testRelease());
      expect(manager.bytesReceived, 0);
      expect(manager.totalBytes, 4096);
      expect(manager.pendingOperation, isNull);
      expect(service.downloadCalls, 0);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });

    test('重启时 downloading 但发行信息无效：回到静态阶段不续传', () async {
      await store.save(
        stateWith(
          phase: 'downloading',
          operation: 'download',
          retryCount: 1,
          receivedBytes: 2048,
        ).copyWith(tag: null),
      );
      final manager = createManager();
      await manager.initialize();
      await pumpEventQueue();
      expect(manager.phase, AppUpdateManagerPhase.idle);
      expect(manager.release, isNull);
      expect(manager.retryCount, 1);
      expect(manager.nextRetryAt, isNull);
      expect(manager.pendingOperation, isNull);
      expect(service.downloadCalls, 0);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });

    test('重启时 retryWaiting 但发行信息无效：清理残留进入 failed 不留无计时器等待', () async {
      final t0 = clock.now;
      await store.save(
        stateWith(
          phase: 'retryWaiting',
          operation: 'download',
          retryCount: 1,
          nextRetryAt: t0.add(const Duration(seconds: 2)),
        ).copyWith(tag: null),
      );
      final manager = createManager();
      await manager.initialize();
      await pumpEventQueue();
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.retryCount, 1);
      expect(manager.nextRetryAt, isNull);
      expect(manager.pendingOperation, isNull);
      expect(manager.errorMessage, '下载更新失败，请检查网络后重试');
      expect(service.downloadCalls, 0);
      expect(timers.activeCount, 0);
      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'failed');
      expect(saved.operation, isNull);
      expect(saved.retryCount, 1);
      expect(saved.nextRetryAt, isNull);
      await disposeManager(manager);
    });

    test('重启时 retryWaiting 无 release 进入 failed 后 retryNow 触发一次检查', () async {
      final t0 = clock.now;
      await store.save(
        stateWith(
          phase: 'retryWaiting',
          operation: 'download',
          retryCount: 1,
          nextRetryAt: t0.add(const Duration(seconds: 2)),
        ).copyWith(tag: null),
      );
      final manager = createManager();
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.pendingOperation, isNull);

      service.checkResult = testRelease();
      await manager.retryNow();
      expect(service.checkCalls, 1);
      expect(service.downloadCalls, 0);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.release, testRelease());
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'available');
      expect(saved.operation, isNull);
      await disposeManager(manager);
    });

    test('重启时 failed 保留的操作缺少发行信息：retryNow 改为重新检查回到 upToDate', () async {
      await store.save(
        stateWith(
          phase: 'failed',
          operation: 'download',
          retryCount: 3,
          errorCode: 'network',
        ).copyWith(tag: null),
      );
      final manager = createManager();
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.pendingOperation, AppUpdateOperation.download);
      expect(manager.release, isNull);

      service.checkResult = null;
      await manager.retryNow();
      expect(service.checkCalls, 1);
      expect(service.downloadCalls, 0);
      expect(manager.phase, AppUpdateManagerPhase.upToDate);
      expect(manager.release, isNull);
      expect(manager.retryCount, 0);
      await disposeManager(manager);
    });

    test('恢复中断的安装调用回到 readyToInstall', () async {
      await store.save(
        stateWith(phase: 'installing', operation: 'install', receivedBytes: 4096),
      );
      final manager = createManager();
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(manager.bytesReceived, 4096);
      expect(manager.pendingOperation, isNull);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });

    test('恢复等待重试（未到期）继续等待并按剩余时间计时', () async {
      final t0 = clock.now;
      await store.save(
        stateWith(
          phase: 'retryWaiting',
          operation: 'download',
          retryCount: 1,
          nextRetryAt: t0.add(const Duration(seconds: 2)),
          receivedBytes: 512,
          errorCode: 'network',
        ),
      );
      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes, release.sizeBytes);
      };
      final manager = createManager();
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(manager.nextRetryAt, t0.add(const Duration(seconds: 2)));
      expect(manager.retryRemaining, const Duration(seconds: 2));
      expect(manager.errorMessage, '下载更新失败，请检查网络后重试');
      expect(manager.pendingOperation, AppUpdateOperation.download);
      expect(service.downloadCalls, 0);
      expect(timers.activeCount, 1);
      final timer = timers.lastActive;
      expect(timer.delay, const Duration(seconds: 2));

      clock.advance(const Duration(seconds: 1));
      expect(manager.retryRemaining, const Duration(seconds: 1));
      expect(service.downloadCalls, 0);

      clock.advance(const Duration(seconds: 1));
      timer.fire();
      await pumpEventQueue();
      expect(service.downloadCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });

    test('恢复等待重试（已到期）立即续试一次且不重置 retryCount', () async {
      final t0 = clock.now;
      await store.save(
        stateWith(
          phase: 'retryWaiting',
          operation: 'download',
          retryCount: 1,
          nextRetryAt: t0.subtract(const Duration(seconds: 1)),
        ),
      );
      service.onDownload = (release, onProgress) async {
        throw const AppUpdateException('下载失败，请检查网络后重试');
      };
      final manager = createManager();
      await manager.initialize();
      await pumpEventQueue();
      expect(service.downloadCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 2);
      expect(manager.nextRetryAt, t0.add(const Duration(seconds: 5)));
      expect(timers.activeCount, 1);
      expect(timers.lastActive.delay, const Duration(seconds: 5));
      await disposeManager(manager);
    });

    test('恢复等待重试（已到期）续试成功清除重试状态', () async {
      final t0 = clock.now;
      await store.save(
        stateWith(
          phase: 'retryWaiting',
          operation: 'download',
          retryCount: 2,
          nextRetryAt: t0.subtract(const Duration(seconds: 1)),
        ),
      );
      final manager = createManager();
      await manager.initialize();
      await pumpEventQueue();
      expect(service.downloadCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });

    test('恢复 failed 状态保留手动重试入口', () async {
      await store.save(
        stateWith(
          phase: 'failed',
          operation: 'check',
          retryCount: 3,
          errorCode: 'network',
        ),
      );
      final manager = createManager();
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.retryCount, 3);
      expect(manager.nextRetryAt, isNull);
      expect(manager.pendingOperation, AppUpdateOperation.check);
      expect(manager.errorMessage, '检查更新失败，请检查网络后重试');
      expect(timers.activeCount, 0);

      service.checkResult = testRelease();
      await manager.retryNow();
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.retryCount, 0);
      expect(service.checkCalls, 1);
      await disposeManager(manager);
    });

    test('未知 schema 的持久化文件不被覆盖', () async {
      final file = File(store.statePath);
      await file.parent.create(recursive: true);
      await file.writeAsString('{"schemaVersion":99,"platform":"android"}');
      final original = await file.readAsString();

      service.checkResult = testRelease();
      final manager = createManager();
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.idle);
      await manager.checkNow(manual: true);
      expect(manager.phase, AppUpdateManagerPhase.available);
      await manager.flushPersistence();
      expect(await file.readAsString(), original);
      await disposeManager(manager);
    });

    test('等待重试状态可由新 manager 从同一存储恢复', () async {
      service.onCheck = (current) async =>
          throw const AppUpdateException('检查更新失败，请检查网络后重试');
      final first = createManager();
      await first.initialize();
      await first.checkNow(manual: true);
      expect(first.phase, AppUpdateManagerPhase.retryWaiting);
      await first.flushPersistence();
      await disposeManager(first);
      expect(timers.activeCount, 0);

      final second = createManager();
      await second.initialize();
      expect(second.phase, AppUpdateManagerPhase.retryWaiting);
      expect(second.retryCount, 1);
      expect(second.nextRetryAt, clock.now.add(const Duration(seconds: 2)));
      expect(second.pendingOperation, AppUpdateOperation.check);
      expect(timers.activeCount, 1);
      expect(timers.lastActive.delay, const Duration(seconds: 2));
      await disposeManager(second);
    });
  });

  group('自动检查节流与只提示一次', () {
    test('首次自动检查发现新版只提示一次且不自动下载', () async {
      service.checkResult = testRelease();
      final manager = createManager();
      await manager.initialize();
      await manager.maybeAutoCheck();
      expect(service.checkCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.release, testRelease());
      expect(manager.newVersionPrompt, isTrue);
      expect(manager.lastPromptedTag, 'v1.1.0+2');
      expect(manager.lastCheckedAt, clock.now);
      expect(service.downloadCalls, 0);
      expect(manager.retryCount, 0);
      expect(timers.activeCount, 0);

      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'available');
      expect(saved.operation, isNull);
      expect(saved.lastPromptedTag, 'v1.1.0+2');
      expect(saved.lastCheckedAt, clock.now);
      expect(saved.tag, 'v1.1.0+2');
      expect(saved.assetName, appUpdateAndroidAssetName);
      expect(saved.assetSize, 4096);
      expect(saved.assetSha256, testSha);
      expect(saved.userDownloadAuthorized, isFalse);
      await disposeManager(manager);
    });

    test('24 小时自动检查节流，同版本只提示一次', () async {
      service.checkResult = testRelease();
      final manager = createManager();
      await manager.initialize();
      await manager.maybeAutoCheck();
      expect(service.checkCalls, 1);
      expect(manager.newVersionPrompt, isTrue);

      clock.advance(const Duration(hours: 1));
      await manager.maybeAutoCheck();
      expect(service.checkCalls, 1);

      clock.advance(const Duration(hours: 23));
      await manager.maybeAutoCheck();
      expect(service.checkCalls, 2);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.newVersionPrompt, isFalse);
      expect(manager.lastPromptedTag, 'v1.1.0+2');
      expect(service.downloadCalls, 0);
      await disposeManager(manager);
    });

    test('已是最新版本也遵守 24 小时节流', () async {
      final manager = createManager();
      await manager.initialize();
      await manager.maybeAutoCheck();
      expect(manager.phase, AppUpdateManagerPhase.upToDate);
      expect(service.checkCalls, 1);

      await manager.maybeAutoCheck();
      expect(service.checkCalls, 1);

      clock.advance(const Duration(hours: 24));
      await manager.maybeAutoCheck();
      expect(service.checkCalls, 2);
      expect(manager.phase, AppUpdateManagerPhase.upToDate);
      await disposeManager(manager);
    });

    test('手动检查忽略节流且对已提示版本重新提示', () async {
      final manager = createManager();
      await manager.initialize();
      await manager.maybeAutoCheck();
      expect(manager.phase, AppUpdateManagerPhase.upToDate);
      expect(service.checkCalls, 1);

      service.checkResult = testRelease();
      clock.advance(const Duration(minutes: 1));
      await manager.checkNow(manual: true);
      expect(service.checkCalls, 2);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.newVersionPrompt, isTrue);
      expect(manager.lastPromptedTag, 'v1.1.0+2');
      await disposeManager(manager);
    });

    test('dismissNewVersion 关闭提示并记录 lastPromptedTag', () async {
      service.checkResult = testRelease();
      final manager = createManager();
      await manager.initialize();
      await manager.maybeAutoCheck();
      expect(manager.newVersionPrompt, isTrue);
      await manager.dismissNewVersion();
      expect(manager.newVersionPrompt, isFalse);
      expect(manager.lastPromptedTag, 'v1.1.0+2');
      expect(manager.phase, AppUpdateManagerPhase.available);
      await manager.flushPersistence();
      expect((await persistedState())!.lastPromptedTag, 'v1.1.0+2');
      await disposeManager(manager);
    });

    test('检查进行中时 maybeAutoCheck 跳过', () async {
      final gate = Completer<AppRelease?>();
      service.onCheck = (current) => gate.future;
      final manager = createManager();
      await manager.initialize();
      final checking = manager.checkNow(manual: true);
      await pumpEventQueue();
      expect(manager.phase, AppUpdateManagerPhase.checking);
      await manager.maybeAutoCheck();
      expect(service.checkCalls, 1);
      gate.complete(testRelease());
      await checking;
      expect(manager.phase, AppUpdateManagerPhase.available);
      await disposeManager(manager);
    });
  });

  group('检查失败自动重试（2/5/10 秒）', () {
    test('3 次自动重试耗尽后 failed，手动重试重置预算', () async {
      service.onCheck = (current) async =>
          throw const AppUpdateException('检查更新失败，请检查网络后重试');
      final manager = createManager();
      await manager.initialize();
      await manager.checkNow(manual: true);
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(manager.nextRetryAt, clock.now.add(const Duration(seconds: 2)));
      expect(manager.retryRemaining, const Duration(seconds: 2));
      expect(manager.errorMessage, '检查更新失败，请检查网络后重试');
      expect(manager.errorCode, 'network');
      expect(manager.pendingOperation, AppUpdateOperation.check);
      expect(timers.activeCount, 1);
      expect(timers.lastActive.delay, const Duration(seconds: 2));
      expect(service.checkCalls, 1);

      await manager.flushPersistence();
      var saved = (await persistedState())!;
      expect(saved.phase, 'retryWaiting');
      expect(saved.operation, 'check');
      expect(saved.retryCount, 1);
      expect(saved.nextRetryAt, clock.now.add(const Duration(seconds: 2)));
      expect(saved.errorCode, 'network');

      // 第 1 次自动重试（2s 后失败 → 等 5s）
      clock.advance(const Duration(seconds: 1));
      expect(manager.retryRemaining, const Duration(seconds: 1));
      clock.advance(const Duration(seconds: 1));
      timers.lastActive.fire();
      await pumpEventQueue();
      expect(service.checkCalls, 2);
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 2);
      expect(manager.nextRetryAt, clock.now.add(const Duration(seconds: 5)));
      expect(timers.lastActive.delay, const Duration(seconds: 5));

      // 第 2 次自动重试（5s 后失败 → 等 10s）
      clock.advance(const Duration(seconds: 5));
      timers.lastActive.fire();
      await pumpEventQueue();
      expect(service.checkCalls, 3);
      expect(manager.retryCount, 3);
      expect(manager.nextRetryAt, clock.now.add(const Duration(seconds: 10)));
      expect(timers.lastActive.delay, const Duration(seconds: 10));

      // 第 3 次自动重试再次失败 → 耗尽 failed
      clock.advance(const Duration(seconds: 10));
      timers.lastActive.fire();
      await pumpEventQueue();
      expect(service.checkCalls, 4);
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.retryCount, 3);
      expect(manager.nextRetryAt, isNull);
      expect(manager.retryRemaining, isNull);
      expect(timers.activeCount, 0);

      await manager.flushPersistence();
      saved = (await persistedState())!;
      expect(saved.phase, 'failed');
      expect(saved.retryCount, 3);
      expect(saved.nextRetryAt, isNull);
      expect(saved.operation, 'check');

      // 耗尽后手动重试：重置预算立即执行
      service.onCheck = (current) async => testRelease();
      await manager.retryNow();
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(service.checkCalls, 5);
      expect(manager.errorMessage, isNull);
      expect(manager.errorCode, isNull);
      expect(timers.activeCount, 0);
      await manager.flushPersistence();
      saved = (await persistedState())!;
      expect(saved.phase, 'available');
      expect(saved.retryCount, 0);
      expect(saved.nextRetryAt, isNull);
      await disposeManager(manager);
    });

    test('前两次失败后第 2 次自动重试成功即清零重试预算', () async {
      service.onCheck = (current) async {
        if (service.checkCalls <= 2) {
          throw const AppUpdateException('检查更新失败，请检查网络后重试');
        }
        return testRelease();
      };
      final manager = createManager();
      await manager.initialize();
      await manager.checkNow(manual: true);
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(timers.lastActive.delay, const Duration(seconds: 2));

      clock.advance(const Duration(seconds: 2));
      timers.lastActive.fire();
      await pumpEventQueue();
      expect(service.checkCalls, 2);
      expect(manager.retryCount, 2);
      expect(timers.lastActive.delay, const Duration(seconds: 5));

      clock.advance(const Duration(seconds: 5));
      timers.lastActive.fire();
      await pumpEventQueue();
      expect(service.checkCalls, 3);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });
  });

  group('下载、进度与取消', () {
    test('下载进度进入 verifying，完成后 readyToInstall 并持久化', () async {
      final manager = await managerWithAvailable();
      final firstGate = Completer<void>();
      final secondGate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(1024, release.sizeBytes);
        await firstGate.future;
        onProgress(2048, release.sizeBytes);
        onProgress(release.sizeBytes, release.sizeBytes);
        await secondGate.future;
      };
      final downloading = manager.download();
      await pumpEventQueue();
      expect(manager.phase, AppUpdateManagerPhase.downloading);
      expect(manager.isDownloading, isTrue);
      expect(manager.bytesReceived, 1024);
      expect(manager.totalBytes, 4096);
      expect(manager.progress, closeTo(0.25, 0.0001));
      expect(manager.userDownloadAuthorized, isTrue);
      expect(service.downloadCalls, 1);

      firstGate.complete();
      await pumpEventQueue();
      expect(manager.phase, AppUpdateManagerPhase.verifying);
      expect(manager.isDownloading, isTrue);
      expect(manager.bytesReceived, 4096);
      expect(manager.progress, 1);

      secondGate.complete();
      await downloading;
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(manager.bytesReceived, 4096);
      expect(manager.progress, 1);
      expect(manager.retryCount, 0);
      expect(manager.hasDownloadedRelease, isTrue);
      expect(service.downloadedReleases.single, testRelease());
      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'readyToInstall');
      expect(saved.receivedBytes, 4096);
      expect(saved.operation, isNull);
      await disposeManager(manager);
    });

    test('下载进度持久化按 500ms 节流，状态切换立即持久化', () async {
      final manager = await managerWithAvailable();
      final firstGate = Completer<void>();
      final secondGate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(1024, release.sizeBytes);
        onProgress(2048, release.sizeBytes);
        await firstGate.future;
        clock.advance(const Duration(milliseconds: 500));
        onProgress(3072, release.sizeBytes);
        await secondGate.future;
        onProgress(release.sizeBytes, release.sizeBytes);
      };
      final downloading = manager.download();
      await pumpEventQueue();
      await manager.flushPersistence();
      expect((await persistedState())!.receivedBytes, 1024);

      firstGate.complete();
      await pumpEventQueue();
      await manager.flushPersistence();
      expect((await persistedState())!.receivedBytes, 3072);

      secondGate.complete();
      await downloading;
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'readyToInstall');
      expect(saved.receivedBytes, 4096);
      await disposeManager(manager);
    });

    test('取消下载进入 cancelled、通知服务取消并忽略迟到结果', () async {
      final manager = await managerWithAvailable();
      final gate = Completer<void>();
      service.onCancelDownload = () {
        if (!gate.isCompleted) gate.complete();
      };
      service.onDownload = (release, onProgress) async {
        onProgress(1024, release.sizeBytes);
        await gate.future;
        throw const AppUpdateException('下载已取消');
      };
      final downloading = manager.download();
      await pumpEventQueue();
      expect(manager.phase, AppUpdateManagerPhase.downloading);
      expect(service.cancelDownloadCalls, 0);

      await manager.cancelDownload();
      expect(manager.phase, AppUpdateManagerPhase.cancelled);
      expect(manager.bytesReceived, 0);
      expect(manager.totalBytes, 4096);
      expect(manager.progress, 0);
      expect(service.cancelDownloadCalls, 1);
      expect(manager.userDownloadAuthorized, isFalse);
      expect(manager.pendingOperation, isNull);
      expect(timers.activeCount, 0);

      await downloading;
      await pumpEventQueue();
      expect(manager.phase, AppUpdateManagerPhase.cancelled);
      expect(manager.errorMessage, isNull);
      expect(manager.retryCount, 0);
      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'cancelled');
      expect(saved.receivedBytes, 0);
      expect(saved.operation, isNull);
      expect(saved.userDownloadAuthorized, isFalse);
      await disposeManager(manager);
    });

    test('取消等待中的下载重试进入 cancelled 并清除 nextRetryAt', () async {
      final manager = await managerWithAvailable();
      service.onDownload = (release, onProgress) async {
        throw const AppUpdateException('下载失败，请检查网络后重试');
      };
      await manager.download();
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(timers.activeCount, 1);

      await manager.cancelDownload();
      expect(manager.phase, AppUpdateManagerPhase.cancelled);
      expect(manager.nextRetryAt, isNull);
      expect(manager.retryCount, 1);
      expect(manager.pendingOperation, isNull);
      expect(timers.activeCount, 0);
      expect(service.cancelDownloadCalls, 0);

      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'cancelled');
      expect(saved.nextRetryAt, isNull);
      expect(saved.retryCount, 1);
      expect(saved.operation, isNull);
      await disposeManager(manager);
    });

    test('下载失败自动重试 2/5/10 秒，耗尽后手动重试重置预算', () async {
      final manager = await managerWithAvailable();
      service.onDownload = (release, onProgress) async {
        throw const AppUpdateException('下载失败，请检查网络后重试');
      };
      await manager.download();
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      final delays = <Duration>[timers.lastActive.delay];

      for (var attempt = 2; attempt <= 3; attempt++) {
        clock.advance(timers.lastActive.delay);
        timers.lastActive.fire();
        await pumpEventQueue();
        delays.add(timers.lastActive.delay);
      }
      clock.advance(timers.lastActive.delay);
      timers.lastActive.fire();
      await pumpEventQueue();

      expect(delays, const <Duration>[
        Duration(seconds: 2),
        Duration(seconds: 5),
        Duration(seconds: 10),
      ]);
      expect(service.downloadCalls, 4);
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.retryCount, 3);
      expect(manager.nextRetryAt, isNull);
      expect(manager.pendingOperation, AppUpdateOperation.download);
      expect(timers.activeCount, 0);

      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes, release.sizeBytes);
      };
      await manager.retryNow();
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(service.downloadCalls, 5);
      await disposeManager(manager);
    });
  });

  group('安装、权限与发布页', () {
    test('permissionRequired 是独立状态，打开设置失败不计失败', () async {
      service.installResult = AppInstallStatus.permissionRequired;
      final manager = await managerWithDownloaded();
      await manager.install();
      expect(manager.phase, AppUpdateManagerPhase.permissionRequired);
      expect(service.installCalls, 1);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(manager.errorMessage, isNull);
      expect(timers.activeCount, 0);
      expect(manager.hasDownloadedRelease, isTrue);
      await manager.flushPersistence();
      expect((await persistedState())!.phase, 'permissionRequired');

      service.openInstallSettingsError = const AppUpdateException(
        '无法打开安装权限设置，请稍后重试',
      );
      await manager.openInstallSettings();
      expect(manager.phase, AppUpdateManagerPhase.permissionRequired);
      expect(manager.settingsRequested, isTrue);
      expect(manager.openingSettings, isFalse);
      expect(manager.errorMessage, '无法打开安装权限设置，请稍后重试');
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(manager.pendingOperation, isNull);
      expect(timers.activeCount, 0);

      service.openInstallSettingsError = null;
      await manager.openInstallSettings();
      expect(manager.errorMessage, isNull);
      expect(manager.settingsRequested, isTrue);
      expect(manager.phase, AppUpdateManagerPhase.permissionRequired);
      expect(service.openInstallSettingsCalls, 2);
      await manager.flushPersistence();
      expect((await persistedState())!.phase, 'permissionRequired');
      await disposeManager(manager);
    });

    test('installerOpened 是独立状态且不计失败', () async {
      service.installResult = AppInstallStatus.installerOpened;
      final manager = await managerWithDownloaded();
      await manager.install();
      expect(manager.phase, AppUpdateManagerPhase.installerOpened);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(manager.errorMessage, isNull);
      expect(timers.activeCount, 0);
      await manager.flushPersistence();
      expect((await persistedState())!.phase, 'installerOpened');
      await disposeManager(manager);
    });

    test('安装调用失败自动重试并持久化 install 操作', () async {
      service.onInstall = (release) async {
        if (service.installCalls == 1) {
          throw const AppUpdateException('无法打开系统安装器，请稍后重试');
        }
        return AppInstallStatus.installerOpened;
      };
      final manager = await managerWithDownloaded();
      await manager.install();
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(manager.pendingOperation, AppUpdateOperation.install);
      expect(manager.hasDownloadedRelease, isTrue);
      expect(manager.nextRetryAt, clock.now.add(const Duration(seconds: 2)));
      expect(timers.lastActive.delay, const Duration(seconds: 2));
      await manager.flushPersistence();
      var saved = (await persistedState())!;
      expect(saved.phase, 'retryWaiting');
      expect(saved.operation, 'install');
      expect(saved.retryCount, 1);
      expect(saved.nextRetryAt, clock.now.add(const Duration(seconds: 2)));

      clock.advance(const Duration(seconds: 2));
      timers.lastActive.fire();
      await pumpEventQueue();
      expect(service.installCalls, 2);
      expect(manager.phase, AppUpdateManagerPhase.installerOpened);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(timers.activeCount, 0);
      await manager.flushPersistence();
      saved = (await persistedState())!;
      expect(saved.phase, 'installerOpened');
      expect(saved.retryCount, 0);
      await disposeManager(manager);
    });

    test('未下载完成时 install 不执行也不自动下载', () async {
      final manager = await managerWithAvailable();
      await manager.install();
      expect(service.installCalls, 0);
      expect(service.downloadCalls, 0);
      expect(manager.phase, AppUpdateManagerPhase.available);
      await disposeManager(manager);
    });

    test('Windows openDownload 成功进入 releasePageOpened 并持久化', () async {
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      service.checkResult = testRelease(platform: AppUpdatePlatform.windows);
      final manager = createManager();
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.openDownload();
      expect(manager.phase, AppUpdateManagerPhase.releasePageOpened);
      expect(service.openDownloadCalls, 1);
      expect(service.openedDownloads.single, service.checkResult);
      expect(manager.retryCount, 0);
      expect(manager.errorMessage, isNull);
      expect(timers.activeCount, 0);
      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'releasePageOpened');
      expect(saved.platform, 'windows');
      expect(saved.assetName, appUpdateWindowsAssetName);
      await disposeManager(manager);
    });

    test('openDownload 失败进入自动重试', () async {
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      service.checkResult = testRelease(platform: AppUpdatePlatform.windows);
      service.openDownloadError = const AppUpdateException('无法打开下载页面，请稍后重试');
      final manager = createManager();
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.openDownload();
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(manager.pendingOperation, AppUpdateOperation.openDownload);
      expect(manager.errorMessage, '无法打开下载页面，请稍后重试');
      expect(manager.nextRetryAt, clock.now.add(const Duration(seconds: 2)));
      expect(timers.lastActive.delay, const Duration(seconds: 2));
      await disposeManager(manager);
    });

    test('openReleasePage 成功打开官方发布页并进入 releasePageOpened', () async {
      final opened = <Uri>[];
      service.checkResult = testRelease();
      final manager = createManager(
        openReleasePageHandler: (uri) async {
          opened.add(uri);
        },
      );
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.openReleasePage();
      expect(opened, <Uri>[appUpdateReleasePageUri('v1.1.0+2')]);
      expect(manager.phase, AppUpdateManagerPhase.releasePageOpened);
      expect(manager.retryCount, 0);
      expect(manager.errorMessage, isNull);
      expect(timers.activeCount, 0);
      await manager.flushPersistence();
      expect((await persistedState())!.phase, 'releasePageOpened');
      await disposeManager(manager);
    });

    test('openReleasePage 失败进入自动重试并持久化操作', () async {
      service.checkResult = testRelease();
      final manager = createManager(
        openReleasePageHandler: (uri) async {
          throw const AppUpdateException('无法打开发布页面，请稍后重试');
        },
      );
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.openReleasePage();
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(manager.pendingOperation, AppUpdateOperation.openReleasePage);
      expect(manager.errorMessage, '无法打开发布页面，请稍后重试');
      expect(timers.lastActive.delay, const Duration(seconds: 2));
      await manager.flushPersistence();
      expect((await persistedState())!.operation, 'openReleasePage');
      await disposeManager(manager);
    });

    test('openReleasePage 系统打开命令非 0 退出码触发自动重试', () async {
      service.checkResult = testRelease();
      final commands = <(String, List<String>)>[];
      final manager = createManager(
        processRunner: (executable, arguments) async {
          commands.add((executable, arguments));
          return ProcessResult(0, 1, '', 'failed');
        },
      );
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.openReleasePage();
      expect(commands, hasLength(1));
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(manager.pendingOperation, AppUpdateOperation.openReleasePage);
      expect(manager.errorMessage, '无法打开发布页面，请稍后重试');
      expect(manager.nextRetryAt, clock.now.add(const Duration(seconds: 2)));
      expect(timers.lastActive.delay, const Duration(seconds: 2));
      await manager.flushPersistence();
      expect((await persistedState())!.operation, 'openReleasePage');
      await disposeManager(manager);
    });

    test('openReleasePage 系统打开命令抛异常也触发自动重试', () async {
      service.checkResult = testRelease();
      final manager = createManager(
        processRunner: (executable, arguments) async {
          throw const ProcessException('cmd', <String>['/c', 'start']);
        },
      );
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.openReleasePage();
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(manager.pendingOperation, AppUpdateOperation.openReleasePage);
      expect(manager.errorMessage, '无法打开发布页面，请稍后重试');
      expect(timers.lastActive.delay, const Duration(seconds: 2));
      await disposeManager(manager);
    });

    test('openReleasePage 系统打开命令成功（退出码 0）进入 releasePageOpened', () async {
      service.checkResult = testRelease();
      final commands = <(String, List<String>)>[];
      final manager = createManager(
        processRunner: (executable, arguments) async {
          commands.add((executable, arguments));
          return ProcessResult(0, 0, '', '');
        },
      );
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.openReleasePage();
      expect(commands, hasLength(1));
      expect(commands.single.$2, contains(appUpdateReleasePageUri('v1.1.0+2').toString()));
      expect(manager.phase, AppUpdateManagerPhase.releasePageOpened);
      expect(manager.retryCount, 0);
      expect(manager.errorMessage, isNull);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });

    test('restarting 阶段 install / checkNow / maybeAutoCheck / retryNow 均不执行', () async {
      final exitCalls = <int>[];
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      service.checkResult = testRelease(platform: AppUpdatePlatform.windows);
      final manager = createManager(exitApp: exitCalls.add);
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.download();
      await manager.install();
      expect(manager.phase, AppUpdateManagerPhase.restarting);
      expect(manager.isBusy, isTrue);
      expect(service.installCalls, 1);
      expect(exitCalls, <int>[0]);

      await manager.install();
      await manager.checkNow(manual: true);
      await manager.maybeAutoCheck();
      await manager.retryNow();
      expect(service.installCalls, 1);
      expect(service.checkCalls, 1);
      expect(service.downloadCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.restarting);
      await disposeManager(manager);
    });

    test('checkNow 在已下载完成（readyToInstall）时忽略', () async {
      final manager = await managerWithDownloaded();
      await manager.checkNow(manual: true);
      await manager.checkNow();
      expect(service.checkCalls, 1);
      expect(service.downloadCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(manager.release, testRelease());
      await disposeManager(manager);
    });

    test('checkNow 在权限待授予 / 安装器已打开时忽略', () async {
      for (final status in <AppInstallStatus>[
        AppInstallStatus.permissionRequired,
        AppInstallStatus.installerOpened,
      ]) {
        await store.clear();
        service = FakeAppUpdateService();
        service.checkResult = testRelease();
        service.installResult = status;
        final manager = createManager();
        await manager.initialize();
        await manager.checkNow(manual: true);
        await manager.download();
        await manager.install();
        final expected = status == AppInstallStatus.permissionRequired
            ? AppUpdateManagerPhase.permissionRequired
            : AppUpdateManagerPhase.installerOpened;
        expect(manager.phase, expected, reason: status.name);
        expect(manager.hasDownloadedRelease, isTrue, reason: status.name);

        await manager.checkNow(manual: true);
        expect(service.checkCalls, 1, reason: status.name);
        expect(manager.phase, expected, reason: status.name);
        expect(manager.release, testRelease(), reason: status.name);
        await disposeManager(manager);
      }
    });

    test('checkNow 在安装重试等待中忽略', () async {
      final t0 = clock.now;
      await store.save(
        stateWith(
          phase: 'retryWaiting',
          operation: 'install',
          retryCount: 1,
          nextRetryAt: t0.add(const Duration(seconds: 2)),
          receivedBytes: 4096,
        ),
      );
      final manager = createManager();
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.hasDownloadedRelease, isTrue);
      expect(manager.pendingOperation, AppUpdateOperation.install);
      await manager.checkNow(manual: true);
      expect(service.checkCalls, 0);
      expect(service.installCalls, 0);
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(timers.activeCount, 1);
      await disposeManager(manager);
    });
  });

  group('桌面替换安装（B1）', () {
    test('Windows 安装成功后先持久化 restarting 再退出应用', () async {
      final exitCalls = <int>[];
      String? persistedAtExit;
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      service.checkResult = testRelease(platform: AppUpdatePlatform.windows);
      final manager = createManager(
        exitApp: (code) {
          exitCalls.add(code);
          persistedAtExit = File(store.statePath).readAsStringSync();
        },
        supportDirectoryProvider: () async => tempDir,
      );
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.download();
      await manager.install();
      expect(service.installCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.restarting);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(manager.pendingOperation, isNull);
      expect(manager.errorMessage, isNull);
      expect(timers.activeCount, 0);
      expect(exitCalls, <int>[0]);
      // 退出回调被调用时持久化写入已经完成（restarting 已落盘）。
      expect(persistedAtExit, isNotNull);
      expect(persistedAtExit, contains('restarting'));
      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'restarting');
      expect(saved.platform, 'windows');
      await disposeManager(manager);
    });

    test('macOS 安装成功同样进入 restarting 并退出应用', () async {
      final exitCalls = <int>[];
      service = FakeAppUpdateService(platform: AppUpdatePlatform.macos);
      service.checkResult = testRelease(platform: AppUpdatePlatform.macos);
      final manager = createManager(
        exitApp: exitCalls.add,
        supportDirectoryProvider: () async => tempDir,
      );
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.download();
      await manager.install();
      expect(manager.phase, AppUpdateManagerPhase.restarting);
      expect(exitCalls, <int>[0]);
      await disposeManager(manager);
    });

    test('桌面安装失败进入自动重试且不退出应用', () async {
      final exitCalls = <int>[];
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      service.checkResult = testRelease(platform: AppUpdatePlatform.windows);
      service.installError = const AppUpdateException('无法启动更新替换程序，请稍后重试');
      final manager = createManager(
        exitApp: exitCalls.add,
        supportDirectoryProvider: () async => tempDir,
      );
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.download();
      await manager.install();
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(manager.errorMessage, '无法启动更新替换程序，请稍后重试');
      expect(exitCalls, isEmpty);
      expect(timers.activeCount, 1);
      await disposeManager(manager);
    });

    test('Android 安装进入 installerOpened 且不退出应用', () async {
      final exitCalls = <int>[];
      service.installResult = AppInstallStatus.installerOpened;
      service.checkResult = testRelease();
      final manager = createManager(exitApp: exitCalls.add);
      await manager.initialize();
      await manager.checkNow(manual: true);
      await manager.download();
      await manager.install();
      expect(manager.phase, AppUpdateManagerPhase.installerOpened);
      expect(exitCalls, isEmpty);
      await disposeManager(manager);
    });

    test('restarting 中断后重启且无 apply_result 时回到 readyToInstall', () async {
      final exitCalls = <int>[];
      await store.save(
        stateWith(
          phase: 'restarting',
          platform: AppUpdatePlatform.windows,
          receivedBytes: 4096,
        ),
      );
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      final manager = createManager(
        exitApp: exitCalls.add,
        supportDirectoryProvider: () async => tempDir,
      );
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(manager.hasDownloadedRelease, isTrue);
      expect(exitCalls, isEmpty);
      await disposeManager(manager);
    });
  });

  group('桌面替换结果恢复（apply_result）', () {
    test('启动读取 apply_result 成功：清除更新状态并删除结果文件', () async {
      await store.save(
        stateWith(
          phase: 'restarting',
          platform: AppUpdatePlatform.windows,
          receivedBytes: 4096,
        ),
      );
      await writeApplyResult(status: 'success');
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      final exitCalls = <int>[];
      final manager = createManager(
        exitApp: exitCalls.add,
        supportDirectoryProvider: () async => tempDir,
      );
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.idle);
      expect(manager.release, isNull);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(manager.pendingOperation, isNull);
      expect(manager.errorMessage, isNull);
      expect(manager.hasDownloadedRelease, isFalse);
      expect(exitCalls, isEmpty);
      expect(File(desktopApplyResultPath(tempDir)).existsSync(), isFalse);
      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'idle');
      expect(saved.version, isNull);
      expect(saved.tag, isNull);
      expect(saved.operation, isNull);
      expect(saved.retryCount, 0);
      await disposeManager(manager);
    });

    test('启动读取 apply_result 失败：进入 failed 展示原因并可手动重试', () async {
      await store.save(
        stateWith(
          phase: 'restarting',
          platform: AppUpdatePlatform.windows,
          receivedBytes: 4096,
        ),
      );
      await writeApplyResult(status: 'failed', error: '等待应用退出超时，未替换任何文件');
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      final exitCalls = <int>[];
      final manager = createManager(
        exitApp: exitCalls.add,
        supportDirectoryProvider: () async => tempDir,
      );
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.pendingOperation, AppUpdateOperation.install);
      expect(manager.errorMessage, '等待应用退出超时，未替换任何文件');
      expect(manager.errorCode, appUpdateApplyFailedErrorCode);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(timers.activeCount, 0);
      expect(exitCalls, isEmpty);
      expect(File(desktopApplyResultPath(tempDir)).existsSync(), isFalse);
      await manager.flushPersistence();
      var saved = (await persistedState())!;
      expect(saved.phase, 'failed');
      expect(saved.operation, 'install');
      expect(saved.errorCode, appUpdateApplyFailedErrorCode);
      expect(saved.nextRetryAt, isNull);

      // 手动重试：重新调起替换脚本，成功后再次进入 restarting 并退出。
      await manager.retryNow();
      expect(service.installCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.restarting);
      expect(exitCalls, <int>[0]);
      await disposeManager(manager);
    });

    test('apply_result 失败且错误非中文时回退通用安装失败文案', () async {
      await store.save(
        stateWith(
          phase: 'restarting',
          platform: AppUpdatePlatform.windows,
          receivedBytes: 4096,
        ),
      );
      await writeApplyResult(status: 'failed', error: 'exit timeout');
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      final manager = createManager(
        supportDirectoryProvider: () async => tempDir,
      );
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.errorMessage, '无法开始安装，请稍后重试');
      await disposeManager(manager);
    });

    test('非桌面平台不读取 apply_result', () async {
      await store.save(stateWith(phase: 'available'));
      await writeApplyResult(status: 'success');
      final manager = createManager();
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.release, isNotNull);
      expect(File(desktopApplyResultPath(tempDir)).existsSync(), isTrue);
      await disposeManager(manager);
    });

    test('非替换流程阶段的旧 apply_result 被忽略并清理（不覆盖当前阶段）', () async {
      await store.save(
        stateWith(
          phase: 'available',
          platform: AppUpdatePlatform.windows,
        ),
      );
      await writeApplyResult(status: 'success');
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      final manager = createManager(supportDirectoryProvider: () async => tempDir);
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.release, testRelease(platform: AppUpdatePlatform.windows));
      expect(manager.errorMessage, isNull);
      expect(manager.pendingOperation, isNull);
      expect(File(desktopApplyResultPath(tempDir)).existsSync(), isFalse);
      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'available');
      expect(saved.tag, 'v1.1.0+2');
      await disposeManager(manager);
    });

    test('下载中阶段的旧 apply_result 不打断自动续传并被清理', () async {
      await store.save(
        stateWith(
          phase: 'downloading',
          operation: 'download',
          retryCount: 1,
          receivedBytes: 2048,
          platform: AppUpdatePlatform.windows,
        ),
      );
      await writeApplyResult(status: 'success');
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      final manager = createManager(supportDirectoryProvider: () async => tempDir);
      await manager.initialize();
      await pumpEventQueue();
      expect(service.downloadCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(File(desktopApplyResultPath(tempDir)).existsSync(), isFalse);
      await disposeManager(manager);
    });

    test('installing 阶段的 apply_result 仍被回读（替换流程中）', () async {
      await store.save(
        stateWith(
          phase: 'installing',
          operation: 'install',
          receivedBytes: 4096,
          platform: AppUpdatePlatform.windows,
        ),
      );
      await writeApplyResult(status: 'success');
      service = FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      final manager = createManager(supportDirectoryProvider: () async => tempDir);
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.idle);
      expect(manager.release, isNull);
      expect(File(desktopApplyResultPath(tempDir)).existsSync(), isFalse);
      await disposeManager(manager);
    });
  });

  group('H1 重启重试预算回归', () {
    test('下载中且预算耗尽：重启后不自动续传并保留 retryCount', () async {
      final t0 = clock.now;
      await store.save(
        stateWith(
          phase: 'downloading',
          operation: 'download',
          retryCount: 3,
          nextRetryAt: t0.subtract(const Duration(seconds: 1)),
          lastCheckedAt: t0,
        ),
      );
      final manager = createManager();
      await manager.initialize();
      await pumpEventQueue();
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.retryCount, 3);
      expect(manager.nextRetryAt, isNull);
      expect(manager.pendingOperation, AppUpdateOperation.download);
      expect(manager.errorMessage, '下载更新失败，请检查网络后重试');
      expect(service.downloadCalls, 0);
      expect(timers.activeCount, 0);
      await manager.maybeAutoCheck();
      expect(service.downloadCalls, 0);
      expect(service.checkCalls, 0);
      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'failed');
      expect(saved.operation, 'download');
      expect(saved.retryCount, 3);
      expect(saved.nextRetryAt, isNull);
      await disposeManager(manager);
    });

    test('自动重试尝试进行中落盘不含 nextRetryAt，重启后自动续传且不重置 retryCount', () async {
      final t0 = clock.now;
      await store.save(
        stateWith(
          phase: 'retryWaiting',
          operation: 'download',
          retryCount: 1,
          nextRetryAt: t0.subtract(const Duration(seconds: 1)),
          lastCheckedAt: t0,
        ),
      );
      final gate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        await gate.future;
        throw const AppUpdateException('下载失败，请检查网络后重试');
      };
      final first = createManager();
      await first.initialize();
      await pumpEventQueue();
      expect(service.downloadCalls, 1);
      await first.flushPersistence();
      var saved = (await persistedState())!;
      expect(saved.phase, 'downloading');
      expect(saved.operation, 'download');
      expect(saved.retryCount, 1);
      expect(saved.nextRetryAt, isNull);
      await disposeManager(first);

      // 模拟重启：中断的下载自动续传，且不重置 retryCount。
      final second = createManager();
      await second.initialize();
      await pumpEventQueue();
      expect(service.downloadCalls, 2);
      expect(second.phase, AppUpdateManagerPhase.downloading);
      expect(second.retryCount, 1);
      expect(second.nextRetryAt, isNull);
      expect(timers.activeCount, 0);
      await second.flushPersistence();
      saved = (await persistedState())!;
      expect(saved.phase, 'downloading');
      expect(saved.retryCount, 1);
      expect(saved.nextRetryAt, isNull);

      // 续传失败：消耗下一次预算（retryCount 1 → 2，等待 5 秒）。
      gate.complete();
      await pumpEventQueue();
      expect(second.phase, AppUpdateManagerPhase.retryWaiting);
      expect(second.retryCount, 2);
      expect(second.nextRetryAt, t0.add(const Duration(seconds: 5)));
      expect(second.pendingOperation, AppUpdateOperation.download);
      expect(second.errorMessage, '下载失败，请检查网络后重试');
      expect(timers.activeCount, 1);
      expect(timers.lastActive.delay, const Duration(seconds: 5));
      await second.flushPersistence();
      saved = (await persistedState())!;
      expect(saved.phase, 'retryWaiting');
      expect(saved.retryCount, 2);
      expect(saved.nextRetryAt, t0.add(const Duration(seconds: 5)));
      await disposeManager(second);
    });

    test('重试预算耗尽后重启不自动续试也不重置预算', () async {
      final t0 = clock.now;
      await store.save(
        stateWith(
          phase: 'failed',
          operation: 'download',
          retryCount: 3,
          lastCheckedAt: t0,
          errorCode: 'network',
        ),
      );
      final manager = createManager();
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.retryCount, 3);
      expect(manager.nextRetryAt, isNull);
      expect(service.downloadCalls, 0);
      expect(timers.activeCount, 0);
      await manager.maybeAutoCheck();
      expect(service.downloadCalls, 0);
      expect(service.checkCalls, 0);
      expect(manager.retryCount, 3);
      await disposeManager(manager);
    });
  });

  group('dispose 行为', () {
    test('manager dispose 不取消正在进行的下载', () async {
      final manager = await managerWithAvailable();
      final gate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(1024, release.sizeBytes);
        await gate.future;
      };
      final downloading = manager.download();
      await pumpEventQueue();
      expect(manager.phase, AppUpdateManagerPhase.downloading);

      await disposeManager(manager);
      expect(service.cancelDownloadCalls, 0);
      expect(timers.activeCount, 0);

      gate.complete();
      await downloading;
      await pumpEventQueue();
      expect(service.cancelDownloadCalls, 0);
      expect(manager.phase, AppUpdateManagerPhase.downloading);
    });
  });

  group('重试常量与状态快照', () {
    test('重试等待序列常量与 AppUpdateRetry 一致', () {
      expect(AppUpdateRetry.maxRetries, 3);
      expect(AppUpdateRetry.delays, const <Duration>[
        Duration(seconds: 2),
        Duration(seconds: 5),
        Duration(seconds: 10),
      ]);
      expect(appUpdateAutoCheckInterval, const Duration(hours: 24));
      expect(
        appUpdateProgressPersistInterval,
        const Duration(milliseconds: 500),
      );
    });

    test('下载开始时本地持久化 phase=downloading 且 operation=download', () async {
      final manager = await managerWithAvailable();
      final gate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        await gate.future;
      };
      final downloading = manager.download();
      await pumpEventQueue();
      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'downloading');
      expect(saved.operation, 'download');
      expect(saved.userDownloadAuthorized, isTrue);
      expect(saved.receivedBytes, 0);
      expect(saved.retryCount, 0);
      gate.complete();
      await downloading;
      await disposeManager(manager);
    });
  });

  group('残留候选与不可重试失败', () {
    test('持久化候选低于当前已安装版本：丢弃残留状态并可重新检查', () async {
      service.currentVersionValue = const AppVersion('1.0.21', 22);
      await store.save(
        stateWith(
          version: '1.0.18',
          build: 19,
          tag: 'v1.0.18+19',
          phase: 'readyToInstall',
          operation: 'install',
          retryCount: 2,
          nextRetryAt: clock.now.add(const Duration(seconds: 5)),
          receivedBytes: 4096,
          errorCode: 'versionMismatch',
        ),
      );
      final manager = createManager();
      await manager.initialize();

      expect(manager.currentVersion, const AppVersion('1.0.21', 22));
      expect(manager.release, isNull);
      expect(manager.phase, AppUpdateManagerPhase.idle);
      expect(manager.pendingOperation, isNull);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(manager.errorMessage, isNull);
      expect(manager.bytesReceived, 0);
      expect(manager.totalBytes, 0);
      expect(manager.hasDownloadedRelease, isFalse);
      expect(timers.activeCount, 0);

      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.version, isNull);
      expect(saved.phase, 'idle');
      expect(saved.operation, isNull);
      expect(saved.retryCount, 0);
      expect(saved.nextRetryAt, isNull);

      // 残留候选被丢弃后不再挡住检查：下一次检查能拿到真正的新版本。
      final newer = testRelease(
        version: '1.0.22',
        build: 23,
        tag: 'v1.0.22+23',
      );
      service.checkResult = newer;
      await manager.checkNow(manual: true);
      expect(service.checkCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.release, newer);
      expect(manager.currentVersion, const AppVersion('1.0.21', 22));
      await disposeManager(manager);
    });

    test('持久化候选仍比当前新：保留候选与阶段，不误清', () async {
      service.currentVersionValue = const AppVersion('1.0.21', 22);
      await store.save(
        stateWith(
          version: '1.0.22',
          build: 23,
          tag: 'v1.0.22+23',
          phase: 'available',
          retryCount: 1,
        ),
      );
      final manager = createManager();
      await manager.initialize();

      final expected = testRelease(
        version: '1.0.22',
        build: 23,
        tag: 'v1.0.22+23',
      );
      expect(manager.currentVersion, const AppVersion('1.0.21', 22));
      expect(manager.release, expected);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.newVersionPrompt, isTrue);
      expect(manager.retryCount, 1);
      expect(manager.nextRetryAt, isNull);
      expect(manager.pendingOperation, isNull);
      expect(timers.activeCount, 0);

      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.version, '1.0.22');
      expect(saved.build, 23);
      expect(saved.phase, 'available');
      expect(saved.retryCount, 1);
      await disposeManager(manager);
    });

    test('安装返回 versionMismatch：不排重试、状态 failed、重试状态清空', () async {
      final manager = await managerWithDownloaded();
      service.installError = const AppUpdateException(
        '更新版本校验失败，请重新下载',
        code: 'versionMismatch',
      );
      await manager.install();

      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.retryCount, 0);
      expect(manager.nextRetryAt, isNull);
      expect(manager.isRetryWaiting, isFalse);
      expect(manager.errorMessage, '更新版本校验失败，请重新下载');
      expect(manager.pendingOperation, AppUpdateOperation.install);
      expect(manager.release, isNull);
      expect(manager.hasDownloadedRelease, isFalse);
      expect(manager.bytesReceived, 0);
      expect(manager.totalBytes, 0);
      expect(timers.activeCount, 0);

      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.phase, 'failed');
      expect(saved.version, isNull);
      expect(saved.operation, 'install');
      expect(saved.retryCount, 0);
      expect(saved.nextRetryAt, isNull);

      // 缺少候选版本时「重试」改为重新检查更新（引导用户重新检查）。
      final newer = testRelease(
        version: '1.0.22',
        build: 23,
        tag: 'v1.0.22+23',
      );
      service.checkResult = newer;
      await manager.retryNow();
      expect(service.checkCalls, 2);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.release, newer);
      expect(manager.retryCount, 0);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });

    test('hashMismatch 与 invalidPackage 同样不排自动重试', () async {
      final cases = <(String, String)>[
        ('hashMismatch', '安装包校验失败，请重新下载'),
        ('invalidPackage', '安装包无效，请重新下载'),
      ];
      for (final (code, message) in cases) {
        final dir = await Directory.systemTemp.createTemp(
          'app_update_terminal_test_',
        );
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final localService = FakeAppUpdateService();
        final manager = AppUpdateManager(
          service: localService,
          store: AppUpdateStore(supportDir: dir),
          now: clock.call,
          timerFactory: timers.create,
          exitApp: (_) {},
        );
        localService.checkResult = testRelease();
        await manager.initialize();
        await manager.checkNow(manual: true);
        await manager.download();
        expect(manager.phase, AppUpdateManagerPhase.readyToInstall);

        localService.installError = AppUpdateException(message, code: code);
        await manager.install();
        expect(manager.phase, AppUpdateManagerPhase.failed, reason: code);
        expect(manager.retryCount, 0, reason: code);
        expect(manager.nextRetryAt, isNull, reason: code);
        expect(manager.errorMessage, message, reason: code);
        expect(manager.release, isNull, reason: code);
        expect(manager.hasDownloadedRelease, isFalse, reason: code);
        expect(timers.activeCount, 0, reason: code);
        await manager.flushPersistence();
        manager.dispose();
      }
    });

    test('无错误码的安装失败仍按 2 秒等待自动重试', () async {
      final manager = await managerWithDownloaded();
      service.installError = const AppUpdateException('无法打开系统安装器，请稍后重试');
      await manager.install();

      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.retryCount, 1);
      expect(manager.nextRetryAt, clock.now.add(const Duration(seconds: 2)));
      expect(manager.release, testRelease());
      expect(manager.hasDownloadedRelease, isTrue);
      expect(timers.activeCount, 1);
      expect(timers.lastActive.delay, const Duration(seconds: 2));
      await disposeManager(manager);
    });
  });

  group('更新检查服务受限', () {
    test('全部元数据源不可用：显示受限提示与 serviceLimited 错误码，不误报已是最新', () async {
      service.checkError = const AppUpdateException(
        '更新服务暂时受限，请稍后重试',
        code: appUpdateServiceLimitedCode,
      );
      final manager = createManager();
      await manager.checkNow(manual: true);

      // 不进入 upToDate（已是最新），而是失败态：等待自动重试并显示受限提示。
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.release, isNull);
      expect(manager.errorMessage, '更新服务暂时受限，请稍后重试');
      expect(manager.errorCode, appUpdateServiceLimitedCode);
      expect(manager.isBusy, isFalse);
      expect(timers.activeCount, 1);

      await manager.flushPersistence();
      final saved = (await persistedState())!;
      expect(saved.errorCode, appUpdateServiceLimitedCode);
      expect(saved.phase, 'retryWaiting');
      expect(saved.operation, 'check');
      await disposeManager(manager);
    });

    test('自动重试耗尽后进入 failed，保留受限提示供用户重试', () async {
      service.checkError = const AppUpdateException(
        '更新服务暂时受限，请稍后重试',
        code: appUpdateServiceLimitedCode,
      );
      final manager = createManager();
      await manager.checkNow(manual: true);
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);

      for (var attempt = 2; attempt <= 3; attempt++) {
        clock.advance(timers.lastActive.delay);
        timers.lastActive.fire();
        await pumpEventQueue();
        expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      }
      clock.advance(timers.lastActive.delay);
      timers.lastActive.fire();
      await pumpEventQueue();

      expect(service.checkCalls, 4);
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.errorMessage, '更新服务暂时受限，请稍后重试');
      expect(manager.errorCode, appUpdateServiceLimitedCode);
      expect(manager.pendingOperation, AppUpdateOperation.check);
      expect(manager.retryCount, 3);
      expect(timers.activeCount, 0);
      await disposeManager(manager);
    });
  });
}
