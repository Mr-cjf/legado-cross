/// 模型配置对话框 widget 测试：默认值、校验错误、保存/取消、已有 API Key 不回显、
/// 清除 Key 二次确认、保存失败不关闭、回调触发重启提示。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/features/reader/presentation/agent_chat/agent_chat_cards.dart';
import 'package:legado_cross/features/reader/presentation/agent_chat/agent_chat_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/services/agent_host/agent_model_config.dart';
import 'package:material_ui/material_ui.dart';

import 'agent_chat_test_support.dart';

Finder key(String value) => find.byKey(ValueKey<String>(value));

typedef DialogHarness = ({
  AgentChatController controller,
  FakeAgentHost host,
  FakeAgentSessionStore store,
  FakeSettingsGateway gateway,
});

/// 打开会话页 → 点击“模型配置”按钮弹出内嵌对话框。
Future<DialogHarness> openModelConfig(
  WidgetTester tester, {
  FakeSettingsGateway? gateway,
  Future<void> Function()? onModelConfigSaved,
  Size surface = const Size(1280, 900),
  bool enterEditor = true,
}) async {
  tester.view.physicalSize = surface;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final host = FakeAgentHost();
  final store = FakeAgentSessionStore();
  final resolvedGateway = gateway ?? FakeSettingsGateway();
  final controller = buildTestController(
    host: host,
    store: store,
    gateway: resolvedGateway,
    onModelConfigSaved: onModelConfigSaved,
  );
  addTearDown(controller.dispose);

  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      home: AgentChatPage(controller: controller),
    ),
  );
  await tester.pumpAndSettle();

  await tester.tap(key('agent-chat-model-config'));
  await tester.pumpAndSettle();
  expect(key('model-config-dialog'), findsOneWidget);
  if (enterEditor) {
    await tester.tap(key('model-config-edit-default'));
    await tester.pumpAndSettle();
  }

  return (
    controller: controller,
    host: host,
    store: store,
    gateway: resolvedGateway,
  );
}

String fieldText(WidgetTester tester, String fieldKey) {
  final field = tester.widget<TextField>(key(fieldKey));
  return field.controller!.text;
}

Future<void> tapSave(WidgetTester tester) async {
  await tester.tap(key('model-config-save'));
  await tester.pumpAndSettle();
}

Future<void> expandAdvanced(WidgetTester tester) async {
  await tester.tap(key('model-config-advanced-toggle'));
  await tester.pumpAndSettle();
}

/// 两个档案：default 为当前（默认凭据），alt 使用独立凭据引用。
FakeSettingsGateway multiProfileGateway({String activeId = 'default'}) {
  return FakeSettingsGateway(
    hostConfig: AgentHostConfig(
      modelProfiles: const <AgentModelProfile>[
        AgentModelProfile(id: 'default', model: AgentModelConfig()),
        AgentModelProfile(
          id: 'alt',
          name: '备用',
          model: AgentModelConfig(
            provider: 'openrouter',
            model: 'x/y',
            credentialRef: 'OPENROUTER_API_KEY',
          ),
        ),
      ],
      activeId: activeId,
    ),
  );
}

class _InvalidHistoricalMaxTokensGateway extends FakeSettingsGateway {
  @override
  Future<AgentHostConfig> loadHostConfig() async {
    loadConfigCalls++;
    return AgentHostConfig.fromJson(<String, Object?>{
      'schemaVersion': AgentHostConfig.schemaVersion,
      'modelProfiles': <Object?>[
        <String, Object?>{
          'id': 'default',
          'model': <String, Object?>{
            'maxTokens': AgentModelConfig.maxTokensLimit + 1,
          },
        },
      ],
      'activeId': 'default',
    });
  }

  @override
  Future<AgentModelConfig> loadConfig() async {
    loadConfigCalls++;
    return AgentModelConfig.fromJson(<String, Object?>{
      'maxTokens': AgentModelConfig.maxTokensLimit + 1,
    });
  }
}

