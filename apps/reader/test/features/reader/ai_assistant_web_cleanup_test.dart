/// 退出前 Web 宿主清理的回归测试：等待清理完成、重复调用幂等、停机后拒绝注册，
/// 以及注销所有者后不再阻塞退出。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';

import '../../services/mcp/mcp_test_support.dart';

/// 不监听端口的 fake 本地服务宿主。
class _FakeHost implements AgentHostControl {
  @override
  McpServerConfig mcpConfig = const McpServerConfig(token: 'mcp-token-test');

  @override
  DebugWsConfig debugWsConfig = const DebugWsConfig(
    accessToken: 'ws-token-test',
    tokenRequired: true,
  );

  @override
  bool mcpRunning = false;

  @override
  bool debugWsRunning = false;

  @override
  Object? mcpError;

  @override
  Object? debugWsError;

  @override
  String get mcpEndpoint =>
      'http://${mcpConfig.host}:${mcpConfig.port}${mcpConfig.path}';

  @override
  int get mcpPort => mcpConfig.port;

  @override
  String get debugWsEndpoint =>
      'ws://${debugWsConfig.host}:${debugWsConfig.port}';

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  void updateConfigs({
    McpServerConfig? mcpConfig,
    DebugWsConfig? debugWsConfig,
  }) {}
}

Future<AgentIntegrationController> _createController() async {
  final drafts = await buildMcpDraftTestServices(
    routes: mcpVerifyRoutes(),
    rules: mcpVerifyRules(),
  );
  final credentials = await AgentCredentialsStore.open(
    AtomicJsonStore(
      '${drafts.directory.path}${Platform.pathSeparator}tokens.v1.json',
    ),
  );
  final controller = AgentIntegrationController(
    host: _FakeHost(),
    credentials: credentials,
    draftService: drafts.draftService,
    repository: drafts.repository,
    storage: InMemoryReaderStorage(),
  );
  addTearDown(() async {
    controller.dispose();
    await credentials.close();
    await drafts.dispose();
  });
  return controller;
}

void main() {
  test('closeWebHosts 等待已注册清理完成且重复调用幂等', () async {
    final controller = await _createController();
    final release = Completer<void>();
    var cleanups = 0;
    final owner = Object();
    expect(
      controller.registerWebCleanup(owner, () async {
        cleanups += 1;
        await release.future;
      }),
      isTrue,
    );

    final first = controller.closeWebHosts();
    expect(controller.webShutdownRequested, isTrue);
    // 停机开始后拒绝新的所有者注册，避免退出过程中再启动宿主。
    expect(controller.registerWebCleanup(Object(), () async {}), isFalse);

    var firstCompleted = false;
    unawaited(first.then((_) => firstCompleted = true));
    await Future<void>.delayed(Duration.zero);
    expect(firstCompleted, isFalse, reason: '清理完成前退出必须等待');
    expect(cleanups, 1);

    final second = controller.closeWebHosts();
    expect(identical(first, second), isTrue, reason: '重复关闭复用同一等待过程');

    release.complete();
    await first;
    expect(firstCompleted, isTrue);

    await controller.closeWebHosts();
    expect(cleanups, 1, reason: '重复关闭不得再次执行清理钩子');
  });

  test('未注册或已注销所有者的钩子不阻塞关闭', () async {
    final controller = await _createController();
    final release = Completer<void>();
    var cleanups = 0;
    final owner = Object();
    expect(
      controller.registerWebCleanup(owner, () async {
        cleanups += 1;
        await release.future;
      }),
      isTrue,
    );
    controller.unregisterWebCleanup(owner);

    await controller.closeWebHosts();
    expect(release.isCompleted, isFalse);
    expect(cleanups, 0);
  });
}
