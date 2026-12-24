/// 模型档案 API Key 跨 app 重开隔离回归。
/// 仅用自造无效占位串；不联网、不启动真实模型/ADB/应用/DSH、不读环境密钥。
/// 失败断言只比较布尔结果，不回显凭据。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/app/embedded_agent_host.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/application/agent_settings_gateway_impl.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/file_agent_host_config_store.dart';
import 'package:legado_cross/services/agent_host/file_agent_session_store.dart';
import 'package:legado_cross/services/agent_host/file_model_credentials_store.dart';
import 'package:legado_cross/services/debug_ws/debug_ws.dart';
import 'package:legado_cross/services/mcp/mcp.dart';

import '../../services/mcp/mcp_test_support.dart';
import 'agent_chat_test_support.dart';

const String _keyA = 'placeholder-invalid-old-a-0000';
const String _keyB = 'placeholder-invalid-b-1111';
const String _modelA = AgentModelConfig.defaultModel;
const String _modelB = 'placeholder-model-b';

FileAgentHostConfigStore _configStore(AgentHostLayout l) =>
    FileAgentHostConfigStore(
      store: AtomicJsonStore(l.configFile),
      legacyStore: AtomicJsonStore(l.legacyConfigFile),
    );

FileModelCredentialsStore _credStore(AgentHostLayout l) =>
    FileModelCredentialsStore(store: AtomicJsonStore(l.modelCredentialsFile));

typedef _Chat = ({AgentChatController ctrl, Future<void> Function() close});

/// 打开一次“聊天设置 app”，每次使用全新的真实文件存储。
Future<_Chat> _openChat(AgentHostLayout l) async {
  final cfg = _configStore(l);
  final cred = _credStore(l);
  final ctrl = AgentChatController(
    host: FakeAgentHost(),
    store: FakeAgentSessionStore(),
    gateway: AgentSettingsGatewayImpl(configStore: cfg, credentialsStore: cred),
    onModelConfigSaved: () async {},
  );
  var closed = false;
  return (
    ctrl: ctrl,
    close: () async {
      if (closed) return;
      closed = true;
      ctrl.dispose();
      await cfg.close();
      await cred.close();
    },
  );
}

Future<void> _withChat(
  AgentHostLayout l,
  Future<void> Function(AgentChatController c) body,
) async {
  final app = await _openChat(l);
  try {
    await body(app.ctrl);
  } finally {
    await app.close();
  }
}

/// 同名 B 档案：provider/model/name 与旧 B 一致，仅 id 不同。
AgentModelProfile _profileB(String id) => AgentModelProfile(
  id: id,
  model: const AgentModelConfig(model: _modelB),
);

/// 对应对话框新增档案：默认 provider、另一 model、空 Key。
Future<void> _addBWithEmptyKey(
  AgentChatController c, {
  String id = 'profile-1',
}) async {
  final config = await c.loadHostConfigStrict();
  final b = _profileB(id);
  final error = await c.applyHostConfig(
    config.copyWith(
      modelProfiles: <AgentModelProfile>[...config.modelProfiles, b],
    ),
    apiKeyCredentialRef: b.credentialStorageRef,
    editedProfileId: b.id,
  );
  expect(error, isNull, reason: '新增空 Key 档案 B 应成功');
}

/// 读取模型凭据文件中某存储标识的值（不存在返回 null）。
Future<String?> _storedKey(AgentHostLayout l, String storageRef) async {
  final cred = _credStore(l);
  try {
    return (await cred.read(storageRef))?.value;
  } finally {
    await cred.close();
  }
}

Future<void> _setActive(AgentChatController c, String id) async {
  final config = await c.loadHostConfigStrict();
  final error = await c.applyHostConfig(config.copyWith(activeId: id));
  expect(error, isNull, reason: '切换当前档案应成功');
}

/// 对应编辑当前档案填 Key：使用当前档案自身的 credentialRef。
Future<void> _saveCurrentKey(AgentChatController c, String key) async {
  final config = await c.loadHostConfigStrict();
  final error = await c.applyHostConfig(
    config,
    newApiKey: key,
    apiKeyCredentialRef: config.activeProfile.credentialStorageRef,
  );
  expect(error, isNull, reason: '保存当前档案 Key 应成功');
}

