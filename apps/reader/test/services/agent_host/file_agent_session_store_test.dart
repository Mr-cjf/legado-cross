import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/agent_host_layout.dart';
import 'package:legado_cross/services/agent_host/agent_host_models.dart';
import 'package:legado_cross/services/agent_host/agent_session_store.dart';
import 'package:legado_cross/services/agent_host/file_agent_session_store.dart';

void main() {
  late Directory tempDir;
  late AgentHostLayout layout;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_session_store_');
    layout = AgentHostLayout(tempDir.path);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  FileAgentSessionStore newStore() => FileAgentSessionStore(layout: layout);

  AgentSessionSummary makeSummary(
    String id, {
    DateTime? updatedAt,
    String title = '',
    List<String> draftRefs = const <String>[],
  }) =>
      AgentSessionSummary(
        id: id,
        title: title,
        createdAt: DateTime.utc(2026, 1, 1),
        updatedAt: updatedAt ?? DateTime.utc(2026, 1, 1),
        runtimeVersion: '0.0.1',
        model: 'deepseek-v4-flash',
        contextState: AgentSessionContextState.active,
        draftRefs: draftRefs,
        lastStatus: AgentSessionLastStatus.idle,
      );

  AgentSessionEventDraft makeDraft(
    String sessionId, {
    String text = 'hello',
  }) =>
      AgentSessionEventDraft(
        sessionId: sessionId,
        type: AgentSessionEventType.userMessage,
        payload: <String, Object?>{'text': text},
        at: DateTime.utc(2026, 1, 2),
      );

  String eventLine(int seq, {String sessionId = 'session-a'}) =>
      '${jsonEncode(AgentSessionEventRecord(
        seq: seq,
        at: DateTime.utc(2026, 1, 2),
        sessionId: sessionId,
        type: AgentSessionEventType.userMessage,
        payload: <String, Object?>{'text': 'line-$seq'},
      ).toJson())}\n';

  Future<File> eventsFile(String sessionId) async {
    final file = File(layout.sessionEventsFile(sessionId));
    await file.parent.create(recursive: true);
    return file;
  }

  test('索引缺失时 listSessions 返回空列表', () async {
    final store = newStore();
    expect(await store.listSessions(), isEmpty);
    expect(await store.findSession('session-abc'), isNull);
    expect(await store.readEvents('session-abc'), isEmpty);
    await store.close();
  });

  test('createSession 写入索引，重复 id 抛 AgentStoreException', () async {
    final store = newStore();
    final created = await store.createSession(makeSummary('session-a'));
    expect(created.id, 'session-a');

    final found = await store.findSession('session-a');
    expect(found, isNotNull);
    expect(found!.id, 'session-a');

    Object? error;
    try {
      await store.createSession(makeSummary('session-a'));
    } catch (caught) {
      error = caught;
    }
    expect(error, isA<AgentStoreException>());

    // 索引文件带 schemaVersion。
    final raw = jsonDecode(
      await File(layout.sessionIndexFile).readAsString(),
    ) as Map;
    expect(raw['schemaVersion'], 1);
    await store.close();
  });

  test('updateSession 写回且不影响其他会话，不存在抛错', () async {
    final store = newStore();
    await store.createSession(makeSummary('session-a'));
    await store.createSession(makeSummary('session-b'));

    final updated = await store.updateSession(
      'session-a',
      (current) => current.copyWith(
        title: 'renamed',
        updatedAt: DateTime.utc(2026, 3, 3),
      ),
    );
    expect(updated.title, 'renamed');
    expect((await store.findSession('session-a'))!.title, 'renamed');
    expect((await store.findSession('session-b'))!.title, '');

    Object? error;
    try {
      await store.updateSession(
        'session-missing',
        (current) => current,
      );
    } catch (caught) {
      error = caught;
    }
    expect(error, isA<AgentStoreException>());
    await store.close();
  });

  test('listSessions 按 updatedAt 降序返回深拷贝', () async {
    final store = newStore();
    await store.createSession(
      makeSummary('session-a', updatedAt: DateTime.utc(2026, 1, 1)),
    );
    await store.createSession(
      makeSummary('session-b', updatedAt: DateTime.utc(2026, 3, 3)),
    );
    await store.createSession(
      makeSummary('session-c', updatedAt: DateTime.utc(2026, 2, 2)),
    );

    final sessions = await store.listSessions();
    expect(
      sessions.map((session) => session.id),
      <String>['session-b', 'session-c', 'session-a'],
    );

    // 修改返回列表不影响内部状态。
    sessions.first.draftRefs.add('dirty');
    final again = await store.listSessions();
    expect(again.first.draftRefs, isEmpty);
    await store.close();
  });

  test('appendDraft 分配 seq 1,2,3，重启后继续编号', () async {
    final store = newStore();
    final first = await store.appendDraft(makeDraft('session-a'));
    final second = await store.appendDraft(makeDraft('session-a'));
    final third = await store.appendDraft(makeDraft('session-a'));
    expect(<int>[first.seq, second.seq, third.seq], <int>[1, 2, 3]);
    expect(first.at, DateTime.utc(2026, 1, 2));
    expect(first.type, AgentSessionEventType.userMessage);
    await store.close();

    final reopened = newStore();
    final fourth = await reopened.appendDraft(makeDraft('session-a'));
    expect(fourth.seq, 4);
    final events = await reopened.readEvents('session-a');
    expect(events.map((event) => event.seq), <int>[1, 2, 3, 4]);
    await reopened.close();
  });

  test('appendHostEvent 可映射事件写入、不可映射事件跳过', () async {
    final store = newStore();
    final written = await store.appendHostEvent(
      SessionTurnStarted(
        at: DateTime.utc(2026, 1, 2),
        sessionId: 'session-a',
        turn: 1,
      ),
    );
    expect(written, hasLength(1));
    expect(written.single.type, AgentSessionEventType.turnStarted);

    final skipped = await store.appendHostEvent(
      AgentHostExited(at: DateTime.utc(2026, 1, 3), expected: true),
    );
    expect(skipped, isEmpty);

    final events = await store.readEvents('session-a');
    expect(events, hasLength(1));
    await store.close();
  });

  test('readEvents 支持 afterSeq / limit / 升序', () async {
    final store = newStore();
    for (var index = 0; index < 3; index++) {
      await store.appendDraft(makeDraft('session-a', text: 'message-$index'));
    }

    final all = await store.readEvents('session-a');
    expect(all.map((event) => event.seq), <int>[1, 2, 3]);

    final afterSeq = await store.readEvents('session-a', afterSeq: 1);
    expect(afterSeq.map((event) => event.seq), <int>[2, 3]);

    final limited = await store.readEvents('session-a', limit: 2);
    expect(limited.map((event) => event.seq), <int>[1, 2]);

    final both = await store.readEvents('session-a', afterSeq: 1, limit: 1);
    expect(both.map((event) => event.seq), <int>[2]);

    // 空行忽略继续；非法 id 抛错。
    await store.appendDraft(makeDraft('session-b'));
    await store.close();

    final file = File(layout.sessionEventsFile('session-b'));
    final existing = await file.readAsString();
    await file.writeAsString('\n$existing\n');
    final reopened = newStore();
    expect(await reopened.readEvents('session-b'), hasLength(1));

    Object? error;
    try {
      await reopened.readEvents('../evil');
    } catch (caught) {
      error = caught;
    }
    expect(error, isA<AgentStoreException>());
    await reopened.close();
  });

  test('中间坏行：读取停在坏行前，追加时截断坏尾后续号', () async {
    final file = await eventsFile('session-a');
    await file.writeAsString('${eventLine(1)}oops-not-json\n${eventLine(3)}');

    final store = newStore();
    final events = await store.readEvents('session-a');
    expect(events.map((event) => event.seq), <int>[1]);

    final appended = await store.appendDraft(makeDraft('session-a'));
    expect(appended.seq, 2);

    final afterAppend = await store.readEvents('session-a');
    expect(afterAppend.map((event) => event.seq), <int>[1, 2]);

    final lines = (await file.readAsString())
        .split('\n')
        .where((line) => line.isNotEmpty)
        .toList();
    expect(lines, hasLength(2));
    for (final line in lines) {
      expect(() => jsonDecode(line), returnsNormally);
    }
    await store.close();
  });

  test('尾部半行：读取停在前一条，追加前截断半行', () async {
    final file = await eventsFile('session-a');
    await file.writeAsString('${eventLine(1)}{"seq":2,"at":');

    final store = newStore();
    final events = await store.readEvents('session-a');
    expect(events.map((event) => event.seq), <int>[1]);

    final appended = await store.appendDraft(makeDraft('session-a'));
    expect(appended.seq, 2);

    final afterAppend = await store.readEvents('session-a');
    expect(afterAppend.map((event) => event.seq), <int>[1, 2]);
    await store.close();
  });

  test('坏 UTF-8 行视为损坏边界', () async {
    final file = await eventsFile('session-a');
    final bytes = <int>[
      ...utf8.encode(eventLine(1)),
      0xC3,
      0x28,
      0x0A,
      ...utf8.encode(eventLine(3)),
    ];
    await file.writeAsBytes(bytes, flush: true);

    final store = newStore();
    final events = await store.readEvents('session-a');
    expect(events.map((event) => event.seq), <int>[1]);
    await store.close();
  });

  test('appendDraft 拒绝非法 session id', () async {
    final store = newStore();
    Object? error;
    try {
      await store.appendDraft(makeDraft('../evil'));
    } catch (caught) {
      error = caught;
    }
    expect(error, isA<AgentStoreException>());
    await store.close();
  });

  test('20 次并发 append 后 seq 连续且唯一', () async {
    final store = newStore();
    await Future.wait<List<AgentSessionEventRecord>>(<Future<List<AgentSessionEventRecord>>>[
      for (var index = 0; index < 20; index++)
        store.appendHostEvent(
          SessionTurnStarted(
            at: DateTime.utc(2026, 1, 2),
            sessionId: 'session-a',
            turn: index,
          ),
        ),
    ]);

    final events = await store.readEvents('session-a');
    final sequences = events.map((event) => event.seq).toList();
    expect(sequences, List<int>.generate(20, (index) => index + 1));
    expect(sequences.toSet(), hasLength(20));
    await store.close();
  });

  test('索引损坏抛 AgentStoreException', () async {
    final indexFile = File(layout.sessionIndexFile);
    await indexFile.parent.create(recursive: true);
    await indexFile.writeAsString('not-json', flush: true);

    final store = newStore();
    Object? listError;
    try {
      await store.listSessions();
    } catch (caught) {
      listError = caught;
    }
    expect(listError, isA<AgentStoreException>());

    Object? createError;
    try {
      await store.createSession(makeSummary('session-a'));
    } catch (caught) {
      createError = caught;
    }
    expect(createError, isA<AgentStoreException>());
    await store.close();
  });

  test('close 幂等且关闭后调用抛 hostClosed', () async {
    final store = newStore();
    await store.createSession(makeSummary('session-a'));
    await store.close();
    await store.close();

    Matcher closedMatcher = isA<AgentHostException>().having(
      (error) => error.code,
      'code',
      AgentHostErrorCode.hostClosed,
    );
    await expectLater(store.listSessions(), throwsA(closedMatcher));
    await expectLater(
      store.appendDraft(makeDraft('session-a')),
      throwsA(closedMatcher),
    );
    await expectLater(
      store.readEvents('session-a'),
      throwsA(closedMatcher),
    );
  });
}
