/// 把 Dart `Future` / 异步宿主回调绑定为 JS `Promise` 的独立适配器。
///
/// 背景：`js_interpreter` 的 `setGlobal` 会把普通 Dart 函数包装成同步原生函数，
/// 其返回值经 `fromDart` 处理，`Future` 只会被转成字符串而不会成为 Promise。
/// 因此本适配器不使用 `setGlobal` 包装 Dart 闭包，而是：
///
/// - 通过 [JSNativeFunction]（原生函数）接收 JS 调用与参数；
/// - 每次调用用 `JSValueFactory.createPromise()` 创建真正的 `JSPromise`；
/// - 在宿主 Future 完成后调用 `JSPromise.resolve` / `JSPromise.reject`
///   （Promise resolve/reject API）结算，并驱动解释器排空微任务。
///
/// 契约（当前实现策略）：
/// - 每个绑定函数每次被 JS 调用只执行一次 [JsAsyncHandler]，不重试、不重放脚本；
///   参数经 `DartValueConverter.toDartValue` 转成 Dart 值后传入。
/// - 结果支持 `null` / `bool` / `num` / `String` / `List` / `Map` / 已是
///   [JSValue] 的值；其他类型按脱敏失败拒绝 Promise，不调用其 `toString()`。
/// - 超时只拒绝 JS Promise，不取消宿主 Future；超时后迟到的结果或异常直接丢弃。
/// - 异常脱敏：拒绝值只含固定文案、绑定成员名（静态配置，非参数）与错误码，
///   不包含宿主异常文本、堆栈、参数或 URL；`onError` 只收到 `(错误码, 成员名)`，
///   可选的 `onErrorWithReason` 额外收到稳定内部原因码（仅枚举值）。
/// - [close] 幂等：注入执行上下文时仅取消定时器、清理挂起表，不恢复 VM、
///   不结算 Promise 或排空微任务；由 execution.guard 停止外层等待。
///   未注入上下文的旧调用保持拒绝挂起 Promise 的兼容行为。
///   两条路径均不重放 handler，并消费迟到 Future 的结果或异常。
library;

import 'dart:async';

import 'package:js_interpreter/js_interpreter.dart';

import '../contracts/rule_engine.dart';
import 'js_execution_context.dart';

/// 异步宿主回调：参数为 JS 实参转换后的 Dart 值，可同步或异步返回结果。
typedef JsAsyncHandler = FutureOr<Object?> Function(List<Object?> args);

/// 宿主桥异常的稳定错误码接口。
///
/// 桥处理函数抛出实现该接口的异常时，[JsAsyncHost] 用其 [code] 作为 JS
/// Promise 的拒绝错误码（而不是一律 `E_JS_EXCEPTION`）；错误消息仍使用
/// 固定文案，不包含异常文本或参数。
abstract interface class JsAsyncHostCodedError {
  /// 固定错误码（取自 [RuleDiagnosticCode] 或桥内部码）。
  String get code;
}

/// 宿主桥异常在既有桥内部码之外另带「对外诊断码」的可选接口。
///
/// 实现该接口的异常，[JsAsyncHost] 优先使用 [diagnosticCode] 作为 JS
/// Promise 的拒绝错误码（取自 [RuleDiagnosticCode]），从而把网络 / 超时 /
/// 权限拒绝等桥梁错误归类为对应诊断码，同时保留异常自身的既有内部错误码
/// （`code`，如 `'timeout'` / `'transport_failed'`）。
abstract interface class JsAsyncHostDiagnosticError {
  /// 对外诊断码（取自 [RuleDiagnosticCode]）。
  String get diagnosticCode;

  /// 内部原因码（稳定枚举值；不含异常文本、URL 或参数）。
  ///
  /// 随 `onErrorWithReason` 传给上层用于日志显示与诊断去重，不进入 JS 错误。
  String get reasonCode;
}

