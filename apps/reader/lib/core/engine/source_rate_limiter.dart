import 'dart:async';

/// 解析后的 `concurrentRate` 限速配置。
///
/// 官方公开帮助文档只给出两种写法：`1000`（访问间隔 1 秒）与 `20/60000`
/// （60 秒内访问 20 次），没有定义窗口模型与边界取值。下面的语义依据第三方
/// 对 Legado 运行时行为的机制描述推算（记录 `time` / `accessLimit` /
/// `interval` / `frequency`：发起前若 `now >= time + interval` 则重置
/// `time = now, frequency = 1` 放行；否则若 `frequency < accessLimit` 则
/// `frequency++` 放行；否则等待到 `time + interval` 后重试；`frequency`
/// 只在发起时增加），**未在真机验证**：
///
/// - 单值 `N`：对应 `accessLimit = 1, interval = N`，相邻两次请求的
///   **发起时刻**至少间隔 `N` 毫秒。
/// - `M/N`：对应 `accessLimit = M, interval = N`，是**固定窗口**（不是滑动
///   窗口）：窗口锚定在窗口内首个请求的发起时刻，到 `time + N` 时整体重置；
///   窗口内最多放行 `M` 次，配额内多个请求可并行发起。
/// - **官方文档未定义**的边界取值，此处按上述机制推算（**未在真机验证**）：
///   - 单值 `0`：间隔为 0，`now >= time` 恒成立，每次都重置放行 → 等效不限速；
///   - `M/0`：间隔为 0，每次都重置放行 → 等效不限速（接近不限速）；
///   - `0/N`：`accessLimit = 0`，窗口内 `frequency(1) < 0` 不成立，只放行
///     1 次，窗口到期重置后再放行 1 次 → 实为「每 N ms 放行 1 次」，并非不限速；
///   - 空串 / 非法格式 / 超出 int 范围：`tryParse` 返回 null，运行时按不限速
///     放行（官方未定义校验规则，校验器侧负责拦截）。
///
/// 这里约束的是“发起时刻”而不是“执行期间”，因此多个请求可以在窗口配额内
/// 并行执行。
class ConcurrentRate {
  const ConcurrentRate._({this.intervalMs, this.maxRequests, this.windowMs});

  /// 相邻两次请求的最小间隔（毫秒），单值格式使用。
  final int? intervalMs;

  /// 时间窗口内的最大请求次数，`次数/时间窗口毫秒` 格式使用。
  final int? maxRequests;

  /// 时间窗口长度（毫秒），`次数/时间窗口毫秒` 格式使用。
  final int? windowMs;

  /// 合法格式的同一判定：纯数字，或 `纯数字/纯数字`。
  static final RegExp formatPattern = RegExp(r'^\d+(/\d+)?$');

  /// 格式是否合法（不含语义判断）。校验器与限速器共用同一判定。
  static bool hasValidFormat(String raw) => formatPattern.hasMatch(raw);

  /// 解析配置；格式不合法或为空时返回 null。
  ///
  /// 注意：数值超出 `int` 范围（`int.tryParse` 返回 null）也返回 null，
  /// 调用方应把它当作“无法限速”放行，而不是崩溃。
  static ConcurrentRate? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    if (!formatPattern.hasMatch(raw)) return null;
    final slash = raw.indexOf('/');
    if (slash < 0) {
      final ms = int.tryParse(raw);
      if (ms == null) return null;
      return ConcurrentRate._(intervalMs: ms);
    }
    final count = int.tryParse(raw.substring(0, slash));
    final window = int.tryParse(raw.substring(slash + 1));
    if (count == null || window == null) return null;
    return ConcurrentRate._(maxRequests: count, windowMs: window);
  }

  /// 是否等同不限速。
  ///
  /// 单值 `0` 与 `M/0` 按机制推算为不限速；注意 `0/N` **不是**不限速
  /// （按机制推算为每 N ms 放行 1 次，见类注释）。官方文档未定义这些边界值。
  bool get isUnlimited {
    if (windowMs != null) return windowMs! <= 0;
    return intervalMs == null || intervalMs! <= 0;
  }
}

