/// 内嵌 Agent 会话测试支撑：fake 宿主、fake 会话存储、fake 设置网关与摘要构造器。
/// 覆盖 [AgentHost]、[AgentSessionStore]、[AgentSettingsGateway] 三个契约接口。
library;

import 'dart:async';

import 'package:legado_cross/features/reader/application/agent_chat_controller.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';

final DateTime kTestNow = DateTime.utc(2026, 12, 23, 10, 0, 0);

/// 宿主侧动作记录（便于断言 controller 调了谁、传了什么）。
typedef PromptCall = ({String sessionId, String text});
typedef ApprovalCall = ({RpcRequestId requestId, ApprovalDecision decision});
typedef QuestionCall = ({RpcRequestId requestId, QuestionAnswer answer});
typedef SavedKeyCall = ({String credentialRef, String value});

/// 可编程的 fake [AgentHost]：不启动任何进程，仅在内存里记录调用并手动推事件。
class FakeAgentHost implements AgentHost {
  FakeAgentHost({
    AgentHostState initialState = AgentHostState.ready,
    DateTime? clock,
  }) : _state = initialState,
       clock = clock ?? kTestNow;

  final DateTime clock;
  AgentHostState _state;
  final StreamController<AgentHostEvent> _events =
      StreamController<AgentHostEvent>.broadcast();
  int _idSeed = 0;

  // 可配置行为
  Future<SessionOpenResult> Function()? onNewSession;
  Future<SessionOpenResult> Function(String sessionId)? onOpenSession;
  Future<PromptReceipt> Function(String sessionId, String text)? onPrompt;
  Future<void> Function(RpcRequestId requestId, ApprovalDecision decision)?
  onRespondApproval;
  Future<void> Function(RpcRequestId requestId, QuestionAnswer answer)?
  onAnswerQuestion;
  Future<HostStartInfo> Function()? onStopAndRestart;

  // 调用记录
  int newSessionCalls = 0;
  final List<String> openedSessionIds = <String>[];
  final List<PromptCall> prompts = <PromptCall>[];
  final List<ApprovalCall> approvalCalls = <ApprovalCall>[];
  final List<QuestionCall> questionCalls = <QuestionCall>[];
  int stopAndRestartCalls = 0;
  bool closed = false;

  bool get hasEventListener => _events.hasListener;

  @override
  Stream<AgentHostEvent> get events => _events.stream;

  @override
  AgentCapabilities get capabilities => const AgentCapabilities(
    approvals: true,
    userQuestions: true,
    sessionResume: true,
  );

  @override
  AgentHostState get state => _state;

  void setState(AgentHostState next) => _state = next;

  void emit(AgentHostEvent event) {
    if (_events.isClosed) return;
    _events.add(event);
  }

  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) =>
      throw UnimplementedError('fake host 不启动真实进程');

  @override
  Future<List<AgentSessionSummary>> listSessions() async => const [];

  @override
  Future<SessionOpenResult> newSession() async {
    newSessionCalls++;
    final custom = onNewSession;
    if (custom != null) return custom();
    final id = 'session-${++_idSeed}';
    return SessionOpenResult(
      session: makeSummary(
        id: id,
        title: '新会话',
        createdAt: clock,
        updatedAt: clock,
      ),
      contextState: AgentSessionContextState.active,
      resumed: false,
    );
  }

  @override
  Future<SessionOpenResult> openSession(String sessionId) async {
    openedSessionIds.add(sessionId);
    final custom = onOpenSession;
    if (custom != null) return custom(sessionId);
    throw AgentHostException(AgentHostErrorCode.sessionNotFound, '未找到会话');
  }

  @override
  Future<PromptReceipt> prompt(String sessionId, String text) async {
    prompts.add((sessionId: sessionId, text: text));
    final custom = onPrompt;
    if (custom != null) return custom(sessionId, text);
    return PromptReceipt(
      sessionId: sessionId,
      kind: PromptKind.prompt,
      messageId: 'msg-${prompts.length}',
      acceptedAt: clock,
    );
  }

  @override
  Future<void> respondApproval(
    RpcRequestId requestId,
    ApprovalDecision decision,
  ) async {
    approvalCalls.add((requestId: requestId, decision: decision));
    await onRespondApproval?.call(requestId, decision);
  }

  @override
  Future<void> answerQuestion(
    RpcRequestId requestId,
    QuestionAnswer answer,
  ) async {
    questionCalls.add((requestId: requestId, answer: answer));
    await onAnswerQuestion?.call(requestId, answer);
  }

  @override
  Future<HostStartInfo> stopAndRestart() async {
    stopAndRestartCalls++;
    final custom = onStopAndRestart;
    if (custom != null) return custom();
    throw UnimplementedError('fake host 未配置 onStopAndRestart');
  }

  @override
  Future<void> close() async {
    closed = true;
  }

  Future<void> disposeStream() async {
    if (!_events.isClosed) await _events.close();
  }
}

