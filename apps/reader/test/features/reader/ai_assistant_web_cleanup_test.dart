/// 正式退出路径的回归测试：等待关停、拒绝续启、所有权与重复退出保护。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/app/embedded_agent_host.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/main.dart' show ReaderRuntimeShutdown;
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';

import '../../services/mcp/mcp_test_support.dart';

/// 不监听端口；可模拟关窗时仍未返回的本地服务启动。
class _FakeHost implements AgentHostControl {
  final started = Completer<void>();
  Completer<void>? startGate;
  int starts = 0;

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
  Future<void> start() async {
    starts += 1;
    if (!started.isCompleted) started.complete();
    await startGate?.future;
    mcpRunning = true;
    debugWsRunning = true;
  }

  @override
  Future<void> stop() async {
    mcpRunning = false;
    debugWsRunning = false;
  }

  @override
  void updateConfigs({
    McpServerConfig? mcpConfig,
    DebugWsConfig? debugWsConfig,
  }) {}
}

class _RecordingEmbeddedHost extends EmbeddedAgentHost {
  Completer<void>? closeGate;
  Completer<void>? stopGate;
  int closes = 0;
  int stops = 0;
  int starts = 0;

  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) {
    starts += 1;
    throw StateError('退出后不得启动宿主');
  }

  @override
  Future<void> stop() async {
    stops += 1;
    await stopGate?.future;
    await super.stop();
  }

  @override
  Future<void> close() async {
    closes += 1;
    await closeGate?.future;
    await super.close();
  }
}

/// 模式写入期间退出，写入完成后也不得启动本地服务。
class _GatedStorage extends InMemoryReaderStorage {
  final writing = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> writeString(String key, String value) async {
    if (key == AgentIntegrationController.storageKey) {
      if (!writing.isCompleted) writing.complete();
      await release.future;
    }
    await super.writeString(key, value);
  }
}

Future<AgentIntegrationController> _createController({
  EmbeddedAgentHost? embeddedHost,
  _FakeHost? host,
  ReaderStorage? storage,
}) async {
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
    host: host ?? _FakeHost(),
    credentials: credentials,
    draftService: drafts.draftService,
    repository: drafts.repository,
    storage: storage ?? InMemoryReaderStorage(),
    embeddedAgentHost: embeddedHost,
  );
  addTearDown(() async {
    controller.dispose();
    if (embeddedHost != null) await embeddedHost.close();
    await credentials.close();
    await drafts.dispose();
  });
  return controller;
}

void main() {
  test('正式退出等待唯一宿主关闭；重复退出与 dispose 不重复 stop/close', () async {
    final embedded = _RecordingEmbeddedHost()..closeGate = Completer<void>();
    final controller = await _createController(embeddedHost: embedded);
    var runtimeCloses = 0;
    final shutdown = ReaderRuntimeShutdown(
      agentController: controller,
      closeRuntime: () async {
        expect(controller.webShutdownRequested, isTrue);
        runtimeCloses += 1;
        await embedded.close();
      },
    );

    final first = shutdown.close();
    expect(controller.webShutdownRequested, isTrue, reason: '首个 await 前封锁启动');
    var completed = false;
    unawaited(first.then((_) => completed = true));
    await Future<void>.delayed(Duration.zero);
    expect(completed, isFalse, reason: '统一宿主关闭完成前不得允许退出');
    expect(embedded.closes, 1);
    expect(embedded.stops, 0, reason: '所有者 close 前不额外 stop');

    controller.dispose();
    expect(identical(first, shutdown.close()), isTrue);
    expect(embedded.closes, 1, reason: 'dispose 不得关闭注入宿主');
    embedded.closeGate!.complete();
    await first;
    await shutdown.close();
    expect(completed, isTrue);
    expect(runtimeCloses, 1);
    expect(embedded.closes, 1);
    expect(embedded.state, AgentHostState.closed);
  });

  test('正式 AppRuntime 退出后即便控制器尚未 dispose 也拒绝所有重新启动', () async {
    final directory = await Directory.systemTemp.createTemp('reader_exit_');
    final runtime = await AppRuntime.create(dataDirectory: directory.path);
    addTearDown(() async {
      await runtime.close();
      await directory.delete(recursive: true);
    });
    final host = _FakeHost();
    final controller = await _createController(
      embeddedHost: runtime.embeddedAgentHost,
      host: host,
    );
    final shutdown = ReaderRuntimeShutdown(
      agentController: controller,
      closeRuntime: runtime.close,
    );
    await shutdown.close();
    expect(runtime.embeddedAgentHost.state, AgentHostState.closed);
    await controller.setMode(AgentMode.embedded);
    await controller.setMode(AgentMode.external);
    await controller.retry();
    await controller.retryEmbedded();
    await controller.rotateMcpToken();
    await controller.init();
    expect(host.starts, 0);
    expect(controller.embeddedWebUri, isNull);
  });

  test('关窗时模式持久化未完成及排队任务都不得在完成后重启', () async {
    final storage = _GatedStorage();
    final host = _FakeHost();
    final embedded = _RecordingEmbeddedHost();
    final controller = await _createController(
      embeddedHost: embedded,
      host: host,
      storage: storage,
    );
    final pending = controller.setMode(AgentMode.embedded);
    await storage.writing.future;
    final queued = controller.setMode(AgentMode.external);
    final shutdown = ReaderRuntimeShutdown(
      agentController: controller,
      closeRuntime: embedded.close,
    );
    await shutdown.close();
    storage.release.complete();
    await Future.wait<void>([pending, queued]);
    expect(host.starts, 0);
    expect(embedded.starts, 0);
    expect(controller.embeddedWebUri, isNull);
  });

  test('关窗时 MCP 启动未完成，迟到完成不得继续启动内嵌宿主', () async {
    final host = _FakeHost()..startGate = Completer<void>();
    final embedded = _RecordingEmbeddedHost();
    final controller = await _createController(
      embeddedHost: embedded,
      host: host,
    );
    final pending = controller.setMode(AgentMode.embedded);
    await host.started.future;
    final shutdown = ReaderRuntimeShutdown(
      agentController: controller,
      closeRuntime: embedded.close,
    );
    await shutdown.close();
    host.startGate!.complete();
    await pending;
    await controller.retryEmbedded();
    expect(host.starts, 1);
    expect(embedded.starts, 0);
    expect(embedded.state, AgentHostState.closed);
  });

  test('普通 dispose 仅关闭自建宿主，注入宿主由外部所有者关闭', () async {
    final owned = await _createController();
    owned.dispose();
    owned.dispose();
    expect(owned.embeddedAgentHost.state, AgentHostState.closed);

    final embedded = _RecordingEmbeddedHost();
    final injected = await _createController(embeddedHost: embedded);
    injected.dispose();
    injected.dispose();
    expect(embedded.closes, 0);
    expect(embedded.stops, 0);
    expect(embedded.state, AgentHostState.stopped);
  });

  test('兼容关闭入口等待统一宿主 stop，重复调用复用 Future', () async {
    final embedded = _RecordingEmbeddedHost()..stopGate = Completer<void>();
    final controller = await _createController(embeddedHost: embedded);
    final first = controller.closeWebHosts();
    expect(identical(first, controller.closeWebHosts()), isTrue);
    var completed = false;
    unawaited(first.then((_) => completed = true));
    await Future<void>.delayed(Duration.zero);
    expect(completed, isFalse);
    embedded.stopGate!.complete();
    await first;
    expect(completed, isTrue);
    expect(controller.webShutdownRequested, isTrue);
    expect(embedded.stops, 1);
    expect(embedded.closes, 0);
  });
}
