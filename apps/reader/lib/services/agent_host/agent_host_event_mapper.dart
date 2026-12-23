import 'dart:convert';

import 'agent_host_models.dart';

/// dsh `session.event` → 契约 [AgentHostEvent] 映射（7D 冻结规则）。
///
/// - 宿主生命周期/内部事件类型直接忽略（返回空）；
/// - 审批通知：`approval/asked` 仅进 LRU 缓存（键为事件内 approvalEventId，
///   容量 ≤ [approvalCacheCapacity]），`approval/decided` 命中缓存回填
///   callId/toolName，未命中用事件自身字段（缺省 null）；
/// - 畸形 data（必需字段缺失/类型不符）→ 返回空并调用 [onMalformedEvent]，
///   绝不抛出；
/// - 未知事件类型 → [UnknownSessionEvent]（data 预览 ≤
///   [AgentHostLimits.maxUnknownEventPreviewChars] 字符）。
final class AgentHostEventMapper {
  AgentHostEventMapper({
    this.approvalCacheCapacity = 32,
    this.onMalformedEvent,
    String Function(String value)? redact,
  })  : _redact = redact ?? _identity,
        assert(approvalCacheCapacity > 0);

  static String _identity(String value) => value;

  /// `approval/asked` 通知缓存上限。
  final int approvalCacheCapacity;

  /// 畸形事件的诊断回调（回调自身抛出会被吞掉）。
  final void Function(String message)? onMalformedEvent;

  /// 文本脱敏器：在截断前应用于所有进入事件的文本字段。
  final String Function(String value) _redact;

  String _preview(String value, int maxChars) =>
      truncateForDisplay(_redact(value), maxChars);

  final Map<String, _ApprovalCacheEntry> _approvalCache = <String, _ApprovalCacheEntry>{};

  /// 映射一条 `session.event.params.event`（`{type, seq, time, data}`）。
  ///
  /// 返回 0 或 1 个契约事件；内部生命周期类型与畸形事件返回空列表。
  List<AgentHostEvent> map({
    required String sessionId,
    required Map<String, Object?> event,
    required DateTime at,
  }) {
    final type = event['type'];
    if (type is! String) {
      _malformed('session.event type must be a string (got ${_typeName(event['type'])})');
      return const <AgentHostEvent>[];
    }
    final data = event['data'];
    final dataMap = data is Map ? _stringKeyMap(data) : const <String, Object?>{};
    switch (type) {
      case 'turn/start':
        return _turnStarted(sessionId, dataMap, at);
      case 'turn/end':
        return _turnEnded(sessionId, dataMap, at);
      case 'assistant/message':
        return _assistantMessage(sessionId, dataMap, at);
      case 'tool/call':
        return _toolCall(sessionId, dataMap, at);
      case 'tool/result':
        return _toolResult(sessionId, dataMap, at);
      case 'request/context':
        return _contextResolved(sessionId, dataMap, at);
      case 'approval/asked':
        return _approvalAsked(sessionId, dataMap, at);
      case 'approval/decided':
        return _approvalDecided(sessionId, dataMap, at);
      default:
        if (_ignoredTypes.contains(type)) {
          return const <AgentHostEvent>[];
        }
        return _unknown(sessionId, type, event, dataMap, at);
    }
  }

  List<AgentHostEvent> _turnStarted(String sessionId, Map<String, Object?> data, DateTime at) {
    final turn = data['turn'];
    if (turn is! int) {
      _malformed('turn/start data.turn must be an int');
      return const <AgentHostEvent>[];
    }
    return <AgentHostEvent>[SessionTurnStarted(at: at, sessionId: sessionId, turn: turn)];
  }

  List<AgentHostEvent> _turnEnded(String sessionId, Map<String, Object?> data, DateTime at) {
    final turn = data['turn'];
    if (turn is! int) {
      _malformed('turn/end data.turn must be an int');
      return const <AgentHostEvent>[];
    }
    final rawReason = data['reason'];
    final reason = rawReason is Map ? _stringKeyMap(rawReason) : const <String, Object?>{};
    final rawKind = reason['kind'];
    if (rawKind is! String) {
      _malformed('turn/end reason.kind must be a string');
      return const <AgentHostEvent>[];
    }
    final SessionTurnEndKind kind;
    String? errorCode;
    String? errorMessage;
    switch (rawKind) {
      case 'completed':
        kind = SessionTurnEndKind.completed;
      case 'error':
        kind = SessionTurnEndKind.error;
        final rawError = reason['error'];
        if (rawError is Map) {
          final error = _stringKeyMap(rawError);
          final code = error['code'];
          if (code != null) {
            errorCode = code.toString();
          }
          final message = error['message'];
          if (message is String) {
            errorMessage = _preview(message, AgentHostLimits.maxPreviewChars);
          }
        }
      default:
        kind = SessionTurnEndKind.unknown;
    }
    return <AgentHostEvent>[
      SessionTurnEnded(
        at: at,
        sessionId: sessionId,
        turn: turn,
        kind: kind,
        rawKind: rawKind,
        errorCode: errorCode,
        errorMessage: errorMessage,
      ),
    ];
  }

