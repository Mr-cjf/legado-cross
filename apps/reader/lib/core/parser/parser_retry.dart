/// 解析层瞬态错误判定与有限重试：逐源超时、有限重试、仅对可重试错误重试。
///
/// 用于 App 侧发现 / 搜索等逐源调用路径：每次尝试受 [ParserRetryPolicy.timeout]
/// 约束（不取消底层工作，只停止等待），失败时仅当 [isRetryableParserError]
/// 判定为瞬态（HTTP / 超时类）才重试，最多 [ParserRetryPolicy.maxRetries] 次，
/// 间隔由 [ParserRetryPolicy.delayForRetry] 按指数退避 + 抖动 + 封顶计算。
library;

import 'dart:async';
import 'dart:math';

import '../contracts/rule_engine.dart';
import 'parser_exception.dart';

/// 瞬态诊断错误码：网络 / 超时类，重试可能恢复。
const Set<String> _transientDiagnosticCodes = <String>{
  RuleDiagnosticCode.http,
  RuleDiagnosticCode.timeout,
  RuleDiagnosticCode.hostTimeout,
};

/// 不可重试的 HTTP 状态：403 被拒绝 / 429 被限流，重试只会加重风控信号。
///
/// 在 [isRetryableParserError] 最前面按 [ParserException.statusCode] 短路，
/// 同时覆盖 `kind=http` 与 `kind=ruleEvaluation`（规则求值携带诊断码）两个来源。
const Set<int> _nonRetryableHttpStatuses = <int>{403, 429};

/// 是否值得对解析错误 [error] 做有限重试。
///
/// 判定为可重试（瞬态）：
/// - [ParserErrorKind.http]（HTTP 状态失败 / 网络异常 / 桥超时归为 E_HTTP）；
/// - [ParserException.cause] 为 [TimeoutException]（逐源超时）；
/// - 诊断码属于 [RuleDiagnosticCode.http] / [RuleDiagnosticCode.timeout] /
///   [RuleDiagnosticCode.hostTimeout]（如 JS 宿主调用超时 E_HOST_TIMEOUT）。
///
/// 判定为不可重试（配置 / 能力 / 数据问题，重试无意义）：
/// - [ParserException.statusCode] 为 403 / 429（被拒绝 / 被限流；重试只会加重
///   风控信号，优先于下面的 [ParserErrorKind] 判定）；
/// - [ParserErrorKind.invalidFormat]、[ParserErrorKind.ruleMissing]、
///   [ParserErrorKind.emptyResult]（含正常无匹配 E_NO_MATCH）；
/// - 能力未接入类（E_CAPABILITY_UNSUPPORTED 等）、E_PERMISSION_DENIED
///   （同源 / 公网 / 重定向 / 请求头等安全拒绝）、E_CANCELLED、
///   E_BUDGET_EXCEEDED、E_RESOURCE_LIMIT、E_JS_EXCEPTION 等其余诊断码。
bool isRetryableParserError(ParserException error) {
  // 状态码短路：403/429 重试无意义且会加重站点风控。
  if (_nonRetryableHttpStatuses.contains(error.statusCode)) return false;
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
    this.backoffCap = const Duration(milliseconds: 8000),
    this.jitterRatio = 0.2,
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

  /// 退避封顶：指数增长后的等待不超过该值。
  final Duration backoffCap;

  /// 抖动比例：最终等待在封顶值的 ±[jitterRatio] 区间内取样（默认 ±20%）。
  final double jitterRatio;

  /// 计算第 [retryIndex] 次重试（0 基）的等待时长。
  ///
  /// - [retryDelay] 非正（含 [Duration.zero]）时返回 [Duration.zero]，保持
  ///   「不等待」语义；
  /// - 否则取 `retryDelay × 2^retryIndex`，用 [backoffCap] 封顶得到 `c`，
  ///   再在 `[c × (1 - jitterRatio), c × (1 + jitterRatio)]`（默认
  ///   `[0.8c, 1.2c]`）内均匀取样，保持毫秒精度（与
  ///   `IpConnectionDialer.backoffFor` 同风格）；
  /// - [randomInt] 可注入随机源（约定 `[0, max)`，与 [Random.nextInt] 一致），
  ///   缺省用 [Random.nextInt]；注入固定实现后结果完全可复现。
  Duration delayForRetry(int retryIndex, {int? Function(int max)? randomInt}) {
    final baseMs = retryDelay.inMilliseconds;
    if (baseMs <= 0) return Duration.zero;
    final capMs = backoffCap.inMilliseconds;
    if (capMs <= 0) return Duration.zero;
    // raw = base × 2^retryIndex；用倍增代替 `1 << retryIndex` 以避免大索引
    // 移位溢出，且一旦达到封顶即可停下。
    final index = retryIndex < 0 ? 0 : retryIndex;
    var rawMs = baseMs;
    for (var i = 0; i < index && rawMs < capMs; i++) {
      rawMs *= 2;
    }
    final cappedMs = min(rawMs, capMs);
    // 抖动：在 [0.8c, 1.2c] 之间均匀取样，保持毫秒精度。
    final lowMs = cappedMs * (1 - jitterRatio);
    final span = cappedMs * 2 * jitterRatio;
    final nextInt = randomInt ?? Random().nextInt;
    final maxOffset = span.round();
    final draw = nextInt(maxOffset + 1) ?? 0;
    // 注入实现只约定 [0, max)（如返回 max 即越界）；收敛到抖动边界内，
    // 保证结果不突破 [0.8c, 1.2c] 的验收区间。
    final offset = min(max(draw, 0), maxOffset);
    return Duration(milliseconds: (lowMs + offset).round());
  }
}

