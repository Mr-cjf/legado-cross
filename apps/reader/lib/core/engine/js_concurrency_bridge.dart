/// Legado `java.lock` / `java.singleFlight` / `java.tick` 键控并发与计时桥。
///
/// 契约（当前实现策略，非上游源码复制）：
/// - 三个成员都按字符串键 `name` 隔离；键为空或超过 [defaultMaxNameLength]
///   时按 `E_JS_EXCEPTION` 拒绝，键数量超过 [defaultMaxKeys] 时按
///   `E_RESOURCE_LIMIT` 原子拒绝（不驱逐任何已有键）。
/// - `lock(name, action[, timeoutMs])`：同键互斥。空闲时在当前 JS 调用栈内
///   同步执行 `action`：同步结果直接作为返回值返回（保持 Legado 的同步语义），
///   `action` 返回 Promise 时占用锁直到该 Promise 完成并原样返回该 Promise；
///   键被占用时返回 Promise，按到达顺序等待前一个 `action` 结束后再执行，
///   等待超过 `timeoutMs`（默认 15000ms，受同一执行预算约束）以
///   `E_HOST_TIMEOUT` 拒绝 Promise。`action` 同步抛出的异常原样传播，不重放。
/// - `singleFlight(name, action[, timeoutMs])`：同键去重。键空闲时执行
///   `action`（同步结果直接返回，Promise 结果原样返回并在完成后清理键）；
///   键在途时复用该在途结果，不重复执行 `action`，等待超过 `timeoutMs`
///   以 `E_HOST_TIMEOUT` 拒绝 Promise；在途调用失败时等待者收到同一拒绝。
///   在途调用结束后键立即释放，下一次调用重新执行 `action`。
/// - `tick(name)`：键控计时。返回距上次同键 `tick` 经过的毫秒数（单调时钟，
///   首次调用返回 0）并刷新该键的时间戳。
/// - 兼容两种参数顺序：`(name, action[, timeoutMs])`（主形态，见
///   `host-api-gap.md`）与 `(name, timeoutMs, action)`；`timeoutMs` 必须是
///   有限正数且不超过 [maxTimeoutMs]。
/// - 同键重入（`action` 内部再次以同一键调用 `lock` / `singleFlight`）不在
///   本桥保证范围内，会等待自身而挂起；脚本应避免这种写法。
/// - 脱敏诊断：所有拒绝都通过 `onError` 上报 `(错误码, 固定成员名)`，
///   不包含键名、action 源码或宿主异常文本；关闭（[close]）或执行停止后
///   不再结算挂起的 Promise、不再排空微任务，迟到结果被丢弃。
library;

import 'dart:async';

import 'package:js_interpreter/js_interpreter.dart';

import '../contracts/rule_engine.dart';
import 'js_execution_context.dart';

/// 单个 `action` 调用参数。
typedef _ActionCall = ({String name, JSFunction action, Duration timeout});

class JsConcurrencyBridge {
  JsConcurrencyBridge({
    required this.interpreter,
    required this.execution,
    required this.onError,
    Duration defaultTimeout = const Duration(seconds: 15),
    this.maxKeys = defaultMaxKeys,
    this.maxNameLength = defaultMaxNameLength,
  }) : _defaultTimeout = defaultTimeout > _maxTimeout
           ? _maxTimeout
           : defaultTimeout {
    unawaited(execution.stopped.then((_) => close()));
  }

  /// 默认每个求值最多使用的键数（lock / singleFlight / tick 各自计数）。
  static const int defaultMaxKeys = 128;

  /// 默认键名最大长度（字符）。
  static const int defaultMaxNameLength = 256;

  /// 允许的最大等待超时（毫秒）。
  static const int maxTimeoutMs = 60000;

  /// 默认等待超时（毫秒）。
  static const int defaultTimeoutMs = 15000;

  static const Duration _maxTimeout = Duration(milliseconds: maxTimeoutMs);

  /// 当前求值使用的纯 Dart JS 解释器。
  final JSInterpreter interpreter;

  /// 本次求值的共享执行预算。
  final JsExecutionContext execution;

  /// 脱敏诊断回调：只收到 `(错误码, 固定成员名)`。
  final void Function(String code, String member) onError;
  final Duration _defaultTimeout;
  final int maxKeys;
  final int maxNameLength;

