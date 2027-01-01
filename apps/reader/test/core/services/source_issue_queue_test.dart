import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/source_issue_queue.dart';

void main() {
  group('PendingSourceIssue 序列化', () {
    test('toJson/fromJson 全字段往返', () {
      final full = PendingSourceIssue(
        id: 'source-issue-1',
        diagnosticId: 'diag-1',
        sourceRef: 'source-a',
        bookSourceUrl: 'https://example.com/source.json',
        stage: 'content',
        url: 'https://example.com/chapter/1',
        title: '示例书源',
        note: '正文为空',
        createdAt: DateTime.utc(2027, 1, 2, 8, 0),
        expiresAt: DateTime.utc(2027, 1, 2, 8, 30),
        status: PendingSourceIssueStatus.claimed,
      );
      final json = jsonDecode(jsonEncode(full.toJson())) as Map<String, Object?>;
      expect(json['status'], 'claimed');
      expect(json['createdAt'], '2027-01-02T08:00:00.000Z');
      expect(json['expiresAt'], '2027-01-02T08:30:00.000Z');

      final decoded = PendingSourceIssue.fromJson(json);
      expect(decoded.id, full.id);
      expect(decoded.diagnosticId, full.diagnosticId);
      expect(decoded.sourceRef, full.sourceRef);
      expect(decoded.bookSourceUrl, full.bookSourceUrl);
      expect(decoded.stage, full.stage);
      expect(decoded.url, full.url);
      expect(decoded.title, full.title);
      expect(decoded.note, full.note);
      expect(decoded.createdAt, full.createdAt);
      expect(decoded.expiresAt, full.expiresAt);
      expect(decoded.status, PendingSourceIssueStatus.claimed);
      expect(decoded.toJson(), full.toJson());
    });

    test('可选字段为 null 时省略并默认 pending', () {
      final minimal = PendingSourceIssue(
        id: 'id-1',
        diagnosticId: 'diag-1',
        stage: 'search',
        createdAt: DateTime.utc(2027, 1, 2),
        expiresAt: DateTime.utc(2027, 1, 2, 0, 30),
      );
      final map = minimal.toJson();
      expect(map.containsKey('sourceRef'), isFalse);
      expect(map.containsKey('bookSourceUrl'), isFalse);
      expect(map.containsKey('url'), isFalse);
      expect(map.containsKey('title'), isFalse);
      expect(map.containsKey('note'), isFalse);
      expect(map['status'], 'pending');

      final decoded = PendingSourceIssue.fromJson(map);
      expect(decoded.sourceRef, isNull);
      expect(decoded.bookSourceUrl, isNull);
      expect(decoded.url, isNull);
      expect(decoded.title, isNull);
      expect(decoded.note, isNull);
      expect(decoded.status, PendingSourceIssueStatus.pending);
      expect(decoded.toJson(), map);
    });

    test('fromJson 严格校验：缺失/非法字段抛 FormatException', () {
      final valid = <String, Object?>{
        'id': 'id-1',
        'diagnosticId': 'diag-1',
        'stage': 'search',
        'createdAt': '2027-01-02T00:00:00.000Z',
        'expiresAt': '2027-01-02T00:30:00.000Z',
      };
      expect(
        PendingSourceIssue.fromJson(valid).status,
        PendingSourceIssueStatus.pending,
      );
      expect(
        () => PendingSourceIssue.fromJson(<String, Object?>{
          ...valid,
          'status': 'done',
        }),
        throwsFormatException,
      );
      expect(
        () => PendingSourceIssue.fromJson(<String, Object?>{...valid}..remove('id')),
        throwsFormatException,
      );
      expect(
        () => PendingSourceIssue.fromJson(<String, Object?>{
          ...valid,
          'createdAt': 'not-a-date',
        }),
        throwsFormatException,
      );
      expect(
        () => PendingSourceIssue.fromJson(<String, Object?>{
          ...valid,
          'title': 42,
        }),
        throwsFormatException,
      );
    });
  });

  group('SourceIssueQueue.submit 与 list', () {
    test('submit 生成待办，list 返回 pending 摘要（旧→新）并支持 limit', () {
      var now = DateTime.utc(2027, 1, 2, 8, 0);
      final queue = SourceIssueQueue(clock: () => now);
      final first = queue.submit(
        diagnosticId: 'diag-1',
        sourceRef: ' source-a ',
        bookSourceUrl: 'https://example.com/source.json',
        stage: 'search',
        url: 'https://example.com/search?q=1',
        title: '示例书源',
        note: '搜索无结果',
      );
      expect(first.status, PendingSourceIssueStatus.pending);
      expect(first.createdAt, DateTime.utc(2027, 1, 2, 8, 0));
      expect(first.expiresAt, DateTime.utc(2027, 1, 2, 8, 30));
      expect(first.diagnosticId, 'diag-1');
      expect(first.sourceRef, 'source-a');
      expect(first.bookSourceUrl, 'https://example.com/source.json');
      expect(first.stage, 'search');
      expect(first.url, 'https://example.com/search?q=1');
      expect(first.title, '示例书源');
      expect(first.note, '搜索无结果');
      expect(first.id, isNotEmpty);

      now = now.add(const Duration(minutes: 1));
      final second = queue.submit(diagnosticId: 'diag-2', stage: 'toc');
      expect(second.id, isNot(first.id));
      expect(second.title, isNull);
      expect(second.note, isNull);

      final all = queue.list();
      expect(all.map((i) => i.diagnosticId).toList(), ['diag-1', 'diag-2']);
      expect(
        queue.list(limit: 1).map((i) => i.diagnosticId).toList(),
        ['diag-1'],
      );
      expect(queue.list(limit: 0), isEmpty);
      expect(queue.list(limit: -1), isEmpty);
      expect(queue.list(limit: 5).length, 2);
      expect(() => all.add(first), throwsUnsupportedError);
    });

    test('submit 校验必填参数：空 diagnosticId / stage 抛 ArgumentError', () {
      final queue = SourceIssueQueue(clock: () => DateTime.utc(2027, 1, 2));
      expect(
        () => queue.submit(diagnosticId: '   ', stage: 'search'),
        throwsArgumentError,
      );
      expect(
        () => queue.submit(diagnosticId: 'diag-1', stage: '  '),
        throwsArgumentError,
      );
      expect(queue.length, 0);
      expect(() => SourceIssueQueue(maxPending: 0), throwsArgumentError);
      expect(
        () => SourceIssueQueue(expiry: Duration.zero),
        throwsArgumentError,
      );
    });

    test('队列上限 maxPending=20：满时丢弃最旧条目', () {
      var now = DateTime.utc(2027, 1, 2);
      final queue = SourceIssueQueue(clock: () => now);
      for (var i = 0; i < 25; i++) {
        now = now.add(const Duration(seconds: 1));
        queue.submit(diagnosticId: 'diag-$i', stage: 'search');
      }
      expect(queue.length, 20);
      final ids = queue.list().map((i) => i.diagnosticId).toList();
      expect(ids, [for (var i = 5; i < 25; i++) 'diag-$i']);
    });

    test('可注入 clock 与自定义上限/过期时间；已认领条目占用名额并被淘汰', () {
      var now = DateTime.utc(2027, 1, 2, 8, 0);
      final queue = SourceIssueQueue(
        clock: () => now,
        maxPending: 3,
        expiry: const Duration(minutes: 5),
      );
      final a = queue.submit(diagnosticId: 'a', stage: 'search');
      now = now.add(const Duration(seconds: 1));
      queue.submit(diagnosticId: 'b', stage: 'search');
      now = now.add(const Duration(seconds: 1));
      queue.submit(diagnosticId: 'c', stage: 'search');
      expect(queue.length, 3);
      expect(
        queue.claim(a.id).status,
        PendingSourceIssueStatus.claimed,
      );
      now = now.add(const Duration(seconds: 1));
      queue.submit(diagnosticId: 'd', stage: 'search');
      expect(queue.length, 3);
      expect(queue.list().map((i) => i.diagnosticId).toList(), ['b', 'c', 'd']);
      expect(
        () => queue.claim(a.id),
        throwsA(
          isA<SourceIssueQueueException>().having(
            (e) => e.reason,
            'reason',
            SourceIssueQueueError.notFound,
          ),
        ),
      );
      now = now.add(const Duration(minutes: 5));
      expect(queue.list(), isEmpty);
      expect(queue.length, 0);
    });
  });

  group('SourceIssueQueue 过期清理', () {
    test('30 分钟过期：list 先清理过期条目，到达 expiresAt 即过期', () {
      var now = DateTime.utc(2027, 1, 2, 8, 0);
      final queue = SourceIssueQueue(clock: () => now);
      queue.submit(diagnosticId: 'diag-old', stage: 'search');
      now = now.add(const Duration(minutes: 20));
      queue.submit(diagnosticId: 'diag-new', stage: 'toc');

      expect(queue.list().length, 2);
      expect(queue.purgeExpired(), 0);

      // diag-old 于 8:30 到期，恰好到期即视为过期。
      now = DateTime.utc(2027, 1, 2, 8, 30);
      expect(queue.list().map((i) => i.diagnosticId).toList(), ['diag-new']);
      expect(queue.length, 1);
      expect(queue.purgeExpired(), 0);

      // diag-new 于 8:50 到期。
      now = DateTime.utc(2027, 1, 2, 8, 50);
      expect(queue.list(), isEmpty);
      expect(queue.length, 0);
    });

    test('purgeExpired 返回清理条数，并同时清理已认领的过期条目', () {
      var now = DateTime.utc(2027, 1, 2, 8, 0);
      final queue = SourceIssueQueue(clock: () => now);
      final a = queue.submit(diagnosticId: 'a', stage: 'search');
      queue.submit(diagnosticId: 'b', stage: 'search');
      queue.claim(a.id);

      now = now.add(const Duration(minutes: 29, seconds: 59));
      expect(queue.purgeExpired(), 0);
      expect(queue.length, 2);

      now = now.add(const Duration(seconds: 1));
      expect(queue.purgeExpired(), 2);
      expect(queue.length, 0);
      expect(
        () => queue.claim(a.id),
        throwsA(
          isA<SourceIssueQueueException>().having(
            (e) => e.reason,
            'reason',
            SourceIssueQueueError.notFound,
          ),
        ),
      );
    });
  });

  group('SourceIssueQueue 去重', () {
    test('相同 diagnosticId 未过期时返回已有项；过期后可重新提交', () {
      var now = DateTime.utc(2027, 1, 2, 8, 0);
      final queue = SourceIssueQueue(clock: () => now);
      final first = queue.submit(
        diagnosticId: 'diag-1',
        stage: 'search',
        title: '第一次',
      );
      now = now.add(const Duration(minutes: 5));
      final dup = queue.submit(
        diagnosticId: 'diag-1',
        stage: 'toc',
        title: '第二次',
      );
      expect(identical(dup, first), isTrue);
      expect(dup.id, first.id);
      expect(dup.stage, 'search');
      expect(dup.title, '第一次');
      expect(dup.expiresAt, first.expiresAt);
      expect(queue.length, 1);
      expect(queue.list().length, 1);

      // 已认领但未过期：仍视为已存在，返回已认领条目。
      queue.claim(first.id);
      final dupAfterClaim = queue.submit(diagnosticId: 'diag-1', stage: 'search');
      expect(dupAfterClaim.id, first.id);
      expect(dupAfterClaim.status, PendingSourceIssueStatus.claimed);
      expect(queue.length, 1);
      expect(queue.list(), isEmpty);

      // 过期后可重新提交（新条目、新过期时间）。
      now = now.add(const Duration(minutes: 30));
      final again = queue.submit(diagnosticId: 'diag-1', stage: 'search');
      expect(again.id, isNot(first.id));
      expect(again.status, PendingSourceIssueStatus.pending);
      expect(again.createdAt, now);
      expect(again.expiresAt, now.add(const Duration(minutes: 30)));
      expect(queue.list().map((i) => i.id).toList(), [again.id]);
    });

    test('去重不占用额外名额', () {
      var now = DateTime.utc(2027, 1, 2, 8, 0);
      final queue = SourceIssueQueue(clock: () => now, maxPending: 2);
      final first = queue.submit(diagnosticId: 'diag-1', stage: 'search');
      for (var i = 0; i < 5; i++) {
        now = now.add(const Duration(seconds: 1));
        expect(queue.submit(diagnosticId: 'diag-1', stage: 'search').id, first.id);
      }
      expect(queue.length, 1);
    });
  });

  group('SourceIssueQueue.claim', () {
    test('claim 原子认领：pending → claimed，重复认领抛 alreadyClaimed', () {
      final queue = SourceIssueQueue(clock: () => DateTime.utc(2027, 1, 2, 8, 0));
      final issue = queue.submit(
        diagnosticId: 'diag-1',
        sourceRef: 'source-a',
        stage: 'search',
        title: '示例书源',
      );
      final claimed = queue.claim(issue.id);
      expect(claimed.status, PendingSourceIssueStatus.claimed);
      expect(claimed.id, issue.id);
      expect(claimed.diagnosticId, issue.diagnosticId);
      expect(claimed.sourceRef, issue.sourceRef);
      expect(claimed.stage, issue.stage);
      expect(claimed.createdAt, issue.createdAt);
      expect(claimed.expiresAt, issue.expiresAt);
      expect(queue.list(), isEmpty);
      expect(queue.length, 1);
      expect(
        () => queue.claim(issue.id),
        throwsA(
          isA<SourceIssueQueueException>()
              .having(
                (e) => e.reason,
                'reason',
                SourceIssueQueueError.alreadyClaimed,
              )
              .having((e) => e.issueId, 'issueId', issue.id),
        ),
      );
    });

    test('claim 不存在抛 notFound；过期抛 expired 并移除条目', () {
      var now = DateTime.utc(2027, 1, 2, 8, 0);
      final queue = SourceIssueQueue(clock: () => now);
      expect(
        () => queue.claim('missing-id'),
        throwsA(
          isA<SourceIssueQueueException>()
              .having((e) => e.reason, 'reason', SourceIssueQueueError.notFound)
              .having((e) => e.issueId, 'issueId', 'missing-id'),
        ),
      );

      final issue = queue.submit(diagnosticId: 'diag-1', stage: 'search');
      now = now.add(const Duration(minutes: 30));
      expect(
        () => queue.claim(issue.id),
        throwsA(
          isA<SourceIssueQueueException>()
              .having((e) => e.reason, 'reason', SourceIssueQueueError.expired)
              .having((e) => e.issueId, 'issueId', issue.id),
        ),
      );
      expect(queue.length, 0);
      expect(
        () => queue.claim(issue.id),
        throwsA(
          isA<SourceIssueQueueException>().having(
            (e) => e.reason,
            'reason',
            SourceIssueQueueError.notFound,
          ),
        ),
      );
    });

    test('并发 claim 只有一个调用成功，其余抛 alreadyClaimed', () async {
      final queue = SourceIssueQueue(clock: () => DateTime.utc(2027, 1, 2, 8, 0));
      final issue = queue.submit(diagnosticId: 'diag-1', stage: 'search');
      final outcomes = await Future.wait(<Future<Object>>[
        for (var i = 0; i < 8; i++)
          Future<Object>(() {
            try {
              return queue.claim(issue.id);
            } on SourceIssueQueueException catch (error) {
              return error;
            }
          }),
      ]);
      final claimed = outcomes.whereType<PendingSourceIssue>().toList();
      final errors = outcomes.whereType<SourceIssueQueueException>().toList();
      expect(claimed, hasLength(1));
      expect(claimed.single.status, PendingSourceIssueStatus.claimed);
      expect(errors, hasLength(7));
      expect(
        errors.every((e) => e.reason == SourceIssueQueueError.alreadyClaimed),
        isTrue,
      );
      expect(queue.length, 1);
      expect(queue.list(), isEmpty);
    });
  });
}
