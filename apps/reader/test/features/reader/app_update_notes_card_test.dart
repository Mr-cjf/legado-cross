import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/presentation/app_update_dialog.dart';
import 'package:legado_cross/features/reader/presentation/settings_app_update_section.dart';
import 'package:legado_cross/services/app_update/app_update_manager.dart';
import 'package:legado_cross/services/app_update/app_update_service.dart';
import 'package:legado_cross/services/app_update/app_update_store.dart';
import 'package:material_ui/material_ui.dart';

const String _sha = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

const AppReleaseNotes _notes = AppReleaseNotes(
  highlights: <String>[
    '书架打开更快：上千本书的加载时间明显缩短',
    '新增「整本下载」，离线也能接着读',
    '修复了夜间模式下目录偶发闪烁的问题',
  ],
  updates: <String>['整本下载与章节预加载，支持断点续传', '书源草案可在设置里统一预览', '下载缓存按类型查看占用'],
  fixes: <String>['修复夜间模式下目录闪烁', '修复部分书源章节数显示为 0', '修复下载中断后进度不恢复'],
);

AppRelease _release({AppReleaseNotes? notes}) => AppRelease(
  version: const AppVersion('1.6.1', 161),
  tag: 'v1.6.1',
  url: Uri.parse(
    'https://github.com/Mr-cjf/legado-cross/releases/download/v1.6.1/legado-cross-android.apk',
  ),
  sizeBytes: 105 * 1024 * 1024,
  sha256: _sha,
  notes: notes,
);

/// 超长说明：updates 10 条（含 1 条超过 2 行的长条目）、fixes 5 条。
AppReleaseNotes _longNotes() => const AppReleaseNotes(
  highlights: <String>['书架打开更快：上千本书的加载时间明显缩短', '新增「整本下载」，离线也能接着读'],
  updates: <String>[
    '整本下载与章节预加载，支持断点续传；下载中断后重新进入阅读页可从断点继续，不需要重新下载整本',
    '更新条目二',
    '更新条目三',
    '更新条目四',
    '更新条目五',
    '更新条目六',
    '更新条目七',
    '更新条目八',
    '更新条目九',
    '更新条目十',
  ],
  fixes: <String>['修复条目一', '修复条目二', '修复条目三', '修复条目四', '修复条目五'],
);

class _FakeService implements AppUpdateService {
  _FakeService(this.platform);

  @override
  final AppUpdatePlatform platform;

  @override
  Future<AppVersion> currentVersion() async => const AppVersion('1.6.0', 160);

  @override
  Future<AppRelease?> check(AppVersion current) async => null;

  @override
  Future<void> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {}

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

/// 可控阶段与数据的测试管理器：只覆盖 UI 读取的状态与动作，不触发真实任务。
class _FakeManager extends AppUpdateManager {
  _FakeManager({
    required this.fakePlatform,
    required this.phaseValue,
    this.releaseValue,
    this.errorText = '网络连接中断，自动重试已结束。',
  }) : super(
         service: _FakeService(fakePlatform),
         store: AppUpdateStore(supportDir: Directory.systemTemp),
       );

  final AppUpdatePlatform fakePlatform;
  AppUpdateManagerPhase phaseValue;
  AppRelease? releaseValue;
  final String errorText;
  final int receivedCount = 40 * 1024 * 1024;
  final int totalCount = 105 * 1024 * 1024;

  int openReleasePageCalls = 0;

  void setTestPhase(AppUpdateManagerPhase phase, {AppRelease? release}) {
    phaseValue = phase;
    if (release != null) releaseValue = release;
    notifyListeners();
  }

  @override
  AppUpdatePlatform get platform => fakePlatform;

  @override
  AppUpdateManagerPhase get phase => phaseValue;

  @override
  AppRelease? get release => releaseValue;

  @override
  AppVersion? get currentVersion => const AppVersion('1.6.0', 160);

  @override
  int get bytesReceived => receivedCount;

  @override
  int get totalBytes => totalCount;

  @override
  String? get errorMessage => errorText;

  @override
  bool get settingsRequested => false;

  @override
  bool get openingSettings => false;

  @override
  bool get isBusy => switch (phaseValue) {
    AppUpdateManagerPhase.checking ||
    AppUpdateManagerPhase.downloading ||
    AppUpdateManagerPhase.verifying ||
    AppUpdateManagerPhase.installing ||
    AppUpdateManagerPhase.restarting ||
    AppUpdateManagerPhase.openingReleasePage => true,
    _ => false,
  };

