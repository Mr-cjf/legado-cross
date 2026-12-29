/// 书源 `eventListener` 事件分发层（不执行脚本）。
///
/// 已核实依据：
/// - 模型：`apps/reader/lib/core/models/book_source.dart:64,120,163,357`，
///   `eventListener` 是书源顶层布尔字段（默认 false），仅存取与类型校验；
///   书源内部键为 [BookSource.sourceKey]（同址异名书源各不相同）。
/// - 规范：`docs/compat/legado-compat-spec.md:35` 只列出回调事件 `event`
///   的 20 个固定名称；`docs/compat/legado-capability-matrix.md:179` 标注
///   「事件回调未实现，无事件分发与回调执行」。
/// - 因此 docs/compat 未定义：`event` 脚本存放位置与选取规则、函数签名与
///   参数、返回值、各事件触发时机、执行上下文（`book`/`chapter` 等全局）、
///   并发/超时约束、`eventListener=false` 的精确拦截范围。本模块不假设
///   这些未知细节，只落地可独立验收的分发边界，缺口表见下文。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado 的差异在此记录）：
/// - **事件白名单**：只有 [JsSourceEventType] 的 20 个固定事件名可分发；
///   [dispatch] 由枚举类型约束，[dispatchNamed] 对未知名称返回
///   [JsSourceEventDispatchStatus.unknownEvent]，绝不通知订阅者或执行器。
/// - **按书源隔离**：注册、订阅、挂起计数均以 [BookSource.sourceKey]
///   （内部书源键，不是 `bookSourceUrl`）为键；一次分发只读取该源的注册
///   状态、只通知该源的订阅者，不触达任何其他书源。未注册返回
///   `sourceNotRegistered`；模型 `eventListener=false` 返回
///   `listenerDisabled`；两者都不调用任何回调。
/// - **不执行脚本**：本模块不读取、不解析、不执行任何脚本文本，也不引入
///   JS 解释器；上层注入的 [JsSourceEventExecutor] 只收到 [JsSourceEvent]
///   （`sourceKey`、白名单事件类型和调用方提供的不透明 Dart `context`），
///   不接收脚本文本字段。`context` 不解释、不序列化、不进入 JS、不复制。
/// - **有界**：书源注册数、订阅数（每源/全局）、挂起派发数（每源/全局）、
///   执行器调用超时与同步回调嵌套深度均有硬上限，超限即拒绝（不排队、
///   不驱逐、不重试）；挂起指已占用执行器调用配额、等待其完成的派发。
/// - **脱敏诊断**：[onError] 只收到 `(错误码, 固定成员名或事件名)`；成员名
///   只取自 [JsSourceEventType.wireName] 或 `registerSource` /
///   `unregisterSource` / `subscribe` / `dispatch` 常量。不包含异常文本、
///   堆栈、`sourceKey`、`context`、书源 URL 或脚本片段；诊断回调自身抛出
///   的异常被吞掉。
/// - **释放**：[dispose] 幂等：清空注册表与全部订阅、取消全部定时器、以
///   `cancelled` 结算挂起等待、拒绝后续注册/订阅/分发；不取消执行器仍在
///   运行的底层 Future，其迟到结果或异常被静默丢弃。
///
/// 规范缺口表（当前均无法在 docs/compat 中找到依据，本模块一律不假设）：
/// | 缺口 | 本模块处理 |
/// | --- | --- |
/// | `event` 脚本存在书源哪个字段、如何与 jsLib/mainJs 关联 | 不读取脚本；由上层执行器决定 |
/// | `event` 函数签名、参数个数/类型、返回值 | 只传事件名与不透明 `context`，不解释 |
/// | 20 个事件各自触发时机与对应 UI 动作 | 由调用方以 [JsSourceEventType] 触发 |
/// | 回调执行上下文（全局变量、cookie/cache/source 可见性） | 不注入任何 JS 全局，由上层执行器负责 |
/// | 执行超时、并发、失败是否中断业务 | 默认单次等待 30 秒，仅上报 `E_HOST_TIMEOUT`/`E_JS_EXCEPTION`，不中断业务 |
/// | `eventListener=false` 时是否仍记日志/给提示 | 整个分发被拒绝，状态 `listenerDisabled` |
/// | `customButton` 与 `clickCustomButton`/`longClickCustomButton` 关系 | 不做联动，按事件白名单分发 |
library;

