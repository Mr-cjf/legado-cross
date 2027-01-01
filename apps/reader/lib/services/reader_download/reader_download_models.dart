/// 整本下载的状态与进度模型：纯 Dart 类型 + JSON 友好序列化，便于持久化与测试。
library;

import '../../features/reader/data/reader_models.dart'
    show jsonInt, jsonMap, jsonString;

/// 整本下载任务状态。
enum ReaderDownloadStatus {
  /// 尚未开始（默认值，也用于无法识别的持久化状态）。
  idle,

  /// 正在逐章下载。
  running,

  /// 已暂停：当前章抓取完成后不再继续，可由下载管理器继续。
  paused,

  /// 目录全部章节已缓存（补齐之后不再有未缓存章节；此前的失败章节如果已经
  /// 重试补齐，同样记为 completed，见 [errorCount] 的累计语义）。
  completed,

  /// 已跑完全部章节，目录中仍有未缓存章节且累计过失败（已缓存章节保留，
  /// 可再次开始 / 继续补齐；补齐后转为 [completed]）。
  completedWithErrors,

  /// 用户取消：停止调度，已缓存章节保留。
  cancelled,

  /// 任务无法继续（如目录加载失败），已缓存章节保留。
  failed;

  /// 按持久化名称解析；缺失或未知值回退 [ReaderDownloadStatus.idle]。
  static ReaderDownloadStatus fromName(String? name) {
    final trimmed = (name ?? '').trim();
    for (final status in values) {
      if (status.name == trimmed) return status;
    }
    return ReaderDownloadStatus.idle;
  }

  /// 是否为终态（不会再有进度推进）。
  bool get isTerminal =>
      this == completed ||
      this == completedWithErrors ||
      this == cancelled ||
      this == failed;

  /// 是否正在下载（与章节预加载互斥的判定依据）。
  bool get isActive => this == running;
}

/// 单本书的整本下载进度快照（不可变）。
class ReaderDownloadProgress {
  const ReaderDownloadProgress({
    required this.bookId,
    this.total = 0,
    this.done = 0,
    this.currentIndex = -1,
    this.errorCount = 0,
    this.status = ReaderDownloadStatus.idle,
    required this.updatedAt,
  });

  /// 持久化数据自带的格式版本。
  static const int schemaVersion = 1;

  /// 书籍 id（与书架条目、章节缓存主键一致）。
  final String bookId;

  /// 目录总章数（加载目录后的章节数量）。
  final int total;

  /// 已缓存章节数（章节缓存索引中位于目录范围内的章节数）。
  final int done;

  /// 正在处理的章节序号；空闲或终态时为 -1。
  final int currentIndex;

  /// 累计失败章节次数（抓取异常、空章未写入缓存等，只增不减）；任务级失败
  /// （如目录加载失败）不计入，由 [status] 的 failed 体现。
  ///
  /// 只增不减：失败章节被重试补齐后计数不清零，因此**不能**用它判定终态，
  /// 终态由 [status] 体现（全部章节已缓存即 [completed]）。
  final int errorCount;

  final ReaderDownloadStatus status;

  /// 最近一次进度变化时间。
  final DateTime updatedAt;

  /// 进度比例 0..1（总章数未知时为 0）。
  double get fraction {
    if (total <= 0) return 0;
    return (done / total).clamp(0.0, 1.0).toDouble();
  }

  /// 整数百分比 0..100。
  int get percent => (fraction * 100).round();

  /// 是否正在下载。
  bool get isRunning => status.isActive;

  /// 是否处于可继续的暂停态。
  bool get isPaused => status == ReaderDownloadStatus.paused;

  /// 恢复语义：上次进程退出时仍在运行的下载降级为暂停，等待用户继续，
  /// 避免启动后自动联网抓取。
  ReaderDownloadProgress normalizedForRestore() {
    if (status != ReaderDownloadStatus.running) return this;
    return copyWith(status: ReaderDownloadStatus.paused, currentIndex: -1);
  }

  ReaderDownloadProgress copyWith({
    int? total,
    int? done,
    int? currentIndex,
    int? errorCount,
    ReaderDownloadStatus? status,
    DateTime? updatedAt,
  }) {
    return ReaderDownloadProgress(
      bookId: bookId,
      total: total ?? this.total,
      done: done ?? this.done,
      currentIndex: currentIndex ?? this.currentIndex,
      errorCount: errorCount ?? this.errorCount,
      status: status ?? this.status,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'schemaVersion': schemaVersion,
      'bookId': bookId,
      'status': status.name,
      'total': total,
      'done': done,
      'currentIndex': currentIndex,
      'errorCount': errorCount,
      'updatedAt': updatedAt.millisecondsSinceEpoch,
    };
  }

  /// 容错解析：缺失 bookId 或结构不是对象时返回 null，其余字段按安全默认值
  /// 读取（未知状态回退 [ReaderDownloadStatus.idle]）。
  static ReaderDownloadProgress? tryFromJson(Object? raw) {
    final map = jsonMap(raw);
    if (map == null) return null;
    final bookId = jsonString(map['bookId']).trim();
    if (bookId.isEmpty) return null;
    final updatedAtMs = jsonInt(map['updatedAt'], fallback: 0);
    return ReaderDownloadProgress(
      bookId: bookId,
      status: ReaderDownloadStatus.fromName(jsonString(map['status'])),
      total: jsonInt(map['total'], fallback: 0).clamp(0, 1 << 30),
      done: jsonInt(map['done'], fallback: 0).clamp(0, 1 << 30),
      currentIndex: jsonInt(
        map['currentIndex'],
        fallback: -1,
      ).clamp(-1, 1 << 30),
      errorCount: jsonInt(map['errorCount'], fallback: 0).clamp(0, 1 << 30),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedAtMs),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ReaderDownloadProgress &&
      other.bookId == bookId &&
      other.total == total &&
      other.done == done &&
      other.currentIndex == currentIndex &&
      other.errorCount == errorCount &&
      other.status == status &&
      other.updatedAt.millisecondsSinceEpoch ==
          updatedAt.millisecondsSinceEpoch;

  @override
  int get hashCode => Object.hash(
    bookId,
    total,
    done,
    currentIndex,
    errorCount,
    status,
    updatedAt.millisecondsSinceEpoch,
  );

  @override
  String toString() =>
      'ReaderDownloadProgress(bookId: $bookId, status: ${status.name}, '
      'done: $done/$total, currentIndex: $currentIndex, '
      'errorCount: $errorCount)';
}
