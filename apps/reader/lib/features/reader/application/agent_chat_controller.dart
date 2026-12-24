import 'dart:async';

import 'package:flutter/foundation.dart'
    show ChangeNotifier, debugPrint, immutable;

import '../../../services/agent_host/agent_host.dart';

/// 模型配置与凭据变更的存储层快照。
///
/// 快照在网关内部保存变更前的配置与凭据（明文不暴露给控制器或界面）；
/// 写入或重启真正失败时恢复原状，原本不存在的凭据会被删除。
abstract interface class AgentSettingsSnapshot {
  /// 恢复快照时的配置与凭据；失败抛异常。
  Future<void> restore();

  /// 变更成功或已处理完毕，释放快照持有的备份。
  void dispose();
}

/// 模型配置与凭证读写的网关。由接线层（7H）实现，控制器不直接接触设置/安全存储。
abstract interface class AgentSettingsGateway {
  Future<AgentHostConfig> loadHostConfig();

  Future<void> saveHostConfig(AgentHostConfig config);

  Future<AgentModelConfig> loadConfig();

  Future<void> saveConfig(AgentModelConfig config);

  Future<bool> hasApiKey(String credentialRef);

  Future<void> saveApiKey(String credentialRef, String value);

  Future<void> clearApiKey(String credentialRef);

  /// 在存储层创建限时快照，捕获当前宿主配置与 [credentialRefs] 对应凭据
  /// （包括原本不存在的情况），用于写入或重启失败时恢复。
  Future<AgentSettingsSnapshot> snapshotHostConfig({
    required Set<String> credentialRefs,
  });
}

/// 回合因缺少模型凭证失败时的统一中文提示（同时用于错误条与对话内错误行）。
const String kMissingCredentialMessage = '未配置模型 API Key，请打开模型配置';

/// 会话上下文丢失时的默认提示。
const String kContextLostMessage = '会话上下文已丢失，请新建会话继续';

/// 宿主进程意外退出时的错误提示。
const String kHostExitedUnexpectedMessage = '内嵌 Agent 进程已退出，请停止并重启内嵌 Agent';

/// 宿主进程按预期退出时的提示（重启完成后自动清除）。
const String kHostExitedExpectedMessage = '内嵌 Agent 进程已退出';

/// 把回合结束时的错误码/错误信息映射为面向用户的中文提示。
String turnErrorMessage({String? errorCode, String? errorMessage}) {
  final code = (errorCode ?? '').toUpperCase();
  final message = errorMessage ?? '';
  final lower = message.toLowerCase();
  if (code.contains('MISSING_CREDENTIAL') ||
      lower.contains('missing_credential') ||
      lower.contains('no api key') ||
      lower.contains('missing api key')) {
    return kMissingCredentialMessage;
  }
  final trimmed = message.trim();
  if (trimmed.isNotEmpty) return trimmed;
  if (code.isNotEmpty) return '回合执行失败（$errorCode）';
  return '回合执行失败，请稍后重试';
}

/// 把 [AgentModelConfig.validate] 抛出的英文校验信息映射为中文文案。
String modelConfigErrorText(AgentHostException error) {
  final raw = error.message;
  final lower = raw.toLowerCase();
  if (lower.contains('activeid')) {
    return '当前选中的模型配置不存在';
  }
  if (lower.contains('duplicate') && lower.contains('profile')) {
    return '模型配置标识重复';
  }
  if (lower.contains('modelprofiles')) {
    return '至少保留一个模型配置';
  }
  if (lower.contains('profile id')) {
    return '模型配置标识格式不正确';
  }
  if (lower.contains('baseurl') ||
      lower.contains('base url') ||
      lower.contains('base_url')) {
    return 'Base URL 须为 http(s) 绝对地址，且不能包含查询参数或片段';
  }
  if (lower.contains('proxy')) {
    return '代理 URL 须为 http(s) 绝对地址，且不能包含查询参数或片段';
  }
  if (lower.contains('reasoning')) {
    return '推理强度仅支持 off / low / high / max，或留空不设置';
  }
  if (lower.contains('maxtokens') ||
      lower.contains('max_tokens') ||
      lower.contains('max tokens')) {
    return '最大 Token 数必须为正整数';
  }
  if (lower.contains('credential')) {
    return '凭证引用（credentialRef）格式不正确';
  }
  if (lower.contains('provider')) return '提供方（provider）不能为空';
  if (lower.contains('model')) return '模型名称不能为空';
  final message = raw.trim();
  return message.isEmpty ? '模型配置无效' : '模型配置无效：$message';
}

/// 等待用户回应的工具审批请求。
@immutable
class PendingApproval {
  const PendingApproval({
    required this.requestId,
    required this.toolName,
    required this.reason,
    this.callId,
    this.approvalEventId,
    this.sessionId,
  });

  final RpcRequestId requestId;
  final String toolName;
  final String reason;
  final String? callId;
  final String? approvalEventId;
  final String? sessionId;

  @override
  bool operator ==(Object other) =>
      other is PendingApproval && other.requestId == requestId;

  @override
  int get hashCode => requestId.hashCode;
}

/// 等待用户作答的 Agent 提问。
@immutable
class PendingQuestion {
  const PendingQuestion({
    required this.requestId,
    required this.questions,
    this.businessRequestId,
    this.sessionId,
  });

  final RpcRequestId requestId;
  final List<AgentQuestion> questions;
  final String? businessRequestId;
  final String? sessionId;

  @override
  bool operator ==(Object other) =>
      other is PendingQuestion && other.requestId == requestId;

  @override
  int get hashCode => requestId.hashCode;
}

// ---------------------------------------------------------------------------
// 对话项（纯函数 buildChatItems 的输出）
// ---------------------------------------------------------------------------

sealed class ChatItem {
  const ChatItem({required this.at, required this.seq});

  final DateTime at;
  final int seq;

  String get itemKey;
}

final class ChatUserItem extends ChatItem {
  const ChatUserItem({
    required super.at,
    required super.seq,
    required this.text,
  });

  final String text;

  @override
  String get itemKey => 'user-$seq';
}

final class ChatAssistantItem extends ChatItem {
  const ChatAssistantItem({
    required super.at,
    required super.seq,
    required this.turn,
    required this.step,
    required this.messageId,
    required this.text,
  });

  final int turn;
  final int step;
  final String messageId;
  final String text;

  @override
  String get itemKey => 'assistant-$messageId-$turn-$step-$seq';
}

enum ToolCallStatus { running, success, failed }

final class ChatToolItem extends ChatItem {
  const ChatToolItem({
    required super.at,
    required super.seq,
    required this.callId,
    required this.toolName,
    required this.argumentsPreview,
    required this.status,
    this.resultText = '',
    this.resultAt,
    this.orphan = false,
  });

  final String callId;
  final String toolName;
  final String argumentsPreview;
  final ToolCallStatus status;
  final String resultText;
  final DateTime? resultAt;

  /// 没有配对 `tool.call` 的孤立 `tool.result`。
  final bool orphan;

  ChatToolItem copyWith({
    ToolCallStatus? status,
    String? resultText,
    DateTime? resultAt,
    String? toolName,
  }) {
    return ChatToolItem(
      at: at,
      seq: seq,
      callId: callId,
      toolName: toolName ?? this.toolName,
      argumentsPreview: argumentsPreview,
      status: status ?? this.status,
      resultText: resultText ?? this.resultText,
      resultAt: resultAt ?? this.resultAt,
      orphan: orphan,
    );
  }

  @override
  String get itemKey => 'tool-$callId-$seq';
}

enum ChatNoticeKind { error, interrupted, info }

final class ChatNoticeItem extends ChatItem {
  const ChatNoticeItem({
    required super.at,
    required super.seq,
    required this.kind,
    required this.text,
    this.detail,
  });

  final ChatNoticeKind kind;
  final String text;
  final String? detail;

