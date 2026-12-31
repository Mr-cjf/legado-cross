import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

/// 主线程停顿回调：入参为相邻两次心跳的间隔毫秒数（严格大于阈值）。
typedef MainThreadStallCallback = void Function(int stallMs);

/// 主线程停顿监测：定时器每 [period] 心跳一次，若相邻心跳间隔超过
/// [threshold]，说明主线程（主 isolate）被长时间占用，记录一条含停顿
/// 毫秒数的日志。
///
/// 判定方式：Dart 的 [Timer] 回调只能在事件循环空闲时执行，主线程被同步
/// 计算阻塞时心跳会延后到达，下一次心跳因此观测到超长间隔。间隔严格大于
/// [threshold] 才记一条；间隔等于阈值不记。
///
/// 日志落点：`SourceOperationLog` 只有实例级 `note` 与 Zone 内静态 `mark`，
/// 没有全局追加入口，故默认经 [debugPrint] 输出 `[主线程停顿] Xms`；需要
/// 接入其它落点时注入 [onStall]（测试同样用注入回调断言）。
///
/// 有界：任意 [logWindow]（默认 30 秒）滑动窗口内最多输出
/// [maxLogsPerWindow]（默认 20）条，持续卡顿时不会刷屏；窗口滑出后恢复记录。
///
/// 生命周期：[start] 幂等启动；[dispose] 幂等停止并释放，之后不再回调，
/// 也不能再 [start]。回调抛出的异常被吞掉，不影响后续心跳。
class MainThreadStallMonitor {
  MainThreadStallMonitor({
    this.period = defaultPeriod,
    this.threshold = defaultThreshold,
    this.maxLogsPerWindow = defaultMaxLogsPerWindow,
    this.logWindow = defaultLogWindow,
    MainThreadStallCallback? onStall,
    DateTime Function()? clock,
  }) : assert(period > Duration.zero, 'period 必须大于 0'),
       assert(!threshold.isNegative, 'threshold 不能为负'),
       assert(maxLogsPerWindow > 0, 'maxLogsPerWindow 必须大于 0'),
       assert(logWindow > Duration.zero, 'logWindow 必须大于 0'),
       _onStall = onStall ?? _debugPrintStall,
       _clock = clock ?? DateTime.now;

  /// 默认心跳周期：500ms。
  static const Duration defaultPeriod = Duration(milliseconds: 500);

  /// 默认停顿阈值：1000ms。
  static const Duration defaultThreshold = Duration(milliseconds: 1000);

  /// 默认单个窗口内最多输出的日志条数：20。
  static const int defaultMaxLogsPerWindow = 20;

  /// 默认日志计数窗口：30 秒。
  static const Duration defaultLogWindow = Duration(seconds: 30);

  /// 心跳周期。
  final Duration period;

  /// 停顿阈值。
  final Duration threshold;

  /// 每个 [logWindow] 内最多输出的日志条数。
  final int maxLogsPerWindow;

  /// 日志计数窗口长度。
  final Duration logWindow;

  final MainThreadStallCallback _onStall;
  final DateTime Function() _clock;

  Timer? _timer;
  DateTime? _lastTickAt;
  final List<DateTime> _emittedLogAt = <DateTime>[];
  bool _disposed = false;

  /// 是否正在监测（[start] 之后且未 [dispose]）。
  bool get isRunning => !_disposed && _timer != null;

  /// 开始监测（幂等）：记录基准时间并启动周期定时器。
  ///
  /// 已 [dispose] 时忽略，不会重新启动。
  void start() {
    if (_disposed || _timer != null) return;
    _lastTickAt = _clock();
    _timer = Timer.periodic(period, _handleTick);
  }

  /// 停止监测并释放（幂等）。之后不再触发任何回调。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _lastTickAt = null;
    _emittedLogAt.clear();
  }

  void _handleTick(Timer timer) {
    if (_disposed) return;
    final now = _clock();
    final previous = _lastTickAt;
    _lastTickAt = now;
    if (previous == null) return;
    final gap = now.difference(previous);
    // 间隔未严格超过阈值（含时钟回拨导致的非正值）不判定为停顿。
    if (gap <= threshold) return;
    if (!_reserveLogSlot(now)) return;
    try {
      _onStall(gap.inMilliseconds);
    } catch (_) {
      // 日志落点异常不得中断监测或影响主线程。
    }
  }

  /// 滑动窗口限流：清掉 [logWindow] 之前的记录，未达上限时占位并返回 true。
  bool _reserveLogSlot(DateTime now) {
    final cutoff = now.subtract(logWindow);
    while (_emittedLogAt.isNotEmpty && !_emittedLogAt.first.isAfter(cutoff)) {
      _emittedLogAt.removeAt(0);
    }
    if (_emittedLogAt.length >= maxLogsPerWindow) return false;
    _emittedLogAt.add(now);
    return true;
  }

  static void _debugPrintStall(int stallMs) {
    debugPrint('[主线程停顿] ${stallMs}ms');
  }
}
