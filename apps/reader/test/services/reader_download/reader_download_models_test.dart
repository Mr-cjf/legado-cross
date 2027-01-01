import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/reader_download/reader_download_models.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1700000000000);

  ReaderDownloadProgress sample({
    ReaderDownloadStatus status = ReaderDownloadStatus.running,
    int total = 4,
    int done = 2,
    int currentIndex = 2,
    int errorCount = 1,
  }) {
    return ReaderDownloadProgress(
      bookId: 'net::book',
      total: total,
      done: done,
      currentIndex: currentIndex,
      errorCount: errorCount,
      status: status,
      updatedAt: now,
    );
  }

  test('状态枚举覆盖七种状态 + 终态判定', () {
    expect(
      ReaderDownloadStatus.values.map((status) => status.name).toList(),
      <String>[
        'idle',
        'running',
        'paused',
        'completed',
        'completedWithErrors',
        'cancelled',
        'failed',
      ],
    );
    expect(ReaderDownloadStatus.running.isActive, isTrue);
    expect(ReaderDownloadStatus.paused.isActive, isFalse);
    expect(ReaderDownloadStatus.completed.isTerminal, isTrue);
    expect(ReaderDownloadStatus.completedWithErrors.isTerminal, isTrue);
    expect(ReaderDownloadStatus.cancelled.isTerminal, isTrue);
    expect(ReaderDownloadStatus.failed.isTerminal, isTrue);
    expect(ReaderDownloadStatus.paused.isTerminal, isFalse);
    expect(ReaderDownloadStatus.running.isTerminal, isFalse);
  });

  test('状态名解析：未知或缺失回退 idle', () {
    expect(
      ReaderDownloadStatus.fromName('paused'),
      ReaderDownloadStatus.paused,
    );
    expect(
      ReaderDownloadStatus.fromName('completedWithErrors'),
      ReaderDownloadStatus.completedWithErrors,
    );
    expect(ReaderDownloadStatus.fromName('不存在的状态'), ReaderDownloadStatus.idle);
    expect(ReaderDownloadStatus.fromName(null), ReaderDownloadStatus.idle);
    expect(ReaderDownloadStatus.fromName(''), ReaderDownloadStatus.idle);
  });

  test('序列化往返：字段完整保留', () {
    final progress = sample();
    final json = progress.toJson();

    expect(json['schemaVersion'], ReaderDownloadProgress.schemaVersion);
    expect(json['bookId'], 'net::book');
    expect(json['status'], 'running');
    expect(json['total'], 4);
    expect(json['done'], 2);
    expect(json['currentIndex'], 2);
    expect(json['errorCount'], 1);
    expect(json['updatedAt'], 1700000000000);

    final decoded = ReaderDownloadProgress.tryFromJson(json);
    expect(decoded, progress);
    expect(decoded!.updatedAt, now);
  });

  test('容错解析：缺 bookId 或非对象返回 null，缺字段用安全默认值', () {
    expect(ReaderDownloadProgress.tryFromJson(null), isNull);
    expect(ReaderDownloadProgress.tryFromJson('不是对象'), isNull);
    expect(ReaderDownloadProgress.tryFromJson(<String, dynamic>{}), isNull);
    expect(
      ReaderDownloadProgress.tryFromJson(<String, dynamic>{'bookId': '  '}),
      isNull,
    );

    final decoded = ReaderDownloadProgress.tryFromJson(<String, dynamic>{
      'bookId': 'b1',
    })!;
    expect(decoded.bookId, 'b1');
    expect(decoded.status, ReaderDownloadStatus.idle);
    expect(decoded.total, 0);
    expect(decoded.done, 0);
    expect(decoded.currentIndex, -1);
    expect(decoded.errorCount, 0);
  });

  test('恢复语义：running 降级为 paused 并清空当前章，其余状态不变', () {
    final running = sample(status: ReaderDownloadStatus.running);
    final restored = running.normalizedForRestore();
    expect(restored.status, ReaderDownloadStatus.paused);
    expect(restored.currentIndex, -1);
    expect(restored.done, running.done);
    expect(restored.total, running.total);
    expect(restored.updatedAt, running.updatedAt);

    for (final status in <ReaderDownloadStatus>[
      ReaderDownloadStatus.idle,
      ReaderDownloadStatus.paused,
      ReaderDownloadStatus.completed,
      ReaderDownloadStatus.completedWithErrors,
      ReaderDownloadStatus.cancelled,
      ReaderDownloadStatus.failed,
    ]) {
      final unchanged = sample(
        status: status,
        currentIndex: 3,
      ).normalizedForRestore();
      expect(unchanged, sample(status: status, currentIndex: 3));
    }
  });

  test('进度比例与百分比', () {
    expect(sample(done: 3, total: 4).fraction, closeTo(0.75, 1e-9));
    expect(sample(done: 3, total: 4).percent, 75);
    expect(sample(done: 0, total: 0).fraction, 0);
    expect(sample(done: 0, total: 0).percent, 0);
    // done 超过 total 时不越界。
    expect(sample(done: 6, total: 4).fraction, 1.0);
    expect(sample(done: 6, total: 4).percent, 100);
  });

  test('copyWith 只覆盖指定字段', () {
    final progress = sample();
    final next = progress.copyWith(
      status: ReaderDownloadStatus.completed,
      done: 4,
      currentIndex: -1,
    );
    expect(next.bookId, progress.bookId);
    expect(next.total, progress.total);
    expect(next.errorCount, progress.errorCount);
    expect(next.updatedAt, progress.updatedAt);
    expect(next.status, ReaderDownloadStatus.completed);
    expect(next.done, 4);
    expect(next.currentIndex, -1);
    expect(next.isRunning, isFalse);
  });
}