/// 单个脚本执行期间把异步宿主方法绑定为 JS Promise 的适配器。
///
/// 典型集成方式（由调用方负责将 [bindAll] 合并进宿主对象并改用异步求值）：
///
/// ```dart
/// final asyncHost = JsAsyncHost(
///   interpreter: interpreter,
///   timeout: const Duration(seconds: 20),
///   onError: onHostError,
/// );
/// interpreter.setGlobal('java', <String, dynamic>{
///   ...buildJsSyncJavaBridge(onError: onHostError),
///   ...asyncHost.bindAll(<String, JsAsyncHandler>{
///     'ajax': (args) async => fetchText(args),
///   }),
/// });
/// try {
///   final value = await interpreter.evalAsyncToDart(code);
/// } finally {
///   asyncHost.close();
/// }
/// ```
class JsAsyncHost {
  JsAsyncHost({
    required this.interpreter,
    this.timeout = const Duration(seconds: 30),
    this.maxPending = 32,
    this.onError,
    this.onErrorWithReason,
    this.execution,
  }) {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', '必须大于 0');
    }
    if (maxPending <= 0) {
      throw ArgumentError.value(maxPending, 'maxPending', '必须大于 0');
    }
    final context = execution;
    if (context != null) {
      unawaited(context.stopped.then((_) => close()));
    }
  }

  /// 当前求值使用的纯 Dart JS 解释器。
  final JSInterpreter interpreter;

  /// `bind` 未显式指定时的默认单次调用超时时间。
  final Duration timeout;

  /// 同时挂起的异步调用上限；超出时以资源超限拒绝 Promise。
  final int maxPending;

  /// 脱敏诊断回调：只收到 `(错误码, 成员名)`，不含异常文本与参数。
  final void Function(String code, String member)? onError;

  /// 可选详细诊断回调：只收到 `(错误码, 成员名, 内部原因码)`。
  ///
  /// [reasonCode] 仅在宿主桥提供稳定内部原因码时非空（如 HTTP 桥的
  /// `destination_unverified`），否则为 null；不含异常文本、URL 或参数。
  /// 与 [onError] 各自独立调用，原两参 [onError] 保持兼容。
  final void Function(String code, String member, String? reasonCode)?
  onErrorWithReason;

  /// 可选共享预算；停止后不再恢复 VM、结算 Promise 或排空微任务。
  final JsExecutionContext? execution;

  final Map<int, _PendingCall> _pending = <int, _PendingCall>{};
  int _nextCallId = 0;
  bool _closed = false;

  /// 是否已调用 [close]。
  bool get isClosed => _closed;

  /// 当前挂起（尚未结算）的异步调用数。
  int get pendingCount => _pending.length;

  /// 把 [handler] 绑定为原生 JS 函数：JS 调用时立即返回 `Promise`。
  ///
  /// [member] 仅用于脱敏错误文案与诊断；每次 JS 调用执行一次 [handler]，
  /// 其 Future 完成后 resolve 为转换后的结果，失败/超时则 reject 为脱敏错误。
  JSNativeFunction bind(
    String member,
    JsAsyncHandler handler, {
    Duration? timeout,
  }) {
    if (member.isEmpty) {
      throw ArgumentError.value(member, 'member', '不能为空');
    }
    final effectiveTimeout = timeout ?? this.timeout;
    if (effectiveTimeout <= Duration.zero) {
      throw ArgumentError.value(effectiveTimeout, 'timeout', '必须大于 0');
    }
    return JSNativeFunction(
      functionName: member,
      nativeImpl: (List<JSValue> args) =>
          _invoke(member, handler, args, effectiveTimeout),
    );
  }

  /// 批量绑定；返回值可直接并入 `setGlobal` 的宿主对象映射
  /// （`fromDart` 会原样保留已是 [JSValue] 的原生函数）。
  Map<String, JSNativeFunction> bindAll(
    Map<String, JsAsyncHandler> handlers, {
    Duration? timeout,
  }) {
    final bindings = <String, JSNativeFunction>{};
    for (final entry in handlers.entries) {
      bindings[entry.key] = bind(entry.key, entry.value, timeout: timeout);
    }
    return bindings;
  }

  /// 关闭并清理；有执行上下文时不结算 Promise 或排空微任务。
  ///
  /// 幂等；不重放脚本、不重新执行 handler。关闭后调用绑定函数或迟到的
  /// Future 完成都不会触碰宿主逻辑，迟到的结果/异常被静默丢弃。
  void close() {
    if (_closed) return;
    _closed = true;
    if (_pending.isEmpty) return;
    final calls = _pending.values.toList(growable: false);
    _pending.clear();
    for (final call in calls) {
      if (call.settled) continue;
      call.settled = true;
      call.timer?.cancel();
      if (execution != null) continue;
      _report(RuleDiagnosticCode.cancelled, call.member);
      final error = _makeError(
        call.runtime,
        RuleDiagnosticCode.cancelled,
        _cancelledMessage(call.member),
      );
      _settlePromise(call, rejectReason: error, drain: false);
    }
    if (execution != null) return;
    try {
      interpreter.runPendingAsyncTasks();
    } catch (_) {
      // 解释器可能已被调用方释放：关闭清理不因此抛出。
    }
  }

  JSValue _invoke(
    String member,
    JsAsyncHandler handler,
    List<JSValue> args,
    Duration callTimeout,
  ) {
    execution?.checkActive();
    if (_closed && execution != null) {
      throw const JsExecutionStopped(JsStopReason.disposed);
    }
    final runtime = JSRuntime.current;
    final promise = JSValueFactory.createPromise();

    if (_closed) {
      _report(RuleDiagnosticCode.cancelled, member);
      _rejectImmediately(
        promise,
        runtime,
        RuleDiagnosticCode.cancelled,
        _cancelledMessage(member),
      );
      return promise;
    }
    if (_pending.length >= maxPending) {
      _report(RuleDiagnosticCode.resourceLimit, member);
      _rejectImmediately(
        promise,
        runtime,
        RuleDiagnosticCode.resourceLimit,
        '[js] 异步宿主挂起调用过多: $member',
      );
      return promise;
    }

    final call = _PendingCall(
      id: _nextCallId++,
      member: member,
      promise: promise,
      runtime: runtime,
    );
    _pending[call.id] = call;
    final remaining = execution?.remaining;
    execution?.checkActive();
    final budget = remaining != null && remaining < callTimeout
        ? remaining
        : callTimeout;
    call.timer = Timer(budget, () {
      _fail(call, RuleDiagnosticCode.hostTimeout, _timeoutMessage(member));
    });

    final List<Object?> dartArgs;
    try {
      dartArgs = <Object?>[
        for (final arg in args) DartValueConverter.toDartValue(arg),
      ];
    } catch (_) {
      _fail(call, RuleDiagnosticCode.jsException, _failedMessage(member));
      return promise;
    }

    Future<Object?>.sync(() {
      execution?.checkActive();
      if (_closed) throw const JsExecutionStopped(JsStopReason.disposed);
      return handler(dartArgs);
    }).then(
      (Object? value) {
        if (!_canContinue(call)) return;
        final JSValue converted;
        try {
          converted = _toJsValue(value, <Object>{}, 0);
        } catch (_) {
          _fail(call, RuleDiagnosticCode.jsException, _failedMessage(member));
          return;
        }
        _complete(call, converted);
      },
      onError: (Object error, StackTrace _) {
        if (!_canContinue(call)) return;
        if (error is JsAsyncHostDiagnosticError) {
          // 优先使用对外诊断码（E_HTTP / E_PERMISSION_DENIED 等），并把内部
          // 原因码带给诊断回调；JS 错误消息仍为固定文案。
          _fail(
            call,
            error.diagnosticCode,
            _failedMessage(member),
            reasonCode: error.reasonCode,
          );
          return;
        }
        if (error is JsAsyncHostCodedError) {
          // 桥抛出的脱敏异常自带稳定错误码：保留该码，消息仍用固定文案。
          _fail(call, error.code, _failedMessage(member));
          return;
        }
        _fail(call, RuleDiagnosticCode.jsException, _failedMessage(member));
      },
    );
    return promise;
  }

  bool _canContinue(_PendingCall call) {
    if (call.settled) return false;
    if (_closed || !(execution?.isActive ?? true)) {
      call.settled = true;
      call.timer?.cancel();
      _pending.remove(call.id);
      return false;
    }
    return true;
  }

  void _complete(_PendingCall call, JSValue value) {
    if (!_canContinue(call)) return;
    call.settled = true;
    call.timer?.cancel();
    _pending.remove(call.id);
    _settlePromise(call, resolveValue: value);
  }

  void _fail(
    _PendingCall call,
    String code,
    String message, {
    String? reasonCode,
  }) {
    if (!_canContinue(call)) return;
    call.settled = true;
    call.timer?.cancel();
    _pending.remove(call.id);
    _report(code, call.member, reasonCode);
    try {
      final error = _makeError(call.runtime, code, message);
      _settlePromise(call, rejectReason: error);
    } on JsExecutionStopped {
      // 诊断回调或构造错误值期间也可能耗尽预算；不再恢复 VM。
    }
  }

  void _rejectImmediately(
    JSPromise promise,
    JSRuntime? runtime,
    String code,
    String message,
  ) {
    final call = _PendingCall(
      id: -1,
      member: '',
      promise: promise,
      runtime: runtime,
    )..settled = true;
    final error = _makeError(runtime, code, message);
    _settlePromise(call, rejectReason: error);
  }

  /// 在当前（或捕获的）VM 运行时下结算 Promise，并排空微任务。
  ///
  /// `JSPromise.resolve` / `reject` 依赖 `JSRuntime.current` 注册回调；
  /// 异步完成发生在 JS 执行栈之外，因此必须临时恢复运行时并主动排空任务。
  void _settlePromise(
    _PendingCall call, {
    JSValue? resolveValue,
    JSValue? rejectReason,
    bool drain = true,
  }) {
    if (!(execution?.isActive ?? true) || (_closed && execution != null)) {
      return;
    }
    final runtime = call.runtime;
    if (runtime == null) return;
    final previous = JSRuntime.current;
    final changed = !identical(previous, runtime);
    if (changed) JSRuntime.setCurrent(runtime);
    try {
      execution?.checkActive();
      if (rejectReason != null) {
        call.promise.reject(rejectReason);
      } else {
        call.promise.resolve(resolveValue ?? JSValueFactory.nullValue());
      }
      if (drain && !_closed && (execution?.isActive ?? true)) {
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

  void _report(String code, String member, [String? reasonCode]) {
    final detailed = onErrorWithReason;
    if (detailed != null) {
      try {
        detailed(code, member, reasonCode);
      } catch (_) {
        // 诊断回调异常不影响 Promise 结算。
      }
    }
    final callback = onError;
    if (callback == null) return;
    try {
      callback(code, member);
    } catch (_) {
      // 诊断回调异常不影响 Promise 结算。
    }
  }

  /// 构造脱敏的 JS Error 对象：只含固定文案、静态成员名与稳定错误码。
  ///
  /// 成功构造标准 Error 时把 `stack` 覆写为安全文案，避免泄露引擎内部信息；
  /// 构造失败则退回同名同文案的普通对象。
  JSValue _makeError(JSRuntime? runtime, String code, String message) {
    execution?.checkActive();
    if (execution != null && _closed) {
      throw const JsExecutionStopped(JsStopReason.scopeClosed);
    }
    if (runtime != null) {
      final previous = JSRuntime.current;
      final changed = !identical(previous, runtime);
      if (changed) JSRuntime.setCurrent(runtime);
      try {
        final errorConstructor = runtime.getGlobal('Error');
        if (errorConstructor is JSFunction) {
          JSValue? error;
          try {
            error = runtime.callFunction(errorConstructor, <JSValue>[
              JSValueFactory.string(message),
            ]);
          } catch (_) {
            error = null;
          }
          if (error is JSObject) {
            error.setProperty('code', JSValueFactory.string(code));
            error.setProperty(
              'stack',
              JSValueFactory.string('Error: $message'),
            );
            return error;
          }
        }
      } finally {
        if (changed) JSRuntime.setCurrent(previous);
      }
    }
    return JSValueFactory.object(<String, JSValue>{
      'name': JSValueFactory.string('Error'),
      'message': JSValueFactory.string(message),
      'code': JSValueFactory.string(code),
    });
  }

  static String _timeoutMessage(String member) => '[js] 异步宿主调用超时: $member';

  static String _failedMessage(String member) => '[js] 异步宿主调用失败: $member';

  static String _cancelledMessage(String member) => '[js] 异步宿主调用已取消: $member';

  static const int _maxResultDepth = 32;

  /// 把宿主结果转换成 [JSValue]，拒绝调用未知对象的 `toString()`。
  static JSValue _toJsValue(Object? value, Set<Object> active, int depth) {
    if (value is JSValue) return value;
    if (value == null) return JSValueFactory.nullValue();
    if (value is bool) return JSValueFactory.boolean(value);
    if (value is num) return JSValueFactory.number(value);
    if (value is String) return JSValueFactory.string(value);
    if (value is List) {
      if (depth >= _maxResultDepth || !active.add(value)) {
        throw const FormatException('异步宿主返回值超出深度或含循环引用');
      }
      try {
        return JSValueFactory.array(<JSValue>[
          for (final item in value) _toJsValue(item, active, depth + 1),
        ]);
      } finally {
        active.remove(value);
      }
    }
    if (value is Map) {
      if (depth >= _maxResultDepth || !active.add(value)) {
        throw const FormatException('异步宿主返回值超出深度或含循环引用');
      }
      try {
        final properties = <String, JSValue>{};
        for (final entry in value.entries) {
          properties[entry.key.toString()] = _toJsValue(
            entry.value,
            active,
            depth + 1,
          );
        }
        return JSValueFactory.object(properties);
      } finally {
        active.remove(value);
      }
    }
    throw const FormatException('异步宿主返回值类型不受支持');
  }
}

class _PendingCall {
  _PendingCall({
    required this.id,
    required this.member,
    required this.promise,
    required this.runtime,
  });

  final int id;
  final String member;
  final JSPromise promise;
  final JSRuntime? runtime;
  Timer? timer;
  bool settled = false;
}
