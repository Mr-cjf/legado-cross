import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';

import 'agent_chat_test_support.dart';

// ---------------------------------------------------------------------------
// 事件构造器
// ---------------------------------------------------------------------------

ApprovalRequested approvalRequested({
  String requestId = 'req-1',
  String sessionId = 's1',
  String toolName = 'mcp_source_draft',
  String? callId = 'call-1',
  String reason = '将写入书源草案',
  String? approvalEventId = 'evt-1',
  DateTime? at,
}) => ApprovalRequested(
  at: at ?? kTestNow,
  requestId: RpcRequestId.fromWire(requestId),
  approvalEventId: approvalEventId,
  sessionId: sessionId,
  toolName: toolName,
  callId: callId,
  reason: reason,
);

ApprovalResolved approvalResolved({
  String? approvalEventId = 'evt-1',
  String? callId,
  ApprovalOutcome outcome = ApprovalOutcome.allowedOnce,
  String? sessionId = 's1',
  DateTime? at,
}) => ApprovalResolved(
  at: at ?? kTestNow,
  approvalEventId: approvalEventId,
  callId: callId,
  outcome: outcome,
  sessionId: sessionId,
);

QuestionAsked questionAsked({
  String requestId = 'q-req-1',
  String businessRequestId = 'biz-1',
  String sessionId = 's1',
  List<AgentQuestion>? questions,
  DateTime? at,
}) => QuestionAsked(
  at: at ?? kTestNow,
  requestId: RpcRequestId.fromWire(requestId),
  businessRequestId: businessRequestId,
  sessionId: sessionId,
  questions:
      questions ??
      const <AgentQuestion>[
        AgentQuestion(
          id: 'q1',
          question: '要保存为哪类书源？',
          header: '书源类型',
          options: <AgentQuestionOption>[
            AgentQuestionOption(label: '小说'),
            AgentQuestionOption(label: '漫画'),
          ],
        ),
      ],
);

QuestionAnswered questionAnswered({
  String requestId = 'q-req-1',
  String? businessRequestId = 'biz-1',
  String? sessionId = 's1',
  bool cancelled = false,
  List<QuestionAnswerItem> answers = const <QuestionAnswerItem>[],
  DateTime? at,
}) => QuestionAnswered(
  at: at ?? kTestNow,
  requestId: RpcRequestId.fromWire(requestId),
  businessRequestId: businessRequestId,
  sessionId: sessionId,
  cancelled: cancelled,
  answers: answers,
);

SessionTurnStarted turnStarted({String sessionId = 's1', int turn = 1}) =>
    SessionTurnStarted(at: kTestNow, sessionId: sessionId, turn: turn);