/// 内存版 [AgentSessionStore]：行为对齐契约（seq 递增、按 updatedAt 倒序、找不到抛错）。
class FakeAgentSessionStore implements AgentSessionStore {
  FakeAgentSessionStore({DateTime? clock}) : clock = clock ?? kTestNow;

  final DateTime clock;
  final Map<String, AgentSessionSummary> sessions =
      <String, AgentSessionSummary>{};
  final Map<String, List<AgentSessionEventRecord>> eventsBySession =
      <String, List<AgentSessionEventRecord>>{};
  final Map<String, int> _seqs = <String, int>{};

  // 调用记录
  int appendHostEventCalls = 0;
  int appendDraftCalls = 0;
  int readEventsCalls = 0;
  int updateSessionCalls = 0;
  final List<AgentSessionEventDraft> appendedDrafts =
      <AgentSessionEventDraft>[];

  // 故障开关
  bool failAppendHostEvent = false;
  bool failUpdateSession = false;
  bool failCreateSession = false;
  bool failReadEvents = false;

  /// 测试钩子：readEvents 返回前的等待（模拟磁盘读取慢/竞态窗口）。
  Future<void> Function()? beforeReadEvents;

  void seedSession(AgentSessionSummary summary) {
    sessions[summary.id] = summary;
    eventsBySession.putIfAbsent(summary.id, () => <AgentSessionEventRecord>[]);
  }

  List<AgentSessionEventRecord> seedEvents(
    String sessionId,
    List<AgentSessionEventRecord> records,
  ) {
    final list = eventsBySession.putIfAbsent(
      sessionId,
      () => <AgentSessionEventRecord>[],
    );
    for (final record in records) {
      list.add(record);
      final current = _seqs[sessionId] ?? 0;
      if (record.seq > current) _seqs[sessionId] = record.seq;
    }
    return list;
  }

