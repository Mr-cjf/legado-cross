/// 内嵌 Agent 会话页（[AgentChatPage]/[AgentChatView]）widget 测试：
/// 用真实 [AgentChatController] + fake host/store/gateway 驱动，不启动任何进程或 IO。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/features/reader/presentation/agent_chat/agent_chat_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:material_ui/material_ui.dart';

import 'agent_chat_test_support.dart';

// ---------------------------------------------------------------------------
// 测试辅助
// ---------------------------------------------------------------------------

Finder key(String value) => find.byKey(ValueKey<String>(value));

typedef ChatHarness = ({
  AgentChatController controller,
  FakeAgentHost host,
  FakeAgentSessionStore store,
  FakeSettingsGateway gateway,
});

ChatHarness makeChat({
  FakeAgentHost? host,
  FakeAgentSessionStore? store,
  FakeSettingsGateway? gateway,
  Future<void> Function()? onModelConfigSaved,
}) {
  final resolvedHost = host ?? FakeAgentHost();
  final resolvedStore = store ?? FakeAgentSessionStore();
  final resolvedGateway = gateway ?? FakeSettingsGateway();
  final controller = buildTestController(
    host: resolvedHost,
    store: resolvedStore,
    gateway: resolvedGateway,
    onModelConfigSaved: onModelConfigSaved,
  );
  addTearDown(controller.dispose);
  return (
    controller: controller,
    host: resolvedHost,
    store: resolvedStore,
    gateway: resolvedGateway,
  );
}

