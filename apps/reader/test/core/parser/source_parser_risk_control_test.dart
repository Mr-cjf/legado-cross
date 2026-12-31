import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/login_check_js.dart';
import 'package:legado_cross/core/parser/parser.dart';
import 'package:legado_cross/core/services/source_operation_log.dart';

import 'parser_test_support.dart';

const String _searchUrl = 'https://example.test/search?q=abc&page=1';

RuleHandler _handler() => keyedRules(<String, Object>{
  '.result': <String>['item-1'],
  'h3@text': '示例书籍',
  'h3@href': '/book/1',
});

SourceParser _parser(FakeSourceHttpClient http) =>
    SourceParser(ruleEngine: FakeRuleEngine(_handler()), httpClient: http);

SourceResponse _statusResponse(int status) => SourceResponse(
  url: _searchUrl,
  statusCode: status,
  body: '<html><body>status $status</body></html>',
);

void main() {
  group('SourceParser 风控诊断码', () {
    for (final status in <int>[403, 429]) {
      test('HTTP $status 抛 E_RISK_CONTROL 且不可重试', () async {
        final http = FakeSourceHttpClient(<String, Object>{
          _searchUrl: _statusResponse(status),
        });

        final error = await captureParserException(
          () => _parser(http).search(searchSource(), 'abc'),
        );

        expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl);
        expect(
          error.diagnostic?.reasonCode,
          RuleDiagnosticCode.riskControlReason,
        );
        expect(error.statusCode, status);
        expect(isRetryableParserError(error), isFalse);
        expect(http.requests, hasLength(1));
      });
    }

    test('403 / 429 与 500 一样不触发额外请求；500 仍为 E_HTTP 且可重试', () async {
      Future<ParserException> run(int status) async {
        final http = FakeSourceHttpClient(<String, Object>{
          _searchUrl: _statusResponse(status),
        });
        final error = await captureParserException(
          () => _parser(http).search(searchSource(), 'abc'),
        );
        // 单个搜索请求即失败，不重试、不追加请求。
        expect(http.requests, hasLength(1));
        return error;
      }

      final forbidden = await run(403);
      final tooMany = await run(429);
      final serverError = await run(500);

      expect(forbidden.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(tooMany.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(serverError.statusCode, 500);
      expect(serverError.diagnostic?.code, RuleDiagnosticCode.http);
      expect(serverError.diagnostic?.reasonCode, isNull);
      expect(isRetryableParserError(serverError), isTrue);
    });

    test('loginCheckJs 降级原因码优先于风控原因码', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _searchUrl: _statusResponse(403),
      });
      final source = BookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': testSourceUrl,
        'bookSourceName': '登录检查源',
        'searchUrl': 'https://example.test/search?q={{key}}&page={{page}}',
        'loginCheckJs': 'result.body = "改写正文"',
        'ruleSearch': <String, dynamic>{
          'bookList': '.result',
          'name': 'h3@text',
          'bookUrl': 'h3@href',
        },
      });

      final error = await captureParserException(
        () => _parser(http).search(source, 'abc'),
      );

      expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(error.diagnostic?.reasonCode, loginCheckFailedCode);
      expect(error.statusCode, 403);
    });

    test('分类只看 HTTP 状态码：200 正文含「403 / 验证」仍是正常响应', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _searchUrl: const SourceResponse(
          url: _searchUrl,
          statusCode: 200,
          body: '<div class="result"><h3>403 Forbidden 请完成验证 请求过于频繁</h3></div>',
        ),
      });

      final books = await _parser(http).search(searchSource(), 'abc');

      expect(books, hasLength(1));
      expect(books.single.name, '示例书籍');
    });

    test('操作日志记录 E_RISK_CONTROL 与 解析失败(风控)，不出现 E_UNKNOWN', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _searchUrl: _statusResponse(403),
      });
      final parser = _parser(http);
      final log = SourceOperationLog();
      addTearDown(log.dispose);

      await log.run('搜索', () async {
        try {
          await parser.search(searchSource(), 'abc');
          fail('预期抛出 ParserException');
        } on ParserException {
          // trace 已写入日志，异常原样上抛后忽略。
        }
      });

      final text = log.lines().join('\n');
      expect(text, contains('E_RISK_CONTROL'));
      expect(text, contains('解析失败(风控)'));
      expect(text, isNot(contains('E_UNKNOWN')));
      expect(text, isNot(contains('解析失败(JS异常)')));
      expect(text, isNot(contains('解析失败(网络)')));
    });

    test('describeError 输出风控诊断码与白名单原因码', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _searchUrl: _statusResponse(429),
      });
      final error = await captureParserException(
        () => _parser(http).search(searchSource(), 'abc'),
      );

      final detail = SourceOperationLog.describeError(error);
      expect(detail, contains('code=E_RISK_CONTROL'));
      expect(detail, contains('reason=risk_control'));
      expect(detail, contains('status=429'));
    });
  });
}