  final Stopwatch _clock = Stopwatch()..start();
  final Map<String, Future<void>> _tails = <String, Future<void>>{};
  final Map<String, Future<JSValue>> _flights = <String, Future<JSValue>>{};
  final Map<String, int> _ticks = <String, int>{};
  JSRuntime? _runtime;
  bool _closed = false;

  /// 是否已调用 [close]。
  bool get isClosed => _closed;

  /// 构造 `java` 对象上可合并的成员表：`lock` / `singleFlight` / `tick`。
  Map<String, JSNativeFunction> bridgeFor() => <String, JSNativeFunction>{
    'lock': JSNativeFunction(functionName: 'lock', nativeImpl: _lock),
    'singleFlight': JSNativeFunction(
      functionName: 'singleFlight',
      nativeImpl: _singleFlight,
    ),
    'tick': JSNativeFunction(functionName: 'tick', nativeImpl: _tick),
  };

  /// 结束本次求值：之后挂起 Promise 不再结算，新调用一律按取消拒绝。
  void close() {
    _closed = true;
  }

  // ------------------------------------------------------------------ 成员

  JSValue _lock(List<JSValue> args) {
    execution.checkActive();
    final runtime = _captureRuntime('lock');
    final parsed = _parseAction(args);
    if (parsed == null) {
      _fail('lock', RuleDiagnosticCode.jsException, 'java.lock 参数无效');
    }
    if (_closed) {
      _fail('lock', RuleDiagnosticCode.cancelled, _cancelledMessage('lock'));
    }
    final existing = _tails[parsed.name];
    if (existing != null) {
      final outer = JSValueFactory.createPromise();
      unawaited(_runAfterLock(outer, parsed, existing));
      return outer;
    }
    if (_tails.length >= maxKeys) {
      _fail('lock', RuleDiagnosticCode.resourceLimit, _limitMessage('lock'));
    }
    // 先占位再执行 action：action 内同步重入同键会看到占用并排队，不会并发。
    final gate = Completer<void>();
    _tails[parsed.name] = gate.future;
    final JSValue result;
    try {
      result = _callAction(runtime, parsed.action);
    } catch (_) {
      _finishGate(parsed.name, gate);
      rethrow;
    }
    if (result is JSPromise && result.state == PromiseState.pending) {
      _watchDone(result, runtime, () => _finishGate(parsed.name, gate));
      return result;
    }
    _finishGate(parsed.name, gate);
    return result;
  }

  JSValue _singleFlight(List<JSValue> args) {
    execution.checkActive();
    final runtime = _captureRuntime('singleFlight');
    final parsed = _parseAction(args);
    if (parsed == null) {
      _fail(
        'singleFlight',
        RuleDiagnosticCode.jsException,
        'java.singleFlight 参数无效',
      );
    }
    if (_closed) {
      _fail(
        'singleFlight',
        RuleDiagnosticCode.cancelled,
        _cancelledMessage('singleFlight'),
      );
    }
    final existing = _flights[parsed.name];
    if (existing != null) {
      final outer = JSValueFactory.createPromise();
      unawaited(_waitFlight(outer, parsed, existing));
      return outer;
    }
    if (_flights.length >= maxKeys) {
      _fail(
        'singleFlight',
        RuleDiagnosticCode.resourceLimit,
        _limitMessage('singleFlight'),
      );
    }
    final completer = Completer<JSValue>();
    // 没有等待者时也要消费错误，避免未处理异步错误。
    completer.future.ignore();
    _flights[parsed.name] = completer.future;
    final JSValue result;
    try {
      result = _callAction(runtime, parsed.action);
    } catch (error) {
      if (!completer.isCompleted) completer.completeError(_failureValue(error));
      _finishFlight(parsed.name, completer);
      rethrow;
    }
    if (result is JSPromise) {
      _watchValue(
        result,
        runtime,
        (value) {
          if (!completer.isCompleted) completer.complete(value);
          _finishFlight(parsed.name, completer);
        },
        (error) {
          if (!completer.isCompleted) completer.completeError(error);
          _finishFlight(parsed.name, completer);
        },
      );
      return result;
    }
    if (!completer.isCompleted) completer.complete(result);
    _finishFlight(parsed.name, completer);
    return result;
  }

