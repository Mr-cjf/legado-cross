import '../contracts/rule_engine.dart';
import 'js_evaluator.dart';
import 'js_execution_context.dart';

/// 可选执行能力；不改变旧 JsEvaluator.evaluate 的公开签名。
abstract interface class JsExecutionEvaluator implements JsEvaluator {
  JsExecutionContext beginExecution({
    Duration budget = const Duration(seconds: 30),
  });

  /// 借用调用方的上下文；本次结束不续期，也不 dispose 共享上下文。
  Future<JsEvaluationResult> evaluateWithExecution(
    String script, {
    Object? content,
    required RuleContext context,
    required JsExecutionContext execution,
    bool asTemplate = false,
  });

  /// 先封闭执行 scope 并停止活跃上下文，再关闭本求值器持有的临时桥。
  void close();
}
