import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_manager.dart';
import 'package:legado_cross/services/app_update/app_update_models.dart';
import 'package:legado_cross/services/app_update/app_update_store.dart';

final String _sha = List<String>.filled(64, 'a').join();

class _FakeService implements AppUpdateService {
  _FakeService({AppVersion? current})
    : _current = current ?? const AppVersion('1.0.0', 1);

  final AppVersion _current;
  AppRelease? nextRelease;

  @override
  AppUpdatePlatform get platform => AppUpdatePlatform.android;

  @override
  Future<AppVersion> currentVersion() async => _current;

  @override
  Future<AppRelease?> check(AppVersion current) async => nextRelease;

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

AppRelease _release({AppReleaseNotes? notes}) => AppRelease(
  version: const AppVersion('2.0.0', 46),
  tag: 'v2.0.0',
  url: Uri.parse(
    'https://github.com/Mr-cjf/legado-cross/releases/download/v2.0.0/legado-cross-android.apk',
  ),
  sizeBytes: 4096,
  sha256: _sha,
  notes: notes,
);

AppUpdatePersistedState _persistedState({
  required String phase,
  List<String> highlights = const <String>[],
  List<String> updates = const <String>[],
  List<String> fixes = const <String>[],
}) => AppUpdatePersistedState(
  platform: 'android',
  version: '2.0.0',
  build: 46,
  tag: 'v2.0.0',
  assetName: 'legado-cross-android.apk',
  assetSize: 4096,
  assetSha256: _sha,
  phase: phase,
  highlights: highlights,
  updates: updates,
  fixes: fixes,
);

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('app_update_manager_notes_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('AppUpdateManager 恢复更新说明', () {
    test('initialize 从持久化状态恢复 highlights / updates / fixes', () async {
      final store = AppUpdateStore(supportDir: tempDir);
      await store.save(
        _persistedState(
          phase: 'available',
          highlights: const <String>['亮点一', '亮点二'],
          updates: const <String>['更新一'],
          fixes: const <String>['修复一'],
        ),
      );
      final manager = AppUpdateManager(service: _FakeService(), store: store);
      await manager.initialize();
      final release = manager.release;
      expect(release, isNotNull);
      expect(
        release!.notes,
        const AppReleaseNotes(
          highlights: <String>['亮点一', '亮点二'],
          updates: <String>['更新一'],
          fixes: <String>['修复一'],
        ),
      );
      expect(release.highlights, ['亮点一', '亮点二']);
      expect(release.changes, ['更新一', '修复一']);
      expect(manager.phase, AppUpdateManagerPhase.available);

      await manager.flushPersistence();
      final loaded = await store.load();
      expect(loaded.state, isNotNull);
      expect(loaded.state!.highlights, ['亮点一', '亮点二']);
      expect(loaded.state!.updates, ['更新一']);
      expect(loaded.state!.fixes, ['修复一']);
      manager.dispose();
    });

    test('旧持久化状态无说明字段时恢复为 notes 为 null / 空列表', () async {
      final store = AppUpdateStore(supportDir: tempDir);
      final file = File(store.statePath);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'platform': 'android',
          'version': '2.0.0',
          'build': 46,
          'tag': 'v2.0.0',
          'assetName': 'legado-cross-android.apk',
          'assetSize': 4096,
          'assetSha256': _sha,
          'receivedBytes': 0,
          'phase': 'available',
          'operation': null,
          'userDownloadAuthorized': false,
          'retryCount': 0,
          'nextRetryAt': null,
          'lastCheckedAt': 1798804740000,
          'lastPromptedTag': null,
          'errorCode': null,
        }),
      );
      final manager = AppUpdateManager(service: _FakeService(), store: store);
      await manager.initialize();
      final release = manager.release;
      expect(release, isNotNull);
      expect(release!.notes, isNull);
      expect(release.highlights, isEmpty);
      expect(release.changes, isEmpty);
      expect(manager.phase, AppUpdateManagerPhase.available);

      await manager.flushPersistence();
      final loaded = await store.load();
      expect(loaded.state!.highlights, isEmpty);
      expect(loaded.state!.updates, isEmpty);
      expect(loaded.state!.fixes, isEmpty);
      manager.dispose();
    });

    test('更新说明不影响已有阶段恢复语义（readyToInstall 保持可安装）', () async {
      final store = AppUpdateStore(supportDir: tempDir);
      await store.save(
        _persistedState(
          phase: 'readyToInstall',
          highlights: const <String>['亮点'],
        ),
      );
      final manager = AppUpdateManager(service: _FakeService(), store: store);
      await manager.initialize();
      expect(manager.phase, AppUpdateManagerPhase.readyToInstall);
      expect(manager.hasDownloadedRelease, isTrue);
      expect(manager.release!.highlights, ['亮点']);
      expect(manager.release!.changes, isEmpty);
      await manager.flushPersistence();
      manager.dispose();
    });
  });

  group('AppUpdateManager 持久化更新说明', () {
    test('checkNow 发现的新版本说明写入状态文件', () async {
      final store = AppUpdateStore(supportDir: tempDir);
      final service = _FakeService()
        ..nextRelease = _release(
          notes: const AppReleaseNotes(
            highlights: <String>['更新页一眼看清本版变化'],
            updates: <String>['新增更新说明解析'],
            fixes: <String>['修复更新页空白'],
          ),
        );
      final manager = AppUpdateManager(service: service, store: store);
      await manager.initialize();
      await manager.checkNow(manual: true);
      expect(manager.phase, AppUpdateManagerPhase.available);
      expect(manager.release!.notes, isNotNull);
      await manager.flushPersistence();

      final loaded = await store.load();
      expect(loaded.state, isNotNull);
      expect(loaded.state!.tag, 'v2.0.0');
      expect(loaded.state!.phase, 'available');
      expect(loaded.state!.highlights, ['更新页一眼看清本版变化']);
      expect(loaded.state!.updates, ['新增更新说明解析']);
      expect(loaded.state!.fixes, ['修复更新页空白']);
      manager.dispose();
    });

    test('无说明的新版本持久化为空数组，恢复后 notes 为 null', () async {
      final store = AppUpdateStore(supportDir: tempDir);
      final service = _FakeService()..nextRelease = _release();
      final manager = AppUpdateManager(service: service, store: store);
      await manager.initialize();
      await manager.checkNow(manual: true);
      expect(manager.release!.notes, isNull);
      await manager.flushPersistence();
      final loaded = await store.load();
      expect(loaded.state!.highlights, isEmpty);
      expect(loaded.state!.updates, isEmpty);
      expect(loaded.state!.fixes, isEmpty);
      manager.dispose();

      final restored = AppUpdateManager(service: _FakeService(), store: store);
      await restored.initialize();
      expect(restored.release, isNotNull);
      expect(restored.release!.notes, isNull);
      expect(restored.release!.highlights, isEmpty);
      expect(restored.release!.changes, isEmpty);
      await restored.flushPersistence();
      restored.dispose();
    });
  });
}
