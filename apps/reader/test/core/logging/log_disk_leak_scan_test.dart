import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/logging/log_exporter.dart';
import 'package:legado_cross/core/logging/log_sanitizer.dart';
import 'package:legado_cross/core/logging/rolling_log_sink.dart';

/// 敏感哨兵：不得出现在落盘与导出字节中。
const List<String> sentinels = <String>[
  'SENTINEL_LEAK_9F3A',
  '13800138000',
  'leak@example.com',
  'SENTINEL_TOKEN_9f3a',
];

/// 契约外自由文本键：落盘与导出字节中不得出现。
const List<String> forbiddenKeys = <String>[
  'message',
  'msg',
  'extra',
  'stack',
  'stackTrace',
  'url',
  'uri',
  'headers',
  'body',
  'token',
  'cookie',
  'authorization',
  'password',
  'exception',
  'detail',
  'error',
];

const Set<String> allowedEventKeys = <String>{
  'schemaVersion',
  'timestamp',
  'level',
  'module',
  'code',
  'requestId',
  'taskId',
  'statusCode',
  'upstreamCode',
  'durationMs',
  'retryCount',
  'errorCategory',
  'platform',
  'appVersion',
};

final RegExp appName = RegExp(r'^app-\d{8}-\d{6}-\d{3}\.jsonl$');
final RegExp crashName = RegExp(r'^crash-\d{8}-\d{6}-\d{3}\.jsonl$');

String _name(String path) => path.replaceAll('\\', '/').split('/').last;

DateTime _clock(int round) =>
    DateTime.utc(2027, 3, 4, 5, 6, 7).add(Duration(seconds: round));

/// 真实 RollingLogSink 写入一轮合法事件（小 maxFileBytes 触发轮转），flush + close。
Future<RollingLogSink> _writeRound(
  Directory logs,
  Directory crash,
  int round,
) async {
  final ts = _clock(round);
  final sink = RollingLogSink(
    logDirectory: logs,
    crashDirectory: crash,
    clock: () => ts,
    maxFileBytes: 420,
    batchDelay: const Duration(milliseconds: 5),
  );
  for (var i = 0; i < 6; i++) {
    sink.add(
      LogEvent.appStarted(
        timestamp: ts,
        durationMs: i,
        platform: LogPlatform.windows,
        appVersion: '1.0.32+33',
      ),
    );
  }
  sink.add(
    LogEvent.httpCompleted(
      level: LogLevel.error,
      requestId: 'r-7k2m9x4q',
      statusCode: 500,
      durationMs: 42,
      errorCategory: LogErrorCategory.timeout,
      timestamp: ts,
    ),
  );
  sink.add(
    LogEvent.unhandledError(
      level: LogLevel.error,
      errorCategory: LogErrorCategory.unknown,
      timestamp: ts,
    ),
  );
  sink.add(
    LogEvent.bootFailed(
      level: LogLevel.error,
      errorCategory: LogErrorCategory.storage,
      timestamp: ts,
    ),
  );
  await sink.flush(timeout: const Duration(seconds: 5));
  await sink.close();
  return sink;
}

/// 独立扫描一个目录下全部 *.jsonl 的原始字节；返回扫描文件数。
int _scanDir(Directory dir, RegExp namePattern) {
  var scanned = 0;
  if (!dir.existsSync()) return scanned;
  for (final entity in dir.listSync(followLinks: false)) {
    final name = _name(entity.path);
    if (!name.endsWith('.jsonl')) continue;
    scanned++;
    expect(namePattern.hasMatch(name), isTrue, reason: '文件名不合规: $name');
    expect(
      FileSystemEntity.typeSync(entity.path, followLinks: false),
      FileSystemEntityType.file,
      reason: '非普通文件: $name',
    );
    final text = utf8.decode(
      File(entity.path).readAsBytesSync(),
      allowMalformed: false,
    );
    for (final s in sentinels) {
      expect(text.contains(s), isFalse, reason: '$name 含哨兵 $s');
    }
    expect(text.contains('***'), isFalse, reason: '$name 含 ***');
    for (final key in forbiddenKeys) {
      expect(text.contains('"$key":'), isFalse, reason: '$name 含自由文本键 $key');
    }
    for (final line in text.split('\n')) {
      if (line.trim().isEmpty) continue;
      final decoded = jsonDecode(line) as Map<String, dynamic>;
      final keys = decoded.keys.toSet();
      expect(
        keys.difference(allowedEventKeys),
        isEmpty,
        reason: '$name 非白名单键: ${keys.difference(allowedEventKeys)}',
      );
      expect(LogEvent.tryParseJsonLine(line), isNotNull, reason: '$name 非法事件行');
    }
  }
  return scanned;
}

