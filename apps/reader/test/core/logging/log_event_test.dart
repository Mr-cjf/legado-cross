import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/logging/log_event.dart';

const String _tsText = '2027-01-02T08:30:00.000Z';
final DateTime _ts = DateTime.utc(2027, 1, 2, 8, 30);
final RegExp _tsPattern = RegExp(
  r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$',
);

Map<String, dynamic> _decode(String line) =>
    jsonDecode(line) as Map<String, dynamic>;

Map<String, Object?> _baseUnhandled() => <String, Object?>{
  'schemaVersion': 1,
  'timestamp': _tsText,
  'level': 'error',
  'module': 'app',
  'code': 'UNHANDLED_ERROR',
  'errorCategory': 'unknown',
};

Map<String, Object?> _baseHttp() => <String, Object?>{
  'schemaVersion': 1,
  'timestamp': _tsText,
  'level': 'info',
  'module': 'http',
  'code': 'HTTP_COMPLETED',
  'requestId': 'r-7k2m9x4q',
  'statusCode': 200,
  'durationMs': 10,
};

Map<LogCode, Map<String, Object?>> _minimalJsonByCode() =>
    <LogCode, Map<String, Object?>>{
      LogCode.appStarted: <String, Object?>{
        'schemaVersion': 1,
        'timestamp': _tsText,
        'level': 'info',
        'module': 'app',
        'code': 'APP_STARTED',
      },
      LogCode.bootFailed: <String, Object?>{
        'schemaVersion': 1,
        'timestamp': _tsText,
        'level': 'error',
        'module': 'bootstrap',
        'code': 'BOOT_FAILED',
        'errorCategory': 'storage',
      },
      LogCode.httpCompleted: _baseHttp(),
      LogCode.sourceFailed: <String, Object?>{
        'schemaVersion': 1,
        'timestamp': _tsText,
        'level': 'warn',
        'module': 'source',
        'code': 'SOURCE_FAILED',
        'taskId': 'op-12',
        'errorCategory': 'timeout',
      },
      LogCode.parseFailed: <String, Object?>{
        'schemaVersion': 1,
        'timestamp': _tsText,
        'level': 'warn',
        'module': 'parser',
        'code': 'PARSE_FAILED',
        'taskId': 't-abcdefgh',
        'errorCategory': 'parse',
      },
      LogCode.jsFailed: <String, Object?>{
        'schemaVersion': 1,
        'timestamp': _tsText,
        'level': 'warn',
        'module': 'js',
        'code': 'JS_FAILED',
        'taskId': 't-abcdefgh',
        'errorCategory': 'js',
      },
      LogCode.uiStall: <String, Object?>{
        'schemaVersion': 1,
        'timestamp': _tsText,
        'level': 'warn',
        'module': 'performance',
        'code': 'UI_STALL',
        'durationMs': 250,
      },
      LogCode.unhandledError: _baseUnhandled(),
    };

final Map<LogCode, LogEvent Function()> _minimalFactories =
    <LogCode, LogEvent Function()>{
      LogCode.appStarted: () => LogEvent.appStarted(timestamp: _ts),
      LogCode.bootFailed: () => LogEvent.bootFailed(
        level: LogLevel.error,
        errorCategory: LogErrorCategory.storage,
        timestamp: _ts,
      ),
      LogCode.httpCompleted: () => LogEvent.httpCompleted(
        level: LogLevel.info,
        requestId: 'r-7k2m9x4q',
        statusCode: 200,
        durationMs: 10,
        timestamp: _ts,
      ),
      LogCode.sourceFailed: () => LogEvent.sourceFailed(
        level: LogLevel.warn,
        taskId: 'op-12',
        errorCategory: LogErrorCategory.timeout,
        timestamp: _ts,
      ),
      LogCode.parseFailed: () => LogEvent.parseFailed(
        level: LogLevel.warn,
        taskId: 't-abcdefgh',
        errorCategory: LogErrorCategory.parse,
        timestamp: _ts,
      ),
      LogCode.jsFailed: () => LogEvent.jsFailed(
        level: LogLevel.warn,
        taskId: 't-abcdefgh',
        errorCategory: LogErrorCategory.js,
        timestamp: _ts,
      ),
      LogCode.uiStall: () => LogEvent.uiStall(durationMs: 250, timestamp: _ts),
      LogCode.unhandledError: () => LogEvent.unhandledError(
        level: LogLevel.error,
        errorCategory: LogErrorCategory.unknown,
        timestamp: _ts,
      ),
    };

