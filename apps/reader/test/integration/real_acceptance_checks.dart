/// 真实模型验收 harness 与离线回归测试共享的判定逻辑（纯函数、不联网、不做 I/O）。
///
/// 该文件不是测试文件（不以 `_test.dart` 结尾），只被：
/// - `embedded_agent_real_model_test.dart`（真实模型验收，默认 skip）
/// - `real_acceptance_checks_test.dart`（默认运行的离线回归测试）
/// 引用。
///
/// 判定失败的描述只包含固定文案与白名单字段（会话 id、provider/model 名、阶段名、计数），
/// 不包含模型输出原文、异常原文、凭据或本机路径。
library;

// ---------------------------------------------------------------------------
// 1. 运行时模型证据（dsh `context.resolved` 事件）
// ---------------------------------------------------------------------------

/// 单条 `context.resolved` 事件的白名单摘要。
class ContextResolvedEvidence {
  const ContextResolvedEvidence({
    required this.sessionId,
    required this.provider,
    required this.model,
    this.contextWindow,
  });

  final String sessionId;
  final String provider;
  final String model;
  final int? contextWindow;
}

/// [evaluateRuntimeModelEvidence] 的判定结果。
class RuntimeModelEvaluation {
  const RuntimeModelEvaluation({
    required this.ok,
    required this.failures,
    required this.missingSessionIds,
    required this.mismatchedSessionIds,
    required this.matchedEvents,
  });

  final bool ok;
  final List<String> failures;
  final List<String> missingSessionIds;
  final List<String> mismatchedSessionIds;
  final List<ContextResolvedEvidence> matchedEvents;
}

/// 核验每个**必需会话**都有真实的 `context.resolved` 事件，且该会话所有事件上报的
/// provider/model 都与请求一致（按 sessionId 精确匹配，不跨会话推断）。
RuntimeModelEvaluation evaluateRuntimeModelEvidence({
  required Iterable<ContextResolvedEvidence> events,
  required Iterable<String> requiredSessionIds,
  required String requestedProvider,
  required String requestedModel,
}) {
  final required = requiredSessionIds.toList(growable: false);
  final allEvents = events.toList(growable: false);
  final missing = <String>[];
  final mismatched = <String>[];
  final failures = <String>[];
  final matched = <ContextResolvedEvidence>[];

  if (required.isEmpty) {
    failures.add('未提供需要核验的会话 id');
  }
  for (final sessionId in required) {
    if (sessionId.isEmpty) {
      missing.add('(empty)');
      failures.add('存在空的必需会话 id');
      continue;
    }
    final ofSession = allEvents
        .where((event) => event.sessionId == sessionId)
        .toList(growable: false);
    if (ofSession.isEmpty) {
      missing.add(sessionId);
      failures.add('会话 $sessionId 缺少 context.resolved 证据');
      continue;
    }
    final bad = ofSession
        .where(
          (event) =>
              event.provider != requestedProvider ||
              event.model != requestedModel,
        )
        .toList(growable: false);
    if (bad.isNotEmpty) {
      mismatched.add(sessionId);
      for (final event in bad) {
        failures.add(
          '会话 $sessionId 实际 provider/model（${event.provider}/${event.model}）'
          '与请求（$requestedProvider/$requestedModel）不一致',
        );
      }
      continue;
    }
    matched.addAll(ofSession);
  }
  return RuntimeModelEvaluation(
    ok: failures.isEmpty,
    failures: failures,
    missingSessionIds: missing,
    mismatchedSessionIds: mismatched,
    matchedEvents: matched,
  );
}

// ---------------------------------------------------------------------------
// 2. 重启后会话恢复（openSession 原会话，不得退化为新会话）
// ---------------------------------------------------------------------------

/// 打开会话后的判定输入（全部来自产品现有可观测字段与持久化存储）。
class ResumeEvidence {
  const ResumeEvidence({
    required this.expectedSessionId,
    required this.openedSessionId,
    required this.contextState,
    required this.contextLost,
    required this.summaryContextState,
    required this.loadedEventCount,
    required this.loadedTurnEndedCount,
    required this.persistedEventCount,
  });

