import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/services/mcp/html_analyzer.dart';
import 'package:legado_cross/services/mcp/mcp.dart';
import 'package:legado_cross/services/mcp/page_probe_service.dart';

import 'mcp_test_support.dart';

/// 记录请求的假传输层：不建立任何真实网络连接。
class _RecordingTransport implements PageProbeTransport {
  _RecordingTransport([this.response]);

  PageProbeTransportResponse? response;
  Object? error;
  final List<PageProbeTransportRequest> requests = <PageProbeTransportRequest>[];

  @override
  Future<PageProbeTransportResponse> send(
    PageProbeTransportRequest request,
  ) async {
    requests.add(request);
    final failure = error;
    if (failure != null) throw failure;
    return response ??
        const PageProbeTransportResponse(
          statusCode: 200,
          bodyBytes: <int>[],
        );
  }
}

Future<List<InternetAddress>> _publicDns(String host) async =>
    <InternetAddress>[InternetAddress('93.184.216.34')];

PageProbeTransportResponse _htmlResponse(
  String body, {
  int status = 200,
  String? contentType = 'text/html; charset=utf-8',
}) => PageProbeTransportResponse(
  statusCode: status,
  contentType: contentType,
  bodyBytes: utf8.encode(body),
);

McpTools _fetchTools(
  AppServices services,
  _RecordingTransport transport, {
  HtmlAnalyzer? analyzer,
}) => McpTools(
  services: services,
  pageProbe: PageProbeService(transport: transport, dnsLookup: _publicDns),
  htmlAnalyzer: analyzer,
);

Map<String, dynamic> _decode(McpToolResult result) =>
    Map<String, dynamic>.from(jsonDecode(result.text) as Map);

const String _sampleHtml = '''
<html><head>
<title>示例站点</title>
<meta name="description" content="示例描述">
<meta charset="utf-8">
</head><body>
<form action="/search" method="get"><input type="text" name="q"></form>
<a href="/book/1">书籍一</a>
<a href="https://example.test/book/2">书籍二</a>
</body></html>
''';

