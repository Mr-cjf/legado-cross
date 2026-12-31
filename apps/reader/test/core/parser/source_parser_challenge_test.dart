/// `SourceParser` 挑战页自动人机验证闭环测试（fake host，不联网）。
///
/// 覆盖：
/// - 200 + 挑战标题 → 弹窗 1 次、Cookie 写回 CookieStore、同请求重发 1 次并正常解析；
/// - 弹窗 UA / 预置 Cookie 与书源请求一致；
/// - 第二次仍挑战 / 第二次非 2xx → 固定文案，请求数 2 不循环；
/// - host 为 null / 不支持 → 不弹窗、请求数 1、reason=challenge；
/// - `SourceWebViewException` 全部映射 `E_RISK_CONTROL` + challenge 固定文案；
/// - `loginCheckDiagnostic != null` 跳过自动验证（host 0 次）；
/// - 跨源 / 私网挑战地址不弹窗（host 0 次）；
/// - 503 无信号仍 `E_HTTP` 且可重试；403 无信号仍 `risk_control`；
/// - 403 + 中文弱词识别为挑战并弹窗恢复；
/// - 非 [SourceWebViewException] 异常文案固定且不泄露平台原文。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';
import 'package:legado_cross/core/contracts/source_web_view.dart';
import 'package:legado_cross/core/engine/dart_io_source_http_client.dart';
import 'package:legado_cross/core/engine/in_memory_cookie_store.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/parser/parser.dart';

import 'parser_test_support.dart';

const String _searchUrl = 'https://example.test/search?q=abc&page=1';

const String _challengeHtml =
    '<html><head><title>Just a moment...</title></head>'
    '<body><div id="challenge-running">checking</div></body></html>';

const String _normalHtml =
    '<html><body><div class="result"><h3>示例书籍</h3></div></body></html>';

const String _unsupportedMessage = '当前平台暂不支持自动人机验证，请稍后重试';

RuleHandler _handler() => keyedRules(<String, Object>{
  '.result': <String>['item-1'],
  'h3@text': '示例书籍',
  'h3@href': '/book/1',
});

/// 按请求顺序返回预置响应的 fake HTTP 客户端（记录同一 `SourceRequest`
/// 是否被原样重发）。
class _ResponsesHttpClient implements SourceHttpClient {
  _ResponsesHttpClient(this.responses);

  final List<SourceResponse> responses;
  final List<SourceRequest> requests = <SourceRequest>[];
  bool closed = false;

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    requests.add(request);
    final index = requests.length - 1;
    final safeIndex = index < responses.length ? index : responses.length - 1;
    return responses[safeIndex];
  }

  @override
  void close() {
    closed = true;
  }
}

/// 浏览器人机验证 fake 宿主：记录调用次数与最近一次请求，可注入返回值或异常。
class _FakeAwaitHost implements SourceBrowserAwaitHost {
  _FakeAwaitHost({this.supports = true, this.cookieHeader, this.error});

  final bool supports;
  final String? cookieHeader;

  /// 抛出对象：可为 [SourceWebViewException] 或其它异常。
  final Object? error;

  int openCalls = 0;
  int cancelCalls = 0;
  SourceBrowserAwaitRequest? lastRequest;

  @override
  bool get supportsBrowserAwait => supports;

  @override
  Future<SourceBrowserAwaitResult> openBrowserAwait(
    SourceBrowserAwaitRequest request,
  ) async {
    openCalls++;
    lastRequest = request;
    final error = this.error;
    if (error != null) throw error;
    return SourceBrowserAwaitResult(cookieHeader: cookieHeader);
  }

  @override
  void cancelBrowserAwait() {
    cancelCalls++;
  }
}

SourceResponse _challenge({int statusCode = 200, String url = _searchUrl}) =>
    SourceResponse(url: url, statusCode: statusCode, body: _challengeHtml);

SourceResponse _ok({String url = _searchUrl}) =>
    SourceResponse(url: url, statusCode: 200, body: _normalHtml);

BookSource _source({String base = testSourceUrl, String? header}) {
  return BookSource.fromJson(<String, dynamic>{
    'bookSourceUrl': base,
    'bookSourceName': '挑战源',
    'searchUrl': '$base/search?q={{key}}&page={{page}}',
    'header': ?header,
    'ruleSearch': <String, dynamic>{
      'bookList': '.result',
      'name': 'h3@text',
      'bookUrl': 'h3@href',
    },
  });
}

