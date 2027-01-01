/// 内嵌 Agent 门（[EmbeddedAgentGate]）与书架入口的 widget 测试。
///
/// 使用真实 [AgentIntegrationController] + fake 宿主/定位器/安装器/内部
/// 宿主，以及 7G 测试 support 的真实 [AgentChatController]。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/app/embedded_agent_host.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/agent_chat/agent_chat_page.dart';
import 'package:legado_cross/features/reader/presentation/agent_chat/model_config_dialog.dart';
import 'package:legado_cross/features/reader/presentation/ai_assistant/ai_assistant_tab.dart';
import 'package:legado_cross/features/reader/presentation/embedded_agent_gate.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/mcp/mcp_test_support.dart';
import 'agent_chat_test_support.dart';

Finder _key(String value) => find.byKey(ValueKey<String>(value));

// ---------------------------------------------------------------------------
// fake 基础设施
// ---------------------------------------------------------------------------

/// 不监听端口的 fake 本地服务宿主。
class _FakeHost implements AgentHostControl {
  @override
  McpServerConfig mcpConfig = const McpServerConfig(token: 'mcp-token-initial');

  @override
  DebugWsConfig debugWsConfig = const DebugWsConfig(
    accessToken: 'ws-token-initial',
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

  final List<String> calls = <String>[];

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
    calls.add('start');
    mcpRunning = true;
    debugWsRunning = true;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    mcpRunning = false;
    debugWsRunning = false;
  }

  @override
  void updateConfigs({
    McpServerConfig? mcpConfig,
    DebugWsConfig? debugWsConfig,
  }) {
    calls.add('updateConfigs');
    if (mcpRunning || debugWsRunning) {
      throw StateError('本地服务运行中，不能更新配置');
    }
    if (mcpConfig != null) this.mcpConfig = mcpConfig;
    if (debugWsConfig != null) this.debugWsConfig = debugWsConfig;
  }
}

class _MemConfigStore implements AgentHostConfigStore {
  AgentHostConfig config = AgentHostConfig.defaults();

  @override
  Future<AgentHostConfig> read() async => config;

  @override
  Future<void> write(AgentHostConfig config) async {
    this.config = config;
  }

  @override
  Future<void> close() async {}
}

class _MemCredentialsStore implements ModelCredentialsStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<ModelCredentialEntry?> read(String credentialRef) async {
    final value = values[credentialRef];
    if (value == null) return null;
    return ModelCredentialEntry(
      value: value,
      updatedAt: DateTime.utc(2026, 12, 23),
    );
  }

  @override
  Future<void> write(String credentialRef, String value, {DateTime? now}) async {
    values[credentialRef] = value;
  }

  @override
  Future<void> delete(String credentialRef) async {
    values.remove(credentialRef);
  }

  @override
  Future<void> close() async {}
}

/// 可跨多次重建（restartWithConfig 会新建内部宿主）共享的启动失败开关。
class _SharedStartFailure {
  Object? error;
}

/// 记录调用的 fake 内嵌宿主；[stateAfterStart] 可模拟非 ready 状态。
class _InnerHost implements AgentHost {
  _InnerHost({this.stateAfterStart = AgentHostState.ready, this.startFailure});

  final AgentHostState stateAfterStart;
  final _SharedStartFailure? startFailure;
  Object? stopAndRestartError;
  final List<String> calls = <String>[];
  final StreamController<AgentHostEvent> _events =
      StreamController<AgentHostEvent>.broadcast();
  AgentHostState _state = AgentHostState.stopped;

  @override
  Stream<AgentHostEvent> get events => _events.stream;

  @override
  AgentCapabilities get capabilities => AgentCapabilities.sdkProfile;