import 'dart:async';

import '../contracts/rule_engine.dart';
import '../models/book_source.dart';

/// 默认最多注册的书源数。
const int defaultJsSourceEventMaxSources = 1024;

/// 默认每个书源最多订阅者数。
const int defaultJsSourceEventMaxSubscribersPerSource = 16;

/// 默认全局最多订阅者数。
const int defaultJsSourceEventMaxSubscribersTotal = 1024;

/// 默认全局最多挂起派发数。
const int defaultJsSourceEventMaxPending = 64;

/// 默认每个书源最多挂起派发数。
const int defaultJsSourceEventMaxPendingPerSource = 8;

/// 默认执行器单次调用等待超时。
const Duration defaultJsSourceEventExecutorTimeout = Duration(seconds: 30);

/// 默认同步回调最大嵌套深度（订阅者与执行器的同步段）。
const int defaultJsSourceEventMaxReentrantDepth = 4;

/// 规范（`docs/compat/legado-compat-spec.md:35`）列出的 20 个 `event`
/// 回调名称。新增/改名必须对照规范，不可凭猜测扩充。
enum JsSourceEventType {
  clickBookName('clickBookName'),
  longClickBookName('longClickBookName'),
  clickAuthor('clickAuthor'),
  longClickAuthor('longClickAuthor'),
  clickCustomButton('clickCustomButton'),
  longClickCustomButton('longClickCustomButton'),
  clickShareBook('clickShareBook'),
  clickClearCache('clickClearCache'),
  clickCopyBookUrl('clickCopyBookUrl'),
  clickCopyTocUrl('clickCopyTocUrl'),
  clickCopyPlayUrl('clickCopyPlayUrl'),
  clickBookLabel('clickBookLabel'),
  longClickBookLabel('longClickBookLabel'),
  addBookShelf('addBookShelf'),
  delBookShelf('delBookShelf'),
  saveRead('saveRead'),
  startRead('startRead'),
  endRead('endRead'),
  startShelfRefresh('startShelfRefresh'),
  endShelfRefresh('endShelfRefresh');

  const JsSourceEventType(this.wireName);

  /// 与规范一致的固定名称（也是 `event` 回调名）。
  final String wireName;

  /// 按固定名称精确查找；未知名称返回 null。
  static JsSourceEventType? fromWireName(String name) {
    for (final type in values) {
      if (type.wireName == name) return type;
    }
    return null;
  }
}

/// 已校验的白名单事件 + 书源键 + 调用方不透明上下文。
class JsSourceEvent {
  const JsSourceEvent({
    required this.sourceKey,
    required this.type,
    this.context,
  });

  /// 内部书源键（来自 [BookSource.sourceKey]；同址异名书源各不相同）。
  final String sourceKey;

  /// 白名单事件类型。
  final JsSourceEventType type;

  /// 调用方提供的不透明 Dart 上下文（如书籍/章节标识）。
  ///
  /// 本模块原样透传：不解析、不序列化、不注入 JS、不复制，也不持有或
  /// 回写其中的集合。
  final Object? context;
}

/// 事件订阅回调（同步；异步工作由订阅者自行排队）。
///
/// 回调抛出的同步异常被捕获并以 `E_JS_EXCEPTION` 上报，不中断其他订阅者
/// 或执行器。
typedef JsSourceEventListener = void Function(JsSourceEvent event);

