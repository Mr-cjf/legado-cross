import '../logging/app_logger.dart';
import '../logging/log_context.dart';
import '../logging/log_event.dart';
import 'source_diagnostic_models.dart';

/// 书源使用期诊断的全局内存存储（环形、按源限量、可查询与聚合）。
///
/// 统一日志投影：记录阶段结果时，把失败类阶段（`failure` / `partial` /
/// `cancelled`）的摘要投影为统一日志事件（`PARSE_FAILED` / `JS_FAILED`），
/// 只消费已分类/已脱敏字段（固定错误码、固定类别、耗时），不复制来源 URL、
/// 书源引用、安全文案、字段路径或请求细节。仅正式全局实例在装配处显式注入
/// [AppLogger]；解析期间用于归并的暂存实例（默认构造）使用
/// [NoopLogger.instance]，不产生事件，避免一次调用重复记录。容量、淘汰与
/// 查询语义不变，日志内部错误不影响诊断记录。
class SourceDiagnosticStore {
  SourceDiagnosticStore({
    this.maxTotal = 500,
    this.maxPerSource = 50,
    this.logger = NoopLogger.instance,
  });

  static const int maxQueryLimit = 50;
  static const int defaultQueryLimit = 20;

  final int maxTotal;
  final int maxPerSource;

  /// 统一日志记录器；未注入时为 [NoopLogger.instance]（不产生任何事件）。
  final AppLogger logger;

  final List<SourceDiagnosticRecord> _records = <SourceDiagnosticRecord>[];
  bool enabled = true;

  int get length => _records.length;

  /// 记录一条诊断（已脱敏/截断；未启用时不记录并返回 null）。
  SourceDiagnosticRecord? record(SourceDiagnosticRecord record) {
    if (!enabled) return null;
    final fitted = SourceDiagnosticSanitizer.fitToLimit(record);
    _records.add(fitted);
    _evict();
    _emitStageSummary(fitted);
    return fitted;
  }

  /// 把阶段摘要投影为统一日志事件；成功与正常空结果不产生事件。
  void _emitStageSummary(SourceDiagnosticRecord record) {
    try {
      final LogLevel level;
      switch (record.status) {
        case SourceDiagnosticStatus.failure:
          level = LogLevel.error;
        case SourceDiagnosticStatus.partial:
        case SourceDiagnosticStatus.cancelled:
          level = LogLevel.warn;
        case SourceDiagnosticStatus.success:
        case SourceDiagnosticStatus.empty:
          return;
      }
      final (category, upstreamCode) = _mapDiagnosticCategory(record);
      final taskId = LogContext.generateTaskId();
      final LogEvent event;
      if (category == LogErrorCategory.js) {
        event = LogEvent.jsFailed(
          level: level,
          taskId: taskId,
          errorCategory: category,
          upstreamCode: upstreamCode,
          durationMs: record.durationMs,
        );
      } else {
        event = LogEvent.parseFailed(
          level: level,
          taskId: taskId,
          errorCategory: category,
          upstreamCode: upstreamCode,
          durationMs: record.durationMs,
        );
      }
      logger.emit(event);
    } catch (_) {
      // 日志内部错误不得影响诊断记录。
    }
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

/// 诊断记录 → 固定 `errorCategory` 与白名单内 `upstreamCode`（契约 §6.2）。
///
/// 只读结构化错误码与固定状态枚举：白名单内 `E_*` 码按契约映射；不在白名单
/// 的错误码（如 `E_EMPTY_RESULT` / 类型名）类别回退 `unknown` 且不写
/// `upstreamCode`；取消状态在无结构化码时归 `cancelled`；其余归 `unknown`。
(LogErrorCategory, LogUpstreamCode?) _mapDiagnosticCategory(
  SourceDiagnosticRecord record,
) {
  final rawCode = record.parse.errorCode?.trim();
  final upstream = rawCode == null || rawCode.isEmpty
      ? null
      : LogUpstreamCode.tryParse(rawCode);
  if (upstream != null) {
    return (_logCategoryForUpstreamCode(upstream), upstream);
  }
  if (record.status == SourceDiagnosticStatus.cancelled) {
    return (LogErrorCategory.cancelled, null);
  }
  return (LogErrorCategory.unknown, null);
}

/// 白名单 `upstreamCode` → 契约 `errorCategory`（event-contract §6.2）。
LogErrorCategory _logCategoryForUpstreamCode(LogUpstreamCode code) {
  switch (code) {
    case LogUpstreamCode.timeout:
    case LogUpstreamCode.budgetExceeded:
    case LogUpstreamCode.hostTimeout:
    case LogUpstreamCode.webViewTimeout:
    case LogUpstreamCode.webViewBrowserTimeout:
      return LogErrorCategory.timeout;
    case LogUpstreamCode.cancelled:
    case LogUpstreamCode.webViewBrowserCancelled:
      return LogErrorCategory.cancelled;
    case LogUpstreamCode.permissionDenied:
      return LogErrorCategory.permission;
    case LogUpstreamCode.jsException:
      return LogErrorCategory.js;
    case LogUpstreamCode.http:
      return LogErrorCategory.http;
    case LogUpstreamCode.riskControl:
      return LogErrorCategory.risk;
    case LogUpstreamCode.crypto:
      return LogErrorCategory.crypto;
    case LogUpstreamCode.storage:
      return LogErrorCategory.storage;
    case LogUpstreamCode.ruleMissing:
    case LogUpstreamCode.noMatch:
      return LogErrorCategory.parse;
    case LogUpstreamCode.capabilityUnsupported:
    case LogUpstreamCode.classUnsupported:
    case LogUpstreamCode.memberUnsupported:
    case LogUpstreamCode.overloadNotFound:
    case LogUpstreamCode.webViewUnavailable:
    case LogUpstreamCode.webViewBrowserUnavailable:
      return LogErrorCategory.capability;
    case LogUpstreamCode.resourceLimit:
    case LogUpstreamCode.webViewInvalidRequest:
    case LogUpstreamCode.webViewPayloadTooLarge:
    case LogUpstreamCode.webViewRenderFailed:
    case LogUpstreamCode.webViewInvalidResponse:
      return LogErrorCategory.unknown;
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