  @override
  AgentHostState get state => _state;

  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) async {
    calls.add('start');
    final failure = startFailure?.error;
    if (failure != null) throw failure;
    _state = stateAfterStart;
    return _startInfo();
  }

  @override
  Future<void> close() async {
    calls.add('close');
    _state = AgentHostState.closed;
  }

  @override
  Future<HostStartInfo> stopAndRestart() async {
    calls.add('stopAndRestart');
    final failure = stopAndRestartError;
    if (failure != null) throw failure;
    _state = stateAfterStart;
    return _startInfo();
  }

  @override
  Future<List<AgentSessionSummary>> listSessions() async {
    calls.add('listSessions');
    return const <AgentSessionSummary>[];
  }

  @override
  Future<SessionOpenResult> newSession() async =>
      throw UnimplementedError('fake inner host');

  @override
  Future<SessionOpenResult> openSession(String sessionId) async =>
      throw UnimplementedError('fake inner host');

  @override
  Future<PromptReceipt> prompt(String sessionId, String text) async =>
      throw UnimplementedError('fake inner host');

  @override
  Future<void> respondApproval(
    RpcRequestId requestId,
    ApprovalDecision answer,
  ) async {}

  @override
  Future<void> answerQuestion(
    RpcRequestId requestId,
    QuestionAnswer answer,
  ) async {}

  Future<void> disposeStream() async {
    if (!_events.isClosed) await _events.close();
  }
}

HostStartInfo _startInfo() => HostStartInfo(
  process: const AgentHostProcessInfo(
    processId: 4321,
    executablePath: r'C:\fake\runtime\dsh.exe',
    source: AgentRuntimeSource.downloaded,
    spawnViaShell: false,
    runtimeVersion: '0.3.0',
  ),
  serverName: 'fake-dsh',
  serverVersion: '0.3.0',
  capabilities: AgentCapabilities.sdkProfile,
  startedAt: DateTime.utc(2026, 12, 23, 10),
  initializeElapsed: const Duration(milliseconds: 10),
);

const ResolvedRuntime _resolvedRuntime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'win',
  arch: 'x64',
  executablePath: r'C:\fake\runtime\dsh.exe',
  version: '0.3.0',
  verification: AgentRuntimeVerification.verified,
);

class _FakeLocator implements AgentRuntimeLocator {
  ResolvedRuntime? result = _resolvedRuntime;
  AgentHostException? error;

  @override
  Future<ResolvedRuntime?> locate() async {
    final failure = error;
    if (failure != null) throw failure;
    return result;
  }
}

class _FakeInstaller implements AgentRuntimeInstaller {
  Future<void> Function(
    AgentRuntimeManifest manifest,
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  )?
  onInstall;
  int installCalls = 0;

  @override
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest) async =>
      null;

  @override
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    installCalls += 1;
    await onInstall?.call(manifest, onProgress);
  }
}

// ---------------------------------------------------------------------------
// 环境装配
// ---------------------------------------------------------------------------

class _GateEnv {
  _GateEnv({
    required this.drafts,
    required this.credentials,
    required this.host,
    required this.agent,
    required this.reader,
    required this.importService,
    required this.inners,
    required this.startFailure,
    required this.locator,
    required this.installer,
    required this.configStore,
    required this.credentialsStore,
  });

  final McpDraftTestHarness drafts;
  final AgentCredentialsStore credentials;
  final _FakeHost host;
  final AgentIntegrationController agent;
  final ReaderController reader;
  final SourceImportService importService;
  final List<_InnerHost> inners;
  final _SharedStartFailure startFailure;
  final _FakeLocator locator;
  final _FakeInstaller installer;
  final _MemConfigStore configStore;
  final _MemCredentialsStore credentialsStore;

  void dispose() {
    agent.dispose();
    reader.dispose();
    drafts.services.close();
    for (final inner in inners) {
      unawaited(inner.disposeStream());
    }
    try {
      unawaited(credentials.close());
    } catch (_) {}
    try {
      unawaited(drafts.draftsStore.close());
    } catch (_) {}
    try {
      unawaited(drafts.sourcesStore.close());
    } catch (_) {}
    try {
      if (drafts.directory.existsSync()) {
        drafts.directory.deleteSync(recursive: true);
      }
    } catch (_) {}
  }
}

