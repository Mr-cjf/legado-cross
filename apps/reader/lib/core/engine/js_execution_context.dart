import 'dart:async';

enum JsStopReason { cancelled, deadlineExceeded, scopeClosed, disposed }

class JsExecutionStopped implements Exception {
  const JsExecutionStopped(this.reason);

  final JsStopReason reason;

  @override
  String toString() => 'JsExecutionStopped';
}

class JsExecutionScope {
  final Set<JsExecutionContext> _contexts = <JsExecutionContext>{};
  bool _isClosed = false;

  bool get isClosed => _isClosed;

  JsExecutionContext begin({Duration budget = const Duration(seconds: 30)}) {
    if (_isClosed) {
      throw const JsExecutionStopped(JsStopReason.scopeClosed);
    }
    final context = JsExecutionContext._(this, budget);
    _contexts.add(context);
    context._start();
    return context;
  }

  void close() {
    if (_isClosed) return;
    // 先封门；停止上下文时会从集合中注销，因此遍历快照。
    _isClosed = true;
    for (final context in _contexts.toList(growable: false)) {
      context.cancel(JsStopReason.scopeClosed);
    }
  }
}

class JsExecutionContext {
  JsExecutionContext._(this._scope, this._budget);

  final JsExecutionScope _scope;
  final Duration _budget;
  final Stopwatch _clock = Stopwatch();
  final Completer<JsStopReason> _stopped = Completer<JsStopReason>();
  final Set<void Function(JsStopReason)> _stopListeners =
      <void Function(JsStopReason)>{};
  Timer? _deadlineTimer;
  JsStopReason? _stopReason;

  void _start() {
    _clock.start();
    if (_budget <= Duration.zero) {
      cancel(JsStopReason.deadlineExceeded);
      return;
    }
    _deadlineTimer = Timer(_budget, () {
      cancel(JsStopReason.deadlineExceeded);
    });
  }

  void _checkDeadline() {
    if (_stopReason == null && _clock.elapsed >= _budget) {
      cancel(JsStopReason.deadlineExceeded);
    }
  }

  Duration get remaining {
    _checkDeadline();
    if (_stopReason != null) return Duration.zero;
    final value = _budget - _clock.elapsed;
    return value > Duration.zero ? value : Duration.zero;
  }

  bool get isActive {
    _checkDeadline();
    return _stopReason == null;
  }

  JsStopReason? get stopReason {
    _checkDeadline();
    return _stopReason;
  }

  Future<JsStopReason> get stopped {
    _checkDeadline();
    return _stopped.future;
  }

  void checkActive() {
    _checkDeadline();
    final reason = _stopReason;
    if (reason != null) throw JsExecutionStopped(reason);
  }

  void cancel(JsStopReason reason) {
    if (_stopReason != null) return;
    // 首次原因锁定，后续 cancel / dispose 不覆盖它。
    _stopReason = reason;
    _deadlineTimer?.cancel();
    _deadlineTimer = null;
    _clock.stop();
    _scope._contexts.remove(this);
    final listeners = _stopListeners.toList(growable: false);
    _stopListeners.clear();
    _stopped.complete(reason);
    for (final listener in listeners) {
      listener(reason);
    }
  }

  Future<void> sleep(Duration duration) {
    checkActive();
    if (duration <= Duration.zero) return Future<void>.value();

    final result = Completer<void>();
    Timer? timer;
    void onStop(JsStopReason reason) {
      timer?.cancel();
      timer = null;
      if (!result.isCompleted) {
        result.completeError(JsExecutionStopped(reason), StackTrace.current);
      }
    }

    _stopListeners.add(onStop);
    final available = remaining;
    // remaining 的读取也可能同步观察到超时并完成当前等待。
    if (!result.isCompleted) {
      final reachesDeadline = duration >= available;
      final delay = reachesDeadline ? available : duration;
      timer = Timer(delay, () {
        timer = null;
        _stopListeners.remove(onStop);
        if (result.isCompleted) return;
        if (reachesDeadline) cancel(JsStopReason.deadlineExceeded);
        try {
          checkActive();
          result.complete();
        } catch (error, stack) {
          result.completeError(error, stack);
        }
      });
    }
    return result.future;
  }

  /// 仅停止等待，不宣称取消 start 已发起的底层异步操作。
  Future<T> guard<T>(FutureOr<T> Function() start) {
    checkActive();
    final result = Completer<T>();
    void onStop(JsStopReason reason) {
      if (!result.isCompleted) {
        result.completeError(JsExecutionStopped(reason), StackTrace.current);
      }
    }

    _stopListeners.add(onStop);
    // Future.sync 仅调用 start 一次，并统一接住同步异常和异步结果。
    // 即使停止已抢先完成 result，下列监听仍消费迟到的值或异常。
    Future<T>.sync(start).then<void>(
      (value) {
        _stopListeners.remove(onStop);
        if (result.isCompleted) return;
        try {
          checkActive();
          result.complete(value);
        } catch (error, stack) {
          result.completeError(error, stack);
        }
      },
      onError: (Object error, StackTrace stack) {
        _stopListeners.remove(onStop);
        if (result.isCompleted) return;
        try {
          checkActive();
        } catch (stoppedError, stoppedStack) {
          result.completeError(stoppedError, stoppedStack);
          return;
        }
        result.completeError(error, stack);
      },
    );
    // 成功或失败都不自动 dispose，允许同一链继续调用 host。
    return result.future;
  }

  void dispose() {
    cancel(JsStopReason.disposed);
  }
}