/// 上层注入的回调执行器。
///
/// 只接收白名单 [JsSourceEvent]；上层按 `event.type.wireName` 选择已经过
/// 书源校验的 `event` 回调脚本并执行（脚本载体与签名不在本模块，见缺口表）。
/// 返回值被忽略（规范未定义 `event` 回调返回值）；同步抛出或返回失败
/// Future 以 `E_JS_EXCEPTION` 上报；超过
/// [JsSourceEventDispatcher.executorTimeout] 未完成以 `E_HOST_TIMEOUT` 上报，
/// 迟到结果或异常丢弃。本模块绝不直接执行任何脚本文本。
typedef JsSourceEventExecutor = FutureOr<void> Function(JsSourceEvent event);

/// 单次事件派发结果状态。
enum JsSourceEventDispatchStatus {
  /// 已通知匹配订阅者（若存在），且已调用执行器并等待其成功完成（若注入）。
  dispatched,

  /// 未注入执行器且没有匹配订阅者，未做任何事（不算错误）。
  noTarget,

  /// 事件名不在 20 个固定白名单内（仅 [JsSourceEventDispatcher.dispatchNamed]
  /// 可能返回）；不通知订阅者，也不调用执行器。
  unknownEvent,

  /// 书源未注册；整次分发被拒绝，不调用任何回调。
  sourceNotRegistered,

  /// 书源已注册但模型字段 `eventListener` 为 false；整次分发被拒绝。
  listenerDisabled,

  /// 超过挂起数上限或同步回调嵌套深度上限；整次分发被拒绝。
  resourceLimited,

  /// 分发器已释放；整次分发被拒绝。
  disposed,

  /// 分发器在通知订阅者或等待执行器期间被 [JsSourceEventDispatcher.dispose]
  /// 释放，本次等待被取消。
  cancelled,

  /// 执行器抛出同步异常或返回失败的 Future。
  executorFailed,

  /// 执行器未在 [JsSourceEventDispatcher.executorTimeout] 内完成。
  executorTimeout,
}

/// 单次派发结果（只读快照）。
class JsSourceEventDispatchResult {
  const JsSourceEventDispatchResult({
    required this.status,
    this.listenersNotified = 0,
    this.executorInvoked = false,
  });

  /// 结果状态。
  final JsSourceEventDispatchStatus status;

  /// 已尝试调用的匹配订阅者数（含抛出异常的订阅者）。
  final int listenersNotified;

  /// 是否已调用注入的执行器（调用即计，含失败/超时）。
  final bool executorInvoked;

  /// 是否已成功完成分发（等价于状态为 [JsSourceEventDispatchStatus.dispatched]）。
  bool get isDispatched => status == JsSourceEventDispatchStatus.dispatched;
}

/// 事件订阅句柄；[cancel] 幂等。
///
/// 取消后不再收到事件；[JsSourceEventDispatcher.dispose] 也会把全部句柄
/// 置为失效。已取消的订阅不占订阅配额。
class JsSourceEventSubscription {
  JsSourceEventSubscription._(
    this._dispatcher,
    this.sourceKey,
    this._listener,
    this._events,
  );

  final JsSourceEventDispatcher _dispatcher;

  /// 订阅绑定的内部书源键。
  final String sourceKey;

  final JsSourceEventListener _listener;

  final Set<JsSourceEventType> _events;

  bool _active = true;

  /// 订阅是否仍然有效。
  bool get isActive => _active;

  /// 订阅的事件过滤集合（不可变视图）。
  Set<JsSourceEventType> get events => _events;

  /// 取消订阅（幂等）。不重新触发或重放任何事件。
  void cancel() {
    if (!_active) return;
    _active = false;
    _dispatcher._removeSubscription(this);
  }

  void _deactivate() {
    _active = false;
  }
}