Future<_GateEnv> _buildEnv({
  bool embedded = true,
  bool withApiKey = true,
  AgentHostException? locateError,
  AgentHostState stateAfterStart = AgentHostState.ready,
}) async {
  final drafts = await buildMcpDraftTestServices(
    routes: mcpVerifyRoutes(),
    rules: mcpVerifyRules(),
  );
  final tokenStore = AtomicJsonStore(
    '${drafts.directory.path}${Platform.pathSeparator}tokens.v1.json',
  );
  final credentials = await AgentCredentialsStore.open(tokenStore);
  final host = _FakeHost();
  final storage = InMemoryReaderStorage();
  await storage.writeString(
    AgentModeSettings.v2Key,
    AgentModeSettings.encode(embedded ? AgentMode.embedded : AgentMode.off),
  );
  final reader = ReaderController(
    storage: storage,
    services: drafts.services,
  );
  final manifest = AgentRuntimeManifest.parse(
    File('assets/dsh/runtime-manifest.json').readAsStringSync(),
  );
  final inners = <_InnerHost>[];
  final startFailure = _SharedStartFailure();
  final embeddedHost = EmbeddedAgentHost(
    hostFactory: () {
      final inner = _InnerHost(
        stateAfterStart: stateAfterStart,
        startFailure: startFailure,
      );
      inners.add(inner);
      return inner;
    },
  );
  final locator = _FakeLocator()..error = locateError;
  final installer = _FakeInstaller();
  final configStore = _MemConfigStore();
  final credentialsStore = _MemCredentialsStore();
  if (withApiKey) {
    credentialsStore.values[AgentModelConfig.defaultCredentialRef] = 'sk-x';
  }
  final agent = AgentIntegrationController(
    host: host,
    credentials: credentials,
    draftService: drafts.draftService,
    repository: drafts.repository,
    storage: storage,
    onSourcesChanged: reader.reloadShelf,
    embeddedAgentHost: embeddedHost,
    runtimeManifest: manifest,
    runtimeLocator: locator,
    runtimeInstaller: installer,
    agentSessionStore: FakeAgentSessionStore(),
    agentHostConfigStore: configStore,
    modelCredentialsStore: credentialsStore,
    agentHostLayout: AgentHostLayout(
      '${drafts.directory.path}${Platform.pathSeparator}agent_host',
    ),
    operatingSystem: 'windows',
  );
  await agent.init();
  return _GateEnv(
    drafts: drafts,
    credentials: credentials,
    host: host,
    agent: agent,
    reader: reader,
    importService: SourceImportService(drafts.services),
    inners: inners,
    startFailure: startFailure,
    locator: locator,
    installer: installer,
    configStore: configStore,
    credentialsStore: credentialsStore,
  );
}

Future<_GateEnv> _prepareEnv(
  WidgetTester tester, {
  bool embedded = true,
  bool withApiKey = true,
  AgentHostException? locateError,
  AgentHostState stateAfterStart = AgentHostState.ready,
}) async {
  final env = (await tester.runAsync(
    () => _buildEnv(
      embedded: embedded,
      withApiKey: withApiKey,
      locateError: locateError,
      stateAfterStart: stateAfterStart,
    ),
  ))!;
  addTearDown(env.dispose);
  return env;
}

({AgentChatController controller, FakeAgentHost host}) _makeChat() {
  final chat = buildTestController();
  addTearDown(chat.dispose);
  return (controller: chat, host: FakeAgentHost());
}

