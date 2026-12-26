import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/app_update_dialog.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/shelf_components.dart';
import 'package:legado_cross/features/reader/presentation/shelf_page.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';
import 'package:material_ui/material_ui.dart';

const ValueKey<String> _mobileEntryKey = ValueKey<String>('app-update-entry');
const ValueKey<String> _desktopEntryKey = ValueKey<String>(
  'app-update-entry-desktop',
);

class _FakeAppUpdateService implements AppUpdateService {
  _FakeAppUpdateService({this.platform = AppUpdatePlatform.android});

  @override
  final AppUpdatePlatform platform;

  AppVersion current = const AppVersion('1.2.0', 120);

  AppRelease? release = AppRelease(
    version: const AppVersion('1.3.0', 130),
    tag: 'v1.3.0',
    url: Uri.parse('https://example.test/legado-cross/app.apk'),
    sizeBytes: 20 * 1024 * 1024,
    sha256: 'abc123',
  );

  Object? currentVersionError;
  Object? checkError;
  Object? downloadError;
  Object? installError;
  Object? openSettingsError;
  Object? openDownloadError;

  Completer<void>? checkGate;
  Completer<void>? downloadGate;
  Completer<void>? installGate;
  Completer<void>? openSettingsGate;
  Completer<void>? openDownloadGate;

  AppInstallStatus installStatus = AppInstallStatus.installerOpened;

  /// 为 false 时 [cancelDownload] 不结束挂起的下载，用于模拟取消后旧下载
  /// 仍继续回调进度的情形。
  bool cancelCompletesPendingDownload = true;

  /// 每次 [download] 拿到的进度回调，用来在取消后模拟迟到的旧进度。
  final List<void Function(int received, int total)> progressCallbacks =
      <void Function(int received, int total)>[];

