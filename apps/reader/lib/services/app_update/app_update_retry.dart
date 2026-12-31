/// 应用更新失败自动重试的纯逻辑状态机（无 Timer、无 IO，时间由调用方注入）。
///
/// 语义约定：
/// - 首次失败后最多自动重试 [appUpdateMaxRetries]（3）次，等待序列为
///   [appUpdateRetryDelays]（2s / 5s / 10s）：第 1 次失败后等待 2s、第 2 次
///   失败后等待 5s、第 3 次失败后等待 10s；第 3 次自动重试再次失败即耗尽，
///   此后不再自动重试，改为手动重试。
/// - [AppUpdateRetryState.retryCount] 记录已消耗的自动重试次数（0..3）；
///   [AppUpdateRetryState.nextRetryAt] 非空表示处于等待窗口，到点后允许立即
///   尝试一次。
/// - 等待窗口到期后的「立即尝试」不增加 retryCount、不重置预算，也不清除
///   `nextRetryAt`：只有再次失败时才通过 [AppUpdateRetry.onFailure] 消耗下一次
///   预算并设置新的等待时间；成功走 [AppUpdateRetry.onSuccess] 重置；取消走
///   [AppUpdateRetry.onCancel] 清除等待。这样即使尝试结果落盘前应用重启，
///   恢复后仍能立即续试，不会丢失这次重试机会。
/// - 取消等待只清除 `nextRetryAt`，不恢复已消耗的 `retryCount`；只有成功才重置
///   重试预算。
/// - 状态可直接序列化为 `retryCount` / `nextRetryAt`（Unix 毫秒整数）两个 JSON
///   字段，与 `AppUpdatePersistedState` 的持久化字段互通。
library;

/// 首次失败后最多自动重试的次数。
const int appUpdateMaxRetries = 3;

/// 第 1 / 2 / 3 次自动重试前的等待时间。
const List<Duration> appUpdateRetryDelays = <Duration>[
  Duration(seconds: 2),
  Duration(seconds: 5),
  Duration(seconds: 10),
];

const Object _unset = Object();

/// 重试决策的动作类型。
enum AppUpdateRetryAction {
  /// 等待窗口已到期，立即尝试一次（不增加 `retryCount`、不重置预算）。
  retryNow,

  /// 需要等待 [AppUpdateRetryDecision.wait] 后再次尝试。
  wait,

  /// 自动重试预算耗尽，停止自动重试，改为手动重试。
  exhausted,

  /// 当前没有待处理的重试。
  none,
}

/// 自动重试状态（不可变）。
///
/// [retryCount] 取值 0..3，表示已消耗的自动重试次数；[nextRetryAt] 非空表示
/// 正在等待下一次自动重试的时间点（UTC）。
class AppUpdateRetryState {
  const AppUpdateRetryState({this.retryCount = 0, this.nextRetryAt})
    : assert(retryCount >= 0 && retryCount <= appUpdateMaxRetries);

  /// 自动重试的最大次数（3）。
  static const int maxRetries = appUpdateMaxRetries;

  /// 初始状态：未消耗任何重试次数，也不在等待中。
  static const AppUpdateRetryState initial = AppUpdateRetryState();

  /// 已消耗的自动重试次数（0..3）。
  final int retryCount;

  /// 下一次自动重试的时间点；`null` 表示当前没有等待中的自动重试。
  final DateTime? nextRetryAt;

  /// 是否处于等待窗口（`nextRetryAt` 非空）。
  bool get isWaiting => nextRetryAt != null;

  /// 是否仍有未消耗的自动重试预算。
  bool get hasBudget => retryCount < maxRetries;

  /// 是否已彻底耗尽：预算用完（`retryCount == 3`）且没有等待中的重试。
  ///
  /// 注意 `retryCount == 3` 且 `nextRetryAt` 非空表示第 3 次自动重试已排期等待，
  /// 尚未耗尽；若该次重试取消（[AppUpdateRetry.onCancel]）则变为耗尽。
  bool get isExhausted => retryCount >= maxRetries && nextRetryAt == null;

  /// 剩余可用的自动重试次数（0..3）。
  int get remainingAttempts => maxRetries - retryCount;