  @override
  Future<List<AgentSessionSummary>> listSessions() async {
    final list = sessions.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  @override
  Future<AgentSessionSummary?> findSession(String sessionId) async =>
      sessions[sessionId];

  @override
  Future<AgentSessionSummary> createSession(AgentSessionSummary summary) async {
    if (failCreateSession) {
      throw AgentStoreException('写入会话索引失败');
    }
    sessions[summary.id] = summary;
    eventsBySession.putIfAbsent(summary.id, () => <AgentSessionEventRecord>[]);
    return summary;
  }

  @override
  Future<AgentSessionSummary> updateSession(
    String sessionId,
    AgentSessionSummary Function(AgentSessionSummary current) mutate,
  ) async {
    updateSessionCalls++;
    if (failUpdateSession) {
      throw AgentStoreException('更新会话索引失败');
    }
    final current = sessions[sessionId];
    if (current == null) {
      throw AgentStoreException('未找到会话 $sessionId');
    }
    final next = mutate(current);
    sessions[sessionId] = next;
    return next;
  }

  @override
  Future<List<AgentSessionEventRecord>> appendHostEvent(
    AgentHostEvent event,
  ) async {
    appendHostEventCalls++;
    if (failAppendHostEvent) {
      throw AgentStoreException('写入事件失败');
    }
    final draft = draftSessionEventFor(event);
    if (draft == null) return const <AgentSessionEventRecord>[];
    final record = _storeDraft(draft);
    return <AgentSessionEventRecord>[record];
  }

  @override
  Future<AgentSessionEventRecord> appendDraft(
    AgentSessionEventDraft draft,
  ) async {
    appendDraftCalls++;
    appendedDrafts.add(draft);
    return _storeDraft(draft);
  }

  AgentSessionEventRecord _storeDraft(AgentSessionEventDraft draft) {
    final sessionId = draft.sessionId;
    final seq = (_seqs[sessionId] ?? 0) + 1;
    _seqs[sessionId] = seq;
    final record = AgentSessionEventRecord(
      seq: seq,
      at: draft.at,
      sessionId: sessionId,
      type: draft.type,
      payload: draft.payload,
    );
    eventsBySession
        .putIfAbsent(sessionId, () => <AgentSessionEventRecord>[])
        .add(record);
    return record;
  }

  @override
  Future<List<AgentSessionEventRecord>> readEvents(
    String sessionId, {
    int afterSeq = 0,
    int? limit,
  }) async {
    readEventsCalls++;
    final hook = beforeReadEvents;
    if (hook != null) await hook();
    if (failReadEvents) {
      throw AgentStoreException('读取事件失败');
    }
    final all = eventsBySession[sessionId] ?? const <AgentSessionEventRecord>[];
    final filtered = all.where((record) => record.seq > afterSeq).toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    if (limit != null && filtered.length > limit) {
      return filtered.sublist(0, limit);
    }
    return filtered;
  }

  @override
  Future<void> close() async {}
}

/// 内存版设置网关。
class FakeSettingsGateway implements AgentSettingsGateway {
  FakeSettingsGateway({AgentModelConfig? config, AgentHostConfig? hostConfig})
    : config = config ?? hostConfig?.model ?? const AgentModelConfig(),
      hostConfig =
          hostConfig ??
          AgentHostConfig(model: config ?? const AgentModelConfig());

  AgentModelConfig config;
  AgentHostConfig hostConfig;
  final Map<String, String> apiKeys = <String, String>{};

  // 调用记录
  int loadConfigCalls = 0;
  int saveConfigCalls = 0;
  final List<AgentModelConfig> savedConfigs = <AgentModelConfig>[];
  final List<AgentHostConfig> savedHostConfigs = <AgentHostConfig>[];
  final List<SavedKeyCall> savedKeys = <SavedKeyCall>[];
  final List<String> clearedKeys = <String>[];

  // 故障开关
  bool failSaveConfig = false;
  bool failSaveApiKey = false;
  bool failClearApiKey = false;
  bool failLoadConfig = false;
  bool failHasApiKey = false;
  bool failSnapshot = false;
  bool failRestoreSnapshot = false;
  int snapshotCalls = 0;
  int restoreSnapshotCalls = 0;

  @override
  Future<AgentSettingsSnapshot> snapshotHostConfig({
    required Set<String> credentialRefs,
  }) async {
    snapshotCalls++;
    if (failSnapshot) {
      throw AgentHostException(AgentHostErrorCode.storeFailure, '读取配置失败');
    }
    final previousHostConfig = hostConfig;
    final previousConfig = config;
    final previousKeys = <String, String?>{
      for (final ref in credentialRefs) ref: apiKeys[ref],
    };
    return _FakeSettingsSnapshot(
      gateway: this,
      previousHostConfig: previousHostConfig,
      previousConfig: previousConfig,
      previousKeys: previousKeys,
    );
  }

  @override
  Future<AgentHostConfig> loadHostConfig() async {
    loadConfigCalls++;
    if (failLoadConfig) {
      throw AgentHostException(AgentHostErrorCode.storeFailure, '读取配置失败');
    }
    return hostConfig;
  }

