import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/source_diagnostic_models.dart';
import 'package:legado_cross/core/services/source_diagnostic_store.dart';

SourceDiagnosticRecord _record(
  String id, {
  String? sourceRef,
  String stage = 'search',
  String? bookSourceUrl,
  SourceDiagnosticStatus status = SourceDiagnosticStatus.success,
  String? reasonCode,
  DateTime? at,
}) =>
    SourceDiagnosticRecord(
      id: id,
      traceId: 't',
      sourceRef: sourceRef,
      bookSourceUrl: bookSourceUrl,
      stage: stage,
      origin: 'user',
      at: at ?? DateTime.utc(2027, 1, 2),
      durationMs: 1,
      parse: SourceDiagnosticParse(reasonCode: reasonCode),
      status: status,
    );

void main() {
  test('record + query 过滤与分页', () {
    final store = SourceDiagnosticStore();
    store.record(_record('1', sourceRef: 's1', stage: 'search'));
    store.record(_record('2', sourceRef: 's1', stage: 'toc', status: SourceDiagnosticStatus.failure, reasonCode: 'empty'));
    store.record(_record('3', sourceRef: 's2', stage: 'content'));
    expect(store.length, 3);
    expect(store.byId('2')?.id, '2');
    final page = store.query(sourceRef: 's1');
    expect(page.records.map((r) => r.id).toList(), ['2', '1']);
    final page2 = store.query(stage: 'toc', outcome: SourceDiagnosticStatus.failure);
    expect(page2.records.map((r) => r.id).toList(), ['2']);
    final limited = store.query(limit: 1);
    expect(limited.records.length, 1);
    expect(limited.nextCursor, '1');
    final next = store.query(limit: 1, cursor: limited.nextCursor);
    expect(next.records.length, 1);
  });

  test('容量淘汰与每源上限', () {
    final store = SourceDiagnosticStore(maxTotal: 3, maxPerSource: 2);
    store.record(_record('a1', sourceRef: 'a'));
    store.record(_record('a2', sourceRef: 'a'));
    store.record(_record('a3', sourceRef: 'a'));
    expect(store.byId('a1'), isNull);
    expect(store.byId('a3')?.id, 'a3');
    store.record(_record('b1', sourceRef: 'b'));
    store.record(_record('b2', sourceRef: 'b'));
    expect(store.length, 3);
    expect(store.byId('a2'), isNull);
  });

  test('聚合按源+阶段', () {
    final store = SourceDiagnosticStore();
    store.record(_record('1', sourceRef: 's1', stage: 'search'));
    store.record(_record('2', sourceRef: 's1', stage: 'search', status: SourceDiagnosticStatus.failure, reasonCode: 'no_match', at: DateTime.utc(2027, 1, 3)));
    store.record(_record('3', sourceRef: 's1', stage: 'toc'));
    final agg = store.aggregate(sourceRef: 's1');
    final search = agg.buckets.firstWhere((b) => b.stage == 'search');
    expect(search.total, 2);
    expect(search.failures, 1);
    expect(search.successes, 1);
    expect(search.lastFailureReasonCode, 'no_match');
    expect(agg.buckets.length, 2);
  });

  test('关闭后不记录', () {
    final store = SourceDiagnosticStore();
    store.enabled = false;
    expect(store.record(_record('1')), isNull);
    expect(store.length, 0);
  });
}
