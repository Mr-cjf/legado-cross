/// L1 离线端到端闭环集成测试。
///
/// 装配真实 [AppRuntime]（真实文件存储 / 令牌 / 草案 / HttpClient / 解析器 /
/// 调试器），再叠加真实 [ServiceHost]（MCP + 调试 WebSocket，端口全为 0），
/// 通过真实 HTTP / WebSocket 协议驱动 Agent 侧与 App 侧，源站为本地回环夹具。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/app/service_host.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/persistence/file_book_source_repository.dart';
import 'package:legado_cross/core/services/app_services.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/agent/source_draft_service.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';

import '../fixtures/agent_loopback/loopback_site.dart';
import '../services/mcp/mcp_test_support.dart';

/// 校验关键词与夹具源站搜索词一致，保证 `check_source` 可真实通过。
const AppServicesConfig _l1Config = AppServicesConfig(
  checkerSearchKeyword: '我的',
  checkerPerSourceTimeout: Duration(seconds: 20),
);

const Duration _fastTimeout = Duration(seconds: 30);

/// 集成装配：临时数据目录 + 回环源站 + 真实 runtime + 可重启的 ServiceHost。
class _L1Harness {
  _L1Harness._(this.root, this.site, this.runtime, this.storage);

  final Directory root;
  final LoopbackSite site;
  final ReaderStorage storage;

  AppRuntime runtime;

  ServiceHost? _host;
  McpTestHttpClient? _mcp;
  AgentIntegrationController? _controller;
  int _rpcId = 1;

  static Future<_L1Harness> create() async {
    final root = Directory.systemTemp.createTempSync('legado_l1_');
    final site = await LoopbackSite.start();
    final runtime = await _openRuntime(root);
    return _L1Harness._(root, site, runtime, InMemoryReaderStorage());
  }

  static Future<AppRuntime> _openRuntime(Directory root) =>
      AppRuntime.create(dataDirectory: root.path, config: _l1Config);

  // --- 路径与端口 -----------------------------------------------------------

  String get dataDir => runtime.dataDirectory;

  File get sourcesFile =>
      File('$dataDir${Platform.pathSeparator}sources.v1.json');

  File get sourcesBackupFile => File('${sourcesFile.path}.bak');

  FileBookSourceRepository get repo =>
      runtime.services.repository as FileBookSourceRepository;

  String get mcpToken => runtime.credentials.current.mcpToken;

  String get wsToken => runtime.credentials.current.wsToken;

  ServiceHost get host => _host!;

  AgentIntegrationController get controller => _controller!;

  /// 端口变化（轮换令牌后重启）时自动重建 HTTP 客户端。
  McpTestHttpClient get mcp {
    final current = _mcp;
    final port = host.mcpPort;
    if (port <= 0) {
      throw StateError('MCP 服务未启动');
    }
    if (current != null && current.port == port) return current;
    current?.close();
    final next = McpTestHttpClient(port);
    _mcp = next;
    return next;
  }

  void resetMcpClient() {
    _mcp?.close();
    _mcp = null;
  }

  // --- 生命周期 -------------------------------------------------------------

  ServiceHost _buildHost() => ServiceHost(
    services: runtime.services,
    mcpConfig: McpServerConfig(port: 0, token: mcpToken),
    debugWsConfig: DebugWsConfig(
      port: 0,
      accessToken: wsToken,
      tokenRequired: true,
    ),
  );

  Future<void> startHost() async {
    _host ??= _buildHost();
    await host.start();
  }

  Future<void> attachController({
    Future<void> Function()? onSourcesChanged,
  }) async {
    _host ??= _buildHost();
    if (_controller != null) return;
    _controller = AgentIntegrationController(
      host: ServiceHostAgentHost(host),
      credentials: runtime.credentials,
      draftService: runtime.draftService,
      repository: runtime.services.repository,
      storage: storage,
      onSourcesChanged: onSourcesChanged,
    );
  }

  Future<void> initController() async {
    await controller.init();
  }

  Future<void> closeRuntime() => runtime.close();

  Future<void> reopenRuntime() async {
    runtime = await _openRuntime(root);
  }

  /// 关主机与控制器、关 runtime，然后用同一数据目录重新装配。
  Future<void> restart() async {
    await _stopServices();
    runtime = await _openRuntime(root);
  }

