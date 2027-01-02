/// 书源问题待办队列（M2，纯 Dart，无 Flutter 依赖）。
///
/// 待办条目仅由用户主动操作提交（如诊断详情页的「反馈问题」入口调用
/// [SourceIssueQueue.submit]），队列只保存在内存中，供 DSH 侧通过
/// [SourceIssueQueue.list] 摘要与 [SourceIssueQueue.claim] 原子认领消费：
/// - 最多 [SourceIssueQueue.maxPending] 条（默认 20），满时丢弃最旧的条目；
/// - 每条在 [SourceIssueQueue.expiry]（默认 30 分钟）后过期，过期条目在
///   list / submit / claim 与 [SourceIssueQueue.purgeExpired] 时被清理；
/// - 相同 `diagnosticId` 且仍为 pending、未过期时去重，直接返回已有条目；
///   已认领（claimed）的条目不再去重，可重新提交为新的 pending 条目。
library;

/// 待办条目的认领状态。
enum PendingSourceIssueStatus {
  pending,
  claimed;

  /// 严格按名称解析；未知值抛 [FormatException]。
  static PendingSourceIssueStatus parse(Object? raw) {
    for (final status in values) {
      if (status.name == raw) return status;
    }
    throw FormatException('未知的书源问题待办状态: $raw');
  }
}

/// 一条待 DSH 认领的书源问题（不可变）。
final class PendingSourceIssue {
  const PendingSourceIssue({
    required this.id,
    required this.diagnosticId,
    this.sourceRef,
    this.bookSourceUrl,
    required this.stage,
    this.url,
    this.title,
    this.note,
    required this.createdAt,
    required this.expiresAt,
    this.status = PendingSourceIssueStatus.pending,
  });

  /// 待办条目自身的唯一 id（认领时使用）。
  final String id;

  /// 触发该待办的诊断记录 id（用于去重）。
  final String diagnosticId;

  /// 书源引用（书源 id 或名称）。
  final String? sourceRef;

  /// 书源地址（脱敏后的 URL，由调用方保证）。
  final String? bookSourceUrl;

  /// 诊断发生的阶段（如 `search` / `toc` / `content`）。
  final String stage;

  /// 出问题的页面地址（脱敏后的 URL，由调用方保证）。
  final String? url;

  /// 书源标题。
  final String? title;

  /// 用户补充说明。
  final String? note;

  /// 提交时间（UTC）。
  final DateTime createdAt;

  /// 过期时间（UTC）；到达该时刻即视为过期。
  final DateTime expiresAt;

  /// 认领状态。
  final PendingSourceIssueStatus status;

  /// 仅支持变更 [status]（认领时使用）。
  PendingSourceIssue copyWith({PendingSourceIssueStatus? status}) {
    return PendingSourceIssue(
      id: id,
      diagnosticId: diagnosticId,
      sourceRef: sourceRef,
      bookSourceUrl: bookSourceUrl,
      stage: stage,
      url: url,
      title: title,
      note: note,
      createdAt: createdAt,
      expiresAt: expiresAt,
      status: status ?? this.status,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'diagnosticId': diagnosticId,
        if (sourceRef != null) 'sourceRef': sourceRef,
        if (bookSourceUrl != null) 'bookSourceUrl': bookSourceUrl,
        'stage': stage,
        if (url != null) 'url': url,
        if (title != null) 'title': title,
        if (note != null) 'note': note,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'expiresAt': expiresAt.toUtc().toIso8601String(),
        'status': status.name,
      };

  /// 严格解析；缺必需字段或类型不符时抛 [FormatException]。
  factory PendingSourceIssue.fromJson(Map<String, Object?> json) {
    String requireString(String key) {
      final value = json[key];
      if (value is String && value.isNotEmpty) return value;
      throw FormatException('书源问题待办字段 $key 必须为非空字符串');
    }

    String? optionalString(String key) {
      final value = json[key];
      if (value == null) return null;
      if (value is String) return value;
      throw FormatException('书源问题待办字段 $key 必须为字符串');
    }

    DateTime requireTime(String key) {
      final value = json[key];
      if (value is! String) {
        throw FormatException('书源问题待办字段 $key 必须为 ISO-8601 字符串');
      }
      final parsed = DateTime.tryParse(value);
      if (parsed == null) {
        throw FormatException('书源问题待办字段 $key 不是合法的 ISO-8601 时间: $value');
      }
      return parsed.toUtc();
    }

    return PendingSourceIssue(
      id: requireString('id'),
      diagnosticId: requireString('diagnosticId'),
      sourceRef: optionalString('sourceRef'),
      bookSourceUrl: optionalString('bookSourceUrl'),
      stage: requireString('stage'),
      url: optionalString('url'),
      title: optionalString('title'),
      note: optionalString('note'),
      createdAt: requireTime('createdAt'),
      expiresAt: requireTime('expiresAt'),
      status: PendingSourceIssueStatus.parse(
        json['status'] ?? PendingSourceIssueStatus.pending.name,
      ),
    );
  }
}

/// 认领失败的原因（结构化错误）。
enum SourceIssueQueueError {
  /// 条目不存在（从未存在，或已过期/被淘汰后清理）。
  notFound,

