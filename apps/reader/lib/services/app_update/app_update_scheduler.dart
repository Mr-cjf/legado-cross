/// 应用更新自动检查调度器：首帧延迟 / 前台恢复 / 24h 周期触发。
///
/// 只负责调度 [AppUpdateManager.maybeAutoCheck]；24h 节流、到期重试与下载
/// 全部由管理器决定，调度器本身不下载、不安装。
library;

import 'dart:async';

import 'app_update_manager.dart';

/// 自动检查的默认周期（24 小时）。
const Duration appUpdateSchedulerInterval = Duration(hours: 24);

/// 启动后的默认首次检查延迟（3 秒）。
const Duration appUpdateSchedulerInitialDelay = Duration(seconds: 3);

/// 应用更新自动检查调度器。
///
/// 用法：
/// ```dart
/// final scheduler = AppUpdateScheduler(manager: manager);
/// scheduler.start(); // 延迟 3s 首检，之后每 24h 一次
/// // 应用生命周期 resumed 时：
/// scheduler.onAppResumed();
/// // 应用退出时：
/// scheduler.dispose();
/// ```
class AppUpdateScheduler {
  AppUpdateScheduler({
    required this.manager,
    this.interval = appUpdateSchedulerInterval,
    this.initialDelay = appUpdateSchedulerInitialDelay,
    DateTime Function()? now,
    AppUpdateTimerFactory? timerFactory,
  }) : _now = now ?? DateTime.now,
       _timerFactory = timerFactory ?? createAppUpdateTimer;

  /// 被调度的管理器。
  final AppUpdateManager manager;

  /// 两次周期检查之间的间隔，默认 24h。
  final Duration interval;

  /// 启动后的首次检查延迟，默认 3s。
  final Duration initialDelay;

  final DateTime Function() _now;
  final AppUpdateTimerFactory _timerFactory;

  AppUpdateTimerHandle? _timer;
  bool _started = false;
  bool _disposed = false;

  /// 是否已启动且未销毁。
  bool get isStarted => _started && !_disposed;

  /// 是否已销毁。
  bool get isDisposed => _disposed;

  /// 注入时钟的当前时间（供测试断言）。
  DateTime get now => _now();

  /// 启动调度：延迟 [initialDelay] 后首次自动检查，之后每 [interval] 一次。
  ///
  /// 重复调用无效果；销毁后调用无效果。
  void start() {
    if (_disposed || _started) return;
    _started = true;
    _schedule(initialDelay, _onTick);
  }

  /// 应用回到前台：立即触发一次 `maybeAutoCheck`（管理器按 24h 节流与到期重试
  /// 决定实际动作）。
  void onAppResumed() {
    if (_disposed) return;
    unawaited(manager.maybeAutoCheck());
  }

  void _onTick() {
    _timer = null;
    if (_disposed) return;
    unawaited(manager.maybeAutoCheck());
    _schedule(interval, _onTick);
  }

  void _schedule(Duration delay, void Function() callback) {
    _timer?.cancel();
    final duration = delay.isNegative ? Duration.zero : delay;
    _timer = _timerFactory(duration, () {
      if (_disposed) return;
      callback();
    });
  }

  /// 停止调度并取消计时器；不取消管理器正在进行的下载。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
  }
}
