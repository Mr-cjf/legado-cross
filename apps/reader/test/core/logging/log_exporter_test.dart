import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/logging/log_exporter.dart';
import 'package:legado_cross/core/logging/rolling_log_sink.dart';

String joinPath(String a, String b) => '$a${Platform.pathSeparator}$b';

final DateTime t0 = DateTime.utc(2027, 1, 2, 8, 30, 0);
final DateTime tExport = DateTime.utc(2027, 1, 2, 9, 0, 0, 123);

LogEvent appStarted() => LogEvent.appStarted(
  timestamp: t0,
  durationMs: 820,
  platform: LogPlatform.windows,
  appVersion: '1.0.32+33',
);

LogEvent httpCompleted() => LogEvent.httpCompleted(
  level: LogLevel.error,
  requestId: 'r-7k2m9x4q',
  statusCode: 0,
  durationMs: 135,
  retryCount: 1,
  errorCategory: LogErrorCategory.timeout,
  timestamp: t0,
);

LogEvent unhandled() => LogEvent.unhandledError(
  level: LogLevel.error,
  errorCategory: LogErrorCategory.unknown,
  timestamp: t0,
);

Map<String, Object?> asMap(LogEvent event) =>
    Map<String, Object?>.from(event.toJson());

Future<void> writeLines(Directory dir, String name, List<String> lines) async {
  await dir.create(recursive: true);
  await File(joinPath(dir.path, name)).writeAsString('${lines.join('\n')}\n');
}

void collectKeys(Object? value, Set<String> out) {
  if (value is Map) {
    for (final entry in value.entries) {
      out.add(entry.key.toString());
      collectKeys(entry.value, out);
    }
  } else if (value is List) {
    for (final item in value) {
      collectKeys(item, out);
    }
  }
}