SourceParser _parser(
  SourceHttpClient http, {
  SourceBrowserAwaitHost? host,
  CookieStore? store,
}) {
  return SourceParser(
    ruleEngine: FakeRuleEngine(_handler()),
    httpClient: http,
    browserAwaitHost: host,
    cookieStore: store,
    challengeRetryDelay: Duration.zero,
  );
}

void main() {
  group('挑战页自动验证闭环', () {
    test('200 + 挑战标题：弹窗 1 次、Cookie 回写、同请求重发 1 次并正常解析', () async {
      final http = _ResponsesHttpClient(<SourceResponse>[_challenge(), _ok()]);
      final store = InMemoryCookieStore();
      final host = _FakeAwaitHost(cookieHeader: 'cf_clearance=challenge-ok');
      final parser = _parser(http, host: host, store: store);

      final books = await parser.search(_source(), 'abc');

      expect(books, hasLength(1));
      expect(books.single.name, '示例书籍');
      expect(host.openCalls, 1);
      final request = host.lastRequest!;
      expect(request.url, _searchUrl);
      expect(request.title, '人机验证');
      expect(request.timeout, SourceWebViewLimits.maxTimeout);
      expect(
        request.userAgent,
        DartIoSourceHttpClient.defaultUserAgentValue,
      );
      expect(request.preloadCookieHeader, isNull);
      expect(http.requests, hasLength(2));
      // 同一 SourceRequest 实例被原样重发（不重新 _buildRequest）。
      expect(identical(http.requests[0], http.requests[1]), isTrue);
      expect(store.getCookieHeader(_searchUrl), 'cf_clearance=challenge-ok');
      expect(host.cancelCalls, 0);
    });

    test('弹窗携带书源 UA 与 CookieStore 预置 Cookie', () async {
      final http = _ResponsesHttpClient(<SourceResponse>[_challenge(), _ok()]);
      final store = InMemoryCookieStore();
      store.saveFromResponse(
        'https://example.test/',
        <String>['session=old; Path=/'],
      );
      final host = _FakeAwaitHost(cookieHeader: 'cf_clearance=new');
      final parser = _parser(http, host: host, store: store);

      final books = await parser.search(
        _source(header: '{"User-Agent":"CustomUA/1.0"}'),
        'abc',
      );

      expect(books, hasLength(1));
      expect(host.lastRequest!.userAgent, 'CustomUA/1.0');
      expect(host.lastRequest!.preloadCookieHeader, 'session=old');
      expect(store.getCookieHeader(_searchUrl), contains('cf_clearance=new'));
      expect(http.requests, hasLength(2));
    });

    test('第二次仍挑战：E_RISK_CONTROL + challenge 固定文案，请求数 2 不循环', () async {
      final http = _ResponsesHttpClient(<SourceResponse>[
        _challenge(),
        _challenge(),
      ]);
      final host = _FakeAwaitHost(cookieHeader: 'cf_clearance=ok');
      final parser = _parser(http, host: host, store: InMemoryCookieStore());

      final error = await captureParserException(
        () => parser.search(_source(), 'abc'),
      );

      expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(
        error.diagnostic?.reasonCode,
        RuleDiagnosticCode.riskControlChallengeReason,
      );
      expect(error.diagnostic?.message, '完成人机验证后仍被站点拦截');
      expect(error.statusCode, 200);
      expect(http.requests, hasLength(2));
      expect(host.openCalls, 1);
    });

    test('第二次非 2xx（非挑战）：同样固定文案拦截，不再次弹窗', () async {
      final http = _ResponsesHttpClient(<SourceResponse>[
        _challenge(),
        const SourceResponse(
          url: _searchUrl,
          statusCode: 500,
          body: '<html><body>server error</body></html>',
        ),
      ]);
      final host = _FakeAwaitHost(cookieHeader: 'cf_clearance=ok');
      final parser = _parser(http, host: host, store: InMemoryCookieStore());

      final error = await captureParserException(
        () => parser.search(_source(), 'abc'),
      );

      expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(
        error.diagnostic?.reasonCode,
        RuleDiagnosticCode.riskControlChallengeReason,
      );
      expect(error.diagnostic?.message, '完成人机验证后仍被站点拦截');
      expect(error.statusCode, 200);
      expect(http.requests, hasLength(2));
      expect(host.openCalls, 1);
    });

    test('browserAwaitHost 为 null：不弹窗、请求数 1、reason=challenge', () async {
      final http = _ResponsesHttpClient(<SourceResponse>[_challenge()]);
      final parser = _parser(http);

      final error = await captureParserException(
        () => parser.search(_source(), 'abc'),
      );

      expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(
        error.diagnostic?.reasonCode,
        RuleDiagnosticCode.riskControlChallengeReason,
      );
      expect(error.diagnostic?.message, _unsupportedMessage);
      expect(error.statusCode, 200);
      expect(http.requests, hasLength(1));
    });

    test('browserAwaitHost 不支持：不弹窗、请求数 1、reason=challenge', () async {
      final http = _ResponsesHttpClient(<SourceResponse>[_challenge()]);
      final host = _FakeAwaitHost(supports: false);
      final parser = _parser(http, host: host, store: InMemoryCookieStore());

      final error = await captureParserException(
        () => parser.search(_source(), 'abc'),
      );

      expect(host.openCalls, 0);
      expect(http.requests, hasLength(1));
      expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(
        error.diagnostic?.reasonCode,
        RuleDiagnosticCode.riskControlChallengeReason,
      );
      expect(error.diagnostic?.message, _unsupportedMessage);
      expect(error.statusCode, 200);
    });

    test('SourceWebViewException 全部映射 E_RISK_CONTROL + challenge 固定文案', () async {
      const cases = <String, String>{
        SourceWebViewErrorCode.browserCancelled: '人机验证已取消，书源请求被站点拦截',
        SourceWebViewErrorCode.browserTimeout: '人机验证超时，请稍后重试',
        SourceWebViewErrorCode.timeout: '人机验证超时，请稍后重试',
        SourceWebViewErrorCode.browserUnavailable: _unsupportedMessage,
        SourceWebViewErrorCode.capabilityUnavailable: _unsupportedMessage,
        SourceWebViewErrorCode.invalidRequest: '人机验证失败，书源请求被站点拦截',
        SourceWebViewErrorCode.payloadTooLarge: '人机验证失败，书源请求被站点拦截',
        SourceWebViewErrorCode.renderFailed: '人机验证失败，书源请求被站点拦截',
        SourceWebViewErrorCode.invalidResponse: '人机验证失败，书源请求被站点拦截',
      };
      for (final entry in cases.entries) {
        final http = _ResponsesHttpClient(<SourceResponse>[_challenge()]);
        final host = _FakeAwaitHost(
          error: SourceWebViewException(entry.key, '平台原始异常文本'),
        );
        final parser = _parser(http, host: host, store: InMemoryCookieStore());

        final error = await captureParserException(
          () => parser.search(_source(), 'abc'),
        );

        expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl,
            reason: entry.key);
        expect(
          error.diagnostic?.reasonCode,
          RuleDiagnosticCode.riskControlChallengeReason,
          reason: entry.key,
        );
        expect(error.diagnostic?.code,
            isNot(RuleDiagnosticCode.capabilityUnsupported),
            reason: entry.key);
        expect(error.diagnostic?.message, entry.value, reason: entry.key);
        expect(error.diagnostic?.message, isNot(contains('平台原始异常文本')),
            reason: entry.key);
        expect(error.statusCode, 200, reason: entry.key);
        expect(http.requests, hasLength(1), reason: entry.key);
        expect(host.openCalls, 1, reason: entry.key);
      }
    });

    test('非 SourceWebViewException 异常：固定文案且不泄露异常原文', () async {
      final http = _ResponsesHttpClient(<SourceResponse>[_challenge()]);
      final host = _FakeAwaitHost(error: StateError('platform-secret-text'));
      final parser = _parser(http, host: host, store: InMemoryCookieStore());

      final error = await captureParserException(
        () => parser.search(_source(), 'abc'),
      );

      expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(
        error.diagnostic?.reasonCode,
        RuleDiagnosticCode.riskControlChallengeReason,
      );
      expect(error.diagnostic?.message, '人机验证失败，书源请求被站点拦截');
      expect(error.diagnostic?.message, isNot(contains('platform-secret-text')));
      expect(error.statusCode, 200);
      expect(http.requests, hasLength(1));
    });

    test('loginCheckDiagnostic != null：跳过自动验证，host 调用 0 次', () async {
      final http = _ResponsesHttpClient(<SourceResponse>[_challenge()]);
      final host = _FakeAwaitHost(cookieHeader: 'cf_clearance=ok');
      final parser = _parser(http, host: host, store: InMemoryCookieStore());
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
        () => parser.search(source, 'abc'),
      );

      expect(host.openCalls, 0);
      expect(http.requests, hasLength(1));
      expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(
        error.diagnostic?.reasonCode,
        RuleDiagnosticCode.riskControlChallengeReason,
      );
      expect(error.diagnostic?.message, '站点要求人机验证，当前请求被拦截');
      expect(error.statusCode, 200);
    });

    test('跨源挑战地址：不弹窗，请求数 1', () async {
      const crossUrl = 'https://other.example.test/challenge';
      final http = _ResponsesHttpClient(<SourceResponse>[
        _challenge(url: crossUrl),
      ]);
      final host = _FakeAwaitHost();
      final parser = _parser(http, host: host, store: InMemoryCookieStore());

      final error = await captureParserException(
        () => parser.search(_source(), 'abc'),
      );

      expect(host.openCalls, 0);
      expect(http.requests, hasLength(1));
      expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(
        error.diagnostic?.reasonCode,
        RuleDiagnosticCode.riskControlChallengeReason,
      );
      expect(error.diagnostic?.message, _unsupportedMessage);
      expect(error.statusCode, 200);
    });

    test('私网挑战地址：不弹窗，请求数 1', () async {
      const privateBase = 'http://127.0.0.1:8080';
      const privateSearchUrl = '$privateBase/search?q=abc&page=1';
      final http = _ResponsesHttpClient(<SourceResponse>[
        _challenge(url: privateSearchUrl),
      ]);
      final host = _FakeAwaitHost();
      final parser = _parser(http, host: host, store: InMemoryCookieStore());

      final error = await captureParserException(
        () => parser.search(_source(base: privateBase), 'abc'),
      );

      expect(host.openCalls, 0);
      expect(http.requests, hasLength(1));
      expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(
        error.diagnostic?.reasonCode,
        RuleDiagnosticCode.riskControlChallengeReason,
      );
      expect(error.diagnostic?.message, _unsupportedMessage);
      expect(error.statusCode, 200);
    });
  });

  group('非挑战响应保持原行为', () {
    test('503 无挑战信号：仍为 E_HTTP 且可重试，不弹窗', () async {
      final http = _ResponsesHttpClient(<SourceResponse>[
        const SourceResponse(
          url: _searchUrl,
          statusCode: 503,
          body: '<html><body>service unavailable</body></html>',
        ),
      ]);
      final host = _FakeAwaitHost();
      final parser = _parser(http, host: host, store: InMemoryCookieStore());

      final error = await captureParserException(
        () => parser.search(_source(), 'abc'),
      );

      expect(error.diagnostic?.code, RuleDiagnosticCode.http);
      expect(error.statusCode, 503);
      expect(isRetryableParserError(error), isTrue);
      expect(host.openCalls, 0);
      expect(http.requests, hasLength(1));
    });

    test('403 无挑战信号：仍为 E_RISK_CONTROL + risk_control，不弹窗', () async {
      final http = _ResponsesHttpClient(<SourceResponse>[
        const SourceResponse(
          url: _searchUrl,
          statusCode: 403,
          body: '<html><body>forbidden</body></html>',
        ),
      ]);
      final host = _FakeAwaitHost();
      final parser = _parser(http, host: host, store: InMemoryCookieStore());

      final error = await captureParserException(
        () => parser.search(_source(), 'abc'),
      );

      expect(error.diagnostic?.code, RuleDiagnosticCode.riskControl);
      expect(
        error.diagnostic?.reasonCode,
        RuleDiagnosticCode.riskControlReason,
      );
      expect(error.statusCode, 403);
      expect(isRetryableParserError(error), isFalse);
      expect(host.openCalls, 0);
      expect(http.requests, hasLength(1));
    });

    test('403 + 中文弱词：识别为挑战并弹窗恢复，statusCode 记首次状态码', () async {
      final http = _ResponsesHttpClient(<SourceResponse>[
        const SourceResponse(
          url: _searchUrl,
          statusCode: 403,
          body: '<html><body>请完成安全验证</body></html>',
        ),
        _ok(),
      ]);
      final store = InMemoryCookieStore();
      final host = _FakeAwaitHost(cookieHeader: 'cf_clearance=ok');
      final parser = _parser(http, host: host, store: store);

      final books = await parser.search(_source(), 'abc');

      expect(books, hasLength(1));
      expect(books.single.name, '示例书籍');
      expect(host.openCalls, 1);
      expect(http.requests, hasLength(2));
      expect(store.getCookieHeader(_searchUrl), 'cf_clearance=ok');
    });
  });
}
