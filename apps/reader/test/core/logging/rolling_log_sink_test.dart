import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/logging/rolling_log_sink.dart';

String joinPath(String a, String b) => '$a${Platform.pathSeparator}$b';

String baseName(String path) {
  final normalized = path.replaceAll('\\', '/');
  return normalized.substring(normalized.lastIndexOf('/') + 1);
}

final RegExp appNamePattern = RegExp(r'^app-\d{8}-\d{6}-\d{3}\.jsonl$');
final RegExp crashNamePattern = RegExp(r'^crash-\d{8}-\d{6}-\d{3}\.jsonl$');
final RegExp seqPattern = RegExp(r'-(\d{3})\.jsonl$');

final DateTime defaultClock = DateTime.utc(2027, 1, 2, 8, 30, 0);

class _MutableClock {
  _MutableClock(this.now);
  DateTime now;
  DateTime call() => now;
}

LogEvent appStarted({int? durationMs, DateTime? timestamp}) =>
    LogEvent.appStarted(
      timestamp: timestamp ?? defaultClock,
      durationMs: durationMs,
      platform: LogPlatform.windows,
      appVersion: '1.0.32+33',
    );

LogEvent httpError() => LogEvent.httpCompleted(
  level: LogLevel.error,
  requestId: 'r-7k2m9x4q',
  statusCode: 500,
  durationMs: 42,
  timestamp: defaultClock,
);

LogEvent unhandledError({LogLevel level = LogLevel.error}) =>
    LogEvent.unhandledError(
      level: level,
      errorCategory: LogErrorCategory.unknown,
      timestamp: defaultClock,
    );

LogEvent bootFailed() => LogEvent.bootFailed(
  level: LogLevel.error,
  errorCategory: LogErrorCategory.storage,
  timestamp: defaultClock,
);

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

String pad3(int value) => value.toString().padLeft(3, '0');

