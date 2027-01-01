import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart' show SchedulerPhase, SchedulerBinding;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/presentation/app_update_dialog.dart';
import 'package:legado_cross/features/reader/presentation/app_update_progress_button.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/services/app_update/app_update_manager.dart';
import 'package:legado_cross/services/app_update/app_update_models.dart';
import 'package:legado_cross/services/app_update/app_update_store.dart';
import 'package:material_ui/material_ui.dart';

/// 64 位小写十六进制假 SHA-256（仅测试用）。
final String _testSha = List<String>.filled(64, 'a').join();

class _FakeClock {
  _FakeClock(this.now);

  DateTime now;

  DateTime call() => now;

  void advance(Duration duration) {
    now = now.add(duration);
  }
}

class _ManualTimer implements AppUpdateTimerHandle {
  _ManualTimer(this.delay, this.callback);

  final Duration delay;
  final void Function() callback;
  bool _cancelled = false;

  bool get active => !_cancelled;

  @override
  void cancel() {
    _cancelled = true;
  }

  void fire() {
    if (_cancelled) return;
    _cancelled = true;
    callback();
  }
}

class _ManualTimers {
  final List<_ManualTimer> timers = <_ManualTimer>[];

  AppUpdateTimerHandle create(Duration duration, void Function() callback) {
    final timer = _ManualTimer(duration, callback);
    timers.add(timer);
    return timer;
  }

  _ManualTimer get lastActive => timers.lastWhere((timer) => timer.active);
}

/// 内存版更新状态存储：不触盘，widget 测试在 FakeAsync 下也能即时完成读写。
class _MemoryAppUpdateStore extends AppUpdateStore {
  _MemoryAppUpdateStore() : super(supportDir: Directory('.'));

  AppUpdatePersistedState? state;

  @override
  Future<AppUpdateLoadResult> load() async => AppUpdateLoadResult(state: state);

  @override
  Future<void> save(AppUpdatePersistedState value) async {
    state = value;
  }

  @override
  Future<void> clear() async {
    state = null;
  }
}

class _FakeAppUpdateService implements AppUpdateService {
  @override
  AppUpdatePlatform platform = AppUpdatePlatform.android;

  AppVersion current = const AppVersion('1.2.0', 120);

  AppRelease? release = _release();

  Object? currentVersionError;
  Object? checkError;
  Object? installError;
  Object? openInstallSettingsError;
  Object? openDownloadError;

  Future<AppRelease?> Function(AppVersion current)? onCheck;
  Future<void> Function(
    AppRelease release,
    void Function(int received, int total) onProgress,
  )?
  onDownload;
  Future<AppInstallStatus> Function(AppRelease release)? onInstall;
  Future<void> Function()? onOpenInstallSettings;
  Future<void> Function(AppRelease release)? onOpenDownload;

  AppInstallStatus installResult = AppInstallStatus.installerOpened;

  int currentVersionCalls = 0;
  int checkCalls = 0;
  int downloadCalls = 0;
  int cancelDownloadCalls = 0;
  int installCalls = 0;
  int openInstallSettingsCalls = 0;
  int openDownloadCalls = 0;

  /// 每次 [currentVersion] 被调用时的调度阶段，用来验证检查在首帧之后发起。
  final List<SchedulerPhase> currentVersionPhases = <SchedulerPhase>[];

  /// 每次 [download] 拿到的进度回调，用来在对话框关闭后模拟服务层继续回调进度。
  final List<void Function(int received, int total)> progressCallbacks =
      <void Function(int received, int total)>[];

  @override
  Future<AppVersion> currentVersion() async {
    currentVersionCalls++;
    currentVersionPhases.add(SchedulerBinding.instance.schedulerPhase);
    final error = currentVersionError;
    if (error != null) throw error;
    return current;
  }

  @override
  Future<AppRelease?> check(AppVersion current) async {
    checkCalls++;
    final handler = onCheck;
    if (handler != null) return handler(current);
    final error = checkError;
    if (error != null) throw error;
    return release;
  }

