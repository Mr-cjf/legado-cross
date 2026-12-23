import 'agent_host_errors.dart';
import 'agent_runtime.dart';
import 'agent_session_store.dart';

/// 契约层限制常量（跨实现共享）。
abstract final class AgentHostLimits {
  static const int maxFrameBytes = 16 * 1024 * 1024;
  static const int stderrRingBytes = 64 * 1024;
  static const int maxDisplayTextChars = 8192;
  static const int maxPreviewChars = 1024;
  static const int maxPromptTitleChars = 32;
  static const int maxUnknownEventPreviewChars = 512;
  static const int maxStderrTailChars = 2048;
  static const int maxProtocolFramePreviewChars = 200;
}

/// 按 Unicode rune 边界截断；超长时返回前 [maxChars] 个 rune + '…'（U+2026）。
///
/// [maxChars] <= 0 时返回空串。
String truncateForDisplay(String value, int maxChars) {
  if (maxChars <= 0) return '';
  final runes = value.runes;
  if (runes.length <= maxChars) return value;
  return '${String.fromCharCodes(runes.take(maxChars))}…';
}

/// 把非空 [secrets] 按长度降序替换为 '***'；空 secret 忽略，无命中原样返回。
///
/// 除原样字面量外，同时覆盖 URL 编码形式（encodeComponent / encodeQueryComponent）
/// 与大小写变体，避免 secret 经查询参数或不同大小写形式泄露。
String redactSecrets(String value, Iterable<String> secrets) {
  if (value.isEmpty) return value;
  final effective = secrets.where((secret) => secret.isNotEmpty).toSet().toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  if (effective.isEmpty) return value;
  var redacted = value;
  for (final secret in effective) {
    final variants = <String>{
      secret,
      Uri.encodeComponent(secret),
      Uri.encodeQueryComponent(secret),
    }..removeWhere((variant) => variant.isEmpty);
    final ordered = variants.toList()..sort((a, b) => b.length.compareTo(a.length));
    for (final variant in ordered) {
      redacted = redacted.replaceAll(variant, '***');
    }
    redacted = redacted.replaceAll(
      RegExp(RegExp.escape(secret), caseSensitive: false),
      '***',
    );
  }
  return redacted;
}

bool _valueEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_valueEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key)) return false;
      if (!_valueEquals(entry.value, b[entry.key])) return false;
    }
    return true;
  }
  return a == b;
}

int _valueHash(Object? value) {
  if (value is List) return Object.hashAll(value.map(_valueHash));
  if (value is Map) {
    return Object.hashAllUnordered(
      value.entries.map((entry) => Object.hash(entry.key, _valueHash(entry.value))),
    );
  }
  return value.hashCode;
}

/// JSON-RPC 请求 id：保留原始 String/num 类型（`'42' != 42`）。
final class RpcRequestId {
  const RpcRequestId._(this.raw);

  /// 接受非空 String 或 num；否则抛 [AgentHostException]（`invalidArgument`）。
  factory RpcRequestId.fromWire(Object? value) {
    if (value is String && value.isNotEmpty) {
      return RpcRequestId._(value);
    }
    if (value is num) {
      return RpcRequestId._(value);
    }
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'invalid JSON-RPC id',
    );
  }

  /// String | num，保留原始类型。
  final Object raw;

  String get value => raw.toString();

  Object toJson() => raw;

  @override
  bool operator ==(Object other) =>
      other is RpcRequestId &&
      other.raw.runtimeType == raw.runtimeType &&
      other.raw == raw;

  @override
  int get hashCode => Object.hash(raw.runtimeType, raw);

  @override
  String toString() => 'RpcRequestId($value)';
}

final class AgentCapabilities {
  const AgentCapabilities({
    this.approvals = false,
    this.userQuestions = false,
    this.sessionResume = false,
  });

  final bool approvals;

  final bool userQuestions;

  final bool sessionResume;

  static const AgentCapabilities none = AgentCapabilities();

  static const AgentCapabilities sdkProfile = AgentCapabilities(
    approvals: true,
    userQuestions: true,
    sessionResume: true,
  );