Future<void> _deleteProfile(AgentChatController c, String id) async {
  final config = await c.loadHostConfigStrict();
  final error = await c.applyHostConfig(
    config.copyWith(
      modelProfiles: config.modelProfiles
          .where((p) => p.id != id)
          .toList(growable: false),
    ),
  );
  expect(error, isNull, reason: '删除非当前档案应成功');
}

/// 一次 embedded 启动：真实文件存储 + fake host，返回实际启动配置。
Future<ResolvedAgentLaunchConfig> _readStartup(
  AgentHostLayout l,
  McpDraftTestHarness harness,
  AgentCredentialsStore tokens,
  InMemoryReaderStorage storage,
  AgentRuntimeManifest manifest,
) async {
  final cfg = _configStore(l);
  final cred = _credStore(l);
  final sessions = FileAgentSessionStore(layout: l);
  final inner = _CapturingInnerHost();
  final embedded = EmbeddedAgentHost(hostFactory: () => inner);
  final ctrl = AgentIntegrationController(
    host: _ControlHost(),
    credentials: tokens,
    draftService: harness.draftService,
    repository: harness.repository,
    storage: storage,
    embeddedAgentHost: embedded,
    runtimeManifest: manifest,
    runtimeLocator: _Locator(),
    runtimeInstaller: _Installer(),
    agentHostConfigStore: cfg,
    modelCredentialsStore: cred,
    agentSessionStore: sessions,
    agentHostLayout: l,
    operatingSystem: 'windows',
  );
  await ctrl.init();
  await ctrl.setMode(AgentMode.embedded);
  expect(ctrl.embeddedError, isNull, reason: 'embedded 启动不应报错');
  expect(inner.configs, hasLength(1), reason: '应捕获到一次启动配置');
  final launch = inner.configs.single;
  ctrl.dispose();
  await embedded.close();
  await inner.disposeStream();
  await cfg.close();
  await cred.close();
  await sessions.close();
  return launch;
}

/// 断言只输出布尔结果，避免失败信息回显任何凭据。
void _expectNoSecret(ResolvedAgentLaunchConfig launch, List<String> forbidden) {
  final rendered = launch.toString();
  expect(
    forbidden.contains(launch.apiKey),
    isFalse,
    reason: '启动配置不得沿用旧凭据（model=${launch.model.model}）',
  );
  expect(
    launch.environment.values.any(forbidden.contains),
    isFalse,
    reason: '启动环境不得携带旧凭据（model=${launch.model.model}）',
  );
  expect(
    forbidden.any(rendered.contains),
    isFalse,
    reason: '启动配置文本不得泄漏旧凭据（model=${launch.model.model}）',
  );
  if (launch.apiKey != null) {
    expect(
      rendered.contains(launch.apiKey!),
      isFalse,
      reason: '启动配置文本不应包含 apiKey 明文',
    );
  }
}

void _expectOwnKey(ResolvedAgentLaunchConfig launch, String expected) => expect(
  launch.apiKey == expected,
  isTrue,
  reason: '当前档案应读取自己的 Key（model=${launch.model.model}）',
);

