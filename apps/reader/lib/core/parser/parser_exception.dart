/// 解析层错误类别。
enum ParserErrorKind {
  /// HTTP 请求失败（非 2xx、网络异常等）。
  http,

  /// 书源缺少必需的规则字段或 URL。
  ruleMissing,

  /// 规则引擎求值抛出异常。
  ruleEvaluation,

  /// 规则求值成功但未匹配到任何结果（空页面 / 空列表 / 必需字段为空）。
  emptyResult,

  /// 格式错误（exploreUrl JSON、replaceRegex 正则等）。
  invalidFormat,
}

/// 解析层异常：携带阶段、字段、规则、URL 等可定位信息。
class ParserException implements Exception {
  const ParserException({
    required this.kind,
    required this.phase,
    required this.message,
    this.field,
    this.rule,
    this.url,
    this.statusCode,
    this.cause,
  });

  final ParserErrorKind kind;

  /// 出错阶段：search / explore / bookInfo / toc / content。
  final String phase;

  final String message;

  /// 书源规则字段路径，如 `ruleSearch.bookList`。
  final String? field;

  /// 触发出错的规则字符串。
  final String? rule;

  final String? url;
  final int? statusCode;
  final Object? cause;

  @override
  String toString() {
    final buffer = StringBuffer('ParserException(${kind.name})[$phase]');
    if (field != null) buffer.write(' field=$field');
    if (rule != null) buffer.write(' rule=$rule');
    if (url != null) buffer.write(' url=$url');
    if (statusCode != null) buffer.write(' status=$statusCode');
    buffer.write(': $message');
    return buffer.toString();
  }
}
