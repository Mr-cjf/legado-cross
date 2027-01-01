import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/services/mcp/mcp.dart';

import '../../core/fixtures.dart';
import '../../core/parser/parser_test_support.dart';
import 'mcp_test_support.dart';

const String _testToken = 'test-token-123';

const List<String> _expectedToolNames = <String>[
  'save_source',
  'debug_source',
  'list_sources',
  'get_source',
  'delete_sources',
  'get_http_logs',
  'get_http_log',
  'set_http_log_recording',
  'get_cookies',
  'set_cookie',
  'clear_cookies',
  'eval_js',
  'check_source',
  'list_drafts',
  'get_draft',
  'browser_open',
  'browser_snapshot',
  'browser_eval_js',
  'list_pending_browser_requests',
  'claim_browser_request',
  'fetch_page',
  'analyze_html',
  'get_source_diagnostics',
  'get_source_failure',
];

const String _jsSourceText = '''
var source = {
  bookSourceUrl: "https://js.example.test/source",
  bookSourceName: "JS 书源",
  bookSourceGroup: "JS",
  searchUrl: "https://js.example.test/search?q={{key}}",
  ruleSearch: { bookList: ".item", name: "a@text", bookUrl: "a@href" }
};
''';

Future<String> _initializeSession(
  McpTestHttpClient client, {
  String token = _testToken,
}) async {
  final response = await client.postRpc(<String, dynamic>{
    'jsonrpc': '2.0',
    'id': 1,
    'method': 'initialize',
    'params': <String, dynamic>{
      'protocolVersion': '2025-06-18',
      'capabilities': <String, dynamic>{},
      'clientInfo': <String, dynamic>{'name': 'mcp-test', 'version': '1.0.0'},
    },
  }, token: token);
  expect(response.statusCode, 200);
  final sessionId = response.header('mcp-session-id');
  expect(sessionId, isNotNull);
  expect(sessionId, isNotEmpty);
  return sessionId!;
}

Future<Map<String, dynamic>> _callTool(
  McpTestHttpClient client,
  String sessionId,
  String name,
  Map<String, dynamic> arguments, {
  int id = 10,
}) async {
  final response = await client.postRpc(<String, dynamic>{
    'jsonrpc': '2.0',
    'id': id,
    'method': 'tools/call',
    'params': <String, dynamic>{'name': name, 'arguments': arguments},
  }, token: _testToken, sessionId: sessionId);
  expect(response.statusCode, 200);
  final body = response.json;
  expect(body['jsonrpc'], '2.0');
  expect(body['id'], id);
  return Map<String, dynamic>.from(body['result'] as Map);
}

String _resultText(Map<String, dynamic> result) {
  final content = result['content'] as List<dynamic>;
  expect(content, isNotEmpty);
  final first = content.first as Map<dynamic, dynamic>;
  expect(first['type'], 'text');
  return first['text'] as String;
}

bool _isToolError(Map<String, dynamic> result) => result['isError'] == true;

Map<String, dynamic> _errorOf(McpTestResponse response) {
  final body = response.json;
  expect(body['jsonrpc'], '2.0');
  expect(body['error'], isA<Map<String, dynamic>>());
  return Map<String, dynamic>.from(body['error'] as Map);
}

