/// 内嵌运行时独立更新 / 手机伴侣配对 / 宿主切换一致性的定向离线测试。
///
/// 复现并守护审查反馈的几条关键路径：
/// 1. 会换宿主的操作（轮换令牌、重试、重配对、模型保存）先确认对话空闲并持锁，
///    回合进行中不打断；成功后重新绑定原会话；失败后旧界面明确禁发。
/// 2. restartWithConfig 失败（模型保存/重试）不降级、不抑制版本；只有冷启动
///    明确当前版本故障（protocolIncompatible/runtimeUnavailable）才回退 previous。
/// 3. `RuntimeStateUnconfirmedException` 在所有切换路径上不盲目恢复、不反向切换、
///    不标记失败/抑制，明确提示“无法确认，请重新连接”，允许重试同步。
/// 4. 旧宿主恢复失败 / 恢复成功但会话丢失 / 恢复时无法确认 三种结果如实提示。
/// 5. 检查失败不写 24 小时上次检查时间。
/// 6. 手机离线/通信失败保留配对状态（不强行未配对），仍可解除配对。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/app/embedded_agent_host.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';

import '../../services/mcp/mcp_test_support.dart';
import 'agent_chat_test_support.dart';

const Map<String, String> _manual = <String, String>{
  'reader.agent.runtimeUpdate.policy': 'manual',
};
const String _policyKey = 'reader.agent.runtimeUpdate.policy';
const String _lastCheckedKey = 'reader.agent.runtimeUpdate.lastChecked';
const String _suppressedKey = 'reader.agent.runtimeUpdate.suppressed';

ResolvedRuntime _rt(String version) => ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'win',
  arch: 'x64',
  executablePath: 'C:\\fake\\runtime\\$version\\dsh.exe',
  version: version,
  verification: AgentRuntimeVerification.verified,
);