  List<AgentHostEvent> _assistantMessage(
    String sessionId,
    Map<String, Object?> data,
    DateTime at,
  ) {
    final turn = data['turn'];
    final step = data['step'];
    if (turn is! int || step is! int) {
      _malformed('assistant/message turn/step must be ints');
      return const <AgentHostEvent>[];
    }
    final rawMessage = data['message'];
    if (rawMessage is! Map) {
      _malformed('assistant/message data.message must be an object');
      return const <AgentHostEvent>[];
    }
    final message = _stringKeyMap(rawMessage);
    final messageId = message['id'];
    if (messageId is! String) {
      _malformed('assistant/message message.id must be a string');
      return const <AgentHostEvent>[];
    }
    final rawContent = message['content'];
    if (rawContent is! List) {
      _malformed('assistant/message content must be a list');
      return const <AgentHostEvent>[];
    }
    final text = StringBuffer();
    final toolCalls = <AssistantToolCall>[];
    for (final rawBlock in rawContent) {
      if (rawBlock is! Map) {
        _malformed('assistant/message content block must be an object');
        continue;
      }
      final block = _stringKeyMap(rawBlock);
      final blockType = block['type'];
      if (blockType == 'text') {
        final blockText = block['text'];
        if (blockText is String) {
          text.write(blockText);
        } else {
          _malformed('assistant/message text block must contain a string text');
        }
      } else if (blockType == 'tool-call') {
        final callId = block['id'];
        final name = block['name'];
        if (callId is String && name is String) {
          final rawArguments = block['arguments'];
          toolCalls.add(
            AssistantToolCall(
              callId: callId,
              name: name,
              argumentsPreview: _preview(
                rawArguments is String ? rawArguments : '',
                AgentHostLimits.maxPreviewChars,
              ),
            ),
          );
        } else {
          _malformed('assistant/message tool-call block must contain string id and name');
        }
      }
    }
    TokenUsage? usage;
    final rawUsage = data['usage'];
    if (rawUsage is Map) {
      final usageMap = _stringKeyMap(rawUsage);
      usage = TokenUsage(
        inputTokens: _asInt(usageMap['inputTokens']),
        outputTokens: _asInt(usageMap['outputTokens']),
        totalTokens: _asInt(usageMap['totalTokens']),
      );
    }
    return <AgentHostEvent>[
      AssistantMessage(
        at: at,
        sessionId: sessionId,
        turn: turn,
        step: step,
        messageId: messageId,
        text: _preview(text.toString(), AgentHostLimits.maxDisplayTextChars),
        toolCalls: toolCalls,
        usage: usage,
      ),
    ];
  }

  List<AgentHostEvent> _toolCall(String sessionId, Map<String, Object?> data, DateTime at) {
    final turn = data['turn'];
    final step = data['step'];
    final callId = data['callId'];
    final name = data['name'];
    if (turn is! int || step is! int) {
      _malformed('tool/call turn/step must be ints');
      return const <AgentHostEvent>[];
    }
    if (callId is! String || name is! String) {
      _malformed('tool/call callId and name must be strings');
      return const <AgentHostEvent>[];
    }
    final arguments = data['arguments'];
    return <AgentHostEvent>[
      ToolCallStarted(
        at: at,
        sessionId: sessionId,
        turn: turn,
        step: step,
        callId: callId,
        toolName: _redact(name),
        argumentsPreview: _preview(
          arguments is String ? arguments : '',
          AgentHostLimits.maxPreviewChars,
        ),
      ),
    ];
  }