Future<void> _pumpGate(
  WidgetTester tester,
  _GateEnv env,
  AgentChatController chat, {
  VoidCallback? onBack,
  Size surface = const Size(900, 800),
}) async {
  tester.view.physicalSize = surface;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      home: Scaffold(
        body: EmbeddedAgentGate(
          chatController: chat,
          integrationController: env.agent,
          onBack: onBack,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// 未指定 [until] 时的最短推进轮数（≈20×3ms 真实时间）。
const int _defaultIoRounds = 20;

/// 让 UI 回调触发的异步链逐跳推进直至完成，再结算界面。
///
/// 传入 [until] 时改为条件轮询（成立即返回；超时则附带最后一次状态失败）；
/// 不传时保留 [_defaultIoRounds] 轮的最短推进窗口。
Future<void> _driveIo(
  WidgetTester tester, {
  bool Function()? until,
  Duration timeout = const Duration(seconds: 10),
  Object? Function()? snapshot,
}) async {
  final deadline = DateTime.now().add(timeout);
  var rounds = 0;
  while (true) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 3)),
    );
    // 条件轮询推进 10ms fake 时钟，让动画/延迟随轮次推进。
    await (until == null
        ? tester.pump()
        : tester.pump(const Duration(milliseconds: 10)));
    rounds++;
    if (until == null) {
      if (rounds >= _defaultIoRounds) break;
    } else if (until()) {
      break;
    }
    if (until != null && DateTime.now().isAfter(deadline)) {
      final state = snapshot == null ? '' : '，最后状态：${snapshot()}';
      fail('_driveIo 等待条件超时（${timeout.inMilliseconds}ms / $rounds 轮）$state');
    }
  }
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _pumpShelf(WidgetTester tester, _GateEnv env) async {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ReaderApp(
      controller: env.reader,
      importService: env.importService,
      agentController: env.agent,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('EmbeddedAgentGate 状态横幅', () {
    testWidgets('embedded 就绪且已配置 API Key：无横幅，主体为 AgentChatView', (tester) async {
      final env = await _prepareEnv(tester);
      final chat = _makeChat();
      await _pumpGate(tester, env, chat.controller);

      expect(find.byType(AgentChatView), findsOneWidget);
      expect(_key('embedded-gate-progress-banner'), findsNothing);
      expect(_key('embedded-gate-error-banner'), findsNothing);
      expect(_key('embedded-gate-state-banner'), findsNothing);
      expect(_key('embedded-gate-api-key-banner'), findsNothing);
      expect(_key('embedded-gate-mode-banner'), findsNothing);
      expect(env.agent.embeddedReady, isTrue);
    });

    testWidgets('未配置 API Key：显示温和提示且主体仍可用', (tester) async {
      final env = await _prepareEnv(tester, withApiKey: false);
      final chat = _makeChat();
      await _pumpGate(tester, env, chat.controller);
      await tester.pumpAndSettle();

      expect(_key('embedded-gate-api-key-banner'), findsOneWidget);
      expect(find.text('尚未配置模型 API Key，可在「模型配置」中填写后直接对话。'), findsOneWidget);
      expect(find.byType(AgentChatView), findsOneWidget);
    });

    testWidgets('非 embedded 模式：显示模式提示横幅', (tester) async {
      final env = await _prepareEnv(tester, embedded: false);
      final chat = _makeChat();
      await _pumpGate(tester, env, chat.controller);

      expect(_key('embedded-gate-mode-banner'), findsOneWidget);
      expect(
        find.text('当前未启用内嵌 dsh 模式，请在 Agent 接入中切换为「内嵌 dsh」。'),
        findsOneWidget,
      );
      expect(find.byType(AgentChatView), findsOneWidget);
    });

    testWidgets('启动失败：显示错误横幅；点击重试后错误消失且宿主就绪', (tester) async {
      final env = await _prepareEnv(
        tester,
        locateError: AgentHostException(
          AgentHostErrorCode.runtimeEnvironmentPathInvalid,
          r'C:\missing\dsh.exe',
        ),
      );
      expect(env.agent.embeddedError, isNotNull);
      final chat = _makeChat();
      await _pumpGate(tester, env, chat.controller);

      expect(_key('embedded-gate-error-banner'), findsOneWidget);
      expect(find.textContaining('LEGADO_DSH_PATH 无效'), findsOneWidget);

      env.locator.error = null;
      await tester.tap(_key('embedded-gate-retry'));
      await _driveIo(
        tester,
        until: () => env.agent.embeddedError == null && env.agent.embeddedReady,
        snapshot: () =>
            'embeddedError=${env.agent.embeddedError}, '
            'embeddedReady=${env.agent.embeddedReady}',
      );

      expect(env.agent.embeddedError, isNull);
      expect(env.agent.embeddedReady, isTrue);
      expect(env.inners, hasLength(1));
      expect(_key('embedded-gate-error-banner'), findsNothing);
      expect(_key('embedded-gate-state-banner'), findsNothing);
    });

    testWidgets('重启失败：gate 错误横幅与聊天错误条同源时不重复显示', (tester) async {
      final env = await _prepareEnv(tester);
      final host = FakeAgentHost();
      final chat = buildTestController(host: host);
      addTearDown(chat.dispose);
      await _pumpGate(tester, env, chat);

      // 聊天侧停止并重启失败：此时 gate 没有错误横幅，errorBar 正常显示。
      host.onStopAndRestart = () async => throw StateError('boom');
      await chat.stopAndRestart();
      await tester.pump();
      expect(chat.errorText, contains('停止并重启失败'));
      expect(_key('agent-chat-error-bar'), findsOneWidget);

      // 接入侧重启也失败：gate 错误横幅出现，同源的 chat errorBar 不再重复渲染。
      env.startFailure.error = StateError('boom');
      await tester.runAsync(() => env.agent.retryEmbedded());
      await tester.pump();

      expect(env.agent.embeddedError, isNotNull);
      expect(_key('embedded-gate-error-banner'), findsOneWidget);
      expect(chat.errorText, contains('停止并重启失败'));
      expect(_key('agent-chat-error-bar'), findsNothing);
    });

    testWidgets('点 gate「重试」成功：错误横幅消失且同源 chat errorBar 不残留', (tester) async {
      final env = await _prepareEnv(tester);
      final host = FakeAgentHost();
      final chat = buildTestController(host: host);
      addTearDown(chat.dispose);
      await _pumpGate(tester, env, chat);

      env.startFailure.error = StateError('boom');
      await tester.runAsync(() => env.agent.retryEmbedded());
      await tester.pump();
      expect(env.agent.embeddedError, isNotNull);
      expect(_key('embedded-gate-error-banner'), findsOneWidget);

      // 聊天侧同时残留一条重启失败错误（与宿主同源）：由 gate 横幅承担，不双显。
      host.onStopAndRestart = () async => throw StateError('boom');
      await chat.stopAndRestart();
      await tester.pump();
      expect(chat.errorText, contains('停止并重启失败'));
      expect(_key('agent-chat-error-bar'), findsNothing);

      // 修复宿主后点 gate「重试」：横幅消失，chat errorText 一并清除不残留。
      env.startFailure.error = null;
      await tester.tap(_key('embedded-gate-retry'));
      await tester.pump();
      await _driveIo(
        tester,
        until: () =>
            env.agent.embeddedError == null && chat.errorText == null,
        snapshot: () =>
            'embeddedError=${env.agent.embeddedError}, '
            'chatErrorText=${chat.errorText}',
      );

      expect(env.agent.embeddedError, isNull);
      expect(_key('embedded-gate-error-banner'), findsNothing);
      expect(chat.errorText, isNull);
      expect(_key('agent-chat-error-bar'), findsNothing);
    });

    testWidgets('宿主未就绪（starting）：显示状态提示横幅', (tester) async {
      final env = await _prepareEnv(
        tester,
        stateAfterStart: AgentHostState.starting,
      );
      final chat = _makeChat();
      await _pumpGate(tester, env, chat.controller);

      expect(_key('embedded-gate-state-banner'), findsOneWidget);
      expect(find.text('内嵌 Agent 正在启动…'), findsOneWidget);
      expect(_key('embedded-gate-error-banner'), findsNothing);
    });

    testWidgets('宿主状态为 restarting：显示重启中横幅', (tester) async {
      final env = await _prepareEnv(
        tester,
        stateAfterStart: AgentHostState.restarting,
      );
      final chat = _makeChat();
      await _pumpGate(tester, env, chat.controller);

      expect(_key('embedded-gate-state-banner'), findsOneWidget);
      expect(find.text('内嵌 Agent 正在重启…'), findsOneWidget);
      expect(_key('embedded-gate-error-banner'), findsNothing);
    });

    testWidgets('宿主状态为 closing：显示关闭中横幅（与状态 chip 语义一致）', (tester) async {
      final env = await _prepareEnv(
        tester,
        stateAfterStart: AgentHostState.closing,
      );
      final chat = _makeChat();
      await _pumpGate(tester, env, chat.controller);

      expect(_key('embedded-gate-state-banner'), findsOneWidget);
      expect(find.text('内嵌 Agent 正在关闭…'), findsOneWidget);
      expect(_key('embedded-gate-error-banner'), findsNothing);
    });

    testWidgets('宿主状态为 stopped：不显示启动横幅（由状态 chip 与输入区原因承担）', (tester) async {
      final env = await _prepareEnv(
        tester,
        stateAfterStart: AgentHostState.stopped,
      );
      final chat = _makeChat();
      await _pumpGate(tester, env, chat.controller);

      expect(env.agent.embeddedError, isNull);
      expect(env.agent.embeddedHostState, AgentHostState.stopped);
      expect(_key('embedded-gate-state-banner'), findsNothing);
      expect(_key('embedded-gate-error-banner'), findsNothing);
      expect(find.textContaining('内嵌 Agent 正在'), findsNothing);
      expect(find.byType(AgentChatView), findsOneWidget);
    });

    testWidgets('未配置 API Key：点「去配置」打开模型配置对话框', (tester) async {
      final env = await _prepareEnv(tester, withApiKey: false);
      final chat = _makeChat();
      await _pumpGate(tester, env, chat.controller);

      expect(_key('embedded-gate-open-model-config'), findsOneWidget);
      await tester.tap(_key('embedded-gate-open-model-config'));
      await tester.pumpAndSettle();

      expect(find.byType(ModelConfigDialog), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.byType(ModelConfigDialog), findsNothing);
    });

    testWidgets('运行时安装中：显示进度条与百分比文案，完成后横幅消失', (tester) async {
      final env = await _prepareEnv(tester, embedded: false);
      final chat = _makeChat();
      final installCompleter = Completer<void>();
      env.locator.result = null;
      env.installer.onInstall = (manifest, onProgress) async {
        onProgress?.call(
          const AgentRuntimeInstallProgress(
            phase: AgentRuntimeInstallPhase.downloading,
            receivedBytes: 256,
            totalBytes: 1024,
            message: '正在下载运行时',
          ),
        );
        await installCompleter.future;
        onProgress?.call(
          const AgentRuntimeInstallProgress(
            phase: AgentRuntimeInstallPhase.extracting,
            message: '正在解压运行时',
          ),
        );
      };
      await _pumpGate(tester, env, chat.controller);

      // 切换模式只读不下载：先落到内嵌模式并进入待确认态，再由确认入口首装。
      unawaited(env.agent.setMode(AgentMode.embedded));
      await _driveIo(
        tester,
        until: () =>
            env.agent.mode == AgentMode.embedded &&
            !env.agent.busy &&
            env.agent.installNeedsConfirmation,
        snapshot: () =>
            'mode=${env.agent.mode}, busy=${env.agent.busy}, '
            'needsConfirmation=${env.agent.installNeedsConfirmation}',
      );
      expect(
        env.agent.installNeedsConfirmation,
        isTrue,
        reason: '切换模式不自动下载运行时，首装需用户确认',
      );
      unawaited(env.agent.confirmEmbeddedInstall());
      await _driveIo(
        tester,
        until: () => find.textContaining('25%').evaluate().isNotEmpty,
        snapshot: () =>
            'progress=${find.textContaining('25%').evaluate().length}, '
            'mode=${env.agent.mode}',
      );

      expect(_key('embedded-gate-progress-banner'), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.descendant(
          of: _key('embedded-gate-progress-banner'),
          matching: find.byType(LinearProgressIndicator),
        ),
      );
      expect(bar.value, closeTo(0.25, 0.001));
      expect(find.textContaining('正在下载运行时'), findsOneWidget);
      expect(find.textContaining('25%'), findsOneWidget);

      env.locator.result = _resolvedRuntime;
      installCompleter.complete();
      await _driveIo(
        tester,
        until: () => env.agent.embeddedReady,
        snapshot: () =>
            'embeddedReady=${env.agent.embeddedReady}, '
            'embeddedError=${env.agent.embeddedError}',
      );

      expect(env.agent.embeddedReady, isTrue);
      expect(env.installer.installCalls, 1);
      expect(_key('embedded-gate-progress-banner'), findsNothing);
      expect(_key('embedded-gate-error-banner'), findsNothing);
      expect(find.byType(AgentChatView), findsOneWidget);
    });
  });

  group('EmbeddedAgentGate 响应式冒烟', () {
    testWidgets('compact / medium / expanded 边界与 textScale 1.8 下不溢出', (tester) async {
      final env = await _prepareEnv(tester);
      final chat = _makeChat();
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const cases = <(Size, double)>[
        (Size(320, 640), 1.0),
        (Size(320, 640), 1.8),
        (Size(600, 900), 1.0),
        (Size(600, 900), 1.8),
        (Size(1023, 800), 1.0),
        (Size(1023, 800), 1.8),
      ];
      for (final (size, scale) in cases) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await _pumpGate(tester, env, chat.controller, surface: size);
        expect(
          tester.takeException(),
          isNull,
          reason: 'gate 在 ${size.width.toInt()}×${size.height.toInt()} textScale=$scale 下不应溢出',
        );
        expect(find.byType(AgentChatView), findsOneWidget);
        expect(find.byType(EmbeddedAgentGate), findsOneWidget);
      }
    });

    testWidgets('compact 320×640 textScale 1.8 + API Key 提示横幅：不溢出', (tester) async {
      final env = await _prepareEnv(tester, withApiKey: false);
      final chat = _makeChat();
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _pumpGate(tester, env, chat.controller, surface: const Size(320, 640));

      expect(_key('embedded-gate-api-key-banner'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('AI 助手 tab 入口', () {
    testWidgets('书架旧「AI 助手」按钮已移除；手机图标栏可进入 AI 助手 tab', (tester) async {
      final env = await _prepareEnv(tester, embedded: false);
      await _pumpShelf(tester, env);
      expect(_key('shelf-embedded-agent-button'), findsNothing);
      expect(_key('shelf-embedded-agent-button-desktop'), findsNothing);

      // 切到手机视口：悬浮抽屉的导航提供第 4 项「AI 助手」。
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await tester.tap(_key('shelf-menu-button'));
      await tester.pumpAndSettle();
      final entry = find.byKey(const ValueKey<String>('shelf-nav-assistant'));
      expect(entry, findsOneWidget, reason: '手机书架抽屉应提供 AI 助手入口');
      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(find.byType(AiAssistantTab), findsOneWidget);
      expect(_key('ai-assistant-not-embedded'), findsOneWidget);
      expect(
        find.textContaining('Agent 与运行时'),
        findsWidgets,
        reason: '未启用内嵌时提示到统一设置页的「Agent 与运行时」分组切换',
      );
      expect(find.byType(EmbeddedAgentGate), findsNothing);
    });

    testWidgets('embedded 模式不显示旧内嵌会话入口按钮', (tester) async {
      final env = await _prepareEnv(tester);
      await _pumpShelf(tester, env);
      expect(_key('shelf-embedded-agent-button'), findsNothing);
      expect(_key('shelf-embedded-agent-button-desktop'), findsNothing);
      expect(find.byType(EmbeddedAgentGate), findsNothing);
    });

    testWidgets('off → external 模式切换后旧入口仍不出现', (tester) async {
      final env = await _prepareEnv(tester, embedded: false);
      await _pumpShelf(tester, env);
      expect(_key('shelf-embedded-agent-button'), findsNothing);

      // 书架「Agent 接入」入口已统一到设置路由的「Agent 与运行时」分组。
      await tester.tap(_key('agent-entry-button'));
      await tester.pumpAndSettle();
      expect(
        _key('settings-agent-section'),
        findsOneWidget,
        reason: '书架入口应打开统一设置页的 Agent 分组',
      );
      unawaited(env.agent.setMode(AgentMode.external));
      await _driveIo(
        tester,
        until: () => env.agent.mode == AgentMode.external,
        snapshot: () => 'mode=${env.agent.mode}',
      );
      expect(env.agent.mode, AgentMode.external);
      expect(_key('shelf-embedded-agent-button'), findsNothing);
      expect(_key('shelf-embedded-agent-button-desktop'), findsNothing);
    });
  });
}