/// 按书源隔离、资源有界的事件分发器；执行器与订阅均由上层注入。
///
/// 不读取、不执行任何脚本文本；见文件头契约与规范缺口表。
class JsSourceEventDispatcher {
  JsSourceEventDispatcher({
    this.executor,
    this.onError,
    this.maxSources = defaultJsSourceEventMaxSources,
    this.maxSubscribersPerSource = defaultJsSourceEventMaxSubscribersPerSource,
    this.maxSubscribersTotal = defaultJsSourceEventMaxSubscribersTotal,
    this.maxPendingEvents = defaultJsSourceEventMaxPending,
    this.maxPendingEventsPerSource = defaultJsSourceEventMaxPendingPerSource,
    this.executorTimeout = defaultJsSourceEventExecutorTimeout,
    this.maxReentrantDepth = defaultJsSourceEventMaxReentrantDepth,
  }) {
    _requirePositive(maxSources, 'maxSources');
    _requirePositive(maxSubscribersPerSource, 'maxSubscribersPerSource');
    _requirePositive(maxSubscribersTotal, 'maxSubscribersTotal');
    _requirePositive(maxPendingEvents, 'maxPendingEvents');
    _requirePositive(maxPendingEventsPerSource, 'maxPendingEventsPerSource');
    _requirePositive(maxReentrantDepth, 'maxReentrantDepth');
    if (executorTimeout <= Duration.zero) {
      throw ArgumentError.value(executorTimeout, 'executorTimeout', '必须大于 0');
    }
  }

  /// 上层注入的回调执行器；为 null 时只通知订阅者。
  final JsSourceEventExecutor? executor;

  /// 脱敏诊断回调：仅 `(错误码, 固定成员名或事件名)`。
  final void Function(String code, String event)? onError;

  /// 最多注册的书源数。
  final int maxSources;

  /// 每个书源最多订阅者数。
  final int maxSubscribersPerSource;

  /// 全局最多订阅者数。
  final int maxSubscribersTotal;

  /// 全局最多挂起派发数。
  final int maxPendingEvents;

  /// 每个书源最多挂起派发数。
  final int maxPendingEventsPerSource;

  /// 单次执行器调用等待超时。
  final Duration executorTimeout;

  /// 同步回调最大嵌套深度。
  final int maxReentrantDepth;

  final Map<String, _SourceRegistration> _sources =
      <String, _SourceRegistration>{};
  final Map<String, List<JsSourceEventSubscription>> _subscriptionsBySource =
      <String, List<JsSourceEventSubscription>>{};
  final Map<int, _PendingDispatch> _pendingById = <int, _PendingDispatch>{};
  final Map<String, int> _pendingPerSource = <String, int>{};
  int _subscriptionTotal = 0;
  int _nextPendingId = 0;
  int _depth = 0;
  bool _disposed = false;

  /// 是否已调用 [dispose]。
  bool get isDisposed => _disposed;

  /// 当前已注册书源数。
  int get registeredSourceCount => _sources.length;

  /// 当前有效订阅总数。
  int get subscriptionCount => _subscriptionTotal;

  /// 当前挂起派发总数。
  int get pendingDispatchCount => _pendingById.length;

  /// 指定书源当前挂起派发数。
  int pendingDispatchCountFor(String sourceKey) =>
      _pendingPerSource[sourceKey] ?? 0;

  /// 指定书源当前活跃订阅数。
  int subscriberCountFor(String sourceKey) =>
      _subscriptionsBySource[sourceKey]?.length ?? 0;

  /// 指定书源是否已注册。
  bool isSourceRegistered(String sourceKey) => _sources.containsKey(sourceKey);

  /// 指定书源是否已注册且 `eventListener` 为 true。
  bool isEventListenerEnabled(String sourceKey) =>
      _sources[sourceKey]?.eventListener ?? false;

  /// 注册（或更新）书源的事件监听状态。
  ///
  /// 只从 [source] 复制 [BookSource.sourceKey] 与 `eventListener`，不持有
  /// 书源对象或脚本/请求头/变量。重复注册同一 `sourceKey` 会更新开关并
  /// 保留既有订阅；已挂起的派发不因停用而中止。
  ///
  /// 释放后、`sourceKey` 空白或超长（[BookSource.maxSourceKeyLength]）、
  /// 或新书源超过 [maxSources] 时返回 false 并按需上报诊断，不改状态。
  bool registerSource(BookSource source) {
    if (_disposed) {
      _report(RuleDiagnosticCode.cancelled, 'registerSource');
      return false;
    }
    final sourceKey = source.sourceKey;
    if (!_isValidSourceKey(sourceKey)) {
      _report(RuleDiagnosticCode.jsException, 'registerSource');
      return false;
    }
    if (!_sources.containsKey(sourceKey) && _sources.length >= maxSources) {
      _report(RuleDiagnosticCode.resourceLimit, 'registerSource');
      return false;
    }
    _sources[sourceKey] = _SourceRegistration(
      eventListener: source.eventListener,
    );
    return true;
  }