  @override
  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {
    downloadCalls++;
    progressCallbacks.add(onProgress);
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
  Future<AppInstallStatus> install(AppRelease release) async {
    installCalls++;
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
    final handler = onOpenDownload;
    if (handler != null) {
      await handler(release);
      return;
    }
    final error = openDownloadError;
    if (error != null) throw error;
  }
}

AppRelease _release({
  AppUpdatePlatform platform = AppUpdatePlatform.android,
  String version = '1.3.0',
  int? build = 130,
  String tag = 'v1.3.0+130',
  int sizeBytes = 20 * 1024 * 1024,
}) {
  final assetName = platform.assetName;
  if (assetName == null) {
    return AppRelease.externalReleasePage(
      version: AppVersion(version, build),
      tag: tag,
    );
  }
  return AppRelease(
    version: AppVersion(version, build),
    tag: tag,
    url: Uri.parse('https://example.test/legado-cross/$tag/$assetName'),
    sizeBytes: sizeBytes,
    sha256: _testSha,
  );
}

Finder _inDialog(Finder matching) {
  return find.descendant(
    of: find.byKey(AppUpdateDialog.dialogKey),
    matching: matching,
  );
}

Future<void> _advance(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _openDialog(
  WidgetTester tester, {
  required AppUpdateManager manager,
  Size size = const Size(390, 844),
  double textScale = 1.0,
  bool disableAnimations = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  // 桌面平台初始化会读取真实支持目录里的 apply_result.json；
  // 在 FakeAsync 外完成初始化，避免真实文件 IO 在 widget 测试里挂起。
  await tester.runAsync(manager.initialize);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
        ),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          backgroundColor: ShelfPalette.bgDeep,
          body: Center(
            child: TextButton(
              onPressed: () => showAppUpdateDialog(context, manager: manager),
              child: const Text('打开更新'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开更新'));
  await _advance(tester);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  binding.platformDispatcher.views.first.physicalSize = const Size(390, 844);

  test('打开对话框时只在部分阶段重新检查，避免每次打开都强制查询', () {
    const recheckPhases = <AppUpdateManagerPhase>{
      AppUpdateManagerPhase.idle,
      AppUpdateManagerPhase.upToDate,
      AppUpdateManagerPhase.cancelled,
    };
    for (final phase in AppUpdateManagerPhase.values) {
      expect(
        AppUpdateDialog.shouldCheckOnOpen(phase),
        recheckPhases.contains(phase),
        reason: 'phase=${phase.name}',
      );
    }
  });

  group('更新对话框状态流', () {
    late AppUpdateManager manager;
    late _FakeClock clock;
    late _ManualTimers timers;
    late _FakeAppUpdateService service;
    late _MemoryAppUpdateStore store;
    late List<Uri> openedReleasePages;
    Completer<void>? releasePageGate;
    Object? releasePageError;

    Future<void> fireRetry(WidgetTester tester) async {
      final timer = timers.lastActive;
      clock.advance(timer.delay);
      timer.fire();
      await tester.pump();
      await tester.pump();
    }

    Future<void> exhaustRetries(WidgetTester tester) async {
      for (var i = 0; i < 3; i++) {
        await fireRetry(tester);
      }
    }

    Future<void> closeWithTooltip(WidgetTester tester) async {
      await tester.tap(_inDialog(find.byTooltip('关闭')));
      await _advance(tester);
      expect(find.byKey(AppUpdateDialog.dialogKey), findsNothing);
    }

    Future<void> reopenDialog(WidgetTester tester) async {
      await tester.tap(find.text('打开更新'));
      await _advance(tester);
      expect(find.byKey(AppUpdateDialog.dialogKey), findsOneWidget);
    }

    setUp(() {
      store = _MemoryAppUpdateStore();
      clock = _FakeClock(DateTime.utc(2027, 1, 1, 12));
      timers = _ManualTimers();
      service = _FakeAppUpdateService();
      openedReleasePages = <Uri>[];
      releasePageGate = null;
      releasePageError = null;
      manager = AppUpdateManager(
        service: service,
        store: store,
        now: clock.call,
        timerFactory: timers.create,
        // 桌面端安装会退出应用：测试注入 no-op，避免终止测试进程。
        exitApp: (_) {},
        openReleasePageHandler: (uri) async {
          final gate = releasePageGate;
          if (gate != null) {
            await gate.future;
          }
          final error = releasePageError;
          if (error != null) {
            throw error;
          }
          openedReleasePages.add(uri);
        },
      );
      addTearDown(() {
        // widget 测试的 FakeAsync 在收尾阶段不会主动刷新微任务，
        // 因此不能 await flushPersistence()（会永久挂起），只同步释放管理器。
        manager.dispose();
      });
    });

    testWidgets('检查中显示进度，发现新版本后展示版本与安装包大小', (tester) async {
      final gate = Completer<void>();
      service.onCheck = (current) async {
        await gate.future;
        return service.release;
      };
      await _openDialog(tester, manager: manager);

      expect(find.byKey(AppUpdateDialog.dialogKey), findsOneWidget);
      expect(_inDialog(find.text('正在检查应用更新…')), findsOneWidget);
      expect(_inDialog(find.text('检查只读取官方发布信息，不会自动下载或安装。')), findsOneWidget);
      expect(_inDialog(find.text('1.2.0（build 120）')), findsOneWidget);
      expect(service.currentVersionCalls, 1);
      expect(service.checkCalls, 1);
      expect(service.downloadCalls, 0);
      expect(service.installCalls, 0);

      gate.complete();
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(_inDialog(find.text('1.2.0（build 120）')), findsOneWidget);
      expect(_inDialog(find.text('1.3.0（build 130）')), findsOneWidget);
      expect(_inDialog(find.text('安装包大小')), findsOneWidget);
      expect(_inDialog(find.text('20.0 MB')), findsOneWidget);
      expect(_inDialog(find.text('下载更新')), findsOneWidget);
      expect(_inDialog(find.text('取消更新')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.downloadButtonKey)),
        findsOneWidget,
      );
      expect(service.downloadCalls, 0);
    });

    testWidgets('已是最新版本时可用于重新检查', (tester) async {
      service.release = null;
      await _openDialog(tester, manager: manager);

      expect(manager.phase, AppUpdateManagerPhase.upToDate);
      expect(_inDialog(find.text('已是最新版本')), findsOneWidget);
      expect(_inDialog(find.text('当前安装的阅读 App 已是最新版本，无需更新。')), findsOneWidget);
      expect(
        _inDialog(find.text('AI 助手（dsh）的运行时版本不在这里显示，请在 AI 助手面板中单独检查。')),
        findsOneWidget,
      );
      expect(service.checkCalls, 1);

      await tester.tap(_inDialog(find.text('重新检查')));
      await _advance(tester);

      expect(service.checkCalls, 2);
      expect(manager.phase, AppUpdateManagerPhase.upToDate);
      expect(_inDialog(find.text('知道了')), findsOneWidget);
    });

    testWidgets('取消下载按钮调用 cancelDownload 并回到可重新下载状态', (tester) async {
      final gate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes ~/ 4, release.sizeBytes);
        await gate.future;
        onProgress(release.sizeBytes, release.sizeBytes);
      };
      await _openDialog(tester, manager: manager);
      expect(manager.phase, AppUpdateManagerPhase.available);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.downloading);
      expect(service.downloadCalls, 1);
      expect(_inDialog(find.text('正在下载并校验更新…')), findsOneWidget);
      expect(_inDialog(find.text('下载过程可随时取消；关闭此窗口不会停止下载。')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.progressLabelKey)).data,
        '25%',
      );
      expect(_inDialog(find.text('5.0 MB / 20.0 MB')), findsOneWidget);
      final progressButton = tester.widget<AppUpdateProgressButton>(
        find.byKey(AppUpdateDialog.downloadButtonKey),
      );
      expect(progressButton.phase, AppUpdateProgressButtonPhase.downloading);
      expect(progressButton.progress, closeTo(0.25, 0.001));
      expect(progressButton.onPressed, isNull);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.cancelButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('取消下载')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsNothing,
      );

      await tester.tap(find.byKey(AppUpdateDialog.cancelButtonKey));
      await _advance(tester);

      expect(service.cancelDownloadCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.cancelled);
      expect(_inDialog(find.text('已取消下载')), findsOneWidget);
      expect(_inDialog(find.text('当前版本未受影响；需要时可重新下载更新。')), findsOneWidget);
      expect(_inDialog(find.text('已取消下载，需要时可重新点击下载。')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.progressLabelKey)),
        findsNothing,
      );
      expect(_inDialog(find.text('下载更新')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsNothing,
      );

      // cancelled 阶段重新打开会触发一次重新检查。
      await closeWithTooltip(tester);
      await reopenDialog(tester);
      expect(service.checkCalls, 2);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
    });

    testWidgets('下载中的进度按钮与取消下载同用 8px 圆角与 44px 高度，填充按圆角裁剪', (tester) async {
      final gate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes * 24 ~/ 100, release.sizeBytes);
        await gate.future;
      };
      await _openDialog(tester, manager: manager);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(manager.phase, AppUpdateManagerPhase.downloading);
      expect(
        _inDialog(
          find.descendant(
            of: find.byKey(AppUpdateDialog.downloadButtonKey),
            matching: find.text('24%'),
          ),
        ),
        findsOneWidget,
      );

      Finder materialOf(Key key) =>
          find.descendant(of: find.byKey(key), matching: find.byType(Material));
      RoundedRectangleBorder shapeOf(Key key) =>
          tester.widget<Material>(materialOf(key)).shape!
              as RoundedRectangleBorder;

      // 取消下载与进度按钮共用 8px 圆角与 44px 高度。
      for (final key in [
        AppUpdateDialog.cancelButtonKey,
        AppUpdateDialog.downloadButtonKey,
      ]) {
        expect(
          shapeOf(key).borderRadius,
          BorderRadius.circular(8),
          reason: '$key 圆角',
        );
        expect(tester.getSize(materialOf(key)).height, 44, reason: '$key 高度');
      }

      // 进度填充铺满按钮，必须显式裁剪到圆角内。
      final progressMaterial = tester.widget<Material>(
        materialOf(AppUpdateDialog.downloadButtonKey),
      );
      expect(progressMaterial.clipBehavior, Clip.antiAlias);
      final clip = tester.widget<ClipRRect>(
        find.byKey(AppUpdateProgressButton.clipKey),
      );
      expect(clip.borderRadius, BorderRadius.circular(8));
      expect(
        find.descendant(
          of: find.byKey(AppUpdateProgressButton.clipKey),
          matching: find.byKey(AppUpdateProgressButton.fillKey),
        ),
        findsOneWidget,
      );
    });

    testWidgets('下载按钮显示实时进度、校验中与下载完成状态', (tester) async {
      final progressGate = Completer<void>();
      final verifyGate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes ~/ 4, release.sizeBytes);
        await progressGate.future;
        onProgress(release.sizeBytes, release.sizeBytes);
        await verifyGate.future;
      };
      await _openDialog(tester, manager: manager);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.downloading);
      var button = tester.widget<AppUpdateProgressButton>(
        find.byKey(AppUpdateDialog.downloadButtonKey),
      );
      expect(button.phase, AppUpdateProgressButtonPhase.downloading);
      expect(button.progress, closeTo(0.25, 0.001));
      expect(button.onPressed, isNull);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.cancelButtonKey)),
        findsOneWidget,
      );

      progressGate.complete();
      await tester.pump();
      await tester.pump();

      expect(manager.phase, AppUpdateManagerPhase.verifying);
      expect(_inDialog(find.text('正在校验下载内容…')), findsOneWidget);
      expect(_inDialog(find.text('下载已完成，正在校验安装包；校验通过后才能安装。')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.progressLabelKey)).data,
        '校验中',
      );
      button = tester.widget<AppUpdateProgressButton>(
        find.byKey(AppUpdateDialog.downloadButtonKey),
      );
      expect(button.phase, AppUpdateProgressButtonPhase.verifying);
      expect(button.onPressed, isNull);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.cancelButtonKey)),
        findsOneWidget,
      );

      verifyGate.complete();
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(_inDialog(find.text('下载完成，已校验通过')), findsOneWidget);
      button = tester.widget<AppUpdateProgressButton>(
        find.byKey(AppUpdateDialog.downloadButtonKey),
      );
      expect(button.phase, AppUpdateProgressButtonPhase.completed);
      expect(button.onPressed, isNull);
      expect(_inDialog(find.text('下载完成')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('安装更新')), findsOneWidget);
      expect(service.installCalls, 0);
    });

    testWidgets('关闭对话框不会停止下载，重新打开仍显示当前进度', (tester) async {
      final gate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes ~/ 4, release.sizeBytes);
        await gate.future;
        onProgress(release.sizeBytes, release.sizeBytes);
      };
      await _openDialog(tester, manager: manager);
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(manager.phase, AppUpdateManagerPhase.downloading);
      expect(manager.bytesReceived, 5 * 1024 * 1024);

      await closeWithTooltip(tester);

      expect(service.cancelDownloadCalls, 0);
      expect(manager.phase, AppUpdateManagerPhase.downloading);
      expect(tester.takeException(), isNull);

      service.progressCallbacks.last(10 * 1024 * 1024, 20 * 1024 * 1024);
      await tester.pump();
      expect(manager.phase, AppUpdateManagerPhase.downloading);
      expect(manager.bytesReceived, 10 * 1024 * 1024);
      expect(service.cancelDownloadCalls, 0);

      await reopenDialog(tester);

      expect(_inDialog(find.text('正在下载并校验更新…')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.progressLabelKey)).data,
        '50%',
      );
      expect(_inDialog(find.text('10.0 MB / 20.0 MB')), findsOneWidget);
      final button = tester.widget<AppUpdateProgressButton>(
        find.byKey(AppUpdateDialog.downloadButtonKey),
      );
      expect(button.phase, AppUpdateProgressButtonPhase.downloading);
      expect(button.progress, closeTo(0.5, 0.001));
      expect(service.checkCalls, 1);

      gate.complete();
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(_inDialog(find.text('下载完成，已校验通过')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsOneWidget,
      );
      expect(service.downloadCalls, 1);
      expect(service.checkCalls, 1);
    });

    testWidgets('下载中直接销毁对话框不会停止下载且不报错', (tester) async {
      final gate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes ~/ 4, release.sizeBytes);
        await gate.future;
        onProgress(release.sizeBytes, release.sizeBytes);
      };
      await _openDialog(tester, manager: manager);
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(service.downloadCalls, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      expect(service.cancelDownloadCalls, 0);
      expect(manager.phase, AppUpdateManagerPhase.downloading);

      service.progressCallbacks.last(15 * 1024 * 1024, 20 * 1024 * 1024);
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(manager.phase, AppUpdateManagerPhase.downloading);
      expect(manager.bytesReceived, 15 * 1024 * 1024);

      gate.complete();
      await _advance(tester);

      expect(tester.takeException(), isNull);
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(service.cancelDownloadCalls, 0);
    });

    testWidgets('点击遮罩关闭只关界面，不取消下载', (tester) async {
      final gate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes ~/ 4, release.sizeBytes);
        await gate.future;
        onProgress(release.sizeBytes, release.sizeBytes);
      };
      await _openDialog(tester, manager: manager);
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(manager.phase, AppUpdateManagerPhase.downloading);

      await tester.tapAt(const Offset(4, 4));
      await _advance(tester);

      expect(find.byKey(AppUpdateDialog.dialogKey), findsNothing);
      expect(service.cancelDownloadCalls, 0);
      expect(manager.phase, AppUpdateManagerPhase.downloading);
      expect(tester.takeException(), isNull);
    });

    testWidgets('发现新版本后关闭再打开不会重复检查，取消更新只关闭界面', (tester) async {
      await _openDialog(tester, manager: manager);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(service.checkCalls, 1);

      await tester.tap(_inDialog(find.text('取消更新')));
      await _advance(tester);

      expect(find.byKey(AppUpdateDialog.dialogKey), findsNothing);
      expect(service.cancelDownloadCalls, 0);
      expect(service.downloadCalls, 0);

      await reopenDialog(tester);

      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(service.checkCalls, 1);
    });

    testWidgets('切换 manager 时在首帧之后再发起检查，不在 build 阶段同步检查', (tester) async {
      final second = AppUpdateManager(
        service: service,
        store: _MemoryAppUpdateStore(),
        now: clock.call,
        timerFactory: timers.create,
        exitApp: (_) {},
      );
      addTearDown(second.dispose);
      await tester.runAsync(manager.initialize);
      await tester.runAsync(second.initialize);
      service.currentVersionPhases.clear();
      service.checkCalls = 0;

      final notifier = ValueNotifier<AppUpdateManager>(manager);
      addTearDown(notifier.dispose);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildShelfTheme(),
          home: Scaffold(
            body: ValueListenableBuilder<AppUpdateManager>(
              valueListenable: notifier,
              builder: (context, value, child) =>
                  AppUpdateDialog(manager: value),
            ),
          ),
        ),
      );
      await _advance(tester);
      expect(service.checkCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.available);
      service.currentVersionPhases.clear();

      notifier.value = second;
      await tester.pump();
      await _advance(tester);

      expect(service.checkCalls, 2);
      expect(service.currentVersionPhases, <SchedulerPhase>[
        SchedulerPhase.postFrameCallbacks,
      ]);
      expect(second.phase, AppUpdateManagerPhase.available);
      expect(tester.takeException(), isNull);
    });

    testWidgets('检查进行中关闭后，迟到的检查结果不会报错并继续生效', (tester) async {
      final gate = Completer<void>();
      service.onCheck = (current) async {
        await gate.future;
        return service.release;
      };
      await _openDialog(tester, manager: manager);
      expect(_inDialog(find.text('正在检查应用更新…')), findsOneWidget);

      await closeWithTooltip(tester);

      gate.complete();
      await _advance(tester);

      expect(tester.takeException(), isNull);
      expect(service.checkCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(service.downloadCalls, 0);
      expect(service.installCalls, 0);
    });

    testWidgets('安装请求只交给系统确认，需要授权时可去设置并继续安装', (tester) async {
      service.installResult = AppInstallStatus.permissionRequired;
      await _openDialog(tester, manager: manager);
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);

      await tester.tap(find.byKey(AppUpdateDialog.installButtonKey));
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.permissionRequired);
      expect(service.installCalls, 1);
      expect(_inDialog(find.text('需要允许安装未知应用')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.openSettingsButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('去设置')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.continueInstallButtonKey)),
        findsNothing,
      );

      await tester.tap(find.byKey(AppUpdateDialog.openSettingsButtonKey));
      await _advance(tester);

      expect(service.openInstallSettingsCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.permissionRequired);
      expect(_inDialog(find.text('重新打开设置')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.continueInstallButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('继续安装')), findsOneWidget);

      service.installResult = AppInstallStatus.installerOpened;
      await tester.tap(find.byKey(AppUpdateDialog.continueInstallButtonKey));
      await _advance(tester);

      expect(service.installCalls, 2);
      expect(manager.phase, AppUpdateManagerPhase.installerOpened);
      expect(_inDialog(find.text('已交给系统确认')), findsOneWidget);
      expect(_inDialog(find.textContaining('安装成功')), findsNothing);
      expect(_inDialog(find.textContaining('已安装完成')), findsNothing);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('重新安装')), findsOneWidget);

      await tester.tap(find.byKey(AppUpdateDialog.installButtonKey));
      await _advance(tester);

      expect(service.installCalls, 3);
      expect(_inDialog(find.text('已交给系统确认')), findsOneWidget);
    });

    testWidgets('安装请求进行中防连点，关闭后延迟返回也不会报错', (tester) async {
      final installGate = Completer<void>();
      service.onInstall = (release) async {
        await installGate.future;
        return AppInstallStatus.installerOpened;
      };
      await _openDialog(tester, manager: manager);
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);

      final installButton = find.byKey(AppUpdateDialog.installButtonKey);
      await tester.tap(installButton);
      await tester.tap(installButton, warnIfMissed: false);
      await _advance(tester);

      expect(service.installCalls, 1);
      expect(_inDialog(find.text('正在请求系统安装…')), findsOneWidget);
      expect(_inDialog(find.text('正在请求安装…')), findsOneWidget);

      await tester.tap(_inDialog(find.widgetWithText(TextButton, '关闭')));
      await _advance(tester);
      expect(find.byKey(AppUpdateDialog.dialogKey), findsNothing);

      installGate.complete();
      await _advance(tester);

      expect(tester.takeException(), isNull);
      expect(service.installCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.installerOpened);
      expect(find.byKey(AppUpdateDialog.dialogKey), findsNothing);
    });

    testWidgets('检查失败后进入重试等待，倒计时可用立即重试恢复', (tester) async {
      service.checkError = StateError('offline');
      await _openDialog(tester, manager: manager);

      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(_inDialog(find.text('操作没有完成，等待自动重试')), findsOneWidget);
      expect(_inDialog(find.text('检查更新没有成功，将自动重试；也可以立即重试。')), findsOneWidget);
      expect(_inDialog(find.text('检查更新失败，请检查网络后重试')), findsOneWidget);
      expect(_inDialog(find.textContaining('offline')), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.retryCountdownKey)).data,
        '重试第 1/3 次，2 秒后',
      );
      expect(
        _inDialog(find.byKey(AppUpdateDialog.retryButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('立即重试')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.cancelButtonKey)),
        findsNothing,
      );
      expect(service.checkCalls, 1);

      clock.advance(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.retryCountdownKey)).data,
        '重试第 1/3 次，1 秒后',
      );

      clock.advance(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.retryCountdownKey)).data,
        '重试第 1/3 次，即将重试',
      );

      service.checkError = null;
      await tester.tap(find.byKey(AppUpdateDialog.retryButtonKey));
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(service.checkCalls, 2);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.retryCountdownKey)),
        findsNothing,
      );
    });

    testWidgets('自动重试耗尽后进入失败状态，可手动重试恢复', (tester) async {
      service.checkError = StateError('offline');
      await _openDialog(tester, manager: manager);
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);

      await exhaustRetries(tester);

      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(_inDialog(find.text('操作没有完成')), findsOneWidget);
      expect(_inDialog(find.byKey(AppUpdateDialog.errorKey)), findsOneWidget);
      expect(_inDialog(find.text('检查更新失败，请检查网络后重试')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.retryCountdownKey)),
        findsNothing,
      );
      expect(_inDialog(find.text('重试')), findsOneWidget);
      expect(service.checkCalls, 4);

      service.checkError = null;
      await tester.tap(find.byKey(AppUpdateDialog.retryButtonKey));
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(service.checkCalls, 5);
    });

    testWidgets('failed 阶段重新打开不自动重查，保留失败信息与重试预算', (tester) async {
      service.checkError = StateError('offline');
      await _openDialog(tester, manager: manager);
      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);

      await exhaustRetries(tester);
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.retryCount, 3);
      expect(service.checkCalls, 4);

      await closeWithTooltip(tester);
      await reopenDialog(tester);

      // failed 不自动重查：失败信息保留，已消耗的重试预算不被重置。
      expect(service.checkCalls, 4);
      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(manager.retryCount, 3);
      expect(_inDialog(find.text('操作没有完成')), findsOneWidget);
      expect(_inDialog(find.text('检查更新失败，请检查网络后重试')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.retryButtonKey)),
        findsOneWidget,
      );

      service.checkError = null;
      await tester.tap(find.byKey(AppUpdateDialog.retryButtonKey));
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(service.checkCalls, 5);
      expect(manager.retryCount, 0);
    });

    testWidgets('下载失败后等待自动重试时可取消下载', (tester) async {
      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes ~/ 4, release.sizeBytes);
        throw const AppUpdateException('下载更新失败，请检查网络后重试');
      };
      await _openDialog(tester, manager: manager);
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(manager.pendingOperation, AppUpdateOperation.download);
      expect(_inDialog(find.text('操作没有完成，等待自动重试')), findsOneWidget);
      expect(_inDialog(find.text('下载被中断，将自动重试；已下载的数据会尽量保留。')), findsOneWidget);
      expect(_inDialog(find.text('下载更新失败，请检查网络后重试')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.retryCountdownKey)).data,
        '重试第 1/3 次，2 秒后',
      );
      expect(
        _inDialog(find.byKey(AppUpdateDialog.retryButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('立即重试')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.cancelButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('取消下载')), findsOneWidget);

      await tester.tap(find.byKey(AppUpdateDialog.cancelButtonKey));
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.cancelled);
      expect(service.cancelDownloadCalls, 0);
      expect(_inDialog(find.text('已取消下载')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.retryCountdownKey)),
        findsNothing,
      );
    });

    testWidgets('键盘 Tab 聚焦下载按钮，Enter 触发下载', (tester) async {
      final gate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes ~/ 2, release.sizeBytes);
        await gate.future;
        onProgress(release.sizeBytes, release.sizeBytes);
      };
      await _openDialog(tester, manager: manager);
      expect(manager.phase, AppUpdateManagerPhase.available);

      final download = find.byKey(AppUpdateDialog.downloadButtonKey);
      BorderSide border() {
        final material = find.descendant(
          of: download,
          matching: find.byType(Material),
        );
        return (tester.widget<Material>(material).shape! as OutlinedBorder)
            .side;
      }

      bool isFocused() {
        final side = border();
        return side.color == ShelfPalette.accent &&
            side.width == kModuFocusWidth;
      }

      var tabs = 0;
      while (!isFocused() && tabs < 12) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        tabs++;
      }
      expect(isFocused(), isTrue, reason: 'Tab 应能聚焦下载按钮');

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _advance(tester);

      expect(service.downloadCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.downloading);
      expect(_inDialog(find.text('正在下载并校验更新…')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.progressLabelKey)).data,
        '50%',
      );
    });

    testWidgets('减少动画模式下下载进度即时更新', (tester) async {
      final gate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes ~/ 4, release.sizeBytes);
        await gate.future;
        onProgress(release.sizeBytes, release.sizeBytes);
      };
      await _openDialog(tester, manager: manager, disableAnimations: true);
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(manager.phase, AppUpdateManagerPhase.downloading);

      double fillRatio() {
        final button = tester.getRect(
          find.byKey(AppUpdateDialog.downloadButtonKey),
        );
        final fill = tester.getRect(
          find.byKey(AppUpdateProgressButton.fillKey),
        );
        return fill.width / button.width;
      }

      expect(fillRatio(), closeTo(0.25, 0.01));

      service.progressCallbacks.last(10 * 1024 * 1024, 20 * 1024 * 1024);
      await tester.pump();

      expect(fillRatio(), closeTo(0.5, 0.01));
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.progressLabelKey)).data,
        '50%',
      );
    });

    testWidgets('iOS 通过外链按钮打开发布页，并可再次打开', (tester) async {
      service.platform = AppUpdatePlatform.ios;
      service.release = _release(platform: AppUpdatePlatform.ios);
      final gate = Completer<void>();
      releasePageGate = gate;
      await _openDialog(tester, manager: manager);

      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.downloadButtonKey)),
        findsNothing,
      );
      expect(
        _inDialog(find.byKey(AppUpdateDialog.openReleasePageButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('打开发布页')), findsOneWidget);
      expect(
        _inDialog(find.text('将打开官方发布页，用浏览器查看并下载安装包；不会自动下载或安装。')),
        findsOneWidget,
      );
      expect(_inDialog(find.text('1.3.0（build 130）')), findsOneWidget);

      await tester.tap(find.byKey(AppUpdateDialog.openReleasePageButtonKey));
      await tester.pump();
      await tester.pump();

      expect(manager.phase, AppUpdateManagerPhase.openingReleasePage);
      expect(_inDialog(find.text('正在打开发布页面…')), findsOneWidget);
      expect(_inDialog(find.text('随后会在浏览器中打开官方发布页。')), findsOneWidget);

      gate.complete();
      await _advance(tester);

      expect(openedReleasePages, [appUpdateReleasePageUri('v1.3.0+130')]);
      expect(manager.phase, AppUpdateManagerPhase.releasePageOpened);
      expect(_inDialog(find.text('已请求打开发布页面')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.reopenDownloadButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('再次打开下载页')), findsOneWidget);

      await tester.tap(find.byKey(AppUpdateDialog.reopenDownloadButtonKey));
      await _advance(tester);

      expect(openedReleasePages.length, 2);
      expect(openedReleasePages.last, appUpdateReleasePageUri('v1.3.0+130'));
      expect(_inDialog(find.text('已请求打开发布页面')), findsOneWidget);
    });

    testWidgets('桌面端走应用内下载、校验并进入可安装状态', (tester) async {
      service.platform = AppUpdatePlatform.windows;
      service.release = _release(platform: AppUpdatePlatform.windows);
      final progressGate = Completer<void>();
      final verifyGate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(release.sizeBytes ~/ 4, release.sizeBytes);
        await progressGate.future;
        onProgress(release.sizeBytes, release.sizeBytes);
        await verifyGate.future;
      };
      await _openDialog(tester, manager: manager);

      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(
        _inDialog(find.text('下载并校验完成后，再由你在应用内确认安装；安装时会退出应用、替换当前版本并自动重启。')),
        findsOneWidget,
      );
      expect(_inDialog(find.text('压缩包大小')), findsOneWidget);
      expect(_inDialog(find.text('20.0 MB')), findsOneWidget);
      expect(_inDialog(find.text('下载更新')), findsOneWidget);
      expect(_inDialog(find.text('打开发布页')), findsNothing);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.openReleasePageButtonKey)),
        findsNothing,
      );
      var button = tester.widget<AppUpdateProgressButton>(
        find.byKey(AppUpdateDialog.downloadButtonKey),
      );
      expect(button.phase, AppUpdateProgressButtonPhase.ready);
      expect(button.onPressed, isNotNull);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);

      expect(service.downloadCalls, 1);
      expect(service.openDownloadCalls, 0);
      expect(manager.phase, AppUpdateManagerPhase.downloading);
      button = tester.widget<AppUpdateProgressButton>(
        find.byKey(AppUpdateDialog.downloadButtonKey),
      );
      expect(button.phase, AppUpdateProgressButtonPhase.downloading);
      expect(button.progress, closeTo(0.25, 0.001));
      expect(button.onPressed, isNull);

      progressGate.complete();
      await tester.pump();
      await tester.pump();

      expect(manager.phase, AppUpdateManagerPhase.verifying);
      button = tester.widget<AppUpdateProgressButton>(
        find.byKey(AppUpdateDialog.downloadButtonKey),
      );
      expect(button.phase, AppUpdateProgressButtonPhase.verifying);
      expect(button.onPressed, isNull);

      verifyGate.complete();
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(service.openDownloadCalls, 0);
      expect(_inDialog(find.text('下载完成，已校验通过')), findsOneWidget);
      expect(
        _inDialog(find.text('点击「安装更新」后将退出本应用，由替换脚本替换当前版本并自动重启。')),
        findsOneWidget,
      );
      button = tester.widget<AppUpdateProgressButton>(
        find.byKey(AppUpdateDialog.downloadButtonKey),
      );
      expect(button.phase, AppUpdateProgressButtonPhase.completed);
      expect(button.onPressed, isNull);
      expect(_inDialog(find.text('下载完成')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('安装更新')), findsOneWidget);
    });

    testWidgets('桌面端确认安装后进入重启替换阶段', (tester) async {
      service.platform = AppUpdatePlatform.macos;
      service.release = _release(platform: AppUpdatePlatform.macos);
      await _openDialog(tester, manager: manager);
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);

      await tester.tap(find.byKey(AppUpdateDialog.installButtonKey));
      await _advance(tester);

      expect(service.installCalls, 1);
      expect(manager.phase, AppUpdateManagerPhase.restarting);
      expect(_inDialog(find.text('正在重启应用…')), findsOneWidget);
      expect(_inDialog(find.text('应用即将退出，由替换脚本完成更新替换并重新启动。')), findsOneWidget);
    });

    testWidgets('窄屏大字号下对话框可滚动、按钮不小于 44 且不溢出', (tester) async {
      service.checkError = StateError('offline');
      await _openDialog(
        tester,
        manager: manager,
        size: const Size(320, 640),
        textScale: 2.0,
      );
      await exhaustRetries(tester);
      expect(manager.phase, AppUpdateManagerPhase.failed);

      final dialog = find.byKey(AppUpdateDialog.dialogKey);
      expect(tester.takeException(), isNull);
      final dialogSize = tester.getSize(dialog);
      expect(dialogSize.height, lessThanOrEqualTo(640 * 0.86 + 0.5));
      expect(dialogSize.width, lessThanOrEqualTo(320));
      expect(_inDialog(find.text('操作没有完成')), findsOneWidget);

      final retry = find.byKey(AppUpdateDialog.retryButtonKey);
      expect(tester.getSize(retry).height, greaterThanOrEqualTo(44));
      final closeButton = find.descendant(
        of: dialog,
        matching: find.widgetWithText(TextButton, '关闭'),
      );
      expect(tester.getSize(closeButton).height, greaterThanOrEqualTo(44));

      await tester.drag(dialog, const Offset(0, -160));
      await tester.pump();
      expect(tester.takeException(), isNull);

      service.checkError = null;
      await tester.ensureVisible(retry);
      await tester.pump();
      await tester.tap(retry);
      await _advance(tester);

      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);

      final downloadButton = find.byKey(AppUpdateDialog.downloadButtonKey);
      await tester.ensureVisible(downloadButton);
      await tester.pump();
      final downloadSize = tester.getSize(downloadButton);
      expect(downloadSize.width, greaterThanOrEqualTo(44));
      expect(downloadSize.height, greaterThanOrEqualTo(44));
      expect(tester.takeException(), isNull);
    });
  });
}