  Future<void> _stopServices() async {
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      controller.dispose();
    }
    final host = _host;
    _host = null;
    if (host != null) {
      await host.close().timeout(_fastTimeout);
    }
    resetMcpClient();
    await runtime.close();
  }

  Future<void> tearDownAll() async {
    try {
      await _stopServices();
    } catch (_) {
      // 清理阶段吞掉错误，避免掩盖真正的失败原因。
    }
    try {
      await site.close().timeout(_fastTimeout);
    } catch (_) {}
    try {
      root.deleteSync(recursive: true);
    } catch (_) {
      // Windows 上偶发句柄未释放，删除失败忽略。
    }
  }

  // --- MCP 协议辅助 ---------------------------------------------------------

  Future<McpTestResponse> rpc(
    Object? message, {
    String? token,
    String? sessionId,
    Map<String, String> extraHeaders = const <String, String>{},
  }) {
    return mcp
        .postRpc(
          message,
          token: token ?? mcpToken,
          sessionId: sessionId,
          extraHeaders: <String, String>{
            'accept': 'application/json, text/event-stream',
            ...extraHeaders,
          },
        )
        .timeout(_fastTimeout);
  }

  Future<String> openSession({
    String? token,
    String protocolVersion = '2025-06-18',
  }) async {
    final initialize = await rpc(<String, Object?>{
      'jsonrpc': '2.0',
      'id': _rpcId++,
      'method': 'initialize',
      'params': <String, Object?>{
        'protocolVersion': protocolVersion,
        'capabilities': <String, Object?>{},
        'clientInfo': <String, Object?>{'name': 'l1-loopback', 'version': '1.0'},
      },
    }, token: token);
    expect(
      initialize.statusCode,
      200,
      reason: 'initialize 失败：${initialize.statusCode} ${initialize.body}',
    );
    final sessionId = initialize.header('mcp-session-id');
    expect(sessionId, isNotNull, reason: 'initialize 未返回 mcp-session-id');
    final notified = await rpc(<String, Object?>{
      'jsonrpc': '2.0',
      'method': 'notifications/initialized',
    }, token: token, sessionId: sessionId);
    expect(
      notified.statusCode,
      202,
      reason: 'notifications/initialized 失败：${notified.statusCode}',
    );
    return sessionId!;
  }

  Future<Map<String, dynamic>> callTool(
    String name, [
    Map<String, Object?> arguments = const <String, Object?>{},
    String? sessionId,
  ]) async {
    final session = sessionId ?? await openSession();
    final response = await rpc(<String, Object?>{
      'jsonrpc': '2.0',
      'id': _rpcId++,
      'method': 'tools/call',
      'params': <String, Object?>{'name': name, 'arguments': arguments},
    }, sessionId: session);
    expect(
      response.statusCode,
      200,
      reason: '$name 调用失败：${response.statusCode} ${response.body}',
    );
    final payload = response.json;
    expect(payload['error'], isNull, reason: '$name 返回错误：${payload['error']}');
    return Map<String, dynamic>.from(payload['result'] as Map);
  }

  static String toolText(Map<String, dynamic> result) {
    final content = (result['content'] as List?) ?? const <Object?>[];
    return content
        .map((item) => (item as Map)['text'] as String? ?? '')
        .join('\n');
  }

  static Map<String, dynamic> toolJson(Map<String, dynamic> result) =>
      Map<String, dynamic>.from(jsonDecode(toolText(result)) as Map);

  /// 读取 `{key,tag}` 调试草案的失败阶段名。
  static List<String> failedStages(Map<String, dynamic> verification) {
    final stages = (verification['stages'] as List?) ?? const <Object?>[];
    return stages
        .cast<Map>()
        .where((stage) => stage['ok'] != true)
        .map((stage) => stage['stage'] as String? ?? '')
        .toList(growable: false);
  }
}

/// 一次性 WS 客户端：收集文本帧并等待服务端关闭帧。
class _WsClient {
  _WsClient._(this.socket);

  final WebSocket socket;
  final List<String> messages = <String>[];
  final Completer<String> _closed = Completer<String>();

  static Future<_WsClient> connect(
    int port, {
    required List<String> protocols,
    String path = WsRoutes.bookSourceDebug,
  }) async {
    final socket = await WebSocket.connect(
      'ws://127.0.0.1:$port$path',
      protocols: protocols,
    ).timeout(const Duration(seconds: 10));
    final client = _WsClient._(socket);
    socket.listen(
      (dynamic data) {
        if (data is String) client.messages.add(data);
      },
      onDone: () {
        if (!client._closed.isCompleted) {
          client._closed.complete(
            '${socket.closeCode} ${socket.closeReason ?? ''}',
          );
        }
      },
      onError: (Object _) {
        if (!client._closed.isCompleted) {
          client._closed.complete(
            '${socket.closeCode} ${socket.closeReason ?? ''}',
          );
        }
      },
    );
    return client;
  }

  Future<String> get closedText =>
      _closed.future.timeout(const Duration(seconds: 30));

  Future<void> send(String text) async {
    socket.add(text);
  }
}

/// 手写 HTTP 请求，仅取回首行（用于 Host 头无法通过 HttpClient 设置等场景）。
Future<String> _rawHttpStatusLine(int port, String request) async {
  final socket = await Socket.connect(
    '127.0.0.1',
    port,
    timeout: const Duration(seconds: 10),
  );
  try {
    socket.write(request);
    await socket.flush();
    final chunk = await socket.first.timeout(const Duration(seconds: 10));
    final text = utf8.decode(chunk, allowMalformed: true);
    return text.split('\r\n').first;
  } finally {
    socket.destroy();
  }
}