  /// 注销书源：移除其注册与全部订阅（订阅句柄随即失效）。
  ///
  /// 该源已在途的挂起派发继续等待至完成/超时（不重放、不新建）；返回
  /// 该 `sourceKey` 此前是否已注册。释放后返回 false。
  bool unregisterSource(String sourceKey) {
    if (_disposed) return false;
    final existed = _sources.remove(sourceKey) != null;
    final subscriptions = _subscriptionsBySource.remove(sourceKey);
    if (subscriptions != null) {
      for (final subscription in subscriptions) {
        subscription._deactivate();
      }
      _subscriptionTotal -= subscriptions.length;
    }
    return existed;
  }

  /// 为指定书源订阅事件；返回句柄，达到上限/已释放时返回 null。
  ///
  /// - `sourceKey` 必须非空白且不超过 [BookSource.maxSourceKeyLength]，
  ///   且不要求已注册（先订阅、后注册亦可在注册后收到事件）；
  /// - [events] 为 null 时订阅全部 20 个白名单事件；空集合抛 [ArgumentError]；
  /// - 每源订阅数、全局订阅数超限或已 [dispose] 时返回 null 并上报诊断。
  JsSourceEventSubscription? subscribe({
    required String sourceKey,
    required JsSourceEventListener listener,
    Set<JsSourceEventType>? events,
  }) {
    if (_disposed) {
      _report(RuleDiagnosticCode.cancelled, 'subscribe');
      return null;
    }
    if (!_isValidSourceKey(sourceKey)) {
      throw ArgumentError('sourceKey 不能为空且不能超过长度上限');
    }
    final filter = Set<JsSourceEventType>.unmodifiable(
      events ?? JsSourceEventType.values,
    );
    if (filter.isEmpty) {
      throw ArgumentError('events 不能为空集合');
    }
    final sourceSubscriptions = _subscriptionsBySource[sourceKey];
    if ((sourceSubscriptions != null &&
            sourceSubscriptions.length >= maxSubscribersPerSource) ||
        _subscriptionTotal >= maxSubscribersTotal) {
      _report(RuleDiagnosticCode.resourceLimit, 'subscribe');
      return null;
    }
    final subscription = JsSourceEventSubscription._(
      this,
      sourceKey,
      listener,
      filter,
    );
    (_subscriptionsBySource[sourceKey] ??= <JsSourceEventSubscription>[]).add(
      subscription,
    );
    _subscriptionTotal++;
    return subscription;
  }

