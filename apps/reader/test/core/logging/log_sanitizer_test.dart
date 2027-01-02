import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/logging/app_logger.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/logging/log_sanitizer.dart';
import 'package:legado_cross/core/services/http_log_sanitizer.dart';

final DateTime _ts = DateTime.utc(2027, 1, 2, 8, 30, 12, 345);

List<LogEvent> _allCodeEvents() => <LogEvent>[
  LogEvent.appStarted(
    timestamp: _ts,
    durationMs: 820,
    platform: LogPlatform.windows,
    appVersion: '1.0.32+33',
  ),
  LogEvent.bootFailed(
    level: LogLevel.error,
    errorCategory: LogErrorCategory.storage,
    timestamp: _ts,
    durationMs: 10,
    platform: LogPlatform.android,
    appVersion: '1.0.32+33',
  ),
  LogEvent.httpCompleted(
    level: LogLevel.error,
    requestId: 'r-7k2m9x4q',
    statusCode: 0,
    durationMs: 135,
    timestamp: _ts,
    taskId: 'op-12',
    upstreamCode: LogUpstreamCode.timeout,
    retryCount: 1,
    errorCategory: LogErrorCategory.timeout,
  ),
  LogEvent.sourceFailed(
    level: LogLevel.warn,
    taskId: 't-abcdefgh',
    errorCategory: LogErrorCategory.timeout,
    timestamp: _ts,
    requestId: 'r-7k2m9x4q',
    upstreamCode: LogUpstreamCode.hostTimeout,
    durationMs: 100,
    retryCount: 2,
  ),
  LogEvent.parseFailed(
    level: LogLevel.error,
    taskId: 'op-3',
    errorCategory: LogErrorCategory.parse,
    timestamp: _ts,
    requestId: 'r-7k2m9x4q',
    upstreamCode: LogUpstreamCode.ruleMissing,
    durationMs: 5,
  ),
  LogEvent.jsFailed(
    level: LogLevel.warn,
    taskId: 'op-4',
    errorCategory: LogErrorCategory.js,
    timestamp: _ts,
    upstreamCode: LogUpstreamCode.jsException,
  ),
  LogEvent.uiStall(
    durationMs: 250,
    timestamp: _ts,
    platform: LogPlatform.windows,
    appVersion: '1.0.32+33',
  ),
  LogEvent.unhandledError(
    level: LogLevel.fatal,
    errorCategory: LogErrorCategory.unknown,
    timestamp: _ts,
    requestId: 'r-7k2m9x4q',
    taskId: 'op-5',
    upstreamCode: LogUpstreamCode.capabilityUnsupported,
    platform: LogPlatform.linux,
    appVersion: '1.0.32+33',
  ),
];

Map<String, Object?> _appStartedMap() => <String, Object?>{
  'schemaVersion': 1,
  'timestamp': '2027-01-02T08:30:12.345Z',
  'level': 'info',
  'module': 'app',
  'code': 'APP_STARTED',
  'durationMs': 820,
  'platform': 'windows',
  'appVersion': '1.0.32+33',
};

Map<String, Object?> _httpMap() => <String, Object?>{
  'schemaVersion': 1,
  'timestamp': '2027-01-02T08:30:12.345Z',
  'level': 'error',
  'module': 'http',
  'code': 'HTTP_COMPLETED',
  'requestId': 'r-7k2m9x4q',
  'statusCode': 0,
  'durationMs': 135,
  'errorCategory': 'timeout',
};