SessionTurnEnded turnEnded({
  String sessionId = 's1',
  int turn = 1,
  SessionTurnEndKind kind = SessionTurnEndKind.completed,
  String? rawKind,
  String? errorCode,
  String? errorMessage,
}) => SessionTurnEnded(
  at: kTestNow,
  sessionId: sessionId,
  turn: turn,
  kind: kind,
  rawKind: rawKind,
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

HostStartInfo makeStartInfo() => HostStartInfo(
  process: const AgentHostProcessInfo(
    processId: 4242,
    executablePath: 'fake-agent',
    source: AgentRuntimeSource.env,
    spawnViaShell: false,
    runtimeVersion: '0.1.0',
  ),
  serverName: 'dsh-agent',
  serverVersion: '0.1.0',
  capabilities: const AgentCapabilities(
    approvals: true,
    userQuestions: true,
    sessionResume: true,
  ),
  startedAt: kTestNow,
  initializeElapsed: const Duration(milliseconds: 120),
);

typedef OpenSeededHarness = ({
  AgentChatController controller,
  FakeAgentHost host,
  FakeAgentSessionStore store,
  FakeSettingsGateway gateway,
});

/// 建一个已打开 s1 会话的控制器；[store] 可预置。
Future<OpenSeededHarness> openSeeded({
  FakeAgentSessionStore? store,
  FakeAgentHost? host,
  FakeSettingsGateway? gateway,
  Future<void> Function()? onModelConfigSaved,
  AgentSessionContextState contextState = AgentSessionContextState.active,
  bool resumed = true,
  String? notice,
  String title = '会话一',
}) async {
  final resolvedStore = store ?? FakeAgentSessionStore();
  if (!resolvedStore.sessions.containsKey('s1')) {
    resolvedStore.seedSession(makeSummary(id: 's1', title: title));
  }
  final resolvedHost = host ?? FakeAgentHost();
  resolvedHost.onOpenSession = (id) async => SessionOpenResult(
    session: resolvedStore.sessions[id] ?? makeSummary(id: id),
    contextState: contextState,
    resumed: resumed,
    notice: notice,
  );
  final resolvedGateway = gateway ?? FakeSettingsGateway();
  final controller = buildTestController(
    host: resolvedHost,
    store: resolvedStore,
    gateway: resolvedGateway,
    onModelConfigSaved: onModelConfigSaved,
  );
  addTearDown(controller.dispose);
  await controller.openSession('s1');
  return (
    controller: controller,
    host: resolvedHost,
    store: resolvedStore,
    gateway: resolvedGateway,
  );
}

void main() {
  group('AgentChatController 会话生命周期', () {
    test('initialize 加载会话列表，不自动新建或打开会话', () async {
      final store = FakeAgentSessionStore();
      store.seedSession(
        makeSummary(
          id: 's1',
          title: '旧会话',
          updatedAt: DateTime.utc(2026, 12, 22),
        ),
      );
      store.seedSession(
        makeSummary(
          id: 's2',
          title: '新会话',
          updatedAt: DateTime.utc(2026, 12, 23),
        ),
      );
      final host = FakeAgentHost();
      final controller = buildTestController(host: host, store: store);
      addTearDown(controller.dispose);

      await controller.initialize();

      expect(controller.initialized, isTrue);
      expect(controller.initializing, isFalse);
      expect(controller.sessions.map((s) => s.id), <String>['s2', 's1']);
      expect(controller.currentSessionId, isNull);
      expect(controller.events, isEmpty);
      expect(host.newSessionCalls, 0);
      expect(host.openedSessionIds, isEmpty);
      expect(controller.sendDisabledReason, isNotNull);
    });

    test('initialize 空存储：会话为空、无会话、不自动新建', () async {
      final host = FakeAgentHost();
      final controller = buildTestController(
        host: host,
        store: FakeAgentSessionStore(),
      );
      addTearDown(controller.dispose);

      await controller.initialize();

      expect(controller.initialized, isTrue);
      expect(controller.sessions, isEmpty);
      expect(controller.hasSession, isFalse);
      expect(host.newSessionCalls, 0);
      expect(controller.currentSessionTitle, 'AI 助手');
    });

    test('newSession 成功：写入 store、设为当前会话、事件为空、可发送', () async {
      final store = FakeAgentSessionStore();
      final host = FakeAgentHost();
      final controller = buildTestController(host: host, store: store);
      addTearDown(controller.dispose);

      await controller.newSession();

      expect(host.newSessionCalls, 1);
      expect(controller.currentSessionId, 'session-1');
      expect(store.sessions.containsKey('session-1'), isTrue);
      expect(controller.sessions.map((s) => s.id), contains('session-1'));
      expect(controller.events, isEmpty);
      expect(controller.contextState, AgentSessionContextState.active);
      expect(controller.contextLost, isFalse);
      expect(controller.busy, isFalse);
      expect(controller.errorText, isNull);
      expect(controller.sendDisabledReason, isNull);
    });

    test('newSession 宿主失败：errorText 给出中文原因，状态复位', () async {
      final host = FakeAgentHost()
        ..onNewSession = () async =>
            throw AgentHostException(AgentHostErrorCode.hostBusy, '宿主正在重启');
      final controller = buildTestController(
        host: host,
        store: FakeAgentSessionStore(),
      );
      addTearDown(controller.dispose);

      await controller.newSession();

      expect(controller.currentSessionId, isNull);
      expect(controller.busy, isFalse);
      expect(controller.errorText, '新建会话失败：宿主正在重启');
    });

    test('newSession 写索引失败：仍切到新会话，并提示写入失败', () async {
      final store = FakeAgentSessionStore()..failCreateSession = true;
      final host = FakeAgentHost();
      final controller = buildTestController(host: host, store: store);
      addTearDown(controller.dispose);

      await controller.newSession();

      expect(controller.currentSessionId, 'session-1');
      expect(controller.errorText, contains('保存新会话失败'));
      expect(controller.sessions.map((s) => s.id), contains('session-1'));
    });

    test('openSession 正常：读取历史事件、更新摘要、contextState=active', () async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '会话一'));
      store.seedEvents('s1', <AgentSessionEventRecord>[
        userRecord(1, '帮我做个书源'),
        assistantRecord(2, '好的'),
      ]);
      final harness = await openSeeded(store: store);

      expect(harness.host.openedSessionIds, <String>['s1']);
      expect(harness.controller.currentSessionId, 's1');
      expect(harness.controller.currentSession?.title, '会话一');
      expect(
        harness.controller.events.map((e) => e.type),
        <AgentSessionEventType>[
          AgentSessionEventType.userMessage,
          AgentSessionEventType.assistantMessage,
        ],
      );
      expect(harness.controller.contextState, AgentSessionContextState.active);
      expect(harness.controller.contextLost, isFalse);
      expect(harness.controller.contextLostNotice, isNull);
      expect(store.updateSessionCalls, 1);
      expect(harness.controller.sendDisabledReason, isNull);
    });

    test('openSession resumed=false 带 notice：提示可见，会话仍可用', () async {
      final harness = await openSeeded(
        resumed: false,
        notice: '会话已重建，历史上下文不可用',
      );
      expect(harness.controller.contextState, AgentSessionContextState.active);
      expect(harness.controller.contextLost, isFalse);
      expect(harness.controller.contextLostNotice, '会话已重建，历史上下文不可用');
    });

    test('openSession 返回 lost：上下文丢失提示，保留历史事件但禁用输入', () async {
      final store = FakeAgentSessionStore();
      store.seedSession(
        makeSummary(
          id: 's1',
          title: '上下文丢失的会话',
          contextState: AgentSessionContextState.lost,
        ),
      );
      store.seedEvents('s1', <AgentSessionEventRecord>[userRecord(1, '之前的提问')]);
      final harness = await openSeeded(
        store: store,
        contextState: AgentSessionContextState.lost,
      );

      expect(harness.controller.contextState, AgentSessionContextState.lost);
      expect(harness.controller.contextLost, isTrue);
      expect(harness.controller.contextLostNotice, kContextLostMessage);
      expect(harness.controller.events, hasLength(1));
      expect(harness.controller.sendDisabledReason, kContextLostMessage);
      expect(
        harness.store.sessions['s1']?.contextState,
        AgentSessionContextState.lost,
      );
    });

    test('openSession lost 且宿主给了 notice：优先展示宿主文案', () async {
      final harness = await openSeeded(
        contextState: AgentSessionContextState.lost,
        notice: '宿主侧的上下文丢失说明',
      );
      expect(harness.controller.contextLostNotice, '宿主侧的上下文丢失说明');
    });

    test('openSession 宿主失败：errorText 中文提示、不切换当前会话', () async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1'));
      final host = FakeAgentHost()
        ..onOpenSession = (id) async => throw AgentHostException(
          AgentHostErrorCode.sessionNotFound,
          '会话不存在',
        );
      final controller = buildTestController(host: host, store: store);
      addTearDown(controller.dispose);

      await controller.openSession('s1');

      expect(controller.currentSessionId, isNull);
      expect(controller.busy, isFalse);
      expect(controller.errorText, '打开会话失败：会话不存在');
    });

    test('refreshSessions 重新读取列表并排序', () async {
      final store = FakeAgentSessionStore();
      final controller = buildTestController(store: store);
      addTearDown(controller.dispose);
      await controller.initialize();
      expect(controller.sessions, isEmpty);

      store.seedSession(
        makeSummary(id: 'a', title: 'A', updatedAt: DateTime.utc(2026, 1, 1)),
      );
      store.seedSession(
        makeSummary(id: 'b', title: 'B', updatedAt: DateTime.utc(2026, 2, 1)),
      );

      await controller.refreshSessions();

      expect(controller.sessions.map((s) => s.id), <String>['b', 'a']);
    });
  });

  group('AgentChatController.sendMessage', () {
    test('发送成功：user.message 落盘、prompt 调用、turnRunning=true、标题派生', () async {
      final harness = await openSeeded(title: '');
      final controller = harness.controller;
      var notifications = 0;
      controller.addListener(() => notifications++);

      final ok = await controller.sendMessage('  帮我创建一个笔趣阁书源  ');

      expect(ok, isTrue);
      expect(harness.host.prompts, hasLength(1));
      expect(harness.host.prompts.single.sessionId, 's1');
      expect(harness.host.prompts.single.text, '帮我创建一个笔趣阁书源');
      expect(harness.store.appendDraftCalls, 1);
      expect(
        harness.store.appendedDrafts.single.type,
        AgentSessionEventType.userMessage,
      );
      expect(harness.store.appendedDrafts.single.sessionId, 's1');
      expect(controller.events, hasLength(1));
      expect(controller.events.single.type, AgentSessionEventType.userMessage);
      expect(controller.events.single.payload['text'], '帮我创建一个笔趣阁书源');
      expect(controller.turnRunning, isTrue);
      expect(controller.busy, isFalse);
      expect(controller.errorText, isNull);
      expect(controller.currentSession?.title, '帮我创建一个笔趣阁书源');
      expect(
        controller.currentSession?.lastStatus,
        AgentSessionLastStatus.running,
      );
      expect(notifications, greaterThan(0));
      expect(controller.sendDisabledReason, contains('回合进行中'));
    });

    test('空文本直接忽略：不落盘、不调 prompt', () async {
      final harness = await openSeeded();
      final ok = await harness.controller.sendMessage('   \n ');
      expect(ok, isFalse);
      expect(harness.host.prompts, isEmpty);
      expect(harness.store.appendDraftCalls, 0);
      expect(harness.controller.events, isEmpty);
      expect(harness.controller.errorText, isNull);
    });

    test('无会话时发送被拒绝：errorText 给出原因', () async {
      final host = FakeAgentHost();
      final controller = buildTestController(
        host: host,
        store: FakeAgentSessionStore(),
      );
      addTearDown(controller.dispose);

      final ok = await controller.sendMessage('你好');

      expect(ok, isFalse);
      expect(controller.errorText, '请先新建或打开一个会话');
      expect(host.prompts, isEmpty);
    });

    test('宿主未就绪时发送被拒绝：errorText=sendDisabledReason', () async {
      final harness = await openSeeded(
        host: FakeAgentHost(initialState: AgentHostState.stopped),
      );
      final controller = harness.controller;
      expect(controller.hostState, AgentHostState.stopped);
      final reason = controller.sendDisabledReason;
      expect(reason, isNotNull);

      final ok = await controller.sendMessage('你好');

      expect(ok, isFalse);
      expect(controller.errorText, reason);
      expect(harness.host.prompts, isEmpty);
      expect(harness.store.appendDraftCalls, 0);
    });

    test('回合进行中再次发送被拒绝', () async {
      final harness = await openSeeded();
      expect(await harness.controller.sendMessage('第一条'), isTrue);
      final ok = await harness.controller.sendMessage('第二条');
      expect(ok, isFalse);
      expect(harness.controller.errorText, contains('回合进行中'));
      expect(harness.host.prompts, hasLength(1));
    });

    test('上下文丢失的会话发送被拒绝', () async {
      final harness = await openSeeded(
        contextState: AgentSessionContextState.lost,
      );
      final ok = await harness.controller.sendMessage('还能发吗');
      expect(ok, isFalse);
      expect(harness.controller.errorText, kContextLostMessage);
      expect(harness.host.prompts, isEmpty);
    });

    test('prompt 失败：保留已落盘的用户消息、errorText 提示、turnRunning 复位', () async {
      final host = FakeAgentHost()
        ..onPrompt = (String sessionId, String text) async =>
            throw AgentHostException(AgentHostErrorCode.rpcError, '模型调用失败');
      final harness = await openSeeded(host: host);

      final ok = await harness.controller.sendMessage('帮我写个书源');

      expect(ok, isTrue);
      expect(harness.controller.events, hasLength(1));
      expect(harness.controller.events.single.payload['text'], '帮我写个书源');
      expect(harness.controller.errorText, '发送失败：模型调用失败');
      expect(harness.controller.turnRunning, isFalse);
      expect(harness.controller.busy, isFalse);
      expect(
        harness.controller.currentSession?.lastStatus,
        AgentSessionLastStatus.idle,
      );
      expect(harness.controller.sendDisabledReason, isNull);
    });

    test('用户消息落盘失败：不调 prompt，errorText 提示', () async {
      final store = _FailingDraftStore();
      store.seedSession(makeSummary(id: 's1', title: '会话一'));
      final host = FakeAgentHost()
        ..onOpenSession = (id) async => SessionOpenResult(
          session: store.sessions[id]!,
          contextState: AgentSessionContextState.active,
          resumed: true,
        );
      final harness = (
        controller: buildTestController(host: host, store: store),
        host: host,
        store: store,
      );
      addTearDown(harness.controller.dispose);
      await harness.controller.openSession('s1');

      final ok = await harness.controller.sendMessage('你好');
      final controller = harness.controller;

      expect(ok, isFalse);
      expect(controller.errorText, '保存消息失败：写入会话事件失败');
      expect(harness.host.prompts, isEmpty);
      expect(controller.busy, isFalse);
      expect(controller.turnRunning, isFalse);
    });
  });

  group('AgentChatController 事件流', () {
    test('当前会话事件刷新列表并写入 store', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(assistantEvent(text: '你好，我是内嵌 Agent'));
      await settleHostEvents();

      expect(harness.store.appendHostEventCalls, 1);
      expect(controller.events, hasLength(1));
      expect(
        controller.events.single.type,
        AgentSessionEventType.assistantMessage,
      );
      expect(controller.events.single.payload['text'], '你好，我是内嵌 Agent');
      expect(controller.events.single.seq, 1);
    });

    test('非当前会话事件写入 store 但不刷新当前会话', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(assistantEvent(sessionId: 's2', text: '其它会话的消息'));
      await settleHostEvents();

      expect(harness.store.appendHostEventCalls, 1);
      expect(controller.events, isEmpty);
      expect(harness.store.eventsBySession['s2'], hasLength(1));
      expect(controller.currentSessionId, 's1');
    });

    test('turn.started / turn.ended 驱动 turnRunning 与回合状态', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(turnStarted());
      await settleHostEvents();
      expect(controller.turnRunning, isTrue);
      expect(controller.events.last.type, AgentSessionEventType.turnStarted);

      harness.host.emit(turnEnded());
      await settleHostEvents();
      expect(controller.turnRunning, isFalse);
      expect(controller.events.last.type, AgentSessionEventType.turnEnded);
      expect(controller.errorText, isNull);
      expect(
        controller.currentSession?.lastStatus,
        AgentSessionLastStatus.idle,
      );
    });

    test('turn.ended error + MISSING_CREDENTIAL：给出中文 Key 提示', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(turnStarted());
      await settleHostEvents();
      harness.host.emit(
        turnEnded(
          kind: SessionTurnEndKind.error,
          errorCode: 'MISSING_CREDENTIAL',
          errorMessage: 'missing api key for provider deepseek-official',
        ),
      );
      await settleHostEvents();

      expect(controller.turnRunning, isFalse);
      // 回合错误由消息流错误提示行单显，不再写入全局 errorText。
      expect(controller.errorText, isNull);
      final errorNotices = buildChatItems(controller.events)
          .whereType<ChatNoticeItem>()
          .where((item) => item.kind == ChatNoticeKind.error);
      expect(errorNotices.single.text, kMissingCredentialMessage);
      expect(
        controller.currentSession?.lastStatus,
        AgentSessionLastStatus.error,
      );
    });

    test('turn.ended interrupted：不设 errorText，摘要标记 interrupted', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(turnStarted());
      await settleHostEvents();
      harness.host.emit(
        turnEnded(kind: SessionTurnEndKind.interrupted, rawKind: 'cancelled'),
      );
      await settleHostEvents();

      expect(controller.turnRunning, isFalse);
      expect(controller.errorText, isNull);
      expect(
        controller.currentSession?.lastStatus,
        AgentSessionLastStatus.interrupted,
      );
    });

    test('session.status running / idle 切换回合状态', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(
        SessionStatusChanged(
          at: kTestNow,
          sessionId: 's1',
          status: SessionStatus.running,
        ),
      );
      await settleHostEvents();
      expect(controller.turnRunning, isTrue);

      harness.host.emit(
        SessionStatusChanged(
          at: kTestNow,
          sessionId: 's1',
          status: SessionStatus.idle,
        ),
      );
      await settleHostEvents();
      expect(controller.turnRunning, isFalse);
    });

    test('非当前会话的 turn 事件不影响当前回合状态', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(turnStarted(sessionId: 's2'));
      await settleHostEvents();
      expect(controller.turnRunning, isFalse);

      harness.host.emit(
        turnEnded(
          sessionId: 's2',
          kind: SessionTurnEndKind.error,
          errorCode: 'X',
        ),
      );
      await settleHostEvents();
      expect(controller.errorText, isNull);
    });

    test('宿主意外退出：errorText 提示、清 pending、回合停止', () async {
      final harness = await openSeeded();
      final controller = harness.controller;
      harness.host.emit(turnStarted());
      await settleHostEvents();

      harness.host.setState(AgentHostState.stopped);
      harness.host.emit(
        AgentHostExited(at: kTestNow, exitCode: 1, expected: false),
      );
      await settleHostEvents();

      expect(controller.errorText, kHostExitedUnexpectedMessage);
      expect(controller.turnRunning, isFalse);
      expect(controller.hostState, AgentHostState.stopped);
    });

    test('宿主预期退出：给出较温和的提示', () async {
      final harness = await openSeeded();
      harness.host.setState(AgentHostState.closed);
      harness.host.emit(
        AgentHostExited(at: kTestNow, exitCode: 0, expected: true),
      );
      await settleHostEvents();

      expect(harness.controller.errorText, kHostExitedExpectedMessage);
      expect(harness.controller.hostState, AgentHostState.closed);
    });

    test('协议错误事件不打扰用户（不写 errorText、不写 store）', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(
        AgentHostProtocolError(
          at: kTestNow,
          code: AgentHostErrorCode.protocolError,
          message: '未知事件类型',
        ),
      );
      await settleHostEvents();

      expect(controller.errorText, isNull);
      expect(harness.store.appendHostEventCalls, 0);
    });

    test('重复 seq 事件不重复追加到当前事件列表', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(assistantEvent(text: '第一次'));
      await settleHostEvents();
      harness.host.emit(assistantEvent(text: '第二次', messageId: 'm2'));
      await settleHostEvents();

      expect(controller.events, hasLength(2));
      expect(controller.events.map((e) => e.seq), <int>[1, 2]);
    });
  });

  group('AgentChatController 审批与提问', () {
    test('审批请求出现：进入 pending，respondApproval 调 host 并消失', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(approvalRequested());
      await settleHostEvents();

      expect(controller.pendingApprovals, hasLength(1));
      final pending = controller.pendingApprovals.single;
      expect(pending.requestId.value, 'req-1');
      expect(pending.toolName, 'mcp_source_draft');
      expect(pending.reason, '将写入书源草案');
      expect(pending.callId, 'call-1');

      await controller.respondApproval(pending, ApprovalDecision.allowedOnce);

      expect(harness.host.approvalCalls, hasLength(1));
      expect(harness.host.approvalCalls.single.requestId.value, 'req-1');
      expect(
        harness.host.approvalCalls.single.decision,
        ApprovalDecision.allowedOnce,
      );
      expect(controller.pendingApprovals, isEmpty);
      expect(controller.errorText, isNull);
      expect(controller.busy, isFalse);
    });

    test('respondApproval 拒绝：传 rejected 给宿主', () async {
      final harness = await openSeeded();
      final controller = harness.controller;
      harness.host.emit(approvalRequested());
      await settleHostEvents();

      await controller.respondApproval(
        controller.pendingApprovals.single,
        ApprovalDecision.rejected,
      );

      expect(
        harness.host.approvalCalls.single.decision,
        ApprovalDecision.rejected,
      );
      expect(controller.pendingApprovals, isEmpty);
    });

    test('respondApproval 失败：保留 pending 并给出 errorText', () async {
      final host = FakeAgentHost()
        ..onRespondApproval =
            (RpcRequestId requestId, ApprovalDecision decision) async =>
                throw AgentHostException(
                  AgentHostErrorCode.hostClosed,
                  '宿主已关闭',
                );
      final harness = await openSeeded(host: host);
      final controller = harness.controller;
      harness.host.emit(approvalRequested());
      await settleHostEvents();

      await controller.respondApproval(
        controller.pendingApprovals.single,
        ApprovalDecision.allowedOnce,
      );

      expect(controller.pendingApprovals, hasLength(1));
      expect(controller.errorText, '提交审批结果失败：宿主已关闭');
      expect(controller.busy, isFalse);
    });

    test('approval.resolved 事件按 approvalEventId 消解 pending', () async {
      final harness = await openSeeded();
      final controller = harness.controller;
      harness.host.emit(approvalRequested());
      await settleHostEvents();

      harness.host.emit(approvalResolved(outcome: ApprovalOutcome.cancelled));
      await settleHostEvents();

      expect(controller.pendingApprovals, isEmpty);
    });

    test('其它会话的审批请求被忽略；重复请求按 requestId 去重', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(
        approvalRequested(
          sessionId: 's2',
          requestId: 'req-2',
          approvalEventId: 'evt-2',
        ),
      );
      await settleHostEvents();
      expect(controller.pendingApprovals, isEmpty);

      harness.host.emit(approvalRequested());
      harness.host.emit(approvalRequested());
      await settleHostEvents();
      expect(controller.pendingApprovals, hasLength(1));
    });

    test('提问卡片：出现→回答→调 host 并消失', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      harness.host.emit(questionAsked());
      await settleHostEvents();

      expect(controller.pendingQuestions, hasLength(1));
      final pending = controller.pendingQuestions.single;
      expect(pending.requestId.value, 'q-req-1');
      expect(pending.questions, hasLength(1));
      expect(pending.questions.single.question, '要保存为哪类书源？');
      expect(pending.questions.single.options?.map((o) => o.label), <String>[
        '小说',
        '漫画',
      ]);

      final answer = QuestionAnswer(
        answers: const <QuestionAnswerItem>[
          QuestionAnswerItem(id: 'q1', selected: <String>['小说']),
        ],
      );
      await controller.answerQuestion(pending, answer);

      expect(harness.host.questionCalls, hasLength(1));
      expect(harness.host.questionCalls.single.requestId.value, 'q-req-1');
      expect(
        harness.host.questionCalls.single.answer.answers.single.selected,
        <String>['小说'],
      );
      expect(harness.host.questionCalls.single.answer.cancelled, isFalse);
      expect(controller.pendingQuestions, isEmpty);
      expect(controller.errorText, isNull);
    });

    test('取消提问：传 QuestionAnswer.cancelled() 且清空 pending', () async {
      final harness = await openSeeded();
      final controller = harness.controller;
      harness.host.emit(questionAsked());
      await settleHostEvents();

      await controller.answerQuestion(
        controller.pendingQuestions.single,
        QuestionAnswer.cancelled(),
      );

      expect(harness.host.questionCalls.single.answer.cancelled, isTrue);
      expect(harness.host.questionCalls.single.answer.answers, isEmpty);
      expect(controller.pendingQuestions, isEmpty);
    });

    test('answerQuestion 失败：保留 pending 并给出 errorText', () async {
      final host = FakeAgentHost()
        ..onAnswerQuestion =
            (RpcRequestId requestId, QuestionAnswer answer) async =>
                throw AgentHostException(AgentHostErrorCode.rpcTimeout, '回答超时');
      final harness = await openSeeded(host: host);
      final controller = harness.controller;
      harness.host.emit(questionAsked());
      await settleHostEvents();

      await controller.answerQuestion(
        controller.pendingQuestions.single,
        QuestionAnswer.cancelled(),
      );

      expect(controller.pendingQuestions, hasLength(1));
      expect(controller.errorText, '提交回答失败：回答超时');
      expect(controller.busy, isFalse);
    });

    test('question.answered 事件（cancelled）消解 pending', () async {
      final harness = await openSeeded();
      final controller = harness.controller;
      harness.host.emit(questionAsked());
      await settleHostEvents();

      harness.host.emit(questionAnswered(cancelled: true));
      await settleHostEvents();

      expect(controller.pendingQuestions, isEmpty);
    });
  });

  group('AgentChatController.stopAndRestart', () {
    test('成功：调 host、清空当前会话与 pending、提示已中断、刷新会话', () async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '会话一'));
      final host = FakeAgentHost()
        ..onOpenSession = (id) async => SessionOpenResult(
          session: store.sessions[id]!,
          contextState: AgentSessionContextState.active,
          resumed: true,
        );
      host.onStopAndRestart = () async => makeStartInfo();
      final controller = buildTestController(host: host, store: store);
      addTearDown(controller.dispose);
      await controller.openSession('s1');
      host.emit(approvalRequested());
      host.emit(questionAsked());
      host.emit(turnStarted());
      await settleHostEvents();
      expect(controller.turnRunning, isTrue);
      expect(controller.pendingApprovals, hasLength(1));
      expect(controller.pendingQuestions, hasLength(1));
      final readCallsBefore = store.readEventsCalls;

      await controller.stopAndRestart();

      expect(host.stopAndRestartCalls, 1);
      expect(controller.turnRunning, isFalse);
      expect(controller.pendingApprovals, isEmpty);
      expect(controller.pendingQuestions, isEmpty);
      expect(controller.currentSessionId, isNull);
      expect(controller.events, isEmpty);
      expect(controller.contextState, isNull);
      expect(controller.contextLostNotice, isNull);
      expect(controller.infoNotice, '已中断当前回合，会话上下文已丢失，本地历史仍可查看，请新建会话继续');
      expect(controller.busy, isFalse);
      expect(
        store.readEventsCalls,
        readCallsBefore,
        reason: '只在 host.newSession/openSession 时读事件',
      );
      expect(controller.sessions, isNotEmpty);
    });

    test('失败（hostBusy 等）：保留当前会话视图、事件与未决审批/提问', () async {
      final harness = await openSeeded();
      final controller = harness.controller;
      harness.host.onStopAndRestart = () async =>
          throw AgentHostException(AgentHostErrorCode.hostBusy, '宿主忙');
      harness.host.emit(approvalRequested());
      harness.host.emit(questionAsked());
      harness.host.emit(turnStarted());
      await settleHostEvents();
      final eventCountBefore = controller.events.length;

      await controller.stopAndRestart();

      expect(controller.errorText, '停止并重启失败：宿主忙');
      expect(controller.infoNotice, isNull);
      expect(controller.pendingApprovals, hasLength(1));
      expect(controller.pendingQuestions, hasLength(1));
      expect(controller.currentSessionId, 's1');
      expect(controller.turnRunning, isTrue);
      expect(controller.events, hasLength(eventCountBefore));
      expect(controller.busy, isFalse);
    });

    test('空闲（有会话但无回合运行）：提示已重启而非已中断回合', () async {
      final harness = await openSeeded();
      final controller = harness.controller;
      harness.host.onStopAndRestart = () async => makeStartInfo();
      expect(controller.turnRunning, isFalse);

      await controller.stopAndRestart();

      expect(controller.infoNotice, '内嵌 Agent 已重启，会话上下文已丢失，本地历史仍可查看，请新建会话继续');
      expect(controller.currentSessionId, isNull);
      expect(controller.errorText, isNull);
    });

    test('无会话：提示已重启可新建会话，不谎报已中断回合', () async {
      final host = FakeAgentHost()
        ..onStopAndRestart = () async => makeStartInfo();
      final controller = buildTestController(host: host);
      addTearDown(controller.dispose);
      await controller.refreshSessions();
      expect(controller.currentSessionId, isNull);
      expect(controller.turnRunning, isFalse);

      await controller.stopAndRestart();

      expect(controller.infoNotice, '内嵌 Agent 已重启，请新建会话继续');
      expect(controller.currentSessionId, isNull);
    });

    test('宿主切换中断后禁发原因说明本地历史仍可查看，不承诺恢复旧上下文', () async {
      final harness = await openSeeded();
      final controller = harness.controller;

      controller.notifyHostSwapInterrupted();

      expect(controller.sessionUnbound, isTrue);
      expect(controller.sendDisabledReason, '会话尚未恢复，本地历史仍可查看，请重新打开或新建会话');
    });

    test('canStop：ready 或 turnRunning 且非 busy 时为 true', () async {
      final harness = await openSeeded();
      expect(harness.controller.canStop, isTrue);
      harness.host.setState(AgentHostState.stopped);
      await harness.controller.refreshSessions();
      expect(harness.controller.canStop, isFalse);
    });
  });

  group('AgentChatController 模型配置', () {
    test('applyModelConfig 校验失败：返回中文错误、不写配置也不写 key', () async {
      final gateway = FakeSettingsGateway();
      final controller = buildTestController(gateway: gateway);
      addTearDown(controller.dispose);

      final message = await controller.applyModelConfig(
        const AgentModelConfig(provider: '  ', model: 'deepseek-v4-flash'),
      );

      expect(message, isNotNull);
      expect(message, contains('provider'));
      expect(gateway.saveConfigCalls, 0);
      expect(gateway.savedKeys, isEmpty);
    });

    test('applyModelConfig 非法 Base URL：返回中文错误', () async {
      final gateway = FakeSettingsGateway();
      final controller = buildTestController(gateway: gateway);
      addTearDown(controller.dispose);

      final message = await controller.applyModelConfig(
        const AgentModelConfig(baseURL: 'ftp://example.com'),
      );

      expect(message, isNotNull);
      expect(message, contains('Base URL'));
      expect(gateway.saveConfigCalls, 0);
    });

    test('applyModelConfig 成功 + newApiKey 非空：保存配置与 key 并触发回调', () async {
      final gateway = FakeSettingsGateway();
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);

      final message = await controller.applyModelConfig(
        const AgentModelConfig(
          provider: 'deepseek-official',
          model: 'deepseek-v4-pro',
          baseURL: 'https://api.deepseek.com',
          reasoningEffort: 'high',
          maxTokens: 4096,
        ),
        newApiKey: '  sk-test-123  ',
      );

      expect(message, isNull);
      expect(gateway.saveConfigCalls, 1);
      expect(gateway.savedConfigs.single.model, 'deepseek-v4-pro');
      expect(gateway.savedConfigs.single.baseURL, 'https://api.deepseek.com');
      expect(gateway.savedConfigs.single.reasoningEffort, 'high');
      expect(gateway.savedConfigs.single.maxTokens, 4096);
      expect(gateway.savedKeys, hasLength(1));
      expect(gateway.savedKeys.single.credentialRef, 'DEEPSEEK_API_KEY');
      expect(gateway.savedKeys.single.value, 'sk-test-123');
      expect(callbackCalls, 1);
    });

    test('applyModelConfig newApiKey 为空/空白：不写 key，仍触发回调', () async {
      final gateway = FakeSettingsGateway();
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);

      expect(
        await controller.applyModelConfig(
          const AgentModelConfig(),
          newApiKey: '   ',
        ),
        isNull,
      );
      expect(gateway.saveConfigCalls, 1);
      expect(gateway.savedKeys, isEmpty);
      expect(callbackCalls, 1);

      expect(
        await controller.applyModelConfig(const AgentModelConfig()),
        isNull,
      );
      expect(gateway.saveConfigCalls, 2);
      expect(gateway.savedKeys, isEmpty);
      expect(callbackCalls, 2);
    });

    test('applyModelConfig 网关写配置失败：返回文案并设 errorText，不触发回调', () async {
      final gateway = FakeSettingsGateway()..failSaveConfig = true;
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);

      final message = await controller.applyModelConfig(
        const AgentModelConfig(),
      );

      expect(message, '保存模型配置失败：保存配置失败');
      expect(controller.errorText, message);
      expect(callbackCalls, 0);
    });

    test('applyModelConfig 写 key 失败：返回文案，不触发回调', () async {
      final gateway = FakeSettingsGateway()..failSaveApiKey = true;
      final controller = buildTestController(gateway: gateway);
      addTearDown(controller.dispose);

      final message = await controller.applyModelConfig(
        const AgentModelConfig(),
        newApiKey: 'sk-abc',
      );

      expect(message, '保存模型配置失败：保存凭证失败');
      expect(gateway.savedKeys, isEmpty);
    });

    test('onModelConfigSaved 抛错：回滚配置与 API Key、返回错误并提示重启失败', () async {
      final gateway = FakeSettingsGateway();
      final initial = gateway.hostConfig;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async =>
            throw AgentHostException(AgentHostErrorCode.hostExited, '宿主进程未启动'),
      );
      addTearDown(controller.dispose);

      final message = await controller.applyModelConfig(
        const AgentModelConfig(model: 'deepseek-v4-pro'),
        newApiKey: 'sk-abc',
      );

      expect(message, '已保存配置，但重启内嵌 Agent 失败：宿主进程未启动');
      expect(controller.errorText, message);
      expect(gateway.savedConfigs, hasLength(1));
      expect(gateway.hostConfig, initial);
      expect(gateway.apiKeys, isEmpty);
      expect(controller.lastHostConfigRestarted, isFalse);
    });

    test('clearApiKey：调网关并触发回调', () async {
      final gateway = FakeSettingsGateway();
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-existing';
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);

      final message = await controller.clearApiKey('DEEPSEEK_API_KEY');

      expect(message, isNull);
      expect(gateway.clearedKeys, <String>['DEEPSEEK_API_KEY']);
      expect(gateway.apiKeys, isEmpty);
      expect(callbackCalls, 1);
      expect(controller.lastHostConfigRestarted, isTrue);
    });

    test('clearApiKey 清除非 active 档案凭据：不触发重启回调', () async {
      final gateway = FakeSettingsGateway(
        hostConfig: AgentHostConfig(
          modelProfiles: <AgentModelProfile>[
            const AgentModelProfile(id: 'default', model: AgentModelConfig()),
            const AgentModelProfile(
              id: 'alt',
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
      gateway.apiKeys['OPENROUTER_API_KEY'] = 'sk-alt';
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);

      final message = await controller.clearApiKey('OPENROUTER_API_KEY');

      expect(message, isNull);
      expect(gateway.clearedKeys, <String>['OPENROUTER_API_KEY']);
      expect(callbackCalls, 0);
      expect(controller.lastHostConfigRestarted, isFalse);
      expect(controller.errorText, isNull);
    });

    test('clearApiKey 失败：返回文案并设 errorText', () async {
      final gateway = FakeSettingsGateway()..failClearApiKey = true;
      final controller = buildTestController(gateway: gateway);
      addTearDown(controller.dispose);

      final message = await controller.clearApiKey('DEEPSEEK_API_KEY');

      expect(message, '清除 API Key 失败：清除凭证失败');
      expect(controller.errorText, message);
    });

    test('loadModelConfig / hasStoredApiKey：正常与失败兜底', () async {
      final gateway = FakeSettingsGateway(
        config: const AgentModelConfig(model: 'deepseek-v4-pro'),
      );
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-existing';
      final controller = buildTestController(gateway: gateway);
      addTearDown(controller.dispose);

      expect((await controller.loadModelConfig()).model, 'deepseek-v4-pro');
      expect(await controller.hasStoredApiKey('DEEPSEEK_API_KEY'), isTrue);
      expect(await controller.hasStoredApiKey('OTHER_KEY'), isFalse);

      gateway
        ..failLoadConfig = true
        ..failHasApiKey = true;
      expect(
        (await controller.loadModelConfig()).model,
        AgentModelConfig.defaultModel,
      );
      expect(await controller.hasStoredApiKey('DEEPSEEK_API_KEY'), isFalse);
    });

    test('applyHostConfig 非 active 档案变更：保存配置但不触发重启回调', () async {
      final gateway = FakeSettingsGateway(
        hostConfig: AgentHostConfig(
          modelProfiles: <AgentModelProfile>[
            const AgentModelProfile(id: 'default', model: AgentModelConfig()),
            const AgentModelProfile(
              id: 'alt',
              name: '备用',
              model: AgentModelConfig(provider: 'openrouter', model: 'x/y'),
            ),
          ],
          activeId: 'default',
        ),
      );
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);
      final base = gateway.hostConfig;
      final next = base.copyWith(
        modelProfiles: <AgentModelProfile>[
          base.modelProfiles[0],
          const AgentModelProfile(
            id: 'alt',
            name: '备用',
            model: AgentModelConfig(provider: 'openrouter', model: 'x/y-pro'),
          ),
        ],
      );

      final message = await controller.applyHostConfig(next);

      expect(message, isNull);
      expect(callbackCalls, 0);
      expect(gateway.savedHostConfigs, hasLength(1));
      expect(gateway.hostConfig.activeId, 'default');
      expect(
        gateway.hostConfig.activeProfile.model.model,
        AgentModelConfig.defaultModel,
      );
      expect(gateway.hostConfig.modelProfiles[1].model.model, 'x/y-pro');
      expect(controller.errorText, isNull);
      expect(controller.lastHostConfigRestarted, isFalse);
    });

    test('applyHostConfig 新增非 active 档案并写其专属凭据：不触发重启', () async {
      final gateway = FakeSettingsGateway();
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);
      final base = gateway.hostConfig;
      final next = base.copyWith(
        modelProfiles: <AgentModelProfile>[
          ...base.modelProfiles,
          const AgentModelProfile(
            id: 'alt',
            name: '备用',
            model: AgentModelConfig(
              provider: 'openrouter',
              model: 'x/y',
              credentialRef: 'OPENROUTER_API_KEY',
            ),
          ),
        ],
      );

      final message = await controller.applyHostConfig(
        next,
        newApiKey: 'sk-openrouter',
        apiKeyCredentialRef: 'OPENROUTER_API_KEY',
      );

      expect(message, isNull);
      expect(callbackCalls, 0);
      expect(gateway.savedKeys.single.credentialRef, 'OPENROUTER_API_KEY');
      expect(gateway.savedKeys.single.value, 'sk-openrouter');
      expect(gateway.hostConfig.activeId, 'default');
      expect(gateway.hostConfig.modelProfiles, hasLength(2));
      expect(controller.lastHostConfigRestarted, isFalse);
    });

    test('applyHostConfig 切换 active 档案：触发重启并释放锁', () async {
      final gateway = FakeSettingsGateway(
        hostConfig: AgentHostConfig(
          modelProfiles: <AgentModelProfile>[
            const AgentModelProfile(id: 'default', model: AgentModelConfig()),
            const AgentModelProfile(
              id: 'alt',
              name: '备用',
              model: AgentModelConfig(provider: 'openrouter', model: 'x/y'),
            ),
          ],
          activeId: 'default',
        ),
      );
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);

      final message = await controller.applyHostConfig(
        gateway.hostConfig.copyWith(activeId: 'alt'),
      );

      expect(message, isNull);
      expect(callbackCalls, 1);
      expect(gateway.hostConfig.activeId, 'alt');
      expect(controller.errorText, isNull);
      expect(controller.lastHostConfigRestarted, isTrue);

      // 成功释放锁后下一次变更可立即进行。
      final next = await controller.applyHostConfig(
        gateway.hostConfig.copyWith(activeId: 'default'),
      );
      expect(next, isNull);
      expect(callbackCalls, 2);
      expect(controller.lastHostConfigRestarted, isTrue);
    });

    test('applyHostConfig 重启失败：回滚磁盘配置、返回错误并保留失败锁', () async {
      final gateway = FakeSettingsGateway();
      final initial = gateway.hostConfig;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async =>
            throw AgentHostException(AgentHostErrorCode.hostExited, '宿主进程未启动'),
      );
      addTearDown(controller.dispose);
      final next = gateway.hostConfig.copyWith(
        model: const AgentModelConfig(model: 'deepseek-v4-pro'),
      );

      final message = await controller.applyHostConfig(next);

      expect(message, '已保存配置，但重启内嵌 Agent 失败：宿主进程未启动');
      expect(controller.errorText, message);
      expect(gateway.savedHostConfigs, hasLength(1));
      expect(gateway.restoreSnapshotCalls, 1);
      expect(gateway.hostConfig, initial);
      expect(gateway.hostConfig.model.model, AgentModelConfig.defaultModel);
      expect(controller.lastHostConfigRestarted, isFalse);
    });

    test('applyHostConfig 重启成功但会话未恢复：不回滚、返回成功并保留切换锁', () async {
      final gateway = FakeSettingsGateway();
      late final OpenSeededHarness harness;
      harness = await openSeeded(
        gateway: gateway,
        // 模拟重启成功但旧会话未在新宿主恢复。
        onModelConfigSaved: () async =>
            harness.controller.notifyHostSwapInterrupted(),
      );
      final controller = harness.controller;
      final next = gateway.hostConfig.copyWith(
        model: const AgentModelConfig(model: 'deepseek-v4-pro'),
      );

      final message = await controller.applyHostConfig(next);

      expect(message, isNull);
      expect(controller.errorText, isNull);
      expect(controller.sessionUnbound, isTrue);
      expect(gateway.savedHostConfigs, hasLength(1));
      expect(gateway.hostConfig.model.model, 'deepseek-v4-pro');
      expect(controller.lastHostConfigRestarted, isTrue);

      // 失败锁可被下一次保存接管（重试）。
      final retry = await controller.applyHostConfig(
        gateway.hostConfig.copyWith(
          model: const AgentModelConfig(model: 'deepseek-v4-flash'),
        ),
      );
      expect(retry, isNull);
      expect(gateway.savedHostConfigs, hasLength(2));
      expect(controller.lastHostConfigRestarted, isTrue);
    });

    test('applyHostConfig 凭证写入失败：回滚已写配置并返回错误', () async {
      final gateway = FakeSettingsGateway()..failSaveApiKey = true;
      final initial = gateway.hostConfig;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async {},
      );
      addTearDown(controller.dispose);

      final message = await controller.applyHostConfig(
        gateway.hostConfig.copyWith(
          model: const AgentModelConfig(model: 'deepseek-v4-pro'),
        ),
        newApiKey: 'sk-abc',
      );

      expect(message, '保存模型配置失败：保存凭证失败');
      expect(controller.errorText, message);
      expect(gateway.savedHostConfigs, hasLength(1));
      expect(gateway.restoreSnapshotCalls, 1);
      expect(gateway.hostConfig, initial);
      expect(gateway.savedKeys, isEmpty);
      expect(controller.lastHostConfigRestarted, isFalse);
    });

    test('applyHostConfig 新增非 active 档案：Key 写入派生存储标识，不覆盖默认 Key', () async {
      final gateway = FakeSettingsGateway();
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-default-existing';
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);
      const added = AgentModelProfile(
        id: 'profile-1',
        name: '新模型',
        model: AgentModelConfig(model: 'deepseek-v4-pro'),
      );
      final next = gateway.hostConfig.copyWith(
        modelProfiles: [...gateway.hostConfig.modelProfiles, added],
      );
      final storageRef = added.credentialStorageRef;
      expect(storageRef, isNot('DEEPSEEK_API_KEY'));

      final message = await controller.applyHostConfig(
        next,
        newApiKey: 'sk-new-profile',
        apiKeyCredentialRef: storageRef,
        editedProfileId: 'profile-1',
      );

      expect(message, isNull);
      expect(gateway.savedKeys.single.credentialRef, storageRef);
      expect(gateway.savedKeys.single.value, 'sk-new-profile');
      expect(gateway.apiKeys['DEEPSEEK_API_KEY'], 'sk-default-existing');
      expect(gateway.apiKeys[storageRef], 'sk-new-profile');
      expect(callbackCalls, 0);
      expect(controller.lastHostConfigRestarted, isFalse);
    });

    test('applyHostConfig 新增未填 Key 档案：不读取默认 Key，切换后也不回退默认 Key', () async {
      final gateway = FakeSettingsGateway();
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-default-existing';
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);
      const added = AgentModelProfile(
        id: 'profile-1',
        model: AgentModelConfig(model: 'deepseek-v4-pro'),
      );
      final next = gateway.hostConfig.copyWith(
        modelProfiles: [...gateway.hostConfig.modelProfiles, added],
      );
      expect(
        await controller.hasStoredApiKey(added.credentialStorageRef),
        isFalse,
      );

      final saved = await controller.applyHostConfig(
        next,
        apiKeyCredentialRef: added.credentialStorageRef,
        editedProfileId: 'profile-1',
      );
      expect(saved, isNull);
      expect(gateway.savedKeys, isEmpty);
      expect(gateway.apiKeys['DEEPSEEK_API_KEY'], 'sk-default-existing');

      final switched = await controller.applyHostConfig(
        next.copyWith(activeId: 'profile-1'),
      );
      expect(switched, isNull);
      expect(gateway.savedHostConfigs.last.activeId, 'profile-1');
      expect(gateway.savedKeys, isEmpty);
      expect(gateway.apiKeys['DEEPSEEK_API_KEY'], 'sk-default-existing');
      expect(
        await controller.hasStoredApiKey(added.credentialStorageRef),
        isFalse,
      );
      expect(callbackCalls, 1);
      expect(controller.lastHostConfigRestarted, isTrue);
    });

    test('applyHostConfig 变更提供方或地址且旧 Key 未清：拒绝保存并要求重输或先清除', () async {
      const oldProfile = AgentModelProfile(
        id: 'profile-1',
        name: '第三方',
        model: AgentModelConfig(provider: 'openrouter', model: 'x/y'),
      );
      final gateway = FakeSettingsGateway(
        hostConfig: const AgentHostConfig(
          modelProfiles: [
            AgentModelProfile(id: 'default', model: AgentModelConfig()),
            oldProfile,
          ],
          activeId: 'default',
        ),
      );
      gateway.apiKeys[oldProfile.credentialStorageRef] = 'sk-old-address';
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);
      // 仅修改 model 名称应允许。
      const renamedModel = AgentModelProfile(
        id: 'profile-1',
        name: '第三方',
        model: AgentModelConfig(provider: 'openrouter', model: 'x/y-pro'),
      );
      final rename = await controller.applyHostConfig(
        gateway.hostConfig.copyWith(
          modelProfiles: const [
            AgentModelProfile(id: 'default', model: AgentModelConfig()),
            renamedModel,
          ],
        ),
        editedProfileId: 'profile-1',
      );
      expect(rename, isNull);
      expect(
        gateway.apiKeys[oldProfile.credentialStorageRef],
        'sk-old-address',
      );

      // 变更 baseURL 但不重输/不先清除 → 拒绝，不落盘。
      const movedProfile = AgentModelProfile(
        id: 'profile-1',
        name: '第三方',
        model: AgentModelConfig(
          provider: 'openrouter',
          model: 'x/y-pro',
          baseURL: 'https://other.example.com',
        ),
      );
      final beforeCount = gateway.savedHostConfigs.length;
      final denied = await controller.applyHostConfig(
        gateway.hostConfig.copyWith(
          modelProfiles: const [
            AgentModelProfile(id: 'default', model: AgentModelConfig()),
            movedProfile,
          ],
        ),
        editedProfileId: 'profile-1',
      );
      expect(denied, contains('不能继续使用原地址保存的 API Key'));
      expect(gateway.savedHostConfigs.length, beforeCount);
      expect(callbackCalls, 0);
      expect(gateway.restoreSnapshotCalls, 0);

      // 重新输入 Key 后允许，并写入同一档案存储标识。
      final allowed = await controller.applyHostConfig(
        gateway.hostConfig.copyWith(
          modelProfiles: const [
            AgentModelProfile(id: 'default', model: AgentModelConfig()),
            movedProfile,
          ],
        ),
        newApiKey: 'sk-new-address',
        apiKeyCredentialRef: movedProfile.credentialStorageRef,
        editedProfileId: 'profile-1',
      );
      expect(allowed, isNull);
      expect(
        gateway.apiKeys[movedProfile.credentialStorageRef],
        'sk-new-address',
      );
      expect(callbackCalls, 0);
    });

    test('applyHostConfig 等价地址不要求重输 Key，不同根地址/scheme/provider 仍拒绝', () async {
      const oldProfile = AgentModelProfile(
        id: 'profile-1',
        name: '第三方',
        model: AgentModelConfig(
          provider: 'openrouter',
          model: 'x/y',
          baseURL: 'https://API.Example.com/',
        ),
      );
      final gateway = FakeSettingsGateway(
        hostConfig: const AgentHostConfig(
          modelProfiles: [
            AgentModelProfile(id: 'default', model: AgentModelConfig()),
            oldProfile,
          ],
          activeId: 'default',
        ),
      );
      gateway.apiKeys[oldProfile.credentialStorageRef] = 'sk-old-address';
      var callbackCalls = 0;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controller.dispose);

      AgentHostConfig configWith(AgentModelConfig model) =>
          gateway.hostConfig.copyWith(
            modelProfiles: [
              const AgentModelProfile(id: 'default', model: AgentModelConfig()),
              AgentModelProfile(id: 'profile-1', name: '第三方', model: model),
            ],
          );

      const equivalent = AgentModelConfig(
        provider: '  openrouter ',
        model: 'x/y-pro',
        baseURL: 'https://api.example.com:443/',
      );
      final saved = await controller.applyHostConfig(
        configWith(equivalent),
        editedProfileId: 'profile-1',
      );
      expect(saved, isNull);
      expect(gateway.savedHostConfigs, hasLength(1));
      expect(
        gateway.hostConfig.modelProfiles[1].model.baseURL,
        'https://api.example.com:443/',
      );
      expect(
        gateway.apiKeys[oldProfile.credentialStorageRef],
        'sk-old-address',
      );
      expect(callbackCalls, 0);

      final beforeCount = gateway.savedHostConfigs.length;
      for (final changed in const [
        AgentModelConfig(
          provider: 'anthropic',
          model: 'x/y-pro',
          baseURL: 'https://api.example.com',
        ),
        AgentModelConfig(
          provider: 'openrouter',
          model: 'x/y-pro',
          baseURL: 'http://api.example.com',
        ),
        AgentModelConfig(
          provider: 'openrouter',
          model: 'x/y-pro',
          baseURL: 'https://other.example.com',
        ),
        AgentModelConfig(
          provider: 'openrouter',
          model: 'x/y-pro',
          baseURL: 'https://api.example.com:8443',
        ),
      ]) {
        final denied = await controller.applyHostConfig(
          configWith(changed),
          editedProfileId: 'profile-1',
        );
        expect(denied, contains('不能继续使用原地址保存的 API Key'));
      }
      expect(gateway.savedHostConfigs.length, beforeCount);
      expect(
        gateway.apiKeys[oldProfile.credentialStorageRef],
        'sk-old-address',
      );
      expect(callbackCalls, 0);
    });

    test('applyHostConfig 变更地址：先清除原 Key 后允许保存', () async {
      const oldProfile = AgentModelProfile(
        id: 'profile-1',
        model: AgentModelConfig(provider: 'openrouter', model: 'x/y'),
      );
      final gateway = FakeSettingsGateway(
        hostConfig: const AgentHostConfig(
          modelProfiles: [
            AgentModelProfile(id: 'default', model: AgentModelConfig()),
            oldProfile,
          ],
          activeId: 'default',
        ),
      );
      gateway.apiKeys[oldProfile.credentialStorageRef] = 'sk-old';
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async {},
      );
      addTearDown(controller.dispose);

      // 非 active 档案清除 Key 不触发重启回调。
      var callbackCalls = 0;
      final controllerWithCallback = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async => callbackCalls++,
      );
      addTearDown(controllerWithCallback.dispose);
      final cleared = await controllerWithCallback.clearApiKey(
        oldProfile.credentialStorageRef,
      );
      expect(cleared, isNull);
      expect(callbackCalls, 0);
      expect(await gateway.hasApiKey(oldProfile.credentialStorageRef), isFalse);

      const movedProfile = AgentModelProfile(
        id: 'profile-1',
        model: AgentModelConfig(
          provider: 'openrouter',
          model: 'x/y',
          baseURL: 'https://other.example.com',
        ),
      );
      final saved = await controller.applyHostConfig(
        gateway.hostConfig.copyWith(
          modelProfiles: const [
            AgentModelProfile(id: 'default', model: AgentModelConfig()),
            movedProfile,
          ],
        ),
        editedProfileId: 'profile-1',
      );
      expect(saved, isNull);
      expect(callbackCalls, 0);
    });

    test('applyHostConfig 重启失败：恢复原配置与原 Key（含原本不存在与回滚失败提示）', () async {
      const alt = AgentModelProfile(
        id: 'profile-1',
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
      gateway.apiKeys[alt.credentialStorageRef] = 'sk-original';
      final initial = gateway.hostConfig;
      final controller = buildTestController(
        gateway: gateway,
        onModelConfigSaved: () async =>
            throw AgentHostException(AgentHostErrorCode.hostExited, '启动失败'),
      );
      addTearDown(controller.dispose);
      final next = initial.copyWith(
        modelProfiles: const [
          AgentModelProfile(id: 'default', model: AgentModelConfig()),
          AgentModelProfile(
            id: 'profile-1',
            model: AgentModelConfig(
              provider: 'openrouter',
              model: 'x/y',
              baseURL: 'https://new.example.com',
            ),
          ),
        ],
      );

      final failed = await controller.applyHostConfig(
        next,
        newApiKey: 'sk-new',
        apiKeyCredentialRef: alt.credentialStorageRef,
        editedProfileId: 'profile-1',
      );
      expect(failed, contains('重启内嵌 Agent 失败'));
      expect(gateway.hostConfig, initial);
      expect(gateway.apiKeys[alt.credentialStorageRef], 'sk-original');
      expect(gateway.restoreSnapshotCalls, 1);

      // 原本不存在的 Key：失败后应被删除。
      final gateway2 = FakeSettingsGateway();
      final initial2 = gateway2.hostConfig;
      final controller2 = buildTestController(
        gateway: gateway2,
        onModelConfigSaved: () async =>
            throw AgentHostException(AgentHostErrorCode.hostExited, '启动失败'),
      );
      addTearDown(controller2.dispose);
      await controller2.applyHostConfig(
        initial2.copyWith(
          model: const AgentModelConfig(model: 'deepseek-v4-pro'),
        ),
        newApiKey: 'sk-created',
      );
      expect(gateway2.hostConfig, initial2);
      expect(gateway2.apiKeys, isEmpty);

      // 回滚本身失败：明确提示，不假成功。
      final gateway3 = FakeSettingsGateway()..failRestoreSnapshot = true;
      final controller3 = buildTestController(
        gateway: gateway3,
        onModelConfigSaved: () async =>
            throw AgentHostException(AgentHostErrorCode.hostExited, '启动失败'),
      );
      addTearDown(controller3.dispose);
      final failed3 = await controller3.applyHostConfig(
        gateway3.hostConfig.copyWith(
          model: const AgentModelConfig(model: 'deepseek-v4-pro'),
        ),
        newApiKey: 'sk-created',
      );
      expect(failed3, contains('自动恢复原配置与 API Key 失败'));
      expect(controller3.errorText, failed3);
    });

    test('applyModelConfig 在 v2 档案下写当前档案派生 Key，不丢其他档案', () async {
      const alt = AgentModelProfile(
        id: 'profile-1',
        model: AgentModelConfig(model: 'deepseek-v4-pro'),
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
      gateway.apiKeys['DEEPSEEK_API_KEY'] = 'sk-default';
      final controller = buildTestController(gateway: gateway);
      addTearDown(controller.dispose);

      final message = await controller.applyModelConfig(
        const AgentModelConfig(model: 'deepseek-v4-flash'),
        newApiKey: 'sk-alt-new',
      );

      expect(message, isNull);
      expect(gateway.hostConfig.modelProfiles, hasLength(2));
      expect(gateway.hostConfig.activeId, 'profile-1');
      expect(gateway.hostConfig.activeProfile.model.model, 'deepseek-v4-flash');
      expect(gateway.savedKeys.single.credentialRef, alt.credentialStorageRef);
      expect(gateway.apiKeys['DEEPSEEK_API_KEY'], 'sk-default');
      expect(gateway.apiKeys[alt.credentialStorageRef], 'sk-alt-new');

      // 换地址且旧 Key 保留 → 拒绝。
      final denied = await controller.applyModelConfig(
        const AgentModelConfig(
          model: 'deepseek-v4-flash',
          baseURL: 'https://other.example.com',
        ),
      );
      expect(denied, contains('不能继续使用原地址保存的 API Key'));
    });
  });

  group('AgentChatController 释放与提示清理', () {
    test('dispose 取消事件订阅，之后事件不再写入 store', () async {
      final harness = await openSeeded();
      final controller = harness.controller;
      expect(harness.host.hasEventListener, isTrue);

      controller.dispose();
      await settleHostEvents();
      expect(harness.host.hasEventListener, isFalse);

      harness.host.emit(assistantEvent(text: '释放后的消息'));
      await settleHostEvents();

      expect(harness.store.appendHostEventCalls, 0);
      expect(controller.events, isEmpty);
    });

    test('dispose 后调用方法与 refreshSessions 不会抛出', () async {
      final harness = await openSeeded();
      harness.controller.dispose();

      await harness.controller.refreshSessions();
      await harness.controller.sendMessage('你好');
      await harness.controller.newSession();
      await harness.controller.openSession('s1');
      await harness.controller.stopAndRestart();
      expect(harness.host.newSessionCalls, 0);
      expect(harness.host.prompts, isEmpty);
    });

    test('clearErrorText / clearInfoNotice 清空对应提示并通知', () async {
      final harness = await openSeeded();
      final controller = harness.controller;
      // 由重启失败产生全局 errorText（回合错误已改由消息流单显）。
      harness.host.onStopAndRestart = () async =>
          throw AgentHostException(AgentHostErrorCode.hostBusy, '宿主忙');
      await controller.stopAndRestart();
      expect(controller.errorText, isNotNull);

      controller.clearErrorText();
      expect(controller.errorText, isNull);

      harness.host.onStopAndRestart = () async => makeStartInfo();
      await controller.stopAndRestart();
      expect(controller.infoNotice, isNotNull);
      controller.clearInfoNotice();
      expect(controller.infoNotice, isNull);
    });
  });

  group('未决交互与事件合并加固', () {
    test('切换会话：未决审批/提问先向宿主回 rejected/cancelled，再切换，不静默丢弃', () async {
      final harness = await openSeeded();
      harness.host.emit(approvalRequested());
      harness.host.emit(questionAsked());
      await settleHostEvents();
      expect(harness.controller.pendingApprovals, hasLength(1));
      expect(harness.controller.pendingQuestions, hasLength(1));

      final store = harness.store;
      store.seedSession(makeSummary(id: 's2', title: '会话二'));
      harness.host.onOpenSession = (id) async => SessionOpenResult(
        session: store.sessions[id] ?? makeSummary(id: id),
        contextState: AgentSessionContextState.active,
        resumed: true,
      );
      await harness.controller.openSession('s2');

      expect(harness.host.approvalCalls, hasLength(1));
      expect(harness.host.approvalCalls.single.requestId.value, 'req-1');
      expect(
        harness.host.approvalCalls.single.decision,
        ApprovalDecision.rejected,
      );
      expect(harness.host.questionCalls, hasLength(1));
      expect(harness.host.questionCalls.single.requestId.value, 'q-req-1');
      expect(harness.host.questionCalls.single.answer.cancelled, isTrue);
      expect(harness.controller.pendingApprovals, isEmpty);
      expect(harness.controller.pendingQuestions, isEmpty);
      expect(harness.controller.currentSessionId, 's2');
    });

    test('新建会话：未决审批/提问同样回 rejected/cancelled', () async {
      final harness = await openSeeded();
      harness.host.emit(approvalRequested());
      await settleHostEvents();
      expect(harness.controller.pendingApprovals, hasLength(1));

      await harness.controller.newSession();

      expect(harness.host.approvalCalls, hasLength(1));
      expect(
        harness.host.approvalCalls.single.decision,
        ApprovalDecision.rejected,
      );
      expect(harness.controller.pendingApprovals, isEmpty);
      expect(harness.controller.currentSessionId, isNotNull);
    });

    test('stopAndRestart 失败（hostBusy）：不清空当前会话视图与未决审批', () async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '会话一'));
      store.seedEvents('s1', <AgentSessionEventRecord>[userRecord(1, '已有消息')]);
      final harness = await openSeeded(store: store);
      harness.host.emit(approvalRequested());
      await settleHostEvents();
      expect(harness.controller.pendingApprovals, hasLength(1));
      final eventsBefore = harness.controller.events;

      harness.host.onStopAndRestart = () async =>
          throw AgentHostException(AgentHostErrorCode.hostBusy, '已有回合进行中');
      await harness.controller.stopAndRestart();

      expect(harness.controller.errorText, isNotNull);
      expect(harness.controller.currentSessionId, 's1');
      expect(harness.controller.events, same(eventsBefore));
      expect(harness.controller.pendingApprovals, hasLength(1));
      expect(harness.host.approvalCalls, isEmpty);
      expect(harness.controller.infoNotice, isNull);
    });

    test('openSession 读盘期间到达的实时事件不被覆盖：先清空旧会话，按 seq 去重合并排序', () async {
      final store = FakeAgentSessionStore();
      store.seedSession(makeSummary(id: 's1', title: '旧会话'));
      store.seedSession(makeSummary(id: 's2', title: '新会话'));
      store.seedEvents('s1', <AgentSessionEventRecord>[
        userRecord(1, '旧会话消息'),
        assistantRecord(2, '旧会话回复'),
      ]);
      store.seedEvents('s2', <AgentSessionEventRecord>[
        userRecord(1, '新会话历史', sessionId: 's2'),
      ]);
      final host = FakeAgentHost();
      final controller = buildTestController(host: host, store: store);
      addTearDown(controller.dispose);
      host.onOpenSession = (id) async => SessionOpenResult(
        session: store.sessions[id] ?? makeSummary(id: id),
        contextState: AgentSessionContextState.active,
        resumed: true,
      );
      await controller.openSession('s1');
      expect(controller.events.map((e) => e.payload['text']), <Object?>[
        '旧会话消息',
        '旧会话回复',
      ]);

      var checkedDuringRead = false;
      store.beforeReadEvents = () async {
        host.emit(
          assistantEvent(sessionId: 's2', messageId: 'm2', text: '实时消息'),
        );
        await settleHostEvents();
        checkedDuringRead = true;
        // 读盘未完成期间不得仍展示上一会话的事件。
        expect(
          controller.events.where((e) => e.payload['text'] == '旧会话消息'),
          isEmpty,
        );
      };
      await controller.openSession('s2');
      store.beforeReadEvents = null;

      expect(checkedDuringRead, isTrue);
      expect(controller.currentSessionId, 's2');
      expect(controller.events.map((e) => e.seq), <int>[1, 2]);
      expect(controller.events.map((e) => e.payload['text']), <Object?>[
        '新会话历史',
        '实时消息',
      ]);
      expect(controller.events.every((e) => e.sessionId == 's2'), isTrue);
    });

    test('落盘失败的临时记录用负 seq，不占用真实 seq 空间、不挤掉真实记录', () async {
      final harness = await openSeeded();
      final controller = harness.controller;
      harness.store.failAppendHostEvent = true;

      harness.host.emit(assistantEvent(messageId: 'm-local', text: '本地临时记录'));
      await settleHostEvents();
      expect(controller.events, hasLength(1));
      expect(controller.events.single.seq, lessThan(0));

      harness.store.failAppendHostEvent = false;
      harness.host.emit(assistantEvent(messageId: 'm-real-1', text: '真实记录一'));
      await settleHostEvents();
      harness.host.emit(assistantEvent(messageId: 'm-real-2', text: '真实记录二'));
      await settleHostEvents();

      expect(controller.events, hasLength(3));
      final realSeqs = controller.events
          .where((e) => e.seq > 0)
          .map((e) => e.seq)
          .toList();
      expect(realSeqs, <int>[1, 2]);
      expect(controller.events.where((e) => e.seq < 0), hasLength(1));
      expect(
        controller.events.map((e) => e.payload['text']),
        containsAll(<String>['本地临时记录', '真实记录一', '真实记录二']),
      );
    });
  });

  group('buildChatItems 配对', () {
    test('user 与 assistant 文本项按顺序生成', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        userRecord(1, '帮我做个书源'),
        assistantRecord(2, '好的，请稍等', messageId: 'm1'),
      ]);

      expect(items, hasLength(2));
      expect(items[0], isA<ChatUserItem>());
      expect((items[0] as ChatUserItem).text, '帮我做个书源');
      expect(items[0].itemKey, 'user-1');
      expect(items[1], isA<ChatAssistantItem>());
      final assistant = items[1] as ChatAssistantItem;
      expect(assistant.text, '好的，请稍等');
      expect(assistant.turn, 1);
      expect(assistant.step, 1);
    });

    test('空文本的 user/assistant 被忽略', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        userRecord(1, '   '),
        assistantRecord(2, ''),
        userRecord(3, '有内容'),
      ]);
      expect(items, hasLength(1));
      expect((items.single as ChatUserItem).text, '有内容');
    });

    test('tool.call 单独出现 → 运行中的工具卡', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        toolCallRecord(1, callId: 'call-1', toolName: 'mcp_source_draft'),
      ]);

      expect(items, hasLength(1));
      final tool = items.single as ChatToolItem;
      expect(tool.callId, 'call-1');
      expect(tool.toolName, 'mcp_source_draft');
      expect(tool.status, ToolCallStatus.running);
      expect(tool.argumentsPreview, '{"title":"测试书源"}');
      expect(tool.orphan, isFalse);
      expect(tool.resultText, isEmpty);
      expect(tool.resultAt, isNull);
    });

    test('tool.call + tool.result 成功 → 合并为同一张成功卡', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        toolCallRecord(1, callId: 'call-1'),
        toolResultRecord(2, callId: 'call-1', textPreview: '{"saved":true}'),
      ]);

      expect(items, hasLength(1));
      final tool = items.single as ChatToolItem;
      expect(tool.status, ToolCallStatus.success);
      expect(tool.resultText, '{"saved":true}');
      expect(tool.resultAt, kTestNow);
      expect(tool.seq, 1, reason: '卡片保留在 call 出现的位置');
    });

    test('tool.call + tool.result(isError) → 失败卡', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        toolCallRecord(1, callId: 'call-1'),
        toolResultRecord(
          2,
          callId: 'call-1',
          isError: true,
          textPreview: '工具执行失败',
        ),
      ]);

      final tool = items.single as ChatToolItem;
      expect(tool.status, ToolCallStatus.failed);
      expect(tool.resultText, '工具执行失败');
    });

    test('孤立 tool.result：按 callId 独立成卡，状态由 isError 决定', () {
      final okItems = buildChatItems(<AgentSessionEventRecord>[
        toolResultRecord(5, callId: 'call-x', textPreview: 'ok'),
      ]);
      expect(okItems, hasLength(1));
      final ok = okItems.single as ChatToolItem;
      expect(ok.orphan, isTrue);
      expect(ok.callId, 'call-x');
      expect(ok.status, ToolCallStatus.success);
      expect(ok.toolName, '工具结果');
      expect(ok.resultText, 'ok');

      final failedItems = buildChatItems(<AgentSessionEventRecord>[
        toolResultRecord(6, callId: 'call-y', isError: true, textPreview: '超时'),
      ]);
      final failed = failedItems.single as ChatToolItem;
      expect(failed.orphan, isTrue);
      expect(failed.status, ToolCallStatus.failed);
      expect(failed.toolName, '工具结果');
    });

    test('两个工具调用交错返回：各自配对到正确卡片', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        toolCallRecord(1, callId: 'a', toolName: 'tool_a'),
        toolCallRecord(2, callId: 'b', toolName: 'tool_b'),
        toolResultRecord(3, callId: 'b', isError: true, textPreview: 'b 失败'),
        toolResultRecord(4, callId: 'a', textPreview: 'a 成功'),
      ]);

      expect(items, hasLength(2));
      final a = items[0] as ChatToolItem;
      final b = items[1] as ChatToolItem;
      expect(a.callId, 'a');
      expect(a.status, ToolCallStatus.success);
      expect(a.resultText, 'a 成功');
      expect(b.callId, 'b');
      expect(b.status, ToolCallStatus.failed);
      expect(b.resultText, 'b 失败');
    });

    test('assistant.message 里带 toolCalls 不会重复生成工具卡', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        assistantRecord(
          1,
          '我来调用工具',
          toolCalls: const <Map<String, Object?>>[
            <String, Object?>{
              'callId': 'call-1',
              'name': 'mcp_source_draft',
              'argumentsPreview': '{}',
            },
          ],
        ),
        toolCallRecord(2, callId: 'call-1'),
        toolResultRecord(3, callId: 'call-1'),
      ]);

      expect(items.whereType<ChatToolItem>(), hasLength(1));
      expect(items.whereType<ChatAssistantItem>(), hasLength(1));
    });

    test('turn.ended error + MISSING_CREDENTIAL → 中文 Key 提示行', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        turnEndedRecord(
          1,
          kind: 'error',
          errorCode: 'MISSING_CREDENTIAL',
          errorMessage: 'missing api key',
        ),
      ]);

      expect(items, hasLength(1));
      final notice = items.single as ChatNoticeItem;
      expect(notice.kind, ChatNoticeKind.error);
      expect(notice.text, kMissingCredentialMessage);
    });

    test('turn.ended error 其它错误：优先宿主消息，其次错误码', () {
      final withMessage = buildChatItems(<AgentSessionEventRecord>[
        turnEndedRecord(
          1,
          kind: 'error',
          errorCode: 'RPC_ERROR',
          errorMessage: '上游超时',
        ),
      ]);
      expect((withMessage.single as ChatNoticeItem).text, '上游超时');
      expect((withMessage.single as ChatNoticeItem).kind, ChatNoticeKind.error);

      final withCode = buildChatItems(<AgentSessionEventRecord>[
        turnEndedRecord(2, kind: 'error', errorCode: 'MODEL_OVERLOADED'),
      ]);
      expect(
        (withCode.single as ChatNoticeItem).text,
        contains('MODEL_OVERLOADED'),
      );

      final bare = buildChatItems(<AgentSessionEventRecord>[
        turnEndedRecord(3, kind: 'error'),
      ]);
      expect((bare.single as ChatNoticeItem).kind, ChatNoticeKind.error);
      expect((bare.single as ChatNoticeItem).text, isNotEmpty);
    });

    test('turn.ended interrupted → 中断提示行带说明', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        turnEndedRecord(1, kind: 'interrupted', rawKind: 'cancelled'),
      ]);

      final notice = items.single as ChatNoticeItem;
      expect(notice.kind, ChatNoticeKind.interrupted);
      expect(notice.text, '回合已中断');
      expect(notice.detail, contains('会丢失会话上下文'));
      expect(notice.detail, contains('本地历史仍可查看'));
      expect(notice.detail, isNot(contains('重启后继续')));
    });

    test('turn.ended completed 不产生任何项；未知 kind 生成 info 提示', () {
      expect(
        buildChatItems(<AgentSessionEventRecord>[
          turnEndedRecord(1, kind: 'completed'),
        ]),
        isEmpty,
      );

      final unknown = buildChatItems(<AgentSessionEventRecord>[
        turnEndedRecord(2, kind: 'unknown', rawKind: 'weird'),
      ]);
      expect(unknown, hasLength(1));
      expect((unknown.single as ChatNoticeItem).kind, ChatNoticeKind.info);
      expect((unknown.single as ChatNoticeItem).text, contains('weird'));
    });

    test('非展示事件（turn.started/session.status/context.resolved/approval/question）被忽略', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        turnStartedRecord(1),
        makeRecord(
          seq: 2,
          sessionId: 's1',
          type: AgentSessionEventType.sessionStatus,
          payload: const <String, Object?>{'status': 'running'},
        ),
        makeRecord(
          seq: 3,
          sessionId: 's1',
          type: AgentSessionEventType.contextResolved,
          payload: const <String, Object?>{
            'provider': 'deepseek-official',
            'model': 'deepseek-v4-flash',
          },
        ),
        makeRecord(
          seq: 4,
          sessionId: 's1',
          type: AgentSessionEventType.approvalRequested,
          payload: const <String, Object?>{
            'requestId': 'r1',
            'toolName': 't',
            'reason': 'r',
          },
        ),
        makeRecord(
          seq: 5,
          sessionId: 's1',
          type: AgentSessionEventType.questionAsked,
          payload: const <String, Object?>{
            'requestId': 'q1',
            'questions': <Object?>[],
          },
        ),
      ]);

      expect(items, isEmpty);
    });

    test('混合事件序列：保持出现顺序且 itemKey 唯一', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        userRecord(1, '帮我做个书源'),
        turnStartedRecord(2),
        assistantRecord(3, '好的，先检查一下'),
        toolCallRecord(4, callId: 'c1'),
        toolResultRecord(5, callId: 'c1', textPreview: 'ok'),
        assistantRecord(6, '已完成', messageId: 'm2'),
        turnEndedRecord(7),
      ]);

      expect(items.map((item) => item.runtimeType), <Type>[
        ChatUserItem,
        ChatAssistantItem,
        ChatToolItem,
        ChatAssistantItem,
      ]);
      final keys = items.map((item) => item.itemKey).toSet();
      expect(keys, hasLength(items.length));
    });

    test('showChatItems 的 payload 缺字段时容错不抛错', () {
      final items = buildChatItems(<AgentSessionEventRecord>[
        makeRecord(
          seq: 1,
          sessionId: 's1',
          type: AgentSessionEventType.toolCall,
          payload: const <String, Object?>{},
        ),
        makeRecord(
          seq: 2,
          sessionId: 's1',
          type: AgentSessionEventType.toolResult,
          payload: const <String, Object?>{},
        ),
        makeRecord(
          seq: 3,
          sessionId: 's1',
          type: AgentSessionEventType.assistantMessage,
          payload: const <String, Object?>{'text': '只有文本'},
        ),
      ]);

      expect(items, hasLength(2));
      expect(items[0], isA<ChatToolItem>());
      expect((items[0] as ChatToolItem).status, ToolCallStatus.success);
      expect(items[1], isA<ChatAssistantItem>());
    });
  });
}

/// 让 [appendDraft] 抛错的内存 store（其余行为沿用 fake 实现）。
class _FailingDraftStore extends FakeAgentSessionStore {
  @override
  Future<AgentSessionEventRecord> appendDraft(
    AgentSessionEventDraft draft,
  ) async {
    throw AgentStoreException('写入会话事件失败');
  }
}