void main() {
  late Directory temp;
  late Directory logsDir;
  late Directory crashDir;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('log_exporter_test_');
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

  LogExporter newExporter({
    String? appVersion = '1.0.32+33',
    int sinkDroppedQueue = 0,
    int sinkDroppedInvalid = 0,
    int preBootstrapDropped = 0,
    LogEventFileCounter? countEventFiles,
  }) {
    return LogExporter(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      platform: LogPlatform.windows,
      appVersion: appVersion,
      clock: () => tExport,
      sinkDroppedQueue: sinkDroppedQueue,
      sinkDroppedInvalid: sinkDroppedInvalid,
      preBootstrapDropped: preBootstrapDropped,
      countEventFiles: countEventFiles,
    );
  }

  test('导出内容：单个 UTF-8 JSON（无 BOM），顶层与 counts 键封闭，事件为白名单重建', () async {
    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => t0,
    );
    final events = <LogEvent>[appStarted(), httpCompleted(), unhandled()];
    for (final event in events) {
      sink.add(event);
    }
    await sink.flush(timeout: const Duration(seconds: 5));
    await sink.close();

    final package = await newExporter(
      sinkDroppedQueue: 3,
      sinkDroppedInvalid: 2,
      preBootstrapDropped: 4,
    ).export();
    final bytes = package.toBytes();

    // UTF-8、无 BOM、可重新解析为对象。
    expect(bytes.first, isNot(0xEF));
    final text = utf8.decode(bytes);
    expect(text.contains('\uFEFF'), isFalse);
    final decoded = jsonDecode(text) as Map<String, dynamic>;

    expect(decoded.keys.toSet(), logExportTopLevelKeys);
    expect(decoded['schemaVersion'], 1);
    expect(decoded['generatedAt'], '2027-01-02T09:00:00.123Z');
    expect(decoded['appVersion'], '1.0.32+33');
    expect(decoded['platform'], 'windows');

    final counts = decoded['counts'] as Map<String, dynamic>;
    expect(counts.keys.toSet(), logExportCountKeys);
    expect(counts, <String, dynamic>{
      'events': 3,
      'droppedQueue': 3,
      'droppedPreBootstrap': 4,
      'droppedInvalid': 2,
      'files': 2,
    });

    final decodedEvents = (decoded['events'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    expect(decodedEvents.length, 3);
    expect(
      decodedEvents,
      events.map((e) => e.toJson()).toList(),
      reason: '导出事件应与原事件的白名单 JSON 一致（普通文件在前、crash 在后）',
    );
    expect(package.events, events.map((e) => e.toJson()).toList());
    expect(package.toBytes(), utf8.encode(package.toText()));
    expect(package.toText(), text);
  });

  test('counts.files 只计本模块命名匹配的现存事件文件，不含偏好/备份/非匹配/目录/临时文件', () async {
    final sink = RollingLogSink(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      clock: () => t0,
    );
    sink.add(appStarted());
    sink.add(unhandled());
    await sink.flush(timeout: const Duration(seconds: 5));
    await sink.close();

    // 额外一个命名匹配的普通事件文件（合法事件）。
    await writeLines(logsDir, 'app-20270102-083001-001.jsonl', [
      appStarted().toJsonLine().trim(),
    ]);
    // 不应计入 files 的文件与目录。
    await File(joinPath(logsDir.path, 'preferences.json'))
        .writeAsString('{"schemaVersion":1,"diagnosticsEnabled":true}');
    await File(joinPath(logsDir.path, 'preferences.json.bak'))
        .writeAsString('{"schemaVersion":1,"diagnosticsEnabled":true}');
    await File(joinPath(logsDir.path, 'notes.txt')).writeAsString('note');
    await File(joinPath(logsDir.path, 'app-custom.jsonl'))
        .writeAsString(appStarted().toJsonLine());
    await File(joinPath(logsDir.path, 'app-20270102-083000-001.jsonl.tmp'))
        .writeAsString(appStarted().toJsonLine());
    await writeLines(crashDir, 'other.jsonl', [
      unhandled().toJsonLine().trim(),
    ]);
    await Directory(joinPath(logsDir.path, 'app-20270102-083002-001.jsonl'))
        .create(recursive: true);
    // 命名匹配但非 crash 前缀的文件放在 crash 目录，不计入。
    await writeLines(crashDir, 'app-20270102-083000-002.jsonl', [
      appStarted().toJsonLine().trim(),
    ]);

    final package = await newExporter().export();
    expect(package.counts.files, 3);
    expect(package.counts.events, 3);
    expect(package.events.length, 3);

    // 非匹配文件内容不会进入诊断包。
    final text = package.toText();
    expect(text.contains('diagnosticsEnabled'), isFalse);
    expect(text.contains('notes.txt'), isFalse);
    expect(text.contains('note'), isFalse);
  });

  test(
    'counts.files 使用注入的 countEventFiles 回调（如 sink.countEventFiles）',
    () async {
      await writeLines(logsDir, 'app-20270102-083000-001.jsonl', [
        appStarted().toJsonLine().trim(),
      ]);
      var calls = 0;
      final package = await newExporter(
        countEventFiles: () async {
          calls++;
          return 7;
        },
      ).export();
      expect(calls, 1);
      expect(package.counts.files, 7);
      expect(package.counts.events, 1);

      // 回调抛错时回退到扫描结果，不抛出。
      final fallback = await newExporter(
        countEventFiles: () async => throw StateError('boom'),
      ).export();
      expect(fallback.counts.files, 1);
    },
  );

  test(
    '导出前二次校验：损坏行、未知/禁止键、非法枚举与格式、旧 schemaVersion 整条丢弃并计入 droppedInvalid',
    () async {
      final validApp = appStarted().toJsonLine().trim();
      final validHttp = httpCompleted().toJsonLine().trim();
      final unknownField = asMap(appStarted())..['message'] = 'hello';
      final forbiddenKey = asMap(appStarted())..['stackTrace'] = '#0 main';
      final urlKey = asMap(httpCompleted())..['url'] = 'https://example.com';
      final oldSchema = asMap(appStarted())..['schemaVersion'] = 0;
      final wrongModule = asMap(appStarted())..['module'] = 'http';
      final badLevel = asMap(appStarted())..['level'] = 'trace';
      final debugLevel = asMap(appStarted())..['level'] = 'debug';
      final badStatus = asMap(httpCompleted())..['statusCode'] = 999;
      final badPlatform = asMap(appStarted())
        ..['platform'] = 'sentinel-platform';
      final badTimestamp = asMap(appStarted())
        ..['timestamp'] = '2027-01-02 08:30:00';
      final badDuration = asMap(appStarted())..['durationMs'] = -1;
      final badAppVersion = asMap(appStarted())..['appVersion'] = '1.0';
      final badRequestId = asMap(httpCompleted())..['requestId'] = 'r-BAD';
      final extraKeyOnHttp = asMap(httpCompleted())..['platform'] = 'windows';
      final nestedValue = asMap(appStarted())..['durationMs'] = '820';

      final lines = <String>[
        validApp,
        '{"schemaVersion":1,"timestamp":',
        jsonEncode(unknownField),
        jsonEncode(forbiddenKey),
        jsonEncode(urlKey),
        jsonEncode(oldSchema),
        jsonEncode(wrongModule),
        jsonEncode(badLevel),
        jsonEncode(debugLevel),
        jsonEncode(badStatus),
        jsonEncode(badPlatform),
        jsonEncode(badTimestamp),
        jsonEncode(badDuration),
        jsonEncode(badAppVersion),
        jsonEncode(badRequestId),
        jsonEncode(extraKeyOnHttp),
        jsonEncode(nestedValue),
        '[1,2,3]',
        '"just a string"',
        'not json at all',
        '',
        '   ',
        validHttp,
      ];
      await writeLines(logsDir, 'app-20270102-083000-001.jsonl', lines);

      final package = await newExporter(sinkDroppedInvalid: 5).export();

      // 仅两条合法事件保留。
      expect(package.counts.events, 2);
      expect(package.events.length, 2);
      expect(package.events.first, appStarted().toJson());
      expect(package.events.last, httpCompleted().toJson());
      // 19 条非法行（空白行跳过、不计无效）+ 已有 sink 无效计数 5。
      expect(package.counts.droppedInvalid, 24);
      expect(package.counts.files, 1);

      // 输出中不出现任何禁止键或注入的未知键。
      final decoded = jsonDecode(package.toText()) as Map<String, dynamic>;
      final keys = <String>{};
      collectKeys(decoded, keys);
      expect(keys.contains('message'), isFalse);
      expect(keys.contains('stackTrace'), isFalse);
      expect(keys.contains('url'), isFalse);
      final allowedEventKeys = <String>{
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
      for (final event in (decoded['events'] as List<dynamic>)) {
        expect(
          (event as Map<String, dynamic>).keys.toSet().difference(
            allowedEventKeys,
          ),
          isEmpty,
        );
      }
    },
  );

  test('绕过写入直接注入原始记录：按白名单重建，非法整条丢弃并累计 droppedInvalid', () async {
    final valid = appStarted();
    final badMessage = asMap(valid)..['message'] = 'x';
    final badExtra = asMap(valid)..['extra'] = <String, Object?>{'url': 'u'};
    final badSchema = asMap(valid)..['schemaVersion'] = 0;
    final badStack = asMap(valid)..['stackTrace'] = '#0 main';
    final badValue = asMap(valid)..['durationMs'] = -5;
    final badPlatform = asMap(valid)..['platform'] = 'sentinel';
    final okMap = asMap(valid);

    final package = newExporter(sinkDroppedInvalid: 1)
        .buildFromRawEvents(<Object?>[
          valid,
          okMap,
          valid.toJsonLine(),
          badMessage,
          badExtra,
          badSchema,
          badStack,
          badValue,
          badPlatform,
          'not json',
          42,
          null,
          '{"a":1}',
        ], files: 4);

    expect(package.counts.events, 3);
    expect(package.counts.droppedInvalid, 11); // 1 条 sink 计数 + 10 条注入非法
    expect(package.counts.files, 4);
    expect(package.events, <Map<String, Object>>[
      valid.toJson(),
      valid.toJson(),
      valid.toJson(),
    ]);
    final decoded = jsonDecode(package.toText()) as Map<String, dynamic>;
    expect(decoded.keys.toSet(), logExportTopLevelKeys);
  });

  test('counts 边界：负数入参按 0 计，空目录导出为空诊断包', () async {
    final package = await newExporter(
      sinkDroppedQueue: -1,
      sinkDroppedInvalid: -2,
      preBootstrapDropped: -3,
    ).export();
    expect(package.events, isEmpty);
    expect(package.counts.events, 0);
    expect(package.counts.droppedQueue, 0);
    expect(package.counts.droppedInvalid, 0);
    expect(package.counts.droppedPreBootstrap, 0);
    expect(package.counts.files, 0);
    expect(
      RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$')
          .hasMatch(package.generatedAt),
      isTrue,
    );
    final decoded = jsonDecode(package.toText()) as Map<String, dynamic>;
    expect(decoded.keys.toSet(), logExportTopLevelKeys);
    expect(decoded['events'], isEmpty);
  });

  test('appVersion 未知或格式非法时省略顶层 appVersion 键', () async {
    for (final version in <String?>[null, '1.0', 'sentinel-app-version', '']) {
      final package = newExporter(appVersion: version)
          .buildFromRawEvents(const <Object?>[], files: 0);
      final decoded = jsonDecode(package.toText()) as Map<String, dynamic>;
      expect(decoded.containsKey('appVersion'), isFalse, reason: '$version');
      expect(logExportTopLevelKeys.containsAll(decoded.keys), isTrue);
    }
  });

  test('P1-25 哨兵零泄漏扫描：导出字节不含哨兵原文、自由文本键或 ***', () async {
    const sentinels = <String>[
      'https://sentinel-user:sentinel-pass@sentinel-host.example/sentinel-path?token=sentinel-token',
      'Authorization: Bearer sentinel-bearer',
      'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJzZW50aW5lbCJ9.sentinel-signature',
      'sentinel-user@example.com',
      '13800138000',
      r'C:\sentinel-dir\sentinel-file.json',
      'Cookie: session=sentinel-cookie',
      'sentinel-request-body',
      'sentinel-response-body',
      'sentinel-book-name',
      'sentinel-chapter-content',
      'sentinel-book-source-rule',
      'sentinel-source-script',
      'StateError: sentinel-exception-token',
      '#0 sentinel-stack-frame (file:///C:/sentinel-dir/app.dart:12)',
    ];
    const forbiddenKeys = <String>[
      'message',
      'msg',
      'extra',
      'metadata',
      'detail',
      'fields',
      'args',
      'data',
      'payload',
      'params',
      'headers',
      'requestHeaders',
      'responseHeaders',
      'requestBody',
      'responseBody',
      'body',
      'cookie',
      'cookies',
      'authorization',
      'token',
      'apiKey',
      'password',
      'secret',
      'url',
      'uri',
      'host',
      'hostname',
      'origin',
      'path',
      'filePath',
      'query',
      'fragment',
      'method',
      'account',
      'userId',
      'deviceId',
      'bookId',
      'bookName',
      'bookTitle',
      'chapterTitle',
      'chapterContent',
      'sourceName',
      'sourceUrl',
      'bookSource',
      'content',
      'bookSourceUrl',
      'error',
      'errorMessage',
      'errorText',
      'exception',
      'stack',
      'stackTrace',
      'trace',
      'cause',
    ];
    final allowedEventKeys = <String>{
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

    final validApp = appStarted();
    final validHttp = httpCompleted();
    final validCrash = unhandled();

    final forbiddenLines = <Map<String, Object?>>[
      // 禁例 1/2（契约 §12）：自由文本 + 禁止键。
      <String, Object?>{
        'schemaVersion': 1,
        'timestamp': '2027-01-02T08:30:00.000Z',
        'level': 'info',
        'module': 'http',
        'code': 'HTTP_COMPLETED',
        'requestId': 'r-7k2m9x4q',
        'statusCode': 0,
        'durationMs': 1,
        'message': 'GET ${sentinels[0]} 超时',
        'extra': <String, Object?>{'url': sentinels[0]},
      },
      <String, Object?>{
        'schemaVersion': 1,
        'timestamp': '2027-01-02T08:30:00.000Z',
        'level': 'error',
        'module': 'app',
        'code': 'UNHANDLED_ERROR',
        'errorCategory': 'unknown',
        'stackTrace': sentinels[14],
        'exception': sentinels[13],
      },
      // 合法事件白名单字段上叠加各类禁止键（含哨兵）。
      asMap(validApp)
        ..['url'] = sentinels[0]
        ..['uri'] = sentinels[0]
        ..['host'] = 'sentinel-host.example'
        ..['path'] = sentinels[5]
        ..['filePath'] = sentinels[5]
        ..['headers'] = <String, Object?>{'authorization': sentinels[1]}
        ..['requestHeaders'] = <String, Object?>{'cookie': sentinels[6]}
        ..['responseHeaders'] = <String, Object?>{'set-cookie': sentinels[6]}
        ..['cookie'] = sentinels[6]
        ..['cookies'] = sentinels[6]
        ..['authorization'] = sentinels[1]
        ..['token'] = 'sentinel-token'
        ..['apiKey'] = 'sentinel-api-key'
        ..['password'] = 'sentinel-password'
        ..['secret'] = 'sentinel-secret'
        ..['body'] = sentinels[7]
        ..['requestBody'] = sentinels[7]
        ..['responseBody'] = sentinels[8]
        ..['content'] = sentinels[10]
        ..['bookName'] = sentinels[9]
        ..['bookTitle'] = sentinels[9]
        ..['chapterTitle'] = 'sentinel-chapter-title'
        ..['chapterContent'] = sentinels[10]
        ..['bookSource'] = sentinels[11]
        ..['bookSourceUrl'] = sentinels[0]
        ..['sourceName'] = 'sentinel-source-name'
        ..['sourceUrl'] = sentinels[0]
        ..['account'] = 'sentinel-account'
        ..['userId'] = 'sentinel-user-id'
        ..['deviceId'] = 'sentinel-device-id'
        ..['bookId'] = 'sentinel-book-id'
        ..['email'] = sentinels[3]
        ..['phone'] = sentinels[4]
        ..['query'] = 'token=sentinel-token'
        ..['fragment'] = 'sentinel-fragment'
        ..['method'] = 'GET'
        ..['origin'] = 'https://sentinel-host.example'
        ..['metadata'] = <String, Object?>{'note': sentinels[12]}
        ..['detail'] = sentinels[12]
        ..['fields'] = <String, Object?>{'x': sentinels[12]}
        ..['args'] = <Object?>[sentinels[12]]
        ..['data'] = <String, Object?>{'x': sentinels[12]}
        ..['payload'] = sentinels[12]
        ..['params'] = <String, Object?>{'x': sentinels[12]}
        ..['msg'] = sentinels[12]
        ..['error'] = sentinels[13]
        ..['errorMessage'] = sentinels[13]
        ..['errorText'] = sentinels[13]
        ..['exception'] = sentinels[13]
        ..['stack'] = sentinels[14]
        ..['stackTrace'] = sentinels[14]
        ..['trace'] = sentinels[14]
        ..['cause'] = sentinels[13],
      // 哨兵塞入合法字段：格式/枚举非法 → 整条丢弃。
      asMap(validHttp)..['requestId'] = 'r-sentinel-user-pass-0001',
      asMap(validHttp)..['taskId'] = 't-sentinel-chapter-content',
      asMap(validApp)..['appVersion'] = 'sentinel-book-name',
      asMap(validApp)..['platform'] = 'sentinel-platform',
      asMap(validCrash)..['errorCategory'] = 'sentinel-category',
      asMap(validCrash)..['upstreamCode'] = 'E_SENTINEL_TOKEN',
      asMap(validApp)..['timestamp'] = sentinels[0],
      asMap(validApp)..['durationMs'] = 'sentinel-duration',
      asMap(validHttp)..['statusCode'] = 13800138000,
      // 序列化结果不得含 ***：字段值含 *** 视为非法格式。
      asMap(validApp)..['appVersion'] = '1.0.32+33***',
    ];

    await writeLines(logsDir, 'app-20270102-083000-001.jsonl', [
      validApp.toJsonLine().trim(),
      ...forbiddenLines.map(jsonEncode),
      validHttp.toJsonLine().trim(),
    ]);
    await writeLines(crashDir, 'crash-20270102-083000-001.jsonl', [
      validCrash.toJsonLine().trim(),
    ]);
    // 配置文件里的哨兵也不应进入诊断包。
    await File(joinPath(logsDir.path, 'preferences.json')).writeAsString(
      '{"schemaVersion":1,"diagnosticsEnabled":true,"note":"sentinel-preferences-note"}',
    );

    final exporter = LogExporter(
      logDirectory: logsDir,
      crashDirectory: crashDir,
      platform: LogPlatform.windows,
      appVersion: '1.0.32+33',
      clock: () => tExport,
      sinkDroppedQueue: 0,
      sinkDroppedInvalid: 0,
      preBootstrapDropped: 0,
    );
    final package = await exporter.export();
    final bytes = package.toBytes();
    final text = utf8.decode(bytes);
    final latin = latin1.decode(bytes);

    // ① 哨兵原值出现次数 = 0（UTF-8 文本与字节级 latin1 双重扫描）。
    for (final sentinel in sentinels) {
      expect(text.contains(sentinel), isFalse, reason: sentinel);
      expect(latin.contains(sentinel), isFalse, reason: sentinel);
    }
    expect(text.contains('sentinel-preferences-note'), isFalse);

    // ② 禁止/自由文本键出现次数 = 0。
    final decoded = jsonDecode(text) as Map<String, dynamic>;
    final keys = <String>{};
    collectKeys(decoded, keys);
    for (final key in forbiddenKeys) {
      expect(keys.contains(key), isFalse, reason: key);
    }
    expect(keys.any((k) => k.toLowerCase().contains('sentinel')), isFalse);

    // ③ 导出内容不出现 ***。
    expect(text.contains('***'), isFalse);

    // 只保留三条合法事件；非法行全部计入 droppedInvalid。
    expect(package.counts.events, 3);
    expect(package.counts.droppedInvalid, forbiddenLines.length);
    expect(package.counts.files, 2);
    expect(package.events.length, 3);
    expect(package.events[0], validApp.toJson());
    expect(package.events[1], validHttp.toJson());
    expect(package.events[2], validCrash.toJson());
    for (final event in package.events) {
      expect(event.keys.toSet().difference(allowedEventKeys), isEmpty);
    }
    expect(decoded.keys.toSet(), logExportTopLevelKeys);
  });
}