  @override
  bool operator ==(Object other) =>
      other is AgentCapabilities &&
      other.approvals == approvals &&
      other.userQuestions == userQuestions &&
      other.sessionResume == sessionResume;

  @override
  int get hashCode => Object.hash(approvals, userQuestions, sessionResume);
}

final class AgentHostProcessInfo {
  const AgentHostProcessInfo({
    required this.processId,
    required this.executablePath,
    required this.source,
    required this.spawnViaShell,
    this.runtimeVersion,
  });

  final int processId;

  final String executablePath;

  final AgentRuntimeSource source;

  final bool spawnViaShell;

  final String? runtimeVersion;

  @override
  bool operator ==(Object other) =>
      other is AgentHostProcessInfo &&
      other.processId == processId &&
      other.executablePath == executablePath &&
      other.source == source &&
      other.spawnViaShell == spawnViaShell &&
      other.runtimeVersion == runtimeVersion;

  @override
  int get hashCode =>
      Object.hash(processId, executablePath, source, spawnViaShell, runtimeVersion);
}

final class HostStartInfo {
  const HostStartInfo({
    required this.process,
    required this.serverName,
    required this.serverVersion,
    required this.capabilities,
    required this.startedAt,
    required this.initializeElapsed,
  });

  final AgentHostProcessInfo process;

  final String serverName;

  final String serverVersion;

  final AgentCapabilities capabilities;

  final DateTime startedAt;

  final Duration initializeElapsed;

  @override
  bool operator ==(Object other) =>
      other is HostStartInfo &&
      other.process == process &&
      other.serverName == serverName &&
      other.serverVersion == serverVersion &&
      other.capabilities == capabilities &&
      other.startedAt == startedAt &&
      other.initializeElapsed == initializeElapsed;

  @override
  int get hashCode => Object.hash(
        process,
        serverName,
        serverVersion,
        capabilities,
        startedAt,
        initializeElapsed,
      );
}

enum PromptKind { prompt, command }

final class PromptReceipt {
  const PromptReceipt({
    required this.sessionId,
    required this.kind,
    this.messageId,
    this.commandId,
    required this.acceptedAt,
  });

  final String sessionId;

  final PromptKind kind;

  final String? messageId;

  final String? commandId;

  final DateTime acceptedAt;

  @override
  bool operator ==(Object other) =>
      other is PromptReceipt &&
      other.sessionId == sessionId &&
      other.kind == kind &&
      other.messageId == messageId &&
      other.commandId == commandId &&
      other.acceptedAt == acceptedAt;

  @override
  int get hashCode =>
      Object.hash(sessionId, kind, messageId, commandId, acceptedAt);
}

final class SessionOpenResult {
  const SessionOpenResult({
    required this.session,
    required this.contextState,
    required this.resumed,
    this.notice,
  });

  final AgentSessionSummary session;

  final AgentSessionContextState contextState;

  final bool resumed;

  final String? notice;

  @override
  bool operator ==(Object other) =>
      other is SessionOpenResult &&
      other.session == session &&
      other.contextState == contextState &&
      other.resumed == resumed &&
      other.notice == notice;

  @override
  int get hashCode => Object.hash(session, contextState, resumed, notice);
}

enum ApprovalDecision {
  allowedOnce('allowed-once'),
  rejected('rejected');

  const ApprovalDecision(this.wireValue);

  final String wireValue;
}

enum ApprovalOutcome {
  allowedOnce('allowed-once'),
  rejected('rejected'),
  cancelled('cancelled'),
  unknown('unknown');

  const ApprovalOutcome(this.wireValue);

  final String wireValue;

  /// 精确匹配 [wireValue]，否则返回 [unknown]。
  static ApprovalOutcome parse(String raw) {
    for (final outcome in values) {
      if (outcome.wireValue == raw) return outcome;
    }
    return unknown;
  }
}

final class QuestionAnswerItem {
  const QuestionAnswerItem({
    required this.id,
    this.selected = const <String>[],
    this.custom,
  });

  final String id;

  final List<String> selected;

  final String? custom;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'selected': selected,
        if (custom != null && custom!.isNotEmpty) 'custom': custom,
      };

  @override
  bool operator ==(Object other) =>
      other is QuestionAnswerItem &&
      other.id == id &&
      _valueEquals(other.selected, selected) &&
      other.custom == custom;

  @override
  int get hashCode => Object.hash(id, _valueHash(selected), custom);
}