Future<void> pumpChat(
  WidgetTester tester,
  AgentChatController controller, {
  VoidCallback? onBack,
  VoidCallback? onOpenModelConfig,
  Size surface = const Size(1280, 900),
}) async {
  tester.view.physicalSize = surface;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildShelfTheme(),
      home: AgentChatPage(
        controller: controller,
        onBack: onBack,
        onOpenModelConfig: onOpenModelConfig,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

bool sendEnabled(WidgetTester tester) {
  final button = tester.widget<FilledButton>(key('agent-chat-send'));
  return button.onPressed != null;
}

/// 新建一个空会话并把常见事件构造器挂在当前会话 id 上。
Future<ChatHarness> newChatWithSession(WidgetTester tester) async {
  final chat = makeChat();
  await pumpChat(tester, chat.controller);
  await tester.tap(key('agent-chat-empty-new'));
  await tester.pumpAndSettle();
  return chat;
}

ApprovalRequested approvalEvent({
  String requestId = 'req-1',
  String sessionId = 's1',
  String toolName = 'mcp_source_draft',
  String reason = '将写入书源草案',
  String? callId = 'call-1',
}) => ApprovalRequested(
  at: kTestNow,
  requestId: RpcRequestId.fromWire(requestId),
  approvalEventId: 'evt-$requestId',
  sessionId: sessionId,
  toolName: toolName,
  callId: callId,
  reason: reason,
);

QuestionAsked questionEvent({
  String requestId = 'q-req-1',
  String sessionId = 's1',
  List<AgentQuestion>? questions,
}) => QuestionAsked(
  at: kTestNow,
  requestId: RpcRequestId.fromWire(requestId),
  businessRequestId: 'biz-1',
  sessionId: sessionId,
  questions:
      questions ??
      const <AgentQuestion>[
        AgentQuestion(
          id: 'q1',
          question: '要创建为哪种书源？',
          header: '书源类型',
          options: <AgentQuestionOption>[
            AgentQuestionOption(label: '小说'),
            AgentQuestionOption(label: '漫画'),
          ],
        ),
      ],
);

SessionTurnStarted turnStartedEvent({String sessionId = 's1'}) =>
    SessionTurnStarted(at: kTestNow, sessionId: sessionId, turn: 1);

SessionTurnEnded turnEndedEvent({
  String sessionId = 's1',
  SessionTurnEndKind kind = SessionTurnEndKind.completed,
  String? errorCode,
  String? errorMessage,
}) => SessionTurnEnded(
  at: kTestNow,
  sessionId: sessionId,
  turn: 1,
  kind: kind,
  rawKind: kind.name,
  errorCode: errorCode,
  errorMessage: errorMessage,
);

AssistantMessage assistantEvent({
  String sessionId = 's1',
  String messageId = 'm1',
  String text = '好的，我来帮你创建书源。',
}) => AssistantMessage(
  at: kTestNow,
  sessionId: sessionId,
  turn: 1,
  step: 1,
  messageId: messageId,
  text: text,
  toolCalls: const <AssistantToolCall>[],
);

/// 让宿主事件流经控制器内部串行队列落入 UI（widget 测试里用 pump 驱动，不用真实延时）。
Future<void> flush(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(Duration.zero);
  }
}

// ---------------------------------------------------------------------------
// 空状态 / 新建 / 打开会话
// ---------------------------------------------------------------------------

void main() {
  group('空状态与新建会话', () {
    testWidgets('空存储显示空状态；点击新建会话后进入对话区', (tester) async {
      final chat = makeChat();
      await pumpChat(tester, chat.controller);

      expect(chat.controller.initialized, isTrue);
      expect(find.text('开始与内嵌 Agent 对话'), findsOneWidget);
      expect(
        find.text(
          'dsh Agent 可在此帮你生成与调试书源草案；确认保存请到书架的「Agent 接入」→「书源草案」→「确认保存」。',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('书源面板'), findsNothing);
      expect(key('agent-chat-empty-new'), findsOneWidget);
      expect(key('agent-chat-input'), findsOneWidget);
      expect(key('agent-chat-send-disabled-reason'), findsOneWidget);
      expect(find.text('请先新建或打开一个会话'), findsOneWidget);
      expect(sendEnabled(tester), isFalse);

      await tester.tap(key('agent-chat-empty-new'));
      await tester.pumpAndSettle();

      expect(chat.host.newSessionCalls, 1);
      expect(chat.controller.currentSessionId, 'session-1');
      expect(find.text('开始与内嵌 Agent 对话'), findsNothing);
      expect(key('agent-chat-input'), findsOneWidget);
      expect(find.text('可以开始对话了'), findsOneWidget);
      expect(
        find.text(
          '在内嵌模式中，dsh Agent 可直接调用本机 MCP 工具创建书源草案；确认保存请到书架的「Agent 接入」→「书源草案」→「确认保存」。',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('书源面板'), findsNothing);
      expect(find.text('试试这些指令'), findsOneWidget);
      expect(sendEnabled(tester), isFalse);
    });

    testWidgets('窄屏 320×640 textScale 1.8：空状态与对话空状态引导文案不溢出', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final chat = makeChat();
      await pumpChat(tester, chat.controller, surface: const Size(320, 640));
      expect(tester.takeException(), isNull);
      expect(
        find.text(
          'dsh Agent 可在此帮你生成与调试书源草案；确认保存请到书架的「Agent 接入」→「书源草案」→「确认保存」。',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('书源面板'), findsNothing);

      await tester.ensureVisible(key('agent-chat-empty-new'));
      await tester.tap(key('agent-chat-empty-new'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.text(
          '在内嵌模式中，dsh Agent 可直接调用本机 MCP 工具创建书源草案；确认保存请到书架的「Agent 接入」→「书源草案」→「确认保存」。',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('书源面板'), findsNothing);
    });

    testWidgets('已有会话：宽屏侧栏列出会话，点击打开并渲染历史事件', (tester) async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '书源调试'));
      store.seedEvents('s1', <AgentSessionEventRecord>[
        userRecord(1, '帮我写个书源'),
        assistantRecord(2, '好的，先看看目标站点。', messageId: 'm1'),
      ]);
      final host = FakeAgentHost();
      final opened = <String>[];
      host.onOpenSession = (id) async {
        opened.add(id);
        return SessionOpenResult(
          session: store.sessions[id]!,
          contextState: AgentSessionContextState.active,
          resumed: true,
        );
      };
      final chat = makeChat(host: host, store: store);
      await pumpChat(tester, chat.controller);

      // 不自动打开：空状态 + 侧栏会话项
      expect(chat.controller.currentSessionId, isNull);
      expect(find.text('从会话列表选择一个会话，或新建会话开始。'), findsOneWidget);
      expect(key('agent-chat-sidebar-new'), findsOneWidget);
      expect(key('agent-chat-session-s1'), findsOneWidget);

      await tester.tap(key('agent-chat-session-s1'));
      await tester.pumpAndSettle();

      expect(opened, <String>['s1']);
      expect(chat.controller.currentSessionId, 's1');
      expect(find.text('帮我写个书源'), findsOneWidget);
      expect(find.text('好的，先看看目标站点。'), findsOneWidget);
      expect(find.text('可以开始对话了'), findsNothing);
      expect(chat.controller.sendDisabledReason, isNull);
    });

    testWidgets('新建会话失败：错误条显示原因且保持空状态', (tester) async {
      final host = FakeAgentHost();
      host.onNewSession = () async =>
          throw AgentHostException(AgentHostErrorCode.hostBusy, '宿主正忙');
      final chat = makeChat(host: host);
      await pumpChat(tester, chat.controller);

      await tester.tap(key('agent-chat-empty-new'));
      await tester.pumpAndSettle();

      expect(key('agent-chat-error-bar'), findsOneWidget);
      expect(find.textContaining('新建会话失败'), findsOneWidget);
      expect(find.textContaining('宿主正忙'), findsOneWidget);
      expect(chat.controller.currentSessionId, isNull);
      expect(find.text('开始与内嵌 Agent 对话'), findsOneWidget);

      await tester.tap(key('agent-chat-error-close'));
      await tester.pump();
      expect(key('agent-chat-error-bar'), findsNothing);
    });
  });

  // -------------------------------------------------------------------------
  // 对话渲染 / 工具卡
  // -------------------------------------------------------------------------

  group('对话渲染', () {
    testWidgets('历史事件渲染：用户/助手气泡、工具卡状态、孤立结果卡与缺失凭证提示', (tester) async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '书源调试'));
      store.seedEvents('s1', <AgentSessionEventRecord>[
        userRecord(1, '帮我创建书源'),
        assistantRecord(2, '好的，正在生成。', messageId: 'm1'),
        toolCallRecord(3, callId: 'call-ok', toolName: 'mcp_source_draft'),
        toolResultRecord(4, callId: 'call-ok', textPreview: '{"ok":true}'),
        toolCallRecord(5, callId: 'call-bad', toolName: 'mcp_check', argumentsPreview: '{}'),
        toolResultRecord(6, callId: 'call-bad', isError: true, textPreview: '工具执行失败'),
        toolResultRecord(7, callId: 'call-orphan', isError: true, textPreview: '孤儿结果'),
        turnStartedRecord(8),
        turnEndedRecord(9, kind: 'error', errorCode: 'MISSING_CREDENTIAL', errorMessage: 'no key'),
      ]);
      final host = FakeAgentHost();
      host.onOpenSession = (id) async => SessionOpenResult(
        session: store.sessions[id]!,
        contextState: AgentSessionContextState.active,
        resumed: true,
      );
      final chat = makeChat(host: host, store: store);
      await pumpChat(tester, chat.controller);
      await tester.tap(key('agent-chat-session-s1'));
      await tester.pumpAndSettle();

      expect(find.text('帮我创建书源'), findsOneWidget);
      expect(find.text('好的，正在生成。'), findsOneWidget);

      Finder inTool(String callId, String text) => find.descendant(
        of: key('agent-chat-tool-$callId'),
        matching: find.text(text),
      );
      expect(inTool('call-ok', 'mcp_source_draft'), findsOneWidget);
      expect(inTool('call-ok', '成功'), findsOneWidget);
      expect(inTool('call-ok', '{"ok":true}'), findsOneWidget);
      expect(inTool('call-bad', '失败'), findsOneWidget);
      expect(inTool('call-bad', '工具执行失败'), findsOneWidget);
      expect(inTool('call-orphan', '失败'), findsOneWidget);
      expect(inTool('call-orphan', '孤儿结果'), findsOneWidget);

      // turn.ended error(MISSING_CREDENTIAL) → 中文提示行 + 可打开模型配置
      expect(find.text(kMissingCredentialMessage), findsOneWidget);
      expect(key('agent-chat-notice-open-model-config'), findsOneWidget);
      // 回合已结束：不在思考中，输入可用
      expect(find.text('Agent 正在思考…'), findsNothing);
      expect(chat.controller.turnRunning, isFalse);
    });

    testWidgets('点击工具卡展开参数与结果全文', (tester) async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '书源调试'));
      store.seedEvents('s1', <AgentSessionEventRecord>[
        toolCallRecord(
          1,
          callId: 'call-1',
          argumentsPreview: '{"title":"测试书源","url":"https://example.com"}',
        ),
        toolResultRecord(2, callId: 'call-1', textPreview: '{"saved":true}'),
      ]);
      final host = FakeAgentHost();
      host.onOpenSession = (id) async => SessionOpenResult(
        session: store.sessions[id]!,
        contextState: AgentSessionContextState.active,
        resumed: true,
      );
      final chat = makeChat(host: host, store: store);
      await pumpChat(tester, chat.controller);
      await tester.tap(key('agent-chat-session-s1'));
      await tester.pumpAndSettle();

      expect(find.text('参数'), findsNothing);
      expect(find.text('结果'), findsNothing);

      // 点工具名（头部 InkWell 内）切换；展开后卡片变高，卡片中心会落在代码块上，不能点整个卡片。
      final header = find.descendant(
        of: key('agent-chat-tool-call-1'),
        matching: find.text('mcp_source_draft'),
      );
      await tester.tap(header);
      await tester.pumpAndSettle();

      expect(find.text('参数'), findsOneWidget);
      expect(find.text('结果'), findsOneWidget);
      expect(find.text('{"title":"测试书源","url":"https://example.com"}'), findsWidgets);

      await tester.tap(header);
      await tester.pumpAndSettle();
      expect(find.text('参数'), findsNothing);
      expect(find.text('结果'), findsNothing);
    });

    testWidgets('发送消息 → 本地落盘、宿主 prompt、回合运行行与回复渲染', (tester) async {
      final chat = await newChatWithSession(tester);
      final sid = chat.controller.currentSessionId!;

      await tester.enterText(key('agent-chat-input'), '帮我创建一个书源');
      await tester.pump();
      expect(sendEnabled(tester), isTrue);

      await tester.tap(key('agent-chat-send'));
      await tester.pumpAndSettle();

      expect(chat.host.prompts, hasLength(1));
      expect(chat.host.prompts.single.sessionId, sid);
      expect(chat.host.prompts.single.text, '帮我创建一个书源');
      expect(chat.controller.turnRunning, isTrue);
      expect(find.text('帮我创建一个书源'), findsOneWidget);
      expect(find.text('Agent 正在思考…'), findsOneWidget);
      expect(key('agent-chat-send-disabled-reason'), findsOneWidget);
      expect(find.text('回合进行中…（内嵌模式暂不支持取消）'), findsOneWidget);
      // 输入框已清空
      final input = tester.widget<TextField>(key('agent-chat-input'));
      expect(input.controller!.text, isEmpty);
      expect(sendEnabled(tester), isFalse);

      chat.host.emit(assistantEvent(sessionId: sid, text: '好的，稍等。'));
      await flush(tester);
      expect(find.text('好的，稍等。'), findsOneWidget);

      chat.host.emit(turnEndedEvent(sessionId: sid));
      await flush(tester);

      expect(chat.controller.turnRunning, isFalse);
      expect(find.text('Agent 正在思考…'), findsNothing);
      expect(key('agent-chat-send-disabled-reason'), findsNothing);
      // 输入仍为空：发送禁用，输入文字后启用
      await tester.enterText(key('agent-chat-input'), '再看看');
      await tester.pump();
      expect(sendEnabled(tester), isTrue);
    });

    testWidgets('发送失败：已发消息保留、显示错误文案且不悬挂', (tester) async {
      final chat = await newChatWithSession(tester);
      chat.host.onPrompt = (sessionId, text) async =>
          throw AgentHostException(AgentHostErrorCode.rpcError, '模型连接超时');

      await tester.enterText(key('agent-chat-input'), '第一条');
      await tester.pump();
      await tester.tap(key('agent-chat-send'));
      await tester.pumpAndSettle();

      expect(chat.controller.turnRunning, isFalse);
      expect(key('agent-chat-error-bar'), findsOneWidget);
      expect(find.textContaining('发送失败'), findsOneWidget);
      expect(find.textContaining('模型连接超时'), findsOneWidget);
      expect(chat.controller.events.any((e) => e.type == AgentSessionEventType.userMessage), isTrue);
      // 本地落盘的 user.message 是新会话第一条事件（seq=1）→ itemKey 为 user-1。
      expect(find.byKey(const ValueKey<String>('agent-chat-item-user-1')), findsOneWidget);
      expect(find.text('第一条'), findsOneWidget);
    });

    testWidgets('点击快捷指令把文本填入输入框', (tester) async {
      final chat = await newChatWithSession(tester);
      await tester.tap(key('agent-chat-suggestion-0'));
      await tester.pumpAndSettle();

      final input = tester.widget<TextField>(key('agent-chat-input'));
      expect(input.controller!.text.trim(), isNotEmpty);
      expect(sendEnabled(tester), isTrue);
      expect(chat.host.prompts, isEmpty);
    });

    testWidgets('回合错误与消息流提示同文案时不在 errorBar 重复显示', (tester) async {
      final chat = await newChatWithSession(tester);
      final sid = chat.controller.currentSessionId!;
      chat.host.emit(turnStartedEvent(sessionId: sid));
      await tester.pump();
      chat.host.emit(
        turnEndedEvent(
          sessionId: sid,
          kind: SessionTurnEndKind.error,
          errorCode: 'HOST_ERROR',
          errorMessage: '模型服务暂时不可用',
        ),
      );
      await flush(tester);
      await tester.pump();

      // 消息流错误提示行有且仅有一处；errorBar 不再重复同一文案。
      expect(find.text('模型服务暂时不可用'), findsOneWidget);
      expect(key('agent-chat-error-bar'), findsNothing);
    });
  });

  // -------------------------------------------------------------------------
  // 滚动跟随 / 回到底部
  // -------------------------------------------------------------------------

  group('滚动跟随与回到底部', () {
    Future<ChatHarness> openLongSession(WidgetTester tester) async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '长对话'));
      store.seedEvents('s1', <AgentSessionEventRecord>[
        for (var i = 1; i <= 24; i++) ...[
          userRecord(i * 2 - 1, '用户消息 $i'),
          assistantRecord(i * 2, '助手回复 $i：${'这是一段较长的回复内容。' * 4}', messageId: 'm$i'),
        ],
      ]);
      final host = FakeAgentHost();
      host.onOpenSession = (id) async => SessionOpenResult(
        session: store.sessions[id]!,
        contextState: AgentSessionContextState.active,
        resumed: true,
      );
      final chat = makeChat(host: host, store: store);
      await pumpChat(tester, chat.controller);
      await tester.tap(key('agent-chat-session-s1'));
      await tester.pumpAndSettle();
      return chat;
    }

    ScrollController messagesController(WidgetTester tester) =>
        tester.widget<ListView>(key('agent-chat-messages')).controller!;

    testWidgets('上翻查看历史时新事件不拉回；点「回到底部」回底并恢复自动跟随', (tester) async {
      final chat = await openLongSession(tester);
      final scroll = messagesController(tester);
      expect(scroll.position.maxScrollExtent, greaterThan(200));
      expect(scroll.position.pixels, greaterThan(scroll.position.maxScrollExtent - 80));
      expect(key('agent-chat-jump-bottom'), findsNothing);

      // 用户上翻查看历史
      await tester.drag(key('agent-chat-messages'), const Offset(0, 600));
      await tester.pumpAndSettle();
      final before = scroll.position.pixels;
      expect(before, lessThan(scroll.position.maxScrollExtent - 80));
      expect(key('agent-chat-jump-bottom'), findsOneWidget);
      expect(find.byTooltip('回到底部'), findsOneWidget);

      // 新事件到达：不把正在看历史的用户拉回底部
      chat.host.emit(
        assistantEvent(sessionId: 's1', messageId: 'm-new-1', text: '新到达的回复一'),
      );
      await flush(tester);
      await tester.pumpAndSettle();

      expect(scroll.position.pixels, before);
      expect(key('agent-chat-jump-bottom'), findsOneWidget);

      // 点「回到底部」：回底、按钮消失并恢复自动跟随
      await tester.tap(key('agent-chat-jump-bottom'));
      await tester.pumpAndSettle();

      expect(key('agent-chat-jump-bottom'), findsNothing);
      expect(scroll.position.pixels, greaterThan(scroll.position.maxScrollExtent - 80));
      expect(find.text('新到达的回复一'), findsOneWidget);

      chat.host.emit(
        assistantEvent(sessionId: 's1', messageId: 'm-new-2', text: '新到达的回复二'),
      );
      await flush(tester);
      await tester.pumpAndSettle();

      expect(key('agent-chat-jump-bottom'), findsNothing);
      expect(scroll.position.pixels, greaterThan(scroll.position.maxScrollExtent - 80));
      expect(find.text('新到达的回复二'), findsOneWidget);
    });

    testWidgets('上翻后自己发送消息：强制回底并恢复自动跟随', (tester) async {
      final chat = await openLongSession(tester);
      final scroll = messagesController(tester);

      await tester.drag(key('agent-chat-messages'), const Offset(0, 600));
      await tester.pumpAndSettle();
      expect(key('agent-chat-jump-bottom'), findsOneWidget);

      await tester.enterText(key('agent-chat-input'), '再补一条');
      await tester.pump();
      await tester.tap(key('agent-chat-send'));
      await tester.pumpAndSettle();

      expect(chat.host.prompts.single.text, '再补一条');
      expect(key('agent-chat-jump-bottom'), findsNothing);
      expect(scroll.position.pixels, greaterThan(scroll.position.maxScrollExtent - 80));
      expect(find.text('再补一条'), findsOneWidget);
    });
  });

  // -------------------------------------------------------------------------
  // compact 会话 sheet
  // -------------------------------------------------------------------------

  group('compact 会话 sheet', () {
    Future<ChatHarness> pumpCompactWithSession(WidgetTester tester) async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '书源调试'));
      store.seedEvents('s1', <AgentSessionEventRecord>[userRecord(1, '帮我写个书源')]);
      final host = FakeAgentHost();
      host.onOpenSession = (id) async => SessionOpenResult(
        session: store.sessions[id]!,
        contextState: AgentSessionContextState.active,
        resumed: true,
      );
      final chat = makeChat(host: host, store: store);
      await pumpChat(tester, chat.controller, surface: const Size(320, 640));
      return chat;
    }

    testWidgets('顶栏「会话列表」打开底部 sheet；选择会话后关闭并加载', (tester) async {
      final chat = await pumpCompactWithSession(tester);
      expect(key('agent-chat-sidebar-new'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(key('agent-chat-sessions-toggle'));
      await tester.pumpAndSettle();
      expect(key('agent-chat-sheet-new-session'), findsOneWidget);
      expect(key('agent-chat-session-s1'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(key('agent-chat-session-s1'));
      await tester.pumpAndSettle();

      expect(chat.controller.currentSessionId, 's1');
      expect(find.text('帮我写个书源'), findsOneWidget);
      expect(key('agent-chat-sheet-new-session'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('会话 sheet 内新建会话：关闭 sheet 并进入新会话', (tester) async {
      final chat = await pumpCompactWithSession(tester);
      await tester.tap(key('agent-chat-sessions-toggle'));
      await tester.pumpAndSettle();

      await tester.tap(key('agent-chat-sheet-new-session'));
      await tester.pumpAndSettle();

      expect(chat.host.newSessionCalls, 1);
      expect(chat.controller.currentSessionId, 'session-1');
      expect(key('agent-chat-sheet-new-session'), findsNothing);
      expect(find.text('可以开始对话了'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  // -------------------------------------------------------------------------
  // 响应式冒烟（320×640 / 600×900 / 1023×800 + textScale 1.8）
  // -------------------------------------------------------------------------

  group('响应式冒烟', () {
    const cases = <(Size, double)>[
      (Size(320, 640), 1.0),
      (Size(320, 640), 1.8),
      (Size(600, 900), 1.0),
      (Size(600, 900), 1.8),
      (Size(1023, 800), 1.0),
      (Size(1023, 800), 1.8),
    ];

    for (final (size, scale) in cases) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} textScale $scale 不溢出', (tester) async {
        final store = FakeAgentSessionStore();
        store.seedSession(makeSummary(id: 's1', title: '书源调试'));
        store.seedEvents('s1', <AgentSessionEventRecord>[
          userRecord(1, '帮我写个书源'),
          assistantRecord(2, '好的，先看看目标站点。', messageId: 'm1'),
          turnStartedRecord(3),
          turnEndedRecord(4),
        ]);
        final host = FakeAgentHost();
        host.onOpenSession = (id) async => SessionOpenResult(
          session: store.sessions[id]!,
          contextState: AgentSessionContextState.active,
          resumed: true,
        );
        final chat = makeChat(host: host, store: store);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final where = '${size.width.toInt()}×${size.height.toInt()} textScale=$scale';

        await pumpChat(tester, chat.controller, surface: size);
        expect(tester.takeException(), isNull, reason: '空状态溢出：$where');

        if (size.width < 600) {
          await tester.tap(key('agent-chat-sessions-toggle'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '会话 sheet 溢出：$where');
          await tester.tap(key('agent-chat-session-s1'));
          await tester.pumpAndSettle();
        } else {
          await tester.tap(key('agent-chat-session-s1'));
          await tester.pumpAndSettle();
        }

        expect(chat.controller.currentSessionId, 's1');
        expect(find.text('帮我写个书源'), findsOneWidget);
        expect(key('agent-chat-input'), findsOneWidget);
        expect(key('agent-chat-send'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: '会话页溢出：$where');
      });
    }
  });
}
