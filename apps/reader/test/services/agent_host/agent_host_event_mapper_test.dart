import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_event_mapper.dart';
import 'package:legado_cross/services/agent_host/agent_host_models.dart';

const String _fixtureRoot = '../../test/fixtures/agent_host/recorded';

final DateTime _at = DateTime.utc(2026, 12, 23);

List<Map<String, Object?>> _readRecords(String name) {
  final file = File('$_fixtureRoot/$name');
  expect(file.existsSync(), isTrue, reason: 'missing fixture $name');
  return file
      .readAsLinesSync()
      .where((line) => line.trim().isNotEmpty)
      .map((line) => (jsonDecode(line) as Map).cast<String, Object?>())
      .toList();
}

/// 抽取 `dir == s2c` 的 `session.event` 通知（不含 s2c-request 副本）。
List<(String, Map<String, Object?>)> _sessionEvents(String name) {
  final out = <(String, Map<String, Object?>)>[];
  for (final record in _readRecords(name)) {
    if (record['dir'] != 's2c') continue;
    final rawMessage = record['message'];
    if (rawMessage is! Map) continue;
    final message = rawMessage.cast<String, Object?>();
    if (message['method'] != 'session.event') continue;
    final rawParams = message['params'];
    if (rawParams is! Map) continue;
    final params = rawParams.cast<String, Object?>();
    final event = params['event'];
    final sessionId = params['sessionId'];
    if (event is Map && sessionId is String) {
      out.add((sessionId, event.cast<String, Object?>()));
    }
  }
  return out;
}

List<AgentHostEvent> _mapAll(String name, {AgentHostEventMapper? mapper}) {
  final m = mapper ?? AgentHostEventMapper();
  final out = <AgentHostEvent>[];
  for (final (sessionId, event) in _sessionEvents(name)) {
    out.addAll(m.map(sessionId: sessionId, event: event, at: _at));
  }
  return out;
}

Map<String, Object?> _event(String type, Map<String, Object?> data, {int seq = 1}) =>
    <String, Object?>{'type': type, 'seq': seq, 'time': 0, 'data': data};