void main() {
  group('模型配置对话框', () {
    testWidgets('打开：加载当前配置与默认值，未保存 Key 显示“未填写”', (tester) async {
      final h = await openModelConfig(tester);

      expect(h.gateway.loadConfigCalls, 1);
      // 两级页：helper 已点“编辑”进入默认档案编辑页，标题为“编辑模型”。
      expect(
        find.descendant(
          of: key('model-config-dialog'),
          matching: find.text('编辑模型'),
        ),
        findsOneWidget,
      );
      expect(key('model-config-back'), findsOneWidget);
      expect(
        fieldText(tester, 'model-config-provider'),
        AgentModelConfig.defaultProvider,
      );
      expect(
        fieldText(tester, 'model-config-model'),
        AgentModelConfig.defaultModel,
      );
      // 高级字段默认折叠；展开后才可见且仍为空。
      expect(key('model-config-base-url'), findsNothing);
      expect(key('model-config-proxy-url'), findsNothing);
      expect(key('model-config-max-tokens'), findsNothing);
      await expandAdvanced(tester);
      expect(fieldText(tester, 'model-config-base-url'), isEmpty);
      expect(fieldText(tester, 'model-config-proxy-url'), isEmpty);
      expect(fieldText(tester, 'model-config-max-tokens'), isEmpty);
      expect(find.text('收起高级设置'), findsOneWidget);
      expect(fieldText(tester, 'model-config-api-key'), isEmpty);
      expect(find.text('未填写'), findsOneWidget);
      expect(find.text('已保存（不显示）'), findsNothing);
      expect(key('model-config-clear-key'), findsNothing);
      expect(key('model-config-error'), findsNothing);
      // 保存前始终可见明文留存说明，且不再出现易误解为加密存储的措辞。
      expect(find.text('API Key 以明文保存在本机应用数据目录，请勿共享该目录。'), findsOneWidget);
      expect(find.textContaining('本机凭据库'), findsNothing);
      expect(find.textContaining('配置仅保存在本机'), findsNothing);
      final apiKeyField = tester.widget<TextField>(key('model-config-api-key'));
      expect(apiKeyField.decoration!.hintText, '输入 API Key');
    });

    testWidgets('窄屏 320×640：明文保存说明在保存前可见且不溢出（含 1.8 字号）', (tester) async {
      for (final scale in <double>[1.0, 1.8]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await openModelConfig(
          tester,
          surface: const Size(320, 640),
          enterEditor: false,
        );

        expect(
          tester.takeException(),
          isNull,
          reason: 'textScale=$scale 打开时溢出',
        );
        expect(
          find.text('API Key 以明文保存在本机应用数据目录，请勿共享该目录。'),
          findsOneWidget,
          reason: 'textScale=$scale 保存前应可见明文说明',
        );
        expect(find.textContaining('本机凭据库'), findsNothing);
        expect(find.textContaining('配置仅保存在本机'), findsNothing);

        await tester.tap(key('model-config-cancel'));
        await tester.pumpAndSettle();
        expect(
          key('model-config-dialog'),
          findsNothing,
          reason: 'textScale=$scale 取消后关闭',
        );
      }
    });

    testWidgets('保存已有配置并在已有 Key 时：显示占位、密码框为空且不回显', (tester) async {
      final gateway = FakeSettingsGateway(
        config: const AgentModelConfig(
          reasoningEffort: 'high',
          maxTokens: 4096,
        ),
      );
      gateway.apiKeys[AgentModelConfig.defaultCredentialRef] =
          'sk-existing-secret';
      final h = await openModelConfig(tester, gateway: gateway);

      expect(find.text('已保存（不显示）'), findsOneWidget);
      expect(find.text('未填写'), findsNothing);
      expect(key('model-config-clear-key'), findsOneWidget);
      final apiKeyField = tester.widget<TextField>(key('model-config-api-key'));
      expect(apiKeyField.obscureText, isTrue);
      expect(apiKeyField.controller!.text, isEmpty);
      expect(find.text('sk-existing-secret'), findsNothing);
      await expandAdvanced(tester);
      expect(fieldText(tester, 'model-config-max-tokens'), '4096');

      // 留空保存：不覆盖已有 Key
      await tapSave(tester);

      expect(h.gateway.savedConfigs, hasLength(1));
      expect(h.gateway.savedConfigs.single.reasoningEffort, 'high');
      expect(h.gateway.savedConfigs.single.maxTokens, 4096);
      expect(h.gateway.savedKeys, isEmpty);
      expect(
        h.gateway.apiKeys[AgentModelConfig.defaultCredentialRef],
        'sk-existing-secret',
      );
      expect(key('model-config-dialog'), findsNothing);
    });

    testWidgets('保存成功：写入新 Key 与配置、关闭对话框并提示已保存', (tester) async {
      final h = await openModelConfig(tester);

      await tester.enterText(key('model-config-model'), 'deepseek-v4.1');
      await expandAdvanced(tester);
      // 契约要求 baseURL 路径为空或 “/”，不能带 /v1。
      await tester.enterText(
        key('model-config-base-url'),
        'https://api.example.com',
      );
      await tester.enterText(
        key('model-config-proxy-url'),
        'http://127.0.0.1:7890',
      );
      await tester.enterText(key('model-config-max-tokens'), '2048');
      await tester.enterText(key('model-config-api-key'), '  sk-new-key-123  ');
      await tester.pump();

      await tapSave(tester);

      expect(h.gateway.savedConfigs, hasLength(1));
      final saved = h.gateway.savedConfigs.single;
      expect(saved.provider, AgentModelConfig.defaultProvider);
      expect(saved.model, 'deepseek-v4.1');
      expect(saved.baseURL, 'https://api.example.com');
      expect(saved.proxyURL, 'http://127.0.0.1:7890');
      expect(saved.maxTokens, 2048);
      expect(saved.credentialRef, AgentModelConfig.defaultCredentialRef);
      expect(h.gateway.savedKeys, hasLength(1));
      expect(
        h.gateway.savedKeys.single.credentialRef,
        AgentModelConfig.defaultCredentialRef,
      );
      expect(h.gateway.savedKeys.single.value, 'sk-new-key-123');
      expect(key('model-config-dialog'), findsNothing);
      expect(find.text('模型配置已保存'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('校验失败：provider 为空 → 内联错误、不写入配置、对话框保留', (tester) async {
      final h = await openModelConfig(tester);

      await tester.enterText(key('model-config-provider'), '');
      await tester.pump();
      await tapSave(tester);

      expect(key('model-config-error'), findsOneWidget);
      expect(find.text('提供方（provider）不能为空'), findsOneWidget);
      expect(h.gateway.savedConfigs, isEmpty);
      expect(h.gateway.savedKeys, isEmpty);
      expect(key('model-config-dialog'), findsOneWidget);
    });

    testWidgets('校验失败：maxTokens 非数字 → 内联错误、不写入配置', (tester) async {
      final h = await openModelConfig(tester);

      await expandAdvanced(tester);
      await tester.enterText(key('model-config-max-tokens'), 'abc');
      await tester.pump();
      await tapSave(tester);

      expect(key('model-config-error'), findsOneWidget);
      expect(
        find.text('maxTokens 必须是 1 到 9007199254740991 之间的整数，或留空表示不设置'),
        findsOneWidget,
      );
      expect(h.gateway.savedConfigs, isEmpty);
      expect(key('model-config-dialog'), findsOneWidget);
    });

    testWidgets('校验失败：maxTokens 非正/越界/溢出 → 内联错误、不写入配置', (tester) async {
      final h = await openModelConfig(tester);
      final message =
          'maxTokens 必须是 1 到 ${AgentModelConfig.maxTokensLimit} 之间的整数，或留空表示不设置';

      await expandAdvanced(tester);
      for (final value in <String>[
        '0',
        '-1',
        '${AgentModelConfig.maxTokensLimit + 1}',
        '99999999999999999999999999',
      ]) {
        await tester.enterText(key('model-config-max-tokens'), value);
        await tester.pump();
        await tapSave(tester);

        expect(find.text(message), findsOneWidget, reason: value);
        expect(h.gateway.savedConfigs, isEmpty, reason: value);
        expect(key('model-config-dialog'), findsOneWidget, reason: value);
      }
    });

    testWidgets('边界接受：maxTokens = 1 与上界可保存', (tester) async {
      final h = await openModelConfig(tester);
      for (final value in <int>[1, AgentModelConfig.maxTokensLimit]) {
        if (value != 1) {
          // 重新打开继续下一轮；重新打开落在列表页，需再进编辑页。
          await tester.tap(key('agent-chat-model-config'));
          await tester.pumpAndSettle();
          await tester.tap(key('model-config-edit-default'));
          await tester.pumpAndSettle();
        }
        await expandAdvanced(tester);
        await tester.enterText(key('model-config-max-tokens'), '$value');
        await tester.pump();
        await tapSave(tester);

        expect(h.gateway.savedConfigs.last.maxTokens, value, reason: '$value');
      }
    });

    testWidgets('显式选择 off 保存为 "off"（不当作未设置）', (tester) async {
      final h = await openModelConfig(tester);

      await expandAdvanced(tester);
      await tester.tap(key('model-config-reasoning'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭 (off)').last);
      await tester.pumpAndSettle();
      await tapSave(tester);

      expect(h.gateway.savedConfigs.single.reasoningEffort, 'off');
    });

    testWidgets('清除推理强度与 Max Tokens：保存为 null 且 toJson 省略键', (tester) async {
      final gateway = FakeSettingsGateway(
        config: const AgentModelConfig(
          reasoningEffort: 'high',
          maxTokens: 4096,
        ),
      );
      final h = await openModelConfig(tester, gateway: gateway);
      await expandAdvanced(tester);
      expect(fieldText(tester, 'model-config-max-tokens'), '4096');

      await tester.tap(key('model-config-reasoning'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('不设置').last);
      await tester.pumpAndSettle();
      await tester.enterText(key('model-config-max-tokens'), '');
      await tester.pump();
      await tapSave(tester);

      final saved = h.gateway.savedConfigs.single;
      expect(saved.reasoningEffort, isNull);
      expect(saved.maxTokens, isNull);
      expect(saved.toJson().containsKey('reasoningEffort'), isFalse);
      expect(saved.toJson().containsKey('maxTokens'), isFalse);
      expect(h.gateway.config.reasoningEffort, isNull);
      expect(h.gateway.config.maxTokens, isNull);
    });

    testWidgets('历史配置 maxTokens 越界：读取失败不进入编辑保存，不覆盖原数据，可关闭', (tester) async {
      final gateway = _InvalidHistoricalMaxTokensGateway();
      await openModelConfig(tester, gateway: gateway, enterEditor: false);

      expect(key('model-config-load-failure'), findsOneWidget);
      expect(find.textContaining('读取模型配置失败：最大 Token 数必须为正整数'), findsOneWidget);
      // 不回退默认值、不进入编辑/保存：避免误把默认配置写回原数据。
      expect(key('model-config-load-error'), findsOneWidget);
      expect(key('model-config-provider'), findsNothing);
      expect(key('model-config-api-key'), findsNothing);
      expect(key('model-config-save'), findsNothing);
      expect(key('model-config-done'), findsNothing);
      expect(key('model-config-current-summary'), findsNothing);
      expect(key('model-config-edit-default'), findsNothing);
      expect(key('model-config-add-profile'), findsNothing);
      expect(gateway.loadConfigCalls, 1);
      expect(gateway.savedHostConfigs, isEmpty);
      expect(gateway.savedConfigs, isEmpty);

      // 重试仍失败：继续保持阻断，不落盘、不清除。
      await tester.tap(key('model-config-load-retry'));
      await tester.pumpAndSettle();
      expect(gateway.loadConfigCalls, 2);
      expect(key('model-config-load-failure'), findsOneWidget);
      expect(key('model-config-save'), findsNothing);
      expect(gateway.savedHostConfigs, isEmpty);
      expect(gateway.savedKeys, isEmpty);
      expect(gateway.clearedKeys, isEmpty);
      expect(gateway.snapshotCalls, 0);
      expect(gateway.restoreSnapshotCalls, 0);

      // 关闭后对话框消失，未写入或清除任何数据。
      await tester.tap(key('model-config-load-close'));
      await tester.pumpAndSettle();
      expect(key('model-config-dialog'), findsNothing);
      expect(gateway.savedHostConfigs, isEmpty);
      expect(gateway.savedKeys, isEmpty);
      expect(gateway.clearedKeys, isEmpty);
      expect(gateway.snapshotCalls, 0);
    });

    testWidgets('清除 API Key：二次确认取消不删，确认后删除并显示“未设置”', (tester) async {
      final gateway = FakeSettingsGateway();
      gateway.apiKeys[AgentModelConfig.defaultCredentialRef] =
          'sk-existing-secret';
      final h = await openModelConfig(tester, gateway: gateway);

      // 第一次：取消
      await tester.tap(key('model-config-clear-key'));
      await tester.pumpAndSettle();
      expect(find.text('清除已保存的 API Key？'), findsOneWidget);
      await tester.tap(key('model-config-clear-cancel'));
      await tester.pumpAndSettle();

      expect(h.gateway.clearedKeys, isEmpty);
      expect(
        h.gateway.apiKeys[AgentModelConfig.defaultCredentialRef],
        'sk-existing-secret',
      );
      expect(find.text('已保存（不显示）'), findsOneWidget);
      expect(key('model-config-dialog'), findsOneWidget);

      // 第二次：确认清除
      await tester.tap(key('model-config-clear-key'));
      await tester.pumpAndSettle();
      await tester.tap(key('model-config-clear-confirm'));
      await tester.pumpAndSettle();

      expect(h.gateway.clearedKeys, <String>[
        AgentModelConfig.defaultCredentialRef,
      ]);
      expect(h.gateway.apiKeys, isEmpty);
      expect(find.text('未填写'), findsOneWidget);
      expect(find.text('已保存（不显示）'), findsNothing);
      expect(key('model-config-clear-key'), findsNothing);
      expect(key('model-config-error'), findsNothing);
    });

    testWidgets('取消：关闭对话框且不保存任何内容', (tester) async {
      final h = await openModelConfig(tester);

      await tester.enterText(key('model-config-api-key'), 'sk-should-not-save');
      await tester.pump();
      // 第一次取消：放弃编辑并返回模型列表页（不落盘）。
      await tester.tap(key('model-config-cancel'));
      await tester.pumpAndSettle();
      expect(key('model-config-current-summary'), findsOneWidget);
      expect(key('model-config-api-key'), findsNothing);
      // 第二次取消：关闭对话框。
      await tester.tap(key('model-config-cancel'));
      await tester.pumpAndSettle();

      expect(key('model-config-dialog'), findsNothing);
      expect(h.gateway.savedConfigs, isEmpty);
      expect(h.gateway.savedKeys, isEmpty);
      expect(h.gateway.config.provider, AgentModelConfig.defaultProvider);
    });

    testWidgets('保存失败：内联显示错误、对话框不关闭且保留输入', (tester) async {
      final gateway = FakeSettingsGateway()..failSaveConfig = true;
      final h = await openModelConfig(tester, gateway: gateway);

      await tester.enterText(key('model-config-api-key'), 'sk-new-key');
      await tester.pump();
      await tapSave(tester);

      expect(key('model-config-dialog'), findsOneWidget);
      expect(key('model-config-error'), findsOneWidget);
      // 页面错误条也会同步显示该错误，这里限定在对话框内查一次。
      expect(
        find.descendant(
          of: key('model-config-dialog'),
          matching: find.textContaining('保存配置失败'),
        ),
        findsOneWidget,
      );
      expect(h.gateway.savedConfigs, isEmpty);
      expect(h.gateway.savedKeys, isEmpty);
      expect(fieldText(tester, 'model-config-api-key'), 'sk-new-key');
    });

    testWidgets('读取配置失败：不写入默认值或清除原 Key，重试成功后恢复原档案', (tester) async {
      const alt = AgentModelProfile(
        id: 'profile-1',
        name: '备用',
        model: AgentModelConfig(provider: 'openrouter', model: 'x/y'),
      );
      final gateway = FakeSettingsGateway(
        hostConfig: const AgentHostConfig(
          modelProfiles: [
            AgentModelProfile(id: 'default', model: AgentModelConfig()),
            alt,
          ],
          activeId: 'profile-1',
        ),
      );
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-default-existing';
      gateway.apiKeys[alt.credentialStorageRef] = 'sk-alt-existing';
      gateway.failLoadConfig = true;
      await openModelConfig(tester, gateway: gateway, enterEditor: false);

      expect(key('model-config-load-failure'), findsOneWidget);
      expect(key('model-config-load-error'), findsOneWidget);
      expect(find.textContaining('读取模型配置失败'), findsOneWidget);
      expect(key('model-config-provider'), findsNothing);
      expect(key('model-config-model'), findsNothing);
      expect(key('model-config-api-key'), findsNothing);
      expect(key('model-config-save'), findsNothing);
      expect(key('model-config-current-summary'), findsNothing);
      expect(key('model-config-add-profile'), findsNothing);
      // 读取失败期间不能触发任何写入/清除/快照。
      expect(gateway.savedHostConfigs, isEmpty);
      expect(gateway.savedConfigs, isEmpty);
      expect(gateway.savedKeys, isEmpty);
      expect(gateway.clearedKeys, isEmpty);
      expect(gateway.snapshotCalls, 0);

      gateway.failLoadConfig = false;
      await tester.tap(key('model-config-load-retry'));
      await tester.pumpAndSettle();

      expect(key('model-config-load-failure'), findsNothing);
      expect(key('model-config-load-error'), findsNothing);
      expect(key('model-config-current-summary'), findsOneWidget);
      expect(key('model-config-edit-profile-1'), findsOneWidget);
      expect(key('model-config-profile-default'), findsOneWidget);
      expect(gateway.hostConfig.activeId, 'profile-1');
      expect(gateway.apiKeys['DEEPSEEK_API_KEY'], 'sk-default-existing');
      expect(gateway.apiKeys[alt.credentialStorageRef], 'sk-alt-existing');
      expect(gateway.savedHostConfigs, isEmpty);
      expect(gateway.savedConfigs, isEmpty);
      expect(gateway.savedKeys, isEmpty);
      expect(gateway.clearedKeys, isEmpty);
      expect(gateway.snapshotCalls, 0);

      // 重试恢复后正常进入编辑并显示已保存状态（不回显 Key）。
      await tester.tap(key('model-config-edit-profile-1'));
      await tester.pumpAndSettle();
      expect(fieldText(tester, 'model-config-provider'), 'openrouter');
      expect(find.text('已保存（不显示）'), findsOneWidget);
      expect(find.text('sk-alt-existing'), findsNothing);
    });

    testWidgets('注入 onModelConfigSaved：保存后触发回调并提示正在重启', (tester) async {
      var restarts = 0;
      final h = await openModelConfig(
        tester,
        onModelConfigSaved: () async => restarts++,
      );

      await tester.enterText(key('model-config-api-key'), 'sk-trigger-restart');
      await tester.pump();
      await tapSave(tester);

      expect(restarts, 1);
      expect(key('model-config-dialog'), findsNothing);
      expect(find.text('已保存，正在重启内嵌 Agent…'), findsOneWidget);
      expect(h.gateway.savedConfigs, hasLength(1));
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('onModelConfigSaved 抛错：回滚配置、对话框内联提示重启失败', (tester) async {
      final h = await openModelConfig(
        tester,
        onModelConfigSaved: () async => throw StateError('重启失败'),
      );
      final initial = h.gateway.hostConfig;

      await tester.enterText(key('model-config-api-key'), 'sk-restart-fail');
      await tester.pump();
      await tapSave(tester);

      // 先写入新配置与 Key，再因重启失败通过快照恢复原配置与 Key。
      expect(h.gateway.savedHostConfigs, hasLength(1));
      expect(h.gateway.restoreSnapshotCalls, 1);
      expect(h.gateway.hostConfig, initial);
      expect(h.gateway.apiKeys[AgentModelConfig.defaultCredentialRef], isNull);
      expect(key('model-config-dialog'), findsOneWidget);
      expect(key('model-config-error'), findsOneWidget);
      expect(
        find.descendant(
          of: key('model-config-error'),
          matching: find.textContaining('重启内嵌 Agent 失败'),
        ),
        findsOneWidget,
      );
      expect(h.controller.errorText, contains('重启内嵌 Agent 失败'));
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('保存中：返回与遮罩点击被拦截，对话框保留；保存完成后正常关闭', (tester) async {
      final gateway = _PendingSaveGateway();
      gateway.apiKeys[AgentModelConfig.defaultCredentialRef] = 'sk-existing';
      final h = await openModelConfig(tester, gateway: gateway);

      await tester.tap(key('model-config-save'));
      await tester.pump();
      expect(gateway.enteredSave.isCompleted, isTrue);

      // 模拟系统返回：PopScope 拦截，对话框仍在且保存未丢失。
      final dialogContext = tester.element(key('model-config-dialog'));
      await Navigator.of(dialogContext).maybePop();
      await tester.pump();
      expect(key('model-config-dialog'), findsOneWidget);

      // 点击遮罩：同样被拦截。
      await tester.tapAt(const Offset(4, 4));
      await tester.pump();
      expect(key('model-config-dialog'), findsOneWidget);

      // 保存完成：对话框关闭，配置写入生效。
      gateway.finishSaveGate.complete();
      await tester.pumpAndSettle();
      expect(key('model-config-dialog'), findsNothing);
      expect(h.gateway.savedConfigs, hasLength(1));
      expect(h.controller.errorText, isNull);
    });

    testWidgets('模型列表：显示当前使用与其他模型，窄屏大字号可操作且不溢出', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final h = await openModelConfig(
        tester,
        gateway: multiProfileGateway(),
        enterEditor: false,
        surface: const Size(320, 640),
      );

      expect(key('model-config-current-summary'), findsOneWidget);
      expect(
        tester.widget<Text>(key('model-config-current-model')).data,
        AgentModelConfig.defaultModel,
      );
      expect(key('model-config-add-profile'), findsOneWidget);
      expect(find.text('添加模型'), findsOneWidget);
      expect(key('model-config-profile-default'), findsOneWidget);
      expect(key('model-config-profile-alt'), findsOneWidget);
      expect(key('model-config-active-badge-default'), findsOneWidget);
      expect(key('model-config-active-badge-alt'), findsNothing);
      expect(key('model-config-set-active-default'), findsNothing);
      expect(key('model-config-set-active-alt'), findsOneWidget);
      expect(key('model-config-edit-alt'), findsOneWidget);
      expect(key('model-config-delete-alt'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(key('model-config-done'));
      await tester.pumpAndSettle();
      expect(key('model-config-dialog'), findsNothing);
      expect(h.gateway.savedHostConfigs, isEmpty);
    });

    testWidgets('添加模型：从列表进入编辑页保存，不切 active 也不重启', (tester) async {
      final gateway = multiProfileGateway();
      var restarts = 0;
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        enterEditor: false,
        onModelConfigSaved: () async => restarts++,
      );

      await tester.tap(key('model-config-add-profile'));
      await tester.pumpAndSettle();
      expect(find.text('添加模型'), findsOneWidget);
      expect(key('model-config-back'), findsOneWidget);
      await tester.enterText(key('model-config-provider'), 'openrouter');
      await tester.enterText(key('model-config-model'), 'z/w');
      await tester.pump();
      await tapSave(tester);

      expect(restarts, 0);
      expect(gateway.savedHostConfigs, hasLength(1));
      expect(gateway.hostConfig.activeId, 'default');
      expect(gateway.hostConfig.modelProfiles, hasLength(3));
      final added = gateway.hostConfig.modelProfiles[2];
      expect(added.id, 'profile-1');
      expect(added.model.provider, 'openrouter');
      expect(added.model.model, 'z/w');
      expect(h.controller.lastHostConfigRestarted, isFalse);
      expect(key('model-config-dialog'), findsNothing);
      expect(find.text('模型配置已保存'), findsOneWidget);
      expect(find.text('已保存，正在重启内嵌 Agent…'), findsNothing);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('编辑非当前模型：生效但不重启，Key 状态不回显且旧 Key 保留', (tester) async {
      final gateway = multiProfileGateway();
      gateway.apiKeys['OPENROUTER_API_KEY'] = 'sk-secret-alt-tail';
      var restarts = 0;
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        enterEditor: false,
        onModelConfigSaved: () async => restarts++,
      );

      await tester.tap(key('model-config-edit-alt'));
      await tester.pumpAndSettle();
      expect(find.text('编辑模型'), findsOneWidget);
      expect(find.text('已保存（不显示）'), findsOneWidget);
      expect(find.textContaining('sk-secret-alt-tail'), findsNothing);
      await tester.enterText(key('model-config-model'), 'x/y-pro');
      await tester.pump();
      await tapSave(tester);

      expect(restarts, 0);
      expect(gateway.savedHostConfigs, hasLength(1));
      expect(gateway.hostConfig.activeId, 'default');
      expect(gateway.hostConfig.modelProfiles[1].name, '备用');
      expect(gateway.hostConfig.modelProfiles[1].model.model, 'x/y-pro');
      expect(gateway.apiKeys['OPENROUTER_API_KEY'], 'sk-secret-alt-tail');
      expect(gateway.savedKeys, isEmpty);
      expect(h.controller.lastHostConfigRestarted, isFalse);
      expect(key('model-config-dialog'), findsNothing);
      expect(find.text('模型配置已保存'), findsOneWidget);
      expect(find.text('已保存，正在重启内嵌 Agent…'), findsNothing);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('设为当前：落盘 activeId 并重启，列表显示同步更新', (tester) async {
      final gateway = multiProfileGateway();
      var restarts = 0;
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        enterEditor: false,
        onModelConfigSaved: () async => restarts++,
      );

      await tester.tap(key('model-config-set-active-alt'));
      await tester.pumpAndSettle();

      expect(restarts, 1);
      expect(gateway.hostConfig.activeId, 'alt');
      expect(h.controller.lastHostConfigRestarted, isTrue);
      expect(key('model-config-dialog'), findsOneWidget);
      expect(tester.widget<Text>(key('model-config-current-model')).data, '备用');
      expect(key('model-config-active-badge-alt'), findsOneWidget);
      expect(key('model-config-active-badge-default'), findsNothing);
      expect(key('model-config-set-active-default'), findsOneWidget);
      expect(key('model-config-set-active-alt'), findsNothing);

      await tester.tap(key('model-config-done'));
      await tester.pumpAndSettle();
      expect(key('model-config-dialog'), findsNothing);
      expect(find.text('已保存，正在重启内嵌 Agent…'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('设为当前但重启失败：回滚磁盘配置，列表仍显示原当前模型并提示错误', (tester) async {
      final gateway = multiProfileGateway();
      final initial = gateway.hostConfig;
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        enterEditor: false,
        onModelConfigSaved: () async => throw StateError('重启失败'),
      );

      await tester.tap(key('model-config-set-active-alt'));
      await tester.pumpAndSettle();

      // 写入新 active 后因重启失败通过快照回滚到原配置。
      expect(gateway.savedHostConfigs, hasLength(1));
      expect(gateway.restoreSnapshotCalls, 1);
      expect(gateway.hostConfig, initial);
      expect(gateway.hostConfig.activeId, 'default');
      expect(h.controller.errorText, contains('重启内嵌 Agent 失败'));
      expect(key('model-config-dialog'), findsOneWidget);
      expect(
        tester.widget<Text>(key('model-config-current-model')).data,
        AgentModelConfig.defaultModel,
      );
      expect(key('model-config-active-badge-default'), findsOneWidget);
      expect(key('model-config-active-badge-alt'), findsNothing);
      expect(key('model-config-set-active-alt'), findsOneWidget);
      expect(
        find.descendant(
          of: key('model-config-error'),
          matching: find.textContaining('重启内嵌 Agent 失败'),
        ),
        findsOneWidget,
      );
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('删除非当前模型：确认文案说明保留 Key，删除后 Key 不被清理且不重启', (tester) async {
      final gateway = multiProfileGateway();
      gateway.apiKeys['OPENROUTER_API_KEY'] = 'sk-alt-keep';
      var restarts = 0;
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        enterEditor: false,
        onModelConfigSaved: () async => restarts++,
      );

      await tester.tap(key('model-config-delete-alt'));
      await tester.pumpAndSettle();
      expect(find.text('删除模型配置？'), findsOneWidget);
      expect(find.textContaining('不会删除已保存的 API Key'), findsOneWidget);
      await tester.tap(key('model-config-delete-confirm'));
      await tester.pumpAndSettle();

      expect(restarts, 0);
      expect(gateway.savedHostConfigs, hasLength(1));
      expect(gateway.hostConfig.activeId, 'default');
      expect(gateway.hostConfig.modelProfiles, hasLength(1));
      expect(gateway.hostConfig.modelProfiles.single.id, 'default');
      expect(gateway.apiKeys['OPENROUTER_API_KEY'], 'sk-alt-keep');
      expect(gateway.clearedKeys, isEmpty);
      expect(h.controller.lastHostConfigRestarted, isFalse);
      expect(key('model-config-profile-alt'), findsNothing);
      expect(key('model-config-dialog'), findsOneWidget);

      await tester.tap(key('model-config-done'));
      await tester.pumpAndSettle();
      expect(key('model-config-dialog'), findsNothing);
      expect(h.controller.lastHostConfigRestarted, isFalse);
      expect(find.text('模型配置已保存'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('删除当前模型：顺位切换为当前并触发重启；仅剩一个时拒绝删除', (tester) async {
      final gateway = multiProfileGateway(activeId: 'alt');
      var restarts = 0;
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        enterEditor: false,
        onModelConfigSaved: () async => restarts++,
      );

      await tester.tap(key('model-config-delete-alt'));
      await tester.pumpAndSettle();
      await tester.tap(key('model-config-delete-confirm'));
      await tester.pumpAndSettle();

      expect(restarts, 1);
      expect(gateway.hostConfig.activeId, 'default');
      expect(gateway.hostConfig.modelProfiles.single.id, 'default');
      expect(key('model-config-active-badge-default'), findsOneWidget);

      // 仅剩一个配置时拒绝删除，且不再落盘/重启。
      await tester.tap(key('model-config-delete-default'));
      await tester.pumpAndSettle();
      expect(find.text('至少保留一个模型配置'), findsOneWidget);
      expect(gateway.savedHostConfigs, hasLength(1));
      expect(restarts, 1);
      expect(h.controller.errorText, isNull);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });
  });

  group('停止并重启确认框文案', () {
    Future<void> openConfirm(
      WidgetTester tester, {
      required bool turnRunning,
      required bool hasSession,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildShelfTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  key: const ValueKey<String>('open-stop-restart-confirm'),
                  onPressed: () => unawaited(
                    confirmStopAndRestartDialog(
                      context,
                      turnRunning: turnRunning,
                      hasSession: hasSession,
                    ).then<void>((_) {}),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(key('open-stop-restart-confirm'));
      await tester.pumpAndSettle();
    }

    testWidgets('有活动回合且有会话：提示中断回合并丢失会话上下文', (tester) async {
      await openConfirm(tester, turnRunning: true, hasSession: true);
      expect(
        find.text('将中断当前回合并丢失会话上下文，且内嵌 SDK 暂不支持取消单个回合。确定停止并重启？'),
        findsOneWidget,
      );
    });

    testWidgets('空闲但有会话：不误报中断回合，提示会关闭当前会话', (tester) async {
      await openConfirm(tester, turnRunning: false, hasSession: true);
      expect(
        find.text('当前没有进行中的回合；重启会关闭当前会话，重启后需新建会话继续。确定停止并重启？'),
        findsOneWidget,
      );
      expect(find.textContaining('将中断当前回合'), findsNothing);
    });

    testWidgets('空闲且无会话：不提回合并提示无会话', (tester) async {
      await openConfirm(tester, turnRunning: false, hasSession: false);
      expect(find.text('当前没有进行中的回合，也没有打开的会话；确定停止并重启？'), findsOneWidget);
      expect(find.textContaining('将中断当前回合'), findsNothing);
      expect(find.textContaining('会话上下文'), findsNothing);
    });

    testWidgets('有回合但无会话：不误报会话上下文', (tester) async {
      await openConfirm(tester, turnRunning: true, hasSession: false);
      expect(find.text('将中断当前回合，且内嵌 SDK 暂不支持取消单个回合。确定停止并重启？'), findsOneWidget);
      expect(find.textContaining('会话上下文'), findsNothing);
    });
  });

  group('多档案凭据隔离（UI）', () {
    testWidgets('新增模型不显示默认 Key，保存写入派生存储标识且不覆盖 active Key', (tester) async {
      final gateway = FakeSettingsGateway();
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-default-existing';
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        enterEditor: false,
      );

      await tester.tap(key('model-config-add-profile'));
      await tester.pumpAndSettle();
      expect(find.text('添加模型'), findsOneWidget);
      expect(find.textContaining('已保存'), findsNothing);
      expect(find.textContaining('未填写'), findsWidgets);

      await tester.tap(key('model-config-save'));
      await tester.pumpAndSettle();

      final expectedRef = effectiveCredentialStorageRef(
        profileId: 'profile-1',
        credentialRef: AgentModelConfig.defaultCredentialRef,
      );
      expect(expectedRef, isNot('DEEPSEEK_API_KEY'));
      expect(h.gateway.savedHostConfigs, hasLength(1));
      expect(h.gateway.savedHostConfigs.single.modelProfiles, hasLength(2));
      expect(h.gateway.savedHostConfigs.single.activeId, 'default');
      expect(h.gateway.savedKeys, isEmpty);
      expect(h.gateway.apiKeys['DEEPSEEK_API_KEY'], 'sk-default-existing');
      expect(h.gateway.apiKeys[expectedRef], isNull);
      expect(h.controller.errorText, isNull);
    });

    testWidgets('新模型填写 Key 后保存到自己的存储标识，active/default Key 不变', (tester) async {
      final gateway = FakeSettingsGateway();
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-default-existing';
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        enterEditor: false,
      );

      await tester.tap(key('model-config-add-profile'));
      await tester.pumpAndSettle();
      await tester.enterText(key('model-config-model'), 'deepseek-v4-pro');
      await tester.enterText(key('model-config-api-key'), 'sk-new-model');
      await tester.tap(key('model-config-save'));
      await tester.pumpAndSettle();

      final expectedRef = effectiveCredentialStorageRef(
        profileId: 'profile-1',
        credentialRef: AgentModelConfig.defaultCredentialRef,
      );
      expect(h.gateway.savedKeys.single.credentialRef, expectedRef);
      expect(h.gateway.savedKeys.single.value, 'sk-new-model');
      expect(h.gateway.apiKeys['DEEPSEEK_API_KEY'], 'sk-default-existing');
      expect(h.gateway.apiKeys[expectedRef], 'sk-new-model');
      expect(h.gateway.savedHostConfigs.single.activeId, 'default');
    });

    testWidgets('删除档案保留其 Key；再次新增不复用旧 id、不继承旧 Key', (tester) async {
      final oldRef = effectiveCredentialStorageRef(
        profileId: 'profile-1',
        credentialRef: AgentModelConfig.defaultCredentialRef,
      );
      final gateway = FakeSettingsGateway(
        hostConfig: const AgentHostConfig(
          modelProfiles: [
            AgentModelProfile(id: 'default', model: AgentModelConfig()),
            AgentModelProfile(
              id: 'profile-1',
              name: '旧模型',
              model: AgentModelConfig(model: 'deepseek-v4-pro'),
            ),
          ],
          activeId: 'default',
        ),
      );
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-default-existing';
      gateway.apiKeys[oldRef] = 'sk-old-profile';
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        enterEditor: false,
      );

      await tester.tap(key('model-config-delete-profile-1'));
      await tester.pumpAndSettle();
      expect(find.textContaining('不会删除已保存的 API Key'), findsOneWidget);
      await tester.tap(key('model-config-delete-confirm'));
      await tester.pumpAndSettle();

      // 删除保留 Key，不做清除；
      expect(gateway.apiKeys[oldRef], 'sk-old-profile');
      expect(gateway.clearedKeys, isEmpty);
      expect(gateway.hostConfig.modelProfiles, hasLength(1));

      await tester.tap(key('model-config-add-profile'));
      await tester.pumpAndSettle();
      expect(key('model-config-edit-profile-1'), findsNothing);
      expect(find.textContaining('已保存'), findsNothing);
      await tester.tap(key('model-config-save'));
      await tester.pumpAndSettle();

      final saved = gateway.hostConfig.modelProfiles;
      expect(saved.map((p) => p.id), contains('profile-2'));
      expect(saved.map((p) => p.id), isNot(contains('profile-1')));
      final newProfile = saved.firstWhere((p) => p.id == 'profile-2');
      expect(newProfile.credentialStorageRef, isNot(oldRef));
      expect(gateway.apiKeys[newProfile.credentialStorageRef], isNull);
      expect(gateway.apiKeys[oldRef], 'sk-old-profile');
      expect(h.controller.errorText, isNull);
    });

    testWidgets('编辑非 active 档案：不触发重启回调，不影响当前模型与默认 Key', (tester) async {
      final gateway = multiProfileGateway();
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-default-existing';
      gateway.apiKeys['OPENROUTER_API_KEY'] = 'sk-openrouter';
      var callbackCalls = 0;
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
        enterEditor: false,
      );

      await tester.tap(key('model-config-edit-alt'));
      await tester.pumpAndSettle();
      await tester.enterText(key('model-config-model'), 'x/z');
      await tester.tap(key('model-config-save'));
      await tester.pumpAndSettle();

      expect(callbackCalls, 0);
      expect(gateway.hostConfig.activeId, 'default');
      expect(gateway.savedHostConfigs.last.modelProfiles[1].model.model, 'x/z');
      expect(
        gateway.savedHostConfigs.last.modelProfiles[1].model.credentialRef,
        'OPENROUTER_API_KEY',
      );
      expect(gateway.apiKeys['DEEPSEEK_API_KEY'], 'sk-default-existing');
      expect(gateway.apiKeys['OPENROUTER_API_KEY'], 'sk-openrouter');
      expect(h.controller.lastHostConfigRestarted, isFalse);
    });

    testWidgets('编辑档案换地址且旧 Key 未处理：显示中文错误并保留对话框', (tester) async {
      final gateway = multiProfileGateway();
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-default-existing';
      gateway.apiKeys['OPENROUTER_API_KEY'] = 'sk-openrouter';
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        enterEditor: false,
      );

      await tester.tap(key('model-config-edit-alt'));
      await tester.pumpAndSettle();
      await expandAdvanced(tester);
      await tester.enterText(
        key('model-config-base-url'),
        'https://other.example.com',
      );
      await tapSave(tester);

      expect(key('model-config-dialog'), findsOneWidget);
      expect(find.textContaining('不能继续使用原地址保存的 API Key'), findsOneWidget);
      expect(gateway.savedHostConfigs, isEmpty);
      expect(gateway.apiKeys['OPENROUTER_API_KEY'], 'sk-openrouter');
      expect(h.controller.lastHostConfigRestarted, isFalse);
    });

    testWidgets('等价地址不误提示，换 provider 或不同服务根地址仍拦截', (tester) async {
      final gateway = FakeSettingsGateway(
        hostConfig: const AgentHostConfig(
          modelProfiles: [
            AgentModelProfile(id: 'default', model: AgentModelConfig()),
            AgentModelProfile(
              id: 'alt',
              name: '备用',
              model: AgentModelConfig(
                provider: 'openrouter',
                model: 'x/y',
                baseURL: 'https://API.Example.com/',
                credentialRef: 'OPENROUTER_API_KEY',
              ),
            ),
          ],
          activeId: 'default',
        ),
      );
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-default-existing';
      gateway.apiKeys['OPENROUTER_API_KEY'] = 'sk-openrouter';
      var callbackCalls = 0;
      await openModelConfig(
        tester,
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
        enterEditor: false,
      );

      await tester.tap(key('model-config-edit-alt'));
      await tester.pumpAndSettle();
      await expandAdvanced(tester);
      expect(find.textContaining('已更换提供方或 Base URL'), findsNothing);

      // 域名小写 + 默认端口 + 尾斜杠与初始地址等价：不显示换地址警告。
      await tester.enterText(
        key('model-config-base-url'),
        'https://api.example.com:443/',
      );
      await tester.pump();
      expect(find.textContaining('已更换提供方或 Base URL'), findsNothing);
      expect(find.textContaining('已保存的 API Key 不会回显'), findsOneWidget);

      // 换 provider：提示并要求重输或先清除，保存被拦截。
      await tester.enterText(key('model-config-provider'), 'anthropic');
      await tester.pump();
      expect(find.textContaining('已更换提供方或 Base URL'), findsOneWidget);
      await tapSave(tester);
      expect(key('model-config-dialog'), findsOneWidget);
      expect(find.textContaining('不能继续使用原地址保存的 API Key'), findsOneWidget);
      expect(gateway.savedHostConfigs, isEmpty);
      expect(gateway.apiKeys['OPENROUTER_API_KEY'], 'sk-openrouter');

      // 换不同服务根地址（scheme 不同）：仍然提示并拦截。
      await tester.enterText(key('model-config-provider'), 'openrouter');
      await tester.enterText(
        key('model-config-base-url'),
        'http://api.example.com',
      );
      await tester.pump();
      expect(find.textContaining('已更换提供方或 Base URL'), findsOneWidget);
      await tapSave(tester);
      expect(key('model-config-dialog'), findsOneWidget);
      expect(gateway.savedHostConfigs, isEmpty);
      expect(gateway.apiKeys['OPENROUTER_API_KEY'], 'sk-openrouter');

      // 改回等价地址：不误提示，允许保存且不触发非 active 重启。
      await tester.enterText(
        key('model-config-base-url'),
        'https://api.example.com',
      );
      await tester.pump();
      expect(find.textContaining('已更换提供方或 Base URL'), findsNothing);
      await tapSave(tester);
      expect(key('model-config-dialog'), findsNothing);
      expect(gateway.savedHostConfigs, hasLength(1));
      expect(
        gateway.hostConfig.modelProfiles[1].model.baseURL,
        'https://api.example.com',
      );
      expect(
        gateway.hostConfig.modelProfiles[1].model.credentialRef,
        'OPENROUTER_API_KEY',
      );
      expect(gateway.apiKeys['OPENROUTER_API_KEY'], 'sk-openrouter');
      expect(gateway.apiKeys['DEEPSEEK_API_KEY'], 'sk-default-existing');
      expect(callbackCalls, 0);
    });

    testWidgets('保存写入失败：回滚配置与 Key 并在界面提示失败', (tester) async {
      final gateway = FakeSettingsGateway()..failSaveApiKey = true;
      final h = await openModelConfig(tester, gateway: gateway);
      await tester.enterText(key('model-config-model'), 'deepseek-v4-pro');
      await tester.enterText(key('model-config-api-key'), 'sk-should-fail');
      await tapSave(tester);

      expect(key('model-config-dialog'), findsOneWidget);
      expect(find.textContaining('保存模型配置失败'), findsWidgets);
      expect(gateway.hostConfig, AgentHostConfig.defaults());
      expect(gateway.apiKeys, isEmpty);
      expect(gateway.savedKeys, isEmpty);
      expect(h.controller.lastHostConfigRestarted, isFalse);
    });

    testWidgets('删除当前模型：激活剩余档案并触发重启', (tester) async {
      final gateway = FakeSettingsGateway(
        hostConfig: const AgentHostConfig(
          modelProfiles: [
            AgentModelProfile(id: 'default', model: AgentModelConfig()),
            AgentModelProfile(
              id: 'profile-1',
              name: '备用',
              model: AgentModelConfig(
                provider: 'openrouter',
                model: 'x/y',
                credentialRef: 'OPENROUTER_API_KEY',
              ),
            ),
          ],
          activeId: 'default',
        ),
      );
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-default-existing';
      gateway.apiKeys['OPENROUTER_API_KEY'] = 'sk-openrouter';
      var callbackCalls = 0;
      final h = await openModelConfig(
        tester,
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
        enterEditor: false,
      );

      await tester.tap(key('model-config-delete-default'));
      await tester.pumpAndSettle();
      await tester.tap(key('model-config-delete-confirm'));
      await tester.pumpAndSettle();

      expect(callbackCalls, 1);
      expect(gateway.hostConfig.activeId, 'profile-1');
      expect(gateway.hostConfig.modelProfiles.single.id, 'profile-1');
      expect(gateway.apiKeys['DEEPSEEK_API_KEY'], 'sk-default-existing');
      expect(h.controller.lastHostConfigRestarted, isTrue);
    });
  });
}

/// 可挂起保存的网关：模拟保存写入在途（_saving 为 true）的窗口。
class _PendingSaveGateway extends FakeSettingsGateway {
  final Completer<void> enteredSave = Completer<void>();
  final Completer<void> finishSaveGate = Completer<void>();

  @override
  Future<void> saveHostConfig(AgentHostConfig config) async {
    if (!enteredSave.isCompleted) enteredSave.complete();
    await finishSaveGate.future;
    await super.saveHostConfig(config);
  }

  @override
  Future<void> saveConfig(AgentModelConfig config) async {
    if (!enteredSave.isCompleted) enteredSave.complete();
    await finishSaveGate.future;
    await super.saveConfig(config);
  }
}
