import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/services/app_update/app_update_retry.dart';
import 'package:legado_cross/services/app_update/app_update_store.dart';

void main() {
  late Directory tempDir;
  late AppUpdateStore store;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('app_update_store_test_');
    store = AppUpdateStore(supportDir: tempDir);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  final String sha = List<String>.filled(64, 'a').join();
  final DateTime nextRetryAt = DateTime.utc(2027, 1, 1, 12, 0, 2);
  final DateTime checkedAt = DateTime.utc(2027, 1, 1, 11, 59, 0);

  AppUpdatePersistedState fullState({int retryCount = 1}) =>
      AppUpdatePersistedState(
        platform: 'android',
        version: '1.2.3',
        build: 45,
        tag: 'v1.2.3+45',
        assetName: 'legado-cross-android.apk',
        assetSize: 4096,
        assetSha256: sha,
        receivedBytes: 1234,
        phase: 'downloading',
        operation: 'download',
        userDownloadAuthorized: true,
        retryCount: retryCount,
        nextRetryAt: nextRetryAt,
        lastCheckedAt: checkedAt,
        lastPromptedTag: 'v1.2.3+45',
        errorCode: 'network',
      );

  Future<File> writeRaw(String path, Object content) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString(content is String ? content : jsonEncode(content));
    return file;
  }

  Future<File> writeMain(Object content) => writeRaw(store.statePath, content);

  Future<File> writeBackup(Object content) =>
      writeRaw(store.backupPath, content);

  group('路径与基本读写', () {
    test('状态文件路径为 <supportDir>/app_updates/state.json', () {
      final sep = Platform.pathSeparator;
      expect(
        store.statePath,
        '${tempDir.path}$sep${AppUpdateStore.directoryName}$sep'
        '${AppUpdateStore.fileName}',
      );
      expect(store.backupPath, '${store.statePath}.bak');
    });

    test('从未写入时 load 返回空结果', () async {
      final result = await store.load();
      expect(result.state, isNull);
      expect(result.hasState, isFalse);
      expect(result.corrupt, isFalse);
      expect(result.recoveredFromBackup, isFalse);
      expect(result.isUnsupportedSchema, isFalse);
      expect(await File(store.statePath).exists(), isFalse);
    });

    test('完整字段 round-trip：写入 schemaVersion=1 且读回相等', () async {
      final state = fullState();
      await store.save(state);

      final file = File(store.statePath);
      expect(await file.exists(), isTrue);
      final raw = jsonDecode(await file.readAsString()) as Map<String, Object?>;
      expect(raw['schemaVersion'], AppUpdateStore.schemaVersion);
      expect(raw['platform'], 'android');
      expect(raw['version'], '1.2.3');
      expect(raw['build'], 45);
      expect(raw['tag'], 'v1.2.3+45');
      expect(raw['assetName'], 'legado-cross-android.apk');
      expect(raw['assetSize'], 4096);
      expect(raw['assetSha256'], sha);
      expect(raw['receivedBytes'], 1234);
      expect(raw['phase'], 'downloading');
      expect(raw['operation'], 'download');
      expect(raw['userDownloadAuthorized'], isTrue);
      expect(raw['retryCount'], 1);
      expect(raw['nextRetryAt'], nextRetryAt.millisecondsSinceEpoch);
      expect(raw['lastCheckedAt'], checkedAt.millisecondsSinceEpoch);
      expect(raw['lastPromptedTag'], 'v1.2.3+45');
      expect(raw['errorCode'], 'network');
      // ETag 与分片路径由下载器元数据维护，不写入状态文件（避免恒 null 字段）。
      expect(raw.containsKey('etag'), isFalse);
      expect(raw.containsKey('downloadPath'), isFalse);
      expect(raw.containsKey('partPath'), isFalse);

      final result = await store.load();
      expect(result.corrupt, isFalse);
      expect(result.recoveredFromBackup, isFalse);
      expect(result.isUnsupportedSchema, isFalse);
      expect(result.state, state);
    });

    test('旧文件中的 etag/downloadPath/partPath 被忽略且不再写回', () async {
      await writeMain(<String, Object?>{
        'schemaVersion': 1,
        'platform': 'android',
        'version': '1.2.3',
        'build': 45,
        'tag': 'v1.2.3+45',
        'assetName': 'legado-cross-android.apk',
        'assetSize': 4096,
        'assetSha256': sha,
        'etag': '"etag-1"',
        'receivedBytes': 1024,
        'phase': 'downloading',
        'operation': 'download',
        'userDownloadAuthorized': true,
        'downloadPath': '/cache/app_updates/legado-cross-android.apk',
        'partPath': '/cache/app_updates/legado-cross-android.apk.part',
      });
      final result = await store.load();
      expect(result.corrupt, isFalse);
      expect(result.state, isNotNull);
      expect(result.state!.version, '1.2.3');
      expect(result.state!.receivedBytes, 1024);
      expect(result.state!.phase, 'downloading');

      await store.save(result.state!);
      final raw =
          jsonDecode(await File(store.statePath).readAsString())
              as Map<String, Object?>;
      expect(raw.containsKey('etag'), isFalse);
      expect(raw.containsKey('downloadPath'), isFalse);
      expect(raw.containsKey('partPath'), isFalse);
      expect(raw['version'], '1.2.3');
    });

    test('默认值状态 round-trip', () async {
      const state = AppUpdatePersistedState();
      await store.save(state);
      final result = await store.load();
      expect(result.state, state);
      expect(result.state!.receivedBytes, 0);
      expect(result.state!.userDownloadAuthorized, isFalse);
      expect(result.state!.retryCount, 0);
      expect(result.state!.nextRetryAt, isNull);
    });

    test('耗尽状态（retryCount=3、nextRetryAt=null）round-trip', () async {
      final state = fullState(retryCount: 3).copyWith(nextRetryAt: null);
      await store.save(state);
      final result = await store.load();
      expect(result.state, state);
      expect(result.state!.retryState.isExhausted, isTrue);
    });

    test('未知字段容忍，缺失字段使用安全默认', () async {
      await writeMain(<String, Object?>{
        'schemaVersion': 1,
        'version': '2.0.0',
        'unknownField': <String, Object?>{'nested': true},
        'extraNumber': 7,
      });
      final result = await store.load();
      expect(result.corrupt, isFalse);
      expect(result.state, isNotNull);
      expect(result.state!.version, '2.0.0');
      expect(result.state!.platform, isNull);
      expect(result.state!.receivedBytes, 0);
      expect(result.state!.userDownloadAuthorized, isFalse);
      expect(result.state!.retryCount, 0);
      expect(result.state!.nextRetryAt, isNull);
      expect(result.state!.lastCheckedAt, isNull);
    });

    test('fromJson 忽略未知字段并容忍缺失字段', () {
      final state = AppUpdatePersistedState.fromJson(<String, Object?>{
        'schemaVersion': 1,
        'version': '1.0.0',
        'future': 'ignored',
      });
      expect(state.version, '1.0.0');
      expect(state.receivedBytes, 0);
      expect(state.retryCount, 0);
      expect(state.nextRetryAt, isNull);
    });

    test('时间字段按 Unix 毫秒序列化，反序列化为 UTC', () async {
      final local = DateTime(2027, 1, 1, 12, 0, 2);
      final state = fullState().copyWith(nextRetryAt: local);
      await store.save(state);
      final result = await store.load();
      expect(result.state, state);
      expect(result.state!.nextRetryAt!.isUtc, isTrue);
      expect(
        result.state!.nextRetryAt!.millisecondsSinceEpoch,
        local.millisecondsSinceEpoch,
      );
    });

    test('字段类型错误抛 FormatException', () {
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'version': 123,
        }),
        throwsFormatException,
      );
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'build': '45',
        }),
        throwsFormatException,
      );
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'receivedBytes': 'x',
        }),
        throwsFormatException,
      );
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'receivedBytes': -1,
        }),
        throwsFormatException,
      );
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'build': -2,
        }),
        throwsFormatException,
      );
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'assetSize': 0,
        }),
        throwsFormatException,
      );
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'userDownloadAuthorized': 'yes',
        }),
        throwsFormatException,
      );
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'retryCount': 4,
        }),
        throwsFormatException,
      );
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'nextRetryAt': '2027-01-01T12:00:02Z',
        }),
        throwsFormatException,
      );
      expect(
        () => AppUpdatePersistedState.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'lastCheckedAt': 1.5,
        }),
        throwsFormatException,
      );
    });

    test('主文件字段类型非法且无备份时 load 返回 corrupt', () async {
      await writeMain(<String, Object?>{
        'schemaVersion': 1,
        'receivedBytes': 'oops',
      });
      final result = await store.load();
      expect(result.state, isNull);
      expect(result.corrupt, isTrue);
      expect(result.recoveredFromBackup, isFalse);
    });
  });

  group('主/备恢复', () {
    late AppUpdatePersistedState stateA;
    late AppUpdatePersistedState stateB;

    setUp(() {
      stateA = fullState().copyWith(
        version: '1.0.0',
        build: 10,
        tag: 'v1.0.0+10',
      );
      stateB = fullState().copyWith(
        version: '1.2.3',
        build: 45,
        tag: 'v1.2.3+45',
      );
    });

    test('第二次保存把有效旧主文件轮转为 .bak', () async {
      await store.save(stateA);
      await store.save(stateB);
      expect(await File(store.backupPath).exists(), isTrue);
      final backup = jsonDecode(
        await File(store.backupPath).readAsString(),
      ) as Map<String, Object?>;
      expect(backup['schemaVersion'], 1);
      expect(backup['version'], '1.0.0');
      final main = jsonDecode(
        await File(store.statePath).readAsString(),
      ) as Map<String, Object?>;
      expect(main['version'], '1.2.3');
    });

    test('主文件损坏时从 .bak 恢复并标记 recoveredFromBackup', () async {
      await store.save(stateA);
      await store.save(stateB);
      await writeMain('{not valid json');
      final result = await store.load();
      expect(result.corrupt, isFalse);
      expect(result.recoveredFromBackup, isTrue);
      expect(result.state, stateA);
    });

    test('主文件缺失时从 .bak 恢复并标记 recoveredFromBackup', () async {
      await store.save(stateA);
      await store.save(stateB);
      await File(store.statePath).delete();
      final result = await store.load();
      expect(result.corrupt, isFalse);
      expect(result.recoveredFromBackup, isTrue);
      expect(result.state, stateA);
    });

    test('主文件 v1 字段非法时回退 .bak', () async {
      await store.save(stateA);
      await store.save(stateB);
      await writeMain(<String, Object?>{
        'schemaVersion': 1,
        'receivedBytes': 'oops',
      });
      final result = await store.load();
      expect(result.corrupt, isFalse);
      expect(result.recoveredFromBackup, isTrue);
      expect(result.state, stateA);
    });

    test('主备均损坏时 load 返回 corrupt 且不抛异常', () async {
      await store.save(stateA);
      await store.save(stateB);
      await writeMain('{broken');
      await writeBackup('also broken');
      final result = await store.load();
      expect(result.state, isNull);
      expect(result.corrupt, isTrue);
      expect(result.recoveredFromBackup, isFalse);
    });

    test('主文件损坏且无备份时 load 返回 corrupt', () async {
      await writeMain('{broken');
      final result = await store.load();
      expect(result.state, isNull);
      expect(result.corrupt, isTrue);
    });

    test('损坏文件不阻止 save，写入后可正常读回', () async {
      await writeMain('{broken');
      final state = fullState();
      await store.save(state);
      final result = await store.load();
      expect(result.corrupt, isFalse);
      expect(result.state, state);
    });

    test('主文件损坏时 save 保留原有效备份', () async {
      await store.save(stateA);
      await store.save(stateB);
      await writeMain('{broken');
      final stateC = fullState().copyWith(version: '3.0.0', build: 99);
      await store.save(stateC);
      final backup = jsonDecode(
        await File(store.backupPath).readAsString(),
      ) as Map<String, Object?>;
      expect(backup['version'], '1.0.0');
      final result = await store.load();
      expect(result.state, stateC);
      expect(result.recoveredFromBackup, isFalse);
    });
  });

  group('schema 不兼容与损坏', () {
    test('未知 schemaVersion 返回标记，不覆盖文件', () async {
      final content = <String, Object?>{
        'schemaVersion': 2,
        'version': '9.9.9',
        'platform': 'android',
      };
      final file = await writeMain(content);
      final before = await file.readAsString();

      final result = await store.load();
      expect(result.state, isNull);
      expect(result.hasState, isFalse);
      expect(result.corrupt, isFalse);
      expect(result.isUnsupportedSchema, isTrue);
      expect(result.unsupportedSchemaVersion, 2);
      expect(result.recoveredFromBackup, isFalse);
      expect(await file.readAsString(), before);
    });

    test('未知 schemaVersion 时不回退到旧备份', () async {
      await store.save(fullState().copyWith(version: '1.0.0'));
      await store.save(fullState().copyWith(version: '1.2.3'));
      await writeMain(<String, Object?>{
        'schemaVersion': 2,
        'version': '9.9.9',
      });
      final result = await store.load();
      expect(result.state, isNull);
      expect(result.isUnsupportedSchema, isTrue);
      expect(result.unsupportedSchemaVersion, 2);
      expect(result.recoveredFromBackup, isFalse);
      final backup = jsonDecode(
        await File(store.backupPath).readAsString(),
      ) as Map<String, Object?>;
      expect(backup['version'], '1.0.0');
    });

    test(
      '未知 schemaVersion 时 save 抛 UnsupportedSchemaVersionException 且不写文件',
      () async {
        final file = await writeMain(<String, Object?>{
          'schemaVersion': 2,
          'version': '9.9.9',
        });
        final before = await file.readAsString();

        await expectLater(
          store.save(fullState()),
          throwsA(
            isA<UnsupportedSchemaVersionException>()
                .having((error) => error.found, 'found', 2)
                .having((error) => error.supported, 'supported', 1),
          ),
        );
        expect(await file.readAsString(), before);
        expect(await File(store.backupPath).exists(), isFalse);
      },
    );

    test('未知 schemaVersion 时 clear 抛异常且不删除文件', () async {
      final file = await writeMain(<String, Object?>{
        'schemaVersion': 3,
        'version': '9.9.9',
      });
      await expectLater(
        store.clear(),
        throwsA(
          isA<UnsupportedSchemaVersionException>().having(
            (error) => error.found,
            'found',
            3,
          ),
        ),
      );
      expect(await file.exists(), isTrue);
    });

    test('schemaVersion 缺失或类型错误视为损坏', () async {
      await writeMain(<String, Object?>{'version': '1.0.0'});
      var result = await store.load();
      expect(result.state, isNull);
      expect(result.corrupt, isTrue);
      expect(result.isUnsupportedSchema, isFalse);

      await writeMain(<String, Object?>{
        'schemaVersion': '1',
        'version': '1.0.0',
      });
      result = await store.load();
      expect(result.state, isNull);
      expect(result.corrupt, isTrue);
      expect(result.isUnsupportedSchema, isFalse);
    });

    test('损坏 JSON 文本视为损坏', () async {
      await writeMain('not-json-at-all');
      final result = await store.load();
      expect(result.state, isNull);
      expect(result.corrupt, isTrue);
    });

    test('顶层不是 JSON 对象视为损坏', () async {
      await writeMain('[1,2,3]');
      final result = await store.load();
      expect(result.state, isNull);
      expect(result.corrupt, isTrue);
    });
  });

  group('clear 与 copyWith', () {
    test('clear 删除主文件与备份，之后 load 为空', () async {
      await store.save(fullState().copyWith(version: '1.0.0'));
      await store.save(fullState().copyWith(version: '1.2.3'));
      expect(await File(store.statePath).exists(), isTrue);
      expect(await File(store.backupPath).exists(), isTrue);

      await store.clear();
      expect(await File(store.statePath).exists(), isFalse);
      expect(await File(store.backupPath).exists(), isFalse);
      final result = await store.load();
      expect(result.state, isNull);
      expect(result.corrupt, isFalse);
      expect(result.recoveredFromBackup, isFalse);
    });

    test('从未写入时 clear 为空操作', () async {
      await store.clear();
      final result = await store.load();
      expect(result.state, isNull);
      expect(result.corrupt, isFalse);
    });

    test('copyWith 覆盖字段并支持清空可空字段', () {
      final state = fullState();
      final changed = state.copyWith(version: '2.0.0', receivedBytes: 2048);
      expect(changed.version, '2.0.0');
      expect(changed.receivedBytes, 2048);
      expect(changed.tag, state.tag);
      expect(changed.retryCount, state.retryCount);

      final cleared = state.copyWith(nextRetryAt: null, errorCode: null);
      expect(cleared.nextRetryAt, isNull);
      expect(cleared.errorCode, isNull);
      expect(cleared.version, state.version);
      expect(cleared.lastCheckedAt, state.lastCheckedAt);
    });

    test('retryState 与 withRetry 与重试状态机互通', () {
      final state = fullState(retryCount: 1);
      expect(
        state.retryState,
        AppUpdateRetryState(retryCount: 1, nextRetryAt: nextRetryAt),
      );

      final failure = AppUpdateRetry.onFailure(
        DateTime.utc(2027, 1, 1, 12, 0, 5),
        state.retryState,
      );
      expect(failure.action, AppUpdateRetryAction.wait);
      final updated = state.withRetry(failure.state);
      expect(updated.retryCount, 2);
      expect(updated.nextRetryAt, DateTime.utc(2027, 1, 1, 12, 0, 10));
      expect(updated.version, state.version);

      final canceled = state.withRetry(
        AppUpdateRetry.onCancel(state.retryState),
      );
      expect(canceled.retryCount, 1);
      expect(canceled.nextRetryAt, isNull);
    });
  });
}