void main() {
  group('fixture 回放', () {
    test('01 无 key 全流程：turn/start、context、turn/end error(MISSING_CREDENTIAL)，忽略清单不产出', () {
      final events = _mapAll('01-keyless-full-flow.ndjson');
      expect(
        events.map((e) => e.runtimeType).toList(),
        <Type>[SessionTurnStarted, SessionContextResolved, SessionTurnEnded],
      );
      final started = events.whereType<SessionTurnStarted>().single;
      expect(started.turn, 1);
      expect(started.sessionId, startsWith('probe-'));
      final ctx = events.whereType<SessionContextResolved>().single;
      expect(ctx.provider, 'deepseek-official');
      expect(ctx.model, 'deepseek-v4-flash');
      expect(ctx.contextWindow, 1000000);
      final ended = events.whereType<SessionTurnEnded>().single;
      expect(ended.kind, SessionTurnEndKind.error);
      expect(ended.turn, 1);
      expect(ended.rawKind, 'error');
      expect(ended.errorCode, 'MISSING_CREDENTIAL');
      expect(ended.errorMessage, contains('no API key'));
    });

    test('04 MCP 工具调用：assistant/message、tool/call、tool/result、usage、completed', () {
      final events = _mapAll('04-llm-stub-mcp-tool-call.ndjson');
      expect(
        events.map((e) => e.runtimeType).toList(),
        <Type>[
          SessionTurnStarted,
          SessionContextResolved,
          AssistantMessage,
          ToolCallStarted,
          ToolResultReceived,
          AssistantMessage,
          SessionTurnEnded,
        ],
      );
      final messages = events.whereType<AssistantMessage>().toList();
      expect(messages.length, 2);
      expect(messages[0].turn, 1);
      expect(messages[0].step, 1);
      expect(messages[0].text, '');
      expect(messages[0].toolCalls.length, 1);
      expect(messages[0].toolCalls.single.callId, 'toolu_wave7_stub_1');
      expect(messages[0].toolCalls.single.name, 'mcp__legado__debug_source');
      expect(messages[0].toolCalls.single.argumentsPreview, contains('"source"'));
      expect(messages[1].step, 2);
      expect(messages[1].text, 'OK');
      expect(messages[1].toolCalls, isEmpty);
      expect(messages[1].usage, isNotNull);
      expect(messages[1].usage!.inputTokens, 10);
      expect(messages[1].usage!.outputTokens, 2);
      expect(messages[1].usage!.totalTokens, 12);

      final call = events.whereType<ToolCallStarted>().single;
      expect(call.callId, 'toolu_wave7_stub_1');
      expect(call.toolName, 'mcp__legado__debug_source');
      expect(call.turn, 1);
      expect(call.step, 1);
      expect(call.argumentsPreview, contains('"url"'));

      final result = events.whereType<ToolResultReceived>().single;
      expect(result.callId, 'toolu_wave7_stub_1');
      expect(result.isError, isFalse);
      expect(result.textPreview, contains('"stages"'));
      expect(result.textPreview, contains('stub debug finished'));

      final ended = events.whereType<SessionTurnEnded>().single;
      expect(ended.kind, SessionTurnEndKind.completed);
      expect(ended.rawKind, 'completed');
      expect(ended.errorCode, isNull);
    });

    test('05 用户提问回合：mapper 不产出审批事件，assistant toolCalls 记录 ask_user_question', () {
      final events = _mapAll('05-llm-stub-user-question.ndjson');
      expect(events.whereType<ApprovalRequested>(), isEmpty);
      expect(events.whereType<ApprovalResolved>(), isEmpty);
      expect(events.whereType<UnknownSessionEvent>(), isEmpty);
      final first = events.whereType<AssistantMessage>().first;
      expect(first.toolCalls.single.name, 'ask_user_question');
      expect(events.whereType<SessionTurnEnded>().single.kind, SessionTurnEndKind.completed);
    });

    test('06 审批 allowed-once：approval/asked 进缓存，approval/decided 回填 callId/toolName', () {
      final events = _mapAll('06-llm-stub-approval-allowed-once.ndjson');
      expect(events.whereType<ApprovalRequested>(), isEmpty);
      expect(events.whereType<UnknownSessionEvent>(), isEmpty);
      final resolved = events.whereType<ApprovalResolved>().single;
      expect(resolved.approvalEventId, 'cb50a5ce-f395-4e89-9102-6249c7a98bc4');
      expect(resolved.outcome, ApprovalOutcome.allowedOnce);
      expect(resolved.rawOutcome, 'allowed-once');
      expect(resolved.callId, 'toolu_wave7_stub_1');
      expect(resolved.toolName, 'pwsh');
      expect(resolved.sessionId, startsWith('probe-'));
      expect(events.whereType<ToolResultReceived>().single.isError, isFalse);
    });

    test('07 审批 rejected：outcome rejected，tool/result isError true', () {
      final events = _mapAll('07-llm-stub-approval-rejected.ndjson');
      final resolved = events.whereType<ApprovalResolved>().single;
      expect(resolved.approvalEventId, '27b3384c-34a9-4011-b553-dd15c0bee6e3');
      expect(resolved.outcome, ApprovalOutcome.rejected);
      expect(resolved.rawOutcome, 'rejected');
      expect(resolved.callId, 'toolu_wave7_stub_1');
      expect(resolved.toolName, 'pwsh');
      expect(events.whereType<ToolResultReceived>().single.isError, isTrue);
    });

    test('08 握手 fixture 无 session.event（映射为空）', () {
      expect(_mapAll('08-runtime-exe-keyless-handshake.ndjson'), isEmpty);
    });
  });

  group('忽略与未知', () {
    test('宿主内部事件清单全部忽略（返回空列表）', () {
      final mapper = AgentHostEventMapper();
      const ignored = <String>[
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
      ];
      for (final type in ignored) {
        expect(
          mapper.map(sessionId: 's', event: _event(type, <String, Object?>{}), at: _at),
          isEmpty,
          reason: 'type $type should be ignored',
        );
      }
    });

    test('未知类型 → UnknownSessionEvent，data 预览 ≤512 且 truncated 标记正确', () {
      final mapper = AgentHostEventMapper();
      final small = mapper
          .map(
            sessionId: 's',
            event: _event('future/thing', <String, Object?>{'k': 'v'}, seq: 7),
            at: _at,
          )
          .single;
      expect(small, isA<UnknownSessionEvent>());
      final smallUnknown = small as UnknownSessionEvent;
      expect(smallUnknown.type, 'future/thing');
      expect(smallUnknown.seq, 7);
      expect(smallUnknown.truncated, isFalse);
      expect(smallUnknown.dataPreview, '{"k":"v"}');

      final big = mapper
          .map(
            sessionId: 's',
            event: _event('future/big', <String, Object?>{'k': List.filled(600, 'y').join()}),
            at: _at,
          )
          .single as UnknownSessionEvent;
      expect(big.truncated, isTrue);
      expect(big.dataPreview.length, AgentHostLimits.maxUnknownEventPreviewChars + 1);
      expect(big.dataPreview.endsWith('…'), isTrue);
    });

    test('未知类型缺 seq 时默认 0', () {
      final mapper = AgentHostEventMapper();
      final out = mapper
          .map(
            sessionId: 's',
            event: <String, Object?>{'type': 'future/no-seq', 'data': <String, Object?>{}},
            at: _at,
          )
          .single as UnknownSessionEvent;
      expect(out.seq, 0);
    });
  });

  group('审批缓存', () {
    test('approval/decided 无缓存命中时 callId/toolName 为 null', () {
      final mapper = AgentHostEventMapper();
      final resolved = mapper
          .map(
            sessionId: 's',
            event: _event('approval/decided', <String, Object?>{'id': 'a1', 'outcome': 'allowed-once'}),
            at: _at,
          )
          .single as ApprovalResolved;
      expect(resolved.approvalEventId, 'a1');
      expect(resolved.callId, isNull);
      expect(resolved.toolName, isNull);
      expect(resolved.outcome, ApprovalOutcome.allowedOnce);
    });

    test('LRU 容量为 2：最旧的 asked 被淘汰，其后 decided 不命中', () {
      final mapper = AgentHostEventMapper(approvalCacheCapacity: 2);
      void asked(String id, String tool, String call) {
        final out = mapper.map(
          sessionId: 's',
          event: _event('approval/asked', <String, Object?>{
            'id': id,
            'toolName': tool,
            'callId': call,
            'reason': 'r',
          }),
          at: _at,
        );
        expect(out, isEmpty);
      }

      ApprovalResolved decided(String id) => mapper
          .map(
            sessionId: 's',
            event: _event('approval/decided', <String, Object?>{'id': id, 'outcome': 'rejected'}),
            at: _at,
          )
          .single as ApprovalResolved;

      asked('a', 'ta', 'ca');
      asked('b', 'tb', 'cb');
      asked('c', 'tc', 'cc'); // 淘汰 a
      final a = decided('a');
      expect(a.callId, isNull);
      expect(a.toolName, isNull);
      asked('d', 'td', 'cd'); // 淘汰 b（缓存 {c,d}）
      final b = decided('b');
      expect(b.callId, isNull);
      final c = decided('c');
      expect(c.callId, 'cc');
      expect(c.toolName, 'tc');
      final d = decided('d');
      expect(d.callId, 'cd');
      expect(d.toolName, 'td');
    });

    test('decided 命中后移除缓存，重复 decided 不再命中', () {
      final mapper = AgentHostEventMapper();
      mapper.map(
        sessionId: 's',
        event: _event('approval/asked', <String, Object?>{
          'id': 'x',
          'toolName': 'pwsh',
          'callId': 'call-1',
        }),
        at: _at,
      );
      final first = mapper
          .map(
            sessionId: 's',
            event: _event('approval/decided', <String, Object?>{'id': 'x', 'outcome': 'allowed-once'}),
            at: _at,
          )
          .single as ApprovalResolved;
      expect(first.callId, 'call-1');
      final second = mapper
          .map(
            sessionId: 's',
            event: _event('approval/decided', <String, Object?>{'id': 'x', 'outcome': 'allowed-once'}),
            at: _at,
          )
          .single as ApprovalResolved;
      expect(second.callId, isNull);
    });

    test('approval/asked 缺 id 视为畸形（空列表 + 诊断）', () {
      final diagnostics = <String>[];
      final mapper = AgentHostEventMapper(onMalformedEvent: diagnostics.add);
      final out = mapper.map(
        sessionId: 's',
        event: _event('approval/asked', <String, Object?>{'toolName': 'pwsh'}),
        at: _at,
      );
      expect(out, isEmpty);
      expect(diagnostics.length, 1);
    });
  });

  group('容错与截断', () {
    test('畸形 data 返回空并逐条记录诊断，不抛出', () {
      final diagnostics = <String>[];
      final mapper = AgentHostEventMapper(onMalformedEvent: diagnostics.add);
      final cases = <Map<String, Object?>>[
        _event('turn/start', <String, Object?>{'turn': 'one'}),
        _event('turn/end', <String, Object?>{'turn': 1}),
        _event('assistant/message', <String, Object?>{'turn': 1, 'step': 1, 'message': 'nope'}),
        _event('tool/call', <String, Object?>{'turn': 1, 'step': 1, 'name': 'x'}),
        _event('tool/result', <String, Object?>{
          'turn': 1,
          'step': 1,
          'message': <String, Object?>{'content': <Object?>[]},
        }),
        _event('request/context', <String, Object?>{'provider': 1}),
        _event('approval/asked', <String, Object?>{}),
        _event('approval/decided', <String, Object?>{'id': 'x'}),
        <String, Object?>{'seq': 1},
      ];
      for (final event in cases) {
        expect(
          mapper.map(sessionId: 's', event: event, at: _at),
          isEmpty,
          reason: '$event',
        );
      }
      expect(diagnostics.length, cases.length);
    });

    test('诊断回调自身抛出异常被吞掉，不影响映射', () {
      final mapper = AgentHostEventMapper(onMalformedEvent: (_) => throw StateError('boom'));
      expect(
        mapper.map(sessionId: 's', event: _event('turn/start', <String, Object?>{'turn': 'x'}), at: _at),
        isEmpty,
      );
      final ok = mapper
          .map(sessionId: 's', event: _event('turn/start', <String, Object?>{'turn': 2}), at: _at)
          .single as SessionTurnStarted;
      expect(ok.turn, 2);
    });

    test('tool/call argumentsPreview 截断到 1024 + …', () {
      final mapper = AgentHostEventMapper();
      final out = mapper
          .map(
            sessionId: 's',
            event: _event('tool/call', <String, Object?>{
              'turn': 1,
              'step': 1,
              'callId': 'c1',
              'name': 'tool',
              'arguments': List.filled(2000, 'a').join(),
            }),
            at: _at,
          )
          .single as ToolCallStarted;
      expect(out.argumentsPreview.length, AgentHostLimits.maxPreviewChars + 1);
      expect(out.argumentsPreview.endsWith('…'), isTrue);
    });

    test('assistant 多 text 块拼接，超长文本截断到 8192 + …', () {
      final mapper = AgentHostEventMapper();
      final joined = mapper
          .map(
            sessionId: 's',
            event: _event('assistant/message', <String, Object?>{
              'turn': 1,
              'step': 2,
              'message': <String, Object?>{
                'id': 'm1',
                'content': <Object?>[
                  <String, Object?>{'type': 'text', 'text': 'Hello '},
                  <String, Object?>{'type': 'text', 'text': 'World'},
                ],
              },
            }),
            at: _at,
          )
          .single as AssistantMessage;
      expect(joined.text, 'Hello World');

      final truncated = mapper
          .map(
            sessionId: 's',
            event: _event('assistant/message', <String, Object?>{
              'turn': 1,
              'step': 3,
              'message': <String, Object?>{
                'id': 'm2',
                'content': <Object?>[
                  <String, Object?>{'type': 'text', 'text': List.filled(9000, 'b').join()},
                ],
              },
            }),
            at: _at,
          )
          .single as AssistantMessage;
      expect(truncated.text.length, AgentHostLimits.maxDisplayTextChars + 1);
      expect(truncated.text.endsWith('…'), isTrue);
    });

    test('turn/end 其它 kind → unknown + rawKind；error 缺 error 字段时 errorCode/Message 为 null', () {
      final mapper = AgentHostEventMapper();
      final unknown = mapper
          .map(
            sessionId: 's',
            event: _event('turn/end', <String, Object?>{
              'turn': 2,
              'reason': <String, Object?>{'kind': 'max-steps'},
            }),
            at: _at,
          )
          .single as SessionTurnEnded;
      expect(unknown.kind, SessionTurnEndKind.unknown);
      expect(unknown.rawKind, 'max-steps');
      expect(unknown.errorCode, isNull);
      expect(unknown.errorMessage, isNull);

      final errorNoDetail = mapper
          .map(
            sessionId: 's',
            event: _event('turn/end', <String, Object?>{
              'turn': 3,
              'reason': <String, Object?>{'kind': 'error'},
            }),
            at: _at,
          )
          .single as SessionTurnEnded;
      expect(errorNoDetail.kind, SessionTurnEndKind.error);
      expect(errorNoDetail.errorCode, isNull);
      expect(errorNoDetail.errorMessage, isNull);
    });

    test('turn/end errorMessage 截断到 1024 + …', () {
      final mapper = AgentHostEventMapper();
      final ended = mapper
          .map(
            sessionId: 's',
            event: _event('turn/end', <String, Object?>{
              'turn': 1,
              'reason': <String, Object?>{
                'kind': 'error',
                'error': <String, Object?>{
                  'code': 'X',
                  'message': List.filled(3000, 'e').join(),
                },
              },
            }),
            at: _at,
          )
          .single as SessionTurnEnded;
      expect(ended.errorCode, 'X');
      expect(ended.errorMessage!.length, AgentHostLimits.maxPreviewChars + 1);
      expect(ended.errorMessage!.endsWith('…'), isTrue);
    });

    test('tool/result 缺 toolCallId 时回退 source.callId；都缺则畸形', () {
      final mapper = AgentHostEventMapper();
      final viaSource = mapper
          .map(
            sessionId: 's',
            event: _event('tool/result', <String, Object?>{
              'turn': 1,
              'step': 1,
              'message': <String, Object?>{
                'source': <String, Object?>{'kind': 'tool', 'callId': 'call-from-source'},
                'content': <Object?>[
                  <String, Object?>{'type': 'text', 'text': 'done'},
                ],
                'isError': true,
              },
            }),
            at: _at,
          )
          .single as ToolResultReceived;
      expect(viaSource.callId, 'call-from-source');
      expect(viaSource.isError, isTrue);
      expect(viaSource.textPreview, 'done');

      final diagnostics = <String>[];
      final strict = AgentHostEventMapper(onMalformedEvent: diagnostics.add);
      expect(
        strict.map(
          sessionId: 's',
          event: _event('tool/result', <String, Object?>{
            'turn': 1,
            'step': 1,
            'message': <String, Object?>{'content': <Object?>[]},
          }),
          at: _at,
        ),
        isEmpty,
      );
      expect(diagnostics, isNotEmpty);
    });
  });
}