  final String expectedSessionId;
  final String? openedSessionId;
  final String? contextState;
  final bool contextLost;
  final String? summaryContextState;
  final int loadedEventCount;
  final int loadedTurnEndedCount;
  final int persistedEventCount;
}

/// [evaluateResumeEvidence] 的判定结果。
class ResumeEvaluation {
  const ResumeEvaluation({required this.ok, required this.failures});

  final bool ok;
  final List<String> failures;
}

/// 要求：打开的是原会话、`contextState == active`、`!contextLost`、会话摘要也是 active、
/// 加载到了历史事件（且含已结束回合），并且加载数不少于持久化事件数。
ResumeEvaluation evaluateResumeEvidence(ResumeEvidence evidence) {
  final failures = <String>[];
  if (evidence.expectedSessionId.isEmpty) {
    failures.add('目标会话 id 为空');
  }
  if (evidence.openedSessionId != evidence.expectedSessionId) {
    failures.add('openSession 后当前会话与目标会话不一致（可能退化为新会话）');
  }
  if (evidence.contextState != 'active') {
    failures.add(
      'openSession 后 contextState 非 active（实际 ${evidence.contextState ?? 'null'}）',
    );
  }
  if (evidence.contextLost) {
    failures.add('openSession 后 contextLost=true');
  }
  if (evidence.summaryContextState != 'active') {
    failures.add(
      'openSession 后会话摘要 contextState 非 active'
      '（实际 ${evidence.summaryContextState ?? 'null'}）',
    );
  }
  if (evidence.loadedEventCount <= 0) {
    failures.add('openSession 后未加载历史事件');
  }
  if (evidence.persistedEventCount <= 0) {
    failures.add('持久化会话无历史事件');
  }
  if (evidence.loadedEventCount < evidence.persistedEventCount) {
    failures.add('加载的历史事件数少于持久化事件数');
  }
  if (evidence.loadedTurnEndedCount <= 0) {
    failures.add('加载的历史事件中没有已结束回合（turn.ended）');
  }
  return ResumeEvaluation(ok: failures.isEmpty, failures: failures);
}

// ---------------------------------------------------------------------------
// 3. 重启后新回合（只看发送起点之后的证据，且持久化事件严格增加）
// ---------------------------------------------------------------------------

/// 重启后回合的判定输入。
class Turn2EvidenceInput {
  const Turn2EvidenceInput({
    required this.expectedSessionId,
    required this.turn2SessionId,
    required this.postStartAssistantTextLengths,
    required this.endCompleted,
    required this.storedBefore,
    required this.storedAfter,
    required this.newStoredEventTypes,
  });

  final String expectedSessionId;
  final String turn2SessionId;
  final List<int> postStartAssistantTextLengths;
  final bool endCompleted;
  final int storedBefore;
  final int storedAfter;
  final List<String> newStoredEventTypes;
}

/// [evaluateTurn2Evidence] 的判定结果。
class Turn2Evaluation {
  const Turn2Evaluation({
    required this.ok,
    required this.failures,
    required this.hasNewAssistantText,
    required this.storedIncreased,
    required this.hasNewTurnEnded,
    required this.hasNewAssistantMessage,
  });

  final bool ok;
  final List<String> failures;
  final bool hasNewAssistantText;
  final bool storedIncreased;
  final bool hasNewTurnEnded;
  final bool hasNewAssistantMessage;
}

