import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/logging_bootstrap.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/logging/log_preferences.dart';
import 'package:legado_cross/core/logging/rolling_log_sink.dart';

final DateTime fixedClock = DateTime.utc(2027, 1, 2, 8, 30, 0);
final RegExp appNamePattern = RegExp(r'^app-\d{8}-\d{6}-\d{3}\.jsonl$');
final RegExp crashNamePattern = RegExp(r'^crash-\d{8}-\d{6}-\d{3}\.jsonl$');

String joinPath(String base, String child) =>
    '$base${Platform.pathSeparator}$child';

String baseName(String path) {
  final normalized = path.replaceAll('\\', '/');
  return normalized.substring(normalized.lastIndexOf('/') + 1);
}

List<String> eventFileNames(Directory dir, RegExp pattern) {
  if (!dir.existsSync()) return <String>[];
  return dir
      .listSync()
      .whereType<File>()
      .map((f) => baseName(f.path))
      .where(pattern.hasMatch)
      .toList()
    ..sort();
}

List<String> allEventLines(Directory dir, RegExp pattern) {
  final result = <String>[];
  for (final name in eventFileNames(dir, pattern)) {
    final text = File(joinPath(dir.path, name)).readAsStringSync();
    for (final line in text.split('\n')) {
      if (line.trim().isEmpty) continue;
      result.add(line);
    }
  }
  return result;
}

List<Map<String, Object?>> parsedEvents(Directory dir, RegExp pattern) {
  return allEventLines(dir, pattern)
      .map((line) => jsonDecode(line) as Map<String, Object?>)
      .toList();
}

LogEvent unhandledAt(
  int secondOffset, {
  LogLevel level = LogLevel.error,
}) => LogEvent.unhandledError(
  level: level,
  errorCategory: LogErrorCategory.unknown,
  timestamp: fixedClock.add(Duration(seconds: secondOffset)),
);

LogEvent bootFailedAt(int secondOffset) => LogEvent.bootFailed(
  level: LogLevel.error,
  errorCategory: LogErrorCategory.storage,
  timestamp: fixedClock.add(Duration(seconds: secondOffset)),
);

LogEvent appStartedAt(int secondOffset) => LogEvent.appStarted(
  timestamp: fixedClock.add(Duration(seconds: secondOffset)),
);

LogEvent httpCompletedAt(int secondOffset) => LogEvent.httpCompleted(
  level: LogLevel.info,
  requestId: 'r-7k2m9x4q',
  statusCode: 200,
  durationMs: 12,
  timestamp: fixedClock.add(Duration(seconds: secondOffset)),
);

