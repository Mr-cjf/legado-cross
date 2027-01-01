import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/app_update_dialog.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/settings_app_update_section.dart';
import 'package:legado_cross/features/reader/presentation/shelf_components.dart';
import 'package:legado_cross/features/reader/presentation/shelf_page.dart';
import 'package:legado_cross/features/reader/presentation/sidebar_navigation.dart';
import 'package:legado_cross/services/app_update/app_update_manager.dart';
import 'package:legado_cross/services/app_update/app_update_scheduler.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';
import 'package:legado_cross/services/app_update/app_update_store.dart';
import 'package:material_ui/material_ui.dart';

const ValueKey<String> _mobileEntryKey = ValueKey<String>('app-update-entry');
const ValueKey<String> _desktopEntryKey = ValueKey<String>(
  'app-update-entry-desktop',
);
const ValueKey<String> _badgeKey = ValueKey<String>('app-update-entry-badge');
const String _sha = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    'aaaaaaaaaaaaaaaa';

class _FakeAppUpdateService implements AppUpdateService {
  _FakeAppUpdateService({this.platform = AppUpdatePlatform.android});

  @override
  final AppUpdatePlatform platform;

  AppVersion current = const AppVersion('1.2.0', 120);

  AppRelease? release = AppRelease(
    version: const AppVersion('1.3.0', 130),
    tag: 'v1.3.0',
    url: Uri.parse('https://example.test/legado-cross/app.apk'),
    sizeBytes: 4096,
    sha256: _sha,
  );

  Object? currentVersionError;
  Object? checkError;
  Future<void> Function(
    AppRelease release,
    void Function(int received, int total) onProgress,
  )?
  onDownload;

  int currentVersionCalls = 0;
  int checkCalls = 0;
  int downloadCalls = 0;

  @override
  Future<AppVersion> currentVersion() async {
    currentVersionCalls++;
    final error = currentVersionError;
    if (error != null) throw error;
    return current;
  }

  @override
  Future<AppRelease?> check(AppVersion current) async {
    checkCalls++;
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
    final handler = onDownload;
    if (handler != null) {
      await handler(release, onProgress);
    } else {
      onProgress(release.sizeBytes, release.sizeBytes);
    }
  }

  @override
  Future<AppInstallStatus> install(AppRelease release) async =>
      AppInstallStatus.installerOpened;

  @override
  Future<void> openInstallSettings() async {}

  @override
  Future<void> openDownload(AppRelease release) async {}

  @override
  void cancelDownload() {}
}

class _ManualTimer implements AppUpdateTimerHandle {
  _ManualTimer(this.duration, this.callback);

  final Duration duration;
  final void Function() callback;
  bool cancelled = false;

  @override
  void cancel() => cancelled = true;

  void fire() {
    if (cancelled) return;
    callback();
  }
}

class _RecordingTimers {
  final List<_ManualTimer> timers = <_ManualTimer>[];

  AppUpdateTimerHandle create(Duration duration, void Function() callback) {
    final timer = _ManualTimer(duration, callback);
    timers.add(timer);
    return timer;
  }

  _ManualTimer get last => timers.last;
}

class _FakeClock {
  DateTime now = DateTime(2027, 1, 1, 12);

  DateTime call() => now;

  void advance(Duration duration) => now = now.add(duration);
}

/// 内存版更新状态存储：不触盘，FakeAsync 下也能即时完成读写，
/// 避免对话框打开时触发的检查/持久化在真实文件 IO 上死等。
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

Future<AppUpdateManager> _createManager(
  WidgetTester tester, {
  required _FakeAppUpdateService service,
  _RecordingTimers? timers,
  _FakeClock? clock,
}) async {
  final manager = AppUpdateManager(
    service: service,
    store: _MemoryAppUpdateStore(),
    now: (clock ?? _FakeClock()).call,
    timerFactory: (timers ?? _RecordingTimers()).create,
  );
  addTearDown(manager.dispose);
  await tester.runAsync(manager.initialize);
  return manager;
}