/// 要求：turn2 仍在原会话（不能是新会话）、回合 completed、发送之后的事件里有
/// assistant 文本（不能把旧回合文本并入）、持久化事件数严格增加且新增记录含新回合的
/// `turn.ended` 与 `assistant.message`。
Turn2Evaluation evaluateTurn2Evidence(Turn2EvidenceInput input) {
  final failures = <String>[];
  if (input.expectedSessionId.isEmpty ||
      input.turn2SessionId != input.expectedSessionId) {
    failures.add('重启后回合所在会话与目标会话不一致（不能退化为新会话当作恢复成功）');
  }
  if (!input.endCompleted) {
    failures.add('重启后回合未以 completed 结束');
  }
  final hasNewText = input.postStartAssistantTextLengths.any(
    (length) => length > 0,
  );
  if (!hasNewText) {
    failures.add('发送后事件中没有本次回合的 assistant 文本（不能并入旧回合文本）');
  }
  final storedIncreased = input.storedAfter > input.storedBefore;
  if (!storedIncreased) {
    failures.add(
      '持久化会话事件未严格增加（before=${input.storedBefore} '
      'after=${input.storedAfter}）',
    );
  }
  final hasNewTurnEnded = input.newStoredEventTypes.contains('turn.ended');
  if (!hasNewTurnEnded) {
    failures.add('新增持久化事件中不含新回合结束记录（turn.ended）');
  }
  final hasNewAssistantMessage = input.newStoredEventTypes.contains(
    'assistant.message',
  );
  if (!hasNewAssistantMessage) {
    failures.add('新增持久化事件中不含助手消息（assistant.message）');
  }
  return Turn2Evaluation(
    ok: failures.isEmpty,
    failures: failures,
    hasNewAssistantText: hasNewText,
    storedIncreased: storedIncreased,
    hasNewTurnEnded: hasNewTurnEnded,
    hasNewAssistantMessage: hasNewAssistantMessage,
  );
}

// ---------------------------------------------------------------------------
// 4. 关闭后端口释放（关闭前缓存实际端口，null/0 不能算通过）
// ---------------------------------------------------------------------------

/// 关闭前缓存的端口分配记录。
class PortAssignment {
  const PortAssignment({required this.origin, required this.port});

  final String origin;
  final int? port;
}

/// [evaluatePortRelease] 的判定结果。
class PortReleaseEvaluation {
  const PortReleaseEvaluation({
    required this.ok,
    required this.failures,
    required this.effectivePorts,
    required this.invalidOrigins,
    required this.bindablePorts,
    required this.occupiedPorts,
  });

  final bool ok;
  final List<String> failures;
  final List<int> effectivePorts;
  final List<String> invalidOrigins;
  final List<int> bindablePorts;
  final List<int> occupiedPorts;
}

/// 去重后对每个**有效**（>0）端口调用 [canBind] 做回环重绑检查。
/// - `null` / `<= 0` 的分配记为无效（不能算作已释放）；
/// - 没有有效端口、或有有效端口仍被占用 → 失败；
/// - 只检查传入的去重端口，不检查其他端口/进程。
Future<PortReleaseEvaluation> evaluatePortRelease({
  required Iterable<PortAssignment> assignments,
  required Future<bool> Function(int port) canBind,
}) async {
  final invalidOrigins = <String>[];
  final effectivePorts = <int>[];
  final seen = <int>{};
  for (final assignment in assignments) {
    final port = assignment.port;
    if (port == null || port <= 0) {
      invalidOrigins.add(assignment.origin);
      continue;
    }
    if (seen.add(port)) effectivePorts.add(port);
  }
  final bindablePorts = <int>[];
  final occupiedPorts = <int>[];
  for (final port in effectivePorts) {
    if (await canBind(port)) {
      bindablePorts.add(port);
    } else {
      occupiedPorts.add(port);
    }
  }
  final failures = <String>[];
  if (invalidOrigins.isNotEmpty) {
    failures.add(
      '端口未有效分配（null/0 不能算作已释放）：${invalidOrigins.join(', ')}',
    );
  }
  if (effectivePorts.isEmpty) {
    failures.add('没有可核验的有效端口');
  }
  if (occupiedPorts.isNotEmpty) {
    failures.add('关闭后以下端口仍被占用：${occupiedPorts.join(', ')}');
  }
  return PortReleaseEvaluation(
    ok: failures.isEmpty,
    failures: failures,
    effectivePorts: effectivePorts,
    invalidOrigins: invalidOrigins,
    bindablePorts: bindablePorts,
    occupiedPorts: occupiedPorts,
  );
}

// ---------------------------------------------------------------------------
// 5. 工具调用与结果配对（同一会话内）
// ---------------------------------------------------------------------------

/// 工具调用记录（白名单摘要）。
class ToolCallRecord {
  const ToolCallRecord({
    required this.sessionId,
    required this.callId,
    required this.toolName,
    required this.argumentsLength,
  });

  final String sessionId;
  final String callId;
  final String toolName;
  final int argumentsLength;
}

