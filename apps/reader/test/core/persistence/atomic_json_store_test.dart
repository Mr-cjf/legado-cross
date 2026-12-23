import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/persistence/persistence.dart';

void main() {
  late Directory tempDir;
  late String storePath;
  late String backupPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('legado_atomic_store_');
    storePath = '${tempDir.path}${Platform.pathSeparator}store.json';
    backupPath = '$storePath.bak';
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Map<String, Object?> readJsonSync(String path) =>
      jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

  List<String> fileNames() => tempDir
      .listSync()
      .map((entity) => entity.uri.pathSegments.last)
      .toList(growable: false);

  group('基础读写', () {
    test('从未写入时读取返回空对象', () async {
      final store = AtomicJsonStore(storePath);
      final stored = await store.read();

      expect(stored.value, isEmpty);
      expect(stored.recoveredFromBackup, isFalse);
      expect(stored.schemaVersion, isNull);
      expect(File(storePath).existsSync(), isFalse);
    });

    test('写入后可读回，自动创建父目录并提取 schemaVersion', () async {
      final nestedPath =
          '${tempDir.path}${Platform.pathSeparator}nested${Platform.pathSeparator}dir${Platform.pathSeparator}data.json';
      final store = AtomicJsonStore(nestedPath);
      await store.write(<String, Object?>{
        'schemaVersion': 1,
        'nested': <String, Object?>{'list': <int>[1, 2]},
      });

      final stored = await store.read();
      expect(stored.schemaVersion, 1);
      expect(stored.recoveredFromBackup, isFalse);
      expect(stored.value['nested'], <String, Object?>{
        'list': <int>[1, 2],
      });
    });

    test('覆盖写：主文件为新值，备份为上一版有效值', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'schemaVersion': 1, 'v': 1});
      expect(File(backupPath).existsSync(), isFalse);

      await store.write(<String, Object?>{'schemaVersion': 1, 'v': 2});
      expect(readJsonSync(storePath)['v'], 2);
      expect(readJsonSync(backupPath)['v'], 1);

      final stored = await store.read();
      expect(stored.value['v'], 2);
      expect(stored.recoveredFromBackup, isFalse);
    });

    test('读取后再次覆盖（Windows 句柄释放后可替换）', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'v': 1});
      await store.read();
      await store.write(<String, Object?>{'v': 2});
      expect((await store.read()).value['v'], 2);
    });

    test('连续多次覆盖在 Windows 上均成功且备份为上一版', () async {
      final store = AtomicJsonStore(storePath);
      for (var i = 0; i < 5; i++) {
        await store.write(<String, Object?>{'v': i});
        expect(readJsonSync(storePath)['v'], i);
        if (i > 0) expect(readJsonSync(backupPath)['v'], i - 1);
      }
    });
  });

  group('并发与串行队列', () {
    test('同一实例并发写入串行完成，最终值与备份正确且无临时文件残留', () async {
      final store = AtomicJsonStore(storePath);
      final completionOrder = <int>[];
      final futures = <Future<void>>[];
      for (var i = 0; i < 10; i++) {
        futures.add(
          store.write(<String, Object?>{'seq': i}).then((_) {
            completionOrder.add(i);
          }),
        );
      }
      await Future.wait(futures);

      expect(completionOrder, <int>[0, 1, 2, 3, 4, 5, 6, 7, 8, 9]);
      expect((await store.read()).value['seq'], 9);
      expect(readJsonSync(backupPath)['seq'], 8);
      expect(fileNames().toSet(), <String>{'store.json', 'store.json.bak'});
    });

    test('前一次写入未完成时后一次写入不会开始写临时文件', () async {
      final firstStarted = Completer<void>();
      final releaseFirst = Completer<void>();
      var writeCalls = 0;
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            writeCalls++;
            if (writeCalls == 1) {
              firstStarted.complete();
              await releaseFirst.future;
            }
            await file.writeAsString(contents, flush: true);
          },
        ),
      );

      final first = store.write(<String, Object?>{'v': 1});
      final second = store.write(<String, Object?>{'v': 2});
      await firstStarted.future;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(writeCalls, 1);
      expect(File(storePath).existsSync(), isFalse);

      releaseFirst.complete();
      await Future.wait(<Future<void>>[first, second]);
      expect(writeCalls, 3); // 第二次写入 temp + 轮转备份 temp，或 temp + 备份。
      expect(readJsonSync(storePath)['v'], 2);
      expect(readJsonSync(backupPath)['v'], 1);
    });

    test('close 等待排队写入完成并拒绝后续写入', () async {
      final release = Completer<void>();
      var calls = 0;
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            calls++;
            if (calls == 1) await release.future;
            await file.writeAsString(contents, flush: true);
          },
        ),
      );

      final pending = store.write(<String, Object?>{'v': 1});
      var closed = false;
      final closing = store.close().then((_) {
        closed = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(closed, isFalse);

      release.complete();
      await pending;
      await closing;
      expect(closed, isTrue);
      expect(store.isClosed, isTrue);
      expect(readJsonSync(storePath)['v'], 1);

      await expectLater(
        store.write(<String, Object?>{'v': 2}),
        throwsA(isA<StateError>()),
      );
      expect(readJsonSync(storePath)['v'], 1);
    });

    test('不可 JSON 编码的值直接报错且不触碰文件', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'v': 1});
      await expectLater(
        store.write(<String, Object?>{'bad': Object()}),
        throwsA(isA<JsonUnsupportedObjectError>()),
      );
      expect(await store.read().then((s) => s.value['v']), 1);
    });
  });

  group('故障注入与备份', () {
    test('写临时文件失败：错误上抛、原文件与备份保持不变、无残留临时文件', () async {
      var failWrites = false;
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            if (failWrites) {
              throw const FileSystemException('注入：写入临时文件失败');
            }
            await file.writeAsString(contents, flush: true);
          },
        ),
      );
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});

      failWrites = true;
      await expectLater(
        store.write(<String, Object?>{'v': 3}),
        throwsA(isA<FileSystemException>()),
      );

      expect(readJsonSync(storePath)['v'], 2);
      expect(readJsonSync(backupPath)['v'], 1);
      expect(fileNames().toSet(), <String>{'store.json', 'store.json.bak'});
      expect((await store.read()).value['v'], 2);

      failWrites = false;
      await store.write(<String, Object?>{'v': 4});
      expect(readJsonSync(storePath)['v'], 4);
      expect(readJsonSync(backupPath)['v'], 2);
    });

    test('原子发布（重命名）失败：错误上抛、原文件不被删除且仍可读', () async {
      var failPublish = false;
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            if (failPublish && target.path == storePath) {
              throw const FileSystemException('注入：重命名目标失败');
            }
            await source.rename(target.path);
          },
        ),
      );
      await store.write(<String, Object?>{'v': 1});

      failPublish = true;
      await expectLater(
        store.write(<String, Object?>{'v': 2}),
        throwsA(isA<FileSystemException>()),
      );
      expect(readJsonSync(storePath)['v'], 1);
      expect((await store.read()).value['v'], 1);
      expect(fileNames().toSet(), <String>{'store.json', 'store.json.bak'});

      failPublish = false;
      await store.write(<String, Object?>{'v': 3});
      expect(readJsonSync(storePath)['v'], 3);
      expect(readJsonSync(backupPath)['v'], 1);
    });

    test('主文件已损坏时轮转备份不覆盖既有有效备份', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});
      expect(readJsonSync(backupPath)['v'], 1);

      File(storePath).writeAsStringSync('{broken');
      await store.write(<String, Object?>{'v': 3});

      expect(readJsonSync(storePath)['v'], 3);
      expect(readJsonSync(backupPath)['v'], 1);
    });

    test('retainBackup=false 时不轮转并删除已有备份', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});
      expect(File(backupPath).existsSync(), isTrue);

      await store.write(<String, Object?>{'v': 3}, retainBackup: false);
      expect(readJsonSync(storePath)['v'], 3);
      expect(File(backupPath).existsSync(), isFalse);
    });

    test('retainBackup=false 且主文件缺失时同样清理残留备份', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});
      File(storePath).deleteSync();

      await store.write(<String, Object?>{'v': 3}, retainBackup: false);
      expect(readJsonSync(storePath)['v'], 3);
      expect(File(backupPath).existsSync(), isFalse);
    });
  });

  group('损坏恢复', () {
    test('主文件损坏时从有效备份恢复并标记 recoveredFromBackup', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'schemaVersion': 1, 'v': 1});
      await store.write(<String, Object?>{'schemaVersion': 1, 'v': 2});

      File(storePath).writeAsStringSync('{not valid json');

      final stored = await store.read();
      expect(stored.recoveredFromBackup, isTrue);
      expect(stored.value['v'], 1);
      expect(stored.schemaVersion, 1);
    });

    test('顶层不是 JSON 对象时视为损坏并回退备份', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});
      File(storePath).writeAsStringSync('[1,2,3]');

      final stored = await store.read();
      expect(stored.recoveredFromBackup, isTrue);
      expect(stored.value['v'], 1);
    });

    test('主文件损坏且备份不存在时抛出 AtomicStoreCorruptException', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'v': 1});
      File(storePath).writeAsStringSync('garbage');

      await expectLater(
        store.read(),
        throwsA(isA<AtomicStoreCorruptException>()),
      );
    });

    test('主备均损坏时抛出 AtomicStoreCorruptException', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});
      File(storePath).writeAsStringSync('garbage-main');
      File(backupPath).writeAsStringSync('garbage-backup');

      await expectLater(
        store.read(),
        throwsA(
          isA<AtomicStoreCorruptException>().having(
            (e) => e.message,
            'message',
            contains('备份损坏'),
          ),
        ),
      );
    });

    test('主文件缺失但备份有效时从备份恢复', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});
      File(storePath).deleteSync();

      final stored = await store.read();
      expect(stored.recoveredFromBackup, isTrue);
      expect(stored.value['v'], 1);
    });

    test('空文件视为损坏', () async {
      final store = AtomicJsonStore(storePath);
      File(storePath).writeAsStringSync('');
      await expectLater(
        store.read(),
        throwsA(isA<AtomicStoreCorruptException>()),
      );
    });
  });

  group('schemaVersion', () {
    test('未知 schemaVersion 原样返回且不修改文件（由调用方拒绝覆盖）', () async {
      final raw = jsonEncode(<String, Object?>{
        'schemaVersion': 99,
        'payload': 'future',
      });
      File(storePath).writeAsStringSync(raw);

      final store = AtomicJsonStore(storePath);
      final stored = await store.read();
      expect(stored.schemaVersion, 99);
      expect(stored.value['payload'], 'future');
      expect(stored.recoveredFromBackup, isFalse);
      expect(File(storePath).readAsStringSync(), raw);
    });

    test('schemaVersion 非整数时返回 null', () async {
      File(storePath).writeAsStringSync(
        jsonEncode(<String, Object?>{'schemaVersion': '1'}),
      );
      final stored = await AtomicJsonStore(storePath).read();
      expect(stored.schemaVersion, isNull);
    });
  });

  group('retainBackup=false 发布顺序', () {
    test('主文件损坏：发布失败时保留旧备份与原文件', () async {
      var failPublish = false;
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            if (failPublish && target.path == storePath) {
              throw const FileSystemException('注入：重命名目标失败');
            }
            await source.rename(target.path);
          },
        ),
      );
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});
      File(storePath).writeAsStringSync('corrupt-main');

      failPublish = true;
      await expectLater(
        store.write(<String, Object?>{'v': 3}, retainBackup: false),
        throwsA(isA<FileSystemException>()),
      );

      // 发布失败：备份仍在、原（损坏）主文件未被替换。
      expect(File(backupPath).existsSync(), isTrue);
      expect(File(backupPath).readAsStringSync(), contains('"v":1'));
      expect(File(storePath).readAsStringSync(), 'corrupt-main');
      final stored = await store.read();
      expect(stored.recoveredFromBackup, isTrue);
      expect(stored.value['v'], 1);
      expect(
        fileNames().where((name) => name.endsWith('.tmp')),
        isEmpty,
      );
    });

    test('主文件损坏：发布成功后才删除备份', () async {
      bool? backupExistedAtPublish;
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            if (target.path == storePath) {
              backupExistedAtPublish = File(backupPath).existsSync();
            }
            await source.rename(target.path);
          },
        ),
      );
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});
      File(storePath).writeAsStringSync('corrupt-main');

      await store.write(<String, Object?>{'v': 3}, retainBackup: false);

      expect(backupExistedAtPublish, isTrue); // 先发布，后清理
      expect(readJsonSync(storePath)['v'], 3);
      expect(File(backupPath).existsSync(), isFalse);
    });

    test('备份清理失败通过回调上报且新值已发布', () async {
      final errors = <Object>[];
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          deleteFile: (file) async {
            if (file.path == backupPath) {
              throw const FileSystemException('注入：删除备份失败');
            }
            await file.delete();
          },
          onBackupCleanupError: (error, _) => errors.add(error),
        ),
      );
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});
      File(storePath).writeAsStringSync('corrupt-main');

      // 清理失败不撤销已发布结果，但必须上报。
      await store.write(<String, Object?>{'v': 3}, retainBackup: false);

      expect(errors, hasLength(1));
      expect(errors.single, isA<FileSystemException>());
      expect(readJsonSync(storePath)['v'], 3);
      expect(File(backupPath).existsSync(), isTrue);
    });

    test('主文件有效：发布失败时主文件保持旧值（唯一有效副本不丢）', () async {
      var failPublish = false;
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            if (failPublish && target.path == storePath) {
              throw const FileSystemException('注入：重命名目标失败');
            }
            await source.rename(target.path);
          },
        ),
      );
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});

      failPublish = true;
      await expectLater(
        store.write(<String, Object?>{'v': 3}, retainBackup: false),
        throwsA(isA<FileSystemException>()),
      );
      expect(readJsonSync(storePath)['v'], 2);
      expect((await store.read()).value['v'], 2);
      expect(
        fileNames().where((name) => name.endsWith('.tmp')),
        isEmpty,
      );
    });
  });

  group('readBackup 与 isValid 校验', () {
    test('无备份时 readBackup 返回 null', () async {
      expect(await AtomicJsonStore(storePath).readBackup(), isNull);
    });

    test('有效备份返回值并标记来源于备份', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'v': 1});
      await store.write(<String, Object?>{'v': 2});

      final backup = await store.readBackup();
      expect(backup, isNotNull);
      expect(backup!.value['v'], 1);
      expect(backup.recoveredFromBackup, isTrue);
    });

    test('备份损坏时 readBackup 抛 AtomicStoreCorruptException', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{'v': 1});
      File(backupPath).writeAsStringSync('garbage');

      await expectLater(
        store.readBackup(),
        throwsA(
          isA<AtomicStoreCorruptException>().having(
            (e) => e.path,
            'path',
            backupPath,
          ),
        ),
      );
    });

    test('read(isValid)：主文件校验失败视为损坏并回退备份', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>[],
      });
      await store.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>[],
      });
      File(storePath).writeAsStringSync('{"schemaVersion":1}');

      final stored = await store.read(
        isValid: (value) => value['cookies'] is List,
      );
      expect(stored.recoveredFromBackup, isTrue);
      expect(stored.value['cookies'], isEmpty);
    });

    test('read(isValid)：主备都校验失败时抛 corrupt', () async {
      File(storePath).writeAsStringSync('{"schemaVersion":1}');
      File(backupPath).writeAsStringSync('{"schemaVersion":1}');

      await expectLater(
        AtomicJsonStore(storePath).read(
          isValid: (value) => value['cookies'] is List,
        ),
        throwsA(isA<AtomicStoreCorruptException>()),
      );
    });
  });

  group('write(isValid) 与主文件保留', () {
    bool cookiesValid(Map<String, Object?> value) => value['cookies'] is List;

    test('write(isValid)：主文件可解析但校验失败时发布失败仍保留备份', () async {
      var failPublish = false;
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            if (failPublish && target.path == storePath) {
              throw const FileSystemException('注入：重命名目标失败');
            }
            await source.rename(target.path);
          },
        ),
      );
      await store.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>['first'],
      });
      await store.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>[],
      });
      final backupBefore = File(backupPath).readAsStringSync();

      // 主文件可解析但 envelope 非法（cookies 不是数组）。
      const invalidMain = '{"schemaVersion":1,"cookies":"oops"}';
      File(storePath).writeAsStringSync(invalidMain);

      failPublish = true;
      await expectLater(
        store.write(
          <String, Object?>{'schemaVersion': 1, 'cookies': <Object?>[]},
          retainBackup: false,
          isValid: cookiesValid,
        ),
        throwsA(isA<FileSystemException>()),
      );

      expect(File(storePath).readAsStringSync(), invalidMain);
      expect(File(backupPath).existsSync(), isTrue);
      expect(File(backupPath).readAsStringSync(), backupBefore);
      expect(readJsonSync(backupPath)['cookies'], <Object?>['first']);
    });

    test('write(isValid)：主文件校验失败时轮转不覆盖既有有效备份', () async {
      final store = AtomicJsonStore(storePath);
      await store.write(<String, Object?>{
        'cookies': <Object?>['first'],
      });
      await store.write(<String, Object?>{
        'cookies': <Object?>['first', 'second'],
      });
      final backupBefore = File(backupPath).readAsStringSync();

      File(storePath).writeAsStringSync('{"schemaVersion":1,"cookies":"oops"}');
      await store.write(
        <String, Object?>{'schemaVersion': 1, 'cookies': <Object?>[]},
        isValid: cookiesValid,
      );

      expect(File(backupPath).readAsStringSync(), backupBefore);
      expect(readJsonSync(backupPath)['cookies'], <Object?>['first']);
      expect(readJsonSync(storePath)['cookies'], isEmpty);
    });

    test('preserveExistingAt：旧主文件被原样另存后发布新值', () async {
      final store = AtomicJsonStore(storePath);
      const original = '{"schemaVersion":2,"payload":"future"}';
      File(storePath).writeAsStringSync(original);
      final sidecar = '$storePath.v2.unsupported';

      await store.write(
        <String, Object?>{'schemaVersion': 1},
        preserveExistingAt: sidecar,
      );

      expect(File(sidecar).readAsStringSync(), original);
      expect(readJsonSync(storePath)['schemaVersion'], 1);
      // 主文件已被移走：没有可轮转的旧内容，不产生备份。
      expect(File(backupPath).existsSync(), isFalse);
    });

    test('preserveExistingAt：另存失败时不发布且主文件原样保留', () async {
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            if (target.path.endsWith('.unsupported')) {
              throw const FileSystemException('注入：另存重命名失败');
            }
            await source.rename(target.path);
          },
        ),
      );
      const original = '{"schemaVersion":2,"payload":"future"}';
      File(storePath).writeAsStringSync(original);

      await expectLater(
        store.write(
          <String, Object?>{'schemaVersion': 1},
          preserveExistingAt: '$storePath.v2.unsupported',
        ),
        throwsA(isA<FileSystemException>()),
      );

      expect(File(storePath).readAsStringSync(), original);
      expect(File('$storePath.v2.unsupported').existsSync(), isFalse);
      expect(fileNames().where((name) => name.endsWith('.tmp')), isEmpty);
    });
  });

  group('读与写共用串行队列', () {
    test('写入进行中时 read 排队等待，不读到未发布中间态', () async {
      final release = Completer<void>();
      var gated = false;
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            if (!gated && contents.contains('"v":2')) {
              gated = true;
              await release.future;
            }
            await file.writeAsString(contents, flush: true);
          },
        ),
      );
      await store.write(<String, Object?>{'v': 1});

      final pending = store.write(<String, Object?>{'v': 2});
      var readCompleted = false;
      var readValue = -1;
      final reading = store.read().then((stored) {
        readCompleted = true;
        readValue = stored.value['v']! as int;
      });

      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(readCompleted, isFalse); // 写未发布前读不会先跑完
      expect(File(storePath).existsSync(), isTrue);

      release.complete();
      await pending;
      await reading;
      expect(readCompleted, isTrue);
      expect(readValue, 2);
    });

    test('close 等待排队读写并上抛期间首个写错误', () async {
      final store = AtomicJsonStore(
        storePath,
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            throw const FileSystemException('注入：写临时文件失败');
          },
        ),
      );
      await expectLater(
        store.write(<String, Object?>{'v': 1}),
        throwsA(isA<FileSystemException>()),
      );

      await expectLater(store.close(), throwsA(isA<FileSystemException>()));
      expect(store.isClosed, isTrue);
    });
  });
}
