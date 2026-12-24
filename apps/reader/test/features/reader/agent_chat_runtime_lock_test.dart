/// 内嵌 Agent 会话页（[AgentChatPage]）运行时切换锁的 widget 测试：
/// 锁定期间顶栏 / 侧栏 / 会话 sheet / 空状态的"新建会话""模型配置""切换会话"
/// 等入口与控制器同步禁用（避免点了没反应），发送区显示锁定原因，解锁后恢复。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/features/reader/presentation/agent_chat/agent_chat_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:material_ui/material_ui.dart';

import 'agent_chat_test_support.dart';

const String kLockedReason = '正在切换内嵌 Agent 运行时，请稍候';

Finder key(String value) => find.byKey(ValueKey<String>(value));

typedef LockHarness = ({
  AgentChatController controller,
  FakeAgentHost host,
  FakeAgentSessionStore store,
});

Future<LockHarness> pumpLockChat(
  WidgetTester tester, {
  required FakeAgentSessionStore store,
  FakeAgentHost? host,
  Size surface = const Size(1280, 900),
  VoidCallback? onOpenModelConfig,
}) async {
  final resolvedHost = host ?? FakeAgentHost();
  final controller = buildTestController(host: resolvedHost, store: store);
  addTearDown(controller.dispose);
  tester.view.physicalSize = surface;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      home: AgentChatPage(
        controller: controller,
        onOpenModelConfig: onOpenModelConfig,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (controller: controller, host: resolvedHost, store: store);
}

/// 让种子会话 s1 / s2 都能被打开（FakeAgentHost 默认 openSession 会抛错）。
void wireOpenSession(FakeAgentHost host, FakeAgentSessionStore store) {
  host.onOpenSession = (id) async => SessionOpenResult(
    session: store.sessions[id]!,
    contextState: AgentSessionContextState.active,
    resumed: true,
  );
}

/// compact 顶栏的图标按钮把 key 挂在 [_HeaderIconButton] 上，这里取出内部 IconButton。
IconButton headerIconButton(WidgetTester tester, Finder target) {
  return tester.widget<IconButton>(
    find.descendant(of: target, matching: find.byType(IconButton)),
  );
}

void main() {
  group('运行时切换锁', () {
    testWidgets('宽屏：锁定期间侧栏新建 / 顶栏新建 / 模型配置 / 切换会话全部禁用且点击无效，解锁后恢复', (
      tester,
    ) async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '书源调试'));
      store.seedSession(makeSummary(id: 's2', title: '第二个会话'));
      store.seedEvents('s1', <AgentSessionEventRecord>[userRecord(1, '帮我写个书源')]);
      final host = FakeAgentHost();
      wireOpenSession(host, store);
      final chat = await pumpLockChat(tester, store: store, host: host);
      expect(chat.controller.initialized, isTrue);

      // 锁定前入口都可用。
      expect(tester.widget<TextButton>(key('agent-chat-sidebar-new')).onPressed, isNotNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-new-session')).onPressed, isNotNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-model-config')).onPressed, isNotNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-stop')).onPressed, isNotNull);

      expect(chat.controller.tryLockForRuntimeSwap(), isTrue);
      await tester.pump();
      expect(chat.controller.runtimeSwapLocked, isTrue);

      // 所有新建 / 配置 / 停止入口同步禁用。
      expect(tester.widget<TextButton>(key('agent-chat-sidebar-new')).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-new-session')).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-model-config')).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-stop')).onPressed, isNull);

      // 点击这些入口不会产生任何动作（不会静默丢事件）。
      await tester.tap(key('agent-chat-sidebar-new'), warnIfMissed: false);
      await tester.tap(key('agent-chat-new-session'), warnIfMissed: false);
      await tester.tap(key('agent-chat-model-config'), warnIfMissed: false);
      await tester.tap(key('agent-chat-session-s2'), warnIfMissed: false);
      await tester.pump();
      expect(chat.host.newSessionCalls, 0);
      expect(chat.host.openedSessionIds, isEmpty);
      expect(chat.controller.currentSessionId, isNull);

      // 发送区显示锁定原因并禁用发送按钮。
      await tester.enterText(key('agent-chat-input'), '你好');
      await tester.pump();
      expect(
        tester.widget<Text>(key('agent-chat-send-disabled-reason')).data,
        kLockedReason,
      );
      expect(tester.widget<FilledButton>(key('agent-chat-send')).onPressed, isNull);

      // 解锁后入口恢复可用，切换会话生效。
      chat.controller.unlockRuntimeSwap();
      await tester.pump();
      expect(tester.widget<TextButton>(key('agent-chat-sidebar-new')).onPressed, isNotNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-new-session')).onPressed, isNotNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-model-config')).onPressed, isNotNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-stop')).onPressed, isNotNull);

      await tester.tap(key('agent-chat-session-s2'));
      await tester.pumpAndSettle();
      expect(chat.controller.currentSessionId, 's2');

      await tester.tap(key('agent-chat-new-session'));
      await tester.pumpAndSettle();
      expect(chat.host.newSessionCalls, 1);
    });

    testWidgets('宽屏空存储：锁定时空状态与侧栏空列表的新建按钮均禁用，解锁后恢复', (tester) async {
      final chat = await pumpLockChat(tester, store: FakeAgentSessionStore());

      expect(tester.widget<FilledButton>(key('agent-chat-empty-new')).onPressed, isNotNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-list-empty-new')).onPressed, isNotNull);

      expect(chat.controller.tryLockForRuntimeSwap(), isTrue);
      await tester.pump();

      expect(tester.widget<FilledButton>(key('agent-chat-empty-new')).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-list-empty-new')).onPressed, isNull);
      await tester.tap(key('agent-chat-empty-new'), warnIfMissed: false);
      await tester.tap(key('agent-chat-list-empty-new'), warnIfMissed: false);
      await tester.pump();
      expect(chat.host.newSessionCalls, 0);

      chat.controller.unlockRuntimeSwap();
      await tester.pump();
      expect(tester.widget<FilledButton>(key('agent-chat-empty-new')).onPressed, isNotNull);
      expect(tester.widget<OutlinedButton>(key('agent-chat-list-empty-new')).onPressed, isNotNull);
      await tester.tap(key('agent-chat-empty-new'));
      await tester.pumpAndSettle();
      expect(chat.host.newSessionCalls, 1);
    });

    testWidgets('compact：锁定期间顶栏图标按钮与底部会话 sheet 内的新建 / 会话条目禁用，解锁后恢复', (
      tester,
    ) async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '书源调试'));
      store.seedSession(makeSummary(id: 's2', title: '第二个会话'));
      store.seedEvents('s1', <AgentSessionEventRecord>[userRecord(1, '帮我写个书源')]);
      final host = FakeAgentHost();
      wireOpenSession(host, store);
      final chat = await pumpLockChat(tester, store: store, host: host, surface: const Size(320, 640));
      expect(key('agent-chat-sidebar-new'), findsNothing);

      expect(headerIconButton(tester, key('agent-chat-new-session')).onPressed, isNotNull);
      expect(headerIconButton(tester, key('agent-chat-model-config')).onPressed, isNotNull);
      expect(headerIconButton(tester, key('agent-chat-stop')).onPressed, isNotNull);

      expect(chat.controller.tryLockForRuntimeSwap(), isTrue);
      await tester.pump();

      expect(headerIconButton(tester, key('agent-chat-new-session')).onPressed, isNull);
      expect(headerIconButton(tester, key('agent-chat-model-config')).onPressed, isNull);
      expect(headerIconButton(tester, key('agent-chat-stop')).onPressed, isNull);
      await tester.tap(key('agent-chat-new-session'), warnIfMissed: false);
      await tester.pump();
      expect(chat.host.newSessionCalls, 0);

      // 会话列表入口仍可打开，但 sheet 内的新建与会话条目同步禁用。
      await tester.tap(key('agent-chat-sessions-toggle'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextButton>(key('agent-chat-sheet-new-session')).onPressed, isNull);
      await tester.tap(key('agent-chat-sheet-new-session'), warnIfMissed: false);
      await tester.tap(key('agent-chat-session-s2'), warnIfMissed: false);
      await tester.pump();
      expect(chat.host.newSessionCalls, 0);
      expect(chat.host.openedSessionIds, isEmpty);
      expect(chat.controller.currentSessionId, isNull);
      // 禁用点击不会让 sheet 关闭。
      expect(key('agent-chat-sheet-new-session'), findsOneWidget);

      // 关闭 sheet，解锁后顶栏新建恢复可用。
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byTooltip('关闭'),
        ),
      );
      await tester.pumpAndSettle();
      expect(key('agent-chat-sheet-new-session'), findsNothing);

      chat.controller.unlockRuntimeSwap();
      await tester.pump();
      expect(headerIconButton(tester, key('agent-chat-new-session')).onPressed, isNotNull);
      expect(headerIconButton(tester, key('agent-chat-model-config')).onPressed, isNotNull);
      await tester.tap(key('agent-chat-new-session'));
      await tester.pumpAndSettle();
      expect(chat.host.newSessionCalls, 1);
      expect(chat.controller.currentSessionId, 'session-1');
      expect(tester.takeException(), isNull);
    });

    testWidgets('宽屏：锁定期间消息内「打开模型配置」给出提示而非无反应；解锁后可打开', (tester) async {
      var externalCalls = 0;
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '书源调试'));
      store.seedEvents('s1', <AgentSessionEventRecord>[
        turnStartedRecord(1),
        turnEndedRecord(2, kind: 'error', errorCode: 'MISSING_CREDENTIAL', errorMessage: 'no key'),
      ]);
      final host = FakeAgentHost();
      wireOpenSession(host, store);
      final chat = await pumpLockChat(
        tester,
        store: store,
        host: host,
        onOpenModelConfig: () => externalCalls++,
      );
      await tester.tap(key('agent-chat-session-s1'));
      await tester.pumpAndSettle();
      expect(find.text(kMissingCredentialMessage), findsOneWidget);
      expect(key('agent-chat-notice-open-model-config'), findsOneWidget);

      expect(chat.controller.tryLockForRuntimeSwap(), isTrue);
      await tester.pump();
      expect(tester.widget<OutlinedButton>(key('agent-chat-model-config')).onPressed, isNull);

      await tester.tap(key('agent-chat-notice-open-model-config'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(externalCalls, 0);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text(kLockedReason),
        ),
        findsOneWidget,
      );

      chat.controller.unlockRuntimeSwap();
      await tester.pumpAndSettle();
      await tester.tap(key('agent-chat-notice-open-model-config'));
      await tester.pump();
      expect(externalCalls, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('compact 320×640 + 1.8 倍字体：锁定时不溢出、原因可见', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '书源调试'));
      final chat = await pumpLockChat(tester, store: store, surface: const Size(320, 640));

      expect(chat.controller.tryLockForRuntimeSwap(), isTrue);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.widget<Text>(key('agent-chat-send-disabled-reason')).data,
        kLockedReason,
      );
      expect(headerIconButton(tester, key('agent-chat-new-session')).onPressed, isNull);

      chat.controller.unlockRuntimeSwap();
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