void _scanAll(Directory logs, Directory crash) {
  final appCount = _scanDir(logs, appName);
  final crashCount = _scanDir(crash, crashName);
  expect(appCount, greaterThan(0), reason: 'logs/ 无 *.jsonl');
  expect(crashCount, greaterThan(0), reason: 'crash/ 无 *.jsonl');
}

void main() {
  late Directory temp;
  late Directory logs;
  late Directory crash;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('log_disk_leak_scan_');
    logs = Directory('${temp.path}${Platform.pathSeparator}logs');
    crash = Directory('${logs.path}${Platform.pathSeparator}crash');
  });

  tearDown(() async {
    try {
      await temp.delete(recursive: true);
    } on Object {
      // 忽略清理失败
    }
  });

  test('落盘原始字节扫描：无哨兵/自由文本键/***，命名合规且仅普通文件', () async {
    await _writeRound(logs, crash, 0);
    _scanAll(logs, crash);
    final files = <File>[
      ...logs.listSync().whereType<File>(),
      ...crash.listSync().whereType<File>(),
    ];
    expect(files, isNotEmpty);
    for (final f in files) {
      expect(_name(f.path).endsWith('.jsonl'), isTrue);
    }
  });

  test('落盘→LogExporter.export() 全链路字节扫描', () async {
    await _writeRound(logs, crash, 0);
    final exporter = LogExporter(
      logDirectory: logs,
      crashDirectory: crash,
      platform: LogPlatform.windows,
      appVersion: '1.0.32+33',
      clock: () => DateTime.utc(2027, 3, 4, 5, 6, 30),
    );
    final pkg = await exporter.export();
    expect(pkg.counts.events, 9);
    final text = utf8.decode(pkg.toBytes(), allowMalformed: false);
    for (final s in sentinels) {
      expect(text.contains(s), isFalse, reason: '导出含哨兵 $s');
    }
    expect(text.contains('***'), isFalse, reason: '导出含 ***');
    for (final key in forbiddenKeys) {
      expect(text.contains('"$key":'), isFalse, reason: '导出含自由文本键 $key');
    }
    final decoded = jsonDecode(text) as Map<String, dynamic>;
    expect(
      decoded.keys.toSet().difference(logExportTopLevelKeys),
      isEmpty,
      reason: '导出顶层键越界',
    );
    final events = decoded['events'] as List<dynamic>;
    expect(events, hasLength(9));
    for (final event in events) {
      final keys = (event as Map<String, dynamic>).keys.toSet();
      expect(
        keys.difference(allowedEventKeys),
        isEmpty,
        reason: '导出事件非白名单键: $keys',
      );
    }
  });

  test('清空后重写再扫描', () async {
    final sink = await _writeRound(logs, crash, 0);
    _scanAll(logs, crash);
    expect(await sink.clear(), isTrue);
    expect(await sink.countEventFiles(), 0);
    expect(_scanDir(logs, appName), 0);
    expect(_scanDir(crash, crashName), 0);

    await _writeRound(logs, crash, 1);
    _scanAll(logs, crash);
  });

  test('文本兜底通道：sanitizeText 对哨兵脱敏为 ***', () {
    final sanitizer = LogSanitizer.instance;
    final cases = <String, String>{
      '联系电话 13800138000 备用': '13800138000',
      '联系 leak@example.com 获取': 'leak@example.com',
      'https://example.com/a?token=SENTINEL_TOKEN_9f3a': 'SENTINEL_TOKEN_9f3a',
    };
    for (final entry in cases.entries) {
      final out = sanitizer.sanitizeText(entry.key);
      expect(out.contains('***'), isTrue, reason: '未脱敏为 ***: ${entry.key}');
      expect(out.contains(entry.value), isFalse, reason: '哨兵泄漏: ${entry.value}');
    }
  });
}