  /// 条目已过期（认领时同时被移除）。
  expired,

  /// 条目已被认领。
  alreadyClaimed,
}

/// 认领失败时抛出的结构化异常。
class SourceIssueQueueException implements Exception {
  const SourceIssueQueueException(this.reason, this.issueId, this.message);

  /// 失败原因。
  final SourceIssueQueueError reason;

  /// 被认领的待办 id。
  final String issueId;

  /// 人类可读的说明。
  final String message;

  @override
  String toString() =>
      'SourceIssueQueueException(${reason.name}, $issueId): $message';
}

/// 书源问题待办队列（内存、同步、原子认领）。
class SourceIssueQueue {
  SourceIssueQueue({
    DateTime Function()? clock,
    this.maxPending = defaultMaxPending,
    this.expiry = defaultExpiry,
  }) : _clock = clock ?? _systemUtcNow {
    if (maxPending <= 0) {
      throw ArgumentError.value(maxPending, 'maxPending', '必须大于 0');
    }
    if (expiry <= Duration.zero) {
      throw ArgumentError.value(expiry, 'expiry', '必须大于 0');
    }
  }

  /// 默认队列上限。
  static const int defaultMaxPending = 20;

  /// 默认过期时长（30 分钟）。
  static const Duration defaultExpiry = Duration(minutes: 30);

  /// 队列上限；超过时丢弃最旧的条目。
  final int maxPending;

  /// 条目存活时长。
  final Duration expiry;

  final DateTime Function() _clock;
  final List<PendingSourceIssue> _issues = <PendingSourceIssue>[];
  int _sequence = 0;

  static DateTime _systemUtcNow() => DateTime.now().toUtc();

  /// 队列内当前条目总数（含已认领但未过期、未淘汰的条目）。
  int get length => _issues.length;

