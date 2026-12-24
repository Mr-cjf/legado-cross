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
}