  @override
  bool get isDownloading =>
      phaseValue == AppUpdateManagerPhase.downloading ||
      phaseValue == AppUpdateManagerPhase.verifying;

  @override
  bool get isRetryWaiting => phaseValue == AppUpdateManagerPhase.retryWaiting;

  @override
  bool get hasDownloadedRelease => switch (phaseValue) {
    AppUpdateManagerPhase.readyToInstall ||
    AppUpdateManagerPhase.installing ||
    AppUpdateManagerPhase.permissionRequired ||
    AppUpdateManagerPhase.installerOpened ||
    AppUpdateManagerPhase.restarting => true,
    _ => false,
  };

  @override
  Future<void> initialize() async {}

  @override
  Future<void> checkNow({bool manual = false}) async {}

  @override
  Future<void> download() async {}

  @override
  Future<void> cancelDownload() async {}

  @override
  Future<void> retryNow() async {}

  @override
  Future<void> install() async {}

  @override
  Future<void> openInstallSettings() async {}

  @override
  Future<void> openDownload() async {}

  @override
  Future<void> openReleasePage() async {
    openReleasePageCalls += 1;
  }
}

/// 以指定宽度挂载设置分组。390 = 手机单列；900 = 桌面档分组并排。
Future<void> _pumpSection(
  WidgetTester tester,
  _FakeManager manager, {
  double width = 390,
}) async {
  tester.view.physicalSize = Size(width, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: SettingsAppUpdateSection(manager: manager),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

_FakeManager _manager(
  AppUpdateManagerPhase phase, {
  AppRelease? release,
  String? errorText,
}) {
  final manager = _FakeManager(
    fakePlatform: AppUpdatePlatform.android,
    phaseValue: phase,
    releaseValue: release,
    errorText: errorText ?? '网络连接中断，自动重试已结束。',
  );
  addTearDown(manager.dispose);
  return manager;
}

Finder get _toggle => find.byKey(AppUpdateStatusBody.notesToggleKey);
Finder get _expandAll => find.byKey(AppUpdateStatusBody.notesExpandAllKey);
Finder get _link => find.byKey(AppUpdateStatusBody.notesReleaseLinkKey);

void main() {
  group('本次更新卡片：各阶段显示', () {
    testWidgets('available/cancelled/downloading/verifying/readyToInstall/安装与授权/失败显示卡片', (
      tester,
    ) async {
      const shown = <AppUpdateManagerPhase>[
        AppUpdateManagerPhase.available,
        AppUpdateManagerPhase.cancelled,
        AppUpdateManagerPhase.downloading,
        AppUpdateManagerPhase.verifying,
        AppUpdateManagerPhase.readyToInstall,
        AppUpdateManagerPhase.installing,
        AppUpdateManagerPhase.permissionRequired,
        AppUpdateManagerPhase.installerOpened,
        AppUpdateManagerPhase.failed,
      ];
      for (final phase in shown) {
        final manager = _FakeManager(
          fakePlatform: AppUpdatePlatform.android,
          phaseValue: phase,
          releaseValue: _release(notes: _notes),
        );
        addTearDown(manager.dispose);
        await _pumpSection(tester, manager);
        expect(
          find.byKey(AppUpdateStatusBody.notesCardKey),
          findsOneWidget,
          reason: '阶段 $phase 应显示「本次更新」卡片',
        );
        expect(
          find.text('本次更新'),
          findsOneWidget,
          reason: '阶段 $phase 卡片标题',
        );
      }
    });

    testWidgets('idle/checking/upToDate/restarting/retryWaiting/openingReleasePage/releasePageOpened 不显示卡片', (
      tester,
    ) async {
      const hidden = <AppUpdateManagerPhase>[
        AppUpdateManagerPhase.idle,
        AppUpdateManagerPhase.checking,
        AppUpdateManagerPhase.upToDate,
        AppUpdateManagerPhase.restarting,
        AppUpdateManagerPhase.retryWaiting,
        AppUpdateManagerPhase.openingReleasePage,
        AppUpdateManagerPhase.releasePageOpened,
      ];
      for (final phase in hidden) {
        final manager = _FakeManager(
          fakePlatform: AppUpdatePlatform.android,
          phaseValue: phase,
          releaseValue: _release(notes: _notes),
        );
        addTearDown(manager.dispose);
        await _pumpSection(tester, manager);
        expect(
          find.byKey(AppUpdateStatusBody.notesCardKey),
          findsNothing,
          reason: '阶段 $phase 不显示「本次更新」卡片',
        );
        expect(find.text('本次更新'), findsNothing);
      }
    });
  });

  group('本次更新卡片：内容与默认展开级别', () {
    testWidgets('发现新版本默认完整展开：亮点全量 + 分组 + 收起 + 查看版本说明', (tester) async {
      final manager = _manager(
        AppUpdateManagerPhase.available,
        release: _release(notes: _notes),
      );
      await _pumpSection(tester, manager);

      expect(find.text('本次更新'), findsOneWidget);
      expect(find.text('v1.6.1'), findsOneWidget);
      expect(find.text('收起'), findsOneWidget);
      expect(find.text('展开全部更新内容'), findsNothing);
      expect(find.text('亮点'), findsOneWidget);
      for (final highlight in _notes.highlights) {
        expect(find.text(highlight), findsOneWidget);
      }
      expect(find.text('新功能 / 改进（3）'), findsOneWidget);
      expect(find.text('修复（3）'), findsOneWidget);
      for (final item in <String>[..._notes.updates, ..._notes.fixes]) {
        expect(find.text(item), findsOneWidget);
      }
      expect(find.text('查看版本说明'), findsOneWidget);
      expect(find.text('暂无更新说明。'), findsNothing);
    });

    testWidgets('待安装默认完整展开', (tester) async {
      final manager = _manager(
        AppUpdateManagerPhase.readyToInstall,
        release: _release(notes: _notes),
      );
      await _pumpSection(tester, manager);

      expect(find.text('收起'), findsOneWidget);
      expect(find.text('亮点'), findsOneWidget);
      expect(find.text('新功能 / 改进（3）'), findsOneWidget);
      expect(find.text('修复（3）'), findsOneWidget);
      expect(find.text('查看版本说明'), findsOneWidget);
    });

    testWidgets('下载中与校验中默认摘要：只有亮点 + 入口，分组隐藏', (tester) async {
      for (final phase in <AppUpdateManagerPhase>[
        AppUpdateManagerPhase.downloading,
        AppUpdateManagerPhase.verifying,
      ]) {
        final manager = _manager(
          phase,
          release: _release(notes: _notes),
        );
        await _pumpSection(tester, manager);

        expect(find.text('本次更新'), findsOneWidget);
        expect(find.text('亮点'), findsOneWidget);
        for (final highlight in _notes.highlights) {
          expect(find.text(highlight), findsOneWidget);
        }
        expect(find.text('查看版本说明'), findsOneWidget);
        expect(find.text('展开全部更新内容'), findsOneWidget);
        expect(find.text('收起'), findsNothing);
        expect(find.text('新功能 / 改进（3）'), findsNothing);
        expect(find.text('修复（3）'), findsNothing);
        expect(find.text(_notes.updates.first), findsNothing);
        expect(find.text(_notes.fixes.first), findsNothing);
      }
    });

    testWidgets('已取消与失败默认摘要', (tester) async {
      for (final phase in <AppUpdateManagerPhase>[
        AppUpdateManagerPhase.cancelled,
        AppUpdateManagerPhase.failed,
      ]) {
        final manager = _manager(
          phase,
          release: _release(notes: _notes),
        );
        await _pumpSection(tester, manager);

        expect(find.text('本次更新'), findsOneWidget);
        expect(find.text('亮点'), findsOneWidget);
        expect(find.text('查看版本说明'), findsOneWidget);
        expect(find.text('展开全部更新内容'), findsOneWidget);
        expect(find.text('修复（1）'), findsNothing);
        expect(find.text('修复（3）'), findsNothing);
      }
    });

    testWidgets('安装中与需授权默认摘要', (tester) async {
      for (final phase in <AppUpdateManagerPhase>[
        AppUpdateManagerPhase.installing,
        AppUpdateManagerPhase.permissionRequired,
      ]) {
        final manager = _manager(
          phase,
          release: _release(notes: _notes),
        );
        await _pumpSection(tester, manager);

        expect(find.byKey(AppUpdateStatusBody.notesCardKey), findsOneWidget);
        expect(find.text('亮点'), findsOneWidget);
        expect(find.text('查看版本说明'), findsOneWidget);
        expect(find.text('展开全部更新内容'), findsOneWidget);
        expect(find.text('新功能 / 改进（3）'), findsNothing);
      }
    });
  });

  group('本次更新卡片：展开 / 收起与用户选择', () {
    testWidgets('摘要态点「展开全部更新内容」显示分组，再点「收起」回到摘要；焦点留在同一按钮', (
      tester,
    ) async {
      final manager = _manager(
        AppUpdateManagerPhase.downloading,
        release: _release(notes: _notes),
      );
      await _pumpSection(tester, manager);

      expect(find.text('修复（3）'), findsNothing);
      await tester.tap(_toggle);
      await tester.pump();

      expect(find.text('收起'), findsOneWidget);
      expect(find.text('新功能 / 改进（3）'), findsOneWidget);
      expect(find.text('修复（3）'), findsOneWidget);
      expect(find.text(_notes.highlights.first), findsOneWidget);
      final expandedToggle = tester.widget<TextButton>(_toggle);
      expect(expandedToggle.focusNode?.hasFocus, isTrue);

      await tester.tap(_toggle);
      await tester.pump();

      expect(find.text('展开全部更新内容'), findsOneWidget);
      expect(find.text('修复（3）'), findsNothing);
      expect(find.text('亮点'), findsOneWidget);
      expect(find.text('查看版本说明'), findsOneWidget);
      final collapsedToggle = tester.widget<TextButton>(_toggle);
      expect(collapsedToggle.focusNode?.hasFocus, isTrue);
    });

    testWidgets('用户手动收起后跨阶段保持，不按新阶段默认值重置', (tester) async {
      final manager = _manager(
        AppUpdateManagerPhase.available,
        release: _release(notes: _notes),
      );
      await _pumpSection(tester, manager);
      expect(find.text('收起'), findsOneWidget);

      // 用户在发现新版本阶段手动收起。
      await tester.tap(_toggle);
      await tester.pump();
      expect(find.text('展开全部更新内容'), findsOneWidget);

      // 进入待安装（默认完整展开）仍沿用用户的收起选择。
      manager.setTestPhase(AppUpdateManagerPhase.readyToInstall);
      await tester.pump();
      expect(find.text('展开全部更新内容'), findsOneWidget);
      expect(find.text('修复（3）'), findsNothing);

      // 进入安装中 / 需授权仍保持收起。
      manager.setTestPhase(AppUpdateManagerPhase.installing);
      await tester.pump();
      expect(find.text('展开全部更新内容'), findsOneWidget);
      expect(find.text('修复（3）'), findsNothing);

      manager.setTestPhase(AppUpdateManagerPhase.permissionRequired);
      await tester.pump();
      expect(find.text('展开全部更新内容'), findsOneWidget);
      expect(find.text('修复（3）'), findsNothing);
    });

    testWidgets('用户手动展开后进入安装中与需授权保持展开', (tester) async {
      final manager = _manager(
        AppUpdateManagerPhase.downloading,
        release: _release(notes: _notes),
      );
      await _pumpSection(tester, manager);
      expect(find.text('展开全部更新内容'), findsOneWidget);

      await tester.tap(_toggle);
      await tester.pump();
      expect(find.text('收起'), findsOneWidget);

      manager.setTestPhase(AppUpdateManagerPhase.installing);
      await tester.pump();
      expect(find.text('收起'), findsOneWidget);
      expect(find.text('修复（3）'), findsOneWidget);

      manager.setTestPhase(AppUpdateManagerPhase.permissionRequired);
      await tester.pump();
      expect(find.text('收起'), findsOneWidget);
      expect(find.text('修复（3）'), findsOneWidget);
    });

    testWidgets('分组默认每组 3 条，「展开全部 N 条」后每组最多 8 条，其余提示见完整说明；阶段切换后重置', (
      tester,
    ) async {
      final notes = _longNotes();
      final manager = _manager(
        AppUpdateManagerPhase.available,
        release: _release(notes: notes),
      );
      await _pumpSection(tester, manager);

      // 默认每组 3 条：第 4 条及以上不显示；长条目折叠为 2 行。
      expect(find.text('新功能 / 改进（10）'), findsOneWidget);
      expect(find.text('修复（5）'), findsOneWidget);
      expect(find.text(notes.updates[0]), findsOneWidget);
      expect(find.text(notes.updates[2]), findsOneWidget);
      expect(find.text(notes.updates[3]), findsNothing);
      expect(find.text(notes.fixes[2]), findsOneWidget);
      expect(find.text(notes.fixes[3]), findsNothing);
      expect(tester.widget<Text>(find.text(notes.updates[0])).maxLines, 2);

      // 展开全部 15 条：每组最多 8 条，updates 剩 2 条提示。
      expect(find.text('展开全部 15 条'), findsOneWidget);
      await tester.tap(_expandAll);
      await tester.pump();

      expect(find.text('展开全部 15 条'), findsNothing);
      expect(find.text(notes.updates[7]), findsOneWidget);
      expect(find.text(notes.updates[8]), findsNothing);
      expect(find.text(notes.updates[9]), findsNothing);
      expect(find.text('其余 2 条见完整说明'), findsOneWidget);
      expect(find.text(notes.fixes[4]), findsOneWidget);
      expect(find.text('其余 1 条见完整说明'), findsNothing);
      expect(tester.widget<Text>(find.text(notes.updates[0])).maxLines, isNull);
      expect(find.text('收起'), findsOneWidget);
      expect(tester.widget<TextButton>(_toggle).focusNode?.hasFocus, isTrue);

      // 阶段切换后「展开全部」重置为每组 3 条。
      manager.setTestPhase(AppUpdateManagerPhase.readyToInstall);
      await tester.pump();
      expect(find.text(notes.updates[3]), findsNothing);
      expect(find.text('展开全部 15 条'), findsOneWidget);
      expect(find.text('其余 7 条见完整说明'), findsOneWidget);
      expect(find.text('其余 2 条见完整说明'), findsOneWidget);
    });
  });

  group('本次更新卡片：空态与旧格式兼容', () {
    testWidgets('release.notes 为 null 或空时显示「暂无更新说明。」+ 入口，无折叠按钮', (
      tester,
    ) async {
      for (final release in <AppRelease>[
        _release(),
        _release(notes: const AppReleaseNotes()),
      ]) {
        final manager = _manager(
          AppUpdateManagerPhase.available,
          release: release,
        );
        await _pumpSection(tester, manager);

        expect(find.byKey(AppUpdateStatusBody.notesCardKey), findsOneWidget);
        expect(find.text('本次更新'), findsOneWidget);
        expect(find.text('v1.6.1'), findsOneWidget);
        expect(find.byKey(AppUpdateStatusBody.notesEmptyKey), findsOneWidget);
        expect(find.text('暂无更新说明。'), findsOneWidget);
        expect(find.text('查看版本说明'), findsOneWidget);
        expect(_toggle, findsNothing);
        expect(_expandAll, findsNothing);
        expect(find.text('亮点'), findsNothing);
        expect(find.text('新功能 / 改进（3）'), findsNothing);

        await tester.tap(_link);
        await tester.pump();
        expect(manager.openReleasePageCalls, 1);
      }
    });

    testWidgets('release 为 null 时同样为空态且不显示版本号', (tester) async {
      final manager = _manager(AppUpdateManagerPhase.available, release: null);
      await _pumpSection(tester, manager);

      expect(find.byKey(AppUpdateStatusBody.notesCardKey), findsOneWidget);
      expect(find.text('暂无更新说明。'), findsOneWidget);
      expect(find.text('v1.6.1'), findsNothing);
      expect(_toggle, findsNothing);
    });

    testWidgets('旧格式发布说明（仅 updates）不显示亮点，条目归入「新功能 / 改进」', (tester) async {
      final notes = AppReleaseNotes.tryParseBody(
        '## 本版更新\n\n- 旧格式条目一\n- 旧格式条目二',
      );
      expect(notes, isNotNull);
      expect(notes!.highlights, isEmpty);
      expect(notes.updates, hasLength(2));

      final manager = _manager(
        AppUpdateManagerPhase.available,
        release: _release(notes: notes),
      );
      await _pumpSection(tester, manager);

      expect(find.text('亮点'), findsNothing);
      expect(find.text('新功能 / 改进（2）'), findsOneWidget);
      expect(find.text('旧格式条目一'), findsOneWidget);
      expect(find.text('旧格式条目二'), findsOneWidget);
      expect(find.textContaining('修复（'), findsNothing);
      expect(find.text('查看版本说明'), findsOneWidget);
    });
  });

  group('本次更新卡片：查看版本说明与对话框复用', () {
    testWidgets('点「查看版本说明」调用 manager.openReleasePage()（完整展开与摘要态均可用）', (
      tester,
    ) async {
      final manager = _manager(
        AppUpdateManagerPhase.available,
        release: _release(notes: _notes),
      );
      await _pumpSection(tester, manager);

      await tester.tap(_link);
      await tester.pump();
      expect(manager.openReleasePageCalls, 1);

      manager.setTestPhase(AppUpdateManagerPhase.downloading);
      await tester.pump();
      await tester.tap(_link);
      await tester.pump();
      expect(manager.openReleasePageCalls, 2);
    });

    testWidgets('更新对话框复用同一「本次更新」卡片、展开与链接', (tester) async {
      final manager = _manager(
        AppUpdateManagerPhase.downloading,
        release: _release(notes: _notes),
      );
      tester.view.physicalSize = const Size(500, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Align(
                alignment: Alignment.topLeft,
                child: TextButton(
                  onPressed: () => showAppUpdateDialog(context, manager: manager),
                  child: const Text('打开更新对话框'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开更新对话框'));
      // downloading 阶段有旋转进度指示器，不能 pumpAndSettle；按帧推进对话框动画。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(AppUpdateDialog.dialogKey), findsOneWidget);
      expect(find.byKey(AppUpdateDialog.notesCardKey), findsOneWidget);
      expect(find.text('本次更新'), findsOneWidget);
      expect(find.text('亮点'), findsOneWidget);
      expect(find.text(_notes.highlights.first), findsOneWidget);
      expect(find.text('展开全部更新内容'), findsOneWidget);
      expect(find.text('修复（3）'), findsNothing);

      await tester.tap(find.byKey(AppUpdateDialog.notesToggleKey));
      await tester.pump();
      expect(find.text('收起'), findsOneWidget);
      expect(find.text('修复（3）'), findsOneWidget);

      final link = find.byKey(AppUpdateDialog.notesReleaseLinkKey);
      await tester.ensureVisible(link);
      await tester.pump();
      await tester.tap(link);
      await tester.pump();
      expect(manager.openReleasePageCalls, 1);
    });
  });

  group('本次更新卡片：无障碍与多端', () {
    testWidgets('折叠、展开全部与查看版本说明热区 ≥44，链接具备可访问名称', (tester) async {
      final handle = tester.ensureSemantics();
      final manager = _manager(
        AppUpdateManagerPhase.available,
        release: _release(notes: _longNotes()),
      );
      await _pumpSection(tester, manager);

      expect(tester.getSize(_toggle).height, greaterThanOrEqualTo(44));
      expect(tester.getSize(_expandAll).height, greaterThanOrEqualTo(44));
      expect(tester.getSize(_link).height, greaterThanOrEqualTo(44));
      expect(find.bySemanticsLabel('查看版本说明（打开官方发布页）'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('收起')), findsWidgets);
      handle.dispose();
    });

    testWidgets('宽屏（内容宽 ≥700）分组并排，窄屏单列', (tester) async {
      // 宽屏：900 - 外边距 32 - 分组内边距 28 - 卡片内边距 28 = 812 ≥ 700。
      final wideManager = _manager(
        AppUpdateManagerPhase.available,
        release: _release(notes: _notes),
      );
      await _pumpSection(tester, wideManager, width: 900);
      final wideUpdates = tester.getTopLeft(find.text('新功能 / 改进（3）')).dy;
      final wideFixes = tester.getTopLeft(find.text('修复（3）')).dy;
      expect(wideUpdates, wideFixes);

      // 窄屏：单列堆叠，修复组在更新组下方。
      final narrowManager = _manager(
        AppUpdateManagerPhase.available,
        release: _release(notes: _notes),
      );
      await _pumpSection(tester, narrowManager, width: 390);
      final narrowUpdates = tester.getTopLeft(find.text('新功能 / 改进（3）')).dy;
      final narrowFixes = tester.getTopLeft(find.text('修复（3）')).dy;
      expect(narrowFixes, greaterThan(narrowUpdates));
    });
  });
}