  int currentVersionCalls = 0;
  int checkCalls = 0;
  int downloadCalls = 0;
  int cancelCalls = 0;
  int installCalls = 0;
  int openSettingsCalls = 0;
  int openDownloadCalls = 0;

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
    final gate = checkGate;
    if (gate != null) await gate.future;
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
    onProgress(release.sizeBytes ~/ 4, release.sizeBytes);
    final gate = downloadGate;
    if (gate != null) await gate.future;
    final error = downloadError;
    if (error != null) throw error;
    onProgress(release.sizeBytes, release.sizeBytes);
  }

  @override
  Future<AppInstallStatus> install(AppRelease release) async {
    installCalls++;
    final gate = installGate;
    if (gate != null) await gate.future;
    final error = installError;
    if (error != null) throw error;
    return installStatus;
  }

  @override
  Future<void> openInstallSettings() async {
    openSettingsCalls++;
    final gate = openSettingsGate;
    if (gate != null) await gate.future;
    final error = openSettingsError;
    if (error != null) throw error;
  }

  @override
  Future<void> openDownload(AppRelease release) async {
    openDownloadCalls++;
    final gate = openDownloadGate;
    if (gate != null) await gate.future;
    final error = openDownloadError;
    if (error != null) throw error;
  }

  @override
  void cancelDownload() {
    cancelCalls++;
    final gate = downloadGate;
    downloadGate = null;
    if (cancelCompletesPendingDownload && gate != null && !gate.isCompleted) {
      gate.completeError(const AppUpdateException('下载已取消'));
    }
  }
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
  required _FakeAppUpdateService fake,
  Size size = const Size(390, 844),
  double textScale = 1.0,
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          backgroundColor: ShelfPalette.bgDeep,
          body: Center(
            child: TextButton(
              onPressed: () => showAppUpdateDialog(context, service: fake),
              child: const Text('打开更新'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开更新'));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await _advance(tester);
  }
}

Future<ReaderController> _pumpShelf(
  WidgetTester tester, {
  required _FakeAppUpdateService fake,
  required Size size,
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
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        backgroundColor: ShelfPalette.bgDeep,
        body: ShelfPage(
          controller: controller,
          importService: SourceImportService(services),
          onOpenBook: (book, {restart = false}) {},
          appUpdateService: fake,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  binding.platformDispatcher.views.first.physicalSize = const Size(390, 844);

  group('更新对话框状态流', () {
    testWidgets('检查中显示进度，发现新版本后展示当前版本、新版本与安装包大小', (tester) async {
      final fake = _FakeAppUpdateService()..checkGate = Completer<void>();
      await _openDialog(tester, fake: fake, settle: false);

      expect(find.byKey(AppUpdateDialog.dialogKey), findsOneWidget);
      expect(_inDialog(find.text('正在检查应用更新…')), findsOneWidget);
      expect(_inDialog(find.text('1.2.0（build 120）')), findsOneWidget);
      expect(fake.currentVersionCalls, 1);
      expect(fake.checkCalls, 1);
      expect(fake.downloadCalls, 0);
      expect(fake.installCalls, 0);

      fake.checkGate!.complete();
      await tester.pumpAndSettle();

      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(_inDialog(find.text('当前版本')), findsOneWidget);
      expect(_inDialog(find.text('1.2.0（build 120）')), findsOneWidget);
      expect(_inDialog(find.text('新版本')), findsOneWidget);
      expect(_inDialog(find.text('1.3.0（build 130）')), findsOneWidget);
      expect(_inDialog(find.text('安装包大小')), findsOneWidget);
      expect(_inDialog(find.text('20.0 MB')), findsOneWidget);
      expect(_inDialog(find.textContaining('AI 助手（dsh）')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.downloadButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('下载更新')), findsOneWidget);
      expect(fake.downloadCalls, 0);
      expect(fake.installCalls, 0);
    });

    testWidgets('已是最新版本时可用于重新检查', (tester) async {
      final fake = _FakeAppUpdateService()..release = null;
      await _openDialog(tester, fake: fake);

      expect(_inDialog(find.text('已是最新版本')), findsOneWidget);
      expect(_inDialog(find.text('1.2.0（build 120）')), findsOneWidget);
      expect(
        _inDialog(find.text('AI 助手（dsh）的运行时版本不在这里显示，请在 AI 助手面板中单独检查。')),
        findsOneWidget,
      );
      expect(fake.checkCalls, 1);

      await tester.tap(_inDialog(find.text('重新检查')));
      await tester.pumpAndSettle();
      expect(fake.checkCalls, 2);
      expect(_inDialog(find.text('已是最新版本')), findsOneWidget);
    });

    testWidgets('下载显示百分比，取消后可重新下载，校验完成后可安装', (tester) async {
      final fake = _FakeAppUpdateService()..downloadGate = Completer<void>();
      await _openDialog(tester, fake: fake);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);

      expect(fake.downloadCalls, 1);
      expect(_inDialog(find.text('正在下载并校验更新…')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.progressLabelKey)).data,
        '25%',
      );
      expect(_inDialog(find.text('5.0 MB / 20.0 MB')), findsOneWidget);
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
      await tester.pumpAndSettle();

      expect(fake.cancelCalls, 1);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(_inDialog(find.text('已取消下载，需要时可重新点击下载。')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.progressLabelKey)),
        findsNothing,
      );
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsNothing,
      );

      fake.downloadGate = Completer<void>();
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(fake.downloadCalls, 2);
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.progressLabelKey)).data,
        '25%',
      );

      fake.downloadGate!.complete();
      await tester.pumpAndSettle();

      expect(_inDialog(find.text('下载完成，已校验通过')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('安装更新')), findsOneWidget);
      expect(fake.installCalls, 0);
    });

    testWidgets('安装只交给系统确认，不宣称安装成功，取消后可重新安装', (tester) async {
      final fake = _FakeAppUpdateService();
      await _openDialog(tester, fake: fake);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await tester.pumpAndSettle();
      expect(_inDialog(find.text('下载完成，已校验通过')), findsOneWidget);

      await tester.tap(find.byKey(AppUpdateDialog.installButtonKey));
      await tester.pumpAndSettle();

      expect(fake.installCalls, 1);
      expect(fake.openSettingsCalls, 0);
      expect(_inDialog(find.text('已交给系统确认')), findsOneWidget);
      expect(_inDialog(find.textContaining('安装成功')), findsNothing);
      expect(_inDialog(find.textContaining('已安装完成')), findsNothing);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('重新安装')), findsOneWidget);

      await tester.tap(find.byKey(AppUpdateDialog.installButtonKey));
      await tester.pumpAndSettle();
      expect(fake.installCalls, 2);
      expect(_inDialog(find.text('已交给系统确认')), findsOneWidget);
    });

    testWidgets('读取当前版本失败时显示中文兜底且不查询新版本，重试后恢复', (tester) async {
      final fake = _FakeAppUpdateService()
        ..currentVersionError = const AppUpdateException('检查更新失败，请检查网络后重试');
      await _openDialog(tester, fake: fake);

      expect(_inDialog(find.text('操作没有完成')), findsOneWidget);
      expect(_inDialog(find.text('检查更新失败，请检查网络后重试')), findsOneWidget);
      expect(fake.currentVersionCalls, 1);
      expect(fake.checkCalls, 0);

      fake.currentVersionError = null;
      await tester.tap(find.byKey(AppUpdateDialog.retryButtonKey));
      await tester.pumpAndSettle();

      expect(fake.currentVersionCalls, 2);
      expect(fake.checkCalls, 1);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
    });

    testWidgets('检查失败不暴露原始异常，重试后可发现新版本', (tester) async {
      final fake = _FakeAppUpdateService()
        ..checkError = const AppUpdateException('network timeout 500');
      await _openDialog(tester, fake: fake);

      expect(_inDialog(find.text('操作没有完成')), findsOneWidget);
      expect(_inDialog(find.text('检查更新失败，请检查网络后重试。')), findsOneWidget);
      expect(_inDialog(find.byKey(AppUpdateDialog.errorKey)), findsOneWidget);
      expect(_inDialog(find.textContaining('network timeout')), findsNothing);
      expect(fake.checkCalls, 1);
      expect(fake.downloadCalls, 0);

      fake.checkError = null;
      await tester.tap(find.byKey(AppUpdateDialog.retryButtonKey));
      await tester.pumpAndSettle();

      expect(fake.checkCalls, 2);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(_inDialog(find.byKey(AppUpdateDialog.errorKey)), findsNothing);
    });

    testWidgets('下载失败只显示中文兜底，重试后进入可安装状态', (tester) async {
      final fake = _FakeAppUpdateService()
        ..downloadError = const FormatException(
          'secret-token /tmp/private/path',
        );
      await _openDialog(tester, fake: fake);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await tester.pumpAndSettle();

      expect(fake.downloadCalls, 1);
      expect(_inDialog(find.text('操作没有完成')), findsOneWidget);
      expect(_inDialog(find.text('下载更新失败，请检查网络后重试。')), findsOneWidget);
      expect(_inDialog(find.byKey(AppUpdateDialog.errorKey)), findsOneWidget);
      expect(_inDialog(find.textContaining('secret-token')), findsNothing);
      expect(_inDialog(find.textContaining('FormatException')), findsNothing);
      expect(_inDialog(find.textContaining('/tmp/private')), findsNothing);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsNothing,
      );

      fake.downloadError = null;
      await tester.tap(find.byKey(AppUpdateDialog.retryButtonKey));
      await tester.pumpAndSettle();

      expect(fake.downloadCalls, 2);
      expect(_inDialog(find.text('下载完成，已校验通过')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.retryButtonKey)),
        findsNothing,
      );
    });

    testWidgets('安装失败只显示中文兜底，重试后交给系统确认', (tester) async {
      final fake = _FakeAppUpdateService()
        ..installError = StateError('secret-installer-token');
      await _openDialog(tester, fake: fake);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppUpdateDialog.installButtonKey));
      await tester.pumpAndSettle();

      expect(fake.installCalls, 1);
      expect(_inDialog(find.text('操作没有完成')), findsOneWidget);
      expect(_inDialog(find.text('无法开始安装，请稍后重试。')), findsOneWidget);
      expect(
        _inDialog(find.textContaining('secret-installer-token')),
        findsNothing,
      );
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsNothing,
      );

      fake.installError = null;
      await tester.tap(find.byKey(AppUpdateDialog.retryButtonKey));
      await tester.pumpAndSettle();

      expect(fake.installCalls, 2);
      expect(_inDialog(find.text('已交给系统确认')), findsOneWidget);
    });

    testWidgets('需要授权时先解释，不自动打开设置；去设置失败或成功回来可继续安装', (tester) async {
      final fake = _FakeAppUpdateService()
        ..installStatus = AppInstallStatus.permissionRequired;
      await _openDialog(tester, fake: fake);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppUpdateDialog.installButtonKey));
      await tester.pumpAndSettle();

      expect(fake.installCalls, 1);
      expect(fake.openSettingsCalls, 0);
      expect(fake.openDownloadCalls, 0);
      expect(_inDialog(find.text('需要允许安装未知应用')), findsOneWidget);
      expect(
        _inDialog(find.text('本应用不会自行跳转或修改系统权限；授权后回到这里继续安装。')),
        findsOneWidget,
      );
      expect(_inDialog(find.text('去设置')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.openSettingsButtonKey)),
        findsOneWidget,
      );
      expect(
        _inDialog(find.byKey(AppUpdateDialog.continueInstallButtonKey)),
        findsNothing,
      );
      expect(_inDialog(find.text('待安装版本')), findsOneWidget);

      // 去设置打开失败：给出中文说明与兜底文案，仍保留待安装状态。
      fake.openSettingsError = StateError('settings intent /data/secret');
      await tester.tap(find.byKey(AppUpdateDialog.openSettingsButtonKey));
      await tester.pumpAndSettle();

      expect(fake.openSettingsCalls, 1);
      expect(
        _inDialog(find.text('无法打开系统设置，请手动前往系统设置，为阅读开启「安装未知应用」权限。')),
        findsOneWidget,
      );
      expect(_inDialog(find.textContaining('/data/secret')), findsNothing);
      expect(_inDialog(find.text('需要允许安装未知应用')), findsOneWidget);
      expect(_inDialog(find.text('重新打开设置')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.continueInstallButtonKey)),
        findsOneWidget,
      );
      expect(fake.installCalls, 1);

      // 重新打开设置成功：错误消失，等待用户手动点「继续安装」。
      fake.openSettingsError = null;
      await tester.tap(find.byKey(AppUpdateDialog.openSettingsButtonKey));
      await tester.pumpAndSettle();

      expect(fake.openSettingsCalls, 2);
      expect(_inDialog(find.byKey(AppUpdateDialog.errorKey)), findsNothing);
      expect(
        _inDialog(find.text('请在系统设置中开启权限后回到这里，点击「继续安装」。')),
        findsOneWidget,
      );
      expect(fake.installCalls, 1);
      expect(_inDialog(find.text('继续安装')), findsOneWidget);

      fake.installStatus = AppInstallStatus.installerOpened;
      await tester.tap(find.byKey(AppUpdateDialog.continueInstallButtonKey));
      await tester.pumpAndSettle();

      expect(fake.installCalls, 2);
      expect(fake.openSettingsCalls, 2);
      expect(_inDialog(find.text('已交给系统确认')), findsOneWidget);
    });

    testWidgets('去设置切后台再回来不会取消已完成的下载；首次仍未授权再次显示去设置，第二次授权后可继续安装', (
      tester,
    ) async {
      final fake = _FakeAppUpdateService()
        ..installStatus = AppInstallStatus.permissionRequired;
      await _openDialog(tester, fake: fake);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppUpdateDialog.installButtonKey));
      await tester.pumpAndSettle();

      expect(fake.installCalls, 1);
      expect(fake.openSettingsCalls, 0);
      expect(fake.cancelCalls, 0);
      expect(_inDialog(find.text('需要允许安装未知应用')), findsOneWidget);
      expect(_inDialog(find.text('去设置')), findsOneWidget);

      // 第一次手动点「去设置」：应用切到系统授权页（后台）再回来。
      await tester.tap(find.byKey(AppUpdateDialog.openSettingsButtonKey));
      await tester.pumpAndSettle();
      expect(fake.openSettingsCalls, 1);
      expect(_inDialog(find.text('继续安装')), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      // 回到应用后：已下载的更新仍在，没有被取消或重新下载，可继续安装。
      expect(fake.cancelCalls, 0);
      expect(fake.downloadCalls, 1);
      expect(fake.installCalls, 1);
      expect(fake.openSettingsCalls, 1);
      expect(_inDialog(find.text('需要允许安装未知应用')), findsOneWidget);
      expect(_inDialog(find.text('待安装版本')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.continueInstallButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('下载完成，已校验通过')), findsNothing);

      // 第一次回来仍未授权：点「继续安装」后再次得到 permissionRequired，
      // 界面重新显示「去设置」，且不会自动打开设置。
      await tester.tap(find.byKey(AppUpdateDialog.continueInstallButtonKey));
      await tester.pumpAndSettle();
      expect(fake.installCalls, 2);
      expect(fake.openSettingsCalls, 1);
      expect(fake.cancelCalls, 0);
      expect(_inDialog(find.byKey(AppUpdateDialog.errorKey)), findsNothing);
      expect(_inDialog(find.text('需要允许安装未知应用')), findsOneWidget);
      expect(_inDialog(find.text('去设置')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.openSettingsButtonKey)),
        findsOneWidget,
      );
      expect(
        _inDialog(find.byKey(AppUpdateDialog.continueInstallButtonKey)),
        findsNothing,
      );

      // 第二次手动去设置并完成授权：回来点「继续安装」交给系统确认。
      await tester.tap(find.byKey(AppUpdateDialog.openSettingsButtonKey));
      await tester.pumpAndSettle();
      expect(fake.openSettingsCalls, 2);
      expect(_inDialog(find.text('继续安装')), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      fake.installStatus = AppInstallStatus.installerOpened;
      await tester.tap(find.byKey(AppUpdateDialog.continueInstallButtonKey));
      await tester.pumpAndSettle();

      expect(fake.installCalls, 3);
      expect(fake.openSettingsCalls, 2);
      expect(fake.cancelCalls, 0);
      expect(_inDialog(find.text('已交给系统确认')), findsOneWidget);
    });

    testWidgets('授权阶段重新打开对话框会重新检查，不保留待安装状态', (tester) async {
      final fake = _FakeAppUpdateService()
        ..installStatus = AppInstallStatus.permissionRequired;
      await _openDialog(tester, fake: fake);
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppUpdateDialog.installButtonKey));
      await tester.pumpAndSettle();
      expect(_inDialog(find.text('需要允许安装未知应用')), findsOneWidget);
      expect(fake.installCalls, 1);

      // 模拟系统在授权阶段终止进程：旧对话框被销毁，重新进入应用后再打开更新。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      fake.installStatus = AppInstallStatus.installerOpened;

      await _openDialog(tester, fake: fake);

      expect(tester.takeException(), isNull);
      expect(fake.currentVersionCalls, 2);
      expect(fake.checkCalls, 2);
      expect(fake.downloadCalls, 1);
      expect(fake.installCalls, 1);
      expect(fake.cancelCalls, 0);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(_inDialog(find.text('下载更新')), findsOneWidget);
      expect(_inDialog(find.text('需要允许安装未知应用')), findsNothing);
      expect(_inDialog(find.text('待安装版本')), findsNothing);
      expect(_inDialog(find.text('已交给系统确认')), findsNothing);

      // 重新走一遍下载与安装也能正常完成。
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(AppUpdateDialog.installButtonKey));
      await tester.pumpAndSettle();
      expect(fake.installCalls, 2);
      expect(_inDialog(find.text('已交给系统确认')), findsOneWidget);
    });

    testWidgets('取消后旧下载的迟到进度不会重新出现或覆盖新一次下载进度', (tester) async {
      final fake = _FakeAppUpdateService()
        ..cancelCompletesPendingDownload = false;
      final firstGate = Completer<void>();
      fake.downloadGate = firstGate;
      await _openDialog(tester, fake: fake);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(fake.downloadCalls, 1);
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.progressLabelKey)).data,
        '25%',
      );

      await tester.tap(find.byKey(AppUpdateDialog.cancelButtonKey));
      await tester.pumpAndSettle();
      expect(fake.cancelCalls, 1);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.progressLabelKey)),
        findsNothing,
      );

      // 取消后旧下载才上报进度：不应把界面拉回下载中。
      fake.progressCallbacks[0](12 * 1024 * 1024, 20 * 1024 * 1024);
      await tester.pump();
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.progressLabelKey)),
        findsNothing,
      );
      expect(_inDialog(find.text('已取消下载，需要时可重新点击下载。')), findsOneWidget);

      // 重新下载后，旧下载继续乱报进度甚至结束，都不能覆盖新进度或改变状态。
      final secondGate = Completer<void>();
      fake.downloadGate = secondGate;
      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(fake.downloadCalls, 2);
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.progressLabelKey)).data,
        '25%',
      );

      fake.progressCallbacks[0](15 * 1024 * 1024, 20 * 1024 * 1024);
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.progressLabelKey)).data,
        '25%',
      );
      expect(_inDialog(find.text('5.0 MB / 20.0 MB')), findsOneWidget);
      expect(_inDialog(find.text('15.0 MB / 20.0 MB')), findsNothing);

      firstGate.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.widget<Text>(find.byKey(AppUpdateDialog.progressLabelKey)).data,
        '25%',
      );
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsNothing,
      );

      secondGate.complete();
      await tester.pumpAndSettle();
      expect(_inDialog(find.text('下载完成，已校验通过')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Windows 分支经 openDownload 打开官方下载页，可再次打开', (tester) async {
      final fake = _FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      await _openDialog(tester, fake: fake);

      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(_inDialog(find.text('压缩包大小')), findsOneWidget);
      expect(_inDialog(find.text('20.0 MB')), findsOneWidget);
      expect(_inDialog(find.text('安装包大小')), findsNothing);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.downloadButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('下载 Windows 版')), findsOneWidget);
      expect(_inDialog(find.text('下载更新')), findsNothing);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await tester.pumpAndSettle();

      expect(fake.openDownloadCalls, 1);
      expect(fake.downloadCalls, 0);
      expect(fake.installCalls, 0);
      expect(fake.cancelCalls, 0);
      expect(_inDialog(find.text('已请求打开下载页面')), findsOneWidget);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.installButtonKey)),
        findsNothing,
      );
      expect(_inDialog(find.textContaining('安装成功')), findsNothing);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.reopenDownloadButtonKey)),
        findsOneWidget,
      );
      expect(_inDialog(find.text('再次打开下载页')), findsOneWidget);

      await tester.tap(find.byKey(AppUpdateDialog.reopenDownloadButtonKey));
      await tester.pumpAndSettle();

      expect(fake.openDownloadCalls, 2);
      expect(fake.downloadCalls, 0);
      expect(fake.installCalls, 0);
      expect(_inDialog(find.text('已请求打开下载页面')), findsOneWidget);
    });

    testWidgets('Windows 打开下载页失败时显示中文兜底，重试仍走 openDownload', (tester) async {
      final fake = _FakeAppUpdateService(platform: AppUpdatePlatform.windows)
        ..openDownloadError = StateError('shell open failed: C:\\secret');
      await _openDialog(tester, fake: fake);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await tester.pumpAndSettle();

      expect(fake.openDownloadCalls, 1);
      expect(_inDialog(find.text('操作没有完成')), findsOneWidget);
      expect(_inDialog(find.text('无法打开下载页面，请稍后重试。')), findsOneWidget);
      expect(_inDialog(find.textContaining('secret')), findsNothing);
      expect(
        _inDialog(find.byKey(AppUpdateDialog.reopenDownloadButtonKey)),
        findsNothing,
      );

      fake.openDownloadError = null;
      await tester.tap(find.byKey(AppUpdateDialog.retryButtonKey));
      await tester.pumpAndSettle();

      expect(fake.openDownloadCalls, 2);
      expect(fake.downloadCalls, 0);
      expect(fake.installCalls, 0);
      expect(_inDialog(find.text('已请求打开下载页面')), findsOneWidget);
    });

    testWidgets('下载中关闭对话框会停止下载并关闭', (tester) async {
      final fake = _FakeAppUpdateService()..downloadGate = Completer<void>();
      await _openDialog(tester, fake: fake);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(_inDialog(find.text('正在下载并校验更新…')), findsOneWidget);
      expect(fake.downloadCalls, 1);

      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      expect(fake.cancelCalls, 1);
      expect(fake.installCalls, 0);
      expect(find.byKey(AppUpdateDialog.dialogKey), findsNothing);

      // 关闭后即使底层下载稍后才回调进度，也不应报错或重新打开界面。
      fake.progressCallbacks.first(10 * 1024 * 1024, 20 * 1024 * 1024);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(fake.cancelCalls, 1);
      expect(find.byKey(AppUpdateDialog.dialogKey), findsNothing);
    });

    testWidgets('下载中直接销毁对话框也会停止下载且不报错', (tester) async {
      final fake = _FakeAppUpdateService()..downloadGate = Completer<void>();
      await _openDialog(tester, fake: fake);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await _advance(tester);
      expect(fake.downloadCalls, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      expect(fake.cancelCalls, 1);
      expect(fake.installCalls, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('安装请求进行中防连点，关闭后延迟返回也不会报错', (tester) async {
      final fake = _FakeAppUpdateService()..installGate = Completer<void>();
      await _openDialog(tester, fake: fake);

      await tester.tap(find.byKey(AppUpdateDialog.downloadButtonKey));
      await tester.pumpAndSettle();

      final installButton = find.byKey(AppUpdateDialog.installButtonKey);
      await tester.tap(installButton);
      await tester.tap(installButton, warnIfMissed: false);
      await _advance(tester);

      expect(fake.installCalls, 1);
      expect(_inDialog(find.text('正在请求系统安装…')), findsOneWidget);
      expect(_inDialog(find.text('正在请求安装…')), findsOneWidget);

      await tester.tap(_inDialog(find.text('关闭')));
      await tester.pumpAndSettle();
      expect(find.byKey(AppUpdateDialog.dialogKey), findsNothing);

      fake.installGate!.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(fake.installCalls, 1);
      expect(find.byKey(AppUpdateDialog.dialogKey), findsNothing);
    });

    testWidgets('检查进行中关闭后，迟到的检查结果不会报错', (tester) async {
      final fake = _FakeAppUpdateService()..checkGate = Completer<void>();
      await _openDialog(tester, fake: fake, settle: false);

      expect(_inDialog(find.text('正在检查应用更新…')), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(find.byKey(AppUpdateDialog.dialogKey), findsNothing);

      fake.checkGate!.complete();
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(fake.checkCalls, 1);
      expect(fake.downloadCalls, 0);
      expect(fake.installCalls, 0);
    });

    testWidgets('窄屏大字号下对话框可滚动、按钮不小于 44 且不溢出', (tester) async {
      final fake = _FakeAppUpdateService()..checkError = StateError('offline');
      await _openDialog(
        tester,
        fake: fake,
        size: const Size(320, 640),
        textScale: 2.0,
      );

      expect(tester.takeException(), isNull);
      final dialog = find.byKey(AppUpdateDialog.dialogKey);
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

      fake.checkError = null;
      await tester.tap(retry);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      final download = find.byKey(AppUpdateDialog.downloadButtonKey);
      await tester.ensureVisible(download);
      await tester.pump();
      expect(tester.getSize(download).height, greaterThanOrEqualTo(44));
      expect(tester.getSize(download).width, greaterThanOrEqualTo(44));
    });
  });

  group('书架入口与布局', () {
    testWidgets('平板书架品牌行显示带字的「检查应用更新」，点击立即检查并可再次打开', (tester) async {
      final fake = _FakeAppUpdateService();
      await _pumpShelf(tester, fake: fake, size: const Size(800, 900));

      expect(tester.takeException(), isNull);
      expect(find.text(AppUpdateEntryButton.label), findsOneWidget);
      expect(find.byKey(_mobileEntryKey), findsOneWidget);
      expect(find.byKey(_desktopEntryKey), findsNothing);
      expect(find.byKey(_mobileEntryKey), findsOneWidget);
      expect(
        tester.getSize(find.byKey(_mobileEntryKey)).height,
        greaterThanOrEqualTo(44),
      );

      await tester.tap(find.text(AppUpdateEntryButton.label));
      await tester.pumpAndSettle();

      expect(fake.currentVersionCalls, 1);
      expect(fake.checkCalls, 1);
      expect(fake.downloadCalls, 0);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(_inDialog(find.textContaining('AI 助手（dsh）')), findsOneWidget);

      await tester.tap(_inDialog(find.text('暂不更新')));
      await tester.pumpAndSettle();
      expect(find.byKey(AppUpdateDialog.dialogKey), findsNothing);
      expect(fake.checkCalls, 1);

      await tester.tap(find.byKey(_mobileEntryKey));
      await tester.pumpAndSettle();
      expect(fake.checkCalls, 2);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
    });

    testWidgets('极窄屏收成 44×44 图标入口并保留 tooltip，仍能打开对话框', (tester) async {
      final fake = _FakeAppUpdateService();
      await _pumpShelf(tester, fake: fake, size: const Size(320, 640));

      expect(tester.takeException(), isNull);
      expect(find.text(AppUpdateEntryButton.label), findsNothing);
      expect(find.byTooltip(AppUpdateEntryButton.tooltip), findsOneWidget);
      final entry = find.byKey(_mobileEntryKey);
      expect(entry, findsOneWidget);
      final entrySize = tester.getSize(entry);
      expect(entrySize.width, greaterThanOrEqualTo(44));
      expect(entrySize.height, greaterThanOrEqualTo(44));

      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(fake.checkCalls, 1);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
    });

    testWidgets('大字号下品牌行同样收成图标入口，不挤压其他内容', (tester) async {
      final fake = _FakeAppUpdateService();
      await _pumpShelf(
        tester,
        fake: fake,
        size: const Size(390, 844),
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

    testWidgets('桌面书架侧栏底部有同名独立入口，点击弹出对话框', (tester) async {
      final fake = _FakeAppUpdateService(platform: AppUpdatePlatform.windows);
      await _pumpShelf(tester, fake: fake, size: const Size(1280, 800));

      expect(tester.takeException(), isNull);
      final entry = find.byKey(_desktopEntryKey);
      expect(entry, findsOneWidget);
      expect(find.text(AppUpdateEntryButton.label), findsOneWidget);
      expect(find.byKey(_mobileEntryKey), findsNothing);
      expect(tester.getSize(entry).height, greaterThanOrEqualTo(44));

      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(fake.currentVersionCalls, 1);
      expect(fake.checkCalls, 1);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(_inDialog(find.text('下载 Windows 版')), findsOneWidget);
    });

    testWidgets('窄高中屏（1024×420，缩放 2.0）：rail 侧栏不溢出，顶栏图标入口保留 tooltip 并可点开更新', (
      tester,
    ) async {
      final fake = _FakeAppUpdateService();
      await _pumpShelf(
        tester,
        fake: fake,
        size: const Size(1024, 420),
        textScale: 2.0,
      );

      expect(tester.takeException(), isNull);
      // 1024 < 1200 属中屏：侧栏为 80px 图标栏，无桌面侧栏底部入口。
      final sidebar = find.byType(ShelfSidebar);
      expect(sidebar, findsOneWidget);
      expect(tester.getSize(sidebar).width, closeTo(ShelfSidebar.railWidth, 0.5));
      expect(find.byKey(_desktopEntryKey), findsNothing);

      // 大字号下顶栏收为 44×44 图标入口，保留 tooltip 与语义标签。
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

      expect(fake.checkCalls, 1);
      expect(_inDialog(find.text('发现新版本')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