/// 工具结果记录（白名单摘要）。
class ToolResultRecord {
  const ToolResultRecord({
    required this.sessionId,
    required this.callId,
    required this.isError,
    required this.textLength,
  });

  final String sessionId;
  final String callId;
  final bool isError;
  final int textLength;
}

/// [evaluateToolPairing] 的判定结果。
class ToolPairingEvaluation {
  const ToolPairingEvaluation({
    required this.ok,
    required this.failures,
    required this.toolNames,
    required this.legadoToolNames,
    required this.unpairedCallIds,
    required this.orphanResultCallIds,
    required this.errorCallIds,
    required this.callCount,
    required this.resultCount,
  });

  final bool ok;
  final List<String> failures;
  final List<String> toolNames;
  final List<String> legadoToolNames;
  final List<String> unpairedCallIds;
  final List<String> orphanResultCallIds;
  final List<String> errorCallIds;
  final int callCount;
  final int resultCount;
}

/// 在同一 [sessionId] 内按 callId 精确配对工具调用与结果：
/// 每个调用必须有且仅有一个结果、每个结果必须有对应调用、任一 `isError` 即失败，
/// 并且至少有一个以 [requiredToolPrefix] 开头的真实工具调用。
ToolPairingEvaluation evaluateToolPairing({
  required Iterable<ToolCallRecord> calls,
  required Iterable<ToolResultRecord> results,
  required String sessionId,
  required String requiredToolPrefix,
}) {
  final sessionCalls = calls
      .where((call) => call.sessionId == sessionId)
      .toList(growable: false);
  final sessionResults = results
      .where((result) => result.sessionId == sessionId)
      .toList(growable: false);
  final failures = <String>[];
  final callIds = <String>{};
  final resultIds = <String>{};
  final resultByCallId = <String, ToolResultRecord>{};

  for (final call in sessionCalls) {
    if (call.callId.isEmpty) {
      failures.add('存在空 callId 的工具调用');
      continue;
    }
    if (!callIds.add(call.callId)) {
      failures.add('工具调用 callId 重复：${call.callId}');
    }
  }
  for (final result in sessionResults) {
    if (result.callId.isEmpty) {
      failures.add('存在空 callId 的工具结果');
      continue;
    }
    if (!resultIds.add(result.callId)) {
      failures.add('工具结果 callId 重复：${result.callId}');
      continue;
    }
    resultByCallId[result.callId] = result;
  }

  final unpaired = callIds
      .where((id) => !resultIds.contains(id))
      .toList(growable: false);
  final orphan = resultIds
      .where((id) => !callIds.contains(id))
      .toList(growable: false);
  final errorIds = resultByCallId.values
      .where((result) => result.isError)
      .map((result) => result.callId)
      .toList(growable: false);
  final toolNames = sessionCalls
      .map((call) => call.toolName)
      .toList(growable: false);
  final legadoNames = toolNames
      .where((name) => name.startsWith(requiredToolPrefix))
      .toList(growable: false);

  if (sessionCalls.isEmpty) {
    failures.add('当前会话没有工具调用');
  }
  if (legadoNames.isEmpty) {
    failures.add('未观察到 $requiredToolPrefix* 真实工具调用');
  }
  for (final id in unpaired) {
    failures.add('工具调用 $id 缺少对应结果');
  }
  for (final id in orphan) {
    failures.add('工具结果 $id 没有对应调用');
  }
  for (final id in errorIds) {
    failures.add('工具结果 $id 返回 isError=true');
  }
  return ToolPairingEvaluation(
    ok: failures.isEmpty,
    failures: failures,
    toolNames: toolNames,
    legadoToolNames: legadoNames,
    unpairedCallIds: unpaired,
    orphanResultCallIds: orphan,
    errorCallIds: errorIds,
    callCount: sessionCalls.length,
    resultCount: sessionResults.length,
  );
}

// ---------------------------------------------------------------------------
// 6. 最终状态（所有 check 之后统一计算，禁止「失败却输出 passed」）
// ---------------------------------------------------------------------------

/// [evaluateFinalStatus] 的判定结果。
class FinalStatusEvaluation {
  const FinalStatusEvaluation({
    required this.ok,
    required this.status,
    required this.failures,
    required this.stepChecks,
    required this.failedSteps,
  });