final class QuestionAnswer {
  /// `cancelled` 时 `answers` 必须为空。const 构造器无法在常量求值中访问
  /// `List.length`，因此该约束由 [fromJsonMap]（以及调用方/存储校验）拒绝，
  /// 见契约规格「构造/校验或 fromJson 时拒绝」。
  const QuestionAnswer({
    this.answers = const <QuestionAnswerItem>[],
    this.cancelled = false,
  });

  factory QuestionAnswer.cancelled() => const QuestionAnswer(cancelled: true);

  final List<QuestionAnswerItem> answers;

  final bool cancelled;

  Map<String, Object?> toJson() => cancelled
      ? const <String, Object?>{'cancelled': true}
      : <String, Object?>{
          'answers': <Map<String, Object?>>[
            for (final answer in answers) answer.toJson(),
          ],
        };

  /// 严格解析网络形状；`cancelled` 与 `answers` 同时非空时拒绝。
  static QuestionAnswer fromJsonMap(Map<String, Object?> json) {
    final rawCancelled = json['cancelled'];
    if (rawCancelled != null && rawCancelled is! bool) {
      throw _invalidAnswer('cancelled must be a bool');
    }
    final cancelled = rawCancelled == true;
    final rawAnswers = json['answers'];
    if (rawAnswers != null && rawAnswers is! List) {
      throw _invalidAnswer('answers must be a list');
    }
    final items = <QuestionAnswerItem>[];
    if (rawAnswers is List) {
      for (final raw in rawAnswers) {
        if (raw is! Map) {
          throw _invalidAnswer('answer item must be an object');
        }
        items.add(_questionAnswerItemFromJson(raw));
      }
    }
    if (cancelled) {
      if (items.isNotEmpty) {
        throw _invalidAnswer('cancelled answer must not contain answers');
      }
      return const QuestionAnswer(cancelled: true);
    }
    return QuestionAnswer(answers: items);
  }

  @override
  bool operator ==(Object other) =>
      other is QuestionAnswer &&
      other.cancelled == cancelled &&
      _valueEquals(other.answers, answers);

  @override
  int get hashCode => Object.hash(cancelled, _valueHash(answers));
}

AgentHostException _invalidAnswer(String message) =>
    AgentHostException(AgentHostErrorCode.invalidArgument, 'invalid question answer: $message');

QuestionAnswerItem _questionAnswerItemFromJson(Map<Object?, Object?> raw) {
  final id = raw['id'];
  if (id is! String) {
    throw _invalidAnswer('answer id must be a string');
  }
  final rawSelected = raw['selected'];
  final selected = <String>[];
  if (rawSelected != null) {
    if (rawSelected is! List) {
      throw _invalidAnswer('answer selected must be a list');
    }
    for (final value in rawSelected) {
      if (value is! String) {
        throw _invalidAnswer('answer selected must contain strings only');
      }
      selected.add(value);
    }
  }
  final rawCustom = raw['custom'];
  if (rawCustom != null && rawCustom is! String) {
    throw _invalidAnswer('answer custom must be a string');
  }
  return QuestionAnswerItem(
    id: id,
    selected: selected,
    custom: rawCustom as String?,
  );
}

final class AgentQuestionOption {
  const AgentQuestionOption({required this.label, this.description});

  final String label;

  final String? description;

  @override
  bool operator ==(Object other) =>
      other is AgentQuestionOption &&
      other.label == label &&
      other.description == description;

  @override
  int get hashCode => Object.hash(label, description);
}

final class AgentQuestion {
  const AgentQuestion({
    required this.id,
    required this.question,
    this.header,
    this.detail,
    this.options,
    this.multiSelect = false,
  });

  final String id;

  final String question;

  final String? header;

  final String? detail;

  final List<AgentQuestionOption>? options;

  final bool multiSelect;

  @override
  bool operator ==(Object other) =>
      other is AgentQuestion &&
      other.id == id &&
      other.question == question &&
      other.header == header &&
      other.detail == detail &&
      _valueEquals(other.options, options) &&
      other.multiSelect == multiSelect;

