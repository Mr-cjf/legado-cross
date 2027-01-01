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
  /// 一次原子提交（沿用原参数名，不破坏既有实现/测试替身）：
  /// - upsert 以 `source.sourceKey` 为键（同址异名互不覆盖，同批次重复 key 后者生效）；
  /// - [deleteUrls] 的每一项都按仓库键（sourceKey；URL 主条目的键即 bookSourceUrl）
  ///   精确匹配，不做同 bookSourceUrl 回退，避免旧键误删同址其他条目；
  /// - upsert 键与待删键有交集时抛 [ArgumentError]，不做任何改动；
  /// - 任一 upsert 校验失败抛 [BookSourceValidationException]，不做任何改动；
  /// - 全部通过后先删（仅移除存在的条目）、再按 upsert 写入；
  /// - 写盘失败上抛，仓库保持原状态。
  Future<BookSourceBatchCommitResult> commitBatch({
    List<BookSource> upserts = const <BookSource>[],
    List<String> deleteUrls = const <String>[],
  });
}

/// 按内部 sourceKey 精确读取/删除的能力（同址异名条目使用）。
abstract interface class BookSourceKeyRepository {
  /// 按 sourceKey 精确读取；不存在返回 null（不做同 url 回退）。
  Future<BookSource?> getBySourceKey(String sourceKey);

  /// 按 sourceKey 精确删除；返回是否实际删除。
  Future<bool> deleteBySourceKey(String sourceKey);
}

/// 同址异名扩展导入/导出能力（可选接口）。
abstract interface class BookSourceMultiSourceRepository
    implements BookSourceKeyRepository {
  /// 导入 JSON 文本（单对象或数组）。
  ///
  /// - 同 url 同名更新已有同名条目（保留其 sourceKey）；
  /// - 同 url 不同名按 [BookSource.allocateSourceKey] 新增同址异名条目，
  ///   不覆盖已有条目；
  /// - 同批次内解析出相同 sourceKey 的后续项失败（`bookSourceUrl 重复`）；
  /// - 外部 JSON 中的 `sourceKey` / `_sourceKey` 字段不被信任。
  Future<ImportResult> importJson(String jsonText);

  /// 导出为书源数组 JSON 文本（不含任何内部 sourceKey 字段）。
  ///
  /// - [sourceKeys] 非 null 时按 sourceKey 精确过滤（保持传入顺序，不存在忽略）；
  /// - 否则 [urls] 按旧语义过滤（先 sourceKey 精确匹配，再回退首个同 url）；
  /// - 两者都不传时导出全部。
  Future<String> exportJson({
    Iterable<String>? urls,
    Iterable<String>? sourceKeys,
    bool pretty = true,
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
///
/// 内存隔离约定（大数据量下不逐条深拷贝）：
/// - 写入侧（[save] 等）保存调用方对象的独立副本，调用方之后修改入参不影响
///   实现内部状态；
/// - 读取侧（[getByUrl] / [getAll] / [getBySourceKey]）可返回实现内部共享的
///   [BookSource] 实例，调用方必须把读到的书源视为只读：`BookSource` 字段不可写，
///   但 `extra` 与规则 `extra` 里的嵌套 Map/List 可变，修改会污染实现内部状态。
abstract interface class BookSourceRepository {
  /// 兼容读取选择器：先按 sourceKey 精确匹配（同址异名可精确取到），
  /// 否则回退首个 bookSourceUrl 相同的书源；不存在返回 null。
  /// 返回的实例可能与实现内部共享，须视为只读。
  Future<BookSource?> getByUrl(String bookSourceUrl);

  /// 列出全部书源（按插入顺序）。
  ///
  /// 返回新建的只读列表，元素为共享实例（不逐条深拷贝）；修改返回对象里的
  /// `extra` 等可变嵌套结构会影响实现内部状态，调用方须把元素视为只读。
  Future<List<BookSource>> getAll();

  /// 按 `source.sourceKey` 保存或覆盖单个书源（同址异名不互相覆盖）；
  /// 兼容未携带内部键的旧调用：`sourceKey == bookSourceUrl` 且同址已有同名条目、
  /// 而该 url 主键槽位名称不同，则更新已存在的同名条目。
  /// 校验不通过时抛出 [BookSourceValidationException]。
  Future<void> save(BookSource source);

  /// 兼容删除选择器：先按 sourceKey 精确匹配，否则回退首个同 bookSourceUrl 条目；
  /// 返回是否实际删除。同址异名精确删除请用
  /// [BookSourceKeyRepository.deleteBySourceKey]。
  Future<bool> deleteByUrl(String bookSourceUrl);

  /// 导入 JSON 文本（单对象或数组）。
  ///
  /// - 顶层不是对象/数组或 JSON 非法时抛出 `BookSourceFormatException`；
  /// - 逐项校验：失败项进入 [ImportResult.failures]（含字段与原因），不影响其他项；
  /// - 外部同 url 同名更新对应已有条目；同 url 不同名视为同址异名新增
  ///   （不覆盖已有条目，具体见 [BookSourceMultiSourceRepository.importJson]）；
  /// - 同批次内解析出相同 sourceKey 的后续项视为失败（`bookSourceUrl 重复`）。
  Future<ImportResult> importJson(String jsonText);

  /// 导出为书源数组 JSON 文本；[urls] 为 null 时导出全部，否则按给定
  /// url/sourceKey 选择器过滤（不存在的忽略）。精确过滤见
  /// [BookSourceMultiSourceRepository.exportJson]。
  Future<String> exportJson({Iterable<String>? urls, bool pretty = true});

  /// 校验单个书源（不含唯一性检查）。
  Future<ValidationResult> validate(BookSource source);
}