  /// 按枚举事件类型派发一次事件（只影响 [sourceKey] 对应书源）。
  ///
  /// 顺序：校验释放/注册/`eventListener`/重入深度/挂起配额 → 占用挂起
  /// 配额（仅注入执行器时）→ 通知该源匹配订阅者 → 调用执行器（若注入）
  /// 并在 [executorTimeout] 内等待其完成。
  ///
  /// 返回的 Future 不会以异常完成：执行器异常、超时均通过状态与脱敏诊断
  /// 表达。[context] 原样透传。
  Future<JsSourceEventDispatchResult> dispatch({
    required String sourceKey,
    required JsSourceEventType type,
    Object? context,
  }) async {
    if (_disposed) {
      _report(RuleDiagnosticCode.cancelled, type.wireName);
      return const JsSourceEventDispatchResult(
        status: JsSourceEventDispatchStatus.disposed,
      );
    }
    final registration = _sources[sourceKey];
    if (registration == null) {
      return const JsSourceEventDispatchResult(
        status: JsSourceEventDispatchStatus.sourceNotRegistered,
      );
    }
    if (!registration.eventListener) {
      return const JsSourceEventDispatchResult(
        status: JsSourceEventDispatchStatus.listenerDisabled,
      );
    }
    if (_depth >= maxReentrantDepth) {
      _report(RuleDiagnosticCode.resourceLimit, type.wireName);
      return const JsSourceEventDispatchResult(
        status: JsSourceEventDispatchStatus.resourceLimited,
      );
    }
    final executor = this.executor;
    final event = JsSourceEvent(
      sourceKey: sourceKey,
      type: type,
      context: context,
    );
    if (executor == null) {
      final notified = _notifySubscribers(event, null);
      if (_disposed) {
        return JsSourceEventDispatchResult(
          status: JsSourceEventDispatchStatus.cancelled,
          listenersNotified: notified,
        );
      }
      return JsSourceEventDispatchResult(
        status: notified > 0
            ? JsSourceEventDispatchStatus.dispatched
            : JsSourceEventDispatchStatus.noTarget,
        listenersNotified: notified,
      );
    }
    if (_pendingById.length >= maxPendingEvents ||
        (_pendingPerSource[sourceKey] ?? 0) >= maxPendingEventsPerSource) {
      _report(RuleDiagnosticCode.resourceLimit, type.wireName);
      return const JsSourceEventDispatchResult(
        status: JsSourceEventDispatchStatus.resourceLimited,
      );
    }
    final pending = _PendingDispatch(
      id: _nextPendingId++,
      sourceKey: sourceKey,
      event: event,
    );
    _pendingById[pending.id] = pending;
    _pendingPerSource[sourceKey] = (_pendingPerSource[sourceKey] ?? 0) + 1;
    _notifySubscribers(event, pending);
    if (_disposed) return pending.completer.future;
    pending.executorInvoked = true;
    pending.timer = Timer(executorTimeout, () {
      _finishPending(
        pending,
        status: JsSourceEventDispatchStatus.executorTimeout,
        reportCode: RuleDiagnosticCode.hostTimeout,
      );
    });
    Future<void>? future;
    _depth++;
    try {
      final result = executor(event);
      if (result is Future<void>) future = result;
    } catch (_) {
      _finishPending(
        pending,
        status: JsSourceEventDispatchStatus.executorFailed,
        reportCode: RuleDiagnosticCode.jsException,
      );
    } finally {
      _depth--;
    }
    if (future == null) {
      if (!pending.settled) {
        _finishPending(pending, status: JsSourceEventDispatchStatus.dispatched);
      }
    } else {
      // 即使挂起已被 dispose 结算，也要保留错误处理，避免未处理异步异常。
      unawaited(
        future.then<void>(
          (_) => _finishPending(
            pending,
            status: JsSourceEventDispatchStatus.dispatched,
          ),
          onError: (Object _, StackTrace _) => _finishPending(
            pending,
            status: JsSourceEventDispatchStatus.executorFailed,
            reportCode: RuleDiagnosticCode.jsException,
          ),
        ),
      );
    }
    return pending.completer.future;
  }

  /// 按名称派发事件：仅接受 20 个固定白名单名称。
  ///
  /// 未知名称直接返回 `unknownEvent`，不通知订阅者、不调用执行器，也不
  /// 回显该名称；已知名称等价于 [dispatch]。不用于执行脚本或动态表达式。
  Future<JsSourceEventDispatchResult> dispatchNamed({
    required String sourceKey,
    required String eventName,
    Object? context,
  }) {
    if (_disposed) {
      _report(RuleDiagnosticCode.cancelled, 'dispatch');
      return Future<JsSourceEventDispatchResult>.value(
        const JsSourceEventDispatchResult(
          status: JsSourceEventDispatchStatus.disposed,
        ),
      );
    }
    final type = JsSourceEventType.fromWireName(eventName);
    if (type == null) {
      return Future<JsSourceEventDispatchResult>.value(
        const JsSourceEventDispatchResult(
          status: JsSourceEventDispatchStatus.unknownEvent,
        ),
      );
    }
    return dispatch(sourceKey: sourceKey, type: type, context: context);
  }