  @override
  Future<void> saveHostConfig(AgentHostConfig hostConfig) async {
    saveConfigCalls++;
    if (failSaveConfig) {
      throw AgentHostException(AgentHostErrorCode.storeFailure, '保存配置失败');
    }
    hostConfig.validate();
    this.hostConfig = hostConfig;
    config = hostConfig.model;
    savedHostConfigs.add(hostConfig);
    savedConfigs.add(hostConfig.model);
  }

  @override
  Future<AgentModelConfig> loadConfig() async {
    loadConfigCalls++;
    if (failLoadConfig) {
      throw AgentHostException(AgentHostErrorCode.storeFailure, '读取配置失败');
    }
    return config;
  }

  @override
  Future<void> saveConfig(AgentModelConfig config) async {
    saveConfigCalls++;
    if (failSaveConfig) {
      throw AgentHostException(AgentHostErrorCode.storeFailure, '保存配置失败');
    }
    this.config = config;
    final current = hostConfig;
    hostConfig = current.copyWith(
      modelProfiles: [
        for (final profile in current.modelProfiles)
          if (profile.id == current.activeId)
            AgentModelProfile(id: profile.id, name: profile.name, model: config)
          else
            profile,
      ],
    );
    savedConfigs.add(config);
    savedHostConfigs.add(hostConfig);
  }

  @override
  Future<bool> hasApiKey(String credentialRef) async {
    if (failHasApiKey) {
      throw AgentHostException(AgentHostErrorCode.storeFailure, '读取凭证失败');
    }
    final key = apiKeys[credentialRef];
    return key != null && key.isNotEmpty;
  }

  @override
  Future<void> saveApiKey(String credentialRef, String value) async {
    if (failSaveApiKey) {
      throw AgentHostException(AgentHostErrorCode.storeFailure, '保存凭证失败');
    }
    apiKeys[credentialRef] = value;
    savedKeys.add((credentialRef: credentialRef, value: value));
  }

  @override
  Future<void> clearApiKey(String credentialRef) async {
    if (failClearApiKey) {
      throw AgentHostException(AgentHostErrorCode.storeFailure, '清除凭证失败');
    }
    apiKeys.remove(credentialRef);
    clearedKeys.add(credentialRef);
  }
}

class _FakeSettingsSnapshot implements AgentSettingsSnapshot {
  _FakeSettingsSnapshot({
    required this.gateway,
    required this.previousHostConfig,
    required this.previousConfig,
    required this.previousKeys,
  });

  final FakeSettingsGateway gateway;
  final AgentHostConfig previousHostConfig;
  final AgentModelConfig previousConfig;
  final Map<String, String?> previousKeys;
  bool _restored = false;

  @override
  Future<void> restore() async {
    if (_restored) return;
    gateway.restoreSnapshotCalls++;
    if (gateway.failRestoreSnapshot) {
      throw AgentHostException(AgentHostErrorCode.storeFailure, '恢复配置失败');
    }
    _restored = true;
    gateway.hostConfig = previousHostConfig;
    gateway.config = previousConfig;
    for (final entry in previousKeys.entries) {
      final value = entry.value;
      if (value == null) {
        gateway.apiKeys.remove(entry.key);
      } else {
        gateway.apiKeys[entry.key] = value;
      }
    }
  }