RuntimeRelease _release(String version) => RuntimeRelease(
  runtimeVersion: version,
  distributionVersion: version,
  platform: 'win',
  arch: 'x64',
  uri: Uri.parse(
    'https://files.pythonhosted.org/packages/ab/cd/ef/'
    'deepseek_harness_runtime_bin-$version-py3-none-win_amd64.whl',
  ),
  sizeBytes: 95420416,
  sha256: 'a' * 64,
);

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
  String get debugWsEndpoint => 'ws://${debugWsConfig.host}:${debugWsConfig.port}';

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
  void updateConfigs({McpServerConfig? mcpConfig, DebugWsConfig? debugWsConfig}) {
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

/// 跨多次重建共享的可变开关（每次 EmbeddedAgentHost 重建内部宿主都可读到）。
class _ReviewState {
  final List<_ReviewInnerHost> inners = <_ReviewInnerHost>[];

  /// 按运行时版本决定 start 是否抛错（null 表示成功）。
  Object? Function(String version)? startError;

  /// 恢复旧宿主时 `openSession` 是否失败（模拟宿主恢复但上下文/会话丢失）。
  bool failOpenSession = false;

  /// 恢复旧宿主时 `openSession` 是否返回上下文已丢失（模拟 Android 不持久化）。
  bool openSessionLost = false;

  _ReviewInnerHost? get inner {
    for (final item in inners.reversed) {
      if (item.state == AgentHostState.ready) return item;
    }
    return null;
  }
}

/// 记录调用、可注入启动失败的内嵌宿主 fake。
class _ReviewInnerHost implements AgentHost {
  _ReviewInnerHost(this.review);

  final _ReviewState review;
  final StreamController<AgentHostEvent> _events =
      StreamController<AgentHostEvent>.broadcast();
  AgentHostState _state = AgentHostState.stopped;
  String _version = '';
  String _startedMcpToken = '';
  int _seq = 0;

  final List<String> calls = <String>[];
  final List<ResolvedAgentLaunchConfig> configs = <ResolvedAgentLaunchConfig>[];
  final List<({String sessionId, String text})> prompts =
      <({String sessionId, String text})>[];
  final Map<String, AgentSessionSummary> summaries =
      <String, AgentSessionSummary>{};

  @override
  Stream<AgentHostEvent> get events => _events.stream;

  @override
  AgentCapabilities get capabilities => AgentCapabilities.sdkProfile;

  @override
  AgentHostState get state => _state;

  String get version => _version;

  String get mcpToken => _startedMcpToken;

  HostStartInfo _info() => HostStartInfo(
    process: AgentHostProcessInfo(
      processId: 4321,
      executablePath: r'C:\fake\runtime\dsh.exe',
      source: AgentRuntimeSource.downloaded,
      spawnViaShell: false,
      runtimeVersion: _version,
    ),
    serverName: 'fake-dsh',
    serverVersion: '0.3.0',
    capabilities: AgentCapabilities.sdkProfile,
    startedAt: DateTime.utc(2026, 12, 23, 10),
    initializeElapsed: const Duration(milliseconds: 10),
  );

  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) async {
    calls.add('start');
    configs.add(config);
    _version = config.runtime.version;
    _startedMcpToken = config.mcpToken;
    final failure = review.startError?.call(_version);
    if (failure != null) {
      _state = AgentHostState.stopped;
      throw failure;
    }
    _state = AgentHostState.ready;
    return _info();
  }

  @override
  Future<List<AgentSessionSummary>> listSessions() async =>
      summaries.values.toList();

  @override
  Future<SessionOpenResult> newSession() async {
    calls.add('newSession');
    final id = 'local-${++_seq}';
    final summary = makeSummary(id: id, title: '新会话', runtimeVersion: _version);
    summaries[id] = summary;
    return SessionOpenResult(
      session: summary,
      contextState: AgentSessionContextState.active,
      resumed: false,
    );
  }

  @override
  Future<SessionOpenResult> openSession(String sessionId) async {
    calls.add('openSession:$sessionId');
    if (review.failOpenSession) {
      throw AgentHostException(AgentHostErrorCode.sessionNotFound, '未找到会话');
    }
    final summary =
        summaries[sessionId] ?? makeSummary(id: sessionId, runtimeVersion: _version);
    summaries[sessionId] = summary;
    if (review.openSessionLost) {
      return SessionOpenResult(
        session: summary,
        contextState: AgentSessionContextState.lost,
        resumed: false,
        notice: '本地聊天记录仍可查看，请新建会话继续',
      );
    }
    return SessionOpenResult(
      session: summary,
      contextState: AgentSessionContextState.active,
      resumed: true,
    );
  }

  @override
  Future<PromptReceipt> prompt(String sessionId, String text) async {
    calls.add('prompt');
    prompts.add((sessionId: sessionId, text: text));
    return PromptReceipt(
      sessionId: sessionId,
      kind: PromptKind.prompt,
      messageId: 'msg-${prompts.length}',
      acceptedAt: DateTime.utc(2026, 12, 23, 10),
    );
  }

  @override
  Future<void> respondApproval(
    RpcRequestId requestId,
    ApprovalDecision answer,
  ) async {}

  @override
  Future<void> answerQuestion(RpcRequestId requestId, QuestionAnswer answer) async {}

  @override
  Future<HostStartInfo> stopAndRestart() async {
    calls.add('stopAndRestart');
    _state = AgentHostState.ready;
    return _info();
  }

  @override
  Future<void> close() async {
    calls.add('close');
    _state = AgentHostState.closed;
  }

  void emit(AgentHostEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  Future<void> disposeStream() async {
    if (!_events.isClosed) await _events.close();
  }
}

/// 模拟「Web 宿主就绪」：真实生产宿主是 `WebAgentHost`，测试注入的 fake 内部
/// 宿主不产生地址，这里在宿主就绪时暴露 [webUri]，用于验证 Web 活跃会话期间
/// 的运行时更新/回退保护。
class _WebReadyEmbeddedHost extends EmbeddedAgentHost {
  _WebReadyEmbeddedHost({super.hostFactory});

  @override
  Uri? get webUri => state == AgentHostState.ready
      ? Uri.parse('http://127.0.0.1:65535/')
      : null;
}

/// 桌面（Windows）定向更新后端 fake。
class _ReviewBackend implements RuntimeUpdateBackend {
  _ReviewBackend({required this.current, this.previousRuntime});

  ResolvedRuntime current;
  ResolvedRuntime? previousRuntime;
  RuntimeRelease? release;
  Object? locateError;
  Object? checkError;
  Object? stageError;
  Object? activateError;
  Object? previousError;
  Object? rollbackError;

  int locateCalls = 0;
  int checkCalls = 0;
  int stageCalls = 0;
  int activateCalls = 0;
  int previousCalls = 0;
  int rollbackCalls = 0;
  final List<String> stageVersions = <String>[];

  @override
  bool get isMobile => false;

  @override
  Future<ResolvedRuntime?> locate() async {
    locateCalls++;
    final error = locateError;
    if (error != null) throw error;
    return current;
  }

  @override
  Future<RuntimeRelease?> check(ResolvedRuntime current) async {
    checkCalls++;
    final error = checkError;
    if (error != null) throw error;
    return release;
  }

  @override
  Future<ResolvedRuntime> stage(
    RuntimeRelease release, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {
    stageCalls++;
    stageVersions.add(release.runtimeVersion);
    onProgress?.call(
      const AgentRuntimeInstallProgress(
        phase: AgentRuntimeInstallPhase.downloading,
        receivedBytes: 5,
        totalBytes: 10,
        message: '下载中',
      ),
    );
    final error = stageError;
    if (error != null) throw error;
    return _rt(release.runtimeVersion);
  }

  @override
  Future<void> activate(ResolvedRuntime candidate) async {
    activateCalls++;
    final error = activateError;
    if (error != null) throw error;
    current = candidate;
  }

  @override
  Future<ResolvedRuntime?> previous() async {
    previousCalls++;
    final error = previousError;
    if (error != null) throw error;
    return previousRuntime;
  }

  @override
  Future<ResolvedRuntime?> rollback() async {
    rollbackCalls++;
    final error = rollbackError;
    if (error != null) throw error;
    final prev = previousRuntime;
    if (prev == null) return null;
    current = prev;
    return prev;
  }
}

class _ReviewMobileBackend extends _ReviewBackend
    implements MobileRuntimeBackend {
  _ReviewMobileBackend({required super.current});

  bool paired = false;
  Object? pairError;
  Object? unpairError;
  Object? isPairedError;
  int pairCalls = 0;
  int unpairCalls = 0;
  final List<String> pairCodes = <String>[];

  @override
  bool get isMobile => true;

  @override
  Future<bool> isPaired() async {
    final error = isPairedError;
    if (error != null) throw error;
    return paired;
  }

  @override
  Future<void> pair(String pairingCode) async {
    pairCalls++;
    pairCodes.add(pairingCode);
    final error = pairError;
    if (error != null) throw error;
    paired = true;
  }

  @override
  Future<void> unpair() async {
    unpairCalls++;
    final error = unpairError;
    if (error != null) throw error;
    paired = false;
  }
}

class _ReviewEnv {
  _ReviewEnv({
    required this.agent,
    required this.backend,
    required this.host,
    required this.storage,
    required this.configStore,
    required this.credentialsStore,
    required this.state,
    required this.drafts,
    required this.credentials,
  });

  final AgentIntegrationController agent;
  final _ReviewBackend backend;
  final _FakeHost host;
  final InMemoryReaderStorage storage;
  final _MemConfigStore configStore;
  final _MemCredentialsStore credentialsStore;
  final _ReviewState state;
  final McpDraftTestHarness drafts;
  final AgentCredentialsStore credentials;

  Future<void> dispose() async {
    agent.dispose();
    for (final inner in state.inners) {
      await inner.disposeStream();
    }
    await credentials.close();
    drafts.services.close();
    await drafts.draftsStore.close();
    await drafts.sourcesStore.close();
    if (drafts.directory.existsSync()) {
      drafts.directory.deleteSync(recursive: true);
    }
  }
}

Future<_ReviewEnv> _buildEnv({
  required _ReviewBackend backend,
  bool mobile = false,
  bool webReady = false,
  Map<String, String> initialStorage = _manual,
  Map<String, String> credentialValues = const <String, String>{
    'DEEPSEEK_API_KEY': 'sk-test',
  },
  AgentHostConfig? hostConfig,
  Object? Function(String version)? startError,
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
  final host = _FakeHost();
  final storage = InMemoryReaderStorage();
  storage.writeString(
    AgentModeSettings.v2Key,
    AgentModeSettings.encode(AgentMode.embedded),
  );
  for (final entry in initialStorage.entries) {
    storage.writeString(entry.key, entry.value);
  }
  final state = _ReviewState()..startError = startError;
  AgentHost makeInner() {
    final inner = _ReviewInnerHost(state);
    state.inners.add(inner);
    return inner;
  }

  final embeddedHost = webReady
      ? _WebReadyEmbeddedHost(hostFactory: makeInner)
      : EmbeddedAgentHost(hostFactory: makeInner);
  final configStore = _MemConfigStore();
  if (hostConfig != null) configStore.config = hostConfig;
  final credentialsStore = _MemCredentialsStore();
  credentialsStore.values.addAll(credentialValues);
  final sessionStore = FakeAgentSessionStore();
  final agent = AgentIntegrationController(
    host: host,
    credentials: credentials,
    draftService: drafts.draftService,
    repository: drafts.repository,
    storage: storage,
    embeddedAgentHost: embeddedHost,
    runtimeManifest: mobile
        ? null
        : AgentRuntimeManifest.parse(
            File('assets/dsh/runtime-manifest.json').readAsStringSync(),
          ),
    runtimeLocator: backend,
    agentSessionStore: sessionStore,
    agentHostConfigStore: configStore,
    modelCredentialsStore: credentialsStore,
    agentHostLayout: AgentHostLayout(
      '${drafts.directory.path}${Platform.pathSeparator}agent_host',
    ),
    // 本套用例模拟移动伴侣/桌面宿主（内嵌运行时能力可用端）；Linux 宿主机上
    // 跑测试时须显式注入平台，否则能力矩阵按 linux 判为不可用。
    operatingSystem: mobile ? 'android' : 'windows',
  );
  await agent.init();
  await settleHostEvents(10);
  return _ReviewEnv(
    agent: agent,
    backend: backend,
    host: host,
    storage: storage,
    configStore: configStore,
    credentialsStore: credentialsStore,
    state: state,
    drafts: drafts,
    credentials: credentials,
  );
}

/// 创建并初始化会话页控制器；返回已绑定会话的控制器。
Future<AgentChatController> _openChatSession(_ReviewEnv env) async {
  final chat = env.agent.ensureChatController();
  unawaited(chat.initialize());
  await settleHostEvents(8);
  expect(chat.initialized, isTrue);
  await chat.newSession();
  expect(chat.currentSessionId, isNotNull);
  await settleHostEvents(4);
  return chat;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('检查更新', () {
    test('检查失败/无效 release 不写上次检查时间，成功后才写入', () async {
      final backend = _ReviewBackend(current: _rt('1.9.0'));
      final env = await _buildEnv(backend: backend);
      addTearDown(env.dispose);

      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(env.agent.runtimeUpdatePolicy, RuntimeUpdatePolicy.manual);

      backend.checkError = AgentHostException(
        AgentHostErrorCode.runtimeUnavailable,
        'offline',
      );
      await env.agent.checkRuntimeUpdate();
      expect(env.agent.runtimeUpdateMessage, contains('检查运行时更新失败'));
      expect(env.storage.snapshot.containsKey(_lastCheckedKey), isFalse);

      // 返回的 release 元数据无效同样视为检查失败，不写成功时间。
      backend.checkError = null;
      backend.release = RuntimeRelease(
        runtimeVersion: '2.0.0',
        distributionVersion: '2.0.0',
        platform: 'win',
        arch: 'x64',
        uri: Uri.parse(
          'https://files.pythonhosted.org/packages/ab/cd/ef/'
          'deepseek_harness_runtime_bin-2.0.0-py3-none-win_amd64.whl',
        ),
        sizeBytes: 95420416,
        sha256: 'not-a-valid-sha256',
      );
      await env.agent.checkRuntimeUpdate();
      expect(env.agent.runtimeUpdateMessage, contains('检查运行时更新失败'));
      expect(env.storage.snapshot.containsKey(_lastCheckedKey), isFalse);

      // 成功检查后才记录时间。
      backend.release = _release('2.0.0');
      await env.agent.checkRuntimeUpdate();
      expect(env.agent.runtimeUpdateAvailable, isTrue);
      expect(env.agent.availableRuntimeVersion, '2.0.0');
      expect(env.agent.currentRuntimeVersion, '1.9.0');
      final written = env.storage.snapshot[_lastCheckedKey];
      expect(int.tryParse(written ?? ''), isNotNull);

      // 之后失败不回退/覆盖已有成功时间。
      backend.checkError = AgentHostException(
        AgentHostErrorCode.rpcTimeout,
        'timeout',
      );
      await env.agent.checkRuntimeUpdate();
      expect(env.storage.snapshot[_lastCheckedKey], written);
    });

    test('默认 notify 进入内嵌后台查询；manual 不联网；策略持久化到独立键', () async {
      final notifyBackend = _ReviewBackend(current: _rt('1.9.0'));
      final notifyEnv = await _buildEnv(
        backend: notifyBackend,
        initialStorage: const <String, String>{},
      );
      addTearDown(notifyEnv.dispose);
      expect(notifyEnv.agent.runtimeUpdatePolicy, RuntimeUpdatePolicy.notify);
      expect(notifyBackend.checkCalls, greaterThanOrEqualTo(1));
      expect(
        notifyEnv.storage.snapshot[_lastCheckedKey],
        isNotNull,
      );
      expect(notifyEnv.agent.runtimeUpdateMessage, contains('已是最新版本'));

      final manualBackend = _ReviewBackend(current: _rt('1.9.0'));
      final manualEnv = await _buildEnv(backend: manualBackend);
      addTearDown(manualEnv.dispose);
      expect(manualBackend.checkCalls, 0);

      await manualEnv.agent.setRuntimeUpdatePolicy(RuntimeUpdatePolicy.automatic);
      expect(manualEnv.agent.runtimeUpdatePolicy, RuntimeUpdatePolicy.automatic);
      expect(manualEnv.storage.snapshot[_policyKey], 'automatic');
      await manualEnv.agent.setRuntimeUpdatePolicy(RuntimeUpdatePolicy.manual);
      expect(manualEnv.storage.snapshot[_policyKey], 'manual');
      // 未改动原有 v2 模式设置。
      expect(
        manualEnv.storage.snapshot[AgentModeSettings.v2Key],
        AgentModeSettings.encode(AgentMode.embedded),
      );
    });
  });

  group('手机伴侣', () {
    test('首次配对后内嵌启动并可对话；配对码不保存不回显；非默认凭据明确提示', () async {
      final backend = _ReviewMobileBackend(current: _rt('1.9.0'));
      final env = await _buildEnv(backend: backend, mobile: true);
      addTearDown(env.dispose);

      expect(env.agent.runtimeUpdatesSupported, isTrue);
      expect(env.agent.mobileRuntime, isTrue);
      expect(env.agent.mobilePaired, isFalse);
      expect(env.state.inners, isEmpty);
      expect(env.agent.embeddedHostState, isNot(AgentHostState.ready));
      expect(env.agent.embeddedError, contains('尚未与手机伴侣配对'));
      // 未配对不得发送任何配置或凭据。
      expect(env.state.inners, isEmpty);

      const code = 'PAIR-1234';
      await env.agent.pairMobileRuntime('  $code  ');
      expect(backend.pairCalls, 1);
      expect(backend.pairCodes.single, code);
      expect(env.agent.mobilePaired, isTrue);
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(env.agent.embeddedError, isNull);
      expect(env.state.inners, hasLength(1));
      expect(env.state.inner!.configs.single.runtime.version, '1.9.0');
      // 配对码不得出现在普通设置与界面提示/错误中。
      for (final key in env.storage.snapshot.keys) {
        expect(key.contains(code), isFalse);
        expect(env.storage.snapshot[key]!.contains(code), isFalse);
      }
      expect(env.agent.runtimeUpdateMessage, isNot(contains(code)));
      expect(env.agent.embeddedError ?? '', isNot(contains(code)));

      final chat = await _openChatSession(env);
      addTearDown(chat.dispose);
      expect(await chat.sendMessage('你好'), isTrue);
      expect(env.state.inner!.prompts.single.text, '你好');
      expect(env.state.inner!.prompts.single.sessionId, chat.currentSessionId);

      // 非默认 credentialRef 且已有 key：启动前明确提示，不悄悄丢弃或串用。
      final customBackend = _ReviewMobileBackend(current: _rt('1.9.0'))
        ..paired = true;
      final customEnv = await _buildEnv(
        backend: customBackend,
        mobile: true,
        hostConfig: const AgentHostConfig(
          model: AgentModelConfig(credentialRef: 'CUSTOM_KEY'),
        ),
        credentialValues: const <String, String>{'CUSTOM_KEY': 'sk-custom'},
      );
      addTearDown(customEnv.dispose);
      expect(customEnv.state.inners, isEmpty);
      expect(customEnv.agent.embeddedHostState, isNot(AgentHostState.ready));
      expect(customEnv.agent.embeddedError, contains('当前手机伴侣只支持默认 DEEPSEEK_API_KEY'));
      expect(customEnv.agent.embeddedError ?? '', isNot(contains('sk-custom')));
    });

    test('解除配对先停止内嵌、不再重连；解除失败如实提示并允许重试', () async {
      final backend = _ReviewMobileBackend(current: _rt('1.9.0'))
        ..paired = true;
      final env = await _buildEnv(backend: backend, mobile: true);
      addTearDown(env.dispose);
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      final chat = await _openChatSession(env);
      addTearDown(chat.dispose);

      await env.agent.unpairMobileRuntime();
      expect(backend.unpairCalls, 1);
      expect(env.state.inners.single.state, AgentHostState.closed);
      expect(env.agent.embeddedHostState, isNot(AgentHostState.ready));
      expect(env.agent.mobilePaired, isFalse);
      expect(env.agent.runtimeUpdateMessage, '已解除手机伴侣配对');
      expect(env.agent.embeddedError, contains('已解除配对'));

      // 解除后重试不重连、不再创建内嵌宿主。
      await env.agent.retryEmbedded();
      await env.agent.retry();
      expect(env.state.inners, hasLength(1));
      expect(env.agent.embeddedHostState, isNot(AgentHostState.ready));

      // 解除失败：内嵌已先停止、保留提示并可重试。
      final failBackend = _ReviewMobileBackend(current: _rt('1.9.0'))
        ..paired = true;
      final failEnv = await _buildEnv(backend: failBackend, mobile: true);
      addTearDown(failEnv.dispose);
      expect(failEnv.agent.embeddedHostState, AgentHostState.ready);
      failBackend.unpairError = AgentHostException(
        AgentHostErrorCode.runtimeUnavailable,
        'offline',
      );
      await failEnv.agent.unpairMobileRuntime();
      expect(failBackend.unpairCalls, 1);
      expect(failEnv.state.inners.single.state, AgentHostState.closed);
      expect(failEnv.agent.embeddedHostState, isNot(AgentHostState.ready));
      expect(failEnv.agent.runtimeUpdateMessage, contains('解除配对失败'));
      expect(failEnv.agent.embeddedError, contains('内嵌 Agent 已停止；解除配对失败'));
      // 配对记录仍在（isPaired 为 true），可再次解除。
      expect(failEnv.agent.mobilePaired, isTrue);
      failBackend.unpairError = null;
      await failEnv.agent.unpairMobileRuntime();
      expect(failBackend.unpairCalls, 2);
      expect(failEnv.agent.mobilePaired, isFalse);
      expect(failEnv.agent.runtimeUpdateMessage, '已解除手机伴侣配对');
    });

    test('离线通信失败不强行未配对，仍可解除绑定', () async {
      final backend = _ReviewMobileBackend(
        current: _rt('1.9.0'),
      )..paired = true;
      final env = await _buildEnv(backend: backend, mobile: true);
      addTearDown(env.dispose);
      expect(env.agent.mobilePaired, isTrue);
      expect(env.agent.embeddedHostState, AgentHostState.ready);

      backend.isPairedError = AgentHostException(
        AgentHostErrorCode.runtimeUnavailable,
        'offline',
      );
      // 重新启动时无法确认配对状态：保留 mobilePaired=true，只提示无法确认。
      await env.agent.retryEmbedded();
      expect(env.agent.mobilePaired, isTrue);
      expect(env.agent.embeddedError, contains('无法确认手机配对状态'));
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(env.state.inners, hasLength(1));

      // 通信失败时仍允许解除本地配对记录。
      await env.agent.unpairMobileRuntime();
      expect(backend.unpairCalls, 1);
      expect(env.agent.mobilePaired, isFalse);
      expect(env.agent.runtimeUpdateMessage, '已解除手机伴侣配对');
      expect(env.state.inners.single.state, AgentHostState.closed);
    });
  });

  group('宿主切换一致性', () {
    test('回合进行中拒绝轮换/重试/重配对且不打断；结束后轮换重启并 rebind 原会话', () async {
      final backend = _ReviewBackend(current: _rt('1.9.0'));
      final env = await _buildEnv(backend: backend);
      addTearDown(env.dispose);
      final chat = await _openChatSession(env);
      addTearDown(chat.dispose);
      final sessionId = chat.currentSessionId!;
      final tokenBefore = env.agent.mcpToken;

      env.state.inner!.emit(
        SessionTurnStarted(at: kTestNow, sessionId: sessionId, turn: 1),
      );
      await settleHostEvents(8);
      expect(chat.turnRunning, isTrue);
      expect(chat.isIdleForRuntimeSwap, isFalse);

      // 轮换令牌被拒：不停止/重启宿主、令牌不变。
      await env.agent.rotateMcpToken();
      expect(env.agent.actionError, contains('当前对话尚未空闲'));
      expect(env.state.inners, hasLength(1));
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(env.agent.mcpToken, tokenBefore);
      expect(env.host.calls.where((c) => c == 'stop'), isEmpty);

      // retryEmbedded 被拒：不打断回合。
      await env.agent.retryEmbedded();
      expect(env.agent.embeddedError, contains('当前对话尚未空闲'));
      expect(env.state.inners, hasLength(1));
      expect(env.state.inner!.configs, hasLength(1));

      // 回合中发送被正常拒绝。
      expect(await chat.sendMessage('追加'), isFalse);
      expect(chat.errorText, contains('回合进行中'));

      // 回合结束（空闲）后轮换成功：重启并重新绑定原会话，可继续发送。
      env.state.inner!.emit(
        SessionTurnEnded(
          at: kTestNow,
          sessionId: sessionId,
          turn: 1,
          kind: SessionTurnEndKind.completed,
        ),
      );
      await settleHostEvents(8);
      expect(chat.turnRunning, isFalse);

      await env.agent.rotateMcpToken();
      expect(env.agent.actionError, isNull);
      expect(env.state.inners, hasLength(2));
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(env.agent.mcpToken, isNot(tokenBefore));
      expect(env.host.mcpConfig.token, env.agent.mcpToken);
      expect(env.state.inner!.mcpToken, env.agent.mcpToken);
      expect(env.state.inner!.configs.single.mcpToken, env.agent.mcpToken);
      expect(chat.currentSessionId, sessionId);
      expect(chat.sessionUnbound, isFalse);
      expect(chat.runtimeSwapLocked, isFalse);
      expect(chat.sendDisabledReason, isNull);
      expect(await chat.sendMessage('继续'), isTrue);
      expect(env.state.inner!.prompts.single.text, '继续');
      expect(env.state.inner!.prompts.single.sessionId, sessionId);
    });

    test('回合进行中重新配对被拒绝、不打断也不配对', () async {
      final backend = _ReviewMobileBackend(
        current: _rt('1.9.0'),
      )..paired = true;
      final env = await _buildEnv(backend: backend, mobile: true);
      addTearDown(env.dispose);
      final chat = await _openChatSession(env);
      addTearDown(chat.dispose);
      final sessionId = chat.currentSessionId!;
      env.state.inner!.emit(
        SessionTurnStarted(at: kTestNow, sessionId: sessionId, turn: 1),
      );
      await settleHostEvents(8);

      await env.agent.pairMobileRuntime('NEW-CODE');
      expect(backend.pairCalls, 0);
      expect(env.agent.runtimeUpdateMessage, contains('当前对话尚未空闲'));
      expect(env.state.inners, hasLength(1));
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(chat.turnRunning, isTrue);
      expect(env.agent.runtimeUpdateMessage ?? '', isNot(contains('NEW-CODE')));
    });

    test('模型保存重启失败不降级不抑制；重试恢复后旧界面禁发直到重新打开会话', () async {
      final backend = _ReviewBackend(current: _rt('1.9.0'));
      final env = await _buildEnv(backend: backend);
      addTearDown(env.dispose);
      final chat = await _openChatSession(env);
      addTearDown(chat.dispose);
      final sessionId = chat.currentSessionId!;
      final previousBefore = backend.previousCalls;

      // 重启失败（即使错误码是协议不兼容/运行时不可用这种冷启动可回退类型）。
      env.state.startError = (version) => AgentHostException(
        AgentHostErrorCode.protocolIncompatible,
        'restart failed on $version',
      );
      final error = await chat.applyModelConfig(
        const AgentModelConfig(model: 'deepseek-chat'),
      );
      expect(error, contains('已保存配置，但重启内嵌 Agent 失败'));
      expect(chat.errorText, contains('已保存配置，但重启内嵌 Agent 失败'));
      // 重启真正失败：恢复原配置，不假成功。
      expect(
        env.configStore.config.model.model,
        AgentModelConfig.defaultModel,
      );
      // 不走旧版本回退、不标记失败/抑制、不切换默认版本。
      expect(backend.rollbackCalls, 0);
      expect(backend.previousCalls, previousBefore);
      expect(
        env.storage.snapshot[_suppressedKey] ?? '',
        isNot(contains('1.9.0')),
      );
      expect(env.agent.currentRuntimeVersion, '1.9.0');
      expect(env.agent.runtimeUpdateMessage ?? '', isNot(contains('回退到上一版本')));
      // 宿主已停止，旧界面不能发送。
      expect(env.agent.embeddedHostState, isNot(AgentHostState.ready));
      expect(chat.sessionUnbound, isTrue);
      expect(chat.sendDisabledReason, isNotNull);
      expect(await chat.sendMessage('不该发出去'), isFalse);

      // 恢复启动成功：重新绑定原会话并释放切换锁，之后可继续发送。
      env.state.startError = null;
      await env.agent.retryEmbedded();
      expect(env.agent.embeddedError, isNull);
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      // 初始宿主 + 失败重启创建的内部宿主 + 重试成功创建的内部宿主。
      expect(env.state.inners, hasLength(3));
      expect(env.state.inner!.configs.single.runtime.version, '1.9.0');
      expect(chat.runtimeSwapLocked, isFalse);
      expect(chat.sessionUnbound, isFalse);
      expect(chat.currentSessionId, sessionId);
      expect(chat.sendDisabledReason, isNull);
      expect(await chat.sendMessage('恢复后继续'), isTrue);
      expect(env.state.inner!.prompts.single.sessionId, sessionId);
    });

    test('冷启动普通失败（超时）不降级也不抑制版本', () async {
      final backend = _ReviewBackend(
        current: _rt('1.9.0'),
        previousRuntime: _rt('1.8.0'),
      );
      final env = await _buildEnv(
        backend: backend,
        startError: (version) =>
            AgentHostException(AgentHostErrorCode.rpcTimeout, 'timeout'),
      );
      addTearDown(env.dispose);

      expect(env.agent.embeddedHostState, isNot(AgentHostState.ready));
      expect(env.agent.embeddedError, isNotNull);
      expect(backend.rollbackCalls, 0);
      expect(env.agent.runtimeUpdateMessage ?? '', isNot(contains('回退')));
      expect(env.storage.snapshot[_suppressedKey] ?? '', isEmpty);
      expect(env.state.inners, hasLength(1));

      // 恢复后重试成功，不留下抑制。
      env.state.startError = null;
      await env.agent.retryEmbedded();
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(env.agent.embeddedError, isNull);
      expect(env.agent.currentRuntimeVersion, '1.9.0');
      expect(env.storage.snapshot[_suppressedKey] ?? '', isNot(contains('1.9.0')));
    });

    test('冷启动明确当前版本故障才 previous 回退并抑制自动重试', () async {
      final backend = _ReviewBackend(
        current: _rt('2.0.0'),
        previousRuntime: _rt('1.9.0'),
      );
      final env = await _buildEnv(
        backend: backend,
        startError: (version) => version == '2.0.0'
            ? AgentHostException(AgentHostErrorCode.runtimeUnavailable, 'bad runtime')
            : null,
      );
      addTearDown(env.dispose);

      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(backend.rollbackCalls, 1);
      expect(env.agent.currentRuntimeVersion, '1.9.0');
      expect(env.state.inner!.configs.single.runtime.version, '1.9.0');
      expect(env.agent.runtimeUpdateMessage, contains('已回退到上一版本 1.9.0'));
      expect(env.agent.runtimeUpdateMessage, contains('自动模式不会重试该版本'));
      final suppressed =
          jsonDecode(env.storage.snapshot[_suppressedKey]!) as Map;
      expect(suppressed['2.0.0'], 'failed');
    });
  });

  group('激活与恢复失败', () {
    test('activate 应答丢失（无法确认）不抑制不恢复；重试同步后恢复并重新绑定', () async {
      final backend = _ReviewBackend(current: _rt('1.9.0'))
        ..release = _release('2.0.0');
      final env = await _buildEnv(backend: backend);
      addTearDown(env.dispose);
      await env.agent.checkRuntimeUpdate();
      expect(env.agent.runtimeUpdateAvailable, isTrue);
      final chat = await _openChatSession(env);
      addTearDown(chat.dispose);
      final sessionId = chat.currentSessionId!;

      backend.activateError = RuntimeStateUnconfirmedException('activate ack lost');
      await env.agent.applyRuntimeUpdate();

      expect(env.agent.runtimeStateUnconfirmed, isTrue);
      expect(env.agent.currentRuntimeVersion, isNull);
      expect(env.agent.runtimeUpdateMessage, contains('无法确认运行时切换状态，请重新连接后重试'));
      expect(env.agent.runtimeUpdateMessage, isNot(contains('已恢复')));
      expect(env.storage.snapshot[_suppressedKey] ?? '', isNot(contains('2.0.0')));
      expect(env.agent.runtimeRollbackAvailable, isFalse);
      // 无法确认时不反向切换、不标记失败。
      expect(backend.rollbackCalls, 0);
      // 旧会话在新宿主上未打开：禁发。
      expect(chat.sessionUnbound, isTrue);
      expect(await chat.sendMessage('不该发出去'), isFalse);

      // 无法确认期间：检查/回退都被拒绝且不访问网络/后端。
      final checkBefore = backend.checkCalls;
      await env.agent.checkRuntimeUpdate();
      expect(env.agent.runtimeUpdateMessage, contains('无法确认当前运行时状态'));
      expect(backend.checkCalls, checkBefore);
      await env.agent.rollbackRuntimeUpdate();
      expect(env.agent.runtimeUpdateMessage, contains('无法确认当前运行时状态'));
      expect(backend.rollbackCalls, 0);

      // 重新连接（重新查询到实际宿主已是 2.0.0）并重试：同步当前版本并恢复会话。
      backend.activateError = null;
      backend.current = _rt('2.0.0');
      await env.agent.retryEmbedded();
      expect(env.agent.runtimeStateUnconfirmed, isFalse);
      expect(env.agent.embeddedError, isNull);
      expect(env.agent.currentRuntimeVersion, '2.0.0');
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(chat.sessionUnbound, isFalse);
      expect(chat.currentSessionId, sessionId);
      expect(await chat.sendMessage('同步后继续'), isTrue);
      expect(env.state.inner!.prompts.single.sessionId, sessionId);
    });

    test('activate 失败且旧宿主恢复失败：不声称已恢复、置错误可重试并保持禁发', () async {
      final backend = _ReviewBackend(current: _rt('1.9.0'))
        ..release = _release('2.0.0');
      final env = await _buildEnv(backend: backend);
      addTearDown(env.dispose);
      await env.agent.checkRuntimeUpdate();
      final chat = await _openChatSession(env);
      addTearDown(chat.dispose);

      env.state.startError = (version) => version == '1.9.0'
          ? AgentHostException(AgentHostErrorCode.runtimeUnavailable, 'old start failed')
          : null;
      backend.activateError = AgentHostException(
        AgentHostErrorCode.unknown,
        'activate failed',
      );
      await env.agent.applyRuntimeUpdate();

      expect(env.agent.runtimeUpdateMessage, contains('恢复当前版本也失败'));
      expect(env.agent.runtimeUpdateMessage, isNot(contains('已恢复')));
      expect(env.agent.embeddedError, isNotNull);
      expect(env.agent.embeddedHostState, isNot(AgentHostState.ready));
      expect(chat.sessionUnbound, isTrue);
      expect(await chat.sendMessage('不该发出去'), isFalse);
      expect(env.storage.snapshot[_suppressedKey] ?? '', contains('2.0.0'));

      // 修复后重试启动：恢复宿主并重新绑定原会话。
      env.state.startError = null;
      await env.agent.retryEmbedded();
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(env.agent.embeddedError, isNull);
      expect(chat.sessionUnbound, isFalse);
      expect(await chat.sendMessage('重试后继续'), isTrue);
    });

    test('旧宿主恢复成功但会话丢失：如实提示本地历史可见并禁发', () async {
      final backend = _ReviewBackend(current: _rt('1.9.0'))
        ..release = _release('2.0.0');
      final env = await _buildEnv(backend: backend);
      addTearDown(env.dispose);
      await env.agent.checkRuntimeUpdate();
      final chat = await _openChatSession(env);
      addTearDown(chat.dispose);
      final sessionId = chat.currentSessionId!;

      env.state.failOpenSession = true;
      backend.activateError = AgentHostException(
        AgentHostErrorCode.unknown,
        'activate failed',
      );
      await env.agent.applyRuntimeUpdate();

      expect(env.agent.runtimeUpdateMessage, contains('已恢复当前版本，但原会话未能恢复'));
      expect(env.agent.runtimeUpdateMessage, contains('本地历史仍可查看'));
      expect(env.agent.embeddedError, isNull);
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(chat.sessionUnbound, isTrue);
      expect(chat.currentSessionId, sessionId);
      expect(chat.infoNotice, contains('本地历史仍可查看'));
      expect(await chat.sendMessage('不该发出去'), isFalse);

      // 宿主可用：重新打开会话（模拟用户点选）后恢复发送。
      env.state.failOpenSession = false;
      await chat.openSession(sessionId);
      expect(chat.sessionUnbound, isFalse);
      expect(await chat.sendMessage('重新打开后继续'), isTrue);
    });

    test('旧宿主恢复但会话上下文已丢失：不声称恢复原会话，提示历史仍可查看需新建', () async {
      final backend = _ReviewBackend(current: _rt('1.9.0'))
        ..release = _release('2.0.0');
      final env = await _buildEnv(backend: backend);
      addTearDown(env.dispose);
      await env.agent.checkRuntimeUpdate();
      final chat = await _openChatSession(env);
      addTearDown(chat.dispose);
      final sessionId = chat.currentSessionId!;

      env.state.openSessionLost = true;
      backend.activateError = AgentHostException(
        AgentHostErrorCode.unknown,
        'activate failed',
      );
      await env.agent.applyRuntimeUpdate();

      expect(env.agent.runtimeUpdateMessage, contains('已恢复当前版本，但原会话未能恢复'));
      expect(env.agent.runtimeUpdateMessage, contains('本地历史仍可查看'));
      expect(env.agent.runtimeUpdateMessage, contains('请新建会话继续'));
      expect(env.agent.runtimeUpdateMessage, isNot(contains('已恢复当前版本和原会话')));
      expect(env.agent.embeddedError, isNull);
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(chat.sessionUnbound, isFalse);
      expect(chat.contextLost, isTrue);
      expect(chat.contextLostNotice, contains('本地聊天记录仍可查看'));
      expect(chat.currentSessionId, sessionId);
      expect(chat.sendDisabledReason, contains('请新建会话继续'));
      expect(await chat.sendMessage('不该发出去'), isFalse);
    });

    test('旧宿主恢复时无法确认：不抑制、不声称恢复，提示重新连接', () async {
      final backend = _ReviewBackend(current: _rt('1.9.0'))
        ..release = _release('2.0.0');
      final env = await _buildEnv(backend: backend);
      addTearDown(env.dispose);
      await env.agent.checkRuntimeUpdate();
      final chat = await _openChatSession(env);
      addTearDown(chat.dispose);

      env.state.startError = (version) => version == '1.9.0'
          ? RuntimeStateUnconfirmedException('old restore ack lost')
          : null;
      backend.activateError = AgentHostException(
        AgentHostErrorCode.unknown,
        'activate failed',
      );
      await env.agent.applyRuntimeUpdate();

      expect(env.agent.runtimeStateUnconfirmed, isTrue);
      expect(env.agent.runtimeUpdateMessage, contains('无法确认运行时状态，请重新连接后重试'));
      expect(env.agent.runtimeUpdateMessage, isNot(contains('已恢复')));
      expect(env.storage.snapshot[_suppressedKey] ?? '', isNot(contains('2.0.0')));
      expect(chat.sessionUnbound, isTrue);
      expect(await chat.sendMessage('不该发出去'), isFalse);
    });
  });

  group('Web 活跃会话保护', () {
    test('Web 宿主就绪：升级/回退/自动更新被明确提示阻断且不重启宿主，纯查询仍可运行', () async {
      final backend = _ReviewBackend(current: _rt('1.9.0'))
        ..release = _release('2.0.0')
        ..previousRuntime = _rt('1.8.0');
      final env = await _buildEnv(backend: backend, webReady: true);
      addTearDown(env.dispose);

      expect(env.agent.embeddedWebUri, isNotNull);
      expect(env.agent.embeddedHostState, AgentHostState.ready);

      // 不涉及状态写入的查询（检查更新）仍可运行。
      await env.agent.checkRuntimeUpdate();
      expect(env.agent.runtimeUpdateAvailable, isTrue);
      expect(env.agent.availableRuntimeVersion, '2.0.0');

      // 手动升级：明确非敏感提示，不下载/不激活/不重启宿主。
      await env.agent.applyRuntimeUpdate();
      expect(env.agent.runtimeUpdateMessage, '请先关闭AI助手/内嵌模式后再更新');
      expect(env.agent.runtimeUpdateMessage, isNot(contains('127.0.0.1')));
      expect(backend.stageCalls, 0);
      expect(backend.activateCalls, 0);
      expect(env.state.inners, hasLength(1));
      expect(env.state.inner!.calls.where((c) => c == 'close'), isEmpty);
      expect(env.agent.embeddedHostState, AgentHostState.ready);
      expect(env.agent.currentRuntimeVersion, '1.9.0');

      // 回退：同样阻断，不查询可回退版本、不切换。
      final previousCalls = backend.previousCalls;
      final rollbackCalls = backend.rollbackCalls;
      await env.agent.rollbackRuntimeUpdate();
      expect(env.agent.runtimeUpdateMessage, '请先关闭AI助手/内嵌模式后再更新');
      expect(backend.previousCalls, previousCalls);
      expect(backend.rollbackCalls, rollbackCalls);
      expect(env.state.inners, hasLength(1));
      expect(env.agent.currentRuntimeVersion, '1.9.0');

      // 自动策略：后台自动更新同样被阻断，不打断 Web 会话。
      await env.agent.setRuntimeUpdatePolicy(RuntimeUpdatePolicy.automatic);
      await settleHostEvents(10);
      expect(env.agent.runtimeUpdateMessage, '请先关闭AI助手/内嵌模式后再更新');
      expect(backend.stageCalls, 0);
      expect(backend.activateCalls, 0);
      expect(env.state.inners, hasLength(1));
      expect(env.agent.embeddedHostState, AgentHostState.ready);
    });

    test('Web 不活跃（非 Web 宿主）：升级仍走原流程并重启宿主', () async {
      final backend = _ReviewBackend(current: _rt('1.9.0'))
        ..release = _release('2.0.0');
      final env = await _buildEnv(backend: backend);
      addTearDown(env.dispose);

      expect(env.agent.embeddedWebUri, isNull);
      await env.agent.checkRuntimeUpdate();
      await env.agent.applyRuntimeUpdate();
      expect(env.agent.runtimeUpdateMessage, contains('已更新到运行时 2.0.0'));
      expect(backend.stageCalls, 1);
      expect(backend.activateCalls, 1);
      expect(env.state.inners, hasLength(2));
    });
  });
}