  JSValue _tick(List<JSValue> args) {
    execution.checkActive();
    if (args.length != 1 || args[0] is! JSString) {
      _fail('tick', RuleDiagnosticCode.jsException, 'java.tick 参数无效');
    }
    final name = (args[0] as JSString).value;
    if (name.isEmpty || name.length > maxNameLength) {
      _fail('tick', RuleDiagnosticCode.jsException, 'java.tick 参数无效');
    }
    if (!_ticks.containsKey(name) && _ticks.length >= maxKeys) {
      _fail('tick', RuleDiagnosticCode.resourceLimit, _limitMessage('tick'));
    }
    final now = _clock.elapsedMilliseconds;
    final last = _ticks[name];
    _ticks[name] = now;
    if (last == null) return JSValueFactory.number(0);
    return JSValueFactory.number(now - last);
  }

  // ------------------------------------------------------------ 排队与等待

  Future<void> _runAfterLock(
    JSPromise outer,
    _ActionCall parsed,
    Future<void> previous,
  ) async {
    final runtime = _runtime;
    if (runtime == null) {
      _rejectOuter(
        outer,
        _errorValue(
          RuleDiagnosticCode.jsException,
          _failedMessage('lock'),
        ),
      );
      return;
    }
    try {
      await _waitWithBudget<void>(previous, parsed.timeout);
    } on TimeoutException {
      onError(RuleDiagnosticCode.hostTimeout, 'lock');
      _rejectOuter(
        outer,
        _errorValue(RuleDiagnosticCode.hostTimeout, _timeoutMessage('lock')),
      );
      return;
    } catch (_) {
      _rejectOuter(
        outer,
        _errorValue(RuleDiagnosticCode.cancelled, _cancelledMessage('lock')),
      );
      return;
    }
    if (_closed || !execution.isActive) {
      _rejectOuter(
        outer,
        _errorValue(RuleDiagnosticCode.cancelled, _cancelledMessage('lock')),
      );
      return;
    }
    final gate = Completer<void>();
    _tails[parsed.name] = gate.future;
    final JSValue result;
    try {
      result = _callAction(runtime, parsed.action);
    } catch (error) {
      _finishGate(parsed.name, gate);
      _rejectOuter(outer, _exceptionValue(error));
      return;
    }
    if (result is JSPromise && result.state == PromiseState.pending) {
      try {
        final value = await _awaitJs(runtime, result);
        _resolveOuter(outer, value);
      } catch (error) {
        _rejectOuter(outer, _failureValue(error));
      } finally {
        _finishGate(parsed.name, gate);
      }
      return;
    }
    _finishGate(parsed.name, gate);
    if (result is JSPromise && result.state == PromiseState.rejected) {
      _rejectOuter(outer, result.reason ?? JSValueFactory.undefined());
    } else if (result is JSPromise) {
      _resolveOuter(outer, result.value ?? JSValueFactory.undefined());
    } else {
      _resolveOuter(outer, result);
    }
  }

  Future<void> _waitFlight(
    JSPromise outer,
    _ActionCall parsed,
    Future<JSValue> flight,
  ) async {
    try {
      final value = await _waitWithBudget<JSValue>(flight, parsed.timeout);
      _resolveOuter(outer, value);
    } on TimeoutException {
      onError(RuleDiagnosticCode.hostTimeout, 'singleFlight');
      _rejectOuter(
        outer,
        _errorValue(
          RuleDiagnosticCode.hostTimeout,
          _timeoutMessage('singleFlight'),
        ),
      );
    } catch (error) {
      _rejectOuter(outer, _failureValue(error));
    }
  }

  Future<T> _waitWithBudget<T>(Future<T> future, Duration limit) {
    final remaining = execution.remaining;
    final effective = remaining < limit ? remaining : limit;
    if (effective <= Duration.zero) {
      return Future<T>.error(TimeoutException('timeout'));
    }
    return future.timeout(effective);
  }

  // ------------------------------------------------------------ 执行 action

