import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/source_diagnostic_models.dart';

void main() {
  test('status fromWire 未知值回退 failure', () {
    expect(SourceDiagnosticStatus.fromWire('success'), SourceDiagnosticStatus.success);
    expect(SourceDiagnosticStatus.fromWire('bogus'), SourceDiagnosticStatus.failure);
    expect(SourceDiagnosticStatus.fromWire(null), SourceDiagnosticStatus.failure);
  });

  test('stage/origin normalize', () {
    expect(SourceDiagnosticStages.normalize('bookinfo'), 'bookInfo');
    expect(SourceDiagnosticStages.normalize('nope'), 'unknown');
    expect(SourceDiagnosticOrigins.normalize('USER'), 'user');
    expect(SourceDiagnosticOrigins.normalize('x'), 'unknown');
  });

  test('sanitizer safeUrl 去除 query 与 userinfo', () {
    expect(
      SourceDiagnosticSanitizer.safeUrl('https://user:pw@a.example.com/book/1?token=abc#x'),
      'https://a.example.com/…/…',
    );
    expect(SourceDiagnosticSanitizer.safeUrl('ftp://a.example.com/x'), '');
    expect(SourceDiagnosticSanitizer.safeUrl('not a url'), '');
  });

  test('sanitizer safeMessage 白名单', () {
    expect(SourceDiagnosticSanitizer.safeMessage('E_RULE_MISSING'), '书源规则缺少必需字段');
    expect(SourceDiagnosticSanitizer.safeMessage('raw error text <script>'), '解析失败');
    expect(
      SourceDiagnosticSanitizer.safeMessage(null, reasonCode: 'challenge'),
      '触发站点风控或人机验证',
    );
  });

  test('record toJson/fromJson 往返', () {
    final record = SourceDiagnosticRecord(
      id: 'd1',
      traceId: 't1',
      sourceRef: 's1',
      bookSourceUrl: 'https://a.example.com',
      sourceRevision: 2,
      stage: 'search',
      origin: 'user',
      at: DateTime.utc(2027, 1, 2),
      durationMs: 120,
      requests: const [
        SourceDiagnosticRequest(
          httpLogId: 1,
          safeUrl: 'https://a.example.com/…',
          status: 200,
          durationMs: 80,
          attempt: 1,
          page: 1,
          charset: 'utf-8',
        ),
      ],
      parse: const SourceDiagnosticParse(
        field: 'bookList',
        outcome: 'empty',
        count: 0,
        empty: true,
        isComplete: false,
        errorCode: 'E_NO_MATCH',
        reasonCode: 'empty',
        safeMessage: '规则未匹配到内容',
        hints: ['检查 bookList 规则'],
      ),
      status: SourceDiagnosticStatus.empty,
    );
    final restored = SourceDiagnosticRecord.fromJson(record.toJson());
    expect(restored.toJson(), record.toJson());
  });

  test('fitToLimit 超过 4KiB 截断并标记 truncated', () {
    final huge = 'x' * 10000;
    final record = SourceDiagnosticRecord(
      id: 'd2',
      traceId: 't2',
      stage: 'content',
      origin: 'user',
      at: DateTime.utc(2027, 1, 2),
      durationMs: 10,
      requests: [
        for (var i = 0; i < 50; i++)
          SourceDiagnosticRequest(httpLogId: i, safeUrl: 'https://a.example.com/$huge'),
      ],
      parse: SourceDiagnosticParse(safeMessage: huge),
      status: SourceDiagnosticStatus.failure,
    );
    final fitted = SourceDiagnosticSanitizer.fitToLimit(record);
    expect(fitted.truncated, isTrue);
    expect(utf8.encode(jsonEncode(fitted.toJson())).length <= 4096, isTrue);
  });

  test('safeSourceRef：稳定、不可逆、不同 key 不同值', () {
    const raw = 'https://a.example.com/book/1?token=secret';
    final ref = SourceDiagnosticSanitizer.safeSourceRef(raw);
    expect(ref, SourceDiagnosticSanitizer.safeSourceRef(raw));
    expect(ref, startsWith('src-'));
    expect(ref, isNot(contains('secret')));
    expect(ref, isNot(contains('a.example.com')));
    expect(
      ref,
      isNot(SourceDiagnosticSanitizer.safeSourceRef('https://a.example.com/book/2')),
    );
    expect(SourceDiagnosticSanitizer.safeSourceRef(''), '');
    expect(SourceDiagnosticSanitizer.safeSourceRef(null), '');
  });

  test('fitToLimit：未超 4KiB 也先做硬性截断（requests≤10 / hints≤5 / 每条≤80 / message≤160）', () {
    final record = SourceDiagnosticRecord(
      id: 'd3',
      traceId: 't3',
      stage: 'search',
      origin: 'user',
      at: DateTime.utc(2027, 1, 2),
      durationMs: 5,
      requests: [
        for (var i = 0; i < 50; i++)
          const SourceDiagnosticRequest(httpLogId: 1, safeUrl: 'https://a.example.com/…'),
      ],
      parse: SourceDiagnosticParse(
        safeMessage: 'm' * 500,
        hints: [for (var i = 0; i < 20; i++) 'h' * 200],
      ),
      status: SourceDiagnosticStatus.failure,
    );
    final fitted = SourceDiagnosticSanitizer.fitToLimit(record);
    expect(fitted.truncated, isTrue);
    expect(fitted.requests, hasLength(SourceDiagnosticSanitizer.maxRequests));
    expect(fitted.parse.hints, hasLength(SourceDiagnosticSanitizer.maxHints));
    expect(fitted.parse.hints.every((h) => h.length <= 80), isTrue);
    expect(
      fitted.parse.safeMessage!.length,
      lessThanOrEqualTo(SourceDiagnosticSanitizer.maxMessageLength),
    );
    expect(utf8.encode(jsonEncode(fitted.toJson())).length <= 4096, isTrue);
  });

  test('Parse.copyWith 可显式清空 safeMessage', () {
    const parse = SourceDiagnosticParse(safeMessage: '解析失败', hints: ['h']);
    final cleared = parse.copyWith(safeMessage: null);
    expect(cleared.safeMessage, isNull);
    expect(cleared.hints, ['h']);
    // 不传参数时保留原值。
    expect(parse.copyWith(hints: const []).safeMessage, '解析失败');
  });

  test('错误类别映射 E_*', () {
    expect(SourceDiagnosticErrorCodes.fromKind('http'), 'E_HTTP');
    expect(SourceDiagnosticErrorCodes.fromKind('ruleMissing'), 'E_RULE_MISSING');
    expect(SourceDiagnosticErrorCodes.fromKind('timeout'), 'E_TIMEOUT');
    expect(SourceDiagnosticErrorCodes.fromKind('emptyResult'), 'E_EMPTY_RESULT');
    expect(SourceDiagnosticErrorCodes.fromKind('ruleEvaluation'), 'E_NO_MATCH');
    expect(SourceDiagnosticErrorCodes.fromKind('unknownKind'), isNull);
  });
}