void main() {
  late Directory temp;
  late Directory logsDir;
  late Directory crashDir;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('rolling_log_sink_test_');
    logsDir = Directory(joinPath(temp.path, 'logs'));
    crashDir = Directory(joinPath(logsDir.path, 'crash'));
  });

  tearDown(() async {
    try {
      await temp.delete(recursive: true);
    } on Object {
      // 忽略清理失败
    }
  });

  test('文件命名与归属：普通 code 写 app-*，UNHANDLED_ERROR/BOOT_FAILED 写 crash/*', () async {
    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => defaultClock,
    );
    sink.add(appStarted(durationMs: 10));
    sink.add(httpError());
    sink.add(unhandledError());
    sink.add(unhandledError(level: LogLevel.fatal));
    sink.add(bootFailed());
    await sink.flush(timeout: const Duration(seconds: 5));

    expect(eventFileNames(logsDir, appNamePattern), [
      'app-20270102-083000-001.jsonl',
    ]);
    expect(eventFileNames(crashDir, crashNamePattern), [
      'crash-20270102-083000-001.jsonl',
    ]);

    final appLines = allEventLines(logsDir, appNamePattern);
    expect(appLines, hasLength(2));
    expect(
      LogEvent.tryParseJsonLine(appLines[0])!.code,
      LogCode.appStarted,
    );
    expect(
      LogEvent.tryParseJsonLine(appLines[1])!.code,
      LogCode.httpCompleted,
    );

    // level=error 的 UNHANDLED_ERROR 也进 crash/；fatal 不改变归属。
    final crashLines = allEventLines(crashDir, crashNamePattern);
    expect(crashLines, hasLength(3));
    for (final line in crashLines) {
      final event = LogEvent.tryParseJsonLine(line)!;
      expect(
        event.code == LogCode.unhandledError ||
            event.code == LogCode.bootFailed,
        isTrue,
      );
    }
    expect(sink.droppedInvalid, 0);
    expect(sink.droppedQueue, 0);
    expect(sink.droppedWriteFailure, 0);
    await sink.close();
  });

  test('单文件上限轮转：同秒序号连续、每文件 ≤ 上限、事件不丢', () async {
    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => defaultClock,
      maxFileBytes: 400,
    );
    for (var i = 0; i < 10; i++) {
      sink.add(appStarted(durationMs: i));
    }
    await sink.flush(timeout: const Duration(seconds: 5));

    final names = eventFileNames(logsDir, appNamePattern);
    expect(names.length, greaterThan(1));
    expect(names.length, lessThanOrEqualTo(10));
    var totalLines = 0;
    final seqs = <int>[];
    for (final name in names) {
      final bytes = File(joinPath(logsDir.path, name)).readAsBytesSync();
      expect(bytes.length, lessThanOrEqualTo(400));
      final text = utf8.decode(bytes);
      for (final line in text.split('\n')) {
        if (line.trim().isEmpty) continue;
        expect(LogEvent.tryParseJsonLine(line), isNotNull);
        totalLines++;
      }
      seqs.add(int.parse(seqPattern.firstMatch(name)!.group(1)!));
    }
    expect(totalLines, 10);
    expect(seqs, List<int>.generate(seqs.length, (i) => i + 1));
    for (final name in names) {
      expect(name.startsWith('app-20270102-083000-'), isTrue);
    }
    await sink.close();
  });

  test('同秒跨重启：新实例续到 max+1，不覆盖/不改写旧文件', () async {
    final clock = _MutableClock(defaultClock);
    final first = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: clock.call,
      maxFileBytes: 400,
    );
    for (var i = 0; i < 10; i++) {
      first.add(appStarted(durationMs: i));
    }
    await first.flush(timeout: const Duration(seconds: 5));
    final beforeNames = eventFileNames(logsDir, appNamePattern);
    expect(beforeNames.length, greaterThan(1));
    final beforeContent = <String, String>{
      for (final name in beforeNames)
        name: File(joinPath(logsDir.path, name)).readAsStringSync(),
    };
    await first.close();

    final second = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: clock.call,
    );
    second.add(appStarted(durationMs: 99));
    await second.flush(timeout: const Duration(seconds: 5));
    final afterNames = eventFileNames(logsDir, appNamePattern);
    expect(afterNames.length, beforeNames.length + 1);
    final expectedSeq = pad3(
      int.parse(seqPattern.firstMatch(beforeNames.last)!.group(1)!) + 1,
    );
    expect(afterNames.last, 'app-20270102-083000-$expectedSeq.jsonl');
    for (final name in beforeNames) {
      expect(
        File(joinPath(logsDir.path, name)).readAsStringSync(),
        beforeContent[name],
      );
    }
    final newLines = File(joinPath(logsDir.path, afterNames.last))
        .readAsLinesSync();
    expect(newLines, hasLength(1));
    expect(LogEvent.tryParseJsonLine(newLines.single)!.durationMs, 99);
    await second.close();
  });

  test('同秒序号达到上限时等待下一个 UTC 秒再创建', () async {
    final clock = _MutableClock(defaultClock);
    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: clock.call,
      maxFileBytes: 200,
      maxSequencePerSecond: 2,
      batchDelay: const Duration(milliseconds: 5),
    );
    sink.add(appStarted(durationMs: 1));
    sink.add(appStarted(durationMs: 2));
    await sink.flush(timeout: const Duration(seconds: 2));
    expect(eventFileNames(logsDir, appNamePattern), hasLength(2));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(eventFileNames(logsDir, appNamePattern), hasLength(2));

    // 第三条：同一秒只剩 001/002，达到上限 → 等待下一秒。
    sink.add(appStarted(durationMs: 3));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(eventFileNames(logsDir, appNamePattern), hasLength(2));

    clock.now = DateTime.utc(2027, 1, 2, 8, 30, 1);
    await sink.flush(timeout: const Duration(seconds: 2));
    final names = eventFileNames(logsDir, appNamePattern);
    expect(names, [
      'app-20270102-083000-001.jsonl',
      'app-20270102-083000-002.jsonl',
      'app-20270102-083001-001.jsonl',
    ]);
    expect(
      File(joinPath(logsDir.path, names.last)).readAsLinesSync(),
      hasLength(1),
    );
    await sink.close();
  });

  test('数量上限：普通最多 10 个、异常最多 3 个，最旧优先淘汰', () async {
    logsDir.createSync(recursive: true);
    crashDir.createSync(recursive: true);
    final recent = defaultClock.subtract(const Duration(hours: 1));
    for (var i = 1; i <= 12; i++) {
      final f = File(
        joinPath(logsDir.path, 'app-20270101-000000-${pad3(i)}.jsonl'),
      );
      f.writeAsStringSync('{"seed":$i}\n', flush: true);
      f.setLastModifiedSync(recent);
    }
    for (var i = 1; i <= 5; i++) {
      final f = File(
        joinPath(crashDir.path, 'crash-20270101-000000-${pad3(i)}.jsonl'),
      );
      f.writeAsStringSync('{"seed":$i}\n', flush: true);
      f.setLastModifiedSync(recent);
    }
    File(joinPath(logsDir.path, 'notes.txt')).writeAsStringSync('keep');
    File(joinPath(logsDir.path, 'preferences.json')).writeAsStringSync('{}');

    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => defaultClock,
    );
    // 首次 flush 触发启动清理。
    await sink.flush(timeout: const Duration(seconds: 5));

    expect(eventFileNames(logsDir, appNamePattern), [
      for (var i = 3; i <= 12; i++) 'app-20270101-000000-${pad3(i)}.jsonl',
    ]);
    expect(eventFileNames(crashDir, crashNamePattern), [
      for (var i = 3; i <= 5; i++) 'crash-20270101-000000-${pad3(i)}.jsonl',
    ]);
    expect(File(joinPath(logsDir.path, 'notes.txt')).existsSync(), isTrue);
    expect(
      File(joinPath(logsDir.path, 'preferences.json')).existsSync(),
      isTrue,
    );
    await sink.close();
  });

  test('保留 7 天：按修改时间清理过旧匹配文件，非匹配/近期/恰好 7 天保留', () async {
    logsDir.createSync(recursive: true);
    crashDir.createSync(recursive: true);
    final clock = DateTime.utc(2027, 1, 10, 0, 0, 0);
    File seedLogs(String name, Duration age) {
      final f = File(joinPath(logsDir.path, name));
      f.writeAsStringSync('{"seed":1}\n', flush: true);
      f.setLastModifiedSync(clock.subtract(age));
      return f;
    }

    final oldApp = seedLogs('app-20270101-000000-001.jsonl', const Duration(days: 8));
    final freshApp = seedLogs('app-20270109-000000-001.jsonl', const Duration(days: 6));
    final exactApp = seedLogs('app-20270103-000000-001.jsonl', const Duration(days: 7));
    final oldCustom = seedLogs('app-custom.jsonl', const Duration(days: 30));
    final oldNotes = File(joinPath(logsDir.path, 'notes.txt'))
      ..writeAsStringSync('keep')
      ..setLastModifiedSync(clock.subtract(const Duration(days: 30)));
    final oldCrash = File(
      joinPath(crashDir.path, 'crash-20270101-000000-001.jsonl'),
    )
      ..writeAsStringSync('{"seed":1}\n', flush: true)
      ..setLastModifiedSync(clock.subtract(const Duration(days: 8)));
    final freshCrash = File(
      joinPath(crashDir.path, 'crash-20270109-000000-001.jsonl'),
    )
      ..writeAsStringSync('{"seed":1}\n', flush: true)
      ..setLastModifiedSync(clock.subtract(const Duration(days: 6)));

    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => clock,
    );
    await sink.flush(timeout: const Duration(seconds: 5));

    expect(oldApp.existsSync(), isFalse);
    expect(oldCrash.existsSync(), isFalse);
    expect(freshApp.existsSync(), isTrue);
    expect(exactApp.existsSync(), isTrue);
    expect(freshCrash.existsSync(), isTrue);
    expect(oldCustom.existsSync(), isTrue);
    expect(oldNotes.existsSync(), isTrue);
    await sink.close();
  });

  test('清理边界：不跟随符号链接、不删目录、不触碰非匹配文件与链接目标', () async {
    logsDir.createSync(recursive: true);
    crashDir.createSync(recursive: true);
    final clock = DateTime.utc(2027, 1, 2, 8, 30, 0);
    final sentinelDir = Directory(joinPath(temp.path, 'sentinel'))
      ..createSync(recursive: true);
    final sentinelFile = File(joinPath(sentinelDir.path, 'keep.jsonl'))
      ..writeAsStringSync('SENTINEL');
    final old = clock.subtract(const Duration(days: 30));

    final staleApp = File(
      joinPath(logsDir.path, 'app-20260101-000000-003.jsonl'),
    )
      ..writeAsStringSync('{"seed":1}\n', flush: true)
      ..setLastModifiedSync(old);
    final keepNotes = File(joinPath(logsDir.path, 'notes.txt'))
      ..writeAsStringSync('note');
    final keepPrefs = File(joinPath(logsDir.path, 'preferences.json'))
      ..writeAsStringSync('{"schemaVersion":1,"diagnosticsEnabled":false}');
    final keepCustom = File(joinPath(logsDir.path, 'app-custom.jsonl'))
      ..writeAsStringSync('custom');
    final keepCrashOther = File(joinPath(crashDir.path, 'other.jsonl'))
      ..writeAsStringSync('other');
    final keepCrashAppNamed = File(
      joinPath(crashDir.path, 'app-20260101-000000-001.jsonl'),
    )
      ..writeAsStringSync('wrong-dir')
      ..setLastModifiedSync(old);
    final namedDir = Directory(
      joinPath(logsDir.path, 'app-20260101-000000-001.jsonl'),
    )..createSync(recursive: true);

    final linkPath = joinPath(logsDir.path, 'app-20260101-000000-002.jsonl');
    var linkCreated = false;
    try {
      Link(linkPath).createSync(sentinelFile.path);
      linkCreated = true;
    } on FileSystemException {
      linkCreated = false;
    }
    final dirLinkPath = joinPath(logsDir.path, 'crash-link');
    var dirLinkCreated = false;
    try {
      Link(dirLinkPath).createSync(sentinelDir.path);
      dirLinkCreated = true;
    } on FileSystemException {
      dirLinkCreated = false;
    }

    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => clock,
    );
    await sink.flush(timeout: const Duration(seconds: 5));

    expect(staleApp.existsSync(), isFalse);
    expect(sentinelFile.existsSync(), isTrue);
    expect(sentinelFile.readAsStringSync(), 'SENTINEL');
    expect(keepNotes.existsSync(), isTrue);
    expect(keepPrefs.existsSync(), isTrue);
    expect(keepCustom.existsSync(), isTrue);
    expect(keepCrashOther.existsSync(), isTrue);
    expect(keepCrashAppNamed.existsSync(), isTrue);
    expect(namedDir.existsSync(), isTrue);
    if (linkCreated) {
      expect(
        FileSystemEntity.typeSync(linkPath, followLinks: false),
        FileSystemEntityType.link,
      );
    }
    if (dirLinkCreated) {
      expect(Directory(sentinelDir.path).existsSync(), isTrue);
      expect(
        FileSystemEntity.typeSync(dirLinkPath, followLinks: false),
        FileSystemEntityType.link,
      );
    }
    await sink.close();
  });

  test('显式清空：只删本模块命名匹配的事件文件，保留偏好/其它文件/链接目标', () async {
    logsDir.createSync(recursive: true);
    crashDir.createSync(recursive: true);
    final sentinel = File(joinPath(temp.path, 'sentinel.jsonl'))
      ..writeAsStringSync('SENTINEL');
    final appFile = File(joinPath(logsDir.path, 'app-20270102-083000-001.jsonl'))
      ..writeAsStringSync('{"seed":1}\n', flush: true);
    final crashFile = File(
      joinPath(crashDir.path, 'crash-20270102-083000-001.jsonl'),
    )..writeAsStringSync('{"seed":1}\n', flush: true);
    final prefs = File(joinPath(logsDir.path, 'preferences.json'))
      ..writeAsStringSync('{"schemaVersion":1,"diagnosticsEnabled":true}');
    final notes = File(joinPath(logsDir.path, 'notes.txt'))
      ..writeAsStringSync('note');
    final crashOther = File(joinPath(crashDir.path, 'other.jsonl'))
      ..writeAsStringSync('other');
    final linkPath = joinPath(logsDir.path, 'app-20270102-083000-002.jsonl');
    var linkCreated = false;
    try {
      Link(linkPath).createSync(sentinel.path);
      linkCreated = true;
    } on FileSystemException {
      linkCreated = false;
    }

    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => defaultClock,
    );
    expect(await sink.clear(), isTrue);
    expect(appFile.existsSync(), isFalse);
    expect(crashFile.existsSync(), isFalse);
    expect(prefs.existsSync(), isTrue);
    expect(notes.existsSync(), isTrue);
    expect(crashOther.existsSync(), isTrue);
    expect(sentinel.existsSync(), isTrue);
    expect(sentinel.readAsStringSync(), 'SENTINEL');
    if (linkCreated) {
      expect(
        FileSystemEntity.typeSync(linkPath, followLinks: false),
        FileSystemEntityType.link,
      );
    }
    expect(await sink.countEventFiles(), 0);
    await sink.close();
  });

  test('写失败降级：不抛错、不递归、计数；恢复后继续写后续事件', () async {
    final blocking = File(joinPath(temp.path, 'logs'))..writeAsStringSync('x');
    final sink = RollingLogSink(
      logDirectory: Directory(blocking.path),
      crashDirectory: crashDir,
      clock: () => defaultClock,
      batchDelay: Duration.zero,
    );
    sink.add(appStarted(durationMs: 1));
    await sink.flush(timeout: const Duration(seconds: 2));
    expect(sink.droppedWriteFailure, 1);
    expect(sink.droppedQueue, 0);

    blocking.deleteSync();
    sink.add(appStarted(durationMs: 2));
    await sink.flush(timeout: const Duration(seconds: 2));
    expect(sink.droppedWriteFailure, 1);
    final files = eventFileNames(Directory(blocking.path), appNamePattern);
    expect(files, hasLength(1));
    final lines = File(joinPath(blocking.path, files.single)).readAsLinesSync();
    expect(lines, hasLength(1));
    expect(LogEvent.tryParseJsonLine(lines.single)!.durationMs, 2);
    await sink.close();
  });

  test('并发 add/flush：单写者串行、每行合法、无丢失', () async {
    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => defaultClock,
    );
    final futures = <Future<void>>[];
    for (var worker = 0; worker < 8; worker++) {
      futures.add(
        Future<void>(() async {
          for (var i = 0; i < 25; i++) {
            sink.add(appStarted(durationMs: worker * 25 + i));
            await Future<void>.delayed(Duration.zero);
          }
        }),
      );
    }
    for (var i = 0; i < 3; i++) {
      futures.add(
        Future<void>(() async {
          await Future<void>.delayed(const Duration(milliseconds: 2));
          await sink.flush(timeout: const Duration(seconds: 5));
        }),
      );
    }
    await Future.wait(futures);
    await sink.flush(timeout: const Duration(seconds: 5));

    final lines = allEventLines(logsDir, appNamePattern);
    expect(lines, hasLength(200));
    final durations = <int>{};
    for (final line in lines) {
      final event = LogEvent.tryParseJsonLine(line);
      expect(event, isNotNull);
      expect(event!.code, LogCode.appStarted);
      durations.add(event.durationMs!);
    }
    expect(durations, hasLength(200));
    expect(sink.droppedQueue, 0);
    expect(sink.droppedWriteFailure, 0);
    await sink.close();
  });

  test('队列满载：先舍低级别并统计，error 抢占 info，flush 后全部落盘', () async {
    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => defaultClock,
      batchDelay: const Duration(seconds: 5),
    );
    for (var i = 1; i <= 517; i++) {
      sink.add(appStarted(durationMs: i));
    }
    expect(sink.pendingCount, 512);
    expect(sink.droppedQueue, 5);

    sink.add(httpError());
    expect(sink.pendingCount, 512);
    expect(sink.droppedQueue, 6);

    await sink.flush(timeout: const Duration(seconds: 5));
    expect(sink.pendingCount, 0);
    final lines = allEventLines(logsDir, appNamePattern);
    expect(lines, hasLength(512));
    final events = lines.map(LogEvent.tryParseJsonLine).toList();
    expect(
      events.where((e) => e!.code == LogCode.httpCompleted).length,
      1,
    );
    final durations = events
        .where((e) => e!.code == LogCode.appStarted)
        .map((e) => e!.durationMs!)
        .toList();
    // 最旧的 info（durationMs=1）被 error 淘汰；2..512 全部保留。
    expect(durations.contains(1), isFalse);
    expect(durations.contains(2), isTrue);
    expect(durations, hasLength(511));
    await sink.close();
  });

  test('异常事件优先：淘汰低级别且不等批量窗口即时限时 flush', () async {
    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => defaultClock,
      batchDelay: const Duration(seconds: 5),
    );
    for (var i = 1; i <= 512; i++) {
      sink.add(appStarted(durationMs: i));
    }
    expect(sink.pendingCount, 512);
    sink.add(unhandledError());

    // 不主动调用 flush：异常事件触发即时限时 flush。
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (DateTime.now().isBefore(deadline) &&
        eventFileNames(crashDir, crashNamePattern).isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(eventFileNames(crashDir, crashNamePattern), isNotEmpty);
    expect(sink.droppedQueue, 1);

    await sink.flush(timeout: const Duration(seconds: 5));
    expect(sink.pendingCount, 0);
    final appLines = allEventLines(logsDir, appNamePattern);
    final crashLines = allEventLines(crashDir, crashNamePattern);
    expect(crashLines, hasLength(1));
    expect(appLines, hasLength(511));
    // 最旧的 info 被异常事件淘汰。
    final durations = appLines
        .map((l) => LogEvent.tryParseJsonLine(l)!.durationMs!)
        .toSet();
    expect(durations.contains(1), isFalse);
    expect(durations.contains(512), isTrue);
    await sink.close();
  });

  test('flush 限时返回且不抛错；时钟前进后续写新文件', () async {
    final clock = _MutableClock(defaultClock);
    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: clock.call,
      maxFileBytes: 200,
      maxSequencePerSecond: 1,
      batchDelay: const Duration(milliseconds: 5),
    );
    sink.add(appStarted(durationMs: 1));
    await sink.flush(timeout: const Duration(seconds: 2));
    expect(eventFileNames(logsDir, appNamePattern), hasLength(1));

    sink.add(appStarted(durationMs: 2));
    final watch = Stopwatch()..start();
    await sink.flush(timeout: const Duration(milliseconds: 100));
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(2000));
    expect(eventFileNames(logsDir, appNamePattern), hasLength(1));

    clock.now = DateTime.utc(2027, 1, 2, 8, 30, 1);
    await sink.flush(timeout: const Duration(seconds: 2));
    final names = eventFileNames(logsDir, appNamePattern);
    expect(names, [
      'app-20270102-083000-001.jsonl',
      'app-20270102-083001-001.jsonl',
    ]);
    await sink.close();
  });

  test('close 限时：等待中被打断、残余计数丢弃、幂等且之后忽略 add/flush', () async {
    final clock = _MutableClock(defaultClock);
    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: clock.call,
      maxFileBytes: 200,
      maxSequencePerSecond: 1,
      batchDelay: const Duration(milliseconds: 5),
    );
    sink.add(appStarted(durationMs: 1));
    await sink.flush(timeout: const Duration(seconds: 2));
    expect(eventFileNames(logsDir, appNamePattern), hasLength(1));

    sink.add(appStarted(durationMs: 2));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    final watch = Stopwatch()..start();
    await sink.close(timeout: const Duration(milliseconds: 150));
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(3000));
    expect(sink.isClosed, isTrue);
    expect(sink.droppedOnClose, greaterThanOrEqualTo(1));
    expect(sink.droppedQueue, 0);
    expect(sink.pendingCount, 0);

    await sink.close();
    sink.add(appStarted(durationMs: 3));
    await sink.flush();
    expect(eventFileNames(logsDir, appNamePattern), hasLength(1));
  });

  test('close 排空已入队事件后落盘', () async {
    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => defaultClock,
      batchDelay: const Duration(seconds: 5),
    );
    sink.add(appStarted(durationMs: 7));
    sink.add(unhandledError());
    await sink.close();
    expect(sink.isClosed, isTrue);
    expect(sink.droppedQueue, 0);
    expect(allEventLines(logsDir, appNamePattern), hasLength(1));
    expect(allEventLines(crashDir, crashNamePattern), hasLength(1));
    expect(await sink.countEventFiles(), 2);
  });

  group('父目录符号链接逃逸防护', () {
    test('logs 是符号链接：写入按写失败、清理/清空返回失败且不动链接目标', () async {
      final outside = Directory(joinPath(temp.path, 'outside'))
        ..createSync(recursive: true);
      final externalOld = File(
        joinPath(outside.path, 'app-20260101-000000-001.jsonl'),
      )
        ..writeAsStringSync('{"seed":1}\n', flush: true)
        ..setLastModifiedSync(DateTime.utc(2026, 1, 1));
      try {
        await Link(logsDir.path).create(outside.path, recursive: true);
      } on FileSystemException {
        markTestSkipped('当前平台无法创建符号链接');
        return;
      }

      final sink = RollingLogSink(
        logDirectory: logsDir,
        crashDirectory: crashDir,
        supportDirectory: temp,
        clock: () => defaultClock,
        batchDelay: Duration.zero,
      );
      sink.add(appStarted(durationMs: 1));
      sink.add(httpError());
      await sink.flush(timeout: const Duration(seconds: 2));
      expect(sink.droppedWriteFailure, 2);
      // 未跟随父级链接写出事件文件到外部目录。
      expect(eventFileNames(outside, appNamePattern), [
        'app-20260101-000000-001.jsonl',
      ]);
      expect(externalOld.readAsStringSync(), '{"seed":1}\n');

      // 清理也不进入链接目录（过旧的外部文件不被删除）。
      await sink.cleanUp();
      expect(externalOld.existsSync(), isTrue);

      // 清空返回失败，链接目标保留；计数不把链接目标计入。
      expect(await sink.clear(), isFalse);
      expect(externalOld.existsSync(), isTrue);
      expect(await sink.countEventFiles(), 0);
      await sink.close();
    });

    test('logs/crash 的父级是链接：crash 写入失败、清空返回失败且外部 crash 文件保留', () async {
      logsDir.createSync(recursive: true);
      final outside = Directory(joinPath(temp.path, 'outside'))
        ..createSync(recursive: true);
      final externalCrash = File(
        joinPath(outside.path, 'crash-20260101-000000-001.jsonl'),
      )
        ..writeAsStringSync('{"seed":1}\n', flush: true)
        ..setLastModifiedSync(DateTime.utc(2026, 1, 1));
      try {
        await Link(crashDir.path).create(outside.path, recursive: true);
      } on FileSystemException {
        markTestSkipped('当前平台无法创建符号链接');
        return;
      }
      final appFile = File(
        joinPath(logsDir.path, 'app-20270102-083000-001.jsonl'),
      )..writeAsStringSync('{"seed":1}\n', flush: true);

      final sink = RollingLogSink(
        logDirectory: logsDir,
        crashDirectory: crashDir,
        supportDirectory: temp,
        clock: () => defaultClock,
        batchDelay: Duration.zero,
      );
      sink.add(unhandledError());
      await sink.flush(timeout: const Duration(seconds: 2));
      expect(sink.droppedWriteFailure, 1);
      expect(eventFileNames(outside, crashNamePattern), [
        'crash-20260101-000000-001.jsonl',
      ]);
      expect(externalCrash.readAsStringSync(), '{"seed":1}\n');

      await sink.cleanUp();
      expect(externalCrash.existsSync(), isTrue);

      // logs 下的合法事件文件可删，但 crash 目录校验失败 → 整体返回失败。
      expect(await sink.clear(), isFalse);
      expect(appFile.existsSync(), isFalse);
      expect(externalCrash.existsSync(), isTrue);
      await sink.close();
    });
  });
}