  List<AgentHostEvent> _toolResult(String sessionId, Map<String, Object?> data, DateTime at) {
    final turn = data['turn'];
    final step = data['step'];
    if (turn is! int || step is! int) {
      _malformed('tool/result turn/step must be ints');
      return const <AgentHostEvent>[];
    }
    final rawMessage = data['message'];
    if (rawMessage is! Map) {
      _malformed('tool/result data.message must be an object');
      return const <AgentHostEvent>[];
    }
    final message = _stringKeyMap(rawMessage);
    var callId = message['toolCallId'];
    if (callId is! String) {
      final rawSource = message['source'];
      final sourceCallId = rawSource is Map ? _stringKeyMap(rawSource)['callId'] : null;
      if (sourceCallId is String) {
        callId = sourceCallId;
      } else {
        _malformed('tool/result missing callId (toolCallId or source.callId)');
        return const <AgentHostEvent>[];
      }
    }
    final rawIsError = message['isError'];
    final isError = rawIsError is bool ? rawIsError : false;
    final rawContent = message['content'];
    final text = StringBuffer();
    if (rawContent is List) {
      for (final rawBlock in rawContent) {
        if (rawBlock is! Map) {
          continue;
        }
        final block = _stringKeyMap(rawBlock);
        if (block['type'] == 'text') {
          final blockText = block['text'];
          if (blockText is String) {
            text.write(blockText);
          }
        }
      }
    }
    return <AgentHostEvent>[
      ToolResultReceived(
        at: at,
        sessionId: sessionId,
        turn: turn,
        step: step,
        callId: callId,
        isError: isError,
        textPreview: _preview(text.toString(), AgentHostLimits.maxPreviewChars),
      ),
    ];
  }

  List<AgentHostEvent> _contextResolved(
    String sessionId,
    Map<String, Object?> data,
    DateTime at,
  ) {
    final provider = data['provider'];
    final model = data['model'];
    if (provider is! String || model is! String) {
      _malformed('request/context provider and model must be strings');
      return const <AgentHostEvent>[];
    }
    return <AgentHostEvent>[
      SessionContextResolved(
        at: at,
        sessionId: sessionId,
        provider: provider,
        model: model,
        contextWindow: _asInt(data['contextWindow']),
      ),
    ];
  }

  List<AgentHostEvent> _approvalAsked(String sessionId, Map<String, Object?> data, DateTime at) {
    final id = data['id'];
    if (id is! String) {
      _malformed('approval/asked data.id must be a string');
      return const <AgentHostEvent>[];
    }
    final toolName = data['toolName'];
    final callId = data['callId'];
    _approvalCache.remove(id);
    _approvalCache[id] = _ApprovalCacheEntry(
      approvalEventId: id,
      toolName: toolName is String ? toolName : null,
      callId: callId is String ? callId : null,
    );
    while (_approvalCache.length > approvalCacheCapacity) {
      _approvalCache.remove(_approvalCache.keys.first);
    }
    return const <AgentHostEvent>[];
  }

  List<AgentHostEvent> _approvalDecided(String sessionId, Map<String, Object?> data, DateTime at) {
    final id = data['id'];
    final rawOutcome = data['outcome'];
    if (id is! String || rawOutcome is! String) {
      _malformed('approval/decided data.id and data.outcome must be strings');
      return const <AgentHostEvent>[];
    }
    final entry = _approvalCache.remove(id);
    return <AgentHostEvent>[
      ApprovalResolved(
        at: at,
        approvalEventId: id,
        callId: entry?.callId,
        toolName: entry?.toolName,
        outcome: ApprovalOutcome.parse(rawOutcome),
        rawOutcome: rawOutcome,
        sessionId: sessionId,
      ),
    ];
  }

  List<AgentHostEvent> _unknown(
    String sessionId,
    String type,
    Map<String, Object?> event,
    Map<String, Object?> data,
    DateTime at,
  ) {
    final seq = event['seq'];
    final raw = _redact(jsonEncode(data));
    return <AgentHostEvent>[
      UnknownSessionEvent(
        at: at,
        sessionId: sessionId,
        type: _redact(type),
        seq: seq is int ? seq : 0,
        dataPreview: truncateForDisplay(raw, AgentHostLimits.maxUnknownEventPreviewChars),
        truncated: raw.runes.length > AgentHostLimits.maxUnknownEventPreviewChars,
      ),
    ];
  }

  static const Set<String> _ignoredTypes = <String>{
    'permission/preset',
    'sandbox/mode',
    'approval/policy',
    'workspace-root/change',
    'agent/inbox/spliced',
    'step/start',
    'step/end',
    'request/header',
    'system/message',
    'user/message',
    'session/title',
    'assistant/attempt',
    'job/registered',
    'job/settled',
  };

  void _malformed(String message) {
    final callback = onMalformedEvent;
    if (callback == null) {
      return;
    }
    try {
      callback(message);
    } catch (_) {
      // 诊断回调自身抛出不影响映射。
    }
  }

  static String _typeName(Object? value) => value == null ? 'null' : value.runtimeType.toString();

  static int? _asInt(Object? value) => value is int ? value : null;

  static Map<String, Object?> _stringKeyMap(Map<Object?, Object?> map) =>
      <String, Object?>{for (final e in map.entries) if (e.key is String) e.key as String: e.value};
}

final class _ApprovalCacheEntry {
  const _ApprovalCacheEntry({
    required this.approvalEventId,
    required this.toolName,
    required this.callId,
  });

  final String approvalEventId;
  final String? toolName;
  final String? callId;
}