/// 等待限速许可期间被取消信号中断时抛出。
class SourceRateCancelledException implements Exception {
  const SourceRateCancelledException([this.message = '等待书源限速许可时被取消']);

  final String message;

  @override
  String toString() => 'SourceRateCancelledException: $message';
}

/// 按书源（[sourceKey]，通常为 `bookSourceUrl`）隔离的限速调度器。
///
/// 调度方式为“预约制”：请求到达时按限速规则预约一个最早可发起的时刻，
/// 若该时刻在将来则等待到点后再放行。预约记录按时间自然过期，不存在需要
/// 归还的锁或队列闩锁，因此不会因某个请求被取消、超时或抛异常而导致
/// 该书源后续请求永久排队：
///
/// - 等待期间被取消或超时：撤销本次尚未生效的预约并抛出对应异常；
/// - 请求发起后抛异常：预约已生效，按规则正常过期，不影响后续请求；
/// - 已被取消的预约可能让后续已排队的预约略显保守（启动时刻偏晚），
///   但不会超额发起请求。
///
/// 是否接入由调用方（`SourceParser`）决定。
class SourceRateLimiter {
  SourceRateLimiter({
    DateTime Function()? now,
    void Function(Duration duration, void Function() callback)? schedule,
  }) : _now = now ?? DateTime.now,
       _schedule = schedule ?? _defaultSchedule;

  final DateTime Function() _now;
  final void Function(Duration duration, void Function() callback) _schedule;

  final Map<String, _SourceRateState> _states = <String, _SourceRateState>{};

  static void _defaultSchedule(Duration duration, void Function() callback) {
    Timer(duration, callback);
  }

  /// 在 [sourceKey] 的限速约束下执行 [action]。
  ///
  /// [concurrentRate] 为书源的 `concurrentRate` 原始文本；null、空串、格式
  /// 无法解析或 `isUnlimited` 时不限速。
  ///
  /// [acquireTimeout] 仅限制等待限速许可的时长（不含 [action] 自身耗时）；
  /// [cancelSignal] 完成（成功或报错）即视为取消等待。等待被超时或取消时
  /// 撤销本次预约并抛出 [TimeoutException] / [SourceRateCancelledException]。
  Future<T> run<T>(
    String sourceKey,
    String? concurrentRate,
    Future<T> Function() action, {
    Duration? acquireTimeout,
    Future<void>? cancelSignal,
  }) async {
    await acquire(
      sourceKey,
      concurrentRate,
      timeout: acquireTimeout,
      cancelSignal: cancelSignal,
    );
    return action();
  }

  /// 等待到可以发起下一次请求的时刻；不执行任何动作。
  ///
  /// 取消或超时路径会在抛出前撤销本次预约。请求执行阶段的异常无需归还
  /// 任何资源（预约按时间自然过期）。
  Future<void> acquire(
    String sourceKey,
    String? concurrentRate, {
    Duration? timeout,
    Future<void>? cancelSignal,
  }) async {
    final rate = ConcurrentRate.tryParse(concurrentRate);
    if (rate == null || rate.isUnlimited) return;

    final state = _states.putIfAbsent(sourceKey, _SourceRateState.new);
    final now = _now();
    final reservation = state.reserve(now, rate);
    final wait = reservation.startAt.difference(now);
    if (wait <= Duration.zero) return;

    try {
      if (timeout != null && wait > timeout) {
        throw TimeoutException(
          '等待书源限速许可超时（需等待 ${wait.inMilliseconds}ms，'
          '超时 ${timeout.inMilliseconds}ms）',
          timeout,
        );
      }
      await _wait(wait, cancelSignal);
    } catch (_) {
      state.cancel(reservation);
      rethrow;
    }
  }

  /// 等待 [duration]，若 [cancelSignal] 先完成则以取消异常结束。
  ///
  /// 先完成的预约等待会在后续计时器到期时被忽略，不产生未处理异常。
  Future<void> _wait(Duration duration, Future<void>? cancelSignal) {
    final delay = Completer<void>();
    _schedule(duration, () {
      if (!delay.isCompleted) delay.complete();
    });
    if (cancelSignal == null) return delay.future;
    final cancelled = cancelSignal.then<void>(
      (_) => throw const SourceRateCancelledException(),
      onError: (Object _) => throw const SourceRateCancelledException(),
    );
    return Future.any<void>(<Future<void>>[delay.future, cancelled]);
  }
}