  @override
  int get hashCode =>
      Object.hash(id, question, header, detail, _valueHash(options), multiSelect);
}

sealed class AgentHostEvent {
  const AgentHostEvent({required this.at});

  final DateTime at;
}

final class AgentHostStarted extends AgentHostEvent {
  const AgentHostStarted(this.info, {required super.at});

  final HostStartInfo info;

  @override
  bool operator ==(Object other) =>
      other is AgentHostStarted && other.info == info && other.at == at;

  @override
  int get hashCode => Object.hash(info, at);
}

final class AgentHostExited extends AgentHostEvent {
  const AgentHostExited({
    required super.at,
    this.exitCode,
    this.signal,
    required this.expected,
    this.stderrTail,
  });

  final int? exitCode;

  final String? signal;

  final bool expected;

  /// 已脱敏的 stderr 尾部（≤2048 字符）。
  final String? stderrTail;

  @override
  bool operator ==(Object other) =>
      other is AgentHostExited &&
      other.exitCode == exitCode &&
      other.signal == signal &&
      other.expected == expected &&
      other.stderrTail == stderrTail &&
      other.at == at;

  @override
  int get hashCode => Object.hash(exitCode, signal, expected, stderrTail, at);
}

final class AgentHostProtocolError extends AgentHostEvent {
  const AgentHostProtocolError({
    required super.at,
    required this.code,
    required this.message,
    this.method,
    this.framePreview,
  });

  final AgentHostErrorCode code;

  final String message;

  final String? method;

  /// ≤200 字符，已脱敏。
  final String? framePreview;

  @override
  bool operator ==(Object other) =>
      other is AgentHostProtocolError &&
      other.code == code &&
      other.message == message &&
      other.method == method &&
      other.framePreview == framePreview &&
      other.at == at;

  @override
  int get hashCode => Object.hash(code, message, method, framePreview, at);
}

final class SessionTurnStarted extends AgentHostEvent {
  const SessionTurnStarted({
    required super.at,
    required this.sessionId,
    required this.turn,
  });

  final String sessionId;

  final int turn;

  @override
  bool operator ==(Object other) =>
      other is SessionTurnStarted &&
      other.sessionId == sessionId &&
      other.turn == turn &&
      other.at == at;

  @override
  int get hashCode => Object.hash(sessionId, turn, at);
}

final class AssistantToolCall {
  const AssistantToolCall({
    required this.callId,
    required this.name,
    required this.argumentsPreview,
  });

  final String callId;

  final String name;

  final String argumentsPreview;

  @override
  bool operator ==(Object other) =>
      other is AssistantToolCall &&
      other.callId == callId &&
      other.name == name &&
      other.argumentsPreview == argumentsPreview;

  @override
  int get hashCode => Object.hash(callId, name, argumentsPreview);
}

final class TokenUsage {
  const TokenUsage({this.inputTokens, this.outputTokens, this.totalTokens});

  final int? inputTokens;

  final int? outputTokens;

  final int? totalTokens;

  @override
  bool operator ==(Object other) =>
      other is TokenUsage &&
      other.inputTokens == inputTokens &&
      other.outputTokens == outputTokens &&
      other.totalTokens == totalTokens;

  @override
  int get hashCode => Object.hash(inputTokens, outputTokens, totalTokens);
}

final class AssistantMessage extends AgentHostEvent {
  const AssistantMessage({
    required super.at,
    required this.sessionId,
    required this.turn,
    required this.step,
    required this.messageId,
    required this.text,
    required this.toolCalls,
    this.usage,
  });

  final String sessionId;

  final int turn;

  final int step;

  final String messageId;

  final String text;

  final List<AssistantToolCall> toolCalls;

  final TokenUsage? usage;

  @override
  bool operator ==(Object other) =>
      other is AssistantMessage &&
      other.sessionId == sessionId &&
      other.turn == turn &&
      other.step == step &&
      other.messageId == messageId &&
      other.text == text &&
      _valueEquals(other.toolCalls, toolCalls) &&
      other.usage == usage &&
      other.at == at;

