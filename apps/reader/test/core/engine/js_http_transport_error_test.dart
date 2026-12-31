/// HTTP 桥传输层失败与超时的诊断归类测试。
///
/// 传输层异常（连接重置等）与桥超时都必须归类为可重试的 HTTP 诊断
/// （E_HTTP），而不是 E_JS_EXCEPTION；安全校验拒绝（跨源等）仍归类为
/// E_JS_EXCEPTION；桥内部错误码（timeout / transport_failed）保持不变。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import '../parser/parser_test_support.dart';

const String _host = 'https://93.184.216.34';
const String _apiUrl = '$_host/so';

RuleContext _context() => const RuleContext(baseUrl: _host, sourceUrl: _host);

void main() {
  group('HTTP 桥传输层失败归类', () {
    test('java.connect 连接重置归类为 E_HTTP 而非 E_JS_EXCEPTION', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _apiUrl: const SocketException('Connection reset by peer'),
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);

      final result = await evaluator.evaluate(
        '(async () => {'
        '  try {'
        '    var html = (await java.connect("$_apiUrl")).getBody();'
        '    return "ok:" + html;'
        '  } catch (e) {'
        '    return "err:" + e.code;'
        '  }'
        '})()',
        context: _context(),
      );

      expect(result.values, <String>['err:E_HTTP']);
      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.http),
      );
      expect(
        result.diagnostics.map((d) => d.code),
        isNot(contains(RuleDiagnosticCode.jsException)),
      );
    });

    test('parseExploreUrlAsync 把传输失败暴露为可重试的 HTTP 解析异常', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _apiUrl: const SocketException('Connection reset by peer'),
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: http,
        jsEvaluator: evaluator,
      );
      final source = BookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': _host,
        'bookSourceName': '占位测试源',
        'exploreUrl': '<js>java.connect("$_apiUrl").getBody();</js>',
      });

      final error = await captureParserException(
        () => parser.parseExploreUrlAsync(source),
      );

      expect(error.kind, ParserErrorKind.http);
      expect(error.diagnostic?.code, RuleDiagnosticCode.http);
    });

    test('跨源拒绝仍归类为 E_JS_EXCEPTION，不归类为可重试 HTTP', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        'https://93.184.216.35/so': 'cross-origin',
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);

      final result = await evaluator.evaluate(
        'var html = java.connect("https://93.184.216.35/so").getBody();\nhtml;',
        context: _context(),
      );

      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.jsException),
      );
      expect(
        result.diagnostics.map((d) => d.code),
        isNot(contains(RuleDiagnosticCode.http)),
      );
    });

    test('java.connect 超时归类为 E_HTTP 而非 E_JS_EXCEPTION', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _apiUrl: TimeoutException('桥超时'),
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);

      final result = await evaluator.evaluate(
        '(async () => {'
        '  try {'
        '    var html = (await java.connect("$_apiUrl")).getBody();'
        '    return "ok:" + html;'
        '  } catch (e) {'
        '    return "err:" + e.code;'
        '  }'
        '})()',
        context: _context(),
      );

      expect(result.values, <String>['err:E_HTTP']);
      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.http),
      );
      expect(
        result.diagnostics.map((d) => d.code),
        isNot(contains(RuleDiagnosticCode.jsException)),
      );
    });

    test('parseExploreUrlAsync 把桥超时暴露为可重试的 HTTP 解析异常', () async {
      final http = FakeSourceHttpClient(<String, Object>{
        _apiUrl: TimeoutException('桥超时'),
      });
      final evaluator = JsInterpreterEvaluator(httpClient: http);
      final parser = SourceParser(
        ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
        httpClient: http,
        jsEvaluator: evaluator,
      );
      final source = BookSource.fromJson(<String, dynamic>{
        'bookSourceUrl': _host,
        'bookSourceName': '占位测试源',
        'exploreUrl': '<js>java.connect("$_apiUrl").getBody();</js>',
      });

      final error = await captureParserException(
        () => parser.parseExploreUrlAsync(source),
      );

      expect(error.kind, ParserErrorKind.http);
      expect(error.diagnostic?.code, RuleDiagnosticCode.http);
      expect(isRetryableParserError(error), isTrue);
    });
  });
}