  @override
  String get itemKey => 'notice-$seq';
}

String _stringOf(Object? value) =>
    value is String ? value : (value == null ? '' : value.toString());

int _intOf(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}

/// 把会话事件记录配对为可渲染的对话项（纯函数，便于单测）。
///
/// - `user.message` → 用户气泡
/// - `assistant.message` → 文本气泡（空文本忽略；工具卡由 `tool.call` 建立，避免重复）
/// - `tool.call` + `tool.result` → 按 `callId` 关联的工具卡（running / success / failed）
/// - 孤立 `tool.result` → 独立卡片（成功或失败）
/// - `turn.ended` 的 error/interrupted/unknown → 居中的提示行；completed 不产生项
/// - `context.resolved`、`session.status`、`turn.started`、审批/提问类事件不产生项
List<ChatItem> buildChatItems(List<AgentSessionEventRecord> events) {
  final items = <ChatItem>[];
  final toolIndexByCallId = <String, int>{};

  void placeTool(ChatToolItem item) {
    final existingIndex = toolIndexByCallId[item.callId];
    if (existingIndex != null &&
        existingIndex < items.length &&
        items[existingIndex] is ChatToolItem) {
      items[existingIndex] = item;
    } else {
      toolIndexByCallId[item.callId] = items.length;
      items.add(item);
    }
  }

  for (final record in events) {
    final payload = record.payload;
    switch (record.type) {
      case AgentSessionEventType.userMessage:
        final text = _stringOf(payload['text']);
        if (text.trim().isEmpty) continue;
        items.add(ChatUserItem(at: record.at, seq: record.seq, text: text));
      case AgentSessionEventType.assistantMessage:
        final text = _stringOf(payload['text']);
        if (text.trim().isEmpty) continue;
        items.add(
          ChatAssistantItem(
            at: record.at,
            seq: record.seq,
            turn: _intOf(payload['turn']),
            step: _intOf(payload['step']),
            messageId: _stringOf(payload['messageId']),
            text: text,
          ),
        );
      case AgentSessionEventType.toolCall:
        final callId = _stringOf(payload['callId']);
        placeTool(
          ChatToolItem(
            at: record.at,
            seq: record.seq,
            callId: callId,
            toolName: _stringOf(payload['toolName']),
            argumentsPreview: _stringOf(payload['argumentsPreview']),
            status: ToolCallStatus.running,
          ),
        );
      case AgentSessionEventType.toolResult:
        final callId = _stringOf(payload['callId']);
        final isError = payload['isError'] == true;
        final textPreview = _stringOf(payload['textPreview']);
        final existing = toolIndexByCallId[callId];
        if (existing != null &&
            existing < items.length &&
            items[existing] is ChatToolItem) {
          final previous = items[existing] as ChatToolItem;
          items[existing] = previous.copyWith(
            status: isError ? ToolCallStatus.failed : ToolCallStatus.success,
            resultText: textPreview,
            resultAt: record.at,
          );
        } else {
          final orphan = ChatToolItem(
            at: record.at,
            seq: record.seq,
            callId: callId,
            toolName: '工具结果',
            argumentsPreview: '',
            status: isError ? ToolCallStatus.failed : ToolCallStatus.success,
            resultText: textPreview,
            resultAt: record.at,
            orphan: true,
          );
          toolIndexByCallId[callId] = items.length;
          items.add(orphan);
        }
      case AgentSessionEventType.turnEnded:
        final kind = _stringOf(payload['kind']);
        if (kind == 'error') {
          items.add(
            ChatNoticeItem(
              at: record.at,
              seq: record.seq,
              kind: ChatNoticeKind.error,
              text: turnErrorMessage(
                errorCode: payload['errorCode'] as String?,
                errorMessage: payload['errorMessage'] as String?,
              ),
            ),
          );
        } else if (kind == 'interrupted') {
          items.add(
            ChatNoticeItem(
              at: record.at,
              seq: record.seq,
              kind: ChatNoticeKind.interrupted,
              text: '回合已中断',
              detail: '内嵌 SDK 暂不支持取消单个回合；可停止并重启，但会丢失会话上下文，本地历史仍可查看，需新建会话继续。',
            ),
          );
        } else if (kind == 'unknown') {
          final rawKind = _stringOf(payload['rawKind']).trim();
          items.add(
            ChatNoticeItem(
              at: record.at,
              seq: record.seq,
              kind: ChatNoticeKind.info,
              text: rawKind.isEmpty ? '回合已结束' : '回合已结束（$rawKind）',
            ),
          );
        }
      case AgentSessionEventType.turnStarted:
      case AgentSessionEventType.sessionStatus:
      case AgentSessionEventType.contextResolved:
      case AgentSessionEventType.approvalRequested:
      case AgentSessionEventType.approvalResolved:
      case AgentSessionEventType.questionAsked:
      case AgentSessionEventType.questionAnswered:
        break;
    }
  }
  return items;
}

// ---------------------------------------------------------------------------
// 控制器
// ---------------------------------------------------------------------------

/// 内嵌 Agent 会话控制器。只依赖契约（不依赖 Flutter widget），可直接单测。
///
/// 注意：发送消息时控制器会先把 `user.message` 写入 [store]（[AgentSessionStore.appendDraft]）
/// 并更新会话摘要，再调用 [AgentHost.prompt]。接线层需要保证 [AgentHost.prompt] 的实现
/// 不会重复写入同一条用户消息（见交接说明）。
class AgentChatController extends ChangeNotifier {
  AgentChatController({
    required this.host,
    required this.store,
    required this.gateway,
    this.onModelConfigSaved,
  }) {
    try {
      _hostState = host.state;
    } catch (error) {
      debugPrint('读取宿主初始状态失败：$error');
    }
    _subscription = host.events.listen(
      _onHostEvent,
      onError: (Object error) {
        debugPrint('宿主事件流错误：$error');
      },
    );
  }

  final AgentHost host;
  final AgentSessionStore store;
  final AgentSettingsGateway gateway;

  /// 接线层注入：模型配置或 API Key 变化后调用（通常用于重启/重建宿主，使其读取新配置）。
  final Future<void> Function()? onModelConfigSaved;

  /// 最近一次 [applyHostConfig] 是否影响 active 运行时（并触发了重启）。
  bool _lastHostConfigRestarted = false;
  bool get lastHostConfigRestarted => _lastHostConfigRestarted;

  StreamSubscription<AgentHostEvent>? _subscription;
  Future<void> _eventQueue = Future<void>.value();
  bool _disposed = false;

  bool _initialized = false;
  bool _initializing = false;
  bool _busy = false;
  String? _errorText;
  String? _infoNotice;
  AgentHostState _hostState = AgentHostState.stopped;
  List<AgentSessionSummary> _sessions = const [];
  String? _currentSessionId;
  AgentSessionSummary? _currentSession;
  List<AgentSessionEventRecord> _events = const [];
  int _nextTempSeq = -1;
  AgentSessionContextState? _contextState;
  String? _contextLostNotice;
  bool _turnRunning = false;
  List<PendingApproval> _pendingApprovals = const [];
  List<PendingQuestion> _pendingQuestions = const [];
  bool _runtimeSwapLocked = false;
  // 宿主切换/重启失败后残留的锁：仅允许下一次重试（重轮换/重配对/重保存）
  // 接管，不允许普通聊天操作闯过。
  bool _failedSwapLock = false;
  bool _sessionUnbound = false;

  // --- 只读视图 ---

  bool get initialized => _initialized;

  bool get initializing => _initializing;

  bool get busy => _busy;

  /// 全局近期错误（已脱敏文案）；由 UI 以内联条展示并允许关闭。
  String? get errorText => _errorText;

  /// 非错误类提示（例如停止并重启后的上下文丢失提示）。
  String? get infoNotice => _infoNotice;

  AgentHostState get hostState => _hostState;

