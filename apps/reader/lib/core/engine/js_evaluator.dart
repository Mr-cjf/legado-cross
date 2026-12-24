import '../contracts/rule_engine.dart';

/// JS 规则（`@js:` / `<js>` / `{{}}` 模板）求值器接口桩。
///
/// 当前 Wave 不引入 JS 运行时（不引入 flutter_js 等平台插件），
/// 规则引擎默认不注入实现：遇到 JS 规则时记录"暂不支持"日志并返回空结果。
/// 后续可通过注入实现接入 JS 引擎（如 quickjs / 自研桥接）。
abstract interface class JsEvaluator {
  /// 执行 [script]。
  ///
  /// [content] 为当前规则内容（对应 JS 全局 `result` 的初始值），
  /// [context] 提供 `baseUrl`、书源变量等环境信息。
  Future<JsEvaluationResult> evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
  });
}

/// JS 求值结果。
class JsEvaluationResult {
  const JsEvaluationResult({
    this.values = const <String>[],
    this.logs = const <String>[],
    this.diagnostics = const <JsDiagnostic>[],
  });

  /// 字符串结果列表（列表规则返回多个，单值规则返回一个）。
  final List<String> values;

  /// JS 内部 `java.log` 等产生的日志。
  final List<String> logs;

  /// 结构化诊断（能力缺失、执行失败、超时等）。
  final List<JsDiagnostic> diagnostics;

  /// 五态判别结果（显式诊断优先，其次依据 [values] 是否为空）。
  RuleOutcome get outcome =>
      classifyRuleOutcome(hasValues: values.isNotEmpty, diagnostics: diagnostics);
}

/// 未注入 JS 引擎时的占位实现：直接报告不支持。
class UnsupportedJsEvaluator implements JsEvaluator {
  const UnsupportedJsEvaluator();

  static const String unsupportedMessage = '[js] 当前未接入 JS 引擎，@js / <js> / JS 模板暂不支持';

  @override
  Future<JsEvaluationResult> evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
  }) async {
    return const JsEvaluationResult(
      logs: <String>[unsupportedMessage],
      diagnostics: <JsDiagnostic>[
        JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: unsupportedMessage,
          capability: 'js',
        ),
      ],
    );
  }
}
