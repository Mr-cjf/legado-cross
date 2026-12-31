/// 解析层瞬态错误判定与有限重试：逐源超时、有限重试、仅对可重试错误重试。
///
/// 用于 App 侧发现 / 搜索等逐源调用路径：每次尝试受 [ParserRetryPolicy.timeout]
/// 约束（不取消底层工作，只停止等待），失败时仅当 [isRetryableParserError]
/// 判定为瞬态（HTTP / 超时类）才重试，最多 [ParserRetryPolicy.maxRetries] 次，
/// 间隔 [ParserRetryPolicy.retryDelay]。
library;

import 'dart:async';

import '../contracts/rule_engine.dart';
import 'parser_exception.dart';

/// 瞬态诊断错误码：网络 / 超时类，重试可能恢复。
const Set<String> _transientDiagnosticCodes = <String>{
  RuleDiagnosticCode.http,
  RuleDiagnosticCode.timeout,
  RuleDiagnosticCode.hostTimeout,
};

/// 是否值得对解析错误 [error] 做有限重试。
///
/// 判定为可重试（瞬态）：
/// - [ParserErrorKind.http]（HTTP 状态失败 / 网络异常 / 桥超时归为 E_HTTP）；
/// - [ParserException.cause] 为 [TimeoutException]（逐源超时）；
/// - 诊断码属于 [RuleDiagnosticCode.http] / [RuleDiagnosticCode.timeout] /
///   [RuleDiagnosticCode.hostTimeout]（如 JS 宿主调用超时 E_HOST_TIMEOUT）。
///
/// 判定为不可重试（配置 / 能力 / 数据问题，重试无意义）：
/// - [ParserErrorKind.invalidFormat]、[ParserErrorKind.ruleMissing]、
///   [ParserErrorKind.emptyResult]（含正常无匹配 E_NO_MATCH）；
/// - 能力未接入类（E_CAPABILITY_UNSUPPORTED 等）、E_PERMISSION_DENIED
///   （同源 / 公网 / 重定向 / 请求头等安全拒绝）、E_CANCELLED、
///   E_BUDGET_EXCEEDED、E_RESOURCE_LIMIT、E_JS_EXCEPTION 等其余诊断码。
bool isRetryableParserError(ParserException error) {
  switch (error.kind) {
    case ParserErrorKind.invalidFormat:
    case ParserErrorKind.ruleMissing:
    case ParserErrorKind.emptyResult:
      return false;
    case ParserErrorKind.http:
      return true;
    case ParserErrorKind.ruleEvaluation:
      break;
  }
  final code = error.diagnostic?.code;
  if (code != null && _transientDiagnosticCodes.contains(code)) return true;
  return error.cause is TimeoutException;
}

/// 逐源调用的超时与有限重试策略。
class ParserRetryPolicy {
  const ParserRetryPolicy({
    this.timeout = const Duration(seconds: 30),
    this.maxRetries = 0,
    this.retryDelay = const Duration(milliseconds: 500),
  }) : assert(maxRetries >= 0, 'maxRetries 不能为负');
  // 注意：retryDelay 不能用 `retryDelay >= Duration.zero` 断言——const 构造
  // 常量求值不支持 Duration 的比较运算符，会导致常量上下文的策略声明编译失败。
  // 调用方传入负值时按「不等待」处理（见 runWithParserRetry）。

  /// 单次尝试的超时；超过即按超时失败（可重试）。
  final Duration timeout;

  /// 最大重试次数（不含首次尝试）。
  final int maxRetries;

  /// 两次尝试之间的等待。
  final Duration retryDelay;
}

/// 发现页逐源加载策略：30s 超时、最多重试 2 次、间隔 500ms。
const ParserRetryPolicy exploreParserRetryPolicy = ParserRetryPolicy(
  timeout: Duration(seconds: 30),
  maxRetries: 2,
  retryDelay: Duration(milliseconds: 500),
);

/// 搜索逐源策略：30s 超时、最多重试 1 次、间隔 500ms。
const ParserRetryPolicy searchParserRetryPolicy = ParserRetryPolicy(
  timeout: Duration(seconds: 30),
  maxRetries: 1,
  retryDelay: Duration(milliseconds: 500),
);

/// 一次带重试调用的结果：成功值或最后一次失败，并记录实际重试次数。
class ParserRetryOutcome<T> {
  const ParserRetryOutcome({
    this.value,
    this.error,
    this.stackTrace,
    required this.retries,
  });

  /// 成功结果；失败时为 null。
  final T? value;

  /// 最后一次失败；成功时为 null。
  final ParserException? error;

  /// 最后一次失败的堆栈（便于日志定位）。
  final StackTrace? stackTrace;

  /// 实际执行的重试次数（不含首次尝试）。
  final int retries;

  bool get succeeded => error == null;
}

/// 执行 [action]：单次尝试受 [policy] 超时约束，仅对可重试错误做有限重试。
///
/// - 超时被转换为 `kind=http`、`cause=TimeoutException` 的 [ParserException]，
///   归类为可重试；
/// - 非 [ParserException] 的异常（如 StateError）不重试，原样抛出给调用方；
/// - [shouldRetry] 返回 false 时立即停止（用于加载代次 / 页面已销毁等竞态守卫），
///   此时返回已发生的失败结果。
Future<ParserRetryOutcome<T>> runWithParserRetry<T>(
  Future<T> Function() action, {
  ParserRetryPolicy policy = const ParserRetryPolicy(),
  String phase = '',
  bool Function()? shouldRetry,
}) async {
  var retries = 0;
  while (true) {
    ParserException? failure;
    StackTrace? failureStack;
    try {
      final value = await action().timeout(policy.timeout);
      return ParserRetryOutcome<T>(value: value, retries: retries);
    } on TimeoutException catch (error, stack) {
      failure = ParserException(
        kind: ParserErrorKind.http,
        phase: phase,
        message: '解析超时（超过 ${policy.timeout.inMilliseconds}ms）',
        cause: error,
      );
      failureStack = stack;
    } on ParserException catch (error, stack) {
      failure = error;
      failureStack = stack;
    }
    if (!isRetryableParserError(failure) || retries >= policy.maxRetries) {
      return ParserRetryOutcome<T>(
        error: failure,
        stackTrace: failureStack,
        retries: retries,
      );
    }
    if (!(shouldRetry?.call() ?? true)) {
      return ParserRetryOutcome<T>(
        error: failure,
        stackTrace: failureStack,
        retries: retries,
      );
    }
    if (policy.retryDelay > Duration.zero) {
      await Future<void>.delayed(policy.retryDelay);
      // 等待期间可能已过期（新加载 / 新查询 / 页面销毁）：不再发起下一次尝试。
      if (!(shouldRetry?.call() ?? true)) {
        return ParserRetryOutcome<T>(
          error: failure,
          stackTrace: failureStack,
          retries: retries,
        );
      }
    }
    retries++;
  }
}
