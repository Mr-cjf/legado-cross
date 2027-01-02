/// 草案目标锁定 / 修订冲突的类别。
enum DraftConflictKind {
  /// 正式库中同一 `bookSourceUrl` 命中多条书源，无法确定唯一目标。
  ambiguousSource,

  /// 目标身份或版本已变化：正式源被删除 / 身份键不一致 / 仓库 revision 已前进 /
  /// 修订试图改变目标地址 / 候选内部键与已有其他书源冲突。
  targetChanged,

  /// 修复草案的目标书源不存在（已被删除或地址错误）。
  targetMissing,

  /// 其他未完成草案占用同一目标：例如同址已有未完成的删除草案，
  /// 或存在另一个草案（不同 id）指向同一正式书源。
  pendingDraftConflict,

  /// 候选书源的内部键与正式库中另一条（不同地址）书源冲突，写入会覆盖它。
  sourceKeyCollision,
}

/// 目标锁定 / 修订冲突：拒绝创建、修订或确认，且不写正式库。
class DraftConflictException implements Exception {
  const DraftConflictException({
    required this.kind,
    required this.message,
    this.bookSourceUrl,
    this.conflictingDraftId,
  });

  final DraftConflictKind kind;

  /// 面向调用方的明确中文错误信息。
  final String message;

  /// 冲突涉及的目标书源地址（如有）。
  final String? bookSourceUrl;

  /// 冲突涉及的另一个草案 id（如有）。
  final String? conflictingDraftId;

  @override
  String toString() => message;
}
