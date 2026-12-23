/// 真实模型验收共享判定的默认离线回归测试（不联网、不读凭据、不跑真实模型）。
///
/// 覆盖 `real_acceptance_checks.dart` 中关键判定的正反例：
/// 模型证据、会话恢复、重启后回合、端口释放、工具配对、最终状态、脱敏与泄漏扫描；
/// 并离线校验仓库内已归档的历史证据报告不含本地用户名/绝对路径/密钥模式。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'real_acceptance_checks.dart';

const _provider = 'deepseek-official';
const _model = 'deepseek-v4-flash';

/// 动态收集本机用户标识（不硬编码真实用户名），用于校验归档证据未泄漏本地用户名。
List<String> _localUserMarkers() {
  final markers = <String>{};
  for (final key in const <String>['USERNAME', 'USER']) {
    final value = (Platform.environment[key] ?? '').trim();
    if (value.length >= 5) markers.add(value);
  }
  final home = Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'] ??
      '';
  final segments = home
      .split(RegExp(r'[\\/]'))
      .where((segment) => segment.isNotEmpty)
      .toList(growable: false);
  if (segments.isNotEmpty && segments.last.length >= 5) {
    markers.add(segments.last);
  }
  return markers.toList(growable: false);
}

List<ContextResolvedEvidence> _ctx(
  String sessionId, {
  String provider = _provider,
  String model = _model,
}) => <ContextResolvedEvidence>[
  ContextResolvedEvidence(
    sessionId: sessionId,
    provider: provider,
    model: model,
    contextWindow: 128000,
  ),
];

ResumeEvidence _resume({
  String expected = 'sess-a',
  String? opened = 'sess-a',
  String? contextState = 'active',
  bool contextLost = false,
  String? summaryContextState = 'active',
  int loadedEventCount = 16,
  int loadedTurnEndedCount = 3,
  int persistedEventCount = 16,
}) => ResumeEvidence(
  expectedSessionId: expected,
  openedSessionId: opened,
  contextState: contextState,
  contextLost: contextLost,
  summaryContextState: summaryContextState,
  loadedEventCount: loadedEventCount,
  loadedTurnEndedCount: loadedTurnEndedCount,
  persistedEventCount: persistedEventCount,
);

Turn2EvidenceInput _turn2({
  String expected = 'sess-a',
  String turn2 = 'sess-a',
  List<int> texts = const <int>[2],
  bool endCompleted = true,
  int storedBefore = 20,
  int storedAfter = 24,
  List<String> newTypes = const <String>[
    'turn.started',
    'assistant.message',
    'turn.ended',
  ],
}) => Turn2EvidenceInput(
  expectedSessionId: expected,
  turn2SessionId: turn2,
  postStartAssistantTextLengths: texts,
  endCompleted: endCompleted,
  storedBefore: storedBefore,
  storedAfter: storedAfter,
  newStoredEventTypes: newTypes,
);

ToolCallRecord _call(
  String callId,
  String toolName, {
  String sessionId = 'sess-a',
}) => ToolCallRecord(
  sessionId: sessionId,
  callId: callId,
  toolName: toolName,
  argumentsLength: 20,
);

ToolResultRecord _result(
  String callId, {
  String sessionId = 'sess-a',
  bool isError = false,
}) => ToolResultRecord(
  sessionId: sessionId,
  callId: callId,
  isError: isError,
  textLength: 12,
);

