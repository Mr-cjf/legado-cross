import '../contracts/rule_engine.dart';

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
    this.diagnostic,
  });

  /// 由结构化诊断构造解析层异常：按诊断推算 [kind]，并保留原诊断。
  factory ParserException.fromDiagnostic({
    required JsDiagnostic diagnostic,
    required String phase,
    String? field,
    String? rule,
    String? url,
    int? statusCode,
    Object? cause,
  }) {
    return ParserException(
      kind: kindFromDiagnostic(diagnostic),
      phase: phase,
      message: diagnostic.message,
      field: field ?? diagnostic.ruleField,
      rule: rule,
      url: url,
      statusCode: statusCode,
      cause: cause,
      diagnostic: diagnostic,
    );
  }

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

  /// 原始结构化诊断（如有）。
  final JsDiagnostic? diagnostic;

  /// 五态判别：有诊断时以诊断分类为准，否则按 [kind] 粗略映射。
  RuleOutcome get outcome {
    final d = diagnostic;
    if (d != null) {
      return classifyRuleOutcome(
        hasValues: kind != ParserErrorKind.emptyResult,
        diagnostics: <JsDiagnostic>[d],
      );
    }
    return switch (kind) {
      ParserErrorKind.ruleMissing => RuleOutcome.ruleMissing,
      ParserErrorKind.emptyResult => RuleOutcome.noMatch,
      ParserErrorKind.http ||
      ParserErrorKind.ruleEvaluation ||
      ParserErrorKind.invalidFormat => RuleOutcome.executionError,
    };
  }

  /// 将结构化诊断映射到现有 [ParserErrorKind]。
  ///
  /// 风控码（`E_RISK_CONTROL`，只按 HTTP 状态码 403 / 429 判定）本质是
  /// HTTP 状态失败，仍归为 [ParserErrorKind.http]，使既有「HTTP 失败」归类
  /// 与可重试判定入口保持不变；风控语义由诊断码、原因码与日志细分承载。
  static ParserErrorKind kindFromDiagnostic(JsDiagnostic diagnostic) {
    return switch (diagnostic.outcome) {
      RuleOutcome.matched ||
      RuleOutcome.noMatch => ParserErrorKind.emptyResult,
      RuleOutcome.ruleMissing => ParserErrorKind.ruleMissing,
      RuleOutcome.capabilityUnsupported ||
      RuleOutcome.executionError ||
      RuleOutcome.timeout =>
        diagnostic.code == RuleDiagnosticCode.http ||
                diagnostic.code == RuleDiagnosticCode.riskControl
            ? ParserErrorKind.http
            : ParserErrorKind.ruleEvaluation,
    };
  }

  @override
  String toString() {
    final buffer = StringBuffer('ParserException(${kind.name})[$phase]');
    if (field != null) buffer.write(' field=$field');
    if (rule != null) buffer.write(' rule=$rule');
    if (url != null) buffer.write(' url=$url');
    if (statusCode != null) buffer.write(' status=$statusCode');
    if (diagnostic != null) buffer.write(' code=${diagnostic!.code}');
    buffer.write(': $message');
    return buffer.toString();
  }
}
