import '../models/book_source.dart';
import 'book_source_validator.dart';

/// 导入过程中单个失败项的信息。
class ImportFailure {
  const ImportFailure({
    required this.index,
    required this.issues,
    this.bookSourceUrl,
  });

  /// 在输入中的序号（0 起；单对象为 0）。
  final int index;

  /// 若能读出 bookSourceUrl 则附带，便于定位。
  final String? bookSourceUrl;

  final List<ValidationIssue> issues;

  /// 人类可读摘要：`第 N 项（url）校验失败：字段: 原因；…`。
  String get summary {
    final url = bookSourceUrl;
    final label = url == null || url.isEmpty
        ? '第 ${index + 1} 项'
        : '第 ${index + 1} 项（$url）';
    final details = issues.map((issue) => issue.formatted).join('；');
    return '$label 校验失败：$details';
  }

  @override
  String toString() => 'ImportFailure($summary)';
}

/// 导入结果：成功保存的条目 + 失败条目（失败项不会中断其他条目的导入）。
class ImportResult {
  const ImportResult({required this.imported, required this.failures});

  final List<BookSource> imported;
  final List<ImportFailure> failures;

  bool get hasFailures => failures.isNotEmpty;
  int get importedCount => imported.length;
  int get failureCount => failures.length;
}

/// 批量提交结果（[BookSourceBatchRepository.commitBatch]）。
class BookSourceBatchCommitResult {
  const BookSourceBatchCommitResult({
    required this.upserted,
    required this.removed,
  });

  /// 实际写入（新增或有内容变化）的条目数。
  final int upserted;

  /// 实际移除的条目数。
  final int removed;
}

/// 原子批量写入/移除契约（导入预览确认落盘使用）。
///
/// 与 [BookSourceRepository] 分开声明，避免要求只读或简单实现都支持批量提交；
/// 确认落盘时仓库未实现本接口会明确失败，不会退化为部分写入。
abstract interface class BookSourceBatchRepository {
  /// 一次原子提交：
  /// - [upserts] 与 [deleteUrls] 的 URL 有交集时抛 [ArgumentError]，不做任何改动；
  /// - 任一 upsert 校验失败抛 [BookSourceValidationException]，不做任何改动；
  /// - 全部通过后先删（仅移除存在的 URL）、再按 upsert 写入；同批次重复 URL 后者生效；
  /// - 写盘失败上抛，仓库保持原状态。
  Future<BookSourceBatchCommitResult> commitBatch({
    List<BookSource> upserts = const <BookSource>[],
    List<String> deleteUrls = const <String>[],
  });
}

/// 书源校验未通过异常（[BookSourceRepository.save] 等强校验入口使用）。
class BookSourceValidationException implements Exception {
  const BookSourceValidationException(this.issues);

  final List<ValidationIssue> issues;

  String get message => issues.map((issue) => issue.formatted).join('；');

  @override
  String toString() => 'BookSourceValidationException: $message';
}

/// 书源存取契约：导入、导出、按 url 读取、校验。
///
/// 实现要求：导入文本支持单个书源对象或书源数组；导出为书源数组 JSON 文本。
abstract interface class BookSourceRepository {
  /// 按主键 bookSourceUrl 读取；不存在返回 null。
  Future<BookSource?> getByUrl(String bookSourceUrl);

  /// 列出全部书源（按插入顺序）。
  Future<List<BookSource>> getAll();

  /// 保存或覆盖单个书源；校验不通过时抛出 [BookSourceValidationException]。
  Future<void> save(BookSource source);

  /// 删除指定书源；返回是否实际删除。
  Future<bool> deleteByUrl(String bookSourceUrl);

  /// 导入 JSON 文本（单对象或数组）。
  ///
  /// - 顶层不是对象/数组或 JSON 非法时抛出 `BookSourceFormatException`；
  /// - 逐项校验：失败项进入 [ImportResult.failures]（含字段与原因），不影响其他项；
  /// - 已存在的同 url 书源被覆盖；同批次内重复 url 的后续项视为失败。
  Future<ImportResult> importJson(String jsonText);

  /// 导出为书源数组 JSON 文本；[urls] 为 null 时导出全部，否则按给定 url 过滤（不存在的忽略）。
  Future<String> exportJson({Iterable<String>? urls, bool pretty = true});

  /// 校验单个书源（不含唯一性检查）。
  Future<ValidationResult> validate(BookSource source);
}