  List<AgentSessionSummary> get sessions => _sessions;

  String? get currentSessionId => _currentSessionId;

  AgentSessionSummary? get currentSession => _currentSession;

  List<AgentSessionEventRecord> get events => _events;

  AgentSessionContextState? get contextState => _contextState;

  /// 上下文丢失说明（来自 `openSession` 的 notice，或 summary.contextState == lost）。
  String? get contextLostNotice => _contextLostNotice;

  bool get contextLost => _contextState == AgentSessionContextState.lost;

  bool get hasSession => _currentSessionId != null;

  /// 活动回合：最近 `turn.started` 未被 `turn.ended`，或最近 `session.status` 为 running。
  bool get turnRunning => _turnRunning;

  List<PendingApproval> get pendingApprovals => _pendingApprovals;

  List<PendingQuestion> get pendingQuestions => _pendingQuestions;

  /// 运行时切换锁：为 true 时禁止发起回合、审批、回答、会话切换等写操作，
  /// 避免运行时替换瞬间产生竞态。
  bool get runtimeSwapLocked => _runtimeSwapLocked;

  /// 宿主切换/重启后当前会话尚未在新宿主上重新打开（或恢复失败）。
  ///
  /// 为 true 时禁止发送，避免旧界面把消息发往没有打开会话的新宿主；打开/新建
  /// 会话成功或重新绑定成功后清除。
  bool get sessionUnbound => _sessionUnbound;

  /// 当前是否可安全切换内嵌运行时（无进行中操作、回合、审批或提问）。
  bool get isIdleForRuntimeSwap =>
      !_disposed &&
      !_runtimeSwapLocked &&
      !_busy &&
      !_initializing &&
      !_turnRunning &&
      _pendingApprovals.isEmpty &&
      _pendingQuestions.isEmpty;

  /// 原子地检查空闲并加锁；不空闲时返回 false。
  bool tryLockForRuntimeSwap() {
    if (!isIdleForRuntimeSwap) return false;
    _runtimeSwapLocked = true;
    _notify();
    return true;
  }

  /// 为一次宿主切换（重启、轮换令牌、重配对、保存配置）取得切换锁。
  ///
  /// 空闲时正常加锁；若锁因上一次切换失败而残留（`_failedSwapLock`），
  /// 允许本次重试接管同一把锁继续操作。进行中的回合/审批/提问或他人持锁
  /// 时拒绝并返回 false。
  bool tryLockForHostSwap() {
    if (_disposed) return false;
    if (_runtimeSwapLocked) {
      if (!_failedSwapLock) return false;
      _failedSwapLock = false;
      _notify();
      return true;
    }
    return tryLockForRuntimeSwap();
  }

  /// 释放运行时切换锁。
  void unlockRuntimeSwap() {
    _failedSwapLock = false;
    if (!_runtimeSwapLocked) return;
    _runtimeSwapLocked = false;
    _notify();
  }

  /// 宿主切换/重启失败、当前会话不再在新宿主上打开时调用：禁止发送，
  /// 直到重新绑定、打开/新建会话或新建会话成功。
  void notifyHostSwapInterrupted() {
    if (_disposed) return;
    _refreshHostState();
    if (_currentSessionId != null) _sessionUnbound = true;
    _notify();
  }

  bool get canStop =>
      !_busy &&
      !_runtimeSwapLocked &&
      (_turnRunning || _hostState == AgentHostState.ready);

  /// 顶部栏标题：当前会话标题；为空（或无会话）时显示“AI 助手”。
  String get currentSessionTitle {
    final title = _currentSession?.title.trim() ?? '';
    return title.isEmpty ? 'AI 助手' : title;
  }

  /// 不能发送时的原因文案；可发送时为 null。
  String? get sendDisabledReason {
    if (_runtimeSwapLocked) return '正在切换内嵌 Agent 运行时，请稍候';
    if (_sessionUnbound) return '会话尚未恢复，本地历史仍可查看，请重新打开或新建会话';
    if (_currentSessionId == null) return '请先新建或打开一个会话';
    if (contextLost) return '会话上下文已丢失，请新建会话继续';
    if (_turnRunning) return '回合进行中…（内嵌模式暂不支持取消）';
    if (_hostState != AgentHostState.ready) {
      return '内嵌 Agent ${hostStateLabel(_hostState)}，暂时无法发送';
    }
    if (_busy) return '正在处理上一个操作…';
    return null;
  }

  static String hostStateLabel(AgentHostState state) => switch (state) {
    AgentHostState.ready => '已就绪',
    AgentHostState.starting => '启动中',
    AgentHostState.restarting => '重启中',
    AgentHostState.stopped => '已停止',
    AgentHostState.closing => '关闭中',
    AgentHostState.closed => '已关闭',
  };

  // --- 内部工具 ---

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  static String _friendly(Object error) {
    final raw = error is AgentHostException ? error.message : error.toString();
    final text = raw.replaceFirst(RegExp(r'^\w*Exception:?\s*'), '').trim();
    return text.isEmpty ? error.toString() : text;
  }

  void _refreshHostState() {
    if (_disposed) return;
    try {
      _hostState = host.state;
    } catch (error) {
      debugPrint('读取宿主状态失败：$error');
    }
  }