/// 单个书源的预约记录（不保存历史请求内容，只保存发起时刻）。
class _SourceRateState {
  final List<_Reservation> _reservations = <_Reservation>[];

  /// 按 [rate] 预约一个不早于 [now] 的发起时刻。
  ///
  /// 间隔模式（单值 `N`，等价于 `accessLimit = 1, interval = N`）：取 `now`
  /// 与所有未过期预约的 `startAt + 间隔` 的最大值。
  ///
  /// 窗口模式（`M/N`）：**固定窗口**，窗口锚定在窗口内首个请求的发起时刻，
  /// 到 `anchor + window` 时整体重置（机制推算，官方文档未定义窗口模型，
  /// 未在真机验证）。重放既有预约得到当前窗口锚点与已用配额，再把本次请求
  /// 排在其后：配额未满则在 `max(now, 上一预约时刻)` 放行，否则等到
  /// `anchor + window` 并另起新窗口。`maxRequests == 0`（`0/N`）按机制推算
  /// 等效为每 N ms 放行 1 次（官方文档未定义，未在真机验证）。
  _Reservation reserve(DateTime now, ConcurrentRate rate) {
    final intervalMs = rate.intervalMs;
    if (intervalMs != null) {
      final interval = Duration(milliseconds: intervalMs);
      // 已过期的预约不再约束后续请求，清理以防列表无限增长。
      _reservations.removeWhere(
        (r) => !r.startAt.add(interval).isAfter(now),
      );
      var startAt = now;
      for (final r in _reservations) {
        final candidate = r.startAt.add(interval);
        if (candidate.isAfter(startAt)) startAt = candidate;
      }
      final reservation = _Reservation(startAt);
      _reservations.add(reservation);
      return reservation;
    }

    // 固定窗口。`0/N` 按机制推算 `accessLimit = 0` 时每个窗口只放行 1 次，
    // 与 `M = 1` 等价（官方文档未定义，未在真机验证）。
    final window = Duration(milliseconds: rate.windowMs!);
    final maxRequests = rate.maxRequests! <= 0 ? 1 : rate.maxRequests!;
    DateTime windowAnchor = now;
    var hasAnchor = false;
    var count = 0;
    // 按到达顺序（即 `startAt` 非递减顺序）重放既有预约，得到当前窗口状态。
    for (final r in _reservations) {
      final start = r.startAt;
      if (!hasAnchor || !start.isBefore(windowAnchor.add(window))) {
        windowAnchor = start;
        count = 1;
        hasAnchor = true;
      } else if (count < maxRequests) {
        count++;
      } else {
        windowAnchor = start;
        count = 1;
      }
    }

    final DateTime startAt;
    if (!hasAnchor) {
      startAt = now;
      windowAnchor = now;
    } else {
      // 新请求按到达顺序排在既有预约之后，因此不早于最后一个预约的时刻。
      final lastStart = _reservations.last.startAt;
      final effective = now.isAfter(lastStart) ? now : lastStart;
      if (!effective.isBefore(windowAnchor.add(window))) {
        // 窗口已到期：重置 time = now, frequency = 1 并放行。
        startAt = effective;
        windowAnchor = effective;
      } else if (count < maxRequests) {
        // 窗口内仍有配额：frequency++ 并放行。
        startAt = effective;
      } else {
        // 窗口已满：等到 anchor + window，届时重置并另起新窗口。
        startAt = windowAnchor.add(window);
        windowAnchor = startAt;
      }
    }

    final reservation = _Reservation(startAt);
    _reservations.add(reservation);
    // 早于当前窗口锚点的预约不会再约束后续请求，清理以防列表无限增长。
    _reservations.removeWhere((r) => r.startAt.isBefore(windowAnchor));
    return reservation;
  }

  /// 撤销一个尚未到点/被取消的预约，释放其占用的配额。
  void cancel(_Reservation reservation) {
    _reservations.remove(reservation);
  }
}

class _Reservation {
  _Reservation(this.startAt);

  final DateTime startAt;
}