void main() {
  group('evaluateRuntimeModelEvidence', () {
    test('正例：预检会话与书源会话各有 context.resolved 且 provider/model 一致', () {
      final result = evaluateRuntimeModelEvidence(
        events: <ContextResolvedEvidence>[
          ..._ctx('sess-preflight'),
          ..._ctx('sess-source'),
        ],
        requiredSessionIds: const <String>['sess-preflight', 'sess-source'],
        requestedProvider: _provider,
        requestedModel: _model,
      );
      expect(result.ok, isTrue);
      expect(result.failures, isEmpty);
      expect(result.matchedEvents, hasLength(2));
    });

    test('反例：任一必需会话模型不一致即失败', () {
      final result = evaluateRuntimeModelEvidence(
        events: <ContextResolvedEvidence>[
          ..._ctx('sess-preflight'),
          ..._ctx('sess-source', model: 'deepseek-v4-pro'),
        ],
        requiredSessionIds: const <String>['sess-preflight', 'sess-source'],
        requestedProvider: _provider,
        requestedModel: _model,
      );
      expect(result.ok, isFalse);
      expect(result.mismatchedSessionIds, contains('sess-source'));
      expect(result.failures.join(' | '), contains('sess-source'));
    });

    test('反例：书源会话缺少 context.resolved（不能借用预检会话推断）', () {
      final result = evaluateRuntimeModelEvidence(
        events: <ContextResolvedEvidence>[..._ctx('sess-preflight')],
        requiredSessionIds: const <String>['sess-preflight', 'sess-source'],
        requestedProvider: _provider,
        requestedModel: _model,
      );
      expect(result.ok, isFalse);
      expect(result.missingSessionIds, contains('sess-source'));
    });

    test('反例：同一会话多条事件中有一条不一致即失败', () {
      final result = evaluateRuntimeModelEvidence(
        events: <ContextResolvedEvidence>[
          ..._ctx('sess-source'),
          ..._ctx('sess-source', provider: 'other-provider'),
        ],
        requiredSessionIds: const <String>['sess-source'],
        requestedProvider: _provider,
        requestedModel: _model,
      );
      expect(result.ok, isFalse);
      expect(result.mismatchedSessionIds, contains('sess-source'));
    });

    test('反例：未提供必需会话或会话 id 为空', () {
      expect(
        evaluateRuntimeModelEvidence(
          events: const <ContextResolvedEvidence>[],
          requiredSessionIds: const <String>[],
          requestedProvider: _provider,
          requestedModel: _model,
        ).ok,
        isFalse,
      );
      expect(
        evaluateRuntimeModelEvidence(
          events: const <ContextResolvedEvidence>[],
          requiredSessionIds: const <String>[''],
          requestedProvider: _provider,
          requestedModel: _model,
        ).ok,
        isFalse,
      );
    });
  });

  group('evaluateResumeEvidence', () {
    test('正例：原会话 active、未丢失、有历史且含已结束回合', () {
      final result = evaluateResumeEvidence(_resume());
      expect(result.ok, isTrue);
      expect(result.failures, isEmpty);
    });

    test('反例：openSession 后当前会话变成新会话（假恢复）', () {
      final result = evaluateResumeEvidence(_resume(opened: 'sess-new'));
      expect(result.ok, isFalse);
      expect(result.failures.join(' | '), contains('可能退化为新会话'));
    });

    test('反例：contextState 非 active 或 contextLost=true', () {
      final lost = evaluateResumeEvidence(
        _resume(contextState: 'lost', contextLost: true),
      );
      expect(lost.ok, isFalse);
      expect(lost.failures.join(' | '), contains('contextState 非 active'));
      expect(lost.failures.join(' | '), contains('contextLost=true'));
    });

    test('反例：会话摘要状态非 active', () {
      final result = evaluateResumeEvidence(
        _resume(summaryContextState: 'lost'),
      );
      expect(result.ok, isFalse);
      expect(result.failures.join(' | '), contains('会话摘要 contextState 非 active'));
    });

    test('反例：未加载到历史回合或加载数少于持久化数', () {
      expect(
        evaluateResumeEvidence(_resume(loadedEventCount: 0)).ok,
        isFalse,
      );
      expect(
        evaluateResumeEvidence(_resume(loadedTurnEndedCount: 0)).ok,
        isFalse,
      );
      expect(
        evaluateResumeEvidence(
          _resume(loadedEventCount: 10, persistedEventCount: 16),
        ).ok,
        isFalse,
      );
      expect(
        evaluateResumeEvidence(_resume(persistedEventCount: 0)).ok,
        isFalse,
      );
    });
  });

  group('evaluateTurn2Evidence', () {
    test('正例：原会话新回合 completed、发送后有新助手文本、存储严格增加含新回合事件', () {
      final result = evaluateTurn2Evidence(_turn2());
      expect(result.ok, isTrue);
      expect(result.hasNewAssistantText, isTrue);
      expect(result.storedIncreased, isTrue);
      expect(result.hasNewTurnEnded, isTrue);
      expect(result.hasNewAssistantMessage, isTrue);
    });

    test('反例：回合退化到新会话', () {
      final result = evaluateTurn2Evidence(_turn2(turn2: 'sess-new'));
      expect(result.ok, isFalse);
      expect(result.failures.join(' | '), contains('不能退化为新会话'));
    });

    test('反例：发送后没有本次回合助手文本（历史 226 字旧文本不能计入）', () {
      final result = evaluateTurn2Evidence(_turn2(texts: const <int>[]));
      expect(result.ok, isFalse);
      expect(result.hasNewAssistantText, isFalse);
      final zero = evaluateTurn2Evidence(_turn2(texts: const <int>[0]));
      expect(zero.ok, isFalse);
    });

    test('反例：回合未 completed', () {
      final result = evaluateTurn2Evidence(_turn2(endCompleted: false));
      expect(result.ok, isFalse);
      expect(result.failures.join(' | '), contains('未以 completed 结束'));
    });

    test('反例：持久化事件未严格增加', () {
      final result = evaluateTurn2Evidence(
        _turn2(storedBefore: 24, storedAfter: 24),
      );
      expect(result.ok, isFalse);
      expect(result.storedIncreased, isFalse);
      final decreased = evaluateTurn2Evidence(
        _turn2(storedBefore: 24, storedAfter: 23),
      );
      expect(decreased.ok, isFalse);
    });

    test('反例：新增持久化事件缺少 turn.ended 或 assistant.message', () {
      final noEnded = evaluateTurn2Evidence(
        _turn2(newTypes: const <String>['turn.started', 'assistant.message']),
      );
      expect(noEnded.ok, isFalse);
      expect(noEnded.hasNewTurnEnded, isFalse);
      final noMessage = evaluateTurn2Evidence(
        _turn2(newTypes: const <String>['turn.started', 'turn.ended']),
      );
      expect(noMessage.ok, isFalse);
      expect(noMessage.hasNewAssistantMessage, isFalse);
    });
  });

  group('evaluatePortRelease', () {
    test('正例：去重后逐一回环重绑，只检查本次分配的有效端口', () async {
      final probed = <int>[];
      final result = await evaluatePortRelease(
        assignments: const <PortAssignment>[
          PortAssignment(origin: 'initial.mcp', port: 5011),
          PortAssignment(origin: 'initial.debugWs', port: 5012),
          PortAssignment(origin: 'restart.mcp', port: 5013),
          PortAssignment(origin: 'restart.debugWs', port: 5011),
        ],
        canBind: (port) async {
          probed.add(port);
          return true;
        },
      );
      expect(result.ok, isTrue);
      expect(result.failures, isEmpty);
      expect(result.effectivePorts, <int>[5011, 5012, 5013]);
      expect(probed, <int>[5011, 5012, 5013]);
    });

    test('反例：null/0 端口不能算已释放', () async {
      final probed = <int>[];
      final result = await evaluatePortRelease(
        assignments: const <PortAssignment>[
          PortAssignment(origin: 'initial.mcp', port: 5011),
          PortAssignment(origin: 'initial.debugWs', port: null),
          PortAssignment(origin: 'restart.mcp', port: 0),
        ],
        canBind: (port) async {
          probed.add(port);
          return true;
        },
      );
      expect(result.ok, isFalse);
      expect(result.invalidOrigins, <String>[
        'initial.debugWs',
        'restart.mcp',
      ]);
      expect(result.failures.join(' | '), contains('null/0 不能算作已释放'));
      expect(probed, <int>[5011]);
    });

    test('反例：关闭后端口仍被占用', () async {
      final result = await evaluatePortRelease(
        assignments: const <PortAssignment>[
          PortAssignment(origin: 'initial.mcp', port: 5011),
          PortAssignment(origin: 'initial.debugWs', port: 5012),
        ],
        canBind: (port) async => port != 5012,
      );
      expect(result.ok, isFalse);
      expect(result.occupiedPorts, <int>[5012]);
      expect(result.bindablePorts, <int>[5011]);
      expect(result.failures.join(' | '), contains('仍被占用'));
    });

    test('反例：全部端口无效或没有端口时不能通过', () async {
      final allInvalid = await evaluatePortRelease(
        assignments: const <PortAssignment>[
          PortAssignment(origin: 'initial.debugWs', port: null),
          PortAssignment(origin: 'restart.mcp', port: 0),
        ],
        canBind: (port) async => true,
      );
      expect(allInvalid.ok, isFalse);
      expect(allInvalid.effectivePorts, isEmpty);
      expect(allInvalid.failures.join(' | '), contains('没有可核验的有效端口'));

      final empty = await evaluatePortRelease(
        assignments: const <PortAssignment>[],
        canBind: (port) async => true,
      );
      expect(empty.ok, isFalse);
    });
  });

  group('evaluateToolPairing', () {
    test('正例：同一会话内工具调用与结果按 callId 一一对应且无 isError', () {
      final result = evaluateToolPairing(
        calls: <ToolCallRecord>[
          _call('c1', 'mcp__legado__save_source'),
          _call('c2', 'mcp__legado__debug_source'),
        ],
        results: <ToolResultRecord>[_result('c1'), _result('c2')],
        sessionId: 'sess-a',
        requiredToolPrefix: 'mcp__legado__',
      );
      expect(result.ok, isTrue);
      expect(result.legadoToolNames, <String>[
        'mcp__legado__save_source',
        'mcp__legado__debug_source',
      ]);
      expect(result.callCount, 2);
      expect(result.resultCount, 2);
      expect(result.errorCallIds, isEmpty);
    });

    test('反例：调用缺少结果', () {
      final result = evaluateToolPairing(
        calls: <ToolCallRecord>[
          _call('c1', 'mcp__legado__save_source'),
          _call('c2', 'mcp__legado__debug_source'),
        ],
        results: <ToolResultRecord>[_result('c1')],
        sessionId: 'sess-a',
        requiredToolPrefix: 'mcp__legado__',
      );
      expect(result.ok, isFalse);
      expect(result.unpairedCallIds, <String>['c2']);
    });

    test('反例：任一工具结果 isError=true 即失败', () {
      final result = evaluateToolPairing(
        calls: <ToolCallRecord>[_call('c1', 'mcp__legado__debug_source')],
        results: <ToolResultRecord>[_result('c1', isError: true)],
        sessionId: 'sess-a',
        requiredToolPrefix: 'mcp__legado__',
      );
      expect(result.ok, isFalse);
      expect(result.errorCallIds, <String>['c1']);
      expect(result.failures.join(' | '), contains('isError=true'));
    });

    test('反例：结果没有对应调用（孤儿结果）', () {
      final result = evaluateToolPairing(
        calls: <ToolCallRecord>[_call('c1', 'mcp__legado__save_source')],
        results: <ToolResultRecord>[_result('c1'), _result('c9')],
        sessionId: 'sess-a',
        requiredToolPrefix: 'mcp__legado__',
      );
      expect(result.ok, isFalse);
      expect(result.orphanResultCallIds, <String>['c9']);
    });

    test('反例：没有 mcp__legado__* 工具调用', () {
      final result = evaluateToolPairing(
        calls: <ToolCallRecord>[_call('c1', 'read_file')],
        results: <ToolResultRecord>[_result('c1')],
        sessionId: 'sess-a',
        requiredToolPrefix: 'mcp__legado__',
      );
      expect(result.ok, isFalse);
      expect(result.legadoToolNames, isEmpty);
      expect(result.failures.join(' | '), contains('未观察到 mcp__legado__*'));
    });

    test('反例：其他会话的结果不能配对当前会话的调用', () {
      final result = evaluateToolPairing(
        calls: <ToolCallRecord>[_call('c1', 'mcp__legado__save_source')],
        results: <ToolResultRecord>[_result('c1', sessionId: 'sess-b')],
        sessionId: 'sess-a',
        requiredToolPrefix: 'mcp__legado__',
      );
      expect(result.ok, isFalse);
      expect(result.unpairedCallIds, <String>['c1']);
      expect(result.resultCount, 0);
    });

    test('反例：callId 重复、空 callId、当前会话没有工具调用', () {
      expect(
        evaluateToolPairing(
          calls: <ToolCallRecord>[
            _call('c1', 'mcp__legado__save_source'),
            _call('c1', 'mcp__legado__debug_source'),
          ],
          results: <ToolResultRecord>[_result('c1')],
          sessionId: 'sess-a',
          requiredToolPrefix: 'mcp__legado__',
        ).ok,
        isFalse,
      );
      expect(
        evaluateToolPairing(
          calls: <ToolCallRecord>[_call('', 'mcp__legado__save_source')],
          results: const <ToolResultRecord>[],
          sessionId: 'sess-a',
          requiredToolPrefix: 'mcp__legado__',
        ).ok,
        isFalse,
      );
      expect(
        evaluateToolPairing(
          calls: const <ToolCallRecord>[],
          results: const <ToolResultRecord>[],
          sessionId: 'sess-a',
          requiredToolPrefix: 'mcp__legado__',
        ).ok,
        isFalse,
      );
    });
  });

  group('evaluateFinalStatus', () {
    const allOk = <String, bool>{
      'step1_runtime': true,
      'step2_embedded_start': true,
      'step3a_preflight_turn': true,
      'step3b_source_task': true,
      'step4_confirm_and_reader': true,
      'step5_restart_and_persistence': true,
      'step6_close_and_residue': true,
      'runtime_model_final': true,
      'finally_cleanup': true,
    };

    test('正例：所有步骤 ok 且无失败/清理失败 → passed', () {
      final result = evaluateFinalStatus(
        stepChecks: allOk,
        failures: const <String>[],
        cleanupFailures: const <String>[],
      );
      expect(result.ok, isTrue);
      expect(result.status, 'passed');
      expect(result.failedSteps, isEmpty);
    });

    test('反例：任一步 ok=false → failed 且列出该步', () {
      final result = evaluateFinalStatus(
        stepChecks: <String, bool>{...allOk, 'step5_restart_and_persistence': false},
        failures: const <String>[],
        cleanupFailures: const <String>[],
      );
      expect(result.ok, isFalse);
      expect(result.status, 'failed');
      expect(result.failedSteps, <String>['step5_restart_and_persistence']);
    });

    test('反例：步骤全 true 但 failures 非空 → failed（不能失败却输出 passed）', () {
      final result = evaluateFinalStatus(
        stepChecks: allOk,
        failures: const <String>['某个检查未通过'],
        cleanupFailures: const <String>[],
      );
      expect(result.ok, isFalse);
      expect(result.status, 'failed');
      expect(result.failures, contains('某个检查未通过'));
    });

    test('反例：finally 清理失败 → failed', () {
      final result = evaluateFinalStatus(
        stepChecks: allOk,
        failures: const <String>[],
        cleanupFailures: const <String>['finally: runtime.close 失败'],
      );
      expect(result.ok, isFalse);
      expect(result.status, 'failed');
      expect(result.failedSteps, contains('finally_cleanup'));
    });

    test('反例：没有任何步骤记录 → failed', () {
      final result = evaluateFinalStatus(
        stepChecks: const <String, bool>{},
        failures: const <String>[],
        cleanupFailures: const <String>[],
      );
      expect(result.ok, isFalse);
      expect(result.status, 'failed');
    });
  });

  group('脱敏与泄漏扫描', () {
    test('redactText 按长前缀优先替换并忽略空 from', () {
      const rules = <RedactionRule>[
        RedactionRule(from: r'C:\Users\alice\proj\root', to: '<ACCEPTANCE_ROOT>'),
        RedactionRule(from: r'C:\Users\alice\proj', to: '<REPO>'),
        RedactionRule(from: '', to: '<IGNORED>'),
      ];
      final text = redactText(
        r'root=C:\Users\alice\proj\root\data; repo=C:\Users\alice\proj; other=ok',
        rules,
      );
      expect(text, 'root=<ACCEPTANCE_ROOT>\\data; repo=<REPO>; other=ok');
      expect(text.contains('alice'), isFalse);
    });

    test('redactJsonValue 递归替换 Map/List 字符串并保留非字符串值', () {
      const rules = <RedactionRule>[
        RedactionRule(from: r'C:\Users\alice', to: '<USER_HOME>'),
      ];
      final value = redactJsonValue(<String, Object?>{
        'path': r'C:\Users\alice\tmp',
        'nested': <Object?>[
          r'C:\Users\alice\x',
          <String, Object?>{'p': r'C:\Users\alice\y'},
          3,
          true,
          null,
        ],
      }, rules);
      final encoded = jsonEncode(value);
      expect(encoded.contains('alice'), isFalse);
      expect(encoded.contains('<USER_HOME>'), isTrue);
      final map = value! as Map<String, Object?>;
      expect(map['path'], r'<USER_HOME>\tmp');
      final nested = map['nested']! as List<Object?>;
      expect(nested[2], 3);
      expect(nested[3], true);
      expect(nested[4], isNull);
    });

    test('findReportLeaks 返回命中字段路径且不返回值本身', () {
      final leaks = findReportLeaks(
        <String, Object?>{
          'a': <String, Object?>{
            'path': r'C:\Users\alice\file.txt',
            'items': <Object?>['ok', 'key sk-1234567890abcdef1234567890'],
          },
          'b': 'clean',
        },
        forbiddenSubstrings: const <String>['alice'],
        forbiddenPatterns: <RegExp>[
          RegExp(r'[A-Za-z]:[\\/]+Users[\\/]+', caseSensitive: false),
          RegExp(r'sk-[A-Za-z0-9]{16,}'),
        ],
      );
      expect(leaks, containsAll(<String>['a.path', 'a.items[1]']));
      expect(leaks.any((path) => path.contains('alice')), isFalse);
      expect(leaks.any((path) => path.contains('sk-')), isFalse);
      expect(leaks.contains('b'), isFalse);
    });

    test('findReportLeaks 对干净报告返回空', () {
      final leaks = findReportLeaks(
        <String, Object?>{
          'root': '<ACCEPTANCE_ROOT>',
          'model': _model,
          'port': 56358,
        },
        forbiddenSubstrings: const <String>['alice'],
        forbiddenPatterns: <RegExp>[
          RegExp(r'[A-Za-z]:[\\/]+Users[\\/]+', caseSensitive: false),
          RegExp(r'/(?:Users|home)/[A-Za-z0-9._-]+'),
          RegExp(r'sk-[A-Za-z0-9]{16,}'),
        ],
      );
      expect(leaks, isEmpty);
    });
  });

  group('已归档历史证据报告（离线脱敏校验）', () {
    test('历史报告不含本地用户名/绝对路径/密钥模式/原始书目与章节名，并保留 errata 说明', () {
      final file = File(
        '../../docs/evidence/wave-7/logs/real/real-acceptance-report.json',
      );
      expect(file.existsSync(), isTrue, reason: '缺少历史证据报告');
      final raw = file.readAsStringSync();
      final decoded = jsonDecode(raw);
      final leaks = findReportLeaks(
        decoded,
        forbiddenSubstrings: _localUserMarkers(),
        forbiddenPatterns: <RegExp>[
          RegExp(r'[A-Za-z]:[\\/]+Users[\\/]+', caseSensitive: false),
          RegExp(r'/(?:Users|home)/[A-Za-z0-9._-]+'),
          RegExp(r'sk-[A-Za-z0-9]{16,}'),
        ],
      );
      expect(leaks, isEmpty, reason: '历史报告脱敏遗漏：${leaks.join(', ')}');
      expect(raw.contains('我的修仙路'), isFalse);
      expect(raw.contains('第一章'), isFalse);
      final map = decoded! as Map<String, Object?>;
      expect(map['status'], 'passed');
      expect(map['errata'], isA<Map<String, Object?>>());
      expect(raw.contains('<ACCEPTANCE_ROOT>'), isTrue);
      expect(raw.contains('<USER_HOME>'), isTrue);
    });
  });
}