void main() {
  late Directory dir;
  late AgentHostLayout layout;
  late McpDraftTestHarness harness;
  late AgentCredentialsStore tokens;
  late InMemoryReaderStorage storage;
  late AgentRuntimeManifest manifest;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('profile_key_reopen_');
    layout = AgentHostLayout(dir.path);
    harness = await buildMcpDraftTestServices(
      routes: mcpVerifyRoutes(),
      rules: mcpVerifyRules(),
    );
    tokens = await AgentCredentialsStore.open(
      AtomicJsonStore(
        '${harness.directory.path}${Platform.pathSeparator}tokens.v1.json',
      ),
    );
    storage = InMemoryReaderStorage();
    manifest = AgentRuntimeManifest.parse(
      File('assets/dsh/runtime-manifest.json').readAsStringSync(),
    );
  });

  test('真实文件存储跨 app 重开：空 Key 档案不继承旧 Key，删除重建不复用旧 Key', () async {
    addTearDown(() async {
      await harness.dispose();
      await tokens.close();
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    Future<ResolvedAgentLaunchConfig> start() =>
        _readStartup(layout, harness, tokens, storage, manifest);

    // A = 旧默认配置，保留自己的 Key。
    await _withChat(layout, (c) async {
      final err = await c.applyHostConfig(
        AgentHostConfig.defaults(),
        newApiKey: _keyA,
      );
      expect(err, isNull, reason: '初始化默认档案 A 应成功');
    });

    // app #1：A 当前，新增 B（同 provider 不同 model、空 Key）并设为当前。
    await _withChat(layout, (c) async {
      await _addBWithEmptyKey(c);
      await _setActive(c, 'profile-1');
      final config = await c.loadHostConfigStrict();
      expect(config.activeId, 'profile-1');
      expect(
        config.activeProfile.model.provider,
        AgentModelConfig.defaultProvider,
      );
      expect(config.activeProfile.model.model, _modelB);
    });

    // app #2 重开：B 无 Key，启动配置不得取得 A 的 Key。
    final launchBEmpty = await start();
    expect(launchBEmpty.model.model, _modelB);
    _expectNoSecret(launchBEmpty, <String>[_keyA, _keyB]);

    // 为 B 保存独立 Key 并切回 A；重开后 A 仍只取自己的 Key。
    await _withChat(layout, (c) async {
      await _saveCurrentKey(c, _keyB);
      await _setActive(c, AgentHostConfig.defaultProfileId);
    });
    final launchA = await start();
    expect(launchA.model.model, _modelA);
    _expectOwnKey(launchA, _keyA);
    _expectNoSecret(launchA, <String>[_keyB]);

    // B 设为当前重开：取回自己的 Key，不夹带 A 的 Key。
    await _withChat(layout, (c) => _setActive(c, 'profile-1'));
    final launchB = await start();
    expect(launchB.model.model, _modelB);
    _expectOwnKey(launchB, _keyB);
    _expectNoSecret(launchB, <String>[_keyA]);

    // 删除非当前 B（删除档案不会清除旧 Key 记录）。
    await _withChat(layout, (c) async {
      await _setActive(c, AgentHostConfig.defaultProfileId);
      await _deleteProfile(c, 'profile-1');
      final afterDelete = await c.loadHostConfigStrict();
      expect(afterDelete.modelProfiles.map((p) => p.id), <String>[
        AgentHostConfig.defaultProfileId,
      ]);
      // 复用旧编号 profile-1 重建空 Key 同名档案必须被拒绝，不能静默复用旧 Key。
      final before = await c.loadHostConfigStrict();
      final reuseOldId = _profileB('profile-1');
      final rejected = await c.applyHostConfig(
        before.copyWith(
          modelProfiles: <AgentModelProfile>[
            ...before.modelProfiles,
            reuseOldId,
          ],
        ),
        apiKeyCredentialRef: reuseOldId.credentialStorageRef,
        editedProfileId: reuseOldId.id,
      );
      expect(rejected, isNotNull, reason: '旧 Key 仍保留时重建同名空 Key 档案应被拒绝');

      // 旧 B 的 Key 记录仍保留时，按控制器契约用全新唯一标识 profile-2 重建同名 B
      // （provider/model/name 与旧 B 一致）：直接空 Key 保存应成功。
      const oldB = AgentModelProfile(
        id: 'profile-1',
        model: AgentModelConfig(model: _modelB),
      );
      final freshB = _profileB('profile-2');
      expect(freshB.id == oldB.id, isFalse);
      expect(freshB.model.provider == oldB.model.provider, isTrue);
      expect(freshB.model.model == oldB.model.model, isTrue);
      expect(freshB.name == oldB.name, isTrue);
      await _addBWithEmptyKey(c, id: 'profile-2');
      await _setActive(c, 'profile-2');
      final config = await c.loadHostConfigStrict();
      expect(config.activeId, 'profile-2');
      expect(config.modelProfiles.map((p) => p.id), <String>[
        AgentHostConfig.defaultProfileId,
        'profile-2',
      ]);
      expect(config.activeProfile.model.provider, oldB.model.provider);
      expect(config.activeProfile.model.model, oldB.model.model);
      expect(config.activeProfile.name, oldB.name);
    });

    // 重建 controller/磁盘重开：新 B 是空 Key，不得取得旧 B 或 A 的 Key；
    // 同时持久层旧 B（profile-1）的 Key 记录仍保留，新 B（profile-2）未写入 Key。
    final launchFreshB = await start();
    expect(launchFreshB.model.model, _modelB);
    _expectNoSecret(launchFreshB, <String>[_keyA, _keyB]);
    final oldBStored = await _storedKey(
      layout,
      _profileB('profile-1').credentialStorageRef,
    );
    expect(oldBStored == _keyB, isTrue, reason: '删除与重建不应清除旧 B 的 Key 记录');
    final freshBStored = await _storedKey(
      layout,
      _profileB('profile-2').credentialStorageRef,
    );
    expect(freshBStored, isNull, reason: '新 B 的存储标识不应有 Key');

    // 切回 A 重开：A 仍只取得自己的 Key，原 B 记录保留且不串用。
    await _withChat(
      layout,
      (c) => _setActive(c, AgentHostConfig.defaultProfileId),
    );
    final launchAAgain = await start();
    expect(launchAAgain.model.model, _modelA);
    _expectOwnKey(launchAAgain, _keyA);
    _expectNoSecret(launchAAgain, <String>[_keyB]);
    final aStored = await _storedKey(
      layout,
      AgentHostConfig.defaults().activeProfile.credentialStorageRef,
    );
    expect(aStored == _keyA, isTrue, reason: 'A 的 Key 记录应保持为原值');

    // 保留清除旧 Key 后的重建流程：切回 A 后删除非当前 profile-2，
    // 按提示先清除原 API Key，再用旧编号 profile-1 重建空 Key 档案应成功。
    await _withChat(layout, (c) async {
      await _deleteProfile(c, 'profile-2');
      final cleared = await c.clearApiKey(
        _profileB('profile-1').credentialStorageRef,
      );
      expect(cleared, isNull, reason: '清除旧 API Key 应成功');
      await _addBWithEmptyKey(c);
      await _setActive(c, 'profile-1');
      final config = await c.loadHostConfigStrict();
      expect(config.activeId, 'profile-1');
      expect(config.activeProfile.model.model, _modelB);
    });
    final launchRebuilt = await start();
    expect(launchRebuilt.model.model, _modelB);
    _expectNoSecret(launchRebuilt, <String>[_keyA, _keyB]);
  });
}

class _ControlHost implements AgentHostControl {
  @override
  bool mcpRunning = false;
  @override
  bool debugWsRunning = false;
  @override
  Object? mcpError;
  @override
  Object? debugWsError;
  @override
  McpServerConfig mcpConfig = const McpServerConfig(token: 'placeholder-mcp');
  @override
  DebugWsConfig debugWsConfig = const DebugWsConfig(
    accessToken: 'placeholder-ws',
    tokenRequired: true,
  );
  @override
  int get mcpPort => 43210;
  @override
  String get mcpEndpoint => 'http://127.0.0.1:$mcpPort${mcpConfig.path}';
  @override
  String get debugWsEndpoint =>
      'ws://${debugWsConfig.host}:${debugWsConfig.port}';
  @override
  Future<void> start() async {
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
  }) {
    if (mcpConfig != null) this.mcpConfig = mcpConfig;
    if (debugWsConfig != null) this.debugWsConfig = debugWsConfig;
  }
}

/// 复用共享 FakeAgentHost，仅补充对嵌入启动配置的捕获。
class _CapturingInnerHost extends FakeAgentHost {
  final List<ResolvedAgentLaunchConfig> configs = <ResolvedAgentLaunchConfig>[];

  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) async {
    configs.add(config);
    return _fakeStartInfo();
  }
}

const ResolvedRuntime _runtime = ResolvedRuntime(
  source: AgentRuntimeSource.downloaded,
  platform: 'win',
  arch: 'x64',
  executablePath: r'C:\fake\runtime\dsh.exe',
  version: '0.3.0',
  verification: AgentRuntimeVerification.verified,
);

class _Locator implements AgentRuntimeLocator {
  @override
  Future<ResolvedRuntime?> locate() async => _runtime;
}

class _Installer implements AgentRuntimeInstaller {
  @override
  Future<ResolvedRuntime?> findInstalled(AgentRuntimeManifest manifest) async =>
      null;
  @override
  Future<void> install(
    AgentRuntimeManifest manifest, {
    void Function(AgentRuntimeInstallProgress progress)? onProgress,
  }) async {}
}

HostStartInfo _fakeStartInfo() => HostStartInfo(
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
