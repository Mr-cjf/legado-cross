import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_model_config.dart';
import 'package:legado_cross/services/agent_host/file_agent_host_config_store.dart';

Matcher _throwsInvalidConfig() => throwsA(
      isA<AgentHostException>().having(
        (error) => error.code,
        'code',
        AgentHostErrorCode.invalidConfig,
      ),
    );

void main() {
  late Directory tempDir;
  late String configPath;
  late String legacyPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_host_config_');
    configPath = '${tempDir.path}${Platform.pathSeparator}config.v2.json';
    legacyPath = '${tempDir.path}${Platform.pathSeparator}config.v1.json';
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  FileAgentHostConfigStore newStore() => FileAgentHostConfigStore(
        store: AtomicJsonStore(configPath),
        legacyStore: AtomicJsonStore(legacyPath),
      );

  AgentHostConfig customConfig() => AgentHostConfig(
        model: const AgentModelConfig(
          provider: 'deepseek',
          model: 'deepseek-v4-flash',
          baseURL: 'https://api.example.com',
          credentialRef: 'DEEPSEEK_API_KEY',
          maxTokens: 4096,
        ),
      );

  AgentHostConfig multiProfileConfig() => AgentHostConfig(
        modelProfiles: const <AgentModelProfile>[
          AgentModelProfile(
            id: 'default',
            model: AgentModelConfig(provider: 'deepseek'),
          ),
          AgentModelProfile(
            id: 'profile-1',
            name: '备用模型',
            model: AgentModelConfig(
              provider: 'custom',
              model: 'custom-model',
              credentialRef: 'CUSTOM_KEY',
              reasoningEffort: 'low',
            ),
          ),
        ],
        activeId: 'profile-1',
        extra: const <String, Object?>{'futureKey': <String, Object?>{'a': 1}},
      );

  test('v2/v1 均缺失时返回默认配置', () async {
    final store = newStore();
    final config = await store.read();
    expect(config, AgentHostConfig.defaults());
    expect(config.model.provider, AgentHostConfig.defaults().model.provider);
    await store.close();
  });

  test('写入 v2 后新实例读回相等，且不写 v1', () async {
    final store = newStore();
    await store.write(multiProfileConfig());
    await store.close();

    expect(File(legacyPath).existsSync(), isFalse);
    final raw = jsonDecode(await File(configPath).readAsString())
        as Map<String, Object?>;
    expect(raw['schemaVersion'], 2);
    expect(raw['activeId'], 'profile-1');
    expect(raw['model'], multiProfileConfig().model.toJson());
    expect((raw['modelProfiles'] as List).length, 2);
    expect(raw['futureKey'], <String, Object?>{'a': 1});

    final reopened = newStore();
    final read = await reopened.read();
    expect(read, multiProfileConfig());
    expect(read.activeProfile.id, 'profile-1');
    expect(read.model.credentialRef, 'CUSTOM_KEY');
    await reopened.close();
  });

  test('v2 损坏抛 invalidConfig 且不覆盖文件、不回退 v1', () async {
    const garbage = '{not valid json';
    final v2File = File(configPath);
    await v2File.writeAsString(garbage, flush: true);
    const legacy = '{"schemaVersion":1,"model":{"provider":"legacy"}}';
    await File(legacyPath).writeAsString(legacy, flush: true);

    final store = newStore();
    await expectLater(store.read(), _throwsInvalidConfig());
    expect(await v2File.readAsString(), garbage);
    expect(await File(legacyPath).readAsString(), legacy);
    await store.close();
  });

  test('v2 内容非法（含旧 schemaVersion）不回退 v1', () async {
    for (final content in <String>[
      '{"schemaVersion":1,"model":{}}',
      '{"schemaVersion":2,"model":{}}',
      '{"schemaVersion":2,"modelProfiles":[],"activeId":"default"}',
      '{"schemaVersion":2,"modelProfiles":[{"id":"default","model":{}}],"activeId":"missing"}',
    ]) {
      await File(configPath).writeAsString(content, flush: true);
      const legacy = '{"schemaVersion":1,"model":{"provider":"legacy"}}';
      await File(legacyPath).writeAsString(legacy, flush: true);
      final store = newStore();
      await expectLater(store.read(), _throwsInvalidConfig(), reason: content);
      expect(await File(configPath).readAsString(), content);
      expect(await File(legacyPath).readAsString(), legacy);
      await store.close();
    }
  });

  test('v2 优先于 v1', () async {
    await File(configPath).writeAsString(
      jsonEncode(multiProfileConfig().toJson()),
      flush: true,
    );
    await File(legacyPath).writeAsString(
      '{"schemaVersion":1,"model":{"provider":"legacy"}}',
      flush: true,
    );
    final store = newStore();
    final read = await store.read();
    expect(read, multiProfileConfig());
    await store.close();
  });

  test('v1 迁移读取为 default 档案，保留 v1 文件且不提前写 v2', () async {
    const legacy = '{"schemaVersion":1,'
        '"model":{"provider":"legacy-provider","model":"legacy-model",'
        '"credentialRef":"LEGACY_KEY","maxTokens":128},'
        '"oldUnknownKey":"keep-me"}';
    await File(legacyPath).writeAsString(legacy, flush: true);

    final store = newStore();
    final migrated = await store.read();
    expect(migrated.modelProfiles.length, 1);
    expect(migrated.activeId, AgentHostConfig.defaultProfileId);
    expect(migrated.activeProfile.id, 'default');
    expect(migrated.model.provider, 'legacy-provider');
    expect(migrated.model.model, 'legacy-model');
    expect(migrated.model.credentialRef, 'LEGACY_KEY');
    expect(migrated.model.maxTokens, 128);
    expect(migrated.extra, <String, Object?>{'oldUnknownKey': 'keep-me'});
    expect(await File(legacyPath).readAsString(), legacy);
    expect(File(configPath).existsSync(), isFalse);

    await store.write(migrated);
    await store.close();

    expect(await File(legacyPath).readAsString(), legacy);
    final raw = jsonDecode(await File(configPath).readAsString())
        as Map<String, Object?>;
    expect(raw['schemaVersion'], 2);
    expect(raw['oldUnknownKey'], 'keep-me');
    expect(raw['activeId'], 'default');
    expect((raw['modelProfiles'] as List).single, <String, Object?>{
      'id': 'default',
      'model': migrated.model.toJson(),
    });

    final reopened = newStore();
    expect(await reopened.read(), migrated);
    await reopened.close();
  });

  test('v1 损坏抛 invalidConfig 且不覆盖', () async {
    const garbage = '{not valid json';
    final file = File(legacyPath);
    await file.writeAsString(garbage, flush: true);
    final store = newStore();
    await expectLater(store.read(), _throwsInvalidConfig());
    expect(await file.readAsString(), garbage);
    await store.close();
  });

  test('v1 内容非法（含非法 model）抛 invalidConfig', () async {
    for (final content in <String>[
      '{"schemaVersion":2,"model":{}}',
      '{"schemaVersion":1,"model":{"credentialRef":"lower-case"}}',
      '{"schemaVersion":1,"model":[]}',
    ]) {
      await File(legacyPath).writeAsString(content, flush: true);
      final store = newStore();
      await expectLater(store.read(), _throwsInvalidConfig(), reason: content);
      expect(await File(legacyPath).readAsString(), content);
      await store.close();
    }
  });

  test('未注入 legacyStore 时不读取 v1', () async {
    await File(legacyPath).writeAsString(
      '{"schemaVersion":1,"model":{"provider":"legacy"}}',
      flush: true,
    );
    final store = FileAgentHostConfigStore(store: AtomicJsonStore(configPath));
    expect(await store.read(), AgentHostConfig.defaults());
    await store.close();
  });

  test('写入前校验配置，非法配置抛 invalidConfig', () async {
    final store = newStore();
    final invalid = AgentHostConfig(
      model: AgentModelConfig(
        provider: 'deepseek',
        model: 'deepseek-v4-flash',
        baseURL: 'https://api.example.com',
        credentialRef: '',
      ),
    );
    await expectLater(store.write(invalid), _throwsInvalidConfig());
    // 未写入：读回仍是默认值。
    expect(await store.read(), AgentHostConfig.defaults());
    expect(File(configPath).existsSync(), isFalse);
    await store.close();
  });

  test('close 幂等', () async {
    final store = newStore();
    await store.write(customConfig());
    await store.close();
    await store.close();
  });
}
