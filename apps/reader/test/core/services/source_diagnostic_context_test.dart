import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/services/source_diagnostic_context.dart';
import 'package:legado_cross/core/services/source_diagnostic_models.dart';
import 'package:legado_cross/core/services/source_diagnostic_store.dart';

void main() {
  test('run 绑定当前上下文并记录阶段', () {
    final store = SourceDiagnosticStore();
    final context = SourceDiagnosticContext(store: store, sourceRef: 's1', origin: 'user');
    final result = SourceDiagnosticContext.run(context, () {
      expect(SourceDiagnosticContext.current, same(context));
      SourceDiagnosticContext.current!.addRequest(
        const SourceDiagnosticRequest(httpLogId: 7, safeUrl: 'https://a.example.com/…'),
      );
      return SourceDiagnosticContext.current!.recordStage(
        stage: 'search',
        status: SourceDiagnosticStatus.success,
        durationMs: 12,
      );
    });
    expect(result?.id, '${context.traceId}-search-1');
    expect(result?.traceId, context.traceId);
    expect(result?.requests.single.httpLogId, 7);
    expect(store.length, 1);
  });

  test('并发 zone 互不干扰', () async {
    final store = SourceDiagnosticStore();
    final c1 = SourceDiagnosticContext(store: store, sourceRef: 's1');
    final c2 = SourceDiagnosticContext(store: store, sourceRef: 's2');
    final future1 = SourceDiagnosticContext.runAsync(c1, () async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      SourceDiagnosticContext.current!.recordStage(stage: 'toc', status: SourceDiagnosticStatus.success);
      return SourceDiagnosticContext.current!.sourceRef;
    });
    final future2 = SourceDiagnosticContext.runAsync(c2, () async {
      SourceDiagnosticContext.current!.recordStage(stage: 'content', status: SourceDiagnosticStatus.failure);
      return SourceDiagnosticContext.current!.sourceRef;
    });
    expect(await future1, 's1');
    expect(await future2, 's2');
    expect(store.query(sourceRef: 's1').records.single.stage, 'toc');
    expect(store.query(sourceRef: 's2').records.single.stage, 'content');
  });

  test('sourceKey 仅内部：对外 sourceRef 为安全哈希，toJson 不含原始 key', () {
    final store = SourceDiagnosticStore();
    const rawKey = 'https://a.example.com/book/1?token=secret';
    final context = SourceDiagnosticContext(
      store: store,
      sourceKey: rawKey,
      bookSourceUrl: 'https://a.example.com/book/1?token=secret',
      sourceRevision: 3,
    );
    final record = SourceDiagnosticContext.run(
      context,
      () => context.recordStage(
        stage: 'toc',
        status: SourceDiagnosticStatus.success,
      ),
    )!;
    expect(record.sourceKey, rawKey);
    expect(record.sourceRef, SourceDiagnosticSanitizer.safeSourceRef(rawKey));
    expect(record.sourceRef, isNot(rawKey));
    expect(record.sourceRef, isNot(contains('secret')));
    expect(record.bookSourceUrl, 'https://a.example.com/…/…');
    expect(record.sourceRevision, 3);
    expect(record.toJson().containsKey('sourceKey'), isFalse);
    expect(record.toJson().toString(), isNot(contains('secret')));
    // 内部可按精确 key 或安全 ref 查询。
    expect(store.query(sourceRef: rawKey).records.single.id, record.id);
    expect(store.query(sourceRef: record.sourceRef).records.single.id, record.id);
  });

  test('traceId 唯一：连续创建 / 并发同阶段记录不撞 id', () async {
    final store = SourceDiagnosticStore();
    final contexts = <SourceDiagnosticContext>[
      for (var i = 0; i < 20; i++)
        SourceDiagnosticContext(store: store, sourceKey: 's$i'),
    ];
    final traceIds = contexts.map((c) => c.traceId).toSet();
    expect(traceIds, hasLength(20));
    await Future.wait(<Future<void>>[
      for (final context in contexts)
        SourceDiagnosticContext.runAsync(context, () async {
          context.recordStage(
            stage: 'toc',
            status: SourceDiagnosticStatus.success,
          );
        }),
    ]);
    expect(store.length, 20);
    final ids = store.query(limit: 50).records.map((r) => r.id).toSet();
    expect(ids, hasLength(20));
  });
}