/// 契约第 5 节禁止字段全表。
const List<String> _forbiddenKeys = <String>[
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

Matcher _rejects() => throwsA(
  isA<LogValidationException>().having(
    (e) => e.reason,
    'reason',
    isNot(contains('sentinel')),
  ),
);

void main() {
  const sanitizer = LogSanitizer();

  group('LogSanitizer 事件白名单', () {
    test('实现 LogEventSanitizer 接口', () {
      expect(sanitizer, isA<LogEventSanitizer>());
      expect(LogSanitizer.instance, isA<LogEventSanitizer>());
    });

    test('8 个事件码的合法事件原样通过，序列化合法且不含 ***', () {
      final events = _allCodeEvents();
      expect(events.map((e) => e.code).toSet(), LogCode.values.toSet());
      for (final event in events) {
        late LogEvent result;
        expect(() => result = sanitizer.sanitize(event), returnsNormally);
        expect(result, event);
        final line = result.toJsonLine();
        expect(line, isNot(contains('***')));
        expect(line, isNot(contains('\n\n')));
        expect(utf8.encode(line).length, lessThanOrEqualTo(logMaxLineBytes));
      }
    });

    test('sanitizeFields 严格重建合法 map 且不修改入参', () {
      final raw = _appStartedMap();
      final snapshot = Map<String, Object?>.from(raw);
      final rebuilt = sanitizer.sanitizeFields(raw);
      expect(rebuilt.code, LogCode.appStarted);
      expect(rebuilt.durationMs, 820);
      expect(raw, snapshot);
      expect(sanitizer.trySanitizeFields(raw), rebuilt);
    });

    test('未知键与禁止键整条拒绝（含禁止字段全表）', () {
      final raw = _appStartedMap();
      expect(
        () => sanitizer.sanitizeFields({...raw, 'unknownKey': 'x'}),
        _rejects(),
      );
      for (final key in _forbiddenKeys) {
        final bad = <String, Object?>{...raw, key: 'sentinel-value'};
        expect(
          () => sanitizer.sanitizeFields(bad),
          _rejects(),
          reason: '禁止键应被拒绝: $key',
        );
        expect(sanitizer.trySanitizeFields(bad), isNull, reason: key);
      }
    });

    test('非法枚举/格式/版本按契约整条拒绝', () {
      final raw = _appStartedMap();
      final cases = <String, Map<String, Object?>>{
        'schemaVersion 非 1': {...raw, 'schemaVersion': 2},
        'schemaVersion 类型错': {...raw, 'schemaVersion': '1'},
        '未知 code': {...raw, 'code': 'NOPE'},
        '非法 level': {...raw, 'level': 'verbose'},
        'APP_STARTED 不允许 fatal': {...raw, 'level': 'fatal'},
        'module 不符': {...raw, 'module': 'http'},
        'timestamp 非毫秒格式': {...raw, 'timestamp': '2027-01-02T08:30:12Z'},
        'platform 非法': {...raw, 'platform': 'mars'},
        'appVersion 格式错': {...raw, 'appVersion': 'v1.0.0'},
        'appVersion 含 ***': {...raw, 'appVersion': '1.0.32+***'},
        'durationMs 类型错': {...raw, 'durationMs': '100'},
        '不允许的字段 statusCode': {...raw, 'statusCode': 200},
      };
      for (final entry in cases.entries) {
        expect(
          () => sanitizer.sanitizeFields(entry.value),
          _rejects(),
          reason: entry.key,
        );
      }

      final http = _httpMap();
      final httpCases = <String, Map<String, Object?>>{
        'requestId 格式错': {...http, 'requestId': 'bad'},
        'requestId 含 ***': {...http, 'requestId': 'r-***'},
        'statusCode 越界': {...http, 'statusCode': 700},
        'statusCode 非法': {...http, 'statusCode': 99},
        'upstreamCode 不在白名单': {...http, 'upstreamCode': 'E_UNKNOWN'},
        'errorCategory 非法': {...http, 'errorCategory': 'bogus'},
        '缺少必填 durationMs': Map<String, Object?>.from(http)
          ..remove('durationMs'),
        '缺少必填 requestId': Map<String, Object?>.from(http)..remove('requestId'),
        'HTTP 不允许 platform': {...http, 'platform': 'windows'},
      };
      for (final entry in httpCases.entries) {
        expect(
          () => sanitizer.sanitizeFields(entry.value),
          _rejects(),
          reason: entry.key,
        );
      }
    });

    test('越界数值按契约截断（durationMs/retryCount），不拒写', () {
      final stall = <String, Object?>{
        'schemaVersion': 1,
        'timestamp': '2027-01-02T08:30:12.345Z',
        'level': 'warn',
        'module': 'performance',
        'code': 'UI_STALL',
        'durationMs': 999999999,
      };
      expect(sanitizer.sanitizeFields(stall).durationMs, logMaxDurationMs);

      final http = _httpMap();
      expect(
        sanitizer.sanitizeFields({...http, 'retryCount': 999}).retryCount,
        logMaxRetryCount,
      );
      expect(
        sanitizer.sanitizeFields({...http, 'retryCount': 0}).retryCount,
        isNull,
      );
      expect(
        sanitizer.sanitizeFields({...http, 'durationMs': 999999999}).durationMs,
        logMaxDurationMs,
      );
    });
  });

  group('LogSanitizer 文本脱敏（复用 HttpLogSanitizer）', () {
    test('常见凭据键值沿用既有归一化字段名并替换为 ***', () {
      final cases = <String, String>{
        'token=abc123': 'token=***',
        'access_token=abc123': 'access_token=***',
        'password: sentinel-pass': 'password: ***',
        'Authorization: Bearer sentinel-bearer': 'Authorization: ***',
        'Cookie: sessionid=sentinel-cookie': 'Cookie: ***',
        '{"token":"sentinel-token"}': '{"token":"***"}',
        'password=sentinel-pass&user=alice': 'password=***&user=alice',
      };
      for (final entry in cases.entries) {
        final out = sanitizer.sanitizeText(entry.key);
        expect(out, entry.value, reason: entry.key);
        expect(out, isNot(contains('sentinel')), reason: entry.key);
      }
    });

    test('无敏感内容的普通文本原样返回；空串返回空串', () {
      expect(sanitizer.sanitizeText('正常日志，无敏感内容'), '正常日志，无敏感内容');
      expect(sanitizer.sanitizeText(''), '');
    });

    test('与手工按契约顺序组合 HttpLogSanitizer 等价', () {
      const input = 'password=sentinel-pass&user=alice';
      final manual = HttpLogSanitizer.truncateUtf8(
        HttpLogSanitizer.sanitizeUrl(
          HttpLogSanitizer.redactBody(
            HttpLogSanitizer.truncateUtf8(
              input,
              LogSanitizer.maxTextBytes * LogSanitizer.preScanMultiplier,
            ),
          ),
        ),
        LogSanitizer.maxTextBytes,
      );
      expect(sanitizer.sanitizeText(input), manual);
    });
  });

  group('LogSanitizer 补充识别规则（统一 ***）', () {
    test('URL/路径/用户信息/Bearer/JWT 命中片段整体替换为 ***', () {
      const jwt =
          'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJzZW50aW5lbCJ9.sentinel-signature';
      final cases = <String, List<String>>{
        'https://sentinel-user:sentinel-pass@sentinel-host.example/sentinel-path?token=sentinel-token#sentinel-fragment':
            <String>[
              'sentinel-user',
              'sentinel-pass',
              'sentinel-host',
              'sentinel-path',
              'sentinel-token',
              'sentinel-fragment',
            ],
        'http://sentinel-host.example/sentinel-path': <String>[
          'sentinel-host',
          'sentinel-path',
        ],
        'file:///C:/sentinel-dir/sentinel-file.json': <String>[
          'sentinel-dir',
          'sentinel-file',
        ],
        r'C:\sentinel-dir\sentinel-file.json': <String>[
          'sentinel-dir',
          'sentinel-file',
        ],
        '/home/sentinel-user/sentinel-file.json': <String>[
          'sentinel-user',
          'sentinel-file',
        ],
        'sentinel-user:sentinel-pass@sentinel-host.example': <String>[
          'sentinel-user',
          'sentinel-pass',
          'sentinel-host',
        ],
        'Bearer sentinel-bearer-token': <String>['sentinel-bearer'],
        'bearer sentinel-bearer-token': <String>['sentinel-bearer'],
        jwt: <String>['eyJhbGciOiJIUzI1NiJ9', 'sentinel-signature'],
      };
      for (final entry in cases.entries) {
        final out = sanitizer.sanitizeText(entry.key);
        expect(out, '***', reason: entry.key);
        for (final sentinel in entry.value) {
          expect(out, isNot(contains(sentinel)), reason: entry.key);
        }
      }
    });

    test('邮箱与手机号在文本中被替换，前后文保留', () {
      final email = sanitizer.sanitizeText('联系 sentinel-mail@example.com 获取');
      expect(email, '联系 *** 获取');
      expect(email, isNot(contains('sentinel-mail')));

      final phone = sanitizer.sanitizeText('联系电话 13800138000 备用 13900139000');
      expect(phone, '联系电话 *** 备用 ***');
      expect(phone, isNot(contains('13800138000')));
      expect(phone, isNot(contains('13900139000')));
    });

    test('非敏感数字串与相对路径片段不被误伤', () {
      expect(
        sanitizer.sanitizeText('订单号 13800138000123'),
        '订单号 13800138000123',
      );
      expect(sanitizer.sanitizeText('A and/or B'), 'A and/or B');
      expect(sanitizer.sanitizeText('路径：/tmp/sentinel-x 结束'), '路径：*** 结束');
    });

    test('不保留哨兵前缀/后缀、不做哈希（输出仅为 ***）', () {
      final out = sanitizer.sanitizeText('Bearer sentinel-bearer-token');
      expect(out, HttpLogSanitizer.redacted);
      expect(out.length, 3);
    });
  });

  group('LogSanitizer 截断边界与顺序', () {
    test('超长 ASCII 文本输出 ≤4096 字节并带截断标记', () {
      final out = sanitizer.sanitizeText('x' * 20000);
      expect(
        utf8.encode(out).length,
        lessThanOrEqualTo(LogSanitizer.maxTextBytes),
      );
      expect(out.endsWith('…[已截断]'), isTrue);
      expect(out, isNot(contains('***')));
    });

    test('超长多字节文本按 UTF-8 字节截断且不产生非法字符', () {
      final out = sanitizer.sanitizeText('中' * 5000);
      expect(
        utf8.encode(out).length,
        lessThanOrEqualTo(LogSanitizer.maxTextBytes),
      );
      expect(utf8.decode(utf8.encode(out)), out);
    });

    test('maxBytes 可配置：输出不超过上限；<=0 返回空串', () {
      final out = sanitizer.sanitizeText('x' * 200, maxBytes: 64);
      expect(utf8.encode(out).length, lessThanOrEqualTo(64));
      expect(sanitizer.sanitizeText('x' * 200, maxBytes: 0), '');
      expect(sanitizer.sanitizeText('x' * 200, maxBytes: -1), '');
    });

    test('截断先于脱敏：4×上限之外的敏感值被丢弃而非替换为 ***', () {
      final input = '${'A' * 20000} token=sentinel-token-value';
      final out = sanitizer.sanitizeText(input);
      expect(
        utf8.encode(out).length,
        lessThanOrEqualTo(LogSanitizer.maxTextBytes),
      );
      expect(out, isNot(contains('sentinel')));
      expect(out, isNot(contains('***')));
    });

    test('上限内的敏感值先被替换，末尾截断仍保证有界', () {
      final short = sanitizer.sanitizeText('token=sentinel-token-value');
      expect(short, 'token=***');
      expect(short, isNot(contains('sentinel')));

      final mixed = sanitizer.sanitizeText('${'A' * 20000} user@example.com');
      expect(
        utf8.encode(mixed).length,
        lessThanOrEqualTo(LogSanitizer.maxTextBytes),
      );
      expect(mixed, isNot(contains('example.com')));
      expect(mixed, isNot(contains('***')));
    });

    test('补充规则替换后输出仍受末尾 truncateUtf8 约束', () {
      final out = sanitizer.sanitizeText(
        '${'B' * 5000} sentinel-mail@example.com',
      );
      expect(
        utf8.encode(out).length,
        lessThanOrEqualTo(LogSanitizer.maxTextBytes),
      );
      expect(out, isNot(contains('sentinel-mail')));
    });
  });
}