  /// 提交一条待办；仅由用户主动操作触发，不自动采集。
  ///
  /// 相同 [diagnosticId] 且尚未过期、仍为 pending 时去重，直接返回已有条目，
  /// 不刷新其过期时间；已认领（claimed）的条目不再去重，可重新提交为新的
  /// pending 条目。队列满 [maxPending] 时丢弃最旧的条目（按 createdAt）。
  /// 提交前先清理已过期条目。
  PendingSourceIssue submit({
    required String diagnosticId,
    String? sourceRef,
    String? bookSourceUrl,
    required String stage,
    String? url,
    String? title,
    String? note,
  }) {
    final normalizedDiagnosticId = diagnosticId.trim();
    if (normalizedDiagnosticId.isEmpty) {
      throw ArgumentError.value(diagnosticId, 'diagnosticId', '不能为空');
    }
    final normalizedStage = stage.trim();
    if (normalizedStage.isEmpty) {
      throw ArgumentError.value(stage, 'stage', '不能为空');
    }
    purgeExpired();
    for (final existing in _issues) {
      if (existing.diagnosticId == normalizedDiagnosticId &&
          existing.status == PendingSourceIssueStatus.pending) {
        return existing;
      }
    }
    final now = _clock().toUtc();
    final issue = PendingSourceIssue(
      id: 'source-issue-${now.microsecondsSinceEpoch}-${++_sequence}',
      diagnosticId: normalizedDiagnosticId,
      sourceRef: _optionalText(sourceRef),
      bookSourceUrl: _optionalText(bookSourceUrl),
      stage: normalizedStage,
      url: _optionalText(url),
      title: _optionalText(title),
      note: _optionalText(note),
      createdAt: now,
      expiresAt: now.add(expiry),
    );
    _issues.add(issue);
    while (_issues.length > maxPending) {
      _evictOldest();
    }
    return issue;
  }

  /// 列出 pending 摘要（旧 → 新，只读副本）；先清理过期条目。
  ///
  /// [limit] 为 null 返回全部 pending；`<= 0` 返回空列表；否则最多返回最早的
  /// [limit] 条。
  List<PendingSourceIssue> list({int? limit}) {
    purgeExpired();
    final pending = _issues
        .where((issue) => issue.status == PendingSourceIssueStatus.pending)
        .toList(growable: false);
    if (limit == null) return List<PendingSourceIssue>.unmodifiable(pending);
    if (limit <= 0) return const <PendingSourceIssue>[];
    if (pending.length <= limit) {
      return List<PendingSourceIssue>.unmodifiable(pending);
    }
    return List<PendingSourceIssue>.unmodifiable(pending.take(limit));
  }

  /// 原子认领指定条目：pending → claimed 并返回认领后的条目。
  ///
  /// 该方法是同步的（无 await），「检查 + 状态变更」在同一事件循环内完成，因此
  /// 并发调用只有一个能成功。失败时抛 [SourceIssueQueueException]：
  /// - [SourceIssueQueueError.notFound]：不存在；
  /// - [SourceIssueQueueError.expired]：已过期（条目同时被移除）；
  /// - [SourceIssueQueueError.alreadyClaimed]：已被认领。
  PendingSourceIssue claim(String id) {
    final index = _issues.indexWhere((issue) => issue.id == id);
    if (index < 0) {
      throw SourceIssueQueueException(
        SourceIssueQueueError.notFound,
        id,
        '待办不存在: $id',
      );
    }
    final existing = _issues[index];
    final now = _clock().toUtc();
    if (!existing.expiresAt.isAfter(now)) {
      _issues.removeAt(index);
      throw SourceIssueQueueException(
        SourceIssueQueueError.expired,
        id,
        '待办已过期: $id',
      );
    }
    if (existing.status != PendingSourceIssueStatus.pending) {
      throw SourceIssueQueueException(
        SourceIssueQueueError.alreadyClaimed,
        id,
        '待办已被认领: $id',
      );
    }
    final claimed = existing.copyWith(
      status: PendingSourceIssueStatus.claimed,
    );
    _issues[index] = claimed;
    return claimed;
  }

  /// 清理全部已过期条目（无论 pending 还是 claimed），返回清理条数。
  int purgeExpired() {
    final now = _clock().toUtc();
    final before = _issues.length;
    _issues.removeWhere((issue) => !issue.expiresAt.isAfter(now));
    return before - _issues.length;
  }

  void _evictOldest() {
    if (_issues.isEmpty) return;
    var oldestIndex = 0;
    for (var i = 1; i < _issues.length; i++) {
      if (_issues[i].createdAt.isBefore(_issues[oldestIndex].createdAt)) {
        oldestIndex = i;
      }
    }
    _issues.removeAt(oldestIndex);
  }
}

String? _optionalText(String? raw) {
  final text = raw?.trim();
  if (text == null || text.isEmpty) return null;
  return text;
}