void main() {
  group('MCP Streamable HTTP 端点', () {
    late McpDraftTestHarness harness;
    late AppServices services;
    late McpServer server;
    late McpTestHttpClient client;

    setUp(() async {
      harness = await buildMcpDraftTestServices(
        initialSources: <BookSource>[
          searchSource(),
          BookSource.fromJson(minimalSampleJson()),
        ],
      );
      services = harness.services;
      server = McpServer(
        services: services,
        config: const McpServerConfig(port: 0, token: _testToken),
      );
      await server.start();
      client = McpTestHttpClient(server.port);
    });

    tearDown(() async {
      client.close();
      await server.stop();
      await harness.dispose();
    });

    test('initialize 返回协议版本、能力、serverInfo 与会话头（回显客户端版本）', () async {
      final response = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': <String, dynamic>{
          'protocolVersion': '2024-11-05',
          'capabilities': <String, dynamic>{},
          'clientInfo': <String, dynamic>{'name': 'mcp-test', 'version': '1.0'},
        },
      }, token: _testToken);
      expect(response.statusCode, 200);
      expect(response.header('mcp-session-id'), isNotNull);
      expect(response.header('cache-control'), 'no-store');
      final body = response.json;
      expect(body['jsonrpc'], '2.0');
      expect(body['id'], 1);
      final result = Map<String, dynamic>.from(body['result'] as Map);
      expect(result['protocolVersion'], '2024-11-05');
      final capabilities = Map<String, dynamic>.from(
        result['capabilities'] as Map,
      );
      expect(capabilities['tools'], isA<Map<String, dynamic>>());
      final serverInfo = Map<String, dynamic>.from(
        result['serverInfo'] as Map,
      );
      expect(serverInfo['name'], 'legado');
      expect(serverInfo['version'], isA<String>());
      expect(result['instructions'], isA<String>());

      // 未提供 protocolVersion 时回退到服务端默认版本。
      final fallback = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'initialize',
        'params': <String, dynamic>{},
      }, token: _testToken);
      final fallbackResult = Map<String, dynamic>.from(
        fallback.json['result'] as Map,
      );
      expect(fallbackResult['protocolVersion'], mcpProtocolVersion);

      // 受支持的其他版本回显客户端值。
      final supported = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'initialize',
        'params': <String, dynamic>{'protocolVersion': '2025-03-26'},
      }, token: _testToken);
      final supportedResult = Map<String, dynamic>.from(
        supported.json['result'] as Map,
      );
      expect(supportedResult['protocolVersion'], '2025-03-26');

      // 不受支持的版本回退到服务端默认版本。
      final unsupported = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 4,
        'method': 'initialize',
        'params': <String, dynamic>{'protocolVersion': '1999-01-01'},
      }, token: _testToken);
      final unsupportedResult = Map<String, dynamic>.from(
        unsupported.json['result'] as Map,
      );
      expect(unsupportedResult['protocolVersion'], mcpProtocolVersion);

      // 更高/未来版本（2026-07-28）同样回退到服务端支持版本。
      final future = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 6,
        'method': 'initialize',
        'params': <String, dynamic>{'protocolVersion': '2026-07-28'},
      }, token: _testToken);
      expect(future.statusCode, 200);
      expect(future.header('mcp-session-id'), isNotNull);
      final futureResult = Map<String, dynamic>.from(
        future.json['result'] as Map,
      );
      expect(futureResult['protocolVersion'], mcpProtocolVersion);
    });

    test('notifications/initialized 返回 202 空响应；ping 返回空结果', () async {
      final sessionId = await _initializeSession(client);
      final initialized = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      }, token: _testToken, sessionId: sessionId);
      expect(initialized.statusCode, 202);
      expect(initialized.body, isEmpty);

      final ping = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'ping',
      }, token: _testToken, sessionId: sessionId);
      expect(ping.statusCode, 200);
      final body = ping.json;
      expect(body['id'], 2);
      expect(body['result'], isA<Map<String, dynamic>>());
      expect(body['result'] as Map, isEmpty);
    });

    test('通知类请求（非 initialized）同样返回 202 空体', () async {
      final sessionId = await _initializeSession(client);
      final progress = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'method': 'notifications/progress',
        'params': <String, dynamic>{'progressToken': 'p1', 'progress': 50},
      }, token: _testToken, sessionId: sessionId);
      expect(progress.statusCode, 202);
      expect(progress.body, isEmpty);
    });

    test('Accept 联合类型被接受且响应为 application/json（不发 SSE 流）', () async {
      final response = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 11,
        'method': 'initialize',
        'params': <String, dynamic>{'protocolVersion': '2025-06-18'},
      }, token: _testToken, extraHeaders: <String, String>{
        'Accept': 'application/json, text/event-stream',
      });
      expect(response.statusCode, 200);
      expect(response.header('content-type'), contains('application/json'));
      expect(response.header('content-type'), isNot(contains('text/event-stream')));
      expect(response.json['result'], isA<Map<String, dynamic>>());
    });

    test('MCP-Protocol-Version 请求头保持既有合法行为', () async {
      final sessionId = await _initializeSession(client);

      final legal = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 12,
        'method': 'tools/list',
      }, token: _testToken, sessionId: sessionId, extraHeaders: <String, String>{
        'MCP-Protocol-Version': mcpProtocolVersion,
      });
      expect(legal.statusCode, 200);
      expect(legal.json['result'], isA<Map<String, dynamic>>());

      // 未知协议版本头按既有语义忽略，不改变响应。
      final unknown = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 13,
        'method': 'ping',
      }, token: _testToken, sessionId: sessionId, extraHeaders: <String, String>{
        'MCP-Protocol-Version': '1999-01-01',
      });
      expect(unknown.statusCode, 200);
      expect(unknown.json['id'], 13);
    });

    test('tools/list 返回全部 24 个工具（无 confirm/cancel）', () async {
      final sessionId = await _initializeSession(client);
      final response = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/list',
      }, token: _testToken, sessionId: sessionId);
      expect(response.statusCode, 200);
      final result = Map<String, dynamic>.from(
        response.json['result'] as Map,
      );
      final tools = (result['tools'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(tools.map((tool) => tool['name']).toList(), _expectedToolNames);
      for (final tool in tools) {
        expect(tool['description'], isA<String>());
        final schema = Map<String, dynamic>.from(tool['inputSchema'] as Map);
        expect(schema['type'], 'object');
        expect(schema['properties'], isA<Map<String, dynamic>>());
        expect(tool['annotations'], isA<Map<String, dynamic>>());
      }
    });

    test('tools/call: list_sources / save_source / get_source / delete_sources', () async {
      final sessionId = await _initializeSession(client);

      final listed = await _callTool(
        client,
        sessionId,
        'list_sources',
        <String, dynamic>{},
      );
      expect(_isToolError(listed), isFalse);
      expect(_resultText(listed), contains('共 2 条'));
      expect(_resultText(listed), contains('测试源'));
      expect(_resultText(listed), contains('最小书源'));

      final saved = await _callTool(client, sessionId, 'save_source', {
        'source': _jsSourceText,
        'format': 'js',
      });
      expect(_isToolError(saved), isFalse);
      expect(_resultText(saved), contains('"saved": false'));
      expect(_resultText(saved), contains('已创建书源草案'));
      final savedJson = jsonDecode(_resultText(saved)) as Map<String, dynamic>;
      final draftId = savedJson['draftId'] as String;
      expect(savedJson['revision'], 1);

      // 远程保存仅创建草案：正式库不出现该 JS 书源。
      final notFormal = await _callTool(client, sessionId, 'get_source', {
        'url': 'https://js.example.test/source',
      });
      expect(_isToolError(notFormal), isTrue);
      expect(_resultText(notFormal), '未找到书源，请检查书源地址');

      final deleted = await _callTool(client, sessionId, 'delete_sources', {
        'urls': <String>['https://js.example.test/source', sampleSourceUrlB],
      });
      expect(_isToolError(deleted), isFalse);
      final deletedJson =
          jsonDecode(_resultText(deleted)) as Map<String, dynamic>;
      expect(deletedJson['pending'], true);
      expect((deletedJson['drafts'] as List<dynamic>), hasLength(2));

      // 删除也只是草案：正式库书源仍在。
      final stillThere = await _callTool(client, sessionId, 'get_source', {
        'url': sampleSourceUrlB,
      });
      expect(_isToolError(stillThere), isFalse);

      // 草案查询工具可用；远程不暴露 confirm/cancel。
      final listedDrafts = await _callTool(
        client,
        sessionId,
        'list_drafts',
        <String, dynamic>{},
      );
      expect(_isToolError(listedDrafts), isFalse);
      expect(_resultText(listedDrafts), contains(draftId));
      final draftDetail = await _callTool(client, sessionId, 'get_draft', {
        'id': draftId,
      });
      expect(_isToolError(draftDetail), isFalse);
      expect(_resultText(draftDetail), contains('"candidate"'));
      expect(
        _expectedToolNames.where(
          (name) => name.contains('confirm') || name.contains('cancel'),
        ),
        isEmpty,
      );
    });

    test('tools/call: HTTP 日志记录开关 / debug_source / get_http_logs / get_http_log', () async {
      final sessionId = await _initializeSession(client);

      final off = await _callTool(client, sessionId, 'set_http_log_recording', {
        'enabled': false,
      });
      expect(_resultText(off), 'HTTP 日志记录已关闭');
      expect(services.httpLogStore.recording, isFalse);
      final on = await _callTool(client, sessionId, 'set_http_log_recording', {
        'enabled': true,
      });
      expect(_resultText(on), 'HTTP 日志记录已开启');
      expect(services.httpLogStore.recording, isTrue);

      final debugged = await _callTool(client, sessionId, 'debug_source', {
        'url': testSourceUrl,
        'key': 'abc',
        'timeoutSec': 20,
      });
      expect(_isToolError(debugged), isFalse);
      expect(_resultText(debugged), contains('结果数量: 2'));
      expect(_resultText(debugged), contains('示例书籍'));
      expect(services.debugger.isBusy, isFalse);

      final logs = await _callTool(client, sessionId, 'get_http_logs', {
        'limit': 5,
      });
      expect(_isToolError(logs), isFalse);
      expect(_resultText(logs), contains('最新 1 条'));
      expect(_resultText(logs), contains(mcpTestSearchUrl));

      final entryId = services.httpLogStore.list().first.id;
      final detail = await _callTool(client, sessionId, 'get_http_log', {
        'id': entryId,
      });
      expect(_isToolError(detail), isFalse);
      expect(_resultText(detail), contains('url: $mcpTestSearchUrl'));
      expect(_resultText(detail), contains('statusCode: 200'));
    });

    test('tools/call: check_source 四段汇总与未找到书源', () async {
      final sessionId = await _initializeSession(client);

      final result = await _callTool(client, sessionId, 'check_source', {
        'urls': <String>[testSourceUrl, sampleSourceUrlB],
      });
      expect(_isToolError(result), isFalse);
      final text = _resultText(result);
      expect(text, contains('失败（1）：'));
      expect(text, contains('通过（1）：'));
      expect(text, contains('无法校验（0）：'));
      expect(text, contains('未完成（0）：'));
      expect(
        text,
        contains('$sampleSourceUrlB：searchUrl 已配置但缺少 ruleSearch.bookList'),
      );
      expect(text, contains('- $testSourceUrl'));

      final missing = await _callTool(client, sessionId, 'check_source', {
        'urls': <String>['https://example.test/missing'],
      });
      expect(_isToolError(missing), isTrue);
      expect(_resultText(missing), '未找到书源：https://example.test/missing');
    });

    test('tools/call: Cookie 工具与 eval_js', () async {
      final sessionId = await _initializeSession(client);

      final set = await _callTool(client, sessionId, 'set_cookie', {
        'url': 'https://example.test/book/1',
        'cookie': 'token=abc; uid=7',
      });
      expect(_isToolError(set), isFalse);
      expect(_resultText(set), 'Cookie 已写入');

      final read = await _callTool(client, sessionId, 'get_cookies', {
        'url': 'https://example.test/other',
      });
      expect(_resultText(read), 'token=abc; uid=7');

      final cleared = await _callTool(client, sessionId, 'clear_cookies', {
        'url': 'https://example.test/',
      });
      expect(_resultText(cleared), 'Cookie 已清除');

      final afterClear = await _callTool(client, sessionId, 'get_cookies', {
        'url': 'https://example.test/',
      });
      expect(_resultText(afterClear), '（该域名没有 Cookie）');

      final evalResult = await _callTool(client, sessionId, 'eval_js', {
        'js': 'return 1;',
      });
      expect(_isToolError(evalResult), isTrue);
      expect(_resultText(evalResult), contains('未接入 JS 引擎'));
      expect(_resultText(evalResult), contains('eval_js 暂不支持'));
    });

    test('tools/call 参数错误返回 isError 结果（HTTP 200）', () async {
      final sessionId = await _initializeSession(client);

      final missingUrl = await _callTool(
        client,
        sessionId,
        'get_source',
        <String, dynamic>{},
      );
      expect(_isToolError(missingUrl), isTrue);
      expect(_resultText(missingUrl), '参数 url 不能为空');

      final wrongType = await _callTool(client, sessionId, 'get_source', {
        'url': 5,
      });
      expect(_isToolError(wrongType), isTrue);
      expect(_resultText(wrongType), '参数 url 必须为字符串');
    });

    test('鉴权：缺失/错误 token 返回 401', () async {
      final missing = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      });
      expect(missing.statusCode, 401);
      expect(missing.body, mcpTokenErrorMessage);

      final wrong = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }, token: 'wrong-token');
      expect(wrong.statusCode, 401);
      expect(wrong.body, mcpTokenErrorMessage);

      final empty = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }, token: '');
      expect(empty.statusCode, 401);
    });

    test('JSON-RPC 错误：未知方法 / 未知工具 / 参数对象缺失或非对象', () async {
      final sessionId = await _initializeSession(client);

      final unknownMethod = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 4,
        'method': 'resources/list',
      }, token: _testToken, sessionId: sessionId);
      expect(unknownMethod.statusCode, 200);
      expect(unknownMethod.json['id'], 4);
      final methodError = _errorOf(unknownMethod);
      expect(methodError['code'], -32601);
      expect(methodError['message'], contains('Method not found'));

      final unknownTool = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 5,
        'method': 'tools/call',
        'params': <String, dynamic>{
          'name': 'no_such_tool',
          'arguments': <String, dynamic>{},
        },
      }, token: _testToken, sessionId: sessionId);
      expect(unknownTool.statusCode, 200);
      final toolError = _errorOf(unknownTool);
      expect(toolError['code'], -32602);
      expect(toolError['message'], contains('未知工具'));
      expect(toolError['message'], contains('no_such_tool'));

      final noParams = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 6,
        'method': 'tools/call',
      }, token: _testToken, sessionId: sessionId);
      expect(_errorOf(noParams)['code'], -32602);

      final noName = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 7,
        'method': 'tools/call',
        'params': <String, dynamic>{'arguments': <String, dynamic>{}},
      }, token: _testToken, sessionId: sessionId);
      expect(_errorOf(noName)['code'], -32602);

      final badArguments = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 8,
        'method': 'tools/call',
        'params': <String, dynamic>{'name': 'list_sources', 'arguments': 'x'},
      }, token: _testToken, sessionId: sessionId);
      final argsError = _errorOf(badArguments);
      expect(argsError['code'], -32602);
      expect(argsError['message'], contains('arguments'));
    });

    test('server/discover：回 200 + -32601 且不建会话、不登记活动、不消耗初始化状态', () async {
      final activity = McpActivityTracker();
      final discoverServices = buildMcpTestServices();
      final discoverServer = McpServer(
        services: discoverServices,
        config: const McpServerConfig(port: 0, token: _testToken),
        activity: activity,
      );
      await discoverServer.start();
      final discoverClient = McpTestHttpClient(discoverServer.port);
      try {
        // 带数字 id 与 _meta 参数：无会话、不误回 5xx/400。
        final numeric = await discoverClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 42,
          'method': 'server/discover',
          'params': <String, dynamic>{
            '_meta': <String, dynamic>{
              'io.modelcontextprotocol/clientInfo': <String, dynamic>{
                'name': 'dsh',
                'version': '2.2.0',
              },
            },
          },
        }, token: _testToken);
        expect(numeric.statusCode, 200);
        expect(numeric.header('content-type'), contains('application/json'));
        expect(numeric.header('mcp-session-id'), isNull);
        expect(numeric.json['jsonrpc'], '2.0');
        expect(numeric.json['id'], 42);
        expect(numeric.json.containsKey('result'), isFalse);
        final error = Map<String, dynamic>.from(numeric.json['error'] as Map);
        expect(error['code'], -32601);
        expect(error['message'], 'Method not found');

        // 字符串 id 回显。
        final stringId = await discoverClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 'discover-1',
          'method': 'server/discover',
        }, token: _testToken);
        expect(stringId.statusCode, 200);
        expect(stringId.json['id'], 'discover-1');
        expect(_errorOf(stringId)['code'], -32601);

        // 无 id 按通知语义：202 空体，不返回 5xx。
        final noId = await discoverClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'method': 'server/discover',
        }, token: _testToken);
        expect(noId.statusCode, 202);
        expect(noId.statusCode, lessThan(500));
        expect(noId.body, isEmpty);

        // 多次探测不创建会话、不登记活动。
        expect(activity.value.activeSessions, 0);
        expect(activity.value.activeCalls, 0);
        expect(activity.value.lastActivity, isNull);

        // 初始化状态未被消耗：随后 initialize 正常并登记会话。
        final sessionId = await _initializeSession(discoverClient);
        expect(sessionId, isNotEmpty);
        await _waitFor(() => activity.value.activeSessions == 1);
      } finally {
        discoverClient.close();
        await discoverServer.stop();
        discoverServices.close();
        activity.dispose();
      }
    });

    test('未初始化状态下的 tools/list 现状：无会话亦可 200 返回工具列表', () async {
      final response = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 21,
        'method': 'tools/list',
      }, token: _testToken);
      expect(response.statusCode, 200);
      expect(response.header('mcp-session-id'), isNull);
      final result = Map<String, dynamic>.from(response.json['result'] as Map);
      final tools = (result['tools'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(tools.map((tool) => tool['name']).toList(), _expectedToolNames);
    });

    test('JSON-RPC 错误：解析失败 / 非法请求', () async {
      final parseError = await client.postRaw('{not json', token: _testToken);
      expect(parseError.statusCode, 200);
      expect(parseError.json['id'], isNull);
      expect(_errorOf(parseError)['code'], -32700);

      final noMethod = await client.postRaw(
        '{"jsonrpc":"2.0","id":1}',
        token: _testToken,
      );
      expect(_errorOf(noMethod)['code'], -32600);

      final arrayBody = await client.postRaw(
        '[{"jsonrpc":"2.0","id":1,"method":"ping"}]',
        token: _testToken,
      );
      expect(arrayBody.json['id'], isNull);
      expect(_errorOf(arrayBody)['code'], -32600);

      final wrongVersion = await client.postRpc(<String, dynamic>{
        'jsonrpc': '1.0',
        'id': 1,
        'method': 'ping',
      }, token: _testToken);
      expect(_errorOf(wrongVersion)['code'], -32600);

      final badId = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': <String, dynamic>{'bad': true},
        'method': 'ping',
      }, token: _testToken);
      expect(badId.json['id'], isNull);
      expect(_errorOf(badId)['code'], -32600);
    });

    test('会话：未知 Mcp-Session-Id 返回 404；DELETE 终止会话', () async {
      final unknown = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }, token: _testToken, sessionId: 'unknown-session');
      expect(unknown.statusCode, 404);

      final sessionId = await _initializeSession(client);
      final deleted = await client.send(
        'DELETE',
        '/mcp',
        headers: <String, String>{
          'X-Legado-Token': _testToken,
          'Mcp-Session-Id': sessionId,
        },
      );
      expect(deleted.statusCode, 204);

      final afterDelete = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }, token: _testToken, sessionId: sessionId);
      expect(afterDelete.statusCode, 404);

      final deleteUnknown = await client.send(
        'DELETE',
        '/mcp',
        headers: <String, String>{
          'X-Legado-Token': _testToken,
          'Mcp-Session-Id': 'unknown-session',
        },
      );
      expect(deleteUnknown.statusCode, 404);
    });

    test('HTTP 层：路径 / 方法 / Content-Type / Origin', () async {
      final wrongPath = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }, token: _testToken, extraHeaders: <String, String>{});
      expect(wrongPath.statusCode, 200);

      final notFound = await client.send(
        'POST',
        '/other',
        headers: <String, String>{
          'X-Legado-Token': _testToken,
          'content-type': 'application/json',
        },
        body: '{}',
      );
      expect(notFound.statusCode, 404);

      final get = await client.send(
        'GET',
        '/mcp',
        headers: <String, String>{'X-Legado-Token': _testToken},
      );
      expect(get.statusCode, 405);
      expect(get.header('allow'), 'POST, DELETE');
      // 不回退到伪 SSE：GET 只有文本错误体。
      expect(get.header('content-type'), contains('text/plain'));
      expect(get.header('content-type'), isNot(contains('text/event-stream')));
      expect(get.body, 'Method not allowed');

      final wrongType = await client.send(
        'POST',
        '/mcp',
        headers: <String, String>{
          'X-Legado-Token': _testToken,
          'content-type': 'text/plain',
        },
        body: '{}',
      );
      expect(wrongType.statusCode, 415);

      final badOrigin = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }, token: _testToken, extraHeaders: <String, String>{
        'Origin': 'http://evil.test',
      });
      expect(badOrigin.statusCode, 403);

      final localOrigin = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }, token: _testToken, extraHeaders: <String, String>{
        'Origin': 'http://localhost:5173',
      });
      expect(localOrigin.statusCode, 200);

      final duplicateOrigin = await client.postRpc(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }, token: _testToken, extraHeaders: <String, String>{
        'Origin': 'http://localhost:5173',
      }, addedHeaders: const <MapEntry<String, String>>[
        MapEntry<String, String>('Origin', 'http://evil.test'),
      ]);
      expect(duplicateOrigin.statusCode, 403);
    });

    test('活动跟踪：initialize / tools/call / DELETE 更新快照', () async {
      final activity = McpActivityTracker();
      final trackedServices = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      final trackedServer = McpServer(
        services: trackedServices,
        config: const McpServerConfig(port: 0, token: _testToken),
        activity: activity,
      );
      await trackedServer.start();
      final trackedClient = McpTestHttpClient(trackedServer.port);
      try {
        expect(activity.value.activeSessions, 0);
        final sessionId = await _initializeSession(trackedClient);
        // 响应发送完成与 sessionOpened 之间存在异步边界，轮询等待登记完成。
        await _waitFor(() => activity.value.activeSessions == 1);
        expect(activity.value.lastActivity, isNotNull);

        final listed = await _callTool(
          trackedClient,
          sessionId,
          'list_sources',
          <String, dynamic>{},
        );
        expect(_isToolError(listed), isFalse);
        // 客户端收到响应与服务端 finally 收尾之间存在事件循环竞态，轮询等待归零。
        await _waitFor(() => activity.value.activeCalls == 0);
        expect(activity.value.lastToolName, 'list_sources');
        expect(activity.value.lastToolSucceeded, isTrue);
        expect(activity.value.debugging, isFalse);

        // tools/list 不属于工具调用，不改变计数与最近工具名。
        final descriptors = await trackedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 20,
          'method': 'tools/list',
        }, token: _testToken, sessionId: sessionId);
        expect(descriptors.statusCode, 200);
        expect(activity.value.activeCalls, 0);
        expect(activity.value.lastToolName, 'list_sources');

        final deleted = await trackedClient.send(
          'DELETE',
          '/mcp',
          headers: <String, String>{
            'X-Legado-Token': _testToken,
            'Mcp-Session-Id': sessionId,
          },
        );
        expect(deleted.statusCode, 204);
        expect(activity.value.activeSessions, 0);
      } finally {
        trackedClient.close();
        await trackedServer.stop();
        trackedServices.close();
        activity.dispose();
      }
    });
    test('活动登记失败（beginToolCall 抛错）时不残留请求 id，同 id 可重试', () async {
      final tracker = _ThrowingActivityTracker();
      final services = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
      );
      final server = McpServer(
        services: services,
        config: const McpServerConfig(port: 0, token: _testToken),
        activity: tracker,
      );
      await server.start();
      final client = McpTestHttpClient(server.port);
      try {
        final sessionId = await _initializeSession(client);

        tracker.throwOnToolCall = true;
        final failed = await client.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 42,
          'method': 'tools/call',
          'params': <String, dynamic>{
            'name': 'list_sources',
            'arguments': <String, dynamic>{},
          },
        }, token: _testToken, sessionId: sessionId);
        expect(failed.statusCode, 200);
        expect(failed.json['id'], 42);
        expect(_errorOf(failed)['code'], -32603);

        // 不残留：同 id 再次调用应正常执行，而不是被判「重复的请求 id」。
        tracker.throwOnToolCall = false;
        final retried = await client.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 42,
          'method': 'tools/call',
          'params': <String, dynamic>{
            'name': 'list_sources',
            'arguments': <String, dynamic>{},
          },
        }, token: _testToken, sessionId: sessionId);
        expect(retried.statusCode, 200);
        expect(retried.json['id'], 42);
        expect(retried.json['error'], isNull);
        final result = Map<String, dynamic>.from(retried.json['result'] as Map);
        expect(_isToolError(result), isFalse);
      } finally {
        client.close();
        await server.stop();
        services.close();
        tracker.dispose();
      }
    });
  });

  group('McpServer 配置与会话外场景', () {
    test('未配置 token 时允许匿名访问', () async {
      final openServices = buildMcpTestServices();
      final openServer = McpServer(
        services: openServices,
        config: const McpServerConfig(port: 0),
      );
      await openServer.start();
      final openClient = McpTestHttpClient(openServer.port);
      try {
        expect(openServer.isRunning, isTrue);
        expect(openServer.endpoint, 'http://127.0.0.1:${openServer.port}/mcp');
        final response = await openClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': <String, dynamic>{'protocolVersion': '2025-06-18'},
        });
        expect(response.statusCode, 200);
        expect(response.header('mcp-session-id'), isNotNull);
      } finally {
        openClient.close();
        await openServer.stop();
        openServices.close();
      }
      expect(openServer.isRunning, isFalse);
    });

    test('notifications/cancelled 取消进行中的 debug_source 调用', () async {
      final inner = GatedSourceHttpClient(<String, Object>{
        mcpTestSearchUrl: '<html></html>',
      });
      final gatedServices = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
        innerHttpClient: inner,
      );
      final gatedServer = McpServer(
        services: gatedServices,
        config: const McpServerConfig(port: 0, token: _testToken),
      );
      await gatedServer.start();
      final gatedClient = McpTestHttpClient(gatedServer.port);
      try {
        final sessionId = await _initializeSession(gatedClient);
        final pending = gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 7,
          'method': 'tools/call',
          'params': <String, dynamic>{
            'name': 'debug_source',
            'arguments': <String, dynamic>{'url': testSourceUrl, 'key': 'abc'},
          },
        }, token: _testToken, sessionId: sessionId);
        await _waitFor(() => inner.requests.isNotEmpty);
        expect(gatedServices.debugger.isBusy, isTrue);

        final cancel = await gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'method': 'notifications/cancelled',
          'params': <String, dynamic>{'requestId': 7, 'reason': '用户取消'},
        }, token: _testToken, sessionId: sessionId);
        expect(cancel.statusCode, 202);

        // 已取消的调用不再发送 JSON-RPC 响应（202 空体）。
        final result = await pending;
        expect(result.statusCode, 202);
        expect(result.body, isEmpty);
        expect(gatedServices.debugger.isBusy, isFalse);
      } finally {
        gatedClient.close();
        await gatedServer.stop();
        gatedServices.close();
      }
    });

    test('notifications/cancelled 仅按会话精确匹配，不跨会话取消', () async {
      final inner = GatedSourceHttpClient(<String, Object>{
        mcpTestSearchUrl: '<html></html>',
      });
      final gatedServices = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
        innerHttpClient: inner,
      );
      final gatedServer = McpServer(
        services: gatedServices,
        config: const McpServerConfig(port: 0, token: _testToken),
      );
      await gatedServer.start();
      final gatedClient = McpTestHttpClient(gatedServer.port);
      try {
        final sessionA = await _initializeSession(gatedClient);
        final sessionB = await _initializeSession(gatedClient);
        final pending = _callTool(gatedClient, sessionA, 'debug_source', {
          'url': testSourceUrl,
          'key': 'abc',
        }, id: 7);
        await _waitFor(() => inner.requests.isNotEmpty);

        // 另一会话发送相同 requestId 的取消通知，不应影响会话 A 的调用。
        final crossCancel = await gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'method': 'notifications/cancelled',
          'params': <String, dynamic>{'requestId': 7},
        }, token: _testToken, sessionId: sessionB);
        expect(crossCancel.statusCode, 202);
        expect(gatedServices.debugger.isBusy, isTrue);

        inner.gate.complete();
        final result = await pending;
        expect(_isToolError(result), isFalse);
        expect(_resultText(result), contains('结果数量: 2'));
      } finally {
        gatedClient.close();
        await gatedServer.stop();
        gatedServices.close();
      }
    });

    test('同一会话进行中的重复 requestId 被拒绝（-32600）', () async {
      final inner = GatedSourceHttpClient(<String, Object>{
        mcpTestSearchUrl: '<html></html>',
      });
      final gatedServices = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
        innerHttpClient: inner,
      );
      final gatedServer = McpServer(
        services: gatedServices,
        config: const McpServerConfig(port: 0, token: _testToken),
      );
      await gatedServer.start();
      final gatedClient = McpTestHttpClient(gatedServer.port);
      try {
        final sessionId = await _initializeSession(gatedClient);
        final pending = _callTool(gatedClient, sessionId, 'debug_source', {
          'url': testSourceUrl,
          'key': 'abc',
        }, id: 7);
        await _waitFor(() => inner.requests.isNotEmpty);

        final duplicate = await gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 7,
          'method': 'tools/call',
          'params': <String, dynamic>{
            'name': 'debug_source',
            'arguments': <String, dynamic>{'url': testSourceUrl, 'key': 'abc'},
          },
        }, token: _testToken, sessionId: sessionId);
        expect(duplicate.statusCode, 200);
        final error = _errorOf(duplicate);
        expect(error['code'], -32600);

        inner.gate.complete();
        final result = await pending;
        expect(_isToolError(result), isFalse);
      } finally {
        gatedClient.close();
        await gatedServer.stop();
        gatedServices.close();
      }
    });

    test('请求体超限返回 413 并设置 connection: close；非法 UTF-8 返回 -32700', () async {
      final smallServices = buildMcpTestServices();
      final smallServer = McpServer(
        services: smallServices,
        config: const McpServerConfig(
          port: 0,
          token: _testToken,
          maxBodyBytes: 16,
        ),
      );
      await smallServer.start();
      final smallClient = McpTestHttpClient(smallServer.port);
      try {
        final tooLarge = await smallClient.postRaw(
          '{"jsonrpc":"2.0","id":1,"method":"ping"}',
          token: _testToken,
        );
        expect(tooLarge.statusCode, 413);
        expect(tooLarge.header('connection'), 'close');
      } finally {
        smallClient.close();
        await smallServer.stop();
        smallServices.close();
      }

      final utf8Services = buildMcpTestServices();
      final utf8Server = McpServer(
        services: utf8Services,
        config: const McpServerConfig(port: 0, token: _testToken),
      );
      await utf8Server.start();
      final utf8Client = McpTestHttpClient(utf8Server.port);
      try {
        final response = await utf8Client.sendBytes(
          'POST',
          '/mcp',
          headers: <String, String>{
            'content-type': 'application/json',
            'X-Legado-Token': _testToken,
          },
          body: <int>[0x7B, 0xFF, 0xFE, 0x7D],
        );
        expect(response.statusCode, 200);
        expect(response.json['id'], isNull);
        expect(_errorOf(response)['code'], -32700);
      } finally {
        utf8Client.close();
        await utf8Server.stop();
        utf8Services.close();
      }
    });

    test('并发 start() 共享同一次启动', () async {
      final concurrentServices = buildMcpTestServices();
      final concurrentServer = McpServer(
        services: concurrentServices,
        config: const McpServerConfig(port: 0),
      );
      try {
        await Future.wait<void>([
          concurrentServer.start(),
          concurrentServer.start(),
        ]);
        expect(concurrentServer.isRunning, isTrue);
        expect(concurrentServer.port, greaterThan(0));
      } finally {
        await concurrentServer.stop();
        concurrentServices.close();
      }
    });

    test('start 未完成时调用 stop，最终不在监听且可重新启动', () async {
      final raceServices = buildMcpTestServices();
      final raceServer = McpServer(
        services: raceServices,
        config: const McpServerConfig(port: 0),
      );
      try {
        final startFuture = raceServer.start();
        final stopFuture = raceServer.stop();
        await Future.wait<void>([startFuture, stopFuture]);
        expect(raceServer.isRunning, isFalse);

        await raceServer.start();
        expect(raceServer.isRunning, isTrue);
      } finally {
        await raceServer.stop();
        raceServices.close();
      }
      expect(raceServer.isRunning, isFalse);
    });

    test('initialize 响应发送失败不登记会话、不计数，后续可正常初始化', () async {
      final activity = McpActivityTracker();
      final failServices = buildMcpTestServices();
      var shouldFail = true;
      final flakyServer = McpServer(
        services: failServices,
        config: const McpServerConfig(port: 0, token: _testToken),
        activity: activity,
        initializeResponseSender: (request, body, headers) async {
          if (shouldFail) {
            shouldFail = false;
            throw StateError('模拟发送失败');
          }
          request.response.statusCode = HttpStatus.ok;
          request.response.headers.contentType = ContentType.json;
          headers.forEach(request.response.headers.set);
          request.response.write(jsonEncode(body));
          await request.response.close();
        },
      );
      await flakyServer.start();
      final flakyClient = McpTestHttpClient(flakyServer.port);
      try {
        final failed = await flakyClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': <String, dynamic>{'protocolVersion': '2025-06-18'},
        }, token: _testToken);
        expect(failed.statusCode, 500);
        expect(activity.value.activeSessions, 0);
        expect(activity.value.lastActivity, isNull);

        final ok = await flakyClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'initialize',
          'params': <String, dynamic>{'protocolVersion': '2025-06-18'},
        }, token: _testToken);
        expect(ok.statusCode, 200);
        expect(ok.header('mcp-session-id'), isNotNull);
        await _waitFor(() => activity.value.activeSessions == 1);
      } finally {
        flakyClient.close();
        await flakyServer.stop();
        failServices.close();
        activity.dispose();
      }
    });

    test('重复 initialize 携带旧会话 id 时关闭旧会话并取消在途调用', () async {
      final inner = GatedSourceHttpClient(<String, Object>{
        mcpTestSearchUrl: '<html></html>',
      });
      final gatedServices = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
        innerHttpClient: inner,
      );
      final activity = McpActivityTracker();
      final gatedServer = McpServer(
        services: gatedServices,
        config: const McpServerConfig(port: 0, token: _testToken),
        activity: activity,
      );
      await gatedServer.start();
      final gatedClient = McpTestHttpClient(gatedServer.port);
      try {
        final oldSession = await _initializeSession(gatedClient);
        await _waitFor(() => activity.value.activeSessions == 1);

        final pending = gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 7,
          'method': 'tools/call',
          'params': <String, dynamic>{
            'name': 'debug_source',
            'arguments': <String, dynamic>{'url': testSourceUrl, 'key': 'abc'},
          },
        }, token: _testToken, sessionId: oldSession);
        await _waitFor(() => inner.requests.isNotEmpty);
        expect(activity.value.debugging, isTrue);
        expect(activity.value.activeCalls, 1);

        final reinit = await gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'initialize',
          'params': <String, dynamic>{'protocolVersion': '2025-06-18'},
        }, token: _testToken, sessionId: oldSession);
        expect(reinit.statusCode, 200);
        final newSession = reinit.header('mcp-session-id');
        expect(newSession, isNotNull);
        expect(newSession, isNot(oldSession));
        // 旧会话在发送新响应前已关闭：活动项即时收尾。
        expect(activity.value.activeCalls, 0);
        expect(activity.value.debugging, isFalse);
        await _waitFor(() => activity.value.activeSessions == 1);

        final pendingResult = await pending;
        expect(pendingResult.statusCode, 202);
        expect(pendingResult.body, isEmpty);

        final oldPing = await gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 9,
          'method': 'ping',
        }, token: _testToken, sessionId: oldSession);
        expect(oldPing.statusCode, 404);

        final newPing = await gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 10,
          'method': 'ping',
        }, token: _testToken, sessionId: newSession);
        expect(newPing.statusCode, 200);
      } finally {
        gatedClient.close();
        await gatedServer.stop();
        gatedServices.close();
        activity.dispose();
      }
    });

    test('会话上限淘汰最旧会话时取消在途调用并收尾活动项', () async {
      final inner = GatedSourceHttpClient(<String, Object>{
        mcpTestSearchUrl: '<html></html>',
      });
      final gatedServices = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
        innerHttpClient: inner,
      );
      final activity = McpActivityTracker();
      final gatedServer = McpServer(
        services: gatedServices,
        config: const McpServerConfig(port: 0, token: _testToken),
        activity: activity,
        maxSessions: 2,
      );
      await gatedServer.start();
      final gatedClient = McpTestHttpClient(gatedServer.port);
      try {
        final first = await _initializeSession(gatedClient);
        final second = await _initializeSession(gatedClient);
        await _waitFor(() => activity.value.activeSessions == 2);

        final pending = gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 7,
          'method': 'tools/call',
          'params': <String, dynamic>{
            'name': 'debug_source',
            'arguments': <String, dynamic>{'url': testSourceUrl, 'key': 'abc'},
          },
        }, token: _testToken, sessionId: first);
        await _waitFor(() => inner.requests.isNotEmpty);
        expect(activity.value.debugging, isTrue);
        expect(activity.value.activeCalls, 1);

        final third = await _initializeSession(gatedClient);
        expect(third, isNot(anyOf(first, second)));
        await _waitFor(
          () => activity.value.activeCalls == 0 &&
              activity.value.activeSessions == 2,
        );
        expect(activity.value.debugging, isFalse);

        final pendingResult = await pending;
        expect(pendingResult.statusCode, 202);
        expect(pendingResult.body, isEmpty);

        final firstPing = await gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 9,
          'method': 'ping',
        }, token: _testToken, sessionId: first);
        expect(firstPing.statusCode, 404);

        final secondPing = await gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 10,
          'method': 'ping',
        }, token: _testToken, sessionId: second);
        expect(secondPing.statusCode, 200);
      } finally {
        gatedClient.close();
        await gatedServer.stop();
        gatedServices.close();
        activity.dispose();
      }
    });

    test('DELETE 会话结束在途工具调用与活动项', () async {
      final inner = GatedSourceHttpClient(<String, Object>{
        mcpTestSearchUrl: '<html></html>',
      });
      final gatedServices = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
        innerHttpClient: inner,
      );
      final activity = McpActivityTracker();
      final gatedServer = McpServer(
        services: gatedServices,
        config: const McpServerConfig(port: 0, token: _testToken),
        activity: activity,
      );
      await gatedServer.start();
      final gatedClient = McpTestHttpClient(gatedServer.port);
      try {
        final sessionId = await _initializeSession(gatedClient);
        await _waitFor(() => activity.value.activeSessions == 1);
        final pending = gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 7,
          'method': 'tools/call',
          'params': <String, dynamic>{
            'name': 'debug_source',
            'arguments': <String, dynamic>{'url': testSourceUrl, 'key': 'abc'},
          },
        }, token: _testToken, sessionId: sessionId);
        await _waitFor(() => inner.requests.isNotEmpty);
        expect(activity.value.debugging, isTrue);
        expect(activity.value.activeCalls, 1);

        final deleted = await gatedClient.send(
          'DELETE',
          '/mcp',
          headers: <String, String>{
            'X-Legado-Token': _testToken,
            'Mcp-Session-Id': sessionId,
          },
        );
        expect(deleted.statusCode, 204);
        expect(activity.value.activeCalls, 0);
        expect(activity.value.debugging, isFalse);
        expect(activity.value.activeSessions, 0);

        final pendingResult = await pending;
        expect(pendingResult.statusCode, 202);
        expect(pendingResult.body, isEmpty);
      } finally {
        gatedClient.close();
        await gatedServer.stop();
        gatedServices.close();
        activity.dispose();
      }
    });

    test('stop 取消在途调用并收尾全部活动项', () async {
      final inner = GatedSourceHttpClient(<String, Object>{
        mcpTestSearchUrl: '<html></html>',
      });
      final gatedServices = buildMcpTestServices(
        initialSources: <BookSource>[searchSource()],
        innerHttpClient: inner,
      );
      final activity = McpActivityTracker();
      final gatedServer = McpServer(
        services: gatedServices,
        config: const McpServerConfig(port: 0, token: _testToken),
        activity: activity,
      );
      await gatedServer.start();
      final gatedClient = McpTestHttpClient(gatedServer.port);
      try {
        final sessionId = await _initializeSession(gatedClient);
        await _waitFor(() => activity.value.activeSessions == 1);
        final pending = gatedClient.postRpc(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 7,
          'method': 'tools/call',
          'params': <String, dynamic>{
            'name': 'debug_source',
            'arguments': <String, dynamic>{'url': testSourceUrl, 'key': 'abc'},
          },
        }, token: _testToken, sessionId: sessionId);
        await _waitFor(() => inner.requests.isNotEmpty);
        expect(activity.value.debugging, isTrue);
        expect(activity.value.activeCalls, 1);

        await gatedServer.stop();
        expect(gatedServer.isRunning, isFalse);
        expect(activity.value.activeCalls, 0);
        expect(activity.value.debugging, isFalse);
        expect(activity.value.activeSessions, 0);

        // 强制关闭连接后客户端可能得到异常或空响应，忽略具体结果。
        try {
          await pending.timeout(const Duration(seconds: 5));
        } catch (_) {
          // 预期的连接中断。
        }
        await _waitFor(() => !gatedServices.debugger.isBusy);
      } finally {
        gatedClient.close();
        await gatedServer.stop();
        gatedServices.close();
        activity.dispose();
      }
    });
  });

  group('McpActivityTracker', () {
    test('会话计数与工具调用生命周期', () {
      var now = DateTime(2026, 1, 1, 12);
      final tracker = McpActivityTracker(clock: () => now);
      addTearDown(tracker.dispose);

      expect(tracker.value.activeSessions, 0);
      expect(tracker.value.activeCalls, 0);
      expect(tracker.value.lastToolName, isNull);
      expect(tracker.value.lastActivity, isNull);
      expect(tracker.value.debugging, isFalse);

      tracker.sessionOpened('s1');
      tracker.sessionOpened('s2');
      expect(tracker.value.activeSessions, 2);
      tracker.sessionOpened('s1'); // 重复打开不重复计数
      expect(tracker.value.activeSessions, 2);

      tracker.sessionClosed('s1');
      tracker.sessionClosed('s1'); // 已关闭不重复计数
      expect(tracker.value.activeSessions, 1);
      tracker.sessionClosed('s2');
      expect(tracker.value.activeSessions, 0);

      now = now.add(const Duration(seconds: 1));
      final call = tracker.beginToolCall('list_sources');
      expect(tracker.value.activeCalls, 1);
      expect(tracker.value.lastToolName, 'list_sources');
      expect(tracker.value.lastActivity, now);
      tracker.endToolCall(call);
      expect(tracker.value.activeCalls, 0);
      // 结束后仍保留最近工具名。
      expect(tracker.value.lastToolName, 'list_sources');
    });

    test('debugging 标志跟随 debug 类工具调用', () {
      final tracker = McpActivityTracker();
      addTearDown(tracker.dispose);

      final plain = tracker.beginToolCall('get_source');
      expect(tracker.value.debugging, isFalse);
      final debug = tracker.beginToolCall('debug_source');
      expect(tracker.value.debugging, isTrue);
      expect(tracker.value.activeCalls, 2);

      tracker.endToolCall(debug, success: false);
      expect(tracker.value.debugging, isFalse);
      expect(tracker.value.activeCalls, 1);

      final prefixed = tracker.beginToolCall('debugFanqie');
      expect(tracker.value.debugging, isTrue);
      tracker.endToolCall(prefixed);
      expect(tracker.value.debugging, isFalse);

      tracker.endToolCall(plain);
      expect(tracker.value.activeCalls, 0);
    });

    test('状态未变化时不通知，每次变更通知一次', () {
      final tracker = McpActivityTracker();
      addTearDown(tracker.dispose);
      var notifications = 0;
      McpActivitySnapshot last = tracker.value;
      void listener() {
        notifications++;
        last = tracker.value;
      }

      tracker.snapshot.addListener(listener);
      addTearDown(() => tracker.snapshot.removeListener(listener));

      // 未知会话关闭不产生通知。
      tracker.sessionClosed('missing');
      expect(notifications, 0);

      tracker.sessionOpened('s1');
      expect(notifications, 1);
      expect(last.activeSessions, 1);

      tracker.sessionOpened('s1'); // 无变化
      expect(notifications, 1);

      final call = tracker.beginToolCall('list_sources');
      expect(notifications, 2);
      expect(last.activeCalls, 1);

      tracker.endToolCall(call);
      expect(notifications, 3);

      tracker.endToolCall(call); // 重复结束无变化
      expect(notifications, 3);

      tracker.sessionClosed('s1');
      expect(notifications, 4);
      expect(last.activeSessions, 0);
    });

    test('endToolCall 的成功/失败结果反映到快照', () {
      final tracker = McpActivityTracker();
      addTearDown(tracker.dispose);

      expect(tracker.value.lastToolSucceeded, isNull);
      expect(tracker.value.lastFailedTool, isNull);

      final ok = tracker.beginToolCall('list_sources');
      tracker.endToolCall(ok);
      expect(tracker.value.lastToolSucceeded, isTrue);
      expect(tracker.value.lastFailedTool, isNull);

      final failed = tracker.beginToolCall('debug_source');
      tracker.endToolCall(failed, success: false);
      expect(tracker.value.lastToolSucceeded, isFalse);
      expect(tracker.value.lastFailedTool, 'debug_source');

      final okAgain = tracker.beginToolCall('get_source');
      tracker.endToolCall(okAgain);
      expect(tracker.value.lastToolSucceeded, isTrue);
      expect(tracker.value.lastFailedTool, 'debug_source');
    });
  });
}

/// 可注入 `beginToolCall` 失败的活动跟踪器（验证服务端不残留请求 id）。
class _ThrowingActivityTracker extends McpActivityTracker {
  bool throwOnToolCall = false;

  @override
  ToolActivity beginToolCall(String toolName) {
    if (throwOnToolCall) {
      throw StateError('注入：beginToolCall 失败');
    }
    return super.beginToolCall(toolName);
  }
}

/// 轮询等待条件成立（等待 fake 客户端收到请求，避免固定 sleep）。
Future<void> _waitFor(bool Function() condition) async {
  for (var i = 0; i < 400; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('等待条件超时');
}