  /// 释放分发器（幂等）：清空注册表与全部订阅、取消定时器、以 `cancelled`
  /// 结算全部挂起等待；之后注册失败、订阅返回 null、分发返回 `disposed`。
  ///
  /// 不取消执行器已启动的底层 Future；其迟到完成或异常被忽略。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final pendings = _pendingById.values.toList(growable: false);
    for (final pending in pendings) {
      _finishPending(
        pending,
        status: JsSourceEventDispatchStatus.cancelled,
        reportCode: RuleDiagnosticCode.cancelled,
      );
    }
    _pendingById.clear();
    _pendingPerSource.clear();
    final subscriptions = _subscriptionsBySource.values
        .expand((list) => list)
        .toList(growable: false);
    for (final subscription in subscriptions) {
      subscription._deactivate();
    }
    _subscriptionsBySource.clear();
    _subscriptionTotal = 0;
    _sources.clear();
  }

  int _notifySubscribers(JsSourceEvent event, _PendingDispatch? pending) {
    final subscriptions = _subscriptionsBySource[event.sourceKey];
    if (subscriptions == null || subscriptions.isEmpty) return 0;
    var notified = 0;
    for (final subscription in List<JsSourceEventSubscription>.of(
      subscriptions,
    )) {
      if (!subscription._active) continue;
      if (!subscription._events.contains(event.type)) continue;
      notified++;
      if (pending != null) pending.listenersNotified += 1;
      _depth++;
      try {
        subscription._listener(event);
      } catch (_) {
        _report(RuleDiagnosticCode.jsException, event.type.wireName);
      } finally {
        _depth--;
      }
    }
    return notified;
  }

  void _finishPending(
    _PendingDispatch pending, {
    required JsSourceEventDispatchStatus status,
    String? reportCode,
  }) {
    if (pending.settled) return;
    pending.settled = true;
    pending.timer?.cancel();
    _pendingById.remove(pending.id);
    final remaining = (_pendingPerSource[pending.sourceKey] ?? 0) - 1;
    if (remaining <= 0) {
      _pendingPerSource.remove(pending.sourceKey);
    } else {
      _pendingPerSource[pending.sourceKey] = remaining;
    }
    if (reportCode != null) {
      _report(reportCode, pending.event.type.wireName);
    }
    if (!pending.completer.isCompleted) {
      pending.completer.complete(
        JsSourceEventDispatchResult(
          status: status,
          listenersNotified: pending.listenersNotified,
          executorInvoked: pending.executorInvoked,
        ),
      );
    }
  }

  void _removeSubscription(JsSourceEventSubscription subscription) {
    final subscriptions = _subscriptionsBySource[subscription.sourceKey];
    if (subscriptions == null) return;
    if (subscriptions.remove(subscription)) {
      _subscriptionTotal--;
      if (subscriptions.isEmpty) {
        _subscriptionsBySource.remove(subscription.sourceKey);
      }
    }
  }

  void _report(String code, String event) {
    final callback = onError;
    if (callback == null) return;
    try {
      callback(code, event);
    } catch (_) {
      // 诊断回调异常不影响分发状态与清理。
    }
  }

  static bool _isValidSourceKey(String sourceKey) =>
      sourceKey.trim().isNotEmpty &&
      sourceKey.length <= BookSource.maxSourceKeyLength;

  static void _requirePositive(int value, String name) {
    if (value <= 0) {
      throw ArgumentError.value(value, name, '必须大于 0');
    }
  }
}

class _SourceRegistration {
  _SourceRegistration({required this.eventListener});

  final bool eventListener;
}

class _PendingDispatch {
  _PendingDispatch({
    required this.id,
    required this.sourceKey,
    required this.event,
  });

  final int id;
  final String sourceKey;
  final JsSourceEvent event;
  final Completer<JsSourceEventDispatchResult> completer =
      Completer<JsSourceEventDispatchResult>();
  Timer? timer;
  bool settled = false;
  int listenersNotified = 0;
  bool executorInvoked = false;
}
