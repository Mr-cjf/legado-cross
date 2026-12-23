import 'dart:math';

import 'agent_host_errors.dart';
import 'agent_host_models.dart';

enum AgentSessionContextState {
  active('active'),
  lost('lost');

  const AgentSessionContextState(this.wireValue);

  final String wireValue;
}

enum AgentSessionLastStatus {
  idle('idle'),
  running('running'),
  error('error'),
  interrupted('interrupted');

  const AgentSessionLastStatus(this.wireValue);

  final String wireValue;
}

AgentSessionContextState _parseContextState(Object? raw) {
  for (final state in AgentSessionContextState.values) {
    if (state.wireValue == raw) return state;
  }
  throw AgentStoreException('invalid session contextState: $raw');
}

AgentSessionLastStatus _parseLastStatus(Object? raw) {
  for (final status in AgentSessionLastStatus.values) {
    if (status.wireValue == raw) return status;
  }
  throw AgentStoreException('invalid session lastStatus: $raw');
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

final class AgentSessionSummary {
  const AgentSessionSummary({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    required this.runtimeVersion,
    required this.model,
    required this.contextState,
    required this.draftRefs,
    required this.lastStatus,
  });

  final String id;

  final String title;

  final DateTime createdAt;

  final DateTime updatedAt;

  final String runtimeVersion;

  final String model;

  final AgentSessionContextState contextState;

  final List<String> draftRefs;

  final AgentSessionLastStatus lastStatus;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'title': title,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'runtimeVersion': runtimeVersion,
        'model': model,
        'contextState': contextState.wireValue,
        'draftRefs': draftRefs,
        'lastStatus': lastStatus.wireValue,
      };

  /// 严格类型/枚举校验；失败抛 [AgentStoreException]。
  factory AgentSessionSummary.fromJson(Map<String, Object?> json) {
    String requireString(String key) {
      final value = json[key];
      if (value is! String) {
        throw AgentStoreException('session $key must be a string');
      }
      return value;
    }

    DateTime requireDate(String key) {
      final value = json[key];
      if (value is! String) {
        throw AgentStoreException('session $key must be a string');
      }
      final parsed = DateTime.tryParse(value);
      if (parsed == null) {
        throw AgentStoreException('session $key must be an ISO-8601 timestamp');
      }
      return parsed.toUtc();
    }

    final rawDraftRefs = json['draftRefs'];
    if (rawDraftRefs is! List) {
      throw AgentStoreException('session draftRefs must be a list');
    }
    final draftRefs = <String>[];
    for (final raw in rawDraftRefs) {
      if (raw is! String) {
        throw AgentStoreException('session draftRefs must contain strings only');
      }
      draftRefs.add(raw);
    }

    return AgentSessionSummary(
      id: requireString('id'),
      title: requireString('title'),
      createdAt: requireDate('createdAt'),
      updatedAt: requireDate('updatedAt'),
      runtimeVersion: requireString('runtimeVersion'),
      model: requireString('model'),
      contextState: _parseContextState(json['contextState']),
      draftRefs: draftRefs,
      lastStatus: _parseLastStatus(json['lastStatus']),
    );
  }

  AgentSessionSummary copyWith({
    String? id,
    String? title,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? runtimeVersion,
    String? model,
    AgentSessionContextState? contextState,
    List<String>? draftRefs,
    AgentSessionLastStatus? lastStatus,
  }) =>
      AgentSessionSummary(
        id: id ?? this.id,
        title: title ?? this.title,
        createdAt: createdAt ?? this.createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        runtimeVersion: runtimeVersion ?? this.runtimeVersion,
        model: model ?? this.model,
        contextState: contextState ?? this.contextState,
        draftRefs: draftRefs ?? this.draftRefs,
        lastStatus: lastStatus ?? this.lastStatus,
      );

  @override
  bool operator ==(Object other) =>
      other is AgentSessionSummary &&
      other.id == id &&
      other.title == title &&
      other.createdAt == createdAt &&
      other.updatedAt == updatedAt &&
      other.runtimeVersion == runtimeVersion &&
      other.model == model &&
      other.contextState == contextState &&
      _valueEquals(other.draftRefs, draftRefs) &&
      other.lastStatus == lastStatus;

  @override
  int get hashCode => Object.hash(
        id,
        title,
        createdAt,
        updatedAt,
        runtimeVersion,
        model,
        contextState,
        _valueHash(draftRefs),
        lastStatus,
      );
}

