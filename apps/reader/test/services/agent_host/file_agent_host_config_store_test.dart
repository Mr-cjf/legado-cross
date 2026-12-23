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

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_host_config_');
    configPath = '${tempDir.path}${Platform.pathSeparator}config.v1.json';
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  FileAgentHostConfigStore newStore() =>
      FileAgentHostConfigStore(store: AtomicJsonStore(configPath));

  AgentHostConfig customConfig() => AgentHostConfig(
        model: const AgentModelConfig(
          provider: 'deepseek',
          model: 'deepseek-v4-flash',
          baseURL: 'https://api.example.com',
          credentialRef: 'DEEPSEEK_API_KEY',
          maxTokens: 4096,
        ),
      );

  test('文件缺失时返回默认配置', () async {
    final store = newStore();
    final config = await store.read();
    expect(config, AgentHostConfig.defaults());
    expect(config.model.provider, AgentHostConfig.defaults().model.provider);
    await store.close();
  });

  test('写入后新实例读回相等', () async {
    final store = newStore();
    await store.write(customConfig());
    await store.close();

    final reopened = newStore();
    final read = await reopened.read();
    expect(read, customConfig());
    expect(read.model.credentialRef, 'DEEPSEEK_API_KEY');
    await reopened.close();
  });

  test('损坏 JSON 抛 invalidConfig 且不覆盖文件', () async {
    const garbage = '{not valid json';
    final file = File(configPath);
    await file.writeAsString(garbage, flush: true);

    final store = newStore();
    await expectLater(store.read(), _throwsInvalidConfig());
    expect(await file.readAsString(), garbage);
    await store.close();
  });

  test('schemaVersion 不符抛 invalidConfig', () async {
    await File(configPath).writeAsString(
      '{"schemaVersion":2,"model":{}}',
      flush: true,
    );
    final store = newStore();
    await expectLater(store.read(), _throwsInvalidConfig());
    await store.close();
  });

  test('非法 model（credentialRef）抛 invalidConfig', () async {
    await File(configPath).writeAsString(
      '{"schemaVersion":1,"model":{"provider":"deepseek",'
      '"model":"deepseek-v4-flash","baseURL":"https://api.example.com",'
      '"credentialRef":"lower-case"}}',
      flush: true,
    );
    final store = newStore();
    await expectLater(store.read(), _throwsInvalidConfig());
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
    await store.close();
  });

  test('close 幂等', () async {
    final store = newStore();
    await store.write(customConfig());
    await store.close();
    await store.close();
  });
}