void main() {
  late Directory supportDir;
  late Directory logsDir;
  late Directory crashDir;
  late File preferencesFile;

  setUp(() async {
    supportDir = await Directory.systemTemp.createTemp(
      'logging_bootstrap_test_',
    );
    logsDir = Directory(joinPath(supportDir.path, 'logs'));
    crashDir = Directory(joinPath(logsDir.path, 'crash'));
    preferencesFile = File(joinPath(logsDir.path, 'preferences.json'));
  });

  tearDown(() async {
    try {
      await supportDir.delete(recursive: true);
    } on Object {
      // 忽略清理失败
    }
  });

  LoggingBootstrap newBootstrap({
    int preBootstrapCapacity = defaultPreBootstrapCapacity,
  }) {
    final bootstrap = LoggingBootstrap(
      supportDirProvider: () async => supportDir,
      clock: () => fixedClock,
      preBootstrapCapacity: preBootstrapCapacity,
    );
    addTearDown(bootstrap.close);
    return bootstrap;
  }

  Future<void> writePreferences(bool enabled) async {
    final prefs = LogPreferences(supportDir: supportDir);
    expect(await prefs.setRecording(enabled), isTrue);
  }

  Future<void> writeRawPreferences(String contents) async {
    if (!await logsDir.exists()) {
      await logsDir.create(recursive: true);
    }
    await preferencesFile.writeAsString(contents, flush: true);
  }

  group('授权 OFF / 缺失 / 损坏（不创建 sink、不产生事件文件）', () {
    test('授权缺失：按 OFF 处理，不创建 sink、不产生事件文件、不写偏好', () async {
      final bootstrap = newBootstrap();
      bootstrap.emit(unhandledAt(0));
      bootstrap.emit(bootFailedAt(1));
      expect(bootstrap.pendingPreBootstrapCount, 2);

      expect(await bootstrap.start(), isFalse);
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.sink, isNull);
      expect(bootstrap.logDirectory, isNull);
      expect(bootstrap.crashDirectory, isNull);
      expect(bootstrap.pendingPreBootstrapCount, 0);

      // OFF 后的事件全部丢弃（不缓存、不转发）。
      bootstrap.emit(appStartedAt(2));
      bootstrap.emit(unhandledAt(3));
      expect(bootstrap.pendingPreBootstrapCount, 0);
      await bootstrap.flush();
      await bootstrap.close();

      expect(await logsDir.exists(), isFalse);
      expect(eventFileNames(logsDir, appNamePattern), isEmpty);
      expect(eventFileNames(crashDir, crashNamePattern), isEmpty);
    });

    test('授权显式 OFF：不创建 sink、不产生事件文件、不改写偏好', () async {
      await writePreferences(false);
      final before = await preferencesFile.readAsString();
      final bootstrap = newBootstrap();
      bootstrap.emit(unhandledAt(0));

      expect(await bootstrap.start(), isFalse);
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.sink, isNull);
      expect(bootstrap.pendingPreBootstrapCount, 0);

      bootstrap.emit(unhandledAt(1));
      bootstrap.emit(appStartedAt(1));
      await bootstrap.flush();
      await bootstrap.close();

      expect(eventFileNames(logsDir, appNamePattern), isEmpty);
      expect(eventFileNames(crashDir, crashNamePattern), isEmpty);
      expect(await preferencesFile.readAsString(), before);
    });

    test('授权文件损坏（非法 JSON）：按 OFF 处理、不崩溃、不覆盖损坏文件', () async {
      const corrupt = '{not-json';
      await writeRawPreferences(corrupt);
      final bootstrap = newBootstrap();
      bootstrap.emit(unhandledAt(0));
      bootstrap.emit(bootFailedAt(1));

      expect(await bootstrap.start(), isFalse);
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.sink, isNull);
      expect(bootstrap.pendingPreBootstrapCount, 0);

      bootstrap.emit(unhandledAt(2));
      await bootstrap.flush();
      await bootstrap.close();

      expect(eventFileNames(logsDir, appNamePattern), isEmpty);
      expect(eventFileNames(crashDir, crashNamePattern), isEmpty);
      expect(await preferencesFile.readAsString(), corrupt);
    });

    test('授权字段类型非法或未知 schemaVersion：按 OFF 处理、不覆盖原文件', () async {
      for (final raw in <String>[
        '{"schemaVersion":1,"diagnosticsEnabled":"true"}',
        '{"schemaVersion":2,"diagnosticsEnabled":true}',
        '{"schemaVersion":1}',
        '[]',
      ]) {
        await writeRawPreferences(raw);
        final bootstrap = newBootstrap();
        bootstrap.emit(unhandledAt(0));

        expect(await bootstrap.start(), isFalse, reason: raw);
        expect(bootstrap.isEnabled, isFalse, reason: raw);
        expect(bootstrap.sink, isNull, reason: raw);
        expect(bootstrap.pendingPreBootstrapCount, 0, reason: raw);

        bootstrap.emit(unhandledAt(1));
        await bootstrap.flush();
        await bootstrap.close();

        expect(eventFileNames(logsDir, appNamePattern), isEmpty, reason: raw);
        expect(eventFileNames(crashDir, crashNamePattern), isEmpty, reason: raw);
        expect(await preferencesFile.readAsString(), raw, reason: raw);
      }
    });

    test('supportDir 不可用（目录获取失败）：按 OFF 行为运行、不抛错、不建 sink', () async {
      final bootstrap = LoggingBootstrap(
        supportDirProvider: () async =>
            throw const FileSystemException('unavailable'),
        clock: () => fixedClock,
      );
      addTearDown(bootstrap.close);
      bootstrap.emit(unhandledAt(0));
      expect(bootstrap.pendingPreBootstrapCount, 1);

      expect(await bootstrap.start(), isFalse);
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.sink, isNull);
      expect(bootstrap.pendingPreBootstrapCount, 0);

      bootstrap.emit(unhandledAt(1));
      await bootstrap.flush();
      await bootstrap.close();
      expect(await logsDir.exists(), isFalse);
    });
  });

  group('授权 ON：sink 构建与落盘', () {
    test('构建 RollingLogSink 与 PipelineLogger：目录为 <supportDir>/logs 与 logs/crash', () async {
      await writePreferences(true);
      final bootstrap = newBootstrap();

      expect(await bootstrap.start(), isTrue);
      expect(bootstrap.isEnabled, isTrue);
      expect(bootstrap.isClosed, isFalse);
      expect(bootstrap.sink, isA<RollingLogSink>());
      expect(bootstrap.logDirectory?.path, logsDir.path);
      expect(bootstrap.crashDirectory?.path, crashDir.path);

      bootstrap.emit(appStartedAt(0));
      bootstrap.emit(httpCompletedAt(0));
      bootstrap.emit(unhandledAt(0));
      await bootstrap.flush();
      await bootstrap.close();

      expect(eventFileNames(logsDir, appNamePattern), [
        'app-20270102-083000-001.jsonl',
      ]);
      expect(eventFileNames(crashDir, crashNamePattern), [
        'crash-20270102-083000-001.jsonl',
      ]);
      final appEvents = parsedEvents(logsDir, appNamePattern);
      expect(
        appEvents.map((e) => e['code']).toList(),
        ['APP_STARTED', 'HTTP_COMPLETED'],
      );
      final crashEvents = parsedEvents(crashDir, crashNamePattern);
      expect(
        crashEvents.map((e) => e['code']).toList(),
        ['UNHANDLED_ERROR'],
      );
      // 偏好保持 ON，未被引导流程改写。
      final json =
          jsonDecode(await preferencesFile.readAsString())
              as Map<String, Object?>;
      expect(json['diagnosticsEnabled'], isTrue);
    });

    test('首帧前只缓存 UNHANDLED_ERROR / BOOT_FAILED，其它事件忽略；ON 回放仅这两类', () async {
      await writePreferences(true);
      final bootstrap = newBootstrap();
      bootstrap.emit(appStartedAt(0));
      bootstrap.emit(httpCompletedAt(0));
      bootstrap.emit(unhandledAt(1));
      bootstrap.emit(bootFailedAt(2));
      expect(bootstrap.pendingPreBootstrapCount, 2);

      expect(await bootstrap.start(), isTrue);
      expect(bootstrap.pendingPreBootstrapCount, 0);
      await bootstrap.flush();
      await bootstrap.close();

      expect(eventFileNames(logsDir, appNamePattern), isEmpty);
      final crashEvents = parsedEvents(crashDir, crashNamePattern);
      expect(
        crashEvents.map((e) => e['code']).toList(),
        ['UNHANDLED_ERROR', 'BOOT_FAILED'],
      );
    });

    test('ON 按到达顺序回放早期缓存到 crash/，之后新事件追加在后', () async {
      await writePreferences(true);
      final bootstrap = newBootstrap();
      bootstrap.emit(unhandledAt(0));
      bootstrap.emit(appStartedAt(0));
      bootstrap.emit(bootFailedAt(1));
      bootstrap.emit(unhandledAt(2, level: LogLevel.fatal));
      bootstrap.emit(httpCompletedAt(2));
      expect(bootstrap.pendingPreBootstrapCount, 3);

      expect(await bootstrap.start(), isTrue);
      expect(bootstrap.pendingPreBootstrapCount, 0);
      bootstrap.emit(unhandledAt(3));
      await bootstrap.flush();
      await bootstrap.close();

      final crashEvents = parsedEvents(crashDir, crashNamePattern);
      expect(
        crashEvents.map((e) => e['timestamp']).toList(),
        [
          '2027-01-02T08:30:00.000Z',
          '2027-01-02T08:30:01.000Z',
          '2027-01-02T08:30:02.000Z',
          '2027-01-02T08:30:03.000Z',
        ],
      );
      expect(
        crashEvents.map((e) => e['code']).toList(),
        [
          'UNHANDLED_ERROR',
          'BOOT_FAILED',
          'UNHANDLED_ERROR',
          'UNHANDLED_ERROR',
        ],
      );
      expect(eventFileNames(logsDir, appNamePattern), isEmpty);
    });
  });

  group('早期缓存：回放与清空', () {
    test('OFF 清空早期缓存且不落盘，之后事件不缓存不转发', () async {
      await writePreferences(false);
      final bootstrap = newBootstrap();
      bootstrap.emit(unhandledAt(0));
      bootstrap.emit(bootFailedAt(1));
      expect(bootstrap.pendingPreBootstrapCount, 2);

      expect(await bootstrap.start(), isFalse);
      expect(bootstrap.pendingPreBootstrapCount, 0);
      bootstrap.emit(unhandledAt(2));
      expect(bootstrap.pendingPreBootstrapCount, 0);
      await bootstrap.flush();
      await bootstrap.close();

      expect(eventFileNames(logsDir, appNamePattern), isEmpty);
      expect(eventFileNames(crashDir, crashNamePattern), isEmpty);
    });

    test('早期缓存上限 64：满则弃最旧、累计 droppedPreBootstrap，ON 回放保留最后 64 条', () async {
      await writePreferences(true);
      final bootstrap = newBootstrap();
      for (var i = 0; i < 66; i++) {
        bootstrap.emit(unhandledAt(i));
      }
      expect(bootstrap.pendingPreBootstrapCount, 64);
      expect(bootstrap.droppedPreBootstrap, 2);

      expect(await bootstrap.start(), isTrue);
      await bootstrap.flush();
      await bootstrap.close();

      final crashEvents = parsedEvents(crashDir, crashNamePattern);
      expect(crashEvents.length, 64);
      expect(crashEvents.first['timestamp'], '2027-01-02T08:30:02.000Z');
      expect(crashEvents.last['timestamp'], '2027-01-02T08:31:05.000Z');
      // 丢弃计数在回放后仍保留（导出 counts 可观测）。
      expect(bootstrap.droppedPreBootstrap, 2);
    });

    test('OFF 时溢出同样累计 droppedPreBootstrap，且清空缓存', () async {
      final bootstrap = newBootstrap();
      for (var i = 0; i < 66; i++) {
        bootstrap.emit(unhandledAt(i));
      }
      expect(bootstrap.pendingPreBootstrapCount, 64);
      expect(bootstrap.droppedPreBootstrap, 2);

      expect(await bootstrap.start(), isFalse);
      expect(bootstrap.pendingPreBootstrapCount, 0);
      expect(bootstrap.droppedPreBootstrap, 2);
      await bootstrap.close();
      expect(eventFileNames(crashDir, crashNamePattern), isEmpty);
    });

    test('可注入较小的早期缓存上限', () async {
      await writePreferences(true);
      final bootstrap = newBootstrap(preBootstrapCapacity: 2);
      bootstrap.emit(unhandledAt(0));
      bootstrap.emit(bootFailedAt(1));
      bootstrap.emit(unhandledAt(2));
      expect(bootstrap.pendingPreBootstrapCount, 2);
      expect(bootstrap.droppedPreBootstrap, 1);

      expect(await bootstrap.start(), isTrue);
      await bootstrap.flush();
      await bootstrap.close();

      final crashEvents = parsedEvents(crashDir, crashNamePattern);
      expect(
        crashEvents.map((e) => e['timestamp']).toList(),
        ['2027-01-02T08:30:01.000Z', '2027-01-02T08:30:02.000Z'],
      );
    });
  });

  group('生命周期：flush / close / 幂等', () {
    test('start 幂等：重复/并发调用只构建一次 sink、只回放一次', () async {
      await writePreferences(true);
      final bootstrap = newBootstrap();
      bootstrap.emit(unhandledAt(0));
      bootstrap.emit(bootFailedAt(1));

      final results = await Future.wait([
        bootstrap.start(),
        bootstrap.start(),
      ]);
      expect(results, [true, true]);
      final sink = bootstrap.sink;
      expect(sink, isNotNull);
      expect(await bootstrap.start(), isTrue);
      expect(identical(bootstrap.sink, sink), isTrue);
      expect(bootstrap.pendingPreBootstrapCount, 0);

      await bootstrap.flush();
      await bootstrap.close();

      final crashEvents = parsedEvents(crashDir, crashNamePattern);
      expect(crashEvents.length, 2);
    });

    test('flush 将已入队事件落盘', () async {
      await writePreferences(true);
      final bootstrap = newBootstrap();
      expect(await bootstrap.start(), isTrue);
      bootstrap.emit(appStartedAt(0));
      await bootstrap.flush();

      final lines = allEventLines(logsDir, appNamePattern);
      expect(lines.length, 1);
      expect(
        (jsonDecode(lines.single) as Map<String, Object?>)['code'],
        'APP_STARTED',
      );
      await bootstrap.close();
    });

    test('close 排空并关闭 sink（幂等）；关闭后 emit 被忽略', () async {
      await writePreferences(true);
      final bootstrap = newBootstrap();
      expect(await bootstrap.start(), isTrue);
      final sink = bootstrap.sink!;
      bootstrap.emit(appStartedAt(0));

      // 不显式 flush，直接 close 由 sink 排空。
      await bootstrap.close();
      expect(bootstrap.isClosed, isTrue);
      expect(sink.isClosed, isTrue);
      expect(eventFileNames(logsDir, appNamePattern), [
        'app-20270102-083000-001.jsonl',
      ]);
      expect(allEventLines(logsDir, appNamePattern).length, 1);

      // 关闭后 emit 被忽略，不产生新事件文件/新行。
      bootstrap.emit(appStartedAt(1));
      bootstrap.emit(unhandledAt(2));
      await bootstrap.flush();
      await bootstrap.close();
      expect(await bootstrap.start(), isFalse);
      expect(allEventLines(logsDir, appNamePattern).length, 1);
      expect(eventFileNames(crashDir, crashNamePattern), isEmpty);
    });

    test('未 start 即 close：清空早期缓存，之后 start 返回 false 且不建 sink', () async {
      await writePreferences(true);
      final bootstrap = newBootstrap();
      bootstrap.emit(unhandledAt(0));
      expect(bootstrap.pendingPreBootstrapCount, 1);

      await bootstrap.close();
      expect(bootstrap.isClosed, isTrue);
      expect(bootstrap.pendingPreBootstrapCount, 0);
      expect(await bootstrap.start(), isFalse);
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.sink, isNull);

      bootstrap.emit(unhandledAt(1));
      await bootstrap.flush();
      expect(eventFileNames(logsDir, appNamePattern), isEmpty);
      expect(eventFileNames(crashDir, crashNamePattern), isEmpty);
    });

    test('未启动或 OFF 时 flush/close 不抛错、无副作用', () async {
      final idle = newBootstrap();
      await idle.flush();
      await idle.close();
      await idle.close();

      await writePreferences(false);
      final off = newBootstrap();
      expect(await off.start(), isFalse);
      await off.flush();
      await off.close();
      expect(eventFileNames(logsDir, appNamePattern), isEmpty);
      expect(eventFileNames(crashDir, crashNamePattern), isEmpty);
    });
  });

  group('会话中动态启停（setEnabled）：与持久化授权一致', () {
    test('OFF 启动后开启：按持久化 ON 立即构建 sink 并持续落盘，重复开启幂等', () async {
      final bootstrap = newBootstrap();
      expect(await bootstrap.start(), isFalse);
      bootstrap.emit(appStartedAt(0));
      await bootstrap.flush();
      expect(eventFileNames(logsDir, appNamePattern), isEmpty);
      expect(eventFileNames(crashDir, crashNamePattern), isEmpty);

      // 页面开关先持久化授权，再通知引导实例启停。
      expect(
        await LogPreferences(supportDir: supportDir).setRecording(true),
        isTrue,
      );
      expect(await bootstrap.setEnabled(true), isTrue);
      expect(bootstrap.isEnabled, isTrue);
      final sink = bootstrap.sink;
      expect(sink, isA<RollingLogSink>());
      expect(bootstrap.logDirectory?.path, logsDir.path);
      expect(bootstrap.crashDirectory?.path, crashDir.path);

      // 重复开启幂等：不重复构建 sink。
      expect(await bootstrap.setEnabled(true), isTrue);
      expect(identical(bootstrap.sink, sink), isTrue);

      bootstrap.emit(appStartedAt(1));
      bootstrap.emit(httpCompletedAt(1));
      bootstrap.emit(unhandledAt(2));
      await bootstrap.flush();

      expect(eventFileNames(logsDir, appNamePattern), [
        'app-20270102-083000-001.jsonl',
      ]);
      expect(eventFileNames(crashDir, crashNamePattern), [
        'crash-20270102-083000-001.jsonl',
      ]);
      expect(
        parsedEvents(logsDir, appNamePattern).map((e) => e['code']).toList(),
        ['APP_STARTED', 'HTTP_COMPLETED'],
      );
      expect(
        parsedEvents(crashDir, crashNamePattern).map((e) => e['code']).toList(),
        ['UNHANDLED_ERROR'],
      );
      await bootstrap.close();
    });

    test('开启后关闭：立即停止新增、flush/close sink，已有事件文件保留且偏好不变', () async {
      await writePreferences(true);
      final bootstrap = newBootstrap();
      expect(await bootstrap.start(), isTrue);
      bootstrap.emit(appStartedAt(0));
      bootstrap.emit(unhandledAt(1));
      await bootstrap.flush();
      final sink = bootstrap.sink!;
      const appName = 'app-20270102-083000-001.jsonl';
      const crashName = 'crash-20270102-083000-001.jsonl';
      final appBefore = await File(
        joinPath(logsDir.path, appName),
      ).readAsString();
      final crashBefore = await File(
        joinPath(crashDir.path, crashName),
      ).readAsString();

      expect(await bootstrap.setEnabled(false), isFalse); // 返回启停后的 isEnabled
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.isClosed, isFalse);
      expect(sink.isClosed, isTrue);
      expect(bootstrap.sink, isNull);
      expect(bootstrap.logDirectory, isNull);
      expect(bootstrap.crashDirectory, isNull);

      // 关闭后 emit 不再新增（普通与异常事件都不落盘）；重复关闭幂等。
      bootstrap.emit(appStartedAt(2));
      bootstrap.emit(httpCompletedAt(2));
      bootstrap.emit(unhandledAt(3));
      await bootstrap.flush();
      expect(await bootstrap.setEnabled(false), isFalse);
      await bootstrap.close();

      expect(eventFileNames(logsDir, appNamePattern), [appName]);
      expect(eventFileNames(crashDir, crashNamePattern), [crashName]);
      expect(
        await File(joinPath(logsDir.path, appName)).readAsString(),
        appBefore,
      );
      expect(
        await File(joinPath(crashDir.path, crashName)).readAsString(),
        crashBefore,
      );
      // setEnabled 自身不写偏好：授权仍为 ON。
      final json =
          jsonDecode(await preferencesFile.readAsString())
              as Map<String, Object?>;
      expect(json['diagnosticsEnabled'], isTrue);
    });

    test('关闭后再次开启：构建新 sink 并追加新文件，历史文件保留', () async {
      await writePreferences(true);
      final bootstrap = newBootstrap();
      expect(await bootstrap.start(), isTrue);
      bootstrap.emit(appStartedAt(0));
      await bootstrap.flush();
      final firstSink = bootstrap.sink!;

      await bootstrap.setEnabled(false);
      expect(bootstrap.isEnabled, isFalse);
      bootstrap.emit(appStartedAt(1)); // 已停止：丢弃
      expect(await bootstrap.setEnabled(true), isTrue);
      final secondSink = bootstrap.sink!;
      expect(identical(secondSink, firstSink), isFalse);
      bootstrap.emit(appStartedAt(2));
      await bootstrap.flush();
      await bootstrap.close();

      expect(eventFileNames(logsDir, appNamePattern), [
        'app-20270102-083000-001.jsonl',
        'app-20270102-083000-002.jsonl',
      ]);
      final first =
          jsonDecode(
                File(
                  joinPath(logsDir.path, 'app-20270102-083000-001.jsonl'),
                ).readAsStringSync(),
              )
              as Map<String, Object?>;
      expect(first['timestamp'], '2027-01-02T08:30:00.000Z');
      final second =
          jsonDecode(
                File(
                  joinPath(logsDir.path, 'app-20270102-083000-002.jsonl'),
                ).readAsStringSync(),
              )
              as Map<String, Object?>;
      expect(second['timestamp'], '2027-01-02T08:30:02.000Z');
    });

    test('未持久化授权时开启不生效：不创建 sink、不产生事件文件', () async {
      final bootstrap = newBootstrap();
      expect(await bootstrap.start(), isFalse);
      expect(await bootstrap.setEnabled(true), isFalse);
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.sink, isNull);

      bootstrap.emit(appStartedAt(0));
      await bootstrap.flush();
      await bootstrap.close();
      expect(await logsDir.exists(), isFalse);
    });

    test('未 start 时 setEnabled 忽略；close 为终态不可再开启', () async {
      final idle = newBootstrap();
      idle.emit(unhandledAt(0));
      expect(await idle.setEnabled(true), isFalse);
      expect(idle.isEnabled, isFalse);
      expect(idle.pendingPreBootstrapCount, 1);
      await idle.close();

      await writePreferences(true);
      final bootstrap = newBootstrap();
      expect(await bootstrap.start(), isTrue);
      await bootstrap.close();
      final sink = bootstrap.sink;
      expect(sink?.isClosed, isTrue);
      expect(await bootstrap.setEnabled(true), isFalse);
      expect(await bootstrap.setEnabled(false), isFalse);
      expect(bootstrap.isEnabled, isFalse);
      bootstrap.emit(appStartedAt(1));
      await bootstrap.flush();
      expect(eventFileNames(logsDir, appNamePattern), isEmpty);
    });

    test('start 在途时 setEnabled 串行执行：授权 ON 时最终只启用一次', () async {
      await writePreferences(true);
      final gate = Completer<void>();
      final bootstrap = LoggingBootstrap(
        supportDirProvider: () async {
          await gate.future;
          return supportDir;
        },
        clock: () => fixedClock,
      );
      addTearDown(bootstrap.close);
      final startFuture = bootstrap.start();
      final enableFuture = bootstrap.setEnabled(true);
      gate.complete();

      expect(await startFuture, isTrue);
      expect(await enableFuture, isTrue);
      expect(bootstrap.isEnabled, isTrue);
      expect(bootstrap.sink, isA<RollingLogSink>());
    });

    test('重启恢复：持久化 ON 时自动恢复落盘；持久化 OFF 时不启用且保留历史文件', () async {
      await writePreferences(true);
      final first = newBootstrap();
      expect(await first.start(), isTrue);
      first.emit(appStartedAt(0));
      await first.close();
      expect(eventFileNames(logsDir, appNamePattern), [
        'app-20270102-083000-001.jsonl',
      ]);

      final second = newBootstrap();
      expect(await second.start(), isTrue);
      expect(second.isEnabled, isTrue);
      second.emit(appStartedAt(1));
      await second.close();
      expect(eventFileNames(logsDir, appNamePattern), [
        'app-20270102-083000-001.jsonl',
        'app-20270102-083000-002.jsonl',
      ]);

      expect(
        await LogPreferences(supportDir: supportDir).setRecording(false),
        isTrue,
      );
      final third = newBootstrap();
      expect(await third.start(), isFalse);
      expect(third.sink, isNull);
      third.emit(appStartedAt(2));
      third.emit(unhandledAt(3));
      await third.flush();
      await third.close();

      // 重启后 OFF：不新增事件，但已有事件文件保留。
      expect(eventFileNames(logsDir, appNamePattern), [
        'app-20270102-083000-001.jsonl',
        'app-20270102-083000-002.jsonl',
      ]);
      expect(eventFileNames(crashDir, crashNamePattern), isEmpty);
    });
  });

  group('父目录符号链接逃逸防护（按 OFF 且不写外部）', () {
    /// 在 supportDir 之外建一个"外部"目录，并登记清理。
    Future<Directory> newOutside() async {
      final outside = await Directory.systemTemp.createTemp(
        'logging_bootstrap_outside_',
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

    test('logs 是符号链接：即使链接目标含 ON 偏好也不启用、不写外部', () async {
      final outside = await newOutside();
      final outsideLogs = Directory(joinPath(outside.path, 'logs'));
      await outsideLogs.create(recursive: true);
      final outsidePrefs = File(
        joinPath(outsideLogs.path, 'preferences.json'),
      );
      const rawPrefs = '{"schemaVersion":1,"diagnosticsEnabled":true}';
      await outsidePrefs.writeAsString(rawPrefs, flush: true);
      try {
        await Link(logsDir.path).create(outside.path, recursive: true);
      } on FileSystemException {
        markTestSkipped('当前平台无法创建符号链接');
        return;
      }

      final bootstrap = newBootstrap();
      bootstrap.emit(unhandledAt(0));
      expect(await bootstrap.start(), isFalse);
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.sink, isNull);
      expect(bootstrap.logDirectory, isNull);
      expect(bootstrap.crashDirectory, isNull);

      bootstrap.emit(unhandledAt(1));
      await bootstrap.flush();
      await bootstrap.close();

      expect(eventFileNames(outsideLogs, appNamePattern), isEmpty);
      expect(
        eventFileNames(
          Directory(joinPath(outsideLogs.path, 'crash')),
          crashNamePattern,
        ),
        isEmpty,
      );
      expect(await outsidePrefs.readAsString(), rawPrefs);
      // 链接本身保留，不被当成普通目录清掉。
      expect(
        await FileSystemEntity.type(logsDir.path, followLinks: false),
        FileSystemEntityType.link,
      );
    });

    test('logs/crash 是符号链接：不启用、不向外部 crash 写入且偏好保持 ON', () async {
      await writePreferences(true);
      final outside = await newOutside();
      try {
        await Link(crashDir.path).create(outside.path, recursive: true);
      } on FileSystemException {
        markTestSkipped('当前平台无法创建符号链接');
        return;
      }

      final bootstrap = newBootstrap();
      bootstrap.emit(unhandledAt(0));
      expect(await bootstrap.start(), isFalse);
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.sink, isNull);
      expect(bootstrap.logDirectory, isNull);
      expect(bootstrap.crashDirectory, isNull);

      bootstrap.emit(unhandledAt(1));
      await bootstrap.flush();
      await bootstrap.close();

      expect(eventFileNames(outside, crashNamePattern), isEmpty);
      expect(eventFileNames(logsDir, appNamePattern), isEmpty);
      final json =
          jsonDecode(await preferencesFile.readAsString())
              as Map<String, Object?>;
      expect(json['diagnosticsEnabled'], isTrue);
      expect(
        await FileSystemEntity.type(crashDir.path, followLinks: false),
        FileSystemEntityType.link,
      );
    });

    test('会话中开启：crash 是链接时 setEnabled(true) 返回 false，不写外部', () async {
      final outside = await newOutside();
      try {
        await Link(crashDir.path).create(outside.path, recursive: true);
      } on FileSystemException {
        markTestSkipped('当前平台无法创建符号链接');
        return;
      }
      final bootstrap = newBootstrap();
      expect(await bootstrap.start(), isFalse);
      // 偏好写入走 logs 目录（真实目录），成功；随后启停器发现 crash 链接拒绝。
      await writePreferences(true);
      expect(await bootstrap.setEnabled(true), isFalse);
      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.sink, isNull);
      bootstrap.emit(unhandledAt(0));
      await bootstrap.flush();
      await bootstrap.close();
      expect(eventFileNames(outside, crashNamePattern), isEmpty);
    });
  });
}