  final bool ok;
  final String status;
  final List<String> failures;
  final Map<String, bool> stepChecks;
  final List<String> failedSteps;
}

/// 只有「所有步骤 ok、无 check 失败、无 finally 清理失败」时才为 `passed`；
/// 任一步骤为 false 或任一失败列表非空（含清理失败）→ `failed`。
FinalStatusEvaluation evaluateFinalStatus({
  required Map<String, bool> stepChecks,
  required Iterable<String> failures,
  required Iterable<String> cleanupFailures,
}) {
  final cleanupList = cleanupFailures.toList(growable: false);
  final merged = <String>[];
  final seen = <String>{};
  for (final item in <String>[...failures, ...cleanupList]) {
    if (seen.add(item)) merged.add(item);
  }
  final effectiveSteps = Map<String, bool>.of(stepChecks);
  if (!effectiveSteps.containsKey('finally_cleanup')) {
    effectiveSteps['finally_cleanup'] = cleanupList.isEmpty;
  } else if (cleanupList.isNotEmpty) {
    effectiveSteps['finally_cleanup'] = false;
  }
  final normalizedSteps = Map<String, bool>.unmodifiable(effectiveSteps);
  final failedSteps = normalizedSteps.entries
      .where((entry) => !entry.value)
      .map((entry) => entry.key)
      .toList(growable: false);
  final ok =
      merged.isEmpty && stepChecks.isNotEmpty && failedSteps.isEmpty;
  return FinalStatusEvaluation(
    ok: ok,
    status: ok ? 'passed' : 'failed',
    failures: merged,
    stepChecks: normalizedSteps,
    failedSteps: failedSteps,
  );
}

// ---------------------------------------------------------------------------
// 7. 报告脱敏（占位符替换）与泄漏扫描
// ---------------------------------------------------------------------------

/// 字面量替换规则（`from` → `to`）。
class RedactionRule {
  const RedactionRule({required this.from, required this.to});

  final String from;
  final String to;
}

/// 用占位符替换文本中的敏感字面量（按 `from` 长度降序，避免短前缀先替换）。
String redactText(String text, Iterable<RedactionRule> rules) {
  final sorted = rules.where((rule) => rule.from.isNotEmpty).toList()
    ..sort((a, b) => b.from.length.compareTo(a.from.length));
  var result = text;
  for (final rule in sorted) {
    result = result.replaceAll(rule.from, rule.to);
  }
  return result;
}

/// 递归对 JSON 值做字符串脱敏（Map key 保持原样）。
Object? redactJsonValue(Object? value, Iterable<RedactionRule> rules) {
  if (value is String) return redactText(value, rules);
  if (value is List) {
    return value.map((item) => redactJsonValue(item, rules)).toList();
  }
  if (value is Map) {
    return <String, Object?>{
      for (final entry in value.entries)
        entry.key.toString(): redactJsonValue(entry.value, rules),
    };
  }
  return value;
}

/// 扫描 JSON 值中是否仍含有禁用子串/模式；只返回**字段路径**（不返回值本身，
/// 避免把命中的敏感内容带入输出/证据）。
List<String> findReportLeaks(
  Object? value, {
  required Iterable<String> forbiddenSubstrings,
  required Iterable<RegExp> forbiddenPatterns,
}) {
  final forbidden = forbiddenSubstrings
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
  final patterns = forbiddenPatterns.toList(growable: false);
  final paths = <String>[];

  void visit(Object? node, String path) {
    if (node is String) {
      final hitSubstring = forbidden.any(node.contains);
      final hitPattern = patterns.any((pattern) => pattern.hasMatch(node));
      if (hitSubstring || hitPattern) paths.add(path);
      return;
    }
    if (node is List) {
      for (var i = 0; i < node.length; i += 1) {
        visit(node[i], '$path[$i]');
      }
      return;
    }
    if (node is Map) {
      for (final entry in node.entries) {
        final childPath = path.isEmpty
            ? '${entry.key}'
            : '$path.${entry.key}';
        visit(entry.value, childPath);
      }
    }
  }

  visit(value, '');
  return paths;
}