Future<void> _pumpShelf(
  WidgetTester tester, {
  required Size size,
  AppUpdateManager? manager,
  AppUpdateScheduler? scheduler,
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final services = createDefaultAppServices();
  final controller = ReaderController(
    storage: InMemoryReaderStorage(),
    services: services,
    progressSaveDebounce: const Duration(milliseconds: 1),
  );
  addTearDown(controller.dispose);
  await controller.load();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        backgroundColor: ShelfPalette.bgDeep,
        body: ShelfPage(
          controller: controller,
          importService: SourceImportService(services),
          onOpenBook: (book, {restart = false}) {},
          appUpdateManager: manager,
          appUpdateScheduler: scheduler,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _checkForUpdate(
  WidgetTester tester,
  AppUpdateManager manager,
) async {
  await tester.runAsync(() async {
    await manager.checkNow();
    await manager.flushPersistence();
  });
  await tester.pump();
}

/// 关闭统一设置路由（快捷入口直达分组时返回直接回到书架）。
Future<void> _closeSettings(WidgetTester tester) async {
  final detail = find.byKey(const ValueKey<String>('settings-detail-app'));
  if (detail.evaluate().isEmpty) return;
  Navigator.of(tester.element(detail)).pop();
  await tester.pumpAndSettle();
}

void main() {
  group('书架更新入口状态', () {
    testWidgets('未注入 manager 时隐藏更新入口', (tester) async {
      await _pumpShelf(tester, size: const Size(800, 900));

      expect(tester.takeException(), isNull);
      expect(find.byKey(_mobileEntryKey), findsNothing);
      expect(find.byKey(_desktopEntryKey), findsNothing);
      expect(find.text(AppUpdateEntryButton.label), findsNothing);
      expect(find.byTooltip(AppUpdateEntryButton.tooltip), findsNothing);
    });

    testWidgets('available 显示角标与「发现新版本」', (tester) async {
      final service = _FakeAppUpdateService();
      final manager = await _createManager(tester, service: service);
      await _pumpShelf(
        tester,
        size: const Size(800, 900),
        manager: manager,
      );
      await _checkForUpdate(tester, manager);

      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(find.byKey(_mobileEntryKey), findsOneWidget);
      expect(find.byKey(_badgeKey), findsOneWidget);
      expect(find.text(AppUpdateEntryButton.label), findsOneWidget);
      expect(find.text('发现新版本'), findsOneWidget);
    });

    testWidgets('downloading 显示环形进度与百分比文案', (tester) async {
      final service = _FakeAppUpdateService();
      final gate = Completer<void>();
      service.onDownload = (release, onProgress) async {
        onProgress(1024, 4096);
        await gate.future;
      };
      final manager = await _createManager(tester, service: service);
      await _pumpShelf(
        tester,
        size: const Size(800, 900),
        manager: manager,
      );
      await _checkForUpdate(tester, manager);

      await tester.runAsync(() async {
        unawaited(manager.download());
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();

      expect(manager.phase, AppUpdateManagerPhase.downloading);
      expect(find.text('正在下载 25%'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is CircularProgressIndicator && widget.value == 0.25,
        ),
        findsOneWidget,
      );
      expect(find.byKey(_badgeKey), findsNothing);

      await tester.runAsync(() async {
        gate.complete();
        await manager.flushPersistence();
      });
      await tester.pump();
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(find.text('下载完成，可安装'), findsOneWidget);
      expect(find.byKey(_badgeKey), findsOneWidget);
    });

    testWidgets('失败后等待自动重试显示「第 n/3 次重试」', (tester) async {
      final service = _FakeAppUpdateService()
        ..checkError = const AppUpdateException('网络异常');
      final timers = _RecordingTimers();
      final clock = _FakeClock();
      final manager = await _createManager(
        tester,
        service: service,
        timers: timers,
        clock: clock,
      );
      await _pumpShelf(
        tester,
        size: const Size(800, 900),
        manager: manager,
      );
      await _checkForUpdate(tester, manager);

      expect(manager.phase, AppUpdateManagerPhase.retryWaiting);
      expect(find.text('第 1/3 次重试'), findsOneWidget);
      expect(find.byKey(_badgeKey), findsNothing);

      // 自动重试耗尽后进入 failed，显示失败提示与角标。
      await tester.runAsync(() async {
        var guard = 0;
        while (manager.phase == AppUpdateManagerPhase.retryWaiting &&
            guard++ < 5) {
          clock.advance(const Duration(seconds: 30));
          timers.last.fire();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await manager.flushPersistence();
      });
      await tester.pump();

      expect(manager.phase, AppUpdateManagerPhase.failed);
      expect(find.text('更新失败，点击重试'), findsOneWidget);
      expect(find.byKey(_badgeKey), findsOneWidget);
    });

    testWidgets('下载并校验完成显示完成提示', (tester) async {
      final service = _FakeAppUpdateService();
      final manager = await _createManager(tester, service: service);
      await _pumpShelf(
        tester,
        size: const Size(800, 900),
        manager: manager,
      );
      await _checkForUpdate(tester, manager);

      await tester.runAsync(() async {
        await manager.download();
        await manager.flushPersistence();
      });
      await tester.pump();

      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(find.text('下载完成，可安装'), findsOneWidget);
      expect(find.byKey(_badgeKey), findsOneWidget);
    });

    testWidgets('点击入口进入统一设置的应用更新组', (tester) async {
      final service = _FakeAppUpdateService();
      final manager = await _createManager(tester, service: service);
      await _pumpShelf(
        tester,
        size: const Size(800, 900),
        manager: manager,
      );

      await tester.tap(find.byKey(_mobileEntryKey));
      await tester.pumpAndSettle();

      // 更新入口改走统一设置路由：直达「应用更新」组并复用现有管理器。
      expect(
        find.byKey(const ValueKey<String>('settings-detail-app')),
        findsOneWidget,
      );
      expect(find.byKey(SettingsAppUpdateSection.sectionKey), findsOneWidget);
      expect(find.byType(AppUpdateDialog), findsNothing);

      await _closeSettings(tester);
      expect(
        find.byKey(const ValueKey<String>('settings-detail-app')),
        findsNothing,
      );
      await tester.runAsync(manager.flushPersistence);
    });
  });

  group('书架入口布局', () {
    testWidgets('平板书架品牌行显示带字的「检查应用更新」并可点击', (tester) async {
      final service = _FakeAppUpdateService();
      final manager = await _createManager(tester, service: service);
      await _pumpShelf(
        tester,
        size: const Size(800, 900),
        manager: manager,
      );

      expect(tester.takeException(), isNull);
      expect(find.text(AppUpdateEntryButton.label), findsOneWidget);
      expect(find.byKey(_mobileEntryKey), findsOneWidget);
      expect(find.byKey(_desktopEntryKey), findsNothing);
      expect(
        tester.getSize(find.byKey(_mobileEntryKey)).height,
        greaterThanOrEqualTo(44),
      );
    });

    testWidgets('极窄屏收成 44×44 图标入口并保留 tooltip', (tester) async {
      final service = _FakeAppUpdateService();
      final manager = await _createManager(tester, service: service);
      await _pumpShelf(
        tester,
        size: const Size(320, 640),
        manager: manager,
      );

      expect(tester.takeException(), isNull);
      expect(find.text(AppUpdateEntryButton.label), findsNothing);
      expect(find.byTooltip(AppUpdateEntryButton.tooltip), findsOneWidget);
      final entry = find.byKey(_mobileEntryKey);
      expect(entry, findsOneWidget);
      final entrySize = tester.getSize(entry);
      expect(entrySize.width, greaterThanOrEqualTo(44));
      expect(entrySize.height, greaterThanOrEqualTo(44));
    });

    testWidgets('大字号下品牌行同样收成图标入口，不挤压其他内容', (tester) async {
      final service = _FakeAppUpdateService();
      final manager = await _createManager(tester, service: service);
      await _pumpShelf(
        tester,
        size: const Size(390, 844),
        manager: manager,
        textScale: 1.6,
      );

      expect(tester.takeException(), isNull);
      expect(find.text(AppUpdateEntryButton.label), findsNothing);
      expect(find.byTooltip(AppUpdateEntryButton.tooltip), findsOneWidget);
      final entry = find.byKey(_mobileEntryKey);
      expect(entry, findsOneWidget);
      final entrySize = tester.getSize(entry);
      expect(entrySize.width, greaterThanOrEqualTo(44));
      expect(entrySize.height, greaterThanOrEqualTo(44));
      expect(find.text('我的书架'), findsOneWidget);
    });

    testWidgets('桌面书架侧栏底部有同名独立入口，点击进入设置应用更新组', (tester) async {
      final service = _FakeAppUpdateService(
        platform: AppUpdatePlatform.windows,
      );
      final manager = await _createManager(tester, service: service);
      await _pumpShelf(
        tester,
        size: const Size(1280, 800),
        manager: manager,
      );

      expect(tester.takeException(), isNull);
      final entry = find.byKey(_desktopEntryKey);
      expect(entry, findsOneWidget);
      expect(find.text(AppUpdateEntryButton.label), findsOneWidget);
      expect(find.byKey(_mobileEntryKey), findsNothing);
      expect(tester.getSize(entry).height, greaterThanOrEqualTo(44));

      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('settings-detail-app')),
        findsOneWidget,
      );
      expect(find.byKey(SettingsAppUpdateSection.sectionKey), findsOneWidget);
      expect(find.byType(AppUpdateDialog), findsNothing);
      await _closeSettings(tester);
      await tester.runAsync(manager.flushPersistence);
    });

    testWidgets('窄高中屏（1024×420，缩放 2.0）：移动档抽屉不占位不溢出，顶栏图标入口保留 tooltip 并进入设置应用更新组', (
      tester,
    ) async {
      final service = _FakeAppUpdateService();
      final manager = await _createManager(tester, service: service);
      await _pumpShelf(
        tester,
        size: const Size(1024, 420),
        manager: manager,
        textScale: 2.0,
      );

      expect(tester.takeException(), isNull);
      // 1024 宽属平板档悬浮抽屉：默认收起、正文满宽，不再常驻 rail 侧栏。
      final sidebar = find.byType(ShelfSidebar);
      expect(sidebar, findsOneWidget);
      expect(tester.widget<ShelfSidebar>(sidebar).overlayDrawer, isTrue);
      expect(
        tester.getSize(sidebar).width,
        closeTo(sidebarDrawerWidthFor(1024), 0.5),
      );
      expect(find.byKey(_desktopEntryKey), findsNothing);

      expect(find.text(AppUpdateEntryButton.label), findsNothing);
      expect(find.byTooltip(AppUpdateEntryButton.tooltip), findsOneWidget);
      final entry = find.byKey(_mobileEntryKey);
      expect(entry, findsOneWidget);
      final entrySize = tester.getSize(entry);
      expect(entrySize.width, greaterThanOrEqualTo(44));
      expect(entrySize.height, greaterThanOrEqualTo(44));

      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('settings-detail-app')),
        findsOneWidget,
      );
      expect(find.byKey(SettingsAppUpdateSection.sectionKey), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _closeSettings(tester);
      await tester.runAsync(manager.flushPersistence);
    });
  });
}
