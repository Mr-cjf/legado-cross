import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_store.dart';

final String _sha = List<String>.filled(64, 'a').join();

Map<String, Object?> _legacyJson() => <String, Object?>{
  'schemaVersion': 1,
  'platform': 'android',
  'version': '1.1.0',
  'build': 46,
  'tag': 'v1.1.0',
  'assetName': 'legado-cross-android.apk',
  'assetSize': 4096,
  'assetSha256': _sha,
  'receivedBytes': 1024,
  'phase': 'downloading',
  'operation': 'download',
  'userDownloadAuthorized': true,
  'retryCount': 1,
  'nextRetryAt': 1798804802000,
  'lastCheckedAt': 1798804740000,
  'lastPromptedTag': 'v1.1.0',
  'errorCode': 'network',
};

void main() {
  group('AppUpdatePersistedState 更新说明字段', () {
    test('旧状态（无新字段）默认空列表', () {
      final state = AppUpdatePersistedState.fromJson(_legacyJson());
      expect(state.highlights, isEmpty);
      expect(state.updates, isEmpty);
      expect(state.fixes, isEmpty);
      expect(state.platform, 'android');
      expect(state.retryCount, 1);
      final json = state.toJson();
      expect(json['highlights'], isEmpty);
      expect(json['updates'], isEmpty);
      expect(json['fixes'], isEmpty);
    });

    test('字段为 null 时默认空列表', () {
      final state = AppUpdatePersistedState.fromJson(<String, Object?>{
        ..._legacyJson(),
        'highlights': null,
        'updates': null,
        'fixes': null,
      });
      expect(state.highlights, isEmpty);
      expect(state.updates, isEmpty);
      expect(state.fixes, isEmpty);
    });

    test('toJson / fromJson 往返保留三组说明', () {
      final state = AppUpdatePersistedState(
        platform: 'android',
        version: '1.1.0',
        build: 46,
        tag: 'v1.1.0',
        assetName: 'legado-cross-android.apk',
        assetSize: 4096,
        assetSha256: _sha,
        phase: 'available',
        highlights: const <String>['亮点一', '亮点二'],
        updates: const <String>['更新一'],
        fixes: const <String>['修复一', '修复二'],
      );
      final encoded = jsonEncode(state.toJson());
      final decoded = jsonDecode(encoded) as Map<String, Object?>;
      final restored = AppUpdatePersistedState.fromJson(decoded);
      expect(restored.highlights, ['亮点一', '亮点二']);
      expect(restored.updates, ['更新一']);
      expect(restored.fixes, ['修复一', '修复二']);
      expect(restored, equals(state));
      expect(restored.hashCode, state.hashCode);
      expect(jsonEncode(restored.toJson()), encoded);
    });

    test('字段类型非法时抛出 FormatException', () {
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          ..._legacyJson(),
          'highlights': 'not-a-list',
        }),
        throwsFormatException,
      );
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          ..._legacyJson(),
          'updates': <Object?>[1],
        }),
        throwsFormatException,
      );
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          ..._legacyJson(),
          'fixes': <Object?>[null],
        }),
        throwsFormatException,
      );
    });

    test('copyWith 覆盖说明字段，省略时保持原值', () {
      const state = AppUpdatePersistedState(
        highlights: <String>['亮点一'],
        updates: <String>['更新一'],
        fixes: <String>['修复一'],
      );
      final replaced = state.copyWith(
        highlights: <String>['亮点二'],
        updates: <String>['更新二'],
        fixes: <String>['修复二'],
      );
      expect(replaced.highlights, ['亮点二']);
      expect(replaced.updates, ['更新二']);
      expect(replaced.fixes, ['修复二']);
      final kept = state.copyWith(platform: 'windows');
      expect(kept.platform, 'windows');
      expect(kept.highlights, ['亮点一']);
      expect(kept.updates, ['更新一']);
      expect(kept.fixes, ['修复一']);
    });

    test('相等性与 hashCode 按列表内容比较', () {
      final a = AppUpdatePersistedState(
        highlights: <String>['亮点一'],
        updates: <String>['更新一'],
        fixes: <String>['修复一'],
      );
      final b = AppUpdatePersistedState(
        highlights: List<String>.of(<String>['亮点一']),
        updates: List<String>.of(<String>['更新一']),
        fixes: List<String>.of(<String>['修复一']),
      );
      expect(a, equals(b));
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(equals(a.copyWith(highlights: <String>['亮点二']))));
      expect(a, isNot(equals(a.copyWith(updates: <String>['更新二']))));
      expect(a, isNot(equals(a.copyWith(fixes: <String>['修复二']))));
      expect(a, isNot(equals(const AppUpdatePersistedState())));
    });
  });

  group('AppUpdateStore 持久化与恢复更新说明', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('app_update_store_notes_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('save 后 load 恢复三组说明', () async {
      final store = AppUpdateStore(supportDir: tempDir);
      final state = AppUpdatePersistedState(
        platform: 'android',
        version: '1.1.0',
        build: 46,
        tag: 'v1.1.0',
        assetName: 'legado-cross-android.apk',
        assetSize: 4096,
        assetSha256: _sha,
        phase: 'available',
        highlights: const <String>['亮点一', '亮点二'],
        updates: const <String>['更新一'],
        fixes: const <String>['修复一'],
      );
      await store.save(state);
      final raw = File(store.statePath).readAsStringSync();
      expect(raw, contains('"highlights":["亮点一","亮点二"]'));
      expect(raw, contains('"updates":["更新一"]'));
      expect(raw, contains('"fixes":["修复一"]'));

      final loaded = await store.load();
      expect(loaded.corrupt, isFalse);
      expect(loaded.state, isNotNull);
      expect(loaded.state!, equals(state));
      expect(loaded.state!.highlights, ['亮点一', '亮点二']);
      expect(loaded.state!.updates, ['更新一']);
      expect(loaded.state!.fixes, ['修复一']);
    });

    test('旧状态文件（无新字段）可正常加载且说明为空', () async {
      final store = AppUpdateStore(supportDir: tempDir);
      final file = File(store.statePath);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode(_legacyJson()));
      final loaded = await store.load();
      expect(loaded.corrupt, isFalse);
      expect(loaded.state, isNotNull);
      expect(loaded.state!.tag, 'v1.1.0');
      expect(loaded.state!.highlights, isEmpty);
      expect(loaded.state!.updates, isEmpty);
      expect(loaded.state!.fixes, isEmpty);
    });

    test('说明字段类型损坏的状态文件视为损坏', () async {
      final store = AppUpdateStore(supportDir: tempDir);
      final file = File(store.statePath);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode(<String, Object?>{
          ..._legacyJson(),
          'highlights': 'not-a-list',
        }),
      );
      final loaded = await store.load();
      expect(loaded.corrupt, isTrue);
      expect(loaded.state, isNull);
    });
  });
}
