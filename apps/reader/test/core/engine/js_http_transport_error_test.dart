/// HTTP 桥拒绝原因到诊断码的归类测试。
///
/// 覆盖：
/// - 15 个桥内部原因码到对外诊断码（[RuleDiagnosticCode]）的固定映射，
///   以及 `reasonCode`（内部原因码）透传；
/// - 传输层失败 / 超时归为可重试的 E_HTTP，而不是 E_JS_EXCEPTION；
/// - 私网 / 重定向 / 请求头等安全拒绝归为 E_PERMISSION_DENIED（不可重试）；
///   跨源请求与跨主机重定向放开（与 Legado `java.ajax` 一致）；
///   DNS 解析失败或私网不再拦截；非法请求仍归为 E_JS_EXCEPTION；
/// - 桥内部错误码（timeout / transport_failed）保持不变。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/engine/js_http_bridge.dart';
import 'package:legado_cross/core/engine/js_interpreter_evaluator.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import '../parser/parser_test_support.dart';

const String _host = 'https://93.184.216.34';
const String _apiUrl = '$_host/so';

RuleContext _context() => const RuleContext(baseUrl: _host, sourceUrl: _host);

void main() {
  group('桥内部原因码到诊断码的固定映射', () {
    test('15 个内部原因码全部映射到预期诊断码并携带 reasonCode', () {
      const expected = <String, String>{
        // 可重试的 HTTP 诊断。
        'destination_unverified': RuleDiagnosticCode.http,
        'transport_failed': RuleDiagnosticCode.http,
        'timeout': RuleDiagnosticCode.http,
        // 安全校验拒绝。
        'private_network_denied': RuleDiagnosticCode.permissionDenied,
        'origin_denied': RuleDiagnosticCode.permissionDenied,
        'redirect_denied': RuleDiagnosticCode.permissionDenied,
        'header_not_allowed': RuleDiagnosticCode.permissionDenied,
        'sensitive_header_denied': RuleDiagnosticCode.permissionDenied,
        'response_not_publishable': RuleDiagnosticCode.permissionDenied,
        // 请求非法 / 能力未接入 / 资源超限 / 取消。
        'invalid_request': RuleDiagnosticCode.jsException,
        'unsupported_bridge': RuleDiagnosticCode.memberUnsupported,
        'request_limit': RuleDiagnosticCode.resourceLimit,
        'request_body_too_large': RuleDiagnosticCode.resourceLimit,
        'response_too_large': RuleDiagnosticCode.resourceLimit,
        'cancelled': RuleDiagnosticCode.cancelled,
      };
      expect(expected, hasLength(15));

      for (final entry in expected.entries) {
        final error = JsHttpBridgeException(entry.key);
        expect(error.code, entry.key);
        expect(error.reasonCode, entry.key);
        expect(error.diagnosticCode, entry.value, reason: entry.key);
        expect(
          JsHttpBridgeException.diagnosticCodeFor(entry.key),
          entry.value,
          reason: entry.key,
        );
      }

      // 未知原因码按 E_JS_EXCEPTION 兜底，不泄露原文。
      expect(
        JsHttpBridgeException.diagnosticCodeFor('unknown_reason'),
        RuleDiagnosticCode.jsException,
      );

      // 两个特例异常保持原有内部码与可重试诊断码。
      const transport = JsHttpTransportException();
      expect(transport.code, 'transport_failed');
      expect(transport.reasonCode, 'transport_failed');
      expect(transport.diagnosticCode, RuleDiagnosticCode.http);
      const timeout = JsHttpTimeoutException();
      expect(timeout.code, 'timeout');
      expect(timeout.reasonCode, 'timeout');
      expect(timeout.diagnosticCode, RuleDiagnosticCode.http);
    });
  });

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
      final diagnostic = result.diagnostics.firstWhere(
        (d) => d.code == RuleDiagnosticCode.http,
      );
      expect(diagnostic.reasonCode, 'transport_failed');
      expect(diagnostic.member, 'connect');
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
      expect(error.diagnostic?.reasonCode, 'transport_failed');
    });

    test('注入解析器抛出异常不被调用：请求正常发出且不固定 IP', () async {
      var calls = 0;
      final http = FakeSourceHttpClient(<String, Object>{
        'https://example.com/a': 'ok',
      });
      final bridge = JsHttpBridge.forClient(
        client: http,
        baseUri: Uri.parse('https://example.com'),
        sourceKey: 'test-source',
        hostResolver: (_) async {
          calls++;
          throw const SocketException('dns failed');
        },
      );

      await expectLater(
        bridge.bridgeFor('connect')(<Object?>['https://example.com/a']),
        completes,
      );
      // 桥不保存也不调用注入的解析器（不 pin、不预校验）。
      expect(calls, 0);
      expect(http.requests, hasLength(1));
      expect(http.requests.single.url, 'https://example.com/a');
      expect(http.requests.single.dnsIp, isNull);
      expect(http.requests.single.dnsIps, isNull);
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
      final diagnostic = result.diagnostics.firstWhere(
        (d) => d.code == RuleDiagnosticCode.http,
      );
      expect(diagnostic.reasonCode, 'timeout');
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
      expect(error.diagnostic?.reasonCode, 'timeout');
      expect(isRetryableParserError(error), isTrue);
    });
  });

  group('HTTP 桥安全校验拒绝归类', () {
    test(
      '私网拒绝归类为 E_PERMISSION_DENIED，reasonCode=private_network_denied 且不可重试',
      () async {
        final http = FakeSourceHttpClient(<String, Object>{
          'http://127.0.0.1/so': 'private',
        });
        final evaluator = JsInterpreterEvaluator(httpClient: http);

        final result = await evaluator.evaluate(
          '(async () => {'
          '  try {'
          '    await java.connect("http://127.0.0.1/so");'
          '    return "ok";'
          '  } catch (e) {'
          '    return "err:" + e.code;'
          '  }'
          '})()',
          context: _context(),
        );

        expect(result.values, <String>['err:E_PERMISSION_DENIED']);
        expect(
          result.diagnostics.map((d) => d.code),
          contains(RuleDiagnosticCode.permissionDenied),
        );
        expect(
          result.diagnostics.map((d) => d.code),
          isNot(contains(RuleDiagnosticCode.http)),
        );
        final denied = result.diagnostics.firstWhere(
          (d) => d.code == RuleDiagnosticCode.permissionDenied,
        );
        expect(denied.reasonCode, 'private_network_denied');
        expect(denied.member, 'connect');
        expect(http.requests, isEmpty);

        final parser = SourceParser(
          ruleEngine: FakeRuleEngine(keyedRules(<String, Object>{})),
          httpClient: http,
          jsEvaluator: evaluator,
        );
        final source = BookSource.fromJson(<String, dynamic>{
          'bookSourceUrl': _host,
          'bookSourceName': '占位测试源',
          'exploreUrl':
              '<js>java.connect("http://127.0.0.1/so").getBody();</js>',
        });

        final error = await captureParserException(
          () => parser.parseExploreUrlAsync(source),
        );

        expect(error.kind, ParserErrorKind.ruleEvaluation);
        expect(error.diagnostic?.code, RuleDiagnosticCode.permissionDenied);
        expect(error.diagnostic?.reasonCode, 'private_network_denied');
        expect(isRetryableParserError(error), isFalse);
      },
    );

    test(
      '注入解析器返回私网地址不被调用：请求正常发出且不固定 IP',
      () async {
        var calls = 0;
        final http = FakeSourceHttpClient(<String, Object>{
          'https://example.com/a': 'ok',
        });
        final bridge = JsHttpBridge.forClient(
          client: http,
          baseUri: Uri.parse('https://example.com'),
          sourceKey: 'test-source',
          hostResolver: (_) async {
            calls++;
            return <String>['10.0.0.5'];
          },
        );

        await expectLater(
          bridge.bridgeFor('connect')(<Object?>['https://example.com/a']),
          completes,
        );
        expect(calls, 0);
        expect(http.requests, hasLength(1));
        expect(http.requests.single.url, 'https://example.com/a');
        expect(http.requests.single.dnsIp, isNull);
        expect(http.requests.single.dnsIps, isNull);
      },
    );

    test('非法请求（非字符串 URL）仍归类为 E_JS_EXCEPTION', () async {
      final http = FakeSourceHttpClient(<String, Object>{});
      final evaluator = JsInterpreterEvaluator(httpClient: http);

      final result = await evaluator.evaluate(
        '(async () => {'
        '  try {'
        '    await java.connect(123);'
        '    return "ok";'
        '  } catch (e) {'
        '    return "err:" + e.code;'
        '  }'
        '})()',
        context: _context(),
      );

      expect(result.values, <String>['err:E_JS_EXCEPTION']);
      expect(
        result.diagnostics.map((d) => d.code),
        contains(RuleDiagnosticCode.jsException),
      );
      final diagnostic = result.diagnostics.firstWhere(
        (d) => d.code == RuleDiagnosticCode.jsException,
      );
      expect(diagnostic.reasonCode, 'invalid_request');
    });
  });
}
