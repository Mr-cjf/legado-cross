import '../models/book_source.dart';

/// 校验问题级别。
enum ValidationSeverity { error, warning }

/// 单条校验问题：字段路径 + 明确原因。
class ValidationIssue {
  const ValidationIssue({
    required this.field,
    required this.message,
    this.severity = ValidationSeverity.error,
  });

  /// 字段路径，如 `bookSourceUrl`、`ruleSearch.name`、`[1].bookSourceUrl`。
  final String field;

  /// 失败原因（中文，面向用户与日志）。
  final String message;

  final ValidationSeverity severity;

  String get formatted => '$field: $message';

  @override
  String toString() => formatted;
}

/// 校验结果。
class ValidationResult {
  const ValidationResult(this.issues);

  const ValidationResult.empty() : issues = const <ValidationIssue>[];

  final List<ValidationIssue> issues;

  /// 是否存在 error 级别问题（warning 不影响合法性）。
  bool get isValid =>
      !issues.any((issue) => issue.severity == ValidationSeverity.error);

  List<ValidationIssue> get errors => issues
      .where((issue) => issue.severity == ValidationSeverity.error)
      .toList(growable: false);

  List<ValidationIssue> get warnings => issues
      .where((issue) => issue.severity == ValidationSeverity.warning)
      .toList(growable: false);
}

/// 书源校验器契约。
///
/// 校验范围：必填字段、bookSourceUrl 格式与唯一性、字段类型（含规则对象）、
/// 取值约束（bookSourceType、respondTime、concurrentRate、maxBatchSize 等）。
abstract interface class BookSourceValidator {
  /// 校验单个书源模型（值约束；不检查跨书源的 url 唯一性）。
  ValidationResult validate(BookSource source);

  /// 校验单个书源的原始 JSON（含字段类型检查 + 值约束）。
  ValidationResult validateJson(Object? rawJson);

  /// 校验一组书源模型（逐项校验 + bookSourceUrl 唯一性）。
  ValidationResult validateAll(Iterable<BookSource> sources);

  /// 校验一组原始 JSON 元素（逐项校验 + bookSourceUrl 唯一性）。
  ValidationResult validateBatchJson(List<Object?> rawItems);
}
