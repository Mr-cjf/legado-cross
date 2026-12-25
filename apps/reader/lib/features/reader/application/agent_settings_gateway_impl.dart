import '../../../services/agent_host/agent_host.dart';
import 'agent_chat_controller.dart';

/// [AgentSettingsGateway] 的文件化实现：模型配置走 [AgentHostConfigStore]，
/// API Key 走独立的 [ModelCredentialsStore]（明文凭据与配置分离）。
class AgentSettingsGatewayImpl implements AgentSettingsGateway {
  AgentSettingsGatewayImpl({
    required this.configStore,
    required this.credentialsStore,
  });

  final AgentHostConfigStore configStore;
  final ModelCredentialsStore credentialsStore;

  @override
  Future<AgentHostConfig> loadHostConfig() => configStore.read();

  @override
  Future<void> saveHostConfig(AgentHostConfig config) async {
    config.validate();
    await configStore.write(config);
  }

  @override
  Future<AgentModelConfig> loadConfig() async => (await loadHostConfig()).model;

  @override
  Future<void> saveConfig(AgentModelConfig config) async {
    config.validate();
    final current = await loadHostConfig();
    final profiles = <AgentModelProfile>[
      for (final profile in current.modelProfiles)
        if (profile.id == current.activeId)
          AgentModelProfile(id: profile.id, name: profile.name, model: config)
        else
          profile,
    ];
    final next = current.copyWith(modelProfiles: profiles);
    await saveHostConfig(next);
  }

  @override
  Future<bool> hasApiKey(String credentialRef) async =>
      await credentialsStore.read(credentialRef) != null;

  @override
  Future<void> saveApiKey(String credentialRef, String value) =>
      credentialsStore.write(credentialRef, value);

  @override
  Future<void> clearApiKey(String credentialRef) =>
      credentialsStore.delete(credentialRef);

  @override
  Future<AgentSettingsSnapshot> snapshotHostConfig({
    required Set<String> credentialRefs,
  }) async {
    final previousConfig = await configStore.read();
    final previousKeys = <String, String?>{};
    for (final ref in credentialRefs) {
      previousKeys[ref] = (await credentialsStore.read(ref))?.value;
    }
    return _GatewaySettingsSnapshot(
      configStore: configStore,
      credentialsStore: credentialsStore,
      previousConfig: previousConfig,
      previousKeys: previousKeys,
    );
  }
}

/// 存储层快照：保存变更前的配置与目标凭据值（仅在网关内部持有）。
class _GatewaySettingsSnapshot implements AgentSettingsSnapshot {
  _GatewaySettingsSnapshot({
    required this.configStore,
    required this.credentialsStore,
    required this.previousConfig,
    required this.previousKeys,
  });

  final AgentHostConfigStore configStore;
  final ModelCredentialsStore credentialsStore;
  final AgentHostConfig previousConfig;

  /// 值为 null 表示该凭据在变更前不存在，恢复时需删除。
  final Map<String, String?> previousKeys;

  bool _restored = false;

  @override
  Future<void> restore() async {
    if (_restored) return;
    _restored = true;
    Object? failure;
    try {
      await configStore.write(previousConfig);
    } catch (error) {
      failure ??= error;
    }
    for (final entry in previousKeys.entries) {
      try {
        final value = entry.value;
        if (value == null) {
          await credentialsStore.delete(entry.key);
        } else {
          await credentialsStore.write(entry.key, value);
        }
      } catch (error) {
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
  }

  @override
  void dispose() {
    previousKeys.clear();
  }
}