  static String _titleFromPrompt(String prompt) {
    final normalized = prompt.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty) return '新会话';
    final runes = normalized.runes.toList();
    if (runes.length <= 24) return normalized;
    return '${String.fromCharCodes(runes.take(24))}…';
  }

  static bool _deriveTurnRunning(List<AgentSessionEventRecord> records) {
    for (var i = records.length - 1; i >= 0; i--) {
      final record = records[i];
      switch (record.type) {
        case AgentSessionEventType.turnEnded:
          return false;
        case AgentSessionEventType.turnStarted:
          return true;
        case AgentSessionEventType.sessionStatus:
          final status = _stringOf(record.payload['status']).toLowerCase();
          if (status == 'running') return true;
          if (status == 'idle') return false;
        default:
          continue;
      }
    }
    return false;
  }

  void _upsertSession(AgentSessionSummary summary) {
    final next = List<AgentSessionSummary>.of(_sessions);
    final index = next.indexWhere((item) => item.id == summary.id);
    if (index >= 0) {
      next[index] = summary;
    } else {
      next.insert(0, summary);
    }
    _sessions = List.unmodifiable(next);
    if (_currentSessionId == summary.id) _currentSession = summary;
  }

  void _syncCurrentSummary() {
    final id = _currentSessionId;
    if (id == null) return;
    AgentSessionSummary? found;
    for (final item in _sessions) {
      if (item.id == id) {
        found = item;
        break;
      }
    }
    if (found == null) return;
    _currentSession = found;
    if (found.contextState == AgentSessionContextState.lost) {
      _contextState = AgentSessionContextState.lost;
      _contextLostNotice ??= kContextLostMessage;
    } else {
      _contextState ??= found.contextState;
    }
  }

  Future<void> _reloadSessions() async {
    try {
      final list = await store.listSessions();
      if (_disposed) return;
      _sessions = List.unmodifiable(list);
      _syncCurrentSummary();
    } catch (error) {
      _errorText = '加载会话列表失败：${_friendly(error)}';
    }
  }

  Future<void> _updateSessionLocal(
    String sessionId,
    AgentSessionSummary Function(AgentSessionSummary current) mutate,
  ) async {
    try {
      final updated = await store.updateSession(sessionId, mutate);
      if (_disposed) return;
      _upsertSession(updated);
      _notify();
    } catch (error) {
      debugPrint('更新会话摘要失败：$error');
    }
  }

  void _mergeEvents(List<AgentSessionEventRecord> incoming) {
    if (incoming.isEmpty) return;
    final seen = <int>{for (final record in _events) record.seq};
    final next = List<AgentSessionEventRecord>.of(_events);
    var added = false;
    for (final record in incoming) {
      if (seen.add(record.seq)) {
        next.add(record);
        added = true;
      }
    }
    if (added) _events = List.unmodifiable(next);
  }

  AgentSessionEventRecord _temporaryRecord(AgentSessionEventDraft draft) {
    // 临时记录使用递减的负 seq，不占用真实记录的 seq 空间（避免后续
    // _mergeEvents 按 seq 去重时把真实落盘记录误判为重复而丢弃）。
    final localSeq = _nextTempSeq--;
    return AgentSessionEventRecord(
      seq: localSeq,
      at: draft.at,
      sessionId: draft.sessionId,
      type: draft.type,
      payload: draft.payload,
    );
  }

  /// 把磁盘历史与加载期间经事件队列合并的实时记录按 seq 去重并排序。
  List<AgentSessionEventRecord> _mergeRecordsBySeq(
    List<AgentSessionEventRecord> history,
  ) {
    final bySeq = <int, AgentSessionEventRecord>{};
    for (final record in history) {
      bySeq[record.seq] = record;
    }
    for (final record in _events) {
      bySeq.putIfAbsent(record.seq, () => record);
    }
    final merged = bySeq.values.toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    return List.unmodifiable(merged);
  }

  /// 切换/新建会话前取消当前未决审批与提问，避免静默丢弃后宿主一直等待。
  Future<void> _rejectPendingInteractions() async {
    final approvals = _pendingApprovals;
    final questions = _pendingQuestions;
    if (approvals.isEmpty && questions.isEmpty) return;
    _pendingApprovals = const [];
    _pendingQuestions = const [];
    for (final item in approvals) {
      try {
        await host.respondApproval(item.requestId, ApprovalDecision.rejected);
      } catch (error) {
        debugPrint('取消未决审批失败：$error');
      }
    }
    for (final item in questions) {
      try {
        await host.answerQuestion(item.requestId, QuestionAnswer.cancelled());
      } catch (error) {
        debugPrint('取消未决提问失败：$error');
      }
    }
  }

  // --- 生命周期 ---

  /// 刷新会话列表与宿主状态。不会自动新建或打开会话（避免副作用）。
  Future<void> initialize() async {
    if (_disposed || _initializing || _runtimeSwapLocked) return;
    _initializing = true;
    _refreshHostState();
    _notify();
    try {
      await _reloadSessions();
    } finally {
      _initialized = true;
      _initializing = false;
      _refreshHostState();
      _notify();
    }
  }

  Future<void> refreshSessions() async {
    if (_disposed || _runtimeSwapLocked) return;
    await _reloadSessions();
    _refreshHostState();
    _notify();
  }

  void clearErrorText() {
    if (_errorText == null) return;
    _errorText = null;
    _notify();
  }

  void clearInfoNotice() {
    if (_infoNotice == null) return;
    _infoNotice = null;
    _notify();
  }

  /// 新建会话：调用宿主新建、写入存储索引并设为当前会话。
  Future<void> newSession() async {
    if (_disposed || _busy || _runtimeSwapLocked) return;
    _busy = true;
    _errorText = null;
    _infoNotice = null;
    _refreshHostState();
    _notify();
    try {
      final result = await host.newSession();
      await _rejectPendingInteractions();
      final summary = result.session;
      var stored = summary;
      try {
        final existing = await store.findSession(summary.id);
        if (existing == null) {
          stored = await store.createSession(summary);
        } else {
          stored = existing;
        }
      } catch (error) {
        debugPrint('写入新会话索引失败：$error');
        _errorText = '保存新会话失败：${_friendly(error)}';
      }
      if (_disposed) return;
      _currentSessionId = summary.id;
      _sessionUnbound = false;
      _upsertSession(stored);
      _events = const [];
      _contextState = result.contextState;
      _contextLostNotice = result.contextState == AgentSessionContextState.lost
          ? (result.notice ?? kContextLostMessage)
          : result.notice;
      _turnRunning = false;
      _pendingApprovals = const [];
      _pendingQuestions = const [];
      try {
        final records = await store.readEvents(summary.id);
        _events = _mergeRecordsBySeq(records);
      } catch (error) {
        debugPrint('读取新会话事件失败：$error');
      }
      _turnRunning = _deriveTurnRunning(_events);
    } catch (error) {
      if (!_disposed) _errorText = '新建会话失败：${_friendly(error)}';
    } finally {
      if (!_disposed) {
        _busy = false;
        _refreshHostState();
        _notify();
      }
    }
  }

  /// 打开已有会话：调用宿主打开、更新索引中的上下文状态、读取历史事件。
  Future<void> openSession(String sessionId) async {
    if (_disposed || _busy || _runtimeSwapLocked || sessionId.isEmpty) return;
    _busy = true;
    _errorText = null;
    _infoNotice = null;
    _refreshHostState();
    _notify();
    try {
      final result = await host.openSession(sessionId);
      await _rejectPendingInteractions();
      var session = result.session;
      try {
        final existing = await store.findSession(sessionId);
        if (existing == null) {
          session = await store.createSession(result.session);
        } else {
          session = await store.updateSession(
            sessionId,
            (current) => current.copyWith(contextState: result.contextState),
          );
        }
      } catch (error) {
        debugPrint('更新会话索引失败：$error');
      }
      if (_disposed) return;
      _currentSessionId = sessionId;
      _sessionUnbound = false;
      _upsertSession(session);
      _contextState = result.contextState;
      _contextLostNotice = result.contextState == AgentSessionContextState.lost
          ? (result.notice ?? kContextLostMessage)
          : result.notice;
      _pendingApprovals = const [];
      _pendingQuestions = const [];
      // 先清空旧会话视图，再读取磁盘历史；读取期间实时到达的事件留在
      // _events，最终按 seq 去重排序合并，避免覆盖实时事件或短暂显示旧会话。
      _events = const [];
      List<AgentSessionEventRecord> records;
      try {
        records = await store.readEvents(sessionId);
      } catch (error) {
        records = const [];
        _errorText = '读取会话记录失败：${_friendly(error)}';
      }
      if (_disposed) return;
      _events = _mergeRecordsBySeq(records);
      _turnRunning = _deriveTurnRunning(_events);
    } catch (error) {
      if (!_disposed) _errorText = '打开会话失败：${_friendly(error)}';
    } finally {
      if (!_disposed) {
        _busy = false;
        _refreshHostState();
        _notify();
      }
    }
  }

  /// 发送消息。
  ///
  /// 返回 true 表示用户消息已落盘并进入对话（即使宿主拒绝了 prompt，此时也会设置
  /// [errorText]）；返回 false 表示什么都没发出（空文本 / 被禁用 / 忙碌 / 落盘失败）。
  Future<bool> sendMessage(String text) async {
    if (_disposed || _busy || _runtimeSwapLocked) return false;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    final reason = sendDisabledReason;
    if (reason != null) {
      _errorText = reason;
      _notify();
      return false;
    }
    final sessionId = _currentSessionId!;
    _busy = true;
    _errorText = null;
    _infoNotice = null;
    _notify();
    var persisted = false;
    try {
      try {
        final record = await store.appendDraft(
          AgentSessionEventDraft.userMessage(
            sessionId: sessionId,
            text: trimmed,
            at: DateTime.now(),
          ),
        );
        _events = List.unmodifiable(<AgentSessionEventRecord>[
          ..._events,
          record,
        ]);
        persisted = true;
        await _updateSessionLocal(
          sessionId,
          (current) => current.copyWith(
            title: current.title.trim().isEmpty
                ? _titleFromPrompt(trimmed)
                : current.title,
            lastStatus: AgentSessionLastStatus.running,
            updatedAt: DateTime.now(),
          ),
        );
      } catch (error) {
        _errorText = '保存消息失败：${_friendly(error)}';
        return false;
      }
      try {
        await host.prompt(sessionId, trimmed);
        _turnRunning = true;
      } catch (error) {
        _turnRunning = false;
        _errorText = '发送失败：${_friendly(error)}';
        await _updateSessionLocal(
          sessionId,
          (current) => current.copyWith(
            lastStatus: AgentSessionLastStatus.idle,
            updatedAt: DateTime.now(),
          ),
        );
      }
    } finally {
      if (!_disposed) {
        _busy = false;
        _refreshHostState();
        _notify();
      }
    }
    return persisted;
  }

  // --- 审批 / 提问 ---

  Future<void> respondApproval(
    PendingApproval approval,
    ApprovalDecision decision,
  ) async {
    if (_disposed || _busy || _runtimeSwapLocked) return;
    _busy = true;
    _errorText = null;
    _refreshHostState();
    _notify();
    try {
      await host.respondApproval(approval.requestId, decision);
      if (_disposed) return;
      _pendingApprovals = List.unmodifiable(
        _pendingApprovals.where((item) => item.requestId != approval.requestId),
      );
    } catch (error) {
      if (!_disposed) _errorText = '提交审批结果失败：${_friendly(error)}';
    } finally {
      if (!_disposed) {
        _busy = false;
        _refreshHostState();
        _notify();
      }
    }
  }

  Future<void> answerQuestion(
    PendingQuestion question,
    QuestionAnswer answer,
  ) async {
    if (_disposed || _busy || _runtimeSwapLocked) return;
    _busy = true;
    _errorText = null;
    _refreshHostState();
    _notify();
    try {
      await host.answerQuestion(question.requestId, answer);
      if (_disposed) return;
      _pendingQuestions = List.unmodifiable(
        _pendingQuestions.where((item) => item.requestId != question.requestId),
      );
    } catch (error) {
      if (!_disposed) _errorText = '提交回答失败：${_friendly(error)}';
    } finally {
      if (!_disposed) {
        _busy = false;
        _refreshHostState();
        _notify();
      }
    }
  }

  /// 停止并重启内嵌 Agent（会中断当前回合并丢失会话上下文）。
  Future<void> stopAndRestart() async {
    if (_disposed || _busy || _runtimeSwapLocked) return;
    _busy = true;
    // 先记录重启前场景：成功后按「是否中断了运行中回合 / 是否存在会话」给出
    // 对应文案，避免空闲或无会话时仍谎报「已中断当前回合」。
    final interruptedTurn = _turnRunning;
    final hadSession = _currentSessionId != null;
    _errorText = null;
    _infoNotice = null;
    _refreshHostState();
    _notify();
    var restarted = false;
    try {
      await host.stopAndRestart();
      restarted = true;
    } catch (error) {
      if (!_disposed) _errorText = '停止并重启失败：${_friendly(error)}';
    } finally {
      if (!_disposed) {
        // 仅在重启成功时才清空会话视图与未决交互；失败（hostBusy 等）保留现状。
        if (restarted) {
          _pendingApprovals = const [];
          _pendingQuestions = const [];
          _turnRunning = false;
          _sessionUnbound = false;
          _currentSessionId = null;
          _currentSession = null;
          _events = const [];
          _contextState = null;
          _contextLostNotice = null;
          _infoNotice = interruptedTurn
              ? '已中断当前回合，会话上下文已丢失，本地历史仍可查看，请新建会话继续'
              : hadSession
              ? '内嵌 Agent 已重启，会话上下文已丢失，本地历史仍可查看，请新建会话继续'
              : '内嵌 Agent 已重启，请新建会话继续';
        }
        _busy = false;
        _refreshHostState();
        _notify();
      }
    }
    if (restarted) await refreshSessions();
  }

  /// 内嵌运行时宿主切换后，用同一会话重新握手并合并本地历史，避免消息丢失或重复。
  ///
  /// 由 [AgentIntegrationController] 在持有运行时切换锁期间调用；失败时明确提示
  /// 本地历史仍可查看，不把会话静默丢弃。
  Future<void> rebindAfterHostSwap() async {
    if (_disposed) return;
    await _eventQueue;
    if (_disposed) return;
    _refreshHostState();
    final sessionId = _currentSessionId;
    if (sessionId == null) {
      _sessionUnbound = false;
      _turnRunning = false;
      _notify();
      return;
    }
    _errorText = null;
    try {
      final result = await host.openSession(sessionId);
      if (_disposed) return;
      _sessionUnbound = false;
      _upsertSession(result.session);
      _contextState = result.contextState;
      _contextLostNotice = result.contextState == AgentSessionContextState.lost
          ? (result.notice ?? kContextLostMessage)
          : result.notice;
      _pendingApprovals = const [];
      _pendingQuestions = const [];
      List<AgentSessionEventRecord> records;
      try {
        records = await store.readEvents(sessionId);
      } catch (error) {
        records = const [];
        debugPrint('运行时切换后读取会话记录失败：${_friendly(error)}');
      }
      if (_disposed) return;
      _events = _mergeRecordsBySeq(records);
      _turnRunning = _deriveTurnRunning(_events);
      _infoNotice = null;
    } catch (error) {
      if (!_disposed) {
        _infoNotice = '会话自动恢复失败，本地历史仍可查看：${_friendly(error)}';
        _turnRunning = false;
        // 新宿主上没有打开该会话：禁止旧界面继续发送，直到重新打开或新建会话。
        _sessionUnbound = true;
      }
    }
    if (!_disposed) {
      _refreshHostState();
      _notify();
    }
  }

  // --- 模型配置 ---

  Future<AgentModelConfig> loadModelConfig() async {
    try {
      return await gateway.loadConfig();
    } catch (error) {
      debugPrint('读取模型配置失败：${_friendly(error)}');
      return AgentModelConfig();
    }
  }

  /// 供模型配置对话框读取配置：读取失败时抛出原始错误（由对话框展示“读取模型配置失败”
  /// 并回退默认值）；与 [loadModelConfig] 的静默兜底区分开。
  Future<AgentModelConfig> loadModelConfigStrict() => gateway.loadConfig();

  Future<bool> hasStoredApiKey(String credentialRef) async {
    try {
      return await gateway.hasApiKey(credentialRef);
    } catch (error) {
      debugPrint('读取 API Key 状态失败：${_friendly(error)}');
      return false;
    }
  }

  /// 模型设置变更前确认空闲并持有运行时切换锁；返回 null 表示已上锁。
  String? _lockForModelSettingsChange() {
    if (_disposed) return '当前对话不可用';
    if (_runtimeSwapLocked) {
      if (!_failedSwapLock) return '正在切换内嵌 Agent 运行时，请稍候';
      // 接管上一次失败重启残留的锁：再次修改配置即视为重试。
      _failedSwapLock = false;
      _notify();
      return null;
    }
    if (!isIdleForRuntimeSwap) {
      return '当前对话尚未空闲（回合、审批、提问或会话切换进行中），请空闲后再修改模型配置';
    }
    _runtimeSwapLocked = true;
    _notify();
    return null;
  }

  void _unlockModelSettings() {
    _failedSwapLock = false;
    if (!_runtimeSwapLocked) return;
    _runtimeSwapLocked = false;
    _notify();
  }

  /// 校验并保存模型配置；`newApiKey` 非空时才写入当前生效档案的 API Key。
  ///
  /// 写入或重启失败时恢复原配置与原 Key；返回 null 表示保存成功，否则返回
  /// 可内联展示的中文错误文案。
  Future<String?> applyModelConfig(
    AgentModelConfig config, {
    String? newApiKey,
  }) async {
    final denied = _lockForModelSettingsChange();
    if (denied != null) return denied;
    _lastHostConfigRestarted = false;
    var releaseLock = true;
    AgentSettingsSnapshot? snapshot;
    try {
      try {
        config.validate();
      } on AgentHostException catch (error) {
        return modelConfigErrorText(error);
      } catch (error) {
        return '模型配置无效：${_friendly(error)}';
      }
      AgentHostConfig? previous;
      try {
        previous = await gateway.loadHostConfig();
      } catch (_) {
        previous = null;
      }
      final activeProfileId =
          previous?.activeProfile.id ?? AgentHostConfig.defaultProfileId;
      final targetRef = effectiveCredentialStorageRef(
        profileId: activeProfileId,
        credentialRef: config.credentialRef,
      );
      final key = newApiKey?.trim() ?? '';
      final guard = await _checkStoredKeyReuse(
        previousProfile: previous?.activeProfile,
        nextProfile: AgentModelProfile(id: activeProfileId, model: config),
        targetStorageRef: targetRef,
        hasNewApiKey: key.isNotEmpty,
      );
      if (guard != null) return guard;
      try {
        snapshot = await gateway.snapshotHostConfig(
          credentialRefs: <String>{targetRef},
        );
        await gateway.saveConfig(config);
        if (key.isNotEmpty) {
          await gateway.saveApiKey(targetRef, key);
        }
      } catch (error) {
        final rollbackOk = await _restoreSnapshotBestEffort(snapshot);
        final message = _withRollbackHint(
          '保存模型配置失败：${_friendly(error)}',
          rollbackOk,
        );
        if (!_disposed) {
          _errorText = message;
          _notify();
        }
        return message;
      }
      final outcome = await _afterModelSettingsChanged('已保存配置');
      if (outcome == _SettingsChangeOutcome.released) {
        _lastHostConfigRestarted = true;
        return null;
      }
      releaseLock = false;
      if (outcome == _SettingsChangeOutcome.lockRetained) {
        _lastHostConfigRestarted = true;
        return null;
      }
      final rollbackOk = await _restoreSnapshotBestEffort(snapshot);
      return _finalizeRollbackError(
        _errorText ?? '已保存配置，但重启内嵌 Agent 失败',
        rollbackOk,
      );
    } finally {
      snapshot?.dispose();
      if (releaseLock && !_disposed) _unlockModelSettings();
    }
  }

  /// 加载完整宿主配置（多模型档案 + activeId）；失败抛原始异常。
  Future<AgentHostConfig> loadHostConfigStrict() => gateway.loadHostConfig();

  /// 加载完整宿主配置；失败回退到默认单模型配置。
  Future<AgentHostConfig> loadHostConfig() async {
    try {
      return await gateway.loadHostConfig();
    } catch (_) {
      return AgentHostConfig.defaults();
    }
  }

  /// 校验并保存完整多模型配置；`newApiKey` 非空时写入 [apiKeyCredentialRef]
  /// （凭据存储标识）对应的 Key。
  ///
  /// 仅当当前生效模型（active 档案或其凭据 Key）发生变化时才重启宿主；
  /// 仅修改非 active 档案不打断当前宿主（但仍需空闲并持切换锁）。
  /// 写入或重启真正失败时按存储层快照恢复原配置与原 Key 并返回可展示错误；
  /// 若重启成功但旧会话尚未恢复，配置保持生效、返回 null 并保留切换锁。
  Future<String?> applyHostConfig(
    AgentHostConfig config, {
    String? newApiKey,
    String? apiKeyCredentialRef,
    String? editedProfileId,
  }) async {
    final denied = _lockForModelSettingsChange();
    if (denied != null) return denied;
    _lastHostConfigRestarted = false;
    var releaseLock = true;
    AgentSettingsSnapshot? snapshot;
    try {
      try {
        config.validate();
      } on AgentHostException catch (error) {
        return modelConfigErrorText(error);
      } catch (error) {
        return '模型配置无效：${_friendly(error)}';
      }
      AgentHostConfig? previous;
      try {
        previous = await gateway.loadHostConfig();
      } catch (_) {
        previous = null;
      }
      final key = newApiKey?.trim() ?? '';
      final targetStorageRef = _resolveTargetCredentialStorageRef(
        previous: previous,
        next: config,
        explicit: apiKeyCredentialRef,
      );
      final nextProfile = _resolveEditedProfile(
        previous: previous,
        next: config,
        explicitProfileId: editedProfileId,
        targetStorageRef: targetStorageRef,
      );
      if (nextProfile != null) {
        final guard = await _checkStoredKeyReuse(
          previousProfile: _findProfile(previous, nextProfile.id),
          nextProfile: nextProfile,
          targetStorageRef: targetStorageRef,
          hasNewApiKey: key.isNotEmpty,
        );
        if (guard != null) return guard;
      }
      final affectsActive = _hostConfigAffectsActiveRuntime(
        previous: previous,
        next: config,
        hasNewApiKey: key.isNotEmpty,
        apiKeyCredentialRef: targetStorageRef,
      );
      try {
        snapshot = await gateway.snapshotHostConfig(
          credentialRefs: <String>{targetStorageRef},
        );
        await gateway.saveHostConfig(config);
        if (key.isNotEmpty) {
          await gateway.saveApiKey(targetStorageRef, key);
        }
      } catch (error) {
        final rollbackOk = await _restoreSnapshotBestEffort(snapshot);
        final message = _withRollbackHint(
          '保存模型配置失败：${_friendly(error)}',
          rollbackOk,
        );
        if (!_disposed) {
          _errorText = message;
          _notify();
        }
        return message;
      }
      if (!affectsActive) {
        _failedSwapLock = false;
        if (!_disposed) _notify();
        return null;
      }
      final outcome = await _afterModelSettingsChanged('已保存配置');
      if (outcome == _SettingsChangeOutcome.released) {
        _lastHostConfigRestarted = true;
        return null;
      }
      releaseLock = false;
      if (outcome == _SettingsChangeOutcome.lockRetained) {
        _lastHostConfigRestarted = true;
        return null;
      }
      final rollbackOk = await _restoreSnapshotBestEffort(snapshot);
      return _finalizeRollbackError(
        _errorText ?? '已保存配置，但重启内嵌 Agent 失败',
        rollbackOk,
      );
    } finally {
      snapshot?.dispose();
      if (releaseLock && !_disposed) _unlockModelSettings();
    }
  }

  bool _hostConfigAffectsActiveRuntime({
    required AgentHostConfig? previous,
    required AgentHostConfig next,
    required bool hasNewApiKey,
    required String? apiKeyCredentialRef,
  }) {
    if (previous == null) return true;
    if (previous.activeId != next.activeId) return true;
    if (previous.activeProfile.model != next.activeProfile.model) return true;
    if (hasNewApiKey) {
      final targetRef = apiKeyCredentialRef ?? next.activeCredentialStorageRef;
      if (targetRef == next.activeCredentialStorageRef) return true;
    }
    return false;
  }

  String _resolveTargetCredentialStorageRef({
    required AgentHostConfig? previous,
    required AgentHostConfig next,
    required String? explicit,
  }) {
    final trimmed = explicit?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    if (previous != null) {
      final previousById = <String, AgentModelProfile>{
        for (final profile in previous.modelProfiles) profile.id: profile,
      };
      final changed = <AgentModelProfile>[];
      for (final profile in next.modelProfiles) {
        final old = previousById[profile.id];
        if (old == null || old != profile) changed.add(profile);
      }
      if (changed.length == 1) return changed.single.credentialStorageRef;
    }
    return next.activeCredentialStorageRef;
  }

  AgentModelProfile? _resolveEditedProfile({
    required AgentHostConfig? previous,
    required AgentHostConfig next,
    required String? explicitProfileId,
    required String targetStorageRef,
  }) {
    if (explicitProfileId != null) {
      final explicit = _findProfile(next, explicitProfileId);
      if (explicit != null) return explicit;
    }
    if (previous != null && previous.activeId != next.activeId) {
      // 仅切换 active 时以新 active 档案为准，避免多个档案共用旧自定义 ref 时误判。
      return next.activeProfile;
    }
    if (previous != null) {
      final previousById = <String, AgentModelProfile>{
        for (final profile in previous.modelProfiles) profile.id: profile,
      };
      final changed = <AgentModelProfile>[];
      for (final profile in next.modelProfiles) {
        final old = previousById[profile.id];
        if (old == null || old != profile) changed.add(profile);
      }
      if (changed.length == 1) return changed.single;
    }
    for (final profile in next.modelProfiles) {
      if (profile.credentialStorageRef == targetStorageRef) return profile;
    }
    return null;
  }

  AgentModelProfile? _findProfile(AgentHostConfig? config, String? id) {
    if (config == null || id == null) return null;
    for (final profile in config.modelProfiles) {
      if (profile.id == id) return profile;
    }
    return null;
  }

  bool _modelEndpointChanged(AgentModelConfig previous, AgentModelConfig next) {
    if (previous.provider.trim() != next.provider.trim()) return true;
    return _normalizedBaseUrl(previous.baseURL) !=
        _normalizedBaseUrl(next.baseURL);
  }

  String _normalizedBaseUrl(String? raw) {
    final value = raw?.trim() ?? '';
    if (value.isEmpty) return '';
    final uri = Uri.tryParse(value);
    if (uri == null) return value;
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final port = uri.port;
    final defaultPort = scheme == 'http' ? 80 : (scheme == 'https' ? 443 : 0);
    final portPart = port != 0 && port != defaultPort ? ':$port' : '';
    final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    return '$scheme://$host$portPart$path';
  }

  /// 禁止把旧地址已保存的 Key 静默用于新地址，也禁止新档案继承遗留旧 Key。
  Future<String?> _checkStoredKeyReuse({
    required AgentModelProfile? previousProfile,
    required AgentModelProfile nextProfile,
    required String targetStorageRef,
    required bool hasNewApiKey,
  }) async {
    if (hasNewApiKey) return null;
    if (previousProfile == null) {
      if (nextProfile.id == AgentHostConfig.defaultProfileId) return null;
      try {
        if (await gateway.hasApiKey(targetStorageRef)) {
          return '该模型档案对应的旧 API Key 仍被保留；请填写新的 API Key，或先清除原 API Key 后再保存。';
        }
      } catch (error) {
        return '无法确认旧 API Key 状态，请稍后重试：${_friendly(error)}';
      }
      return null;
    }
    if (!_modelEndpointChanged(previousProfile.model, nextProfile.model)) {
      return null;
    }
    try {
      if (await gateway.hasApiKey(targetStorageRef)) {
        return '已更换模型提供方或服务地址，不能继续使用原地址保存的 API Key。请填写新的 API Key，或先清除原 API Key 后再保存。';
      }
    } catch (error) {
      return '无法确认原地址的 API Key 状态，请稍后重试：${_friendly(error)}';
    }
    return null;
  }

  /// 清除已保存的 API Key（[credentialRef] 为凭据存储标识）；
  /// 仅当清除的是当前 active 档案的凭据时才重启宿主。
  Future<String?> clearApiKey(String credentialRef) async {
    final denied = _lockForModelSettingsChange();
    if (denied != null) return denied;
    _lastHostConfigRestarted = false;
    var releaseLock = true;
    AgentSettingsSnapshot? snapshot;
    try {
      var affectsActive = true;
      try {
        final current = await gateway.loadHostConfig();
        affectsActive = credentialRef == current.activeCredentialStorageRef;
      } catch (_) {
        affectsActive = true;
      }
      try {
        snapshot = await gateway.snapshotHostConfig(
          credentialRefs: <String>{credentialRef},
        );
        await gateway.clearApiKey(credentialRef);
      } catch (error) {
        final rollbackOk = await _restoreSnapshotBestEffort(snapshot);
        final message = _withRollbackHint(
          '清除 API Key 失败：${_friendly(error)}',
          rollbackOk,
        );
        if (!_disposed) {
          _errorText = message;
          _notify();
        }
        return message;
      }
      if (!affectsActive) {
        _failedSwapLock = false;
        if (!_disposed) _notify();
        return null;
      }
      final outcome = await _afterModelSettingsChanged('已清除 API Key');
      if (outcome == _SettingsChangeOutcome.released) {
        _lastHostConfigRestarted = true;
        return null;
      }
      releaseLock = false;
      if (outcome == _SettingsChangeOutcome.lockRetained) {
        _lastHostConfigRestarted = true;
        return null;
      }
      final rollbackOk = await _restoreSnapshotBestEffort(snapshot);
      return _finalizeRollbackError(
        _errorText ?? '已清除 API Key，但重启内嵌 Agent 失败',
        rollbackOk,
      );
    } finally {
      snapshot?.dispose();
      if (releaseLock && !_disposed) _unlockModelSettings();
    }
  }

  /// 按存储层快照恢复配置与 Key；失败只记录日志并返回 false。
  Future<bool> _restoreSnapshotBestEffort(
    AgentSettingsSnapshot? snapshot,
  ) async {
    if (snapshot == null) return true;
    try {
      await snapshot.restore();
      return true;
    } catch (error) {
      debugPrint('恢复模型配置与 API Key 失败：${_friendly(error)}');
      return false;
    }
  }

  String _withRollbackHint(String message, bool rollbackOk) {
    if (rollbackOk) return message;
    return '$message；自动恢复原配置与 API Key 失败，请打开模型配置确认当前配置与 API Key 后重新保存';
  }

  /// 重启失败并执行回滚后，把最终（可能带恢复失败提示）文案同步到 errorText。
  String _finalizeRollbackError(String message, bool rollbackOk) {
    final finalMessage = _withRollbackHint(message, rollbackOk);
    if (!_disposed && _errorText != finalMessage) {
      _errorText = finalMessage;
      _notify();
    }
    return finalMessage;
  }

  /// 区分“已释放锁 / 重启成功但会话未恢复保留锁 / 重启失败需回滚”。
  Future<_SettingsChangeOutcome> _afterModelSettingsChanged(
    String doneLabel,
  ) async {
    final callback = onModelConfigSaved;
    if (callback == null) {
      _failedSwapLock = false;
      if (!_disposed) _notify();
      return _SettingsChangeOutcome.released;
    }
    try {
      await callback();
    } catch (error) {
      final message = '$doneLabel，但重启内嵌 Agent 失败：${_friendly(error)}';
      if (!_disposed) {
        _errorText = message;
        _refreshHostState();
        _notify();
      }
      // 保留切换锁（标记为失败锁以便下一次重试/重新保存接管），
      // 避免旧界面把消息发往失败后已停止的宿主。
      _failedSwapLock = true;
      return _SettingsChangeOutcome.restartFailed;
    }
    if (!_disposed) {
      _refreshHostState();
      _notify();
    }
    if (!_disposed && !_sessionUnbound && _hostState == AgentHostState.ready) {
      _failedSwapLock = false;
      return _SettingsChangeOutcome.released;
    }
    // 宿主恢复但会话未恢复时继续持锁，避免旧 UI 发往没有打开会话的新宿主；
    // 此时新配置已在宿主生效，不能回滚磁盘配置。
    _failedSwapLock = true;
    return _SettingsChangeOutcome.lockRetained;
  }

  // --- 宿主事件 ---

  void _onHostEvent(AgentHostEvent event) {
    if (_disposed) return;
    _eventQueue = _eventQueue
        .then<void>((_) async {
          await _handleHostEvent(event);
        })
        .catchError((Object error, StackTrace stackTrace) {
          debugPrint('处理宿主事件失败：$error');
        });
  }

  void _addPendingApproval(ApprovalRequested event) {
    final sessionId = event.sessionId;
    if (sessionId.isNotEmpty &&
        _currentSessionId != null &&
        sessionId != _currentSessionId) {
      return;
    }
    if (_pendingApprovals.any((item) => item.requestId == event.requestId)) {
      return;
    }
    _pendingApprovals = List.unmodifiable(<PendingApproval>[
      ..._pendingApprovals,
      PendingApproval(
        requestId: event.requestId,
        toolName: event.toolName,
        reason: event.reason,
        callId: event.callId,
        approvalEventId: event.approvalEventId,
        sessionId: sessionId,
      ),
    ]);
  }

  bool _resolveApproval(ApprovalResolved event) {
    final before = _pendingApprovals;
    if (before.isEmpty) return false;
    final eventId = event.approvalEventId;
    final callId = event.callId;
    final remaining = <PendingApproval>[];
    var removed = false;
    for (final item in before) {
      final matchesById =
          eventId != null &&
          eventId.isNotEmpty &&
          item.approvalEventId == eventId;
      final matchesByCall =
          callId != null && callId.isNotEmpty && item.callId == callId;
      if (matchesById || matchesByCall) {
        removed = true;
        continue;
      }
      remaining.add(item);
    }
    if (!removed && event.outcome == ApprovalOutcome.cancelled) {
      remaining.clear();
      removed = true;
    }
    if (removed) _pendingApprovals = List.unmodifiable(remaining);
    return removed;
  }

  void _addPendingQuestion(QuestionAsked event) {
    final sessionId = event.sessionId;
    if (sessionId.isNotEmpty &&
        _currentSessionId != null &&
        sessionId != _currentSessionId) {
      return;
    }
    if (_pendingQuestions.any((item) => item.requestId == event.requestId)) {
      return;
    }
    _pendingQuestions = List.unmodifiable(<PendingQuestion>[
      ..._pendingQuestions,
      PendingQuestion(
        requestId: event.requestId,
        questions: List.unmodifiable(event.questions),
        businessRequestId: event.businessRequestId,
        sessionId: sessionId,
      ),
    ]);
  }

  bool _resolveQuestion(QuestionAnswered event) {
    final before = _pendingQuestions;
    if (before.isEmpty) return false;
    var remaining = before
        .where((item) => item.requestId != event.requestId)
        .toList();
    var removed = remaining.length != before.length;
    final businessId = event.businessRequestId;
    if (!removed && businessId != null && businessId.isNotEmpty) {
      remaining = before
          .where((item) => item.businessRequestId != businessId)
          .toList();
      removed = remaining.length != before.length;
    }
    if (!removed && event.cancelled) {
      remaining = const [];
      removed = true;
    }
    if (removed) _pendingQuestions = List.unmodifiable(remaining);
    return removed;
  }

  Future<void> _touchSessionFromEvent(
    String sessionId,
    AgentHostEvent event,
  ) async {
    if (_disposed) return;
    final current = _currentSession;
    if (current == null || current.id != sessionId) return;
    var next = current.copyWith(updatedAt: event.at);
    if (event is SessionTurnStarted) {
      next = next.copyWith(
        lastStatus: AgentSessionLastStatus.running,
        updatedAt: event.at,
      );
    } else if (event is SessionTurnEnded) {
      next = next.copyWith(
        lastStatus: switch (event.kind) {
          SessionTurnEndKind.completed => AgentSessionLastStatus.idle,
          SessionTurnEndKind.error => AgentSessionLastStatus.error,
          SessionTurnEndKind.interrupted => AgentSessionLastStatus.interrupted,
          SessionTurnEndKind.unknown => current.lastStatus,
        },
        updatedAt: event.at,
      );
    } else if (event is SessionStatusChanged) {
      if (event.status == SessionStatus.running) {
        next = next.copyWith(
          lastStatus: AgentSessionLastStatus.running,
          updatedAt: event.at,
        );
      } else if (event.status == SessionStatus.idle &&
          current.lastStatus == AgentSessionLastStatus.running) {
        next = next.copyWith(
          lastStatus: AgentSessionLastStatus.idle,
          updatedAt: event.at,
        );
      }
    }
    try {
      final updated = await store.updateSession(sessionId, (_) => next);
      if (_disposed) return;
      _upsertSession(updated);
    } catch (error) {
      debugPrint('更新会话摘要失败：$error');
      _upsertSession(next);
    }
  }

  Future<void> _handleHostEvent(AgentHostEvent event) async {
    if (_disposed) return;
    var changed = false;

    if (event is AgentHostStarted) {
      _hostState = AgentHostState.ready;
      if (_errorText == kHostExitedExpectedMessage) _errorText = null;
      changed = true;
    } else if (event is AgentHostExited) {
      _refreshHostState();
      _errorText = event.expected
          ? kHostExitedExpectedMessage
          : kHostExitedUnexpectedMessage;
      _turnRunning = false;
      _pendingApprovals = const [];
      _pendingQuestions = const [];
      changed = true;
    } else if (event is AgentHostProtocolError) {
      debugPrint('Agent 协议事件（已忽略）：${event.code.name}: ${event.message}');
    } else if (event is ApprovalRequested) {
      final before = _pendingApprovals.length;
      _addPendingApproval(event);
      changed = _pendingApprovals.length != before;
    } else if (event is ApprovalResolved) {
      if (_resolveApproval(event)) changed = true;
    } else if (event is QuestionAsked) {
      final before = _pendingQuestions.length;
      _addPendingQuestion(event);
      changed = _pendingQuestions.length != before;
    } else if (event is QuestionAnswered) {
      if (_resolveQuestion(event)) changed = true;
    } else if (event is SessionTurnStarted) {
      if (event.sessionId == _currentSessionId && !_turnRunning) {
        _turnRunning = true;
        changed = true;
      }
    } else if (event is SessionTurnEnded) {
      if (event.sessionId == _currentSessionId) {
        if (_turnRunning) {
          _turnRunning = false;
          changed = true;
        }
        if (event.kind == SessionTurnEndKind.error) {
          // 回合错误已由消息流错误提示行（buildChatItems 同文案）单显，
          // 不再写入全局 errorText，避免跨会话残留和与消息流重复展示。
          changed = true;
        }
      }
    } else if (event is SessionStatusChanged) {
      if (event.sessionId == _currentSessionId) {
        if (event.status == SessionStatus.running && !_turnRunning) {
          _turnRunning = true;
          changed = true;
        } else if (event.status == SessionStatus.idle && _turnRunning) {
          _turnRunning = false;
          changed = true;
        }
      }
    }

    final draft = draftSessionEventFor(event);
    if (draft != null && draft.sessionId.isNotEmpty) {
      List<AgentSessionEventRecord> appended = const [];
      var persisted = true;
      try {
        appended = await store.appendHostEvent(event);
      } catch (error) {
        debugPrint('写入会话事件失败：$error');
        persisted = false;
      }
      if (_disposed) return;
      if (_currentSessionId == draft.sessionId) {
        if (appended.isNotEmpty) {
          _mergeEvents(appended);
        } else if (!persisted) {
          // 存储失败时仍让本轮事件可见（临时记录，不落盘）。
          _mergeEvents(<AgentSessionEventRecord>[_temporaryRecord(draft)]);
        }
        await _touchSessionFromEvent(draft.sessionId, event);
        if (_disposed) return;
        final nextTurnRunning = _deriveTurnRunning(_events);
        if (nextTurnRunning != _turnRunning) {
          _turnRunning = nextTurnRunning;
          changed = true;
        }
        if (event is AssistantMessage ||
            event is ToolCallStarted ||
            event is ToolResultReceived) {
          changed = true;
        }
      }
    }

    _refreshHostState();
    if (changed) _notify();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }
}

/// 模型设置保存后的重启/恢复结果。
enum _SettingsChangeOutcome {
  /// 宿主就绪且会话无需恢复：可以释放切换锁。
  released,

  /// 重启成功但宿主未就绪或旧会话尚未恢复：继续保留切换锁，配置不回滚。
  lockRetained,

  /// 重启本身失败：调用方回滚已写入的配置并保留失败的切换锁。
  restartFailed,
}