final class AgentSessionIndex {
  const AgentSessionIndex({
    this.sessions = const <AgentSessionSummary>[],
  });

  static const int schemaVersion = 1;

  final List<AgentSessionSummary> sessions;

  Map<String, Object?> toJson() => <String, Object?>{
        'schemaVersion': schemaVersion,
        'sessions': <Map<String, Object?>>[
          for (final session in sessions) session.toJson(),
        ],
      };

  factory AgentSessionIndex.fromJson(Map<String, Object?> json) {
    final schema = json['schemaVersion'];
    if (schema is! int || schema != schemaVersion) {
      throw AgentStoreException(
        'unsupported session index schemaVersion: $schema',
      );
    }
    final rawSessions = json['sessions'];
    if (rawSessions is! List) {
      throw AgentStoreException('session index sessions must be a list');
    }
    final sessions = <AgentSessionSummary>[];
    for (final raw in rawSessions) {
      if (raw is! Map) {
        throw AgentStoreException('session index entry must be an object');
      }
      final map = <String, Object?>{};
      for (final entry in raw.entries) {
        if (entry.key is! String) {
          throw AgentStoreException('session index entry keys must be strings');
        }
        map[entry.key as String] = entry.value;
      }
      sessions.add(AgentSessionSummary.fromJson(map));
    }
    return AgentSessionIndex(sessions: sessions);
  }

  @override
  bool operator ==(Object other) =>
      other is AgentSessionIndex && _valueEquals(other.sessions, sessions);

  @override
  int get hashCode => _valueHash(sessions);
}

abstract final class AgentSessionId {
  static final RegExp pattern =
      RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');

  static bool isValid(String id) => pattern.hasMatch(id);

