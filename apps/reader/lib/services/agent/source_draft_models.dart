import '../../core/models/book_source.dart';
import '../../core/services/source_debugger.dart';

/// 草案操作类型。
enum DraftOperation {
  /// 新增 / 修订正式书源（确认时按 bookSourceUrl upsert）。
  upsert,

  /// 删除正式书源（确认时按 bookSourceUrl delete）。
  delete,
}

/// 草案状态（不落盘为最终真理：重启后 `verified` 统一降级为 `stale`）。
enum DraftStatus {
  /// 尚未验证，或候选已变更导致验证失效。
  unverified,

  /// 已通过候选验证，可用于确认。
  verified,

  /// 候选验证未通过（[SourceDraft.lastError] 记录失败原因）。
  failed,

  /// 验证结果已过期（重启或正式库变化），需要重新验证。
  stale,

  /// 已确认写入正式库（用于幂等，不可取消）。
  applied,
}

/// 草案条目：候选书源的待确认变更。
class SourceDraft {
  const SourceDraft({
    required this.id,
    required this.bookSourceUrl,
    required this.name,
    required this.operation,
    required this.revision,
    this.candidate,
    required this.status,
    this.verification,
    this.verifiedAgainstRevision,
    this.applied = false,
    this.lastError,
    this.repair = false,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;

  /// 目标书源 URL（修订 upsert 时随候选更新）。
  final String bookSourceUrl;

  /// 书源名称（仅用于展示）。
  final String name;

  final DraftOperation operation;

  /// 草案自身修订号（从 1 开始，每次修订 / revision+1）。
  final int revision;

  /// 候选书源；[DraftOperation.delete] 时为空。
  final BookSource? candidate;

  final DraftStatus status;

  /// 最近一次验证快照。
  final CandidateVerification? verification;

  /// 验证时正式书源仓库的 revision；未验证或失败时为空。
  final int? verifiedAgainstRevision;

  /// 是否已确认写入正式库。
  final bool applied;

  /// 最近一次失败 / 失效原因。
  final String? lastError;

  /// 是否为「修复草案」（由 `createRepairDraft` 基于正式库原源定向合并规则补丁
  /// 创建）：修复草案默认走严格验证，确认前要求 verification.strict 为 true，
  /// 带定向复验时还要求复验通过。
  final bool repair;

  final DateTime createdAt;

  final DateTime updatedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'bookSourceUrl': bookSourceUrl,
    'name': name,
    'operation': operation.name,
    'revision': revision,
    'candidate': candidate?.toJson(),
    'status': status.name,
    'verification': verification?.toJson(),
    'verifiedAgainstRevision': verifiedAgainstRevision,
    'applied': applied,
    'lastError': lastError,
    'repair': repair,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  /// 严格解析：字段类型非法或枚举未知时抛 [FormatException]（未知字段忽略）。
  factory SourceDraft.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    if (id is! String || id.isEmpty) {
      throw const FormatException('草案 id 必须是非空字符串');
    }
    final bookSourceUrl = json['bookSourceUrl'];
    if (bookSourceUrl is! String || bookSourceUrl.isEmpty) {
      throw const FormatException('草案 bookSourceUrl 必须是非空字符串');
    }
    final name = json['name'];
    if (name is! String) {
      throw const FormatException('草案 name 必须是字符串');
    }
    final operationRaw = json['operation'];
    DraftOperation? operation;
    for (final item in DraftOperation.values) {
      if (item.name == operationRaw) {
        operation = item;
        break;
      }
    }
    if (operation == null) {
      throw FormatException('草案 operation 非法: $operationRaw');
    }
    final revision = json['revision'];
    if (revision is! int || revision < 1) {
      throw FormatException('草案 revision 非法: $revision');
    }
    final candidateRaw = json['candidate'];
    BookSource? candidate;
    if (candidateRaw != null) {
      if (candidateRaw is! Map) {
        throw const FormatException('草案 candidate 必须是对象或 null');
      }
      try {
        candidate = BookSource.fromJson(
          Map<String, dynamic>.from(candidateRaw),
        );
      } catch (error) {
        throw FormatException('草案 candidate 解析失败: $error');
      }
    }
    if (operation == DraftOperation.upsert && candidate == null) {
      throw const FormatException('upsert 草案缺少 candidate');
    }
    final statusRaw = json['status'];
    DraftStatus? status;
    for (final item in DraftStatus.values) {
      if (item.name == statusRaw) {
        status = item;
        break;
      }
    }
    if (status == null) {
      throw FormatException('草案 status 非法: $statusRaw');
    }
    final verificationRaw = json['verification'];
    CandidateVerification? verification;
    if (verificationRaw != null) {
      if (verificationRaw is! Map) {
        throw const FormatException('草案 verification 必须是对象或 null');
      }
      verification = CandidateVerification.fromJson(
        Map<String, dynamic>.from(verificationRaw),
      );
    }
    final verifiedAgainstRevision = json['verifiedAgainstRevision'];
    if (verifiedAgainstRevision != null && verifiedAgainstRevision is! int) {
      throw const FormatException('草案 verifiedAgainstRevision 必须是整数或 null');
    }
    final applied = json['applied'];
    if (applied is! bool) {
      throw const FormatException('草案 applied 必须是布尔值');
    }
    final lastError = json['lastError'];
    if (lastError != null && lastError is! String) {
      throw const FormatException('草案 lastError 必须是字符串或 null');
    }
    final repairRaw = json['repair'];
    if (repairRaw != null && repairRaw is! bool) {
      throw const FormatException('草案 repair 必须是布尔值或缺失');
    }
    final createdAt = _parseTime(json['createdAt'], 'createdAt');
    final updatedAt = _parseTime(json['updatedAt'], 'updatedAt');
    return SourceDraft(
      id: id,
      bookSourceUrl: bookSourceUrl,
      name: name,
      operation: operation,
      revision: revision,
      candidate: candidate,
      status: status,
      verification: verification,
      verifiedAgainstRevision: verifiedAgainstRevision as int?,
      applied: applied,
      lastError: lastError as String?,
      repair: repairRaw as bool? ?? false,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  static DateTime _parseTime(Object? raw, String field) {
    if (raw is! String) {
      throw FormatException('草案 $field 必须是 ISO8601 字符串');
    }
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) {
      throw FormatException('草案 $field 不是合法时间: $raw');
    }
    return parsed;
  }

  static const Object _unset = Object();

  SourceDraft copyWith({
    String? id,
    String? bookSourceUrl,
    String? name,
    DraftOperation? operation,
    int? revision,
    Object? candidate = _unset,
    DraftStatus? status,
    Object? verification = _unset,
    Object? verifiedAgainstRevision = _unset,
    bool? applied,
    Object? lastError = _unset,
    bool? repair,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return SourceDraft(
      id: id ?? this.id,
      bookSourceUrl: bookSourceUrl ?? this.bookSourceUrl,
      name: name ?? this.name,
      operation: operation ?? this.operation,
      revision: revision ?? this.revision,
      candidate: identical(candidate, _unset)
          ? this.candidate
          : candidate as BookSource?,
      status: status ?? this.status,
      verification: identical(verification, _unset)
          ? this.verification
          : verification as CandidateVerification?,
      verifiedAgainstRevision: identical(verifiedAgainstRevision, _unset)
          ? this.verifiedAgainstRevision
          : verifiedAgainstRevision as int?,
      applied: applied ?? this.applied,
      lastError: identical(lastError, _unset)
          ? this.lastError
          : lastError as String?,
      repair: repair ?? this.repair,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// 草案确认结果。
class DraftConfirmResult {
  const DraftConfirmResult({
    required this.applied,
    required this.alreadyApplied,
    required this.repositoryRevision,
    this.message,
  });

  /// 是否处于已应用状态（本次写入成功或此前已应用）。
  final bool applied;

  /// 本次调用是否未写库（此前已应用 / 自愈补记）。
  final bool alreadyApplied;

  /// 确认后的正式书源仓库 revision。
  final int repositoryRevision;

  final String? message;
}