final Map<LogCode, LogEvent Function()> _fullFactories =
    <LogCode, LogEvent Function()>{
      LogCode.appStarted: () => LogEvent.appStarted(
        timestamp: _ts,
        durationMs: 820,
        platform: LogPlatform.windows,
        appVersion: '1.0.32+33',
      ),
      LogCode.bootFailed: () => LogEvent.bootFailed(
        level: LogLevel.fatal,
        errorCategory: LogErrorCategory.storage,
        timestamp: _ts,
        durationMs: 10,
        platform: LogPlatform.linux,
        appVersion: '1.0.32+33',
      ),
      LogCode.httpCompleted: () => LogEvent.httpCompleted(
        level: LogLevel.warn,
        requestId: 'r-7k2m9x4q',
        statusCode: 0,
        durationMs: 135,
        timestamp: _ts,
        taskId: 'op-12',
        upstreamCode: LogUpstreamCode.timeout,
        retryCount: 1,
        errorCategory: LogErrorCategory.timeout,
      ),
      LogCode.sourceFailed: () => LogEvent.sourceFailed(
        level: LogLevel.error,
        taskId: 't-abcdefgh',
        errorCategory: LogErrorCategory.js,
        timestamp: _ts,
        requestId: 'r-abcdefgh',
        upstreamCode: LogUpstreamCode.jsException,
        durationMs: 5,
        retryCount: 2,
      ),
      LogCode.parseFailed: () => LogEvent.parseFailed(
        level: LogLevel.warn,
        taskId: 't-abcdefgh',
        errorCategory: LogErrorCategory.parse,
        timestamp: _ts,
        requestId: 'r-abcdefgh',
        upstreamCode: LogUpstreamCode.ruleMissing,
        durationMs: 5,
      ),
      LogCode.jsFailed: () => LogEvent.jsFailed(
        level: LogLevel.error,
        taskId: 't-abcdefgh',
        errorCategory: LogErrorCategory.js,
        timestamp: _ts,
        requestId: 'r-abcdefgh',
        upstreamCode: LogUpstreamCode.jsException,
        durationMs: 5,
      ),
      LogCode.uiStall: () => LogEvent.uiStall(
        durationMs: 250,
        timestamp: _ts,
        platform: LogPlatform.android,
        appVersion: '1.0.32+33',
      ),
      LogCode.unhandledError: () => LogEvent.unhandledError(
        level: LogLevel.fatal,
        errorCategory: LogErrorCategory.unknown,
        timestamp: _ts,
        requestId: 'r-abcdefgh',
        taskId: 'op-7',
        upstreamCode: LogUpstreamCode.http,
        platform: LogPlatform.windows,
        appVersion: '1.0.32+33',
      ),
    };

const Map<LogCode, List<String>> _expectedMinimalKeys =
    <LogCode, List<String>>{
      LogCode.appStarted: <String>[
        'code',
        'level',
        'module',
        'schemaVersion',
        'timestamp',
      ],
      LogCode.bootFailed: <String>[
        'code',
        'errorCategory',
        'level',
        'module',
        'schemaVersion',
        'timestamp',
      ],
      LogCode.httpCompleted: <String>[
        'code',
        'durationMs',
        'level',
        'module',
        'requestId',
        'schemaVersion',
        'statusCode',
        'timestamp',
      ],
      LogCode.sourceFailed: <String>[
        'code',
        'errorCategory',
        'level',
        'module',
        'schemaVersion',
        'taskId',
        'timestamp',
      ],
      LogCode.parseFailed: <String>[
        'code',
        'errorCategory',
        'level',
        'module',
        'schemaVersion',
        'taskId',
        'timestamp',
      ],
      LogCode.jsFailed: <String>[
        'code',
        'errorCategory',
        'level',
        'module',
        'schemaVersion',
        'taskId',
        'timestamp',
      ],
      LogCode.uiStall: <String>[
        'code',
        'durationMs',
        'level',
        'module',
        'schemaVersion',
        'timestamp',
      ],
      LogCode.unhandledError: <String>[
        'code',
        'errorCategory',
        'level',
        'module',
        'schemaVersion',
        'timestamp',
      ],
    };

const Map<LogCode, List<String>> _expectedFullKeys = <LogCode, List<String>>{
  LogCode.appStarted: <String>[
    'appVersion',
    'code',
    'durationMs',
    'level',
    'module',
    'platform',
    'schemaVersion',
    'timestamp',
  ],
  LogCode.bootFailed: <String>[
    'appVersion',
    'code',
    'durationMs',
    'errorCategory',
    'level',
    'module',
    'platform',
    'schemaVersion',
    'timestamp',
  ],
  LogCode.httpCompleted: <String>[
    'code',
    'durationMs',
    'errorCategory',
    'level',
    'module',
    'requestId',
    'retryCount',
    'schemaVersion',
    'statusCode',
    'taskId',
    'timestamp',
    'upstreamCode',
  ],
  LogCode.sourceFailed: <String>[
    'code',
    'durationMs',
    'errorCategory',
    'level',
    'module',
    'requestId',
    'retryCount',
    'schemaVersion',
    'taskId',
    'timestamp',
    'upstreamCode',
  ],
  LogCode.parseFailed: <String>[
    'code',
    'durationMs',
    'errorCategory',
    'level',
    'module',
    'requestId',
    'schemaVersion',
    'taskId',
    'timestamp',
    'upstreamCode',
  ],
  LogCode.jsFailed: <String>[
    'code',
    'durationMs',
    'errorCategory',
    'level',
    'module',
    'requestId',
    'schemaVersion',
    'taskId',
    'timestamp',
    'upstreamCode',
  ],
  LogCode.uiStall: <String>[
    'appVersion',
    'code',
    'durationMs',
    'level',
    'module',
    'platform',
    'schemaVersion',
    'timestamp',
  ],
  LogCode.unhandledError: <String>[
    'appVersion',
    'code',
    'errorCategory',
    'level',
    'module',
    'platform',
    'requestId',
    'schemaVersion',
    'taskId',
    'timestamp',
    'upstreamCode',
  ],
};

const Map<LogField, Object> _sampleFieldValues = <LogField, Object>{
  LogField.requestId: 'r-abcdefgh',
  LogField.taskId: 't-abcdefgh',
  LogField.statusCode: 200,
  LogField.upstreamCode: 'E_HTTP',
  LogField.durationMs: 5,
  LogField.retryCount: 2,
  LogField.errorCategory: 'unknown',
  LogField.platform: 'windows',
  LogField.appVersion: '1.0.32+33',
};

Matcher _throwsValidation = throwsA(isA<LogValidationException>());

