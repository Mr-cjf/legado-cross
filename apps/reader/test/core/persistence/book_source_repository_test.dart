import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/core/persistence/persistence.dart';

import '../fixtures.dart';

void main() {
  late Directory tempDir;
  late String sourcesPath;
  late String backupPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('legado_sources_c2_');
    sourcesPath = '${tempDir.path}${Platform.pathSeparator}sources.v1.json';
    backupPath = '$sourcesPath.bak';
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<FileBookSourceRepository> openRepo({AtomicStoreHooks? hooks}) =>
      FileBookSourceRepository.open(AtomicJsonStore(sourcesPath, hooks: hooks));

  Map<String, Object?> readFileMap(String path) =>
      jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

  /// 写入两次，使备份为 revision=1（1 个书源）、主文件为 revision=2（2 个书源）。
  Future<void> seedMainAndBackup() async {
    final store = AtomicJsonStore(sourcesPath);
    await store.write(<String, Object?>{
      'schemaVersion': 1,
      'revision': 1,
      'sources': <Object?>[fullSampleJson()],
    });
    await store.write(<String, Object?>{
      'schemaVersion': 1,
      'revision': 2,
      'sources': <Object?>[fullSampleJson(), minimalSampleJson()],
    });
  }

  group('commitConditional（CAS 批量条件提交）', () {
    test('先删后 upsert，一次原子写，revision 只 +1，结果字段正确', () async {
      final repo = await openRepo();
      await repo.importJson(
        jsonEncode(<Object?>[fullSampleJson(), minimalSampleJson()]),
      );
      expect(repo.revision, 1);

      final updated = Map<String, dynamic>.from(fullSampleJson())
        ..['bookSourceName'] = '更新后的书源';
      final gamma = BookSource.fromJson(
        Map<String, dynamic>.from(
          minimalSampleJson(url: 'https://example.test/source/gamma'),
        ),
      );
      final result = await repo.commitConditional(
        expectedRevision: 1,
        upserts: <BookSource>[BookSource.fromJson(updated), gamma],
        deleteUrls: <String>[sampleSourceUrlB, 'https://example.test/missing'],
      );

      expect(result.changed, isTrue);
      expect(result.revision, 2);
      expect(result.deleted, 1);
      expect(result.upserted, 2);
      expect(result.recoveredFromBackup, isFalse);
      expect(repo.revision, 2);
      expect(readFileMap(sourcesPath)['revision'], 2);

      final all = await repo.getAll();
      expect(
        all.map((s) => s.bookSourceUrl).toList(),
        <String>[sampleSourceUrl, 'https://example.test/source/gamma'],
      );
      expect(all.first.bookSourceName, '更新后的书源');

      final reopened = await openRepo();
      expect(reopened.revision, 2);
      final reopenedAll = await reopened.getAll();
      expect(
        reopenedAll.map((s) => s.bookSourceUrl).toList(),
        <String>[sampleSourceUrl, 'https://example.test/source/gamma'],
      );
      expect(reopenedAll.first.bookSourceName, '更新后的书源');
    });

    test('revision 不符抛 BookSourceRevisionConflictException，不写盘不部分应用', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(fullSampleJson()));
      final before = File(sourcesPath).readAsStringSync();

      await expectLater(
        repo.commitConditional(
          expectedRevision: 0,
          upserts: <BookSource>[
            BookSource.fromJson(minimalSampleJson()),
          ],
          deleteUrls: <String>[sampleSourceUrl],
        ),
        throwsA(
          isA<BookSourceRevisionConflictException>()
              .having((e) => e.expectedRevision, 'expected', 0)
              .having((e) => e.actualRevision, 'actual', 1),
        ),
      );
      expect(repo.revision, 1);
      expect((await repo.getAll()).single.bookSourceUrl, sampleSourceUrl);
      expect(File(sourcesPath).readAsStringSync(), before);
    });

    test('upserts 与 deleteUrls 有交集抛 ArgumentError 且不写盘', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(fullSampleJson()));
      final before = File(sourcesPath).readAsStringSync();

      await expectLater(
        repo.commitConditional(
          expectedRevision: 1,
          upserts: <BookSource>[
            BookSource.fromJson(
              Map<String, dynamic>.from(minimalSampleJson(url: sampleSourceUrl)),
            ),
          ],
          deleteUrls: <String>[sampleSourceUrl],
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(repo.revision, 1);
      expect(File(sourcesPath).readAsStringSync(), before);
    });

    test('任一 upsert 校验失败抛校验异常，整批不应用、不写盘', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(fullSampleJson()));
      final before = File(sourcesPath).readAsStringSync();

      await expectLater(
        repo.commitConditional(
          expectedRevision: 1,
          upserts: <BookSource>[
            BookSource.fromJson(minimalSampleJson()),
            // 地址格式非法只是 warning，这里用取值越界字段触发真正的校验失败。
            BookSource(
              bookSourceUrl: 'https://example.test/bad-type',
              bookSourceName: '坏源',
              bookSourceType: 9,
            ),
          ],
          deleteUrls: <String>[sampleSourceUrl],
        ),
        throwsA(isA<BookSourceValidationException>()),
      );
      expect(repo.revision, 1);
      expect((await repo.getAll()).single.bookSourceUrl, sampleSourceUrl);
      expect(File(sourcesPath).readAsStringSync(), before);
    });

    test('无实际变化：不写盘、revision 不变、changed=false', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(fullSampleJson()));
      final before = File(sourcesPath).readAsStringSync();

      final missingDelete = await repo.commitConditional(
        expectedRevision: 1,
        deleteUrls: <String>['https://example.test/missing'],
      );
      expect(missingDelete.changed, isFalse);
      expect(missingDelete.revision, 1);
      expect(missingDelete.deleted, 0);
      expect(missingDelete.upserted, 0);
      expect(repo.revision, 1);
      expect(File(sourcesPath).readAsStringSync(), before);

      final existing = (await repo.getByUrl(sampleSourceUrl))!;
      final identical = await repo.commitConditional(
        expectedRevision: 1,
        upserts: <BookSource>[existing],
      );
      expect(identical.changed, isFalse);
      expect(identical.upserted, 0);
      expect(identical.revision, 1);
      expect(repo.revision, 1);
      expect(File(sourcesPath).readAsStringSync(), before);
    });

    test('写盘失败：抛错，内存与 revision 保持旧状态，恢复后可重试', () async {
      var failWrites = false;
      final repo = await openRepo(
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            if (failWrites) {
              throw const FileSystemException('注入：批量提交写盘失败');
            }
            await file.writeAsString(contents, flush: true);
          },
        ),
      );
      await repo.importJson(jsonEncode(fullSampleJson()));
      final before = File(sourcesPath).readAsStringSync();

      failWrites = true;
      await expectLater(
        repo.commitConditional(
          expectedRevision: 1,
          upserts: <BookSource>[BookSource.fromJson(minimalSampleJson())],
          deleteUrls: <String>[sampleSourceUrl],
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(repo.revision, 1);
      expect((await repo.getAll()).single.bookSourceUrl, sampleSourceUrl);
      expect(File(sourcesPath).readAsStringSync(), before);

      failWrites = false;
      final retried = await repo.commitConditional(
        expectedRevision: 1,
        upserts: <BookSource>[BookSource.fromJson(minimalSampleJson())],
        deleteUrls: <String>[sampleSourceUrl],
      );
      expect(retried.changed, isTrue);
      expect(retried.revision, 2);
      expect((await repo.getAll()).single.bookSourceUrl, sampleSourceUrlB);
    });

    test('同一 expectedRevision 的并发 commitConditional 仅一个成功', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(fullSampleJson()));

      Future<Object?> attempt(Future<BookSourceCommitResult> future) async {
        try {
          return await future;
        } on BookSourceRevisionConflictException catch (error) {
          return error;
        }
      }

      final results = await Future.wait<Object?>(<Future<Object?>>[
        attempt(
          repo.commitConditional(
            expectedRevision: 1,
            upserts: <BookSource>[BookSource.fromJson(minimalSampleJson())],
          ),
        ),
        attempt(
          repo.commitConditional(
            expectedRevision: 1,
            upserts: <BookSource>[
              BookSource.fromJson(
                Map<String, dynamic>.from(
                  minimalSampleJson(url: 'https://example.test/source/gamma'),
                ),
              ),
            ],
          ),
        ),
      ]);
      expect(results.whereType<BookSourceCommitResult>().length, 1);
      expect(results.whereType<BookSourceRevisionConflictException>().length, 1);
      expect(repo.revision, 2);
      expect((await repo.getAll()).length, 2);
    });
  });

  group('读共享 / 写隔离', () {
    test('getAll 返回新建只读列表，元素与仓库共享实例（不逐条深拷贝）', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(fullSampleJson()));

      final listA = await repo.getAll();
      final listB = await repo.getAll();
      expect(identical(listA, listB), isFalse); // 每次都是新列表
      expect(() => listA.add(listB.single), throwsUnsupportedError);

      final fromUrl = (await repo.getByUrl(sampleSourceUrl))!;
      final fromKey = (await repo.getBySourceKey(sampleSourceUrl))!;
      // 读取侧不深拷贝：各处拿到的是同一个仓库内部实例。
      expect(identical(listA.single, fromUrl), isTrue);
      expect(identical(fromUrl, fromKey), isTrue);

      final fromDisk = await openRepo();
      final loaded = (await fromDisk.getByUrl(sampleSourceUrl))!;
      expect(loaded.toJson(), fromUrl.toJson());
      expect(identical(loaded, fromUrl), isFalse); // 重新打开是来自磁盘的新实例
      expect(loaded.extra['xFutureFlag'], 'keep-me');
      expect(loaded.extra['xFutureField'], <String, Object?>{
        'nested': <Object?>[1, 2, 3],
      });
    });

    test('读共享：修改返回对象的 extra 嵌套值会作用于仓库内存态（须视为只读）', () async {
      final repo = await openRepo();
      await repo.importJson(jsonEncode(fullSampleJson()));

      final shared = (await repo.getAll()).single;
      ((shared.extra['xFutureField'] as Map)['nested'] as List).add(999);
      ((shared.extra['xFutureField'] as Map))['extraKey'] = 'mutated';

      final again = (await repo.getByUrl(sampleSourceUrl))!;
      expect(identical(again, shared), isTrue);
      expect(again.extra['xFutureField'], <String, Object?>{
        'nested': <Object?>[1, 2, 3, 999],
        'extraKey': 'mutated',
      });

      // 未重新提交前，磁盘内容不受内存修改影响。
      final onDisk = (await openRepo()).getByUrl(sampleSourceUrl);
      final loaded = (await onDisk)!;
      expect(loaded.extra['xFutureFlag'], 'keep-me');
      expect(loaded.extra['xFutureField'], <String, Object?>{
        'nested': <Object?>[1, 2, 3],
      });
    });

    test('saveConditional 后修改传入对象不影响仓库与磁盘', () async {
      final repo = await openRepo();
      final source = BookSource.fromJson(fullSampleJson());
      await repo.saveConditional(source, expectedRevision: 0);
      expect(repo.revision, 1);

      ((source.extra['xFutureField'] as Map)['nested'] as List).add(42);
      ((source.extra['xFutureField'] as Map))['added'] = 'after-save';

      final loaded = (await repo.getByUrl(sampleSourceUrl))!;
      expect(loaded.extra['xFutureFlag'], 'keep-me');
      expect(loaded.extra['xFutureField'], <String, Object?>{
        'nested': <Object?>[1, 2, 3],
      });
      expect(loaded.ruleSearch.extra['xRuleExt'], 'keep-rule-ext');

      final reopened = await openRepo();
      final onDisk = (await reopened.getByUrl(sampleSourceUrl))!;
      expect(onDisk.extra['xFutureFlag'], 'keep-me');
      expect(onDisk.extra['xFutureField'], <String, Object?>{
        'nested': <Object?>[1, 2, 3],
      });
    });

    test('commitBatch 后修改传入对象不影响仓库与磁盘（写入侧仍深拷贝）', () async {
      final repo = await openRepo();
      final source = BookSource.fromJson(fullSampleJson());
      final result = await repo.commitBatch(upserts: <BookSource>[source]);
      expect(result.upserted, 1);
      expect(repo.revision, 1);

      ((source.extra['xFutureField'] as Map)['nested'] as List).add(7);
      ((source.extra['xFutureField'] as Map))['added'] = 'after-commit';

      final loaded = (await repo.getByUrl(sampleSourceUrl))!;
      expect(loaded.extra['xFutureFlag'], 'keep-me');
      expect(loaded.extra['xFutureField'], <String, Object?>{
        'nested': <Object?>[1, 2, 3],
      });

      final reopened = await openRepo();
      final onDisk = (await reopened.getByUrl(sampleSourceUrl))!;
      expect(onDisk.extra['xFutureFlag'], 'keep-me');
      expect(onDisk.extra['xFutureField'], <String, Object?>{
        'nested': <Object?>[1, 2, 3],
      });
    });
  });

  group('坏 envelope 回退备份并修复主文件', () {
    test('主非法 envelope（sources 非数组）→ 读备份并修复主文件，再读 recovered=false', () async {
      await seedMainAndBackup();
      File(sourcesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'revision': 5,
          'sources': 'oops',
        }),
      );

      final repo = await openRepo();
      expect(repo.recoveredFromBackup, isTrue);
      expect(repo.revision, 1);
      expect(repo.openWarning, isNull);
      final all = await repo.getAll();
      expect(all.length, 1);
      expect(all.single.bookSourceUrl, sampleSourceUrl);

      // 主文件已被修复为备份的合法 envelope。
      final repaired = readFileMap(sourcesPath);
      expect(repaired['schemaVersion'], 1);
      expect(repaired['revision'], 1);
      expect((repaired['sources'] as List).length, 1);
      // 备份未被删除且仍为合法内容。
      expect(File(backupPath).existsSync(), isTrue);
      final backup = readFileMap(backupPath);
      expect(backup['schemaVersion'], 1);
      expect(backup['revision'], 1);

      final reopened = await openRepo();
      expect(reopened.recoveredFromBackup, isFalse);
      expect(reopened.revision, 1);
      expect((await reopened.getAll()).single.bookSourceUrl, sampleSourceUrl);
    });

    test('主缺 revision → 读备份并修复主文件', () async {
      await seedMainAndBackup();
      File(sourcesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'sources': <Object?>[],
        }),
      );

      final repo = await openRepo();
      expect(repo.recoveredFromBackup, isTrue);
      expect(repo.revision, 1);
      expect((await repo.getAll()).length, 1);
      expect(readFileMap(sourcesPath)['revision'], 1);

      final reopened = await openRepo();
      expect(reopened.recoveredFromBackup, isFalse);
    });

    test('主 schemaVersion 不支持而备份为 1：回退备份并修复主文件', () async {
      await seedMainAndBackup();
      File(sourcesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 2,
          'revision': 9,
          'sources': <Object?>[],
        }),
      );

      final repo = await openRepo();
      expect(repo.recoveredFromBackup, isTrue);
      expect(repo.revision, 1);
      expect((await repo.getAll()).single.bookSourceUrl, sampleSourceUrl);
      expect(readFileMap(sourcesPath)['schemaVersion'], 1);
      expect(readFileMap(sourcesPath)['revision'], 1);

      final reopened = await openRepo();
      expect(reopened.recoveredFromBackup, isFalse);
      expect(reopened.revision, 1);
    });

    test('主备皆坏 → 抛 AtomicStoreCorruptException', () async {
      File(sourcesPath).writeAsStringSync('{broken');
      File(backupPath).writeAsStringSync('{also-broken');
      await expectLater(
        openRepo(),
        throwsA(isA<AtomicStoreCorruptException>()),
      );
    });

    test('主文件损坏且无备份 → 抛 AtomicStoreCorruptException', () async {
      File(sourcesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'revision': 1,
          'sources': 'oops',
        }),
      );
      await expectLater(
        openRepo(),
        throwsA(isA<AtomicStoreCorruptException>()),
      );
    });

    test('修复主文件写失败：不阻断读取、记录告警、不删除备份', () async {
      await seedMainAndBackup();
      File(sourcesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'revision': 3,
          'sources': 'oops',
        }),
      );
      final brokenMain = File(sourcesPath).readAsStringSync();
      final warnings = <String>[];

      final repo = await FileBookSourceRepository.open(
        AtomicJsonStore(
          sourcesPath,
          hooks: AtomicStoreHooks(
            writeFile: (file, contents) async {
              throw const FileSystemException('注入：修复写盘失败');
            },
          ),
        ),
        onWarning: warnings.add,
      );

      expect(repo.recoveredFromBackup, isTrue);
      expect(repo.revision, 1);
      expect((await repo.getAll()).single.bookSourceUrl, sampleSourceUrl);
      expect(repo.openWarning, isNotNull);
      expect(repo.openWarning, contains('修复失败'));
      expect(warnings, isNotEmpty);
      expect(File(sourcesPath).readAsStringSync(), brokenMain);
      expect(File(backupPath).existsSync(), isTrue);
      expect(readFileMap(backupPath)['revision'], 1);
    });
  });
}
