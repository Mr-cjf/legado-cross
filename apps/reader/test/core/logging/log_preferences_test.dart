import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/logging/log_preferences.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';

void main() {
  late Directory supportDir;
  late Directory logsDir;
  late File preferencesFile;

  String joinPath(String base, String child) =>
      '$base${Platform.pathSeparator}$child';

  setUp(() async {
    supportDir = await Directory.systemTemp.createTemp('legado_log_prefs_');
    logsDir = Directory(joinPath(supportDir.path, 'logs'));
    preferencesFile = File(joinPath(logsDir.path, 'preferences.json'));
  });

  tearDown(() async {
    if (await supportDir.exists()) {
      await supportDir.delete(recursive: true);
    }
  });

  LogPreferences newPrefs({AtomicStoreHooks? hooks}) =>
      LogPreferences(supportDir: supportDir, hooks: hooks);

  AtomicStoreHooks failingWriteHooks() => AtomicStoreHooks(
    writeFile: (file, contents) async {
      throw FileSystemException('注入写失败', file.path);
    },
  );

  Future<void> writeRaw(String contents) async {
    if (!await logsDir.exists()) {
      await logsDir.create(recursive: true);
    }
    await preferencesFile.writeAsString(contents, flush: true);
  }

  Map<String, Object?> readPrefsJson() =>
      jsonDecode(preferencesFile.readAsStringSync()) as Map<String, Object?>;

  List<String> logDirNames() => logsDir
      .listSync()
      .map((entity) => entity.path.split(Platform.pathSeparator).last)
      .toList(growable: false);

  group('默认 OFF', () {
    test('新实例默认 OFF，load 不创建目录也不写文件', () async {
      final prefs = newPrefs();

      expect(prefs.recording, isFalse);
      expect(prefs.preferencesPath, preferencesFile.path);
      expect(prefs.backupPath, '${preferencesFile.path}.bak');

      expect(await prefs.load(), isFalse);
      expect(prefs.recording, isFalse);
      expect(await logsDir.exists(), isFalse);
      expect(await preferencesFile.exists(), isFalse);
    });

    test('logs 目录存在但偏好文件缺失时 load 为 OFF 且不写入', () async {
      await logsDir.create(recursive: true);
      final prefs = newPrefs();

      expect(await prefs.load(), isFalse);
      expect(prefs.recording, isFalse);
      expect(await preferencesFile.exists(), isFalse);
      expect(logDirNames(), isEmpty);
    });

    test('支持目录路径带尾分隔符时仍指向 logs/preferences.json', () {
      final withSeparator = LogPreferences(
        supportDir: Directory(
          '${supportDir.path}${Platform.pathSeparator}',
        ),
      );

      expect(
        withSeparator.preferencesPath.endsWith(
          '${Platform.pathSeparator}logs${Platform.pathSeparator}preferences.json',
        ),
        isTrue,
      );
      expect(
        withSeparator.preferencesPath.contains(
          '${Platform.pathSeparator}${Platform.pathSeparator}',
        ),
        isFalse,
      );
    });
  });

  group('持久化与重启恢复', () {
    test('setRecording(true) 持久化成功才生效，文件仅含契约两键', () async {
      final prefs = newPrefs();
      expect(await prefs.load(), isFalse);

      expect(await prefs.setRecording(true), isTrue);
      expect(prefs.recording, isTrue);
      expect(await preferencesFile.exists(), isTrue);

      final text = preferencesFile.readAsStringSync();
      expect(text.startsWith('\uFEFF'), isFalse); // UTF-8 无 BOM
      final json = jsonDecode(text) as Map<String, Object?>;
      expect(json, <String, Object?>{
        'schemaVersion': 1,
        'diagnosticsEnabled': true,
      });
      expect(json.keys.toSet(), <String>{
        'schemaVersion',
        'diagnosticsEnabled',
      });
      // 授权共用：不存在单独的异常/崩溃落盘开关。
      expect(json.containsKey('crashEnabled'), isFalse);
      expect(json.containsKey('exceptionEnabled'), isFalse);

      final names = logDirNames();
      expect(names.where((name) => name.endsWith('.tmp')), isEmpty);
      expect(names, contains('preferences.json'));
      expect(names.where((name) => name.endsWith('.jsonl')), isEmpty);
    });

    test('重启（新实例）恢复 ON，再关闭后新实例恢复 OFF', () async {
      final first = newPrefs();
      expect(await first.load(), isFalse);
      expect(await first.setRecording(true), isTrue);

      final second = newPrefs();
      expect(second.recording, isFalse); // 未 load 前仍是默认 OFF
      expect(await second.load(), isTrue);
      expect(second.recording, isTrue);

      expect(await second.setRecording(false), isTrue);
      expect(second.recording, isFalse);

      final third = newPrefs();
      expect(await third.load(), isFalse);
      expect(third.recording, isFalse);
    });

    test('首次写入不产生备份；覆盖写把上一版有效主文件轮转为备份', () async {
      final prefs = newPrefs();

      expect(await prefs.setRecording(true), isTrue);
      expect(File(prefs.backupPath).existsSync(), isFalse);

      expect(await prefs.setRecording(false), isTrue);
      expect(readPrefsJson()['diagnosticsEnabled'], isFalse);
      final backup =
          jsonDecode(File(prefs.backupPath).readAsStringSync())
              as Map<String, Object?>;
      expect(backup, <String, Object?>{
        'schemaVersion': 1,
        'diagnosticsEnabled': true,
      });
    });
  });

  group('损坏兜底', () {
    final corruptCases = <String, String>{
      '非法 JSON': '{oops',
      '空文件': '',
      '顶层为数组': '[true]',
      '顶层为字符串': '"on"',
      '顶层为数字': '1',
      '顶层为 null': 'null',
      '空对象': '{}',
      '缺 schemaVersion': '{"diagnosticsEnabled":true}',
      '缺 diagnosticsEnabled': '{"schemaVersion":1}',
      'schemaVersion 未知': '{"schemaVersion":2,"diagnosticsEnabled":true}',
      'schemaVersion 非整数': '{"schemaVersion":"1","diagnosticsEnabled":true}',
      'schemaVersion 为浮点': '{"schemaVersion":1.0,"diagnosticsEnabled":true}',
      'diagnosticsEnabled 为字符串':
          '{"schemaVersion":1,"diagnosticsEnabled":"true"}',
      'diagnosticsEnabled 为数字': '{"schemaVersion":1,"diagnosticsEnabled":1}',
      'diagnosticsEnabled 为 null':
          '{"schemaVersion":1,"diagnosticsEnabled":null}',
    };

    for (final entry in corruptCases.entries) {
      test('${entry.key}：按 OFF 处理、不崩溃、不覆盖原文件', () async {
        await writeRaw(entry.value);
        final before = preferencesFile.readAsBytesSync();
        final prefs = newPrefs();

        expect(await prefs.load(), isFalse);
        expect(prefs.recording, isFalse);
        expect(preferencesFile.readAsBytesSync(), before);
        expect(await File(prefs.backupPath).exists(), isFalse);
        expect(
          logDirNames().where((name) => name.endsWith('.jsonl')),
          isEmpty,
        );
      });
    }

    test('已为 ON 的实例重新 load 损坏文件后回到 OFF', () async {
      final prefs = newPrefs();
      expect(await prefs.setRecording(true), isTrue);
      expect(prefs.recording, isTrue);

      await writeRaw('{"schemaVersion":2,"diagnosticsEnabled":true}');

      expect(await prefs.load(), isFalse);
      expect(prefs.recording, isFalse);
    });

    test('主文件损坏但存在有效备份时沿用 AtomicJsonStore 备份回退', () async {
      final prefs = newPrefs();
      expect(await prefs.setRecording(true), isTrue);
      expect(await prefs.setRecording(false), isTrue); // 备份为 true，主为 false
      await preferencesFile.writeAsString('{broken', flush: true);

      final restarted = newPrefs();
      expect(await restarted.load(), isTrue);
      expect(restarted.recording, isTrue);
    });

    test('未知 schemaVersion 即使存在有效备份也按 OFF（不回退备份）', () async {
      final prefs = newPrefs();
      expect(await prefs.setRecording(true), isTrue);
      expect(await prefs.setRecording(false), isTrue); // 备份为 true
      await preferencesFile.writeAsString(
        '{"schemaVersion":2,"diagnosticsEnabled":true}',
        flush: true,
      );

      final restarted = newPrefs();
      expect(await restarted.load(), isFalse);
      expect(restarted.recording, isFalse);
    });
  });

  group('写失败', () {
    test('开启写盘失败：返回 false，状态保持 OFF，不产生偏好文件', () async {
      final prefs = newPrefs(hooks: failingWriteHooks());

      expect(await prefs.load(), isFalse);
      expect(await prefs.setRecording(true), isFalse);
      expect(prefs.recording, isFalse);
      expect(await preferencesFile.exists(), isFalse);
    });

    test('开启替换（rename）失败：返回 false，状态保持 OFF，无临时文件残留', () async {
      final prefs = newPrefs(
        hooks: AtomicStoreHooks(
          renameFile: (source, target) async {
            throw FileSystemException('注入替换失败', target.path);
          },
        ),
      );

      expect(await prefs.setRecording(true), isFalse);
      expect(prefs.recording, isFalse);
      expect(await preferencesFile.exists(), isFalse);
      if (await logsDir.exists()) {
        expect(logDirNames().where((name) => name.endsWith('.tmp')), isEmpty);
      }
    });

    test('关闭写盘失败：返回 false，状态保持 ON，磁盘仍为 ON', () async {
      final ok = newPrefs();
      expect(await ok.setRecording(true), isTrue);

      final failing = newPrefs(hooks: failingWriteHooks());
      expect(await failing.load(), isTrue);
      expect(failing.recording, isTrue);

      expect(await failing.setRecording(false), isFalse);
      expect(failing.recording, isTrue);
      expect(readPrefsJson()['diagnosticsEnabled'], isTrue);
    });

    test('写失败后新实例可正常读取并重新写入', () async {
      final failing = newPrefs(hooks: failingWriteHooks());
      expect(await failing.setRecording(true), isFalse);

      final ok = newPrefs();
      expect(await ok.load(), isFalse);
      expect(await ok.setRecording(true), isTrue);
      expect(ok.recording, isTrue);

      final restarted = newPrefs();
      expect(await restarted.load(), isTrue);
      expect(restarted.recording, isTrue);
    });
  });

  group('幂等', () {
    test('重复 setRecording(true) 结果一致，文件保持单一 true 偏好', () async {
      final prefs = newPrefs();

      expect(await prefs.setRecording(true), isTrue);
      expect(await prefs.setRecording(true), isTrue);
      expect(await prefs.setRecording(true), isTrue);

      expect(prefs.recording, isTrue);
      expect(readPrefsJson(), <String, Object?>{
        'schemaVersion': 1,
        'diagnosticsEnabled': true,
      });

      final restarted = newPrefs();
      expect(await restarted.load(), isTrue);
      expect(readPrefsJson(), <String, Object?>{
        'schemaVersion': 1,
        'diagnosticsEnabled': true,
      });
    });

    test('重复 setRecording(false) 结果一致，重启仍为 OFF', () async {
      final prefs = newPrefs();

      expect(await prefs.setRecording(false), isTrue);
      expect(await prefs.setRecording(false), isTrue);

      expect(prefs.recording, isFalse);
      expect(readPrefsJson(), <String, Object?>{
        'schemaVersion': 1,
        'diagnosticsEnabled': false,
      });

      final restarted = newPrefs();
      expect(await restarted.load(), isFalse);
      expect(restarted.recording, isFalse);
    });

    test('重复 load 结果一致且不修改文件', () async {
      final prefs = newPrefs();
      expect(await prefs.setRecording(true), isTrue);
      final before = preferencesFile.readAsBytesSync();

      final reloaded = newPrefs();
      expect(await reloaded.load(), isTrue);
      expect(await reloaded.load(), isTrue);
      expect(reloaded.recording, isTrue);
      expect(preferencesFile.readAsBytesSync(), before);
    });
  });

  group('关闭只停新增、不清空历史', () {
    test('关闭后已有事件文件与内容原样保留，仅偏好变为 false', () async {
      final prefs = newPrefs();
      expect(await prefs.load(), isFalse);
      expect(await prefs.setRecording(true), isTrue);

      final appLog = File(
        joinPath(logsDir.path, 'app-20270102-083000-001.jsonl'),
      );
      final crashDir = Directory(joinPath(logsDir.path, 'crash'));
      await crashDir.create(recursive: true);
      final crashLog = File(
        joinPath(crashDir.path, 'crash-20270102-083001-001.jsonl'),
      );
      await appLog.writeAsString('{"code":"APP_STARTED"}\n', flush: true);
      await crashLog.writeAsString(
        '{"code":"UNHANDLED_ERROR"}\n',
        flush: true,
      );
      final appBytes = appLog.readAsBytesSync();
      final crashBytes = crashLog.readAsBytesSync();

      expect(await prefs.setRecording(false), isTrue);
      expect(prefs.recording, isFalse);

      expect(await appLog.exists(), isTrue);
      expect(await crashLog.exists(), isTrue);
      expect(appLog.readAsBytesSync(), appBytes);
      expect(crashLog.readAsBytesSync(), crashBytes);
      expect(readPrefsJson()['diagnosticsEnabled'], isFalse);

      // 重新开启：旧文件仍保留且内容不变。
      expect(await prefs.setRecording(true), isTrue);
      expect(await appLog.exists(), isTrue);
      expect(await crashLog.exists(), isTrue);
      expect(appLog.readAsBytesSync(), appBytes);
      expect(crashLog.readAsBytesSync(), crashBytes);
    });
  });

  group('父目录/偏好文件符号链接逃逸防护', () {
    Future<Directory> newOutside() async {
      final outside = await Directory.systemTemp.createTemp(
        'legado_log_prefs_outside_',
      );
      addTearDown(() async {
        try {
          await outside.delete(recursive: true);
        } on Object {
          // 忽略清理失败
        }
      });
      return outside;
    }

    test('logs 是符号链接：load 按 OFF，setRecording 返回 false 且不改外部文件', () async {
      final outside = await newOutside();
      final outsideLogs = Directory(joinPath(outside.path, 'logs'))
        ..createSync(recursive: true);
      final outsidePrefs = File(joinPath(outsideLogs.path, 'preferences.json'))
        ..writeAsStringSync(
          '{"schemaVersion":1,"diagnosticsEnabled":true}',
          flush: true,
        );
      try {
        Link(logsDir.path).createSync(outside.path, recursive: true);
      } on FileSystemException {
        markTestSkipped('当前平台无法创建符号链接');
        return;
      }

      final prefs = newPrefs();
      expect(await prefs.load(), isFalse);
      expect(prefs.recording, isFalse);
      expect(await prefs.setRecording(true), isFalse);
      expect(prefs.recording, isFalse);
      expect(await prefs.setRecording(false), isFalse);
      expect(prefs.recording, isFalse);
      // 链接目标中的偏好未被读取生效也未被改写。
      expect(
        outsidePrefs.readAsStringSync(),
        '{"schemaVersion":1,"diagnosticsEnabled":true}',
      );
      expect(
        outsideLogs
            .listSync()
            .map((e) => e.path.split(Platform.pathSeparator).last)
            .where((name) => name.endsWith('.tmp')),
        isEmpty,
      );
    });

    test('logs 不存在时不通过链接创建：写失败且外部目录无新文件', () async {
      final outside = await newOutside();
      try {
        Link(logsDir.path).createSync(outside.path, recursive: true);
      } on FileSystemException {
        markTestSkipped('当前平台无法创建符号链接');
        return;
      }
      final prefs = newPrefs();
      expect(await prefs.load(), isFalse);
      expect(await prefs.setRecording(true), isFalse);
      expect(outside.listSync(), isEmpty);
    });

    test('preferences.json 是符号链接：load 不读链接目标（按 OFF），写入返回 false', () async {
      logsDir.createSync(recursive: true);
      final outside = await newOutside();
      final target = File(joinPath(outside.path, 'target.json'))
        ..writeAsStringSync(
          '{"schemaVersion":1,"diagnosticsEnabled":true}',
          flush: true,
        );
      try {
        Link(preferencesFile.path).createSync(target.path);
      } on FileSystemException {
        markTestSkipped('当前平台无法创建符号链接');
        return;
      }
      final prefs = newPrefs();
      expect(await prefs.load(), isFalse);
      expect(prefs.recording, isFalse);
      expect(await prefs.setRecording(true), isFalse);
      expect(prefs.recording, isFalse);
      expect(
        target.readAsStringSync(),
        '{"schemaVersion":1,"diagnosticsEnabled":true}',
      );
      expect(
        FileSystemEntity.typeSync(preferencesFile.path, followLinks: false),
        FileSystemEntityType.link,
      );
    });
  });
}
