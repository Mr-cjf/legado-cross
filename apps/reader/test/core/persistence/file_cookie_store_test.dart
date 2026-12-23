import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/persistence/persistence.dart';

void main() {
  late Directory tempDir;
  late String cookiesPath;
  late String backupPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('legado_cookie_store_');
    cookiesPath = '${tempDir.path}${Platform.pathSeparator}cookies.v1.json';
    backupPath = '$cookiesPath.bak';
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  String httpDate(DateTime time) {
    final d = time.toUtc();
    const weekdays = <String>[
      'Mon',
      'Tue',
      'Wed',
      'Thu',
      'Fri',
      'Sat',
      'Sun',
    ];
    const months = <String>[
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    String two(int n) => n.toString().padLeft(2, '0');
    return '${weekdays[d.weekday - 1]}, ${two(d.day)} '
        '${months[d.month - 1]} ${d.year} '
        '${two(d.hour)}:${two(d.minute)}:${two(d.second)} GMT';
  }

  Future<FileCookieStore> openStore({
    AtomicJsonStore? store,
    AtomicStoreHooks? hooks,
    void Function(String message)? onWarning,
  }) {
    return FileCookieStore.open(
      store ?? AtomicJsonStore(cookiesPath, hooks: hooks),
      onWarning: onWarning,
    );
  }

  Map<String, Object?> readFileMap() =>
      jsonDecode(File(cookiesPath).readAsStringSync()) as Map<String, Object?>;

  List<Map<String, Object?>> storedCookies() {
    final raw = readFileMap()['cookies']! as List<Object?>;
    return raw
        .map((item) => Map<String, Object?>.from(item! as Map))
        .toList(growable: false);
  }

  group('属性保持与持久化', () {
    test('持久 Cookie 的 domain/path/secure/expires 属性经落盘与重启保持', () async {
      final expires = DateTime.utc(2030, 1, 2, 3, 4, 5);
      final store = await openStore();
      store.saveFromResponse('https://www.example.com/app/x', <String>[
        'sid=abc; Domain=example.com; Path=/app; Secure; HttpOnly; '
            'Expires=${httpDate(expires)}',
      ]);

      // 同步可读（落盘前）。
      expect(store.getCookieHeader('https://sub.example.com/app/page'), 'sid=abc');
      expect(store.getCookieHeader('http://sub.example.com/app/page'), isNull);
      expect(store.getCookieHeader('https://sub.example.com/other'), isNull);

      await store.flush();
      final envelope = readFileMap();
      expect(envelope['schemaVersion'], 1);
      final records = storedCookies();
      expect(records.length, 1);
      expect(records.single['name'], 'sid');
      expect(records.single['value'], 'abc');
      expect(records.single['domain'], 'example.com');
      expect(records.single['path'], '/app');
      expect(records.single['secure'], isTrue);
      expect(
        records.single['expiresAt'],
        expires.millisecondsSinceEpoch,
      );

      // 重启（重新打开文件）。
      final reopened = await openStore();
      expect(reopened.length, 1);
      expect(reopened.clearedCorruptData, isFalse);
      expect(reopened.openWarning, isNull);
      expect(reopened.recoveredFromBackup, isFalse);
      expect(reopened.getCookieHeader('https://sub.example.com/app/page'), 'sid=abc');
      expect(reopened.getCookieHeader('http://sub.example.com/app/page'), isNull);
      expect(reopened.getCookieHeader('https://sub.example.com/other'), isNull);
      expect(reopened.getCookieHeader('https://other.com/app/page'), isNull);
    });

    test('默认只持久化非会话 Cookie；会话 Cookie 不跨重启', () async {
      final store = await openStore();
      store.saveFromResponse('https://example.com/', <String>[
        'sess=1; Path=/',
        'keep=2; Path=/; Max-Age=3600',
      ]);
      expect(store.getCookieHeader('https://example.com/'), contains('sess=1'));
      expect(store.getCookieHeader('https://example.com/'), contains('keep=2'));

      await store.flush();
      final records = storedCookies();
      expect(records.map((r) => r['name']).toList(), <Object?>['keep']);

      final reopened = await openStore();
      expect(reopened.length, 1);
      final header = reopened.getCookieHeader('https://example.com/');
      expect(header, 'keep=2');
      expect(header, isNot(contains('sess')));
    });

    test('Max-Age 转为绝对过期时间与写入时刻一致', () async {
      final before = DateTime.now().millisecondsSinceEpoch;
      final store = await openStore();
      store.saveFromResponse(
        'https://example.com/',
        <String>['a=1; Path=/; Max-Age=3600'],
      );
      await store.flush();
      final after = DateTime.now().millisecondsSinceEpoch;

      final expiresAt = storedCookies().single['expiresAt']! as int;
      expect(expiresAt, greaterThanOrEqualTo(before + 3600 * 1000));
      expect(expiresAt, lessThanOrEqualTo(after + 3600 * 1000));
    });

    test('已过期 Cookie 不持久化', () async {
      final store = await openStore();
      store.saveFromResponse('https://example.com/', <String>[
        'dead=1; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT',
      ]);
      await store.flush();
      expect(storedCookies(), isEmpty);
      expect((await openStore()).length, 0);
    });

    test('重启加载时过滤已过期记录，保留有效记录', () async {
      final expires = DateTime.now().toUtc().add(const Duration(days: 2));
      final expired = DateTime.now().toUtc().subtract(const Duration(days: 2));
      File(cookiesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'cookies': <Object?>[
            <String, Object?>{
              'name': 'old',
              'value': '1',
              'domain': 'example.com',
              'path': '/',
              'secure': false,
              'expiresAt': expired.millisecondsSinceEpoch,
            },
            <String, Object?>{
              'name': 'live',
              'value': '2',
              'domain': 'example.com',
              'path': '/',
              'secure': false,
              'expiresAt': expires.millisecondsSinceEpoch,
            },
            // 无 expiresAt 的会话记录不加载。
            <String, Object?>{
              'name': 'sess',
              'value': '3',
              'domain': 'example.com',
              'path': '/',
              'secure': false,
            },
          ],
        }),
      );

      final store = await openStore();
      expect(store.length, 1);
      final header = store.getCookieHeader('https://example.com/');
      expect(header, 'live=2');
    });
  });

  group('clear 与不回滚', () {
    test('clear 清理指定主机并持久化；其他主机保留', () async {
      final store = await openStore();
      store.saveFromResponse('https://example.com/', <String>[
        'a=1; Path=/; Max-Age=3600',
        'b=2; Path=/app; Max-Age=3600',
      ]);
      store.saveFromResponse('https://other.com/', <String>[
        'c=3; Path=/; Max-Age=3600',
      ]);
      await store.flush();
      expect(store.length, 3);

      store.clear('https://example.com/');
      expect(store.getCookieHeader('https://example.com/'), isNull);
      expect(store.getCookieHeader('https://example.com/app/x'), isNull);
      expect(store.getCookieHeader('https://other.com/'), 'c=3');
      await store.flush();

      final reopened = await openStore();
      expect(reopened.length, 1);
      expect(reopened.getCookieHeader('https://example.com/'), isNull);
      expect(reopened.getCookieHeader('https://other.com/'), 'c=3');
    });

    test('clear 后清除旧备份，主文件损坏时不复活已清理凭据', () async {
      final expiresAt = DateTime.now()
          .toUtc()
          .add(const Duration(days: 7))
          .millisecondsSinceEpoch;
      Map<String, Object?> record(String name, String value) =>
          <String, Object?>{
            'name': name,
            'value': value,
            'domain': 'example.com',
            'path': '/',
            'secure': false,
            'expiresAt': expiresAt,
          };
      final rawStore = AtomicJsonStore(cookiesPath);
      await rawStore.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>[record('token', 'old-secret')],
      });
      await rawStore.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>[record('token', 'old-secret'), record('n', '1')],
      });
      expect(File(backupPath).existsSync(), isTrue);
      expect(File(backupPath).readAsStringSync(), contains('old-secret'));

      final store = await openStore(store: rawStore);
      expect(store.getCookieHeader('https://example.com/'), contains('old-secret'));

      store.clear('https://example.com/');
      await store.flush();
      expect(store.getCookieHeader('https://example.com/'), isNull);
      expect(File(backupPath).existsSync(), isFalse);
      expect(File(cookiesPath).readAsStringSync(), isNot(contains('old-secret')));

      // 主文件损坏：无备份可回退 → 清空告警，已清理凭据不复活。
      File(cookiesPath).writeAsStringSync('corrupted');
      final reopened = await openStore();
      expect(reopened.clearedCorruptData, isTrue);
      expect(reopened.length, 0);
      expect(reopened.getCookieHeader('https://example.com/'), isNull);
      expect(readFileMap()['cookies'], isEmpty);
    });

    test('主文件损坏但存在有效备份时从备份恢复并标记 recoveredFromBackup', () async {
      final expiresAt = DateTime.now()
          .toUtc()
          .add(const Duration(days: 7))
          .millisecondsSinceEpoch;
      final rawStore = AtomicJsonStore(cookiesPath);
      await rawStore.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>[
          <String, Object?>{
            'name': 'token',
            'value': 'backup-secret',
            'domain': 'example.com',
            'path': '/',
            'secure': false,
            'expiresAt': expiresAt,
          },
        ],
      });
      await rawStore.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>[],
      });
      expect(File(backupPath).existsSync(), isTrue);

      File(cookiesPath).writeAsStringSync('corrupted');
      final store = await openStore(store: AtomicJsonStore(cookiesPath));
      expect(store.recoveredFromBackup, isTrue);
      expect(store.clearedCorruptData, isFalse);
      expect(store.getCookieHeader('https://example.com/'), 'token=backup-secret');
    });
  });

  group('损坏与 schemaVersion', () {
    test('损坏文件打开时清空、告警并重写为空状态，之后可继续使用', () async {
      File(cookiesPath).writeAsStringSync('{not valid');
      final warnings = <String>[];
      final store = await openStore(onWarning: warnings.add);

      expect(store.clearedCorruptData, isTrue);
      expect(store.recoveredFromBackup, isFalse);
      expect(store.length, 0);
      expect(store.openWarning, isNotNull);
      expect(store.openWarning, contains('Cookie 存储损坏，已清空'));
      expect(warnings, <String>[store.openWarning!]);
      expect(File(cookiesPath).readAsStringSync(), contains('"cookies"'));
      expect(readFileMap()['schemaVersion'], 1);
      expect(readFileMap()['cookies'], isEmpty);

      store.saveFromResponse(
        'https://example.com/',
        <String>['a=1; Path=/; Max-Age=3600'],
      );
      await store.flush();
      final reopened = await openStore();
      expect(reopened.clearedCorruptData, isFalse);
      expect(reopened.getCookieHeader('https://example.com/'), 'a=1');
    });

    test('cookies 条目非法时跳过该条并告警，不清空整体', () async {
      File(cookiesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'cookies': <Object?>[
            <String, Object?>{'name': 'x', 'value': 1},
          ],
        }),
      );
      final store = await openStore();
      expect(store.clearedCorruptData, isFalse);
      expect(store.openWarning, contains('非法'));
      expect(store.length, 0);
    });

    test('cookies 字段缺失时清空并告警', () async {
      File(cookiesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{'schemaVersion': 1}),
      );
      final store = await openStore();
      expect(store.clearedCorruptData, isTrue);
      expect(store.length, 0);
    });

    test('未知 schemaVersion 拒绝打开且不覆盖原文件', () async {
      final raw = jsonEncode(<String, Object?>{
        'schemaVersion': 7,
        'cookies': <Object?>[],
      });
      File(cookiesPath).writeAsStringSync(raw);

      await expectLater(
        openStore(),
        throwsA(
          isA<UnsupportedSchemaVersionException>()
              .having((e) => e.found, 'found', 7)
              .having((e) => e.supported, 'supported', 1),
        ),
      );
      expect(File(cookiesPath).readAsStringSync(), raw);
    });

    test('空存储打开不告警也不写文件', () async {
      final store = await openStore();
      expect(store.clearedCorruptData, isFalse);
      expect(store.openWarning, isNull);
      expect(store.length, 0);
      expect(store.recoveredFromBackup, isFalse);
      expect(File(cookiesPath).existsSync(), isFalse);
    });
  });

  group('异步持久化队列', () {
    test('多次同步写入合并落盘，flush 后全部一致', () async {
      final store = await openStore();
      for (var i = 0; i < 20; i++) {
        store.saveFromResponse('https://example.com/', <String>[
          'k$i=v$i; Path=/; Max-Age=3600',
        ]);
      }
      await store.flush();

      final reopened = await openStore();
      expect(reopened.length, 20);
      for (var i = 0; i < 20; i++) {
        expect(
          reopened.getCookieHeader('https://example.com/'),
          contains('k$i=v$i'),
        );
      }
    });

    test('flush 等待进行中的写入完成', () async {
      final release = Completer<void>();
      var calls = 0;
      final store = await openStore(
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            calls++;
            if (calls == 1) await release.future;
            await file.writeAsString(contents, flush: true);
          },
        ),
      );
      store.saveFromResponse(
        'https://example.com/',
        <String>['a=1; Path=/; Max-Age=3600'],
      );
      var flushed = false;
      final flushing = store.flush().then((_) {
        flushed = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(flushed, isFalse);
      expect(File(cookiesPath).existsSync(), isFalse);

      release.complete();
      await flushing;
      expect(flushed, isTrue);
      expect(storedCookies().single['name'], 'a');
    });

    test('写盘失败：flush 抛错，内存保留新值但磁盘保持旧值；恢复后重试成功', () async {
      var failWrites = false;
      final hooks = AtomicStoreHooks(
        writeFile: (file, contents) async {
          if (failWrites) {
            throw const FileSystemException('注入：Cookie 写盘失败');
          }
          await file.writeAsString(contents, flush: true);
        },
      );
      final store = await openStore(hooks: hooks);
      store.saveFromResponse(
        'https://example.com/',
        <String>['a=1; Path=/; Max-Age=3600'],
      );
      await store.flush();
      expect(storedCookies().single['name'], 'a');

      failWrites = true;
      store.saveFromResponse(
        'https://example.com/',
        <String>['b=2; Path=/; Max-Age=3600'],
      );
      await expectLater(store.flush(), throwsA(isA<FileSystemException>()));
      // 内存中仍可读到 b，但磁盘仍是旧快照。
      expect(store.getCookieHeader('https://example.com/'), contains('b=2'));
      expect(storedCookies().map((r) => r['name']).toList(), <Object?>['a']);

      final reopenedBefore = await openStore();
      expect(reopenedBefore.getCookieHeader('https://example.com/'), 'a=1');

      failWrites = false;
      store.saveFromResponse(
        'https://example.com/',
        <String>['c=3; Path=/; Max-Age=3600'],
      );
      await store.flush();
      final reopenedAfter = await openStore();
      expect(reopenedAfter.length, 3);
      final header = reopenedAfter.getCookieHeader('https://example.com/');
      expect(header, contains('a=1'));
      expect(header, contains('b=2'));
      expect(header, contains('c=3'));
    });

    test('flush 失败后错误 sticky：磁盘未追平前第二次 flush 仍抛错', () async {
      var failWrites = false;
      final store = await openStore(
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            if (failWrites) {
              throw const FileSystemException('注入：Cookie 写盘失败');
            }
            await file.writeAsString(contents, flush: true);
          },
        ),
      );
      store.saveFromResponse(
        'https://example.com/',
        <String>['a=1; Path=/; Max-Age=3600'],
      );
      await store.flush();

      failWrites = true;
      store.saveFromResponse(
        'https://example.com/',
        <String>['b=2; Path=/; Max-Age=3600'],
      );
      await expectLater(store.flush(), throwsA(isA<FileSystemException>()));
      // 第二次 flush 不产生新的成功写入，必须继续报错而不是假成功。
      await expectLater(store.flush(), throwsA(isA<FileSystemException>()));
      expect(storedCookies().map((r) => r['name']).toList(), <Object?>['a']);

      failWrites = false;
      await store.flush(); // 重试成功，磁盘追平并清除 sticky 错误
      expect(
        storedCookies().map((r) => r['name']).toSet(),
        <Object?>{'a', 'b'},
      );
      await store.flush(); // 追平后不再抛错
    });
  });

  group('坏记录容错与备份补缺', () {
    test('单条坏记录不清空全部：跳过坏记录、保留有效记录并告警', () async {
      final validExpiry = DateTime.now()
          .add(const Duration(hours: 1))
          .millisecondsSinceEpoch;
      File(cookiesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'cookies': <Object?>[
            <String, Object?>{
              'name': 'good',
              'value': 'main',
              'domain': 'example.com',
              'path': '/',
              'secure': false,
              'expiresAt': validExpiry,
            },
            <String, Object?>{
              'name': 'bad',
              'value': 1,
              'domain': 'example.com',
              'path': '/',
              'secure': false,
              'expiresAt': validExpiry,
            },
          ],
        }),
      );

      final warnings = <String>[];
      final store = await openStore(onWarning: warnings.add);

      expect(store.clearedCorruptData, isFalse);
      expect(store.length, 1);
      expect(store.getCookieHeader('https://example.com/'), 'good=main');
      expect(warnings.single, contains('非法'));
      expect(store.openWarning, contains('非法'));
    });

    test('存在坏记录时用备份补缺：主文件优先、备份只补缺失键', () async {
      final validExpiry = DateTime.now()
          .add(const Duration(hours: 1))
          .millisecondsSinceEpoch;
      Map<String, Object?> record(String name, String value) =>
          <String, Object?>{
            'name': name,
            'value': value,
            'domain': 'example.com',
            'path': '/',
            'secure': false,
            'expiresAt': validExpiry,
          };
      File(cookiesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'cookies': <Object?>[
            record('good', 'main'),
            <String, Object?>{'name': 'bad', 'value': 2},
          ],
        }),
      );
      File(backupPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'cookies': <Object?>[
            record('good', 'backup'),
            record('fill', 'filled'),
          ],
        }),
      );

      final store = await openStore();

      expect(store.clearedCorruptData, isFalse);
      expect(store.length, 2);
      final header = store.getCookieHeader('https://example.com/');
      expect(header, contains('good=main')); // 主文件优先
      expect(header, contains('fill=filled')); // 备份补缺
      expect(header, isNot(contains('good=backup')));
    });

    test('主备都不可解析时才清空并告警（同时删除备份）', () async {
      File(cookiesPath).writeAsStringSync('garbage-main');
      File(backupPath).writeAsStringSync('garbage-backup');

      final warnings = <String>[];
      final store = await openStore(onWarning: warnings.add);

      expect(store.clearedCorruptData, isTrue);
      expect(store.length, 0);
      expect(warnings.single, contains('Cookie 存储损坏，已清空'));
      expect(readFileMap()['cookies'], isEmpty);
      expect(File(backupPath).existsSync(), isFalse);
    });

    test('清空写回失败时通过告警上报且内存仍可用', () async {
      File(cookiesPath).writeAsStringSync('garbage-main');
      final warnings = <String>[];
      final store = await openStore(
        hooks: AtomicStoreHooks(
          writeFile: (file, contents) async {
            throw const FileSystemException('注入：清空写回失败');
          },
        ),
        onWarning: warnings.add,
      );

      expect(store.clearedCorruptData, isTrue);
      expect(store.length, 0);
      expect(warnings, hasLength(2));
      expect(warnings.last, contains('清空写回失败'));
    });

    test('畸形记录（越界 expiresAt / CRLF name / 非法 domain path）只跳过不抛异常',
        () async {
      final validExpiry = DateTime.now()
          .add(const Duration(hours: 1))
          .millisecondsSinceEpoch;
      File(cookiesPath).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'cookies': <Object?>[
            <String, Object?>{
              'name': 'bad-range',
              'value': '1',
              'domain': 'example.com',
              'path': '/',
              'secure': false,
              'expiresAt': 9223372036854775807,
            },
            <String, Object?>{
              'name': 'bad\r\nname',
              'value': '2',
              'domain': 'example.com',
              'path': '/',
              'secure': false,
              'expiresAt': validExpiry,
            },
            <String, Object?>{
              'name': 'ok',
              'value': '3',
              'domain': '.EXAMPLE.COM.',
              'path': 'app',
              'secure': false,
              'expiresAt': validExpiry,
            },
          ],
        }),
      );

      final store = await openStore();

      expect(store.clearedCorruptData, isFalse);
      expect(store.length, 1);
      expect(store.getCookieHeader('https://example.com/app/x'), 'ok=3');
    });
  });

  group('写盘校验与备份安全', () {
    Map<String, Object?> record(String name, String value) => <String, Object?>{
      'name': name,
      'value': value,
      'domain': 'example.com',
      'path': '/',
      'secure': false,
      'expiresAt': DateTime.now()
          .add(const Duration(days: 1))
          .millisecondsSinceEpoch,
    };

    test('主文件 envelope 非法：发布失败时唯一有效备份被保留', () async {
      var failPublish = false;
      final store = AtomicJsonStore(
        cookiesPath,
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            if (failPublish && target.path == cookiesPath) {
              throw const FileSystemException('注入：重命名目标失败');
            }
            await source.rename(target.path);
          },
        ),
      );
      await store.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>[record('token', 'backup-secret')],
      });
      await store.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>[],
      });
      final backupBefore = File(backupPath).readAsStringSync();
      expect(backupBefore, contains('backup-secret'));

      // 主文件可解析但 envelope 非法（cookies 不是数组）。
      const invalidMain = '{"schemaVersion":1,"cookies":"oops"}';
      File(cookiesPath).writeAsStringSync(invalidMain);

      final opened = await openStore(store: store);
      expect(opened.recoveredFromBackup, isTrue);
      expect(
        opened.getCookieHeader('https://example.com/'),
        'token=backup-secret',
      );

      failPublish = true;
      opened.saveFromResponse('https://example.com/', <String>[
        'a=1; Path=/; Max-Age=3600',
      ]);
      await expectLater(opened.flush(), throwsA(isA<FileSystemException>()));

      expect(File(cookiesPath).readAsStringSync(), invalidMain);
      expect(File(backupPath).existsSync(), isTrue);
      expect(File(backupPath).readAsStringSync(), backupBefore);
    });

    test('主文件 envelope 非法：发布成功后才清理备份', () async {
      var checkPublish = false;
      bool? backupExistedAtPublish;
      final store = AtomicJsonStore(
        cookiesPath,
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            if (checkPublish && target.path == cookiesPath) {
              backupExistedAtPublish = File(backupPath).existsSync();
            }
            await source.rename(target.path);
          },
        ),
      );
      await store.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>[record('token', 'backup-secret')],
      });
      await store.write(<String, Object?>{
        'schemaVersion': 1,
        'cookies': <Object?>[],
      });
      File(cookiesPath).writeAsStringSync('{"schemaVersion":1,"cookies":"oops"}');

      final opened = await openStore(store: store);
      checkPublish = true;
      opened.saveFromResponse('https://example.com/', <String>[
        'a=1; Path=/; Max-Age=3600',
      ]);
      await opened.flush();

      expect(backupExistedAtPublish, isTrue); // 先发布，后清理
      expect(File(backupPath).existsSync(), isFalse);
      expect(
        storedCookies().map((r) => r['name']).toSet(),
        <Object?>{'token', 'a'},
      );
    });
  });

  group('PersistableCookieStore', () {
    test('FileCookieStore 实现 PersistableCookieStore，经接口 flush 后落盘', () async {
      final store = await openStore();
      expect(store, isA<PersistableCookieStore>());
      final PersistableCookieStore persistable = store;

      persistable.saveFromResponse(
        'https://example.com/',
        <String>['p=1; Path=/; Max-Age=3600'],
      );
      await persistable.flush();
      expect(storedCookies().single['name'], 'p');

      final reopened = await openStore();
      expect(reopened.getCookieHeader('https://example.com/'), 'p=1');
    });
  });
}