void _expectValidLine(LogEvent event) {
  final line = event.toJsonLine();
  expect(line.endsWith('\n'), isTrue);
  expect(line.startsWith('{'), isTrue);
  expect(line.contains('\r'), isFalse);
  expect(utf8.encode(line).length, lessThanOrEqualTo(logMaxLineBytes));
  final decoded = _decode(line);
  final keys = decoded.keys.toList();
  final expectedSorted = <String>[
    'schemaVersion',
    'timestamp',
    'level',
    'module',
    'code',
    ...event.code.allowedFields.map((field) => field.name),
  ]..sort();
  expect(keys, orderedEquals(keys.toList()..sort()));
  for (final key in keys) {
    expect(expectedSorted, contains(key));
  }
  for (final field in event.code.requiredFields) {
    expect(keys, contains(field.name));
  }
  expect(decoded['schemaVersion'], 1);
  expect(decoded['level'], event.level.wireName);
  expect(decoded['module'], event.code.fixedModule.wireName);
  expect(decoded['code'], event.code.wireName);
  expect(_tsPattern.hasMatch(decoded['timestamp'] as String), isTrue);
  expect(decoded.values.any((value) => value == null), isFalse);
  expect(line, isNot(contains(': ')));
  expect(event.module, event.code.fixedModule);
  final parsed = LogEvent.tryParseJsonLine(line);
  expect(parsed, event);
  expect(parsed!.toJsonLine(), line);
  expect(LogEvent.fromJson(decoded.cast<String, Object?>()), event);
}

