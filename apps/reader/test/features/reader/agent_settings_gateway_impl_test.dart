import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/features/reader/application/agent_settings_gateway_impl.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/file_agent_host_config_store.dart';
import 'package:legado_cross/services/agent_host/file_model_credentials_store.dart';

void main() {
  late Directory tempDir;
  late FileAgentHostConfigStore configStore;
  late FileModelCredentialsStore credentialsStore;
  late AgentSettingsGatewayImpl gateway;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_settings_gateway_');
    final sep = Platform.pathSeparator;
    configStore = FileAgentHostConfigStore(
      store: AtomicJsonStore('${tempDir.path}${sep}config.v2.json'),
      legacyStore: AtomicJsonStore('${tempDir.path}${sep}config.v1.json'),
    );
    credentialsStore = FileModelCredentialsStore(
      store: AtomicJsonStore('${tempDir.path}${sep}model-credentials.v1.json'),
    );
    gateway = AgentSettingsGatewayImpl(
      configStore: configStore,
      credentialsStore: credentialsStore,
    );
  });

  tearDown(() async {
    await credentialsStore.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('真实存储：各档案 Key 隔离，新模型不读取默认或其它模型 Key', () async {
    const profiles = [
      AgentModelProfile(id: 'default', model: AgentModelConfig()),
      AgentModelProfile(
        id: 'profile-1',
        name: '第二个',
        model: AgentModelConfig(model: 'deepseek-v4-pro'),
      ),
      AgentModelProfile(
        id: 'profile-2',
        name: '第三方',
        model: AgentModelConfig(provider: 'openrouter', model: 'x/y'),
      ),
    ];
    final config = AgentHostConfig(
      modelProfiles: profiles,
      activeId: 'profile-1',
    );
    await gateway.saveHostConfig(config);
    await gateway.saveApiKey('DEEPSEEK_API_KEY', 'sk-default-env');
    await gateway.saveApiKey(profiles[1].credentialStorageRef, 'sk-profile-1');
    await gateway.saveApiKey(profiles[2].credentialStorageRef, 'sk-profile-2');

    expect(await gateway.hasApiKey('DEEPSEEK_API_KEY'), isTrue);
    expect(await gateway.hasApiKey(profiles[1].credentialStorageRef), isTrue);
    expect(
      (await credentialsStore.read(profiles[2].credentialStorageRef))!.value,
      'sk-profile-2',
    );

    // 新模型（无 Key）不显示已有 Key。
    final fresh = AgentHostConfig(
      modelProfiles: const [
        ...profiles,
        AgentModelProfile(
          id: 'profile-3',
          name: '新模型',
          model: AgentModelConfig(model: 'deepseek-v4-pro'),
        ),
      ],
      activeId: 'profile-1',
    );
    await gateway.saveHostConfig(fresh);
    final freshProfile = fresh.modelProfiles[3];
    expect(await gateway.hasApiKey(freshProfile.credentialStorageRef), isFalse);
    expect(freshProfile.credentialStorageRef, isNot('DEEPSEEK_API_KEY'));
    // 旧 Key 不受影响。
    expect(
      (await credentialsStore.read('DEEPSEEK_API_KEY'))!.value,
      'sk-default-env',
    );
    expect(
      (await credentialsStore.read(profiles[1].credentialStorageRef))!.value,
      'sk-profile-1',
    );
  });

  test('真实存储：快照恢复配置与已存在/原本不存在的 Key', () async {
    final original = AgentHostConfig(
      modelProfiles: const [
        AgentModelProfile(id: 'default', model: AgentModelConfig()),
        AgentModelProfile(
          id: 'profile-1',
          model: AgentModelConfig(provider: 'openrouter', model: 'old/model'),
        ),
      ],
      activeId: 'profile-1',
    );
    await gateway.saveHostConfig(original);
    final existingRef = original.activeProfile.credentialStorageRef;
    await gateway.saveApiKey(existingRef, 'sk-original');
    const absentRef = 'PROFILE_ABSENT_REF';

    final snapshot = await gateway.snapshotHostConfig(
      credentialRefs: {'DEEPSEEK_API_KEY', absentRef, existingRef},
    );
    // 模拟写入新配置、新 Key，然后恢复。
    final changed = original.copyWith(
      modelProfiles: const [
        AgentModelProfile(id: 'default', model: AgentModelConfig()),
        AgentModelProfile(
          id: 'profile-1',
          model: AgentModelConfig(provider: 'openrouter', model: 'new/model'),
        ),
      ],
    );
    await gateway.saveHostConfig(changed);
    await gateway.saveApiKey(existingRef, 'sk-changed');
    await gateway.saveApiKey('DEEPSEEK_API_KEY', 'sk-new-default');
    await gateway.saveApiKey(absentRef, 'sk-should-be-removed');
    // 模拟此前不存在的 key 被写入。
    await credentialsStore.write('PROFILE_WAS_NEW', 'sk-created');
    final snapshot2 = await gateway.snapshotHostConfig(
      credentialRefs: const {'PROFILE_WAS_NEW'},
    );
    await credentialsStore.write('PROFILE_WAS_NEW', 'sk-created-2');

    await snapshot.restore();
    expect((await configStore.read()).toJson(), original.toJson());
    expect((await credentialsStore.read(existingRef))?.value, 'sk-original');
    expect(await credentialsStore.read('DEEPSEEK_API_KEY'), isNull);
    expect(await credentialsStore.read(absentRef), isNull);

    // 原本不存在 → 删除；原本存在 → 恢复原值。
    await snapshot2.restore();
    expect(
      (await credentialsStore.read('PROFILE_WAS_NEW'))?.value,
      'sk-created',
    );
    snapshot.dispose();
    snapshot2.dispose();
  });

  test('真实存储：v1 升级后另建档案不继承旧默认 Key', () async {
    final v1 = AtomicJsonStore(
      '${tempDir.path}${Platform.pathSeparator}config.v1.json',
    );
    await v1.write(<String, Object?>{
      'schemaVersion': 1,
      'model': <String, Object?>{'model': 'deepseek-chat'},
    });
    await gateway.saveApiKey('DEEPSEEK_API_KEY', 'sk-v1-default');

    final migrated = await gateway.loadHostConfig();
    expect(migrated.activeProfile.id, 'default');
    expect(migrated.activeCredentialStorageRef, 'DEEPSEEK_API_KEY');
    expect(
      (await credentialsStore.read(migrated.activeCredentialStorageRef))?.value,
      'sk-v1-default',
    );

    // 另建新档案：不共享旧 default Key，必须单独填写。
    final upgraded = migrated.copyWith(
      modelProfiles: const [
        AgentModelProfile(id: 'default', model: AgentModelConfig()),
        AgentModelProfile(
          id: 'profile-1',
          name: '新档案',
          model: AgentModelConfig(model: 'deepseek-v4-pro'),
        ),
      ],
      activeId: 'default',
    );
    await gateway.saveHostConfig(upgraded);
    final newProfile = upgraded.modelProfiles[1];
    expect(newProfile.credentialStorageRef, isNot('DEEPSEEK_API_KEY'));
    expect(await gateway.hasApiKey(newProfile.credentialStorageRef), isFalse);
    expect(
      (await credentialsStore.read('DEEPSEEK_API_KEY'))?.value,
      'sk-v1-default',
    );
  });
}