  JSValue _callAction(JSRuntime runtime, JSFunction action) {
    final result = runtime.callFunction(action, const <JSValue>[]);
    _drain(runtime);
    return result;
  }

  /// 等待 JS Promise（非 Promise 直接返回）；注册 then 后驱动微任务。
  Future<JSValue> _awaitJs(JSRuntime runtime, JSValue value) {
    if (value is! JSPromise) return Future<JSValue>.value(value);
    switch (value.state) {
      case PromiseState.fulfilled:
        return Future<JSValue>.value(
          value.value ?? JSValueFactory.undefined(),
        );
      case PromiseState.rejected:
        return Future<JSValue>.error(
          _JsFailure(value.reason ?? JSValueFactory.undefined()),
        );
      case PromiseState.pending:
        break;
    }
    final completer = Completer<JSValue>();
    final resolveCallback = JSNativeFunction(
      functionName: '',
      expectedArgs: 1,
      nativeImpl: (List<JSValue> cbArgs) {
        if (!completer.isCompleted) {
          completer.complete(
            cbArgs.isNotEmpty ? cbArgs[0] : JSValueFactory.undefined(),
          );
        }
        return JSValueFactory.undefined();
      },
    );
    final rejectCallback = JSNativeFunction(
      functionName: '',
      expectedArgs: 1,
      nativeImpl: (List<JSValue> cbArgs) {
        if (!completer.isCompleted) {
          completer.completeError(
            _JsFailure(cbArgs.isNotEmpty ? cbArgs[0] : JSValueFactory.undefined()),
          );
        }
        return JSValueFactory.undefined();
      },
    );
    final thenMethod = value.getProperty('then');
    if (thenMethod is! JSFunction) {
      return Future<JSValue>.error(
        _JsFailure(
          _errorValue(
            RuleDiagnosticCode.jsException,
            '[js] 异步宿主调用失败',
          ),
        ),
      );
    }
    final previous = JSRuntime.current;
    final changed = !identical(previous, runtime);
    if (changed) JSRuntime.setCurrent(runtime);
    try {
      runtime.callFunction(thenMethod, <JSValue>[
        resolveCallback,
        rejectCallback,
      ], value);
      _drain(runtime);
    } catch (error) {
      if (!completer.isCompleted) {
        completer.completeError(_JsFailure(_exceptionValue(error)));
      }
    } finally {
      if (changed && identical(JSRuntime.current, runtime)) {
        JSRuntime.setCurrent(previous);
      }
    }
    return completer.future;
  }

  void _watchDone(JSValue value, JSRuntime runtime, void Function() onDone) {
    unawaited(
      _awaitJs(runtime, value).then<void>(
        (JSValue _) => onDone(),
        onError: (Object _, StackTrace _) => onDone(),
      ),
    );
  }

  void _watchValue(
    JSValue value,
    JSRuntime runtime,
    void Function(JSValue value) onValue,
    void Function(Object error) onError,
  ) {
    unawaited(
      _awaitJs(runtime, value).then<void>(
        (JSValue result) => onValue(result),
        onError: (Object error, StackTrace _) => onError(error),
      ),
    );
  }

  // ---------------------------------------------------------- 锁与在途清理

  void _finishGate(String name, Completer<void> gate) {
    if (identical(_tails[name], gate.future)) _tails.remove(name);
    if (!gate.isCompleted) gate.complete();
  }

  void _finishFlight(String name, Completer<JSValue> completer) {
    if (identical(_flights[name], completer.future)) _flights.remove(name);
  }

  // -------------------------------------------------------------- Promise

  void _resolveOuter(JSPromise promise, JSValue value) =>
      _settle(promise, value: value);

  void _rejectOuter(JSPromise promise, JSValue reason) =>
      _settle(promise, error: reason);

  void _settle(JSPromise promise, {JSValue? value, JSValue? error}) {
    if (_closed || !execution.isActive) return;
    final runtime = _runtime;
    if (runtime == null) return;
    final previous = JSRuntime.current;
    final changed = !identical(previous, runtime);
    if (changed) JSRuntime.setCurrent(runtime);
    try {
      execution.checkActive();
      if (error != null) {
        promise.reject(error);
      } else {
        promise.resolve(value ?? JSValueFactory.undefined());
      }
      if (!_closed && execution.isActive) {
        interpreter.runPendingAsyncTasks();
      }
    } catch (_) {
      // 解释器已释放或结算过程中脚本异常：不再触碰脚本，避免重复执行。
    } finally {
      if (changed && identical(JSRuntime.current, runtime)) {
        JSRuntime.setCurrent(previous);
      }
    }
  }