void main() {
  group('契约常量与枚举', () {
    test('schemaVersion 与上限常量', () {
      expect(logSchemaVersion, 1);
      expect(LogEvent.schemaVersion, 1);
      expect(logMaxLineBytes, 4096);
      expect(LogEvent.maxLineBytes, 4096);
      expect(logMaxDurationMs, 3600000);
      expect(logMaxRetryCount, 100);
      final event = LogEvent.appStarted(timestamp: _ts);
      expect(event.toJson()['schemaVersion'], 1);
    });

    test('LogLevel 5 个值、权重与线值', () {
      expect(LogLevel.values.map((e) => e.wireName).toList(), <String>[
        'debug',
        'info',
        'warn',
        'error',
        'fatal',
      ]);
      expect(LogLevel.values.map((e) => e.weight).toList(), <int>[
        0,
        1,
        2,
        3,
        4,
      ]);
      expect(LogLevel.tryParse('warn'), LogLevel.warn);
      expect(LogLevel.tryParse('WARN'), isNull);
      expect(LogLevel.tryParse(2), isNull);
      expect(LogLevel.tryParse(null), isNull);
    });

    test('LogModule 7 个值', () {
      expect(LogModule.values.map((e) => e.wireName).toList(), <String>[
        'app',
        'bootstrap',
        'http',
        'source',
        'parser',
        'js',
        'performance',
      ]);
      expect(LogModule.tryParse('performance'), LogModule.performance);
      expect(LogModule.tryParse('other'), isNull);
    });

    test('LogCode 8 个值与固定模块', () {
      expect(LogCode.values.map((e) => e.wireName).toList(), <String>[
        'APP_STARTED',
        'BOOT_FAILED',
        'HTTP_COMPLETED',
        'SOURCE_FAILED',
        'PARSE_FAILED',
        'JS_FAILED',
        'UI_STALL',
        'UNHANDLED_ERROR',
      ]);
      expect(
        LogCode.values.map((e) => e.fixedModule.wireName).toList(),
        <String>[
          'app',
          'bootstrap',
          'http',
          'source',
          'parser',
          'js',
          'performance',
          'app',
        ],
      );
      expect(LogCode.tryParse('APP_STARTED'), LogCode.appStarted);
      expect(LogCode.tryParse('UNKNOWN_EVENT'), isNull);
    });

    test('errorCategory 19 个值', () {
      expect(
        LogErrorCategory.values.map((e) => e.wireName).toList(),
        <String>[
          'timeout',
          'dns',
          'tls',
          'reset',
          'before_header',
          'refused',
          'unreachable',
          'interrupted',
          'connection',
          'http',
          'risk',
          'parse',
          'js',
          'capability',
          'storage',
          'permission',
          'cancelled',
          'crypto',
          'unknown',
        ],
      );
      expect(LogErrorCategory.tryParse('before_header'), LogErrorCategory.beforeHeader);
      expect(
        LogErrorCategory.values.map((e) => e.wireName).toSet().length,
        19,
      );
    });

    test('platform 六端 + unknown', () {
      expect(LogPlatform.values.map((e) => e.wireName).toList(), <String>[
        'android',
        'ios',
        'windows',
        'macos',
        'linux',
        'harmonyos',
        'unknown',
      ]);
    });

    test('upstreamCode 白名单 26 个且符合 E_* 固定码', () {
      expect(LogUpstreamCode.values.length, 26);
      expect(
        LogUpstreamCode.values.map((e) => e.wireName).toSet().length,
        26,
      );
      expect(
        LogUpstreamCode.values.every((e) => e.wireName.startsWith('E_')),
        isTrue,
      );
      expect(
        LogUpstreamCode.values.map((e) => e.wireName).toSet(),
        <String>{
          'E_CAPABILITY_UNSUPPORTED',
          'E_CLASS_UNSUPPORTED',
          'E_MEMBER_UNSUPPORTED',
          'E_OVERLOAD_NOT_FOUND',
          'E_PERMISSION_DENIED',
          'E_JS_EXCEPTION',
          'E_HTTP',
          'E_RISK_CONTROL',
          'E_CRYPTO',
          'E_STORAGE',
          'E_RESOURCE_LIMIT',
          'E_TIMEOUT',
          'E_BUDGET_EXCEEDED',
          'E_HOST_TIMEOUT',
          'E_CANCELLED',
          'E_RULE_MISSING',
          'E_NO_MATCH',
          'E_WEBVIEW_UNAVAILABLE',
          'E_WEBVIEW_INVALID_REQUEST',
          'E_WEBVIEW_PAYLOAD_TOO_LARGE',
          'E_WEBVIEW_TIMEOUT',
          'E_WEBVIEW_RENDER_FAILED',
          'E_WEBVIEW_INVALID_RESPONSE',
          'E_WEBVIEW_BROWSER_CANCELLED',
          'E_WEBVIEW_BROWSER_TIMEOUT',
          'E_WEBVIEW_BROWSER_UNAVAILABLE',
        },
      );
      expect(LogUpstreamCode.tryParse('E_WEBVIEW_TIMEOUT'), LogUpstreamCode.webViewTimeout);
      expect(LogUpstreamCode.tryParse('risk_control'), isNull);
    });

    test('每事件允许级别表与契约第 4 节一致', () {
      expect(LogCode.appStarted.allowedLevels, <LogLevel>{LogLevel.info});
      expect(LogCode.bootFailed.allowedLevels, <LogLevel>{
        LogLevel.error,
        LogLevel.fatal,
      });
      expect(LogCode.httpCompleted.allowedLevels, <LogLevel>{
        LogLevel.info,
        LogLevel.warn,
        LogLevel.error,
      });
      expect(LogCode.sourceFailed.allowedLevels, <LogLevel>{
        LogLevel.warn,
        LogLevel.error,
      });
      expect(LogCode.parseFailed.allowedLevels, <LogLevel>{
        LogLevel.warn,
        LogLevel.error,
      });
      expect(LogCode.jsFailed.allowedLevels, <LogLevel>{
        LogLevel.warn,
        LogLevel.error,
      });
      expect(LogCode.uiStall.allowedLevels, <LogLevel>{LogLevel.warn});
      expect(LogCode.unhandledError.allowedLevels, <LogLevel>{
        LogLevel.error,
        LogLevel.fatal,
      });
    });

    test('每事件允许字段/必填字段表与契约第 4 节一致', () {
      expect(LogCode.appStarted.allowedFields, <LogField>{
        LogField.durationMs,
        LogField.platform,
        LogField.appVersion,
      });
      expect(LogCode.appStarted.requiredFields, isEmpty);
      expect(LogCode.bootFailed.requiredFields, <LogField>{
        LogField.errorCategory,
      });
      expect(LogCode.httpCompleted.requiredFields, <LogField>{
        LogField.requestId,
        LogField.statusCode,
        LogField.durationMs,
      });
      expect(LogCode.httpCompleted.allowedFields, isNot(contains(LogField.platform)));
      expect(LogCode.httpCompleted.allowedFields, isNot(contains(LogField.appVersion)));
      expect(LogCode.sourceFailed.requiredFields, <LogField>{
        LogField.taskId,
        LogField.errorCategory,
      });
      expect(LogCode.parseFailed.requiredFields, <LogField>{
        LogField.taskId,
        LogField.errorCategory,
      });
      expect(LogCode.parseFailed.allowedFields, isNot(contains(LogField.retryCount)));
      expect(LogCode.jsFailed.requiredFields, <LogField>{
        LogField.taskId,
        LogField.errorCategory,
      });
      expect(LogCode.jsFailed.allowedFields, isNot(contains(LogField.retryCount)));
      expect(LogCode.uiStall.requiredFields, <LogField>{LogField.durationMs});
      expect(LogCode.unhandledError.requiredFields, <LogField>{
        LogField.errorCategory,
      });
      expect(
        LogCode.unhandledError.allowedFields,
        isNot(contains(LogField.durationMs)),
      );
    });
  });

  group('8 事件构造与序列化', () {
    for (final code in LogCode.values) {
      test('$code 最小必填字段集合与合法 JSONL', () {
        final event = _minimalFactories[code]!();
        expect(event.code, code);
        expect(
          _decode(event.toJsonLine()).keys.toList(),
          orderedEquals(_expectedMinimalKeys[code]!),
        );
        _expectValidLine(event);
      });

      test('$code 全部可选字段集合与合法 JSONL', () {
        final event = _fullFactories[code]!();
        expect(
          _decode(event.toJsonLine()).keys.toList(),
          orderedEquals(_expectedFullKeys[code]!),
        );
        _expectValidLine(event);
      });

      test('$code 最小 JSON 可往返', () {
        final event = _minimalFactories[code]!();
        final parsed = LogEvent.fromJson(_minimalJsonByCode()[code]!);
        expect(parsed, event);
        expect(parsed.toJsonLine(), event.toJsonLine());
      });

      test('$code 仅允许表内键：表外字段一律拒绝', () {
        for (final field in LogField.values) {
          if (code.allowedFields.contains(field)) continue;
          final json = Map<String, Object?>.from(_minimalJsonByCode()[code]!)
            ..[field.name] = _sampleFieldValues[field];
          expect(
            () => LogEvent.fromJson(json),
            _throwsValidation,
            reason: '$code 不应允许 ${field.name}',
          );
          expect(LogEvent.tryFromJson(json), isNull);
        }
      });

      test('$code 必填字段缺失整条拒绝', () {
        for (final field in code.requiredFields) {
          final json = Map<String, Object?>.from(_minimalJsonByCode()[code]!)
            ..remove(field.name);
          expect(
            () => LogEvent.fromJson(json),
            _throwsValidation,
            reason: '$code 缺少必填 ${field.name}',
          );
          expect(LogEvent.tryFromJson(json), isNull);
        }
      });

      test('$code 允许级别表强制校验', () {
        for (final level in LogLevel.values) {
          final json = Map<String, Object?>.from(_minimalJsonByCode()[code]!)
            ..['level'] = level.wireName;
          if (code.allowedLevels.contains(level)) {
            expect(LogEvent.tryFromJson(json), isNotNull);
          } else {
            expect(
              () => LogEvent.fromJson(json),
              _throwsValidation,
              reason: '$code 不应允许级别 ${level.wireName}',
            );
            expect(LogEvent.tryFromJson(json), isNull);
          }
        }
      });

      test('$code module 必须等于固定模块', () {
        for (final module in LogModule.values) {
          if (module == code.fixedModule) continue;
          final json = Map<String, Object?>.from(_minimalJsonByCode()[code]!)
            ..['module'] = module.wireName;
          expect(
            () => LogEvent.fromJson(json),
            _throwsValidation,
            reason: '$code 不应允许模块 ${module.wireName}',
          );
        }
        final json = Map<String, Object?>.from(_minimalJsonByCode()[code]!)
          ..remove('module');
        expect(() => LogEvent.fromJson(json), _throwsValidation);
      });
    }

    test('toJson 返回新 Map，修改不影响事件（不可变）', () {
      final event = _fullFactories[LogCode.httpCompleted]!();
      final map = event.toJson();
      map['code'] = 'HACKED';
      map['message'] = 'should not persist';
      final again = event.toJson();
      expect(again['code'], 'HTTP_COMPLETED');
      expect(again.containsKey('message'), isFalse);
      expect(again.keys.toList(), orderedEquals(event.toJson().keys.toList()));
    });

    test('从 JSON 重建时 durationMs 越界截断、retryCount 越界截断或省略', () {
      final json = _baseHttp()
        ..['durationMs'] = 99999999
        ..['retryCount'] = 1000;
      final event = LogEvent.fromJson(json);
      expect(event.durationMs, 3600000);
      expect(event.retryCount, 100);
      final zeroRetry = _baseHttp()..['retryCount'] = 0;
      final noRetry = LogEvent.fromJson(zeroRetry);
      expect(noRetry.retryCount, isNull);
      expect(noRetry.toJson().containsKey('retryCount'), isFalse);
    });
  });

  group('禁止字段与禁止内容', () {
    const List<String> forbiddenKeys = <String>[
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

    for (final key in forbiddenKeys) {
      test('未知/禁止键 $key 被拒绝', () {
        final json = _baseUnhandled()..[key] = 'sentinel-value';
        expect(() => LogEvent.fromJson(json), _throwsValidation);
        expect(LogEvent.tryFromJson(json), isNull);
      });
    }

    test('契约第 12 节两条禁例行解析失败', () {
      const leak1 =
          '{"schemaVersion":1,"timestamp":"2027-01-02T08:30:00.000Z","level":"info",'
          '"module":"http","code":"HTTP_COMPLETED","message":"GET '
          'https://user:pass@example.com/book?token=abc 超时",'
          '"extra":{"url":"https://example.com"}}';
      const leak2 =
          '{"schemaVersion":1,"timestamp":"2027-01-02T08:30:00.000Z","level":"error",'
          '"module":"app","code":"UNHANDLED_ERROR","errorCategory":"unknown",'
          '"stackTrace":"#0 main (file:///C:/Users/name/app.dart:12)",'
          '"exception":"StateError: token=abc"}';
      expect(LogEvent.tryParseJsonLine(leak1), isNull);
      expect(LogEvent.tryParseJsonLine(leak2), isNull);
    });

    test('校验异常不携带原始敏感值', () {
      const sentinel = 'https://sentinel-user:sentinel-pass@sentinel-host.example/path';
      final json = _baseUnhandled()..['message'] = sentinel;
      try {
        LogEvent.fromJson(json);
        fail('应当抛出 LogValidationException');
      } on LogValidationException catch (error) {
        expect(error.toString(), isNot(contains('sentinel')));
        expect(error.reason, 'unknown_or_disallowed_field');
      }
      expect(
        () => LogEvent.httpCompleted(
          level: LogLevel.info,
          requestId: sentinel,
          statusCode: 200,
          durationMs: 1,
          timestamp: _ts,
        ),
        throwsA(
          isA<LogValidationException>().having(
            (error) => error.reason,
            'reason',
            'invalid_request_id',
          ),
        ),
      );
    });

    test('非法 JSON、非对象与空行解析返回 null', () {
      expect(LogEvent.tryParseJsonLine(''), isNull);
      expect(LogEvent.tryParseJsonLine('not-json'), isNull);
      expect(LogEvent.tryParseJsonLine('[]'), isNull);
      expect(LogEvent.tryParseJsonLine('null'), isNull);
      expect(LogEvent.tryParseJsonLine('{"code":'), isNull);
      expect(LogEvent.tryFromJson(<Object?>[]), isNull);
      expect(LogEvent.tryFromJson(null), isNull);
      expect(LogEvent.tryFromJson('string'), isNull);
    });
  });

  group('公共字段校验', () {
    test('schemaVersion 只允许整数 1', () {
      for (final bad in <Object?>[0, 2, '1', 1.0, null, true]) {
        final json = _baseUnhandled()..['schemaVersion'] = bad;
        expect(
          () => LogEvent.fromJson(json),
          _throwsValidation,
          reason: 'schemaVersion=$bad 应被拒绝',
        );
      }
      final missing = _baseUnhandled()..remove('schemaVersion');
      expect(() => LogEvent.fromJson(missing), _throwsValidation);
      final doubleOne = _baseUnhandled()..['schemaVersion'] = 1.0;
      expect(LogEvent.tryFromJson(doubleOne), isNull);
    });

    test('code/level 非法值拒绝', () {
      final badCode = _baseUnhandled()..['code'] = 'NOT_A_CODE';
      expect(() => LogEvent.fromJson(badCode), _throwsValidation);
      final nonStringCode = _baseUnhandled()..['code'] = 1;
      expect(() => LogEvent.fromJson(nonStringCode), _throwsValidation);
      final missingCode = _baseUnhandled()..remove('code');
      expect(() => LogEvent.fromJson(missingCode), _throwsValidation);
      for (final bad in <Object?>['fatal2', 'INFO', '', 3, null]) {
        final json = _baseUnhandled()..['level'] = bad;
        expect(() => LogEvent.fromJson(json), _throwsValidation);
      }
      final missingLevel = _baseUnhandled()..remove('level');
      expect(() => LogEvent.fromJson(missingLevel), _throwsValidation);
    });

    test('timestamp 仅允许 UTC 毫秒精度格式', () {
      for (final bad in <Object?>[
        '2027-01-02T08:30:00Z',
        '2027-01-02T08:30:00.000+00:00',
        '2027-01-02 08:30:00.000Z',
        '2027-1-2T08:30:00.000Z',
        '2027-01-02T08:30:00.000z',
        '2027-13-01T08:30:00.000Z',
        '2027-02-30T08:30:00.000Z',
        '2027-01-02T08:30:00.000Z\n',
        '2027-01-02T08:30:00.1234Z',
        '',
        1700000000000,
        null,
      ]) {
        final json = _baseUnhandled()..['timestamp'] = bad;
        expect(
          () => LogEvent.fromJson(json),
          _throwsValidation,
          reason: 'timestamp=$bad 应被拒绝',
        );
      }
      final missing = _baseUnhandled()..remove('timestamp');
      expect(() => LogEvent.fromJson(missing), _throwsValidation);
      final ok = _baseUnhandled()..['timestamp'] = '2027-01-02T08:30:12.345Z';
      final event = LogEvent.fromJson(ok);
      expect(event.timestamp, DateTime.utc(2027, 1, 2, 8, 30, 12, 345));
      expect(event.timestamp.isUtc, isTrue);
    });

    test('构造时时间归一化为 UTC 毫秒（截断亚毫秒、转换本地时间）', () {
      final truncated = LogEvent.appStarted(
        timestamp: DateTime.utc(2027, 1, 2, 8, 30, 0, 123, 456),
      );
      expect(truncated.timestamp, DateTime.utc(2027, 1, 2, 8, 30, 0, 123));
      expect(truncated.timestamp.isUtc, isTrue);
      expect(_decode(truncated.toJsonLine())['timestamp'], '2027-01-02T08:30:00.123Z');

      final localInput = DateTime.utc(2027, 1, 2, 8, 30, 0, 123).toLocal();
      final converted = LogEvent.appStarted(timestamp: localInput);
      expect(converted.timestamp.isUtc, isTrue);
      expect(converted.timestamp, DateTime.utc(2027, 1, 2, 8, 30, 0, 123));
      expect(_decode(converted.toJsonLine())['timestamp'], '2027-01-02T08:30:00.123Z');
    });

    test('无 timestamp 参数时取当前 UTC 时间', () {
      final before = DateTime.now().toUtc();
      final event = LogEvent.appStarted();
      final after = DateTime.now().toUtc();
      expect(event.timestamp.isUtc, isTrue);
      expect(event.timestamp.microsecond, 0);
      expect(event.timestamp.isBefore(before.subtract(const Duration(seconds: 1))), isFalse);
      expect(event.timestamp.isAfter(after.add(const Duration(seconds: 1))), isFalse);
    });
  });

  group('数值范围与截断', () {
    test('durationMs 0–3600000：超过截断为 3600000', () {
      final cases = <int, int>{
        0: 0,
        1: 1,
        3600000: 3600000,
        3600001: 3600000,
        999999999: 3600000,
      };
      for (final entry in cases.entries) {
        final event = LogEvent.appStarted(timestamp: _ts, durationMs: entry.key);
        expect(event.durationMs, entry.value, reason: 'durationMs=${entry.key}');
        expect(_decode(event.toJsonLine())['durationMs'], entry.value);
      }
    });

    test('durationMs 小于 0 拒写（构造与 JSON 解析均抛固定原因码）', () {
      for (final bad in <int>[-1, -999, -3600000]) {
        expect(
          () => LogEvent.appStarted(timestamp: _ts, durationMs: bad),
          throwsA(
            isA<LogValidationException>().having(
              (error) => error.reason,
              'reason',
              'invalid_duration_ms',
            ),
          ),
          reason: 'durationMs=$bad',
        );
        final json = _baseHttp()..['durationMs'] = bad;
        expect(() => LogEvent.fromJson(json), _throwsValidation);
        expect(LogEvent.tryFromJson(json), isNull);
        final appJson = _minimalJsonByCode()[LogCode.appStarted]!
          ..['durationMs'] = bad;
        expect(
          () => LogEvent.fromJson(appJson),
          throwsA(
            isA<LogValidationException>().having(
              (error) => error.reason,
              'reason',
              'invalid_duration_ms',
            ),
          ),
        );
        expect(LogEvent.tryFromJson(appJson), isNull);
      }
    });

    test('retryCount 1–100：超过截断为 100，小于 1 省略键', () {
      LogEvent withRetry(int? retry) => LogEvent.httpCompleted(
        level: LogLevel.info,
        requestId: 'r-7k2m9x4q',
        statusCode: 200,
        durationMs: 10,
        retryCount: retry,
        timestamp: _ts,
      );
      expect(withRetry(null).retryCount, isNull);
      expect(withRetry(null).toJson().containsKey('retryCount'), isFalse);
      expect(withRetry(1).retryCount, 1);
      expect(withRetry(100).retryCount, 100);
      expect(withRetry(101).retryCount, 100);
      expect(withRetry(1000000).retryCount, 100);
      expect(withRetry(0).retryCount, isNull);
      expect(withRetry(0).toJson().containsKey('retryCount'), isFalse);
      expect(withRetry(-3).retryCount, isNull);
      expect(withRetry(-3).toJson().containsKey('retryCount'), isFalse);
      expect(_decode(withRetry(1000000).toJsonLine())['retryCount'], 100);
    });

    test('statusCode 仅 0 或 100–599，其余整条拒绝', () {
      for (final valid in <int>[0, 100, 101, 200, 404, 599]) {
        final event = LogEvent.httpCompleted(
          level: LogLevel.info,
          requestId: 'r-7k2m9x4q',
          statusCode: valid,
          durationMs: 10,
          timestamp: _ts,
        );
        expect(event.statusCode, valid);
      }
      for (final bad in <int>[-1, 1, 50, 99, 600, 601, 1000, 999999]) {
        expect(
          () => LogEvent.httpCompleted(
            level: LogLevel.info,
            requestId: 'r-7k2m9x4q',
            statusCode: bad,
            durationMs: 10,
            timestamp: _ts,
          ),
          _throwsValidation,
          reason: 'statusCode=$bad 应被拒绝',
        );
        final json = _baseHttp()..['statusCode'] = bad;
        expect(() => LogEvent.fromJson(json), _throwsValidation);
      }
      for (final badType in <Object?>['200', 200.0, null, true]) {
        final json = _baseHttp()..['statusCode'] = badType;
        expect(() => LogEvent.fromJson(json), _throwsValidation);
      }
    });

    test('数值字段类型必须是整数', () {
      final badDuration = _baseHttp()..['durationMs'] = '10';
      expect(() => LogEvent.fromJson(badDuration), _throwsValidation);
      final doubleDuration = _baseHttp()..['durationMs'] = 10.5;
      expect(() => LogEvent.fromJson(doubleDuration), _throwsValidation);
      final badRetry = _baseHttp()..['retryCount'] = '1';
      expect(() => LogEvent.fromJson(badRetry), _throwsValidation);
    });
  });

  group('扩展字段校验', () {
    test(r'requestId 格式 ^r-[0-9a-z]{8,32}$', () {
      final valid = <String>[
        'r-12345678',
        'r-abcdefgh',
        'r-7k2m9x4q',
        'r-${'a' * 32}',
        'r-0123456789abcdefghijklmnopqrstuv',
      ];
      for (final id in valid) {
        expect(isValidLogRequestId(id), isTrue, reason: id);
        final event = LogEvent.httpCompleted(
          level: LogLevel.info,
          requestId: id,
          statusCode: 200,
          durationMs: 10,
          timestamp: _ts,
        );
        expect(event.requestId, id);
      }
      final invalid = <String>[
        'r-1234567',
        'r-${'a' * 33}',
        'R-12345678',
        'r-1234567A',
        'x-12345678',
        'r-1234-678',
        'r-12345678\n',
        '',
        'r-',
        'r-1234567_',
      ];
      for (final id in invalid) {
        expect(isValidLogRequestId(id), isFalse, reason: id);
        expect(
          () => LogEvent.httpCompleted(
            level: LogLevel.info,
            requestId: id,
            statusCode: 200,
            durationMs: 10,
            timestamp: _ts,
          ),
          _throwsValidation,
          reason: id,
        );
      }
    });

    test(r'taskId 格式 ^t-[0-9a-z]{8,32}$ 或 ^op-\d{1,9}$', () {
      final valid = <String>[
        't-12345678',
        't-abcdefgh',
        't-${'z' * 32}',
        'op-0',
        'op-1',
        'op-12',
        'op-999999999',
      ];
      for (final id in valid) {
        expect(isValidLogTaskId(id), isTrue, reason: id);
        final event = LogEvent.sourceFailed(
          level: LogLevel.warn,
          taskId: id,
          errorCategory: LogErrorCategory.unknown,
          timestamp: _ts,
        );
        expect(event.taskId, id);
      }
      final invalid = <String>[
        't-1234567',
        't-${'z' * 33}',
        'T-12345678',
        't-1234567A',
        'x-12345678',
        'op-',
        'op-1234567890',
        'op-12a',
        'op--1',
        'op-12\n',
        't-12345678\n',
        'op-١٢',
      ];
      for (final id in invalid) {
        expect(isValidLogTaskId(id), isFalse, reason: id);
        expect(
          () => LogEvent.sourceFailed(
            level: LogLevel.warn,
            taskId: id,
            errorCategory: LogErrorCategory.unknown,
            timestamp: _ts,
          ),
          _throwsValidation,
          reason: id,
        );
      }
    });

    test('upstreamCode 只接受白名单 26 个', () {
      for (final code in LogUpstreamCode.values) {
        final event = LogEvent.sourceFailed(
          level: LogLevel.warn,
          taskId: 'op-1',
          errorCategory: LogErrorCategory.unknown,
          upstreamCode: code,
          timestamp: _ts,
        );
        expect(_decode(event.toJsonLine())['upstreamCode'], code.wireName);
      }
      for (final bad in <Object?>['E_UNKNOWN', 'E_FOO', 'risk_control', 'e_http', '', 1]) {
        final json = Map<String, Object?>.from(_minimalJsonByCode()[LogCode.sourceFailed]!)
          ..['upstreamCode'] = bad;
        expect(() => LogEvent.fromJson(json), _throwsValidation, reason: '$bad');
      }
    });

    test(r'appVersion 格式 ^\d+\.\d+\.\d+\+\d+$', () {
      for (final valid in <String>['1.0.32+33', '0.0.0+0', '10.20.30+400']) {
        expect(isValidLogAppVersion(valid), isTrue, reason: valid);
        final event = LogEvent.appStarted(timestamp: _ts, appVersion: valid);
        expect(event.appVersion, valid);
      }
      for (final invalid in <String>[
        '1.0.32',
        '1.0.32+',
        '1.0.32+33-beta',
        'v1.0.32+33',
        '1.0.32.4+5',
        '1.0+33',
        '1.0.32+33\n',
        '',
      ]) {
        expect(isValidLogAppVersion(invalid), isFalse, reason: invalid);
        expect(
          () => LogEvent.appStarted(timestamp: _ts, appVersion: invalid),
          _throwsValidation,
        );
      }
    });

    test('errorCategory / platform 枚举非法值拒绝', () {
      final badCategory = _baseUnhandled()..['errorCategory'] = 'other';
      expect(LogEvent.tryFromJson(badCategory), isNull);
      final badCategoryType = _baseUnhandled()..['errorCategory'] = 3;
      expect(LogEvent.tryFromJson(badCategoryType), isNull);
      final badPlatform = _baseUnhandled()..['platform'] = 'web';
      expect(LogEvent.tryFromJson(badPlatform), isNull);
      final badPlatformType = _baseUnhandled()..['platform'] = false;
      expect(LogEvent.tryFromJson(badPlatformType), isNull);
      final ok = _baseUnhandled()
        ..['errorCategory'] = 'before_header'
        ..['platform'] = 'harmonyos';
      final event = LogEvent.fromJson(ok);
      expect(event.errorCategory, LogErrorCategory.beforeHeader);
      expect(event.platform, LogPlatform.harmonyos);
    });

    test('扩展字段为 null 值时拒绝（null 不写键）', () {
      final withNullTask = _baseHttp()..['taskId'] = null;
      expect(LogEvent.tryFromJson(withNullTask), isNull);
      final withNullRequest = _baseUnhandled()..['requestId'] = null;
      expect(LogEvent.tryFromJson(withNullRequest), isNull);
      final withNullCategory = _baseUnhandled()..['errorCategory'] = null;
      expect(LogEvent.tryFromJson(withNullCategory), isNull);
    });
  });

  group('JSONL 格式与单行上限', () {
    test('契约第 11 节三条合法示例可解析且规范化后逐字节一致', () {
      const examples = <String>[
        '{"appVersion":"1.0.32+33","code":"APP_STARTED","durationMs":820,"level":"info","module":"app","platform":"windows","schemaVersion":1,"timestamp":"2027-01-02T08:30:00.000Z"}',
        '{"code":"HTTP_COMPLETED","durationMs":135,"errorCategory":"timeout","level":"warn","module":"http","requestId":"r-7k2m9x4q","retryCount":1,"schemaVersion":1,"statusCode":0,"timestamp":"2027-01-02T08:30:12.345Z"}',
        '{"code":"UNHANDLED_ERROR","errorCategory":"unknown","level":"error","module":"app","schemaVersion":1,"timestamp":"2027-01-02T08:31:02.118Z"}',
      ];
      for (final example in examples) {
        final event = LogEvent.tryParseJsonLine(example);
        expect(event, isNotNull, reason: example);
        expect(event!.toJsonLine(), '$example\n');
        expect(_decode(event.toJsonLine()).keys.toList(),
            orderedEquals(_decode(example).keys.toList()));
      }
      final http = LogEvent.tryParseJsonLine(examples[1])!;
      expect(http.timestamp, DateTime.utc(2027, 1, 2, 8, 30, 12, 345));
      expect(http.code, LogCode.httpCompleted);
      expect(http.level, LogLevel.warn);
      expect(http.statusCode, 0);
      expect(http.retryCount, 1);
      expect(http.errorCategory, LogErrorCategory.timeout);
    });

    test('键按字典序、紧凑、单行、无 BOM、UTF-8 且以 \\n 结尾', () {
      for (final code in LogCode.values) {
        final line = _fullFactories[code]!().toJsonLine();
        expect(line.substring(0, line.length - 1).contains('\n'), isFalse);
        expect(line.endsWith('\n'), isTrue);
        expect(line.codeUnitAt(0), 0x7b); // '{'，无 BOM
        expect(line.contains('": '), isFalse);
        expect(line.contains(', '), isFalse);
        final keys = _decode(line).keys.toList();
        expect(keys, orderedEquals(keys.toList()..sort()));
        expect(utf8.decode(utf8.encode(line)), line);
      }
    });

    test('单行 UTF-8 超过 4096 字节拒写：恰好 4096 通过、4097 抛错', () {
      LogEvent build(int digits) => LogEvent.appStarted(
        timestamp: _ts,
        appVersion: '${'1' * digits}.0.0+0',
      );
      final baseLen = utf8.encode('${jsonEncode(build(1).toJson())}\n').length;
      final digitsForMax = logMaxLineBytes - baseLen + 1;
      final atLimit = build(digitsForMax);
      expect(utf8.encode(atLimit.toJsonLine()).length, logMaxLineBytes);
      final over = build(digitsForMax + 1);
      expect(
        () => over.toJsonLine(),
        throwsA(
          isA<LogValidationException>().having(
            (error) => error.reason,
            'reason',
            'line_exceeds_max_bytes',
          ),
        ),
      );
    });

    test('大 appVersion 不截断字段，整条拒写', () {
      final event = LogEvent.appStarted(timestamp: _ts, appVersion: '${'1' * 5000}.0.0+0');
      expect(event.appVersion!.length, greaterThan(4096));
      expect(event.toJsonLine, throwsA(isA<LogValidationException>()));
    });
  });

  group('LogEvent 等值语义', () {
    test('字段相同则相等，任一不同则不相等', () {
      final a = _fullFactories[LogCode.httpCompleted]!();
      final b = _fullFactories[LogCode.httpCompleted]!();
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      final c = LogEvent.httpCompleted(
        level: LogLevel.warn,
        requestId: 'r-7k2m9x4q',
        statusCode: 0,
        durationMs: 136,
        timestamp: _ts,
        taskId: 'op-12',
        upstreamCode: LogUpstreamCode.timeout,
        retryCount: 1,
        errorCategory: LogErrorCategory.timeout,
      );
      expect(a == c, isFalse);
      expect(a.toString(), 'LogEvent(HTTP_COMPLETED, warn)');
    });
  });
}