/// 发现页逐源加载策略：30s 超时、最多重试 2 次、退避基数 500ms
/// （指数退避 + ±20% 抖动，封顶 8s）。
const ParserRetryPolicy exploreParserRetryPolicy = ParserRetryPolicy(
  timeout: Duration(seconds: 30),
  maxRetries: 2,
  retryDelay: Duration(milliseconds: 500),
);

/// 搜索逐源策略：30s 超时、最多重试 1 次、退避基数 500ms
/// （指数退避 + ±20% 抖动，封顶 8s）。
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
///   归类为可重试；其 message 带预算毫秒与 [phase]（如
///   `解析超时（超过 30000ms，phase=explore）`），便于与 JS 执行预算超时
///   （由 JS 引擎给出自己的文案）在日志里区分；
/// - 非 [ParserException] 的异常（如 StateError）不重试，原样抛出给调用方；
/// - [shouldRetry] 返回 false 时立即停止（用于加载代次 / 页面已销毁等竞态守卫），
///   此时返回已发生的失败结果；
/// - 每次重试前的等待由 [ParserRetryPolicy.delayForRetry] 计算（指数退避 +
///   抖动 + 封顶）；[wait] 可注入替代 [Future.delayed]，[randomInt] 可注入
///   随机源以便测试复现，等待时长为零时不调用 [wait]。
Future<ParserRetryOutcome<T>> runWithParserRetry<T>(
  Future<T> Function() action, {
  ParserRetryPolicy policy = const ParserRetryPolicy(),
  String phase = '',
  bool Function()? shouldRetry,
  Future<void> Function(Duration duration)? wait,
  int? Function(int max)? randomInt,
}) async {
  final waitFor =
      wait ?? (Duration duration) => Future<void>.delayed(duration);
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
        message: _timeoutMessage(policy.timeout, phase),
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
    final delay = policy.delayForRetry(retries, randomInt: randomInt);
    if (delay > Duration.zero) {
      await waitFor(delay);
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

/// 逐源超时文案：带毫秒预算与阶段；[phase] 为空（未指定阶段）时省略阶段
/// 片段，保持 `解析超时（超过 30000ms）` 的既有可读形态。
String _timeoutMessage(Duration timeout, String phase) {
  final budget = '超过 ${timeout.inMilliseconds}ms';
  final label = phase.trim();
  if (label.isEmpty) return '解析超时（$budget）';
  return '解析超时（$budget，phase=$label）';
}