  // ---------------------------------------------------------------- 工具

  JSRuntime _captureRuntime(String member) {
    final runtime = JSRuntime.current ?? _runtime;
    if (runtime == null) {
      _fail(
        member,
        RuleDiagnosticCode.jsException,
        '[js] 异步宿主调用失败: $member',
      );
    }
    _runtime = runtime;
    return runtime;
  }

  void _drain(JSRuntime runtime) {
    if (_closed || !execution.isActive) return;
    final previous = JSRuntime.current;
    final changed = !identical(previous, runtime);
    if (changed) JSRuntime.setCurrent(runtime);
    try {
      interpreter.runPendingAsyncTasks();
    } catch (_) {
      // 解释器已释放或微任务异常：不再触碰脚本。
    } finally {
      if (changed && identical(JSRuntime.current, runtime)) {
        JSRuntime.setCurrent(previous);
      }
    }
  }

  Never _fail(String member, String code, String message) {
    onError(code, member);
    throw JSException(_errorValue(code, message));
  }

  JSValue _errorValue(String code, String message) =>
      JSValueFactory.object(<String, JSValue>{
        'name': JSValueFactory.string('Error'),
        'message': JSValueFactory.string(message),
        'code': JSValueFactory.string(code),
      });

  JSValue _failureValue(Object error) {
    if (error is _JsFailure) return error.value;
    return _exceptionValue(error);
  }

  JSValue _exceptionValue(Object error) {
    if (error is _JsFailure) return error.value;
    if (error is JSException) return error.value;
    if (error is JSError) {
      return JSValueFactory.object(<String, JSValue>{
        'name': JSValueFactory.string(error.name),
        'message': JSValueFactory.string(error.message),
      });
    }
    return _errorValue(
      RuleDiagnosticCode.jsException,
      '[js] 异步宿主调用失败',
    );
  }

  _ActionCall? _parseAction(List<JSValue> args) {
    if (args.isEmpty || args.length > 3) return null;
    final nameArg = args[0];
    if (nameArg is! JSString) return null;
    final name = nameArg.value;
    if (name.isEmpty || name.length > maxNameLength) return null;
    JSFunction? action;
    JSValue? timeoutArg;
    if (args.length == 2) {
      if (args[1] is JSFunction) {
        action = args[1] as JSFunction;
      } else {
        return null;
      }
    } else if (args.length == 3) {
      if (args[1] is JSFunction &&
          (args[2] is JSNumber || args[2] is JSNull || args[2] is JSUndefined)) {
        action = args[1] as JSFunction;
        timeoutArg = args[2];
      } else if (args[1] is JSNumber && args[2] is JSFunction) {
        timeoutArg = args[1];
        action = args[2] as JSFunction;
      } else {
        return null;
      }
    } else {
      return null;
    }
    var timeout = _defaultTimeout;
    if (timeoutArg != null && timeoutArg is! JSNull && timeoutArg is! JSUndefined) {
      if (timeoutArg is! JSNumber) return null;
      final milliseconds = timeoutArg.value;
      if (!milliseconds.isFinite ||
          milliseconds <= 0 ||
          milliseconds > maxTimeoutMs) {
        return null;
      }
      timeout = Duration(milliseconds: milliseconds.round());
    }
    return (name: name, action: action, timeout: timeout);
  }

  static String _timeoutMessage(String member) =>
      '[js] 异步宿主调用超时: $member';

  static String _cancelledMessage(String member) =>
      '[js] 异步宿主调用已取消: $member';

  static String _failedMessage(String member) => '[js] 异步宿主调用失败: $member';

  static String _limitMessage(String member) =>
      '[js] 异步宿主键数量超出上限: $member';
}

/// 内部失败包装：保留 JS 侧拒绝值（不转换、不读取其文本）。
class _JsFailure {
  const _JsFailure(this.value);

  final JSValue value;
}