void main() {
  group('fetch_page', () {
    test('默认参数转发并返回 PageProbeResult JSON', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final transport = _RecordingTransport(
        _htmlResponse(
          '<html><head><title>示例</title></head><body><a href="/next">下一页</a></body></html>',
        ),
      );
      final tools = _fetchTools(services, transport);
      final result = await tools.call('fetch_page', <String, dynamic>{
        'url': '  https://example.test/page  ',
      });
      expect(result.isError, isFalse);
      final json = _decode(result);
      expect(json['ok'], isTrue);
      expect(json['status'], 200);
      expect(json['finalUrl'], 'https://example.test/page');
      expect(json['redirects'], isEmpty);
      expect(json['contentType'], 'text/html; charset=utf-8');
      expect(json['charset'], 'utf-8');
      expect(json['html'], contains('<title>示例</title>'));
      expect(json['truncated'], isFalse);
      expect(json['errorCode'], isNull);
      expect(json['errorMessage'], isNull);

      final request = transport.requests.single;
      expect(request.uri.toString(), 'https://example.test/page');
      expect(request.method, 'GET');
      expect(request.bodyBytes, isNull);
      expect(request.maxBytes, 256 * 1024);
      expect(request.timeout <= const Duration(seconds: 15), isTrue);
      expect(request.timeout > const Duration(seconds: 14), isTrue);
      expect(request.addresses.single.address, '93.184.216.34');
      expect(request.headers['User-Agent'], pageProbeDefaultUserAgent);
      expect(request.headers['Accept'], contains('text/html'));
    });

    test('自定义 method/headers/body/timeoutSec/maxBytes 转发', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final transport = _RecordingTransport(
        _htmlResponse('{"ok":true}', contentType: 'application/json'),
      );
      final tools = _fetchTools(services, transport);
      final result = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/api/search',
        'method': 'post',
        'headers': <String, dynamic>{
          'Content-Type': 'application/json',
          'X-Requested-With': 'XMLHttpRequest',
          'User-Agent': 'LegadoTest/1.0',
        },
        'body': '{"q":"abc"}',
        'timeoutSec': 7,
        'maxBytes': 1024,
      });
      expect(result.isError, isFalse);
      final json = _decode(result);
      expect(json['ok'], isTrue);
      expect(json['contentType'], 'application/json');
      final request = transport.requests.single;
      expect(request.method, 'POST');
      expect(request.bodyBytes, utf8.encode('{"q":"abc"}'));
      expect(request.maxBytes, 1024);
      expect(request.timeout <= const Duration(seconds: 7), isTrue);
      expect(request.timeout > const Duration(seconds: 6), isTrue);
      String? header(String name) {
        for (final entry in request.headers.entries) {
          if (entry.key.toLowerCase() == name) return entry.value;
        }
        return null;
      }

      expect(header('content-type'), 'application/json');
      expect(header('x-requested-with'), 'XMLHttpRequest');
      expect(header('user-agent'), 'LegadoTest/1.0');
    });

    test('非白名单请求头返回 E_INVALID_ARGUMENT 且不发请求', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final transport = _RecordingTransport(_htmlResponse('<html></html>'));
      final tools = _fetchTools(services, transport);
      final result = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/',
        'headers': <String, dynamic>{'Cookie': 'a=b'},
      });
      expect(result.isError, isFalse);
      final json = _decode(result);
      expect(json['ok'], isFalse);
      expect(json['errorCode'], 'E_INVALID_ARGUMENT');
      expect(json['errorMessage'], contains('白名单'));
      expect(transport.requests, isEmpty);
    });

    test('method/body/协议非法时返回结构化错误码', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final transport = _RecordingTransport(_htmlResponse('<html></html>'));
      final tools = _fetchTools(services, transport);

      final badMethod = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/',
        'method': 'DELETE',
      });
      expect(_decode(badMethod)['errorCode'], 'E_INVALID_ARGUMENT');

      final getWithBody = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/',
        'body': 'x=1',
      });
      expect(_decode(getWithBody)['errorCode'], 'E_INVALID_ARGUMENT');

      final badScheme = await tools.call('fetch_page', <String, dynamic>{
        'url': 'ftp://example.test/',
      });
      expect(_decode(badScheme)['errorCode'], 'E_INVALID_URL');
      expect(transport.requests, isEmpty);
    });

    test('回环地址与本地服务端口返回 E_SSRF_BLOCKED 且不发请求', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final transport = _RecordingTransport(_htmlResponse('<html></html>'));
      final tools = _fetchTools(services, transport);
      final loopback = await tools.call('fetch_page', <String, dynamic>{
        'url': 'http://127.0.0.1:8080/',
      });
      expect(_decode(loopback)['errorCode'], 'E_SSRF_BLOCKED');
      final blockedPort = await tools.call('fetch_page', <String, dynamic>{
        'url': 'http://93.184.216.34:1236/',
      });
      expect(_decode(blockedPort)['errorCode'], 'E_SSRF_BLOCKED');
      expect(transport.requests, isEmpty);
    });

    test('传输层异常返回 E_FETCH', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final transport = _RecordingTransport()
        ..error = SocketException('连接被拒绝');
      final tools = _fetchTools(services, transport);
      final result = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/',
      });
      final json = _decode(result);
      expect(json['ok'], isFalse);
      expect(json['errorCode'], 'E_FETCH');
      expect(json['errorMessage'], contains('抓取失败'));
    });

    test('参数类型校验', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final transport = _RecordingTransport(_htmlResponse('<html></html>'));
      final tools = _fetchTools(services, transport);

      final missing = await tools.call('fetch_page', <String, dynamic>{});
      expect(missing.isError, isTrue);
      expect(missing.text, '参数 url 不能为空');

      final badHeaders = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/',
        'headers': 'accept: */*',
      });
      expect(badHeaders.isError, isTrue);
      expect(badHeaders.text, '参数 headers 必须为对象');

      final badHeaderValue = await tools.call(
        'fetch_page',
        <String, dynamic>{
          'url': 'https://example.test/',
          'headers': <String, dynamic>{'accept': 1},
        },
      );
      expect(badHeaderValue.isError, isTrue);
      expect(badHeaderValue.text, '参数 headers 的值必须为字符串');

      final badTimeout = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/',
        'timeoutSec': 'fast',
      });
      expect(badTimeout.isError, isTrue);
      expect(badTimeout.text, '参数 timeoutSec 必须为整数');

      final badMaxBytes = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/',
        'maxBytes': 1.5,
      });
      expect(badMaxBytes.isError, isTrue);
      expect(badMaxBytes.text, '参数 maxBytes 必须为整数');
      expect(transport.requests, isEmpty);
    });

    test('timeoutSec / maxBytes 超出 schema 范围时报参数错误且不发请求', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final transport = _RecordingTransport(_htmlResponse('<html></html>'));
      final tools = _fetchTools(services, transport);
      final badTimeoutLow = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/',
        'timeoutSec': 0,
      });
      expect(badTimeoutLow.isError, isTrue);
      expect(badTimeoutLow.text, contains('参数 timeoutSec 必须在 1..15 之间'));
      final badTimeoutHigh = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/',
        'timeoutSec': pageProbeMaxTimeoutSec + 1,
      });
      expect(badTimeoutHigh.isError, isTrue);
      expect(
        badTimeoutHigh.text,
        contains('参数 timeoutSec 必须在 1..15 之间'),
      );
      final badMaxBytesLow = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/',
        'maxBytes': 0,
      });
      expect(badMaxBytesLow.isError, isTrue);
      expect(
        badMaxBytesLow.text,
        contains('参数 maxBytes 必须在 1..$pageProbeMaxBytesLimit 之间'),
      );
      final badMaxBytesHigh = await tools.call('fetch_page', <String, dynamic>{
        'url': 'https://example.test/',
        'maxBytes': pageProbeMaxBytesLimit + 1,
      });
      expect(badMaxBytesHigh.isError, isTrue);
      expect(transport.requests, isEmpty);
    });

    test('MCP 取消令牌触发提前取消（E_CANCELLED）', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final transport = _RecordingTransport(_htmlResponse('<html></html>'));
      final tools = _fetchTools(services, transport);
      final token = McpCancelToken()..cancel();
      final result = await tools.call(
        'fetch_page',
        <String, dynamic>{'url': 'https://example.test/'},
        McpCallContext(cancelToken: token),
      );
      expect(result.isError, isFalse);
      final json = _decode(result);
      expect(json['ok'], isFalse);
      expect(json['errorCode'], 'E_CANCELLED');
      expect(transport.requests, isEmpty);
    });
  });

  group('analyze_html', () {
    test('返回 HtmlAnalysis JSON 并解析相对地址', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final tools = McpTools(services: services);
      final result = await tools.call('analyze_html', <String, dynamic>{
        'html': _sampleHtml,
        'baseUrl': 'https://example.test/page/',
      });
      expect(result.isError, isFalse);
      final json = _decode(result);
      expect(json.keys.toSet(), <String>{
        'title',
        'charset',
        'meta',
        'forms',
        'links',
        'candidateSearchUrls',
      });
      expect(json['title'], '示例站点');
      expect(json['charset'], 'utf-8');
      final metas = (json['meta'] as List).cast<Map<String, dynamic>>();
      expect(
        metas.any(
          (meta) =>
              meta['name'] == 'description' && meta['content'] == '示例描述',
        ),
        isTrue,
      );
      final forms = (json['forms'] as List).cast<Map<String, dynamic>>();
      expect(forms, hasLength(1));
      expect(forms.single['action'], 'https://example.test/search');
      expect(forms.single['method'], 'GET');
      expect(forms.single['params'], <String>['q']);
      expect(json['links'], containsAll(<String>[
        'https://example.test/book/1',
        'https://example.test/book/2',
      ]));
      final candidates = (json['candidateSearchUrls'] as List)
          .cast<Map<String, dynamic>>();
      expect(candidates, isNotEmpty);
      expect(
        candidates.first['url'],
        'https://example.test/search?q={keyword}',
      );
      expect(candidates.first['source'], 'form');
      expect(candidates.first['parameter'], 'q');
      expect(candidates.first['method'], 'GET');
    });

    test('注入的 HtmlAnalyzer 配置生效（离线）', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final tools = McpTools(
        services: services,
        htmlAnalyzer: const HtmlAnalyzer(
          maxLinks: 1,
          maxForms: 1,
          maxMetas: 1,
          maxSearchCandidates: 1,
        ),
      );
      const html = '''
<html><head><title>多链接</title>
<meta name="a" content="1"><meta name="b" content="2"></head>
<body>
<a href="https://example.test/1">1</a><a href="https://example.test/2">2</a>
<form action="/s1"><input name="q"></form>
<form action="/s2"><input name="q"></form>
</body></html>
''';
      final result = await tools.call('analyze_html', <String, dynamic>{
        'html': html,
      });
      expect(result.isError, isFalse);
      final json = _decode(result);
      expect(json['links'] as List, hasLength(1));
      expect(json['forms'] as List, hasLength(1));
      expect(json['meta'] as List, hasLength(1));
      expect(json['candidateSearchUrls'] as List, hasLength(1));
    });

    test('html/baseUrl 参数校验', () async {
      final services = buildMcpTestServices();
      addTearDown(services.close);
      final tools = McpTools(services: services);
      final missing = await tools.call('analyze_html', <String, dynamic>{});
      expect(missing.isError, isTrue);
      expect(missing.text, '参数 html 不能为空');
      final blank = await tools.call('analyze_html', <String, dynamic>{
        'html': '   ',
      });
      expect(blank.isError, isTrue);
      expect(blank.text, '参数 html 不能为空');
      final wrongType = await tools.call('analyze_html', <String, dynamic>{
        'html': 1,
      });
      expect(wrongType.isError, isTrue);
      expect(wrongType.text, '参数 html 必须为字符串');
      final badBaseUrl = await tools.call('analyze_html', <String, dynamic>{
        'html': '<p>x</p>',
        'baseUrl': 1,
      });
      expect(badBaseUrl.isError, isTrue);
      expect(badBaseUrl.text, '参数 baseUrl 必须为字符串');
    });
  });
}