  /// 复制并覆盖指定字段；对可空字段传 `null` 表示清空，省略表示保持不变。
  AppUpdateRetryState copyWith({
    int? retryCount,
    Object? nextRetryAt = _unset,
  }) => AppUpdateRetryState(
    retryCount: retryCount ?? this.retryCount,
    nextRetryAt: identical(nextRetryAt, _unset)
        ? this.nextRetryAt
        : nextRetryAt as DateTime?,
  );

  /// 序列化为 JSON 字段：`retryCount` 整数、`nextRetryAt` Unix 毫秒整数或 null。
  Map<String, Object?> toJson() => <String, Object?>{
    'retryCount': retryCount,
    'nextRetryAt': nextRetryAt?.millisecondsSinceEpoch,
  };

  /// 从 JSON 字段反序列化。
  ///
  /// 缺失或 `null` 的字段使用安全默认（`retryCount = 0`、`nextRetryAt = null`）；
  /// 未知字段忽略；类型不符或 `retryCount` 超出 0..3 抛出 [FormatException]。
  /// `nextRetryAt` 以 Unix 毫秒整数解码为 UTC 时间。
  factory AppUpdateRetryState.fromJson(Map<String, Object?> json) {
    final rawCount = json['retryCount'];
    final int retryCount;
    if (rawCount == null) {
      retryCount = 0;
    } else if (rawCount is int && rawCount >= 0 && rawCount <= maxRetries) {
      retryCount = rawCount;
    } else {
      throw FormatException(
        '字段 retryCount 必须是 0..$maxRetries 的整数，实际为 $rawCount '
        '(${rawCount.runtimeType})',
      );
    }
    final rawNext = json['nextRetryAt'];
    final DateTime? nextRetryAt;
    if (rawNext == null) {
      nextRetryAt = null;
    } else if (rawNext is int) {
      nextRetryAt = DateTime.fromMillisecondsSinceEpoch(rawNext, isUtc: true);
    } else {
      throw FormatException(
        '字段 nextRetryAt 必须是 Unix 毫秒整数或 null，实际为 ${rawNext.runtimeType}',
      );
    }
    return AppUpdateRetryState(
      retryCount: retryCount,
      nextRetryAt: nextRetryAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppUpdateRetryState &&
      other.retryCount == retryCount &&
      other.nextRetryAt?.millisecondsSinceEpoch ==
          nextRetryAt?.millisecondsSinceEpoch;

  @override
  int get hashCode =>
      Object.hash(retryCount, nextRetryAt?.millisecondsSinceEpoch);

  @override
  String toString() =>
      'AppUpdateRetryState(retryCount: $retryCount, nextRetryAt: $nextRetryAt)';
}

/// 一次重试状态转移的结果。
class AppUpdateRetryDecision {
  const AppUpdateRetryDecision({
    required this.action,
    required this.state,
    this.wait,
  }) : assert((action == AppUpdateRetryAction.wait) == (wait != null));

  /// 决策动作。
  final AppUpdateRetryAction action;

  /// 转移后的状态（调用方应将其持久化）。
  final AppUpdateRetryState state;

  /// 仅当 [action] 为 [AppUpdateRetryAction.wait] 时为剩余等待时长。
  final Duration? wait;

  bool get isRetryNow => action == AppUpdateRetryAction.retryNow;

  bool get isWait => action == AppUpdateRetryAction.wait;

  bool get isExhausted => action == AppUpdateRetryAction.exhausted;

  bool get isNone => action == AppUpdateRetryAction.none;

  @override
  bool operator ==(Object other) =>
      other is AppUpdateRetryDecision &&
      other.action == action &&
      other.state == state &&
      other.wait == wait;

  @override
  int get hashCode => Object.hash(action, state, wait);

  @override
  String toString() =>
      'AppUpdateRetryDecision(action: $action, state: $state, wait: $wait)';
}

/// 自动重试状态机的纯函数入口（全部方法无副作用、不持有状态）。
abstract final class AppUpdateRetry {
  /// 首次失败后最多自动重试的次数（3）。
  static const int maxRetries = appUpdateMaxRetries;

  /// 第 1 / 2 / 3 次自动重试前的等待时间（2s / 5s / 10s）。
  static const List<Duration> delays = appUpdateRetryDelays;

  /// 初始状态（预算未消耗、无等待）。
  static const AppUpdateRetryState initialState = AppUpdateRetryState.initial;

  /// 耗尽状态：`retryCount == 3` 且无等待。
  static const AppUpdateRetryState exhaustedState = AppUpdateRetryState(
    retryCount: maxRetries,
  );

  /// 一次自动重试失败（或首次失败）时调用。
  ///
  /// - `retryCount < 3`：消耗一次预算，`retryCount + 1`，并令
  ///   `nextRetryAt = now + delays[旧 retryCount]`（即 2s / 5s / 10s），返回
  ///   [AppUpdateRetryAction.wait] 决策与等待时长；
  /// - `retryCount >= 3`：预算已耗尽，返回 [AppUpdateRetryAction.exhausted]，
  ///   状态为 [exhaustedState]（清除可能残留的等待时间）。
  static AppUpdateRetryDecision onFailure(
    DateTime now,
    AppUpdateRetryState state,
  ) {
    if (state.retryCount >= maxRetries) {
      return const AppUpdateRetryDecision(
        action: AppUpdateRetryAction.exhausted,
        state: exhaustedState,
      );
    }
    final delay = delays[state.retryCount];
    return AppUpdateRetryDecision(
      action: AppUpdateRetryAction.wait,
      state: AppUpdateRetryState(
        retryCount: state.retryCount + 1,
        nextRetryAt: now.add(delay),
      ),
      wait: delay,
    );
  }

  /// 应用启动/回到前台时按当前时间恢复重试状态。
  ///
  /// - 无等待（`nextRetryAt == null`）：返回 [AppUpdateRetryAction.none]；
  /// - 未到期：返回 [AppUpdateRetryAction.wait] 与剩余等待时长；
  /// - 已到期（`now >= nextRetryAt`）：返回 [AppUpdateRetryAction.retryNow]，
  ///   状态保持不变——不增加 `retryCount`、不重置预算；该次尝试若失败，调用方
  ///   需再走 [onFailure] 消耗下一次预算。
  static AppUpdateRetryDecision resume(
    DateTime now,
    AppUpdateRetryState state,
  ) {
    final nextRetryAt = state.nextRetryAt;
    if (nextRetryAt == null) {
      return AppUpdateRetryDecision(
        action: AppUpdateRetryAction.none,
        state: state,
      );
    }
    if (!now.isBefore(nextRetryAt)) {
      return AppUpdateRetryDecision(
        action: AppUpdateRetryAction.retryNow,
        state: state,
      );
    }
    return AppUpdateRetryDecision(
      action: AppUpdateRetryAction.wait,
      state: state,
      wait: nextRetryAt.difference(now),
    );
  }

  /// 操作成功：重置重试预算与等待（等价于 [reset]）。
  static AppUpdateRetryState onSuccess(AppUpdateRetryState state) =>
      AppUpdateRetryState.initial;

  /// 重置到初始状态（预算清零、清除等待）。
  static AppUpdateRetryState reset() => AppUpdateRetryState.initial;

  /// 用户取消等待：只清除 `nextRetryAt`，保留已消耗的 `retryCount`（不恢复预算）。
  static AppUpdateRetryState onCancel(AppUpdateRetryState state) {
    if (state.nextRetryAt == null) return state;
    return AppUpdateRetryState(retryCount: state.retryCount);
  }

  /// 耗尽判定：预算用完且没有等待中的自动重试（见
  /// [AppUpdateRetryState.isExhausted]）。
  static bool isExhausted(AppUpdateRetryState state) => state.isExhausted;

  /// 距下次重试的剩余等待时间；无等待返回 `null`，已到期返回 [Duration.zero]。
  static Duration? remaining(DateTime now, AppUpdateRetryState state) {
    final nextRetryAt = state.nextRetryAt;
    if (nextRetryAt == null) return null;
    final difference = nextRetryAt.difference(now);
    return difference.isNegative ? Duration.zero : difference;
  }
}
