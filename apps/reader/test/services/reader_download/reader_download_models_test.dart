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
    int imagesTotal = 0,
    int imagesDone = 0,
    int imagesFailed = 0,
    int imagesUnpinned = 0,
  }) {
    return ReaderDownloadProgress(
      bookId: 'net::book',
      total: total,
      done: done,
      currentIndex: currentIndex,
      errorCount: errorCount,
      imagesTotal: imagesTotal,
      imagesDone: imagesDone,
      imagesFailed: imagesFailed,
      imagesUnpinned: imagesUnpinned,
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
    expect(json['imagesTotal'], 0);
    expect(json['imagesDone'], 0);
    expect(json['imagesFailed'], 0);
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
    expect(decoded.imagesTotal, 0);
    expect(decoded.imagesDone, 0);
    expect(decoded.imagesFailed, 0);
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

  test('v2 图片进度：序列化往返与容错解析', () {
    expect(ReaderDownloadProgress.schemaVersion, 2);
    final progress = sample(
      status: ReaderDownloadStatus.completedWithErrors,
      imagesTotal: 12,
      imagesDone: 10,
      imagesFailed: 2,
    );
    final json = progress.toJson();
    expect(json['schemaVersion'], 2);
    expect(json['imagesTotal'], 12);
    expect(json['imagesDone'], 10);
    expect(json['imagesFailed'], 2);
    final decoded = ReaderDownloadProgress.tryFromJson(json);
    expect(decoded, progress);
    expect(decoded!.imagesTotal, 12);
    expect(decoded.imagesDone, 10);
    expect(decoded.imagesFailed, 2);

    // 脏值：负数收敛为 0，字符串按默认值 0。
    final dirty = ReaderDownloadProgress.tryFromJson(<String, dynamic>{
      'bookId': 'b1',
      'imagesTotal': -3,
      'imagesDone': '坏值',
      'imagesFailed': 5,
    })!;
    expect(dirty.imagesTotal, 0);
    expect(dirty.imagesDone, 0);
    expect(dirty.imagesFailed, 5);
  });

  test('v1 迁移语义：completed / completedWithErrors 转为 paused，其余不变', () {
    for (final status in <ReaderDownloadStatus>[
      ReaderDownloadStatus.completed,
      ReaderDownloadStatus.completedWithErrors,
    ]) {
      final migrated = sample(status: status, currentIndex: -1)
          .migratedFromV1();
      expect(migrated.status, ReaderDownloadStatus.paused);
      expect(migrated.currentIndex, -1);
      expect(migrated.imagesTotal, 0);
      expect(migrated.imagesDone, 0);
      expect(migrated.imagesFailed, 0);
    }
    for (final status in <ReaderDownloadStatus>[
      ReaderDownloadStatus.idle,
      ReaderDownloadStatus.running,
      ReaderDownloadStatus.paused,
      ReaderDownloadStatus.cancelled,
      ReaderDownloadStatus.failed,
    ]) {
      final same = sample(status: status, currentIndex: 2).migratedFromV1();
      expect(same.status, status);
      expect(same.currentIndex, 2);
    }
  });

  test('imagesUnpinned：序列化往返、容错解析、旧记录缺字段回退 0、copyWith', () {
    final progress = sample(
      status: ReaderDownloadStatus.completedWithErrors,
      imagesTotal: 3,
      imagesDone: 1,
      imagesFailed: 1,
      imagesUnpinned: 1,
    );
    final json = progress.toJson();
    expect(json['schemaVersion'], 2, reason: '新增字段向后兼容，不升版本');
    expect(json['imagesUnpinned'], 1);
    final decoded = ReaderDownloadProgress.tryFromJson(json);
    expect(decoded, progress);
    expect(decoded!.imagesUnpinned, 1);
    expect(decoded.imagesFailed, 1, reason: '坏图与未固定分字段统计');

    // 旧 v2 记录（无 imagesUnpinned 字段）按 0 回退，其余字段照读。
    final old = ReaderDownloadProgress.tryFromJson(<String, dynamic>{
      'bookId': 'b1',
      'imagesFailed': 2,
      'imagesDone': 1,
    })!;
    expect(old.imagesUnpinned, 0);
    expect(old.imagesFailed, 2);
    expect(old.imagesDone, 1);

    // 脏值：负数收敛为 0，字符串按默认值 0。
    expect(
      ReaderDownloadProgress.tryFromJson(<String, dynamic>{
        'bookId': 'b1',
        'imagesUnpinned': -3,
      })!.imagesUnpinned,
      0,
    );
    expect(
      ReaderDownloadProgress.tryFromJson(<String, dynamic>{
        'bookId': 'b1',
        'imagesUnpinned': '坏值',
      })!.imagesUnpinned,
      0,
    );

    // copyWith 保留 / 覆盖 imagesUnpinned。
    expect(progress.copyWith(imagesUnpinned: 2).imagesUnpinned, 2);
    expect(
      progress.copyWith(status: ReaderDownloadStatus.completed).imagesUnpinned,
      1,
    );
  });
}