String _wsHandshake({
  required int port,
  String host = '127.0.0.1',
  String? origin,
  String path = '/bookSourceDebug',
  List<String> protocols = const <String>[],
}) {
  final buffer = StringBuffer()
    ..write('GET $path HTTP/1.1\r\n')
    ..write('Host: $host:$port\r\n')
    ..write('Upgrade: websocket\r\n')
    ..write('Connection: Upgrade\r\n')
    ..write('Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n')
    ..write('Sec-WebSocket-Version: 13\r\n');
  if (origin != null) buffer.write('Origin: $origin\r\n');
  if (protocols.isNotEmpty) {
    buffer.write('Sec-WebSocket-Protocol: ${protocols.join(', ')}\r\n');
  }
  buffer.write('\r\n');
  return buffer.toString();
}

List<String> _wsProtocols(String token) => <String>[
  wsLegadoProtocol,
  buildWsTokenProtocol(token)!,
];

void main() {
  group('L1 离线闭环', () {
    test('L1-01 草案确认后跨进程重启持久化（含 upsert 与 delete）', () async {
      final t = await _L1Harness.create();
      addTearDown(t.tearDownAll);
      await t.startHost();
      final session = await t.openSession();
      await t.attachController();
      await t.initController();

      // 草案 → 调试 → App 确认
      final saved = await t.callTool(
        'save_source',
        <String, Object?>{'source': jsonEncode(t.site.sourceJson())},
        session,
      );
      final draftId = _L1Harness.toolJson(saved)['draftId'] as String;
      final verified = await t.callTool('debug_source', <String, Object?>{
        'draftId': draftId,
        'timeoutSec': 20,
      }, session);
      expect(verified['isError'] ?? false, isFalse, reason: _L1Harness.toolText(verified));
      expect(_L1Harness.toolJson(verified)['verified'], isTrue);

      await t.controller.refreshDrafts();
      final draft = t.controller.drafts.firstWhere((d) => d.id == draftId);
      expect(
        t.controller.isConfirmEnabled(draft),
        isTrue,
        reason: t.controller.confirmDisabledReason(draft),
      );
      await t.controller.confirmDraft(draft);
      expect(t.controller.actionError, isNull);
      expect(t.controller.lastSuccessMessage, contains('已保存书源'));

      final savedName = (await t.repo.getByUrl(t.site.sourceUrl))!.bookSourceName;
      expect(savedName, contains('修复'));
      final revisionAfterSave = t.repo.revision;

      // 重启：同一目录重新打开，书源与 revision 一致
      await t.restart();
      expect((await t.repo.getByUrl(t.site.sourceUrl))?.bookSourceName, savedName);
      expect(t.repo.revision, revisionAfterSave);

      // upsert 修订：重启后仍生效
      await t.attachController();
      await t.initController();
      final modified = t.site.sourceJson()..['bookSourceName'] = '回环夹具源（修订版）';
      final upsertDraft = await t.runtime.draftService.createDraft(
        BookSource.fromJson(modified),
      );
      final upsertVerified = await t.runtime.draftService.verifyDraft(
        upsertDraft.id,
        timeout: const Duration(seconds: 20),
      );
      expect(upsertVerified.status, DraftStatus.verified);
      await t.controller.refreshDrafts();
      await t.controller.confirmDraft(
        t.controller.drafts.firstWhere((d) => d.id == upsertDraft.id),
      );
      expect(t.controller.actionError, isNull);
      final revisionAfterUpsert = t.repo.revision;
      expect(
        (await t.repo.getByUrl(t.site.sourceUrl))!.bookSourceName,
        '回环夹具源（修订版）',
      );

      await t.restart();
      expect((await t.repo.getByUrl(t.site.sourceUrl))!.bookSourceName, '回环夹具源（修订版）');
      expect(t.repo.revision, revisionAfterUpsert);

      // delete 草案确认后重启：书源彻底移除
      await t.attachController();
      await t.initController();
      final deleteDraft = await t.runtime.draftService.createDeleteDraft(
        t.site.sourceUrl,
      );
      await t.runtime.draftService.verifyDraft(deleteDraft.id);
      await t.controller.refreshDrafts();
      final pendingDelete = t.controller.drafts.firstWhere(
        (d) => d.id == deleteDraft.id,
      );
      expect(
        t.controller.isConfirmEnabled(pendingDelete),
        isTrue,
        reason: t.controller.confirmDisabledReason(pendingDelete),
      );
      await t.controller.confirmDraft(pendingDelete);
      expect(t.controller.actionError, isNull);
      expect(await t.repo.getByUrl(t.site.sourceUrl), isNull);

      await t.restart();
      expect(await t.repo.getAll(), isEmpty);
      final envelope = jsonDecode(await t.sourcesFile.readAsString()) as Map;
      expect(envelope['sources'] as List, isEmpty);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('L1-02 主文件损坏且有有效备份时恢复并继续写入', () async {
      final t = await _L1Harness.create();
      addTearDown(t.tearDownAll);

      // 两次写入后 .bak 保存的是第一次写入的版本
      await t.repo.save(
        BookSource.fromJson(t.site.sourceJson()..['bookSourceName'] = '版本一'),
      );
      await t.repo.save(
        BookSource.fromJson(t.site.sourceJson()..['bookSourceName'] = '版本二'),
      );
      expect(await t.sourcesFile.exists(), isTrue);
      expect(await t.sourcesBackupFile.exists(), isTrue);

      await t.closeRuntime();
      await t.sourcesFile.writeAsString('{ 这不是合法 JSON', flush: true);
      await t.reopenRuntime();

      final recovered = await t.repo.getAll();
      expect(recovered, hasLength(1));
      expect(recovered.single.bookSourceName, '版本一');

      // 恢复后仓库可继续写入
      await t.repo.save(
        BookSource.fromJson(t.site.sourceJson()..['bookSourceName'] = '版本三'),
      );
      await t.closeRuntime();
      await t.reopenRuntime();
      expect(
        (await t.repo.getByUrl(t.site.sourceUrl))!.bookSourceName,
        '版本三',
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('L1-03 Cookie 经 MCP 写入后重启保留，clear 后清空', () async {
      final t = await _L1Harness.create();
      addTearDown(t.tearDownAll);
      await t.startHost();
      var session = await t.openSession();

      final cookieUrl = t.site.sourceUrl;
      final setResult = await t.callTool('set_cookie', <String, Object?>{
        'url': cookieUrl,
        'cookie': 'l1_token=abc123; l1_flag=1',
      }, session);
      expect(setResult['isError'] ?? false, isFalse);
      final before = _L1Harness.toolText(
        await t.callTool('get_cookies', <String, Object?>{'url': cookieUrl}, session),
      );
      expect(before, contains('l1_token=abc123'));

      // 不手动 flush：靠 close/flush 落盘
      await t.restart();
      await t.startHost();
      session = await t.openSession();
      final afterRestart = _L1Harness.toolText(
        await t.callTool('get_cookies', <String, Object?>{'url': cookieUrl}, session),
      );
      expect(afterRestart, contains('l1_token=abc123'));

      final cleared = await t.callTool('clear_cookies', <String, Object?>{
        'url': cookieUrl,
      }, session);
      expect(cleared['isError'] ?? false, isFalse);

      await t.restart();
      await t.startHost();
      session = await t.openSession();
      final afterClear = _L1Harness.toolText(
        await t.callTool('get_cookies', <String, Object?>{'url': cookieUrl}, session),
      );
      expect(afterClear, isNot(contains('l1_token')));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('L1-04 默认不监听；启用后 token/Host/Origin 门禁与 MCP token 轮换', () async {
      final t = await _L1Harness.create();
      addTearDown(t.tearDownAll);

      // 默认 runtime 只构造主机不启动
      expect(t.runtime.host.mcpRunning, isFalse);
      expect(t.runtime.host.debugWsRunning, isFalse);
      expect(t.runtime.host.isRunning, isFalse);
      expect(t.runtime.host.debugWsPort, isNull);

      // 经 App 面板路径启用（与真实 UI 同一命令）
      await t.attachController();
      await t.initController();
      expect(t.controller.enabled, isFalse);
      await t.controller.setEnabled(true);
      expect(t.controller.mcpRunning, isTrue, reason: t.controller.mcpError);
      expect(
        t.controller.debugWsRunning,
        isTrue,
        reason: t.controller.debugWsError,
      );
      final mcpPort = t.host.mcpPort;
      final wsPort = t.host.debugWsPort!;
      expect(t.controller.mcpEndpoint, contains(':$mcpPort'));
      expect(t.controller.debugWsEndpoint, contains(':$wsPort'));

      // MCP 错误 token → 401
      final badToken = await t.rpc(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 900,
        'method': 'initialize',
        'params': <String, Object?>{'protocolVersion': '2025-06-18'},
      }, token: 'not-the-token');
      expect(badToken.statusCode, 401);

      // MCP 非法 Origin → 403
      expect(
        await _rawHttpStatusLine(
          mcpPort,
          'POST /mcp HTTP/1.1\r\n'
              'Host: 127.0.0.1:$mcpPort\r\n'
              'Origin: http://evil.example\r\n'
              'X-Legado-Token: ${t.mcpToken}\r\n'
              'Content-Type: application/json\r\n'
              'Content-Length: 2\r\n\r\n{}',
        ),
        contains(' 403 '),
      );
      // MCP 非法 Host → 403
      expect(
        await _rawHttpStatusLine(
          mcpPort,
          'POST /mcp HTTP/1.1\r\n'
              'Host: evil.example\r\n'
              'X-Legado-Token: ${t.mcpToken}\r\n'
              'Content-Type: application/json\r\n'
              'Content-Length: 2\r\n\r\n{}',
        ),
        contains(' 403 '),
      );

      // WS：缺 token 子协议 → 403
      expect(
        await _rawHttpStatusLine(
          wsPort,
          _wsHandshake(port: wsPort, protocols: <String>[wsLegadoProtocol]),
        ),
        contains(' 403 '),
      );
      // WS：错误 token 子协议 → 403
      expect(
        await _rawHttpStatusLine(
          wsPort,
          _wsHandshake(port: wsPort, protocols: _wsProtocols('bad-token')),
        ),
        contains(' 403 '),
      );
      // WS：非法 Origin → 403
      expect(
        await _rawHttpStatusLine(
          wsPort,
          _wsHandshake(
            port: wsPort,
            origin: 'http://evil.example',
            protocols: _wsProtocols(t.wsToken),
          ),
        ),
        contains(' 403 '),
      );
      // WS：合法子协议可升级
      expect(
        await _rawHttpStatusLine(
          wsPort,
          _wsHandshake(port: wsPort, protocols: _wsProtocols(t.wsToken)),
        ),
        contains(' 101 '),
      );

      // 轮换 MCP token：旧 token 401、新 token 200、wsToken 不变
      final oldMcpToken = t.mcpToken;
      final wsTokenBefore = t.wsToken;
      await t.controller.rotateMcpToken();
      t.resetMcpClient();
      expect(t.mcpToken, isNot(oldMcpToken));
      expect(t.wsToken, wsTokenBefore);
      final rotatedPort = t.host.mcpPort;

      final staleToken = await t.rpc(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 901,
        'method': 'initialize',
        'params': <String, Object?>{'protocolVersion': '2025-06-18'},
      }, token: oldMcpToken);
      expect(staleToken.statusCode, 401);
      await t.openSession();
      expect(
        await _rawHttpStatusLine(
          t.host.debugWsPort!,
          _wsHandshake(
            port: t.host.debugWsPort!,
            protocols: _wsProtocols(wsTokenBefore),
          ),
        ),
        contains(' 101 '),
        reason: '轮换 MCP token 后 wsToken 应继续可用（mcpPort=$rotatedPort）',
      );
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('L1-05 MCP 协议兼容（版本回落 / 工具清单 / 方法语义）', () async {
      final t = await _L1Harness.create();
      addTearDown(t.tearDownAll);
      await t.startHost();

      // initialize 用未来版本，服务端回落 2025-06-18 并下发会话 id
      final initialize = await t.rpc(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': <String, Object?>{
          'protocolVersion': '2026-07-28',
          'capabilities': <String, Object?>{},
          'clientInfo': <String, Object?>{'name': 'l1', 'version': '1.0'},
        },
      });
      expect(initialize.statusCode, 200, reason: initialize.body);
      final sessionId = initialize.header('mcp-session-id');
      expect(sessionId, isNotNull);
      expect(initialize.json['result']['protocolVersion'], '2025-06-18');

      // notifications/initialized → 202 空体
      final notified = await t.rpc(<String, Object?>{
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      }, sessionId: sessionId);
      expect(notified.statusCode, 202);
      expect(notified.body, isEmpty);

      // tools/list：24 个工具，含草案工具、页面取证工具与使用期诊断工具，不含 confirm/cancel
      final tools = await t.rpc(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/list',
        'params': <String, Object?>{},
      }, sessionId: sessionId);
      expect(tools.statusCode, 200);
      final toolNames = ((tools.json['result']['tools'] as List))
          .cast<Map>()
          .map((tool) => tool['name'] as String)
          .toList(growable: false);
      expect(toolNames, hasLength(24));
      expect(toolNames, containsAll(<String>['list_drafts', 'get_draft']));
      expect(
        toolNames,
        containsAll(<String>[
          'get_source_diagnostics',
          'get_source_failure',
        ]),
      );
      expect(
        toolNames,
        containsAll(<String>[
          'fetch_page',
          'analyze_html',
          'browser_open',
          'browser_snapshot',
          'browser_eval_js',
          'list_pending_browser_requests',
          'claim_browser_request',
        ]),
      );
      expect(toolNames, isNot(contains('confirm')));
      expect(toolNames, isNot(contains('cancel')));

      // server/discover → -32601，且不返回会话头
      final discover = await t.rpc(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'server/discover',
        'params': <String, Object?>{},
      });
      expect(discover.statusCode, 200);
      expect(discover.json['error']['code'], -32601);
      expect(discover.header('mcp-session-id'), isNull);

      // GET → 405 + Allow
      final getResult = await t.mcp.send('GET', '/mcp', headers: <String, String>{
        'X-Legado-Token': t.mcpToken,
      });
      expect(getResult.statusCode, 405);
      expect(getResult.header('allow'), contains('POST'));
      expect(getResult.header('allow'), contains('DELETE'));

      // 未知工具 → -32602
      final unknown = await t.rpc(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 4,
        'method': 'tools/call',
        'params': <String, Object?>{'name': 'confirm', 'arguments': <String, Object?>{}},
      }, sessionId: sessionId);
      expect(unknown.statusCode, 200);
      expect(unknown.json['error']['code'], -32602);

      // DELETE 会话 → 204
      final deleted = await t.mcp.send('DELETE', '/mcp', headers: <String, String>{
        'X-Legado-Token': t.mcpToken,
        'Mcp-Session-Id': sessionId!,
      });
      expect(deleted.statusCode, 204);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('L1-06 草案隔离、验证门禁、过期与 applied 语义', () async {
      final t = await _L1Harness.create();
      addTearDown(t.tearDownAll);
      await t.startHost();
      final session = await t.openSession();
      await t.repo.save(
        BookSource.fromJson(
          t.site.sourceJson()..['bookSourceName'] = '旧版书源',
        ),
      );
      final diskBefore = await t.sourcesFile.readAsString();
      final revisionBefore = t.repo.revision;

      // 1) 创建失败草案：仓库与磁盘不变
      final brokenSaved = await t.callTool(
        'save_source',
        <String, Object?>{'source': jsonEncode(t.site.sourceJson(fixed: false))},
        session,
      );
      final brokenId = _L1Harness.toolJson(brokenSaved)['draftId'] as String;
      final brokenDebug = await t.callTool('debug_source', <String, Object?>{
        'draftId': brokenId,
        'timeoutSec': 20,
      }, session);
      expect(brokenDebug['isError'], isTrue);
      expect(_L1Harness.toolText(brokenDebug), contains('候选验证未通过'));
      expect(t.repo.revision, revisionBefore);
      expect(await t.sourcesFile.readAsString(), diskBefore);

      final brokenDraft = await t.runtime.draftService.get(brokenId);
      expect(brokenDraft!.status, DraftStatus.failed);
      expect(brokenDraft.lastError, isNotNull);
      await expectLater(
        t.runtime.draftService.confirm(brokenId, expectedRevision: brokenDraft.revision),
        throwsA(isA<DraftNotVerifiedException>()),
      );
      await t.attachController();
      await t.initController();
      await t.controller.refreshDrafts();
      final gateDraft = t.controller.drafts.firstWhere((d) => d.id == brokenId);
      expect(t.controller.isConfirmEnabled(gateDraft), isFalse);
      expect(t.controller.confirmDisabledReason(gateDraft), isNotNull);

      // 2) 修订为修复版：同 URL 复用草案、revision 递增、验证通过
      final fixedId = _L1Harness.toolJson(
        await t.callTool(
          'save_source',
          <String, Object?>{'source': jsonEncode(t.site.sourceJson())},
          session,
        ),
      )['draftId'] as String;
      expect(fixedId, brokenId);
      final fixedDebug = await t.callTool('debug_source', <String, Object?>{
        'draftId': fixedId,
        'timeoutSec': 20,
      }, session);
      expect(fixedDebug['isError'] ?? false, isFalse, reason: _L1Harness.toolText(fixedDebug));
      final fixedPayload = _L1Harness.toolJson(fixedDebug);
      expect(fixedPayload['verified'], isTrue);
      expect(fixedPayload['revision'] as int, greaterThan(brokenDraft.revision));

      // 3) 仓库被外部改动 → verified 快照过期
      final otherUrl = '${t.site.baseUrl}/other-source';
      await t.repo.save(
        BookSource.fromJson(
          t.site.sourceJson()
            ..['bookSourceUrl'] = otherUrl
            ..['bookSourceName'] = '旁路源',
        ),
      );
      final verifiedDraft = (await t.runtime.draftService.get(fixedId))!;
      await expectLater(
        t.runtime.draftService.confirm(
          fixedId,
          expectedRevision: verifiedDraft.revision,
        ),
        throwsA(isA<DraftStaleException>()),
      );
      await t.controller.refreshDrafts();
      final staleDraft = t.controller.drafts.firstWhere((d) => d.id == fixedId);
      expect(staleDraft.status, DraftStatus.stale);
      expect(t.controller.isConfirmEnabled(staleDraft), isFalse);
      await t.controller.confirmDraft(staleDraft);
      expect(t.controller.actionError, isNotNull);
      t.controller.clearActionError();

      // 4) delete 草案未确认前正式库仍有该书源
      final deleteSaved = await t.callTool('delete_sources', <String, Object?>{
        'urls': <String>[otherUrl],
      }, session);
      final deleteDraftId =
          (_L1Harness.toolJson(deleteSaved)['drafts'] as List).first['draftId']
              as String;
      expect(await t.repo.getByUrl(otherUrl), isNotNull);
      final deleteVerified = await t.runtime.draftService.verifyDraft(deleteDraftId);
      expect(deleteVerified.status, DraftStatus.verified);
      await t.controller.refreshDrafts();
      await t.controller.confirmDraft(
        t.controller.drafts.firstWhere((d) => d.id == deleteDraftId),
      );
      expect(await t.repo.getByUrl(otherUrl), isNull);

      // 5) applied 草案：confirm 幂等、不可验证、不可取消
      final reverified = await t.callTool('debug_source', <String, Object?>{
        'draftId': fixedId,
        'timeoutSec': 20,
      }, session);
      expect(reverified['isError'] ?? false, isFalse, reason: _L1Harness.toolText(reverified));
      await t.controller.refreshDrafts();
      final readyDraft = t.controller.drafts.firstWhere((d) => d.id == fixedId);
      expect(
        t.controller.isConfirmEnabled(readyDraft),
        isTrue,
        reason: t.controller.confirmDisabledReason(readyDraft),
      );
      await t.controller.confirmDraft(readyDraft);
      expect(t.controller.actionError, isNull);
      final appliedDraft = (await t.runtime.draftService.get(fixedId))!;
      expect(appliedDraft.applied, isTrue);
      expect(appliedDraft.status, DraftStatus.applied);

      final repeat = await t.runtime.draftService.confirm(
        fixedId,
        expectedRevision: appliedDraft.revision,
      );
      expect(repeat.alreadyApplied, isTrue);

      final redebug = await t.callTool('debug_source', <String, Object?>{
        'draftId': fixedId,
      }, session);
      expect(redebug['isError'], isTrue);

      await expectLater(
        t.runtime.draftService.cancel(fixedId),
        throwsA(isA<StateError>()),
      );
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('L1-07 完整修复闭环（错误源 → 修订 → 确认 → 解析 → 重启）', () async {
      final t = await _L1Harness.create();
      addTearDown(t.tearDownAll);
      var reloads = 0;
      await t.startHost();
      await t.attachController(
        onSourcesChanged: () async {
          reloads += 1;
        },
      );
      await t.initController();
      final session = await t.openSession();

      // Agent 侧：初始错误书源调试失败
      final saved = await t.callTool(
        'save_source',
        <String, Object?>{'source': jsonEncode(t.site.sourceJson(fixed: false))},
        session,
      );
      final draftId = _L1Harness.toolJson(saved)['draftId'] as String;
      final failed = await t.callTool('debug_source', <String, Object?>{
        'draftId': draftId,
        'timeoutSec': 20,
      }, session);
      expect(failed['isError'], isTrue);
      final draftAfterFail = _L1Harness.toolJson(
        await t.callTool('get_draft', <String, Object?>{'id': draftId}, session),
      );
      expect(draftAfterFail['status'], 'failed');
      final failedStages = _L1Harness.failedStages(
        Map<String, dynamic>.from(draftAfterFail['verification'] as Map),
      );
      expect(failedStages, isNotEmpty);

      // Agent 修订为修复版：同 URL 复用草案、revision 递增、验证全通过
      final revised = await t.callTool(
        'save_source',
        <String, Object?>{'source': jsonEncode(t.site.sourceJson())},
        session,
      );
      expect(_L1Harness.toolJson(revised)['draftId'], draftId);
      final verified = await t.callTool('debug_source', <String, Object?>{
        'draftId': draftId,
        'timeoutSec': 20,
      }, session);
      expect(verified['isError'] ?? false, isFalse, reason: _L1Harness.toolText(verified));
      final verifiedPayload = _L1Harness.toolJson(verified);
      expect(verifiedPayload['verified'], isTrue);
      final stages = (verifiedPayload['stages'] as List).cast<Map>();
      expect(stages, hasLength(4));
      expect(stages.every((stage) => stage['ok'] == true), isTrue);

      // MCP 可见草案
      final listed = _L1Harness.toolJson(
        await t.callTool('list_drafts', const <String, Object?>{}, session),
      );
      final listedDrafts = (listed['drafts'] as List?) ?? (listed['items'] as List?) ?? const <Object?>[];
      expect(
        listedDrafts.cast<Map>().any((d) => d['id'] == draftId),
        isTrue,
        reason: 'list_drafts 输出：$listed',
      );
      final fetched = _L1Harness.toolJson(
        await t.callTool('get_draft', <String, Object?>{'id': draftId}, session),
      );
      expect(fetched['status'], 'verified');

      // App 侧确认 → 正式库写入 + 书源重载
      await t.controller.refreshDrafts();
      final draft = t.controller.drafts.firstWhere((d) => d.id == draftId);
      expect(draft.status, DraftStatus.verified);
      await t.controller.confirmDraft(draft);
      expect(t.controller.actionError, isNull);
      expect(reloads, greaterThanOrEqualTo(1));
      expect((await t.repo.getByUrl(t.site.sourceUrl))!.bookSourceName, contains('修复'));

      // MCP 读取与校验通过
      final got = _L1Harness.toolText(
        await t.callTool('get_source', <String, Object?>{
          'url': t.site.sourceUrl,
        }, session),
      );
      expect(got, contains('回环夹具源'));
      final checked = await t.callTool('check_source', <String, Object?>{
        'urls': <String>[t.site.sourceUrl],
      }, session);
      expect(checked['isError'] ?? false, isFalse, reason: _L1Harness.toolText(checked));
      expect(_L1Harness.toolText(checked), contains('通过'));

      // 真实解析器全链路
      final parser = t.runtime.services.parser;
      final source = t.site.source();
      final results = await parser.search(source, '我的');
      expect(results, isNotEmpty);
      final first = results.first;
      expect(first.origin, t.site.sourceUrl);
      expect(first.originName, contains('修复'));
      final info = await parser.bookInfo(source, first.bookUrl);
      expect(info.name, isNotEmpty);
      expect(info.tocUrl, isNotEmpty);
      final toc = await parser.toc(source, info.tocUrl);
      expect(toc.chapters, isNotEmpty);
      final content = await parser.content(source, toc.chapters.first.url);
      expect(content.content.trim(), isNotEmpty);
      expect(content.content.length, greaterThan(120));

      // 书架（真实 ReaderController + 内存存储）重载后可见该书
      final reader = ReaderController(storage: t.storage, services: t.runtime.services);
      await reader.load();
      await reader.addBook(
        BookshelfBook(
          id: BookshelfBook.networkId(t.site.sourceUrl, first.bookUrl),
          title: first.name,
          author: first.author,
          origin: BookOrigin.network,
          sourceUrl: t.site.sourceUrl,
          bookUrl: first.bookUrl,
        ),
      );
      final reloadedReader = ReaderController(
        storage: t.storage,
        services: t.runtime.services,
      );
      await reloadedReader.load();
      expect(
        reloadedReader.books.map((book) => book.title),
        contains(first.name),
      );

      // 进程重启：书源仍在，重新搜索与正文仍通过
      await t.restart();
      expect((await t.repo.getByUrl(t.site.sourceUrl))?.bookSourceName, contains('修复'));
      final restartedParser = t.runtime.services.parser;
      final restartedResults = await restartedParser.search(t.site.source(), '我的');
      expect(restartedResults, isNotEmpty);
      final restartedInfo = await restartedParser.bookInfo(
        t.site.source(),
        restartedResults.first.bookUrl,
      );
      final restartedToc = await restartedParser.toc(
        t.site.source(),
        restartedInfo.tocUrl,
      );
      final restartedContent = await restartedParser.content(
        t.site.source(),
        restartedToc.chapters.first.url,
      );
      expect(restartedContent.content.length, greaterThan(120));
    }, timeout: const Timeout(Duration(minutes: 4)));

    test('L1-08 调试 WebSocket 兼容（鉴权 / bookSourceDebug / searchBook）', () async {
      final t = await _L1Harness.create();
      addTearDown(t.tearDownAll);
      await t.startHost();
      await t.repo.save(t.site.source());
      final wsPort = t.host.debugWsPort!;

      // 非法 Host / Origin → 403
      expect(
        await _rawHttpStatusLine(
          wsPort,
          _wsHandshake(
            port: wsPort,
            host: 'evil.example',
            protocols: _wsProtocols(t.wsToken),
          ),
        ),
        contains(' 403 '),
      );
      expect(
        await _rawHttpStatusLine(
          wsPort,
          _wsHandshake(
            port: wsPort,
            origin: 'http://evil.example',
            protocols: _wsProtocols(t.wsToken),
          ),
        ),
        contains(' 403 '),
      );

      // 子协议鉴权握手 + 源书调试：收到日志帧后服务端 1000 关闭
      final debugClient = await _WsClient.connect(
        wsPort,
        protocols: _wsProtocols(t.wsToken),
      );
      await debugClient.send(
        jsonEncode(<String, String>{'tag': t.site.sourceUrl, 'key': '我的'}),
      );
      final debugClosed = await debugClient.closedText;
      expect(debugClient.messages, isNotEmpty, reason: '未收到调试日志帧');
      expect(debugClosed, startsWith('1000'));
      expect(debugClosed, contains('调试结束'));

      // /searchBook：返回含 origin/originName 的结果集
      final searchClient = await _WsClient.connect(
        wsPort,
        protocols: _wsProtocols(t.wsToken),
        path: WsRoutes.searchBook,
      );
      await searchClient.send(jsonEncode(<String, String>{'key': '我的'}));
      final searchClosed = await searchClient.closedText;
      expect(searchClosed, startsWith('1000'));
      final payload = jsonDecode(searchClient.messages.single) as List;
      expect(payload, isNotEmpty);
      final book = Map<String, dynamic>.from(payload.first as Map);
      expect(book['origin'], t.site.sourceUrl);
      expect(book['originName'], contains('修复'));
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