  @override
  int get hashCode => Object.hash(
        sessionId,
        turn,
        step,
        messageId,
        text,
        _valueHash(toolCalls),
        usage,
        at,
      );
}

final class ToolCallStarted extends AgentHostEvent {
  const ToolCallStarted({
    required super.at,
    required this.sessionId,
    required this.turn,
    required this.step,
    required this.callId,
    required this.toolName,
    required this.argumentsPreview,
  });

  final String sessionId;

  final int turn;

  final int step;

  final String callId;

  final String toolName;

  final String argumentsPreview;

  @override
  bool operator ==(Object other) =>
      other is ToolCallStarted &&
      other.sessionId == sessionId &&
      other.turn == turn &&
      other.step == step &&
      other.callId == callId &&
      other.toolName == toolName &&
      other.argumentsPreview == argumentsPreview &&
      other.at == at;

  @override
  int get hashCode => Object.hash(
        sessionId,
        turn,
        step,
        callId,
        toolName,
        argumentsPreview,
        at,
      );
}

final class ToolResultReceived extends AgentHostEvent {
  const ToolResultReceived({
    required super.at,
    required this.sessionId,
    required this.turn,
    required this.step,
    required this.callId,
    required this.isError,
    required this.textPreview,
  });

  final String sessionId;

  final int turn;

  final int step;

  final String callId;

  final bool isError;

  final String textPreview;

  @override
  bool operator ==(Object other) =>
      other is ToolResultReceived &&
      other.sessionId == sessionId &&
      other.turn == turn &&
      other.step == step &&
      other.callId == callId &&
      other.isError == isError &&
      other.textPreview == textPreview &&
      other.at == at;

  @override
  int get hashCode => Object.hash(
        sessionId,
        turn,
        step,
        callId,
        isError,
        textPreview,
        at,
      );
}

final class SessionContextResolved extends AgentHostEvent {
  const SessionContextResolved({
    required super.at,
    required this.sessionId,
    required this.provider,
    required this.model,
    this.contextWindow,
  });

  final String sessionId;

  final String provider;

  final String model;

  final int? contextWindow;

  @override
  bool operator ==(Object other) =>
      other is SessionContextResolved &&
      other.sessionId == sessionId &&
      other.provider == provider &&
      other.model == model &&
      other.contextWindow == contextWindow &&
      other.at == at;

  @override
  int get hashCode =>
      Object.hash(sessionId, provider, model, contextWindow, at);
}

enum SessionTurnEndKind { completed, error, interrupted, unknown }

final class SessionTurnEnded extends AgentHostEvent {
  const SessionTurnEnded({
    required super.at,
    required this.sessionId,
    required this.turn,
    required this.kind,
    this.rawKind,
    this.errorCode,
    this.errorMessage,
  });

  final String sessionId;

  final int turn;

  final SessionTurnEndKind kind;

  final String? rawKind;

  final String? errorCode;

  final String? errorMessage;

  @override
  bool operator ==(Object other) =>
      other is SessionTurnEnded &&
      other.sessionId == sessionId &&
      other.turn == turn &&
      other.kind == kind &&
      other.rawKind == rawKind &&
      other.errorCode == errorCode &&
      other.errorMessage == errorMessage &&
      other.at == at;

  @override
  int get hashCode => Object.hash(
        sessionId,
        turn,
        kind,
        rawKind,
        errorCode,
        errorMessage,
        at,
      );
}

enum SessionStatus { idle, running, unknown }

final class SessionStatusChanged extends AgentHostEvent {
  const SessionStatusChanged({
    required super.at,
    required this.sessionId,
    required this.status,
    this.rawStatus,
  });

  final String sessionId;

  final SessionStatus status;

  final String? rawStatus;

  @override
  bool operator ==(Object other) =>
      other is SessionStatusChanged &&
      other.sessionId == sessionId &&
      other.status == status &&
      other.rawStatus == rawStatus &&
      other.at == at;

  @override
  int get hashCode => Object.hash(sessionId, status, rawStatus, at);
}

final class ApprovalRequested extends AgentHostEvent {
  const ApprovalRequested({
    required super.at,
    required this.requestId,
    this.approvalEventId,
    required this.sessionId,
    required this.toolName,
    this.callId,
    required this.reason,
  });