  @override
  void dispose() {
    previousKeys.clear();
  }
}

/// 构造会话摘要（测试默认值可省）。
AgentSessionSummary makeSummary({
  required String id,
  String title = '会话',
  DateTime? createdAt,
  DateTime? updatedAt,
  String runtimeVersion = '0.1.0',
  String model = 'deepseek-v4-flash',
  AgentSessionContextState contextState = AgentSessionContextState.active,
  List<String> draftRefs = const <String>[],
  AgentSessionLastStatus lastStatus = AgentSessionLastStatus.idle,
}) {
  final created = createdAt ?? kTestNow;
  return AgentSessionSummary(
    id: id,
    title: title,
    createdAt: created,
    updatedAt: updatedAt ?? created,
    runtimeVersion: runtimeVersion,
    model: model,
    contextState: contextState,
    draftRefs: draftRefs,
    lastStatus: lastStatus,
  );
}

/// 构造事件记录（测试里直接种入 fake store）。
AgentSessionEventRecord makeRecord({
  required int seq,
  required String sessionId,
  required AgentSessionEventType type,
  Map<String, Object?> payload = const <String, Object?>{},
  DateTime? at,
}) {
  return AgentSessionEventRecord(
    seq: seq,
    at: at ?? kTestNow,
    sessionId: sessionId,
    type: type,
    payload: payload,
  );
}

/// 常用事件记录构造器。
AgentSessionEventRecord userRecord(
  int seq,
  String text, {
  String sessionId = 's1',
}) => makeRecord(
  seq: seq,
  sessionId: sessionId,
  type: AgentSessionEventType.userMessage,
  payload: <String, Object?>{'text': text},
);

AgentSessionEventRecord assistantRecord(
  int seq,
  String text, {
  String sessionId = 's1',
  String messageId = 'm1',
  int turn = 1,
  int step = 1,
  List<Map<String, Object?>> toolCalls = const <Map<String, Object?>>[],
}) => makeRecord(
  seq: seq,
  sessionId: sessionId,
  type: AgentSessionEventType.assistantMessage,
  payload: <String, Object?>{
    'turn': turn,
    'step': step,
    'messageId': messageId,
    'text': text,
    'toolCalls': toolCalls,
  },
);

AgentSessionEventRecord toolCallRecord(
  int seq, {
  String sessionId = 's1',
  String callId = 'call-1',
  String toolName = 'mcp_source_draft',
  String argumentsPreview = '{"title":"测试书源"}',
  int turn = 1,
  int step = 1,
}) => makeRecord(
  seq: seq,
  sessionId: sessionId,
  type: AgentSessionEventType.toolCall,
  payload: <String, Object?>{
    'turn': turn,
    'step': step,
    'callId': callId,
    'toolName': toolName,
    'argumentsPreview': argumentsPreview,
  },
);

AgentSessionEventRecord toolResultRecord(
  int seq, {
  String sessionId = 's1',
  String callId = 'call-1',
  bool isError = false,
  String textPreview = '{"ok":true}',
  int turn = 1,
  int step = 1,
}) => makeRecord(
  seq: seq,
  sessionId: sessionId,
  type: AgentSessionEventType.toolResult,
  payload: <String, Object?>{
    'turn': turn,
    'step': step,
    'callId': callId,
    'isError': isError,
    'textPreview': textPreview,
  },
);

AgentSessionEventRecord turnStartedRecord(
  int seq, {
  String sessionId = 's1',
  int turn = 1,
}) => makeRecord(
  seq: seq,
  sessionId: sessionId,
  type: AgentSessionEventType.turnStarted,
  payload: <String, Object?>{'turn': turn},
);

AgentSessionEventRecord turnEndedRecord(
  int seq, {
  String sessionId = 's1',
  int turn = 1,
  String kind = 'completed',
  String? rawKind,
  String? errorCode,
  String? errorMessage,
}) => makeRecord(
  seq: seq,
  sessionId: sessionId,
  type: AgentSessionEventType.turnEnded,
  payload: <String, Object?>{
    'turn': turn,
    'kind': kind,
    'rawKind': ?rawKind,
    'errorCode': ?errorCode,
    'errorMessage': ?errorMessage,
  },
);

/// 组装测试用控制器，并把三者串好。
AgentChatController buildTestController({
  FakeAgentHost? host,
  FakeAgentSessionStore? store,
  FakeSettingsGateway? gateway,
  Future<void> Function()? onModelConfigSaved,
}) {
  return AgentChatController(
    host: host ?? FakeAgentHost(),
    store: store ?? FakeAgentSessionStore(),
    gateway: gateway ?? FakeSettingsGateway(),
    onModelConfigSaved: onModelConfigSaved,
  );
}

/// 让宿主事件流与控制器内部的串行队列喘口气。
Future<void> settleHostEvents([int rounds = 6]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
