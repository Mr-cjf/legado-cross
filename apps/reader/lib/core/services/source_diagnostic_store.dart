import 'source_diagnostic_models.dart';

/// 书源使用期诊断的全局内存存储（环形、按源限量、可查询与聚合）。
class SourceDiagnosticStore {
  SourceDiagnosticStore({
    this.maxTotal = 500,
    this.maxPerSource = 50,
  });

  static const int maxQueryLimit = 50;
  static const int defaultQueryLimit = 20;

  final int maxTotal;
  final int maxPerSource;

  final List<SourceDiagnosticRecord> _records = <SourceDiagnosticRecord>[];
  bool enabled = true;

  int get length => _records.length;

  /// 记录一条诊断（已脱敏/截断；未启用时不记录并返回 null）。
  SourceDiagnosticRecord? record(SourceDiagnosticRecord record) {
    if (!enabled) return null;
    final fitted = SourceDiagnosticSanitizer.fitToLimit(record);
    _records.add(fitted);
    _evict();
    return fitted;
  }

  SourceDiagnosticRecord? byId(String id) {
    for (final record in _records.reversed) {
      if (record.id == id) return record;
    }
    return null;
  }

  /// 查询（最新优先）。
  SourceDiagnosticPage query({
    String? sourceRef,
    String? url,
    String? stage,
    DateTime? since,
    SourceDiagnosticStatus? outcome,
    int limit = defaultQueryLimit,
    String? cursor,
  }) {
    final capped = limit <= 0
        ? defaultQueryLimit
        : (limit > maxQueryLimit ? maxQueryLimit : limit);
    final stageNorm =
        stage == null || stage.isEmpty ? null : SourceDiagnosticStages.normalize(stage);
    final urlSafe =
        url == null || url.isEmpty ? null : SourceDiagnosticSanitizer.safeUrl(url);
    final start = cursor == null ? 0 : int.tryParse(cursor) ?? 0;
    final matched = <SourceDiagnosticRecord>[];
    for (var i = _records.length - 1; i >= 0; i--) {
      final record = _records[i];
      if (sourceRef != null &&
          sourceRef.isNotEmpty &&
          record.sourceRef != sourceRef &&
          record.sourceKey != sourceRef &&
          record.bookSourceUrl != sourceRef) {
        continue;
      }
      if (urlSafe != null &&
          urlSafe.isNotEmpty &&
          record.bookSourceUrl != urlSafe &&
          !record.requests.any((r) => r.safeUrl == urlSafe)) {
        continue;
      }
      if (stageNorm != null && record.stage != stageNorm) continue;
      if (since != null && record.at.isBefore(since)) continue;
      if (outcome != null && record.status != outcome) continue;
      matched.add(record);
    }
    final pageRecords = matched.skip(start).take(capped).toList(growable: false);
    final nextIndex = start + pageRecords.length;
    return SourceDiagnosticPage(
      records: pageRecords,
      nextCursor: nextIndex < matched.length ? nextIndex.toString() : null,
    );
  }

  /// 按源与阶段聚合统计。
  SourceDiagnosticAggregation aggregate({String? sourceRef}) {
    final buckets = <String, _MutableBucket>{};
    for (final record in _records) {
      if (sourceRef != null &&
          sourceRef.isNotEmpty &&
          record.sourceRef != sourceRef &&
          record.sourceKey != sourceRef &&
          record.bookSourceUrl != sourceRef) {
        continue;
      }
      final key = record.sourceRef ?? record.bookSourceUrl ?? 'unknown';
      final bucketKey = '$key|${record.stage}';
      buckets.putIfAbsent(bucketKey, () => _MutableBucket(record)).add(record);
    }
    return SourceDiagnosticAggregation(
      buckets: buckets.values.map((b) => b.freeze()).toList(growable: false),
    );
  }

  void clear() => _records.clear();

  void _evict() {
    while (_records.length > maxTotal) {
      _records.removeAt(0);
    }
    final counts = <String, int>{};
    for (final record in _records) {
      final key = record.sourceRef ?? record.bookSourceUrl ?? 'unknown';
      counts[key] = (counts[key] ?? 0) + 1;
    }
    for (final key in counts.keys.toList()) {
      var excess = counts[key]! - maxPerSource;
      if (excess <= 0) continue;
      for (var i = 0; i < _records.length && excess > 0;) {
        final record = _records[i];
        final rkey = record.sourceRef ?? record.bookSourceUrl ?? 'unknown';
        if (rkey == key) {
          _records.removeAt(i);
          excess--;
        } else {
          i++;
        }
      }
    }
  }
}

class _MutableBucket {
  _MutableBucket(SourceDiagnosticRecord record)
      : key = record.sourceRef ?? record.bookSourceUrl ?? 'unknown',
        stage = record.stage;

  final String key;
  final String stage;
  int total = 0;
  int successes = 0;
  int failures = 0;
  int partials = 0;
  DateTime? lastFailureAt;
  String? lastFailureReasonCode;

  void add(SourceDiagnosticRecord record) {
    total++;
    if (record.status == SourceDiagnosticStatus.success) successes++;
    if (record.status == SourceDiagnosticStatus.partial) {
      // 部分成功既不算成功也不算完全失败，单独计数并计入失败侧统计。
      partials++;
      failures++;
      _noteFailure(record);
    } else if (record.status == SourceDiagnosticStatus.failure) {
      failures++;
      _noteFailure(record);
    }
  }

  void _noteFailure(SourceDiagnosticRecord record) {
    final at = record.at;
    if (lastFailureAt == null || at.isAfter(lastFailureAt!)) {
      lastFailureAt = at;
      lastFailureReasonCode = record.parse.reasonCode;
    }
  }

  SourceDiagnosticBucket freeze() => SourceDiagnosticBucket(
        key: key,
        stage: stage,
        total: total,
        successes: successes,
        failures: failures,
        partials: partials,
        lastFailureAt: lastFailureAt,
        lastFailureReasonCode: lastFailureReasonCode,
      );
}