  /// 传输层 JSON-RPC id（不写入日志 payload）。
  final RpcRequestId requestId;

  final String? approvalEventId;

  final String sessionId;

  final String toolName;

  final String? callId;

  final String reason;

  @override
  bool operator ==(Object other) =>
      other is ApprovalRequested &&
      other.requestId == requestId &&
      other.approvalEventId == approvalEventId &&
      other.sessionId == sessionId &&
      other.toolName == toolName &&
      other.callId == callId &&
      other.reason == reason &&
      other.at == at;

  @override
  int get hashCode => Object.hash(
        requestId,
        approvalEventId,
        sessionId,
        toolName,
        callId,
        reason,
        at,
      );
}

final class ApprovalResolved extends AgentHostEvent {
  const ApprovalResolved({
    required super.at,
    this.approvalEventId,
    this.callId,
    this.toolName,
    required this.outcome,
    this.rawOutcome,
    this.sessionId,
  });

  final String? approvalEventId;

  final String? callId;

  final String? toolName;

  final ApprovalOutcome outcome;

  final String? rawOutcome;

  final String? sessionId;

  @override
  bool operator ==(Object other) =>
      other is ApprovalResolved &&
      other.approvalEventId == approvalEventId &&
      other.callId == callId &&
      other.toolName == toolName &&
      other.outcome == outcome &&
      other.rawOutcome == rawOutcome &&
      other.sessionId == sessionId &&
      other.at == at;

  @override
  int get hashCode => Object.hash(
        approvalEventId,
        callId,
        toolName,
        outcome,
        rawOutcome,
        sessionId,
        at,
      );
}

final class QuestionAsked extends AgentHostEvent {
  const QuestionAsked({
    required super.at,
    required this.requestId,
    required this.businessRequestId,
    required this.sessionId,
    required this.questions,
  });

  /// 传输层 JSON-RPC id（不写入日志 payload）。
  final RpcRequestId requestId;

  final String businessRequestId;

  final String sessionId;

  final List<AgentQuestion> questions;

  @override
  bool operator ==(Object other) =>
      other is QuestionAsked &&
      other.requestId == requestId &&
      other.businessRequestId == businessRequestId &&
      other.sessionId == sessionId &&
      _valueEquals(other.questions, questions) &&
      other.at == at;

  @override
  int get hashCode => Object.hash(
        requestId,
        businessRequestId,
        sessionId,
        _valueHash(questions),
        at,
      );
}

final class QuestionAnswered extends AgentHostEvent {
  const QuestionAnswered({
    required super.at,
    required this.requestId,
    this.businessRequestId,
    this.sessionId,
    required this.cancelled,
    required this.answers,
  });

  /// 传输层 JSON-RPC id（不写入日志 payload）。
  final RpcRequestId requestId;

  final String? businessRequestId;

  final String? sessionId;

  final bool cancelled;

  final List<QuestionAnswerItem> answers;

  @override
  bool operator ==(Object other) =>
      other is QuestionAnswered &&
      other.requestId == requestId &&
      other.businessRequestId == businessRequestId &&
      other.sessionId == sessionId &&
      other.cancelled == cancelled &&
      _valueEquals(other.answers, answers) &&
      other.at == at;

  @override
  int get hashCode => Object.hash(
        requestId,
        businessRequestId,
        sessionId,
        cancelled,
        _valueHash(answers),
        at,
      );
}

final class UnknownSessionEvent extends AgentHostEvent {
  const UnknownSessionEvent({
    required super.at,
    required this.sessionId,
    required this.type,
    required this.seq,
    required this.dataPreview,
    required this.truncated,
  });

  final String sessionId;

  final String type;

  final int seq;

  final String dataPreview;

  final bool truncated;

  @override
  bool operator ==(Object other) =>
      other is UnknownSessionEvent &&
      other.sessionId == sessionId &&
      other.type == type &&
      other.seq == seq &&
      other.dataPreview == dataPreview &&
      other.truncated == truncated &&
      other.at == at;

  @override
  int get hashCode =>
      Object.hash(sessionId, type, seq, dataPreview, truncated, at);
}