  /// `session-` + 32 位小写 hex；默认使用 [Random.secure]。
  static String generate({Random? random}) {
    final rng = random ?? Random.secure();
    final buffer = StringBuffer('session-');
    for (var i = 0; i < 32; i++) {
      buffer.write(rng.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }
}

/// trim → 连续空白折叠为单个空格 → 取前 32 个 rune（不追加省略号）。
String sessionTitleFromPrompt(String prompt) {
  final normalized = prompt.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (normalized.isEmpty) return '';
  final runes = normalized.runes;
  if (runes.length <= AgentHostLimits.maxPromptTitleChars) return normalized;
  return String.fromCharCodes(runes.take(AgentHostLimits.maxPromptTitleChars));
}

enum AgentSessionEventType {
  userMessage('user.message'),
  turnStarted('turn.started'),
  assistantMessage('assistant.message'),
  toolCall('tool.call'),
  toolResult('tool.result'),
  approvalRequested('approval.requested'),
  approvalResolved('approval.resolved'),
  questionAsked('question.asked'),
  questionAnswered('question.answered'),
  turnEnded('turn.ended'),
  sessionStatus('session.status'),
  contextResolved('context.resolved');

  const AgentSessionEventType(this.wireValue);

  final String wireValue;

  static AgentSessionEventType? tryParse(String value) {
    for (final type in values) {
      if (type.wireValue == value) return type;
    }
    return null;
  }
}

final class AgentSessionEventRecord {
  const AgentSessionEventRecord({
    required this.seq,
    required this.at,
    required this.sessionId,
    required this.type,
    required this.payload,
  });

  static const int schemaVersion = 1;

  final int seq;

  final DateTime at;

  final String sessionId;

  final AgentSessionEventType type;

  final Map<String, Object?> payload;

  Map<String, Object?> toJson() => <String, Object?>{
        'schemaVersion': schemaVersion,
        'seq': seq,
        'at': at.toUtc().toIso8601String(),
        'sessionId': sessionId,
        'type': type.wireValue,
        'payload': payload,
      };

  /// 严格校验 schemaVersion / seq / type；失败抛 [AgentStoreException]。
  factory AgentSessionEventRecord.fromJson(Map<String, Object?> json) {
    final schema = json['schemaVersion'];
    if (schema is! int || schema != schemaVersion) {
      throw AgentStoreException(
        'unsupported session event schemaVersion: $schema',
      );
    }
    final seq = json['seq'];
    if (seq is! int || seq < 1) {
      throw AgentStoreException('session event seq must be >= 1');
    }
    final rawAt = json['at'];
    if (rawAt is! String) {
      throw AgentStoreException('session event at must be a string');
    }
    final at = DateTime.tryParse(rawAt);
    if (at == null) {
      throw AgentStoreException('session event at must be an ISO-8601 timestamp');
    }
    final sessionId = json['sessionId'];
    if (sessionId is! String) {
      throw AgentStoreException('session event sessionId must be a string');
    }
    final rawType = json['type'];
    if (rawType is! String) {
      throw AgentStoreException('session event type must be a string');
    }
    final type = AgentSessionEventType.tryParse(rawType);
    if (type == null) {
      throw AgentStoreException('unknown session event type: $rawType');
    }
    final rawPayload = json['payload'];
    if (rawPayload is! Map) {
      throw AgentStoreException('session event payload must be an object');
    }
    final payload = <String, Object?>{};
    for (final entry in rawPayload.entries) {
      if (entry.key is! String) {
        throw AgentStoreException('session event payload keys must be strings');
      }
      payload[entry.key as String] = entry.value;
    }
    return AgentSessionEventRecord(
      seq: seq,
      at: at.toUtc(),
      sessionId: sessionId,
      type: type,
      payload: payload,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AgentSessionEventRecord &&
      other.seq == seq &&
      other.at == at &&
      other.sessionId == sessionId &&
      other.type == type &&
      _valueEquals(other.payload, payload);

  @override
  int get hashCode =>
      Object.hash(seq, at, sessionId, type, _valueHash(payload));
}

final class AgentSessionEventDraft {
  const AgentSessionEventDraft({
    required this.sessionId,
    required this.type,
    required this.payload,
    required this.at,
  });

  final String sessionId;

  final AgentSessionEventType type;

  final Map<String, Object?> payload;

  final DateTime at;

  factory AgentSessionEventDraft.userMessage({
    required String sessionId,
    required String text,
    required DateTime at,
  }) =>
      AgentSessionEventDraft(
        sessionId: sessionId,
        type: AgentSessionEventType.userMessage,
        payload: <String, Object?>{
          'text': truncateForDisplay(text, AgentHostLimits.maxDisplayTextChars),
        },
        at: at,
      );

  @override
  bool operator ==(Object other) =>
      other is AgentSessionEventDraft &&
      other.sessionId == sessionId &&
      other.type == type &&
      _valueEquals(other.payload, payload) &&
      other.at == at;

  @override
  int get hashCode => Object.hash(sessionId, type, _valueHash(payload), at);
}

/// 把宿主事件映射为可持久化的会话事件草稿；不可映射的宿主生命周期/未知
/// 协议事件返回 null。
AgentSessionEventDraft? draftSessionEventFor(AgentHostEvent event) {
  if (event is SessionTurnStarted) {
    return AgentSessionEventDraft(
      sessionId: event.sessionId,
      type: AgentSessionEventType.turnStarted,
      payload: <String, Object?>{'turn': event.turn},
      at: event.at,
    );
  }
  if (event is AssistantMessage) {
    final usage = event.usage;
    return AgentSessionEventDraft(
      sessionId: event.sessionId,
      type: AgentSessionEventType.assistantMessage,
      payload: <String, Object?>{
        'turn': event.turn,
        'step': event.step,
        'messageId': event.messageId,
        'text': truncateForDisplay(
          event.text,
          AgentHostLimits.maxDisplayTextChars,
        ),
        'toolCalls': <Map<String, Object?>>[
          for (final call in event.toolCalls)
            <String, Object?>{
              'callId': call.callId,
              'name': call.name,
              'argumentsPreview': call.argumentsPreview,
            },
        ],
        if (usage != null)
          'usage': <String, Object?>{
            'inputTokens': usage.inputTokens,
            'outputTokens': usage.outputTokens,
            'totalTokens': usage.totalTokens,
          },
      },
      at: event.at,
    );
  }
  if (event is ToolCallStarted) {
    return AgentSessionEventDraft(
      sessionId: event.sessionId,
      type: AgentSessionEventType.toolCall,
      payload: <String, Object?>{
        'turn': event.turn,
        'step': event.step,
        'callId': event.callId,
        'toolName': event.toolName,
        'argumentsPreview': event.argumentsPreview,
      },
      at: event.at,
    );
  }
  if (event is ToolResultReceived) {
    return AgentSessionEventDraft(
      sessionId: event.sessionId,
      type: AgentSessionEventType.toolResult,
      payload: <String, Object?>{
        'turn': event.turn,
        'step': event.step,
        'callId': event.callId,
        'isError': event.isError,
        'textPreview': event.textPreview,
      },
      at: event.at,
    );
  }
  if (event is ApprovalRequested) {
    return AgentSessionEventDraft(
      sessionId: event.sessionId,
      type: AgentSessionEventType.approvalRequested,
      payload: <String, Object?>{
        'approvalEventId': event.approvalEventId,
        'toolName': event.toolName,
        'callId': event.callId,
        'reason': truncateForDisplay(
          event.reason,
          AgentHostLimits.maxPreviewChars,
        ),
      },
      at: event.at,
    );
  }
  if (event is ApprovalResolved) {
    return AgentSessionEventDraft(
      sessionId: event.sessionId ?? '',
      type: AgentSessionEventType.approvalResolved,
      payload: <String, Object?>{
        'approvalEventId': event.approvalEventId,
        'callId': event.callId,
        'toolName': event.toolName,
        'outcome': event.rawOutcome ?? event.outcome.wireValue,
      },
      at: event.at,
    );
  }
  if (event is QuestionAsked) {
    return AgentSessionEventDraft(
      sessionId: event.sessionId,
      type: AgentSessionEventType.questionAsked,
      payload: <String, Object?>{
        'businessRequestId': event.businessRequestId,
        'questions': <Map<String, Object?>>[
          for (final question in event.questions)
            <String, Object?>{
              'id': question.id,
              'question': question.question,
              'header': question.header,
              'detail': question.detail,
              'multiSelect': question.multiSelect,
              'options': question.options == null
                  ? null
                  : <Map<String, Object?>>[
                      for (final option in question.options!)
                        <String, Object?>{
                          'label': option.label,
                          'description': option.description,
                        },
                    ],
            },
        ],
      },
      at: event.at,
    );
  }
  if (event is QuestionAnswered) {
    return AgentSessionEventDraft(
      sessionId: event.sessionId ?? '',
      type: AgentSessionEventType.questionAnswered,
      payload: <String, Object?>{
        'businessRequestId': event.businessRequestId,
        'cancelled': event.cancelled,
        'answers': <Map<String, Object?>>[
          for (final answer in event.answers) answer.toJson(),
        ],
      },
      at: event.at,
    );
  }
  if (event is SessionTurnEnded) {
    final errorMessage = event.errorMessage;
    return AgentSessionEventDraft(
      sessionId: event.sessionId,
      type: AgentSessionEventType.turnEnded,
      payload: <String, Object?>{
        'turn': event.turn,
        'kind': event.kind.name,
        'rawKind': event.rawKind,
        'errorCode': event.errorCode,
        'errorMessage': errorMessage == null
            ? null
            : truncateForDisplay(
                errorMessage,
                AgentHostLimits.maxPreviewChars,
              ),
      },
      at: event.at,
    );
  }
  if (event is SessionStatusChanged) {
    return AgentSessionEventDraft(
      sessionId: event.sessionId,
      type: AgentSessionEventType.sessionStatus,
      payload: <String, Object?>{
        'status': event.rawStatus ?? event.status.name,
      },
      at: event.at,
    );
  }
  if (event is SessionContextResolved) {
    return AgentSessionEventDraft(
      sessionId: event.sessionId,
      type: AgentSessionEventType.contextResolved,
      payload: <String, Object?>{
        'provider': event.provider,
        'model': event.model,
        'contextWindow': event.contextWindow,
      },
      at: event.at,
    );
  }
  // AgentHostStarted / AgentHostExited / AgentHostProtocolError /
  // UnknownSessionEvent 不进入会话事件日志。
  return null;
}

/// 会话存储接口（由 7D 实现）。
abstract interface class AgentSessionStore {
  /// 索引不存在返回空列表；按 updatedAt 降序。
  Future<List<AgentSessionSummary>> listSessions();

  Future<AgentSessionSummary?> findSession(String sessionId);

  /// id 重复抛 [AgentStoreException]。
  Future<AgentSessionSummary> createSession(AgentSessionSummary summary);

  Future<AgentSessionSummary> updateSession(
    String sessionId,
    AgentSessionSummary Function(AgentSessionSummary current) mutate,
  );

  /// 不可映射事件不写入并返回空列表。
  Future<List<AgentSessionEventRecord>> appendHostEvent(AgentHostEvent event);

  Future<AgentSessionEventRecord> appendDraft(AgentSessionEventDraft draft);

  /// seq 由存储分配（接最后一个有效 seq）；按 seq 升序；遇首个损坏/半行停止
  /// 并忽略其后（不抛）。
  Future<List<AgentSessionEventRecord>> readEvents(
    String sessionId, {
    int afterSeq = 0,
    int? limit,
  });

  Future<void> close();
}