import 'dart:async';

import '../services/agent_host/agent_host.dart';
import '../services/agent_host/web_agent_host.dart';

/// 创建内部 [WebAgentHost] 实例的工厂（测试可注入轻量 fake）。
typedef AgentHostFactory = AgentHost Function();

/// 身份稳定的内嵌 Agent 宿主代理。
///
/// 7G 的 `AgentChatController` 构造时订阅一次 [events]，并只调用 [AgentHost]
/// 接口；本代理内部持有当前 `WebAgentHost` 实例，可在不更换代理对象的前提下
/// 通过 [start] / [restartWithConfig] / [stop] 更换或重启内部实例：
/// - 自身 [events] 为广播流，持续转发当前内部实例的事件；内部实例切换期间
///   订阅者无需重新订阅；
/// - 无内部实例时 [state] 返回 [AgentHostState.stopped]（已 [close] 则 closed），
///   [capabilities] 返回 [AgentCapabilities.none]；
/// - [close] 后进入终态，除 [close] 外所有启动/交互方法抛 `hostClosed`。
///
/// 启动/停止/重启/关闭通过内部队列串行执行，避免并发切换内部实例。
class EmbeddedAgentHost implements AgentHost {
  EmbeddedAgentHost({
    AgentHostFactory? hostFactory,
    this.closeGrace = const Duration(seconds: 5),
  }) : _hostFactory = hostFactory ?? WebAgentHost.new;

  final AgentHostFactory _hostFactory;

  /// [close] 等待在途 start/stop 与内部实例关闭的上限；超时后仍完成关闭，
  /// 避免退出路径被长 start（如 initialize 超时）拖死。
  final Duration closeGrace;
  final StreamController<AgentHostEvent> _events =
      StreamController<AgentHostEvent>.broadcast();

  AgentHost? _inner;
  StreamSubscription<AgentHostEvent>? _innerSubscription;
  Future<void> _queue = Future<void>.value();
  Future<void>? _closeFuture;
  bool _closed = false;

  /// 串行执行生命周期操作；单次失败不毒化队列。
  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return result;
  }

  void _ensureOpen() {
    if (_closed) {
      throw AgentHostException(
        AgentHostErrorCode.hostClosed,
        'embedded agent host is closed',
      );
    }
  }

  AgentHost _requireInner() {
    _ensureOpen();
    final inner = _inner;
    if (inner == null) {
      throw AgentHostException(
        AgentHostErrorCode.hostNotStarted,
        'embedded agent host is not started',
      );
    }
    return inner;
  }

  StreamSubscription<AgentHostEvent> _attach(AgentHost host) {
    return host.events.listen(
      (event) {
        if (!_events.isClosed) _events.add(event);
      },
      onError: (Object error, StackTrace stack) {
        if (!_events.isClosed) _events.addError(error, stack);
      },
    );
  }

  /// 关闭并解绑旧内部实例：等待其退出事件（如 expected exit）经代理转发后再
  /// 取消订阅，避免切换瞬间丢失旧实例的终态事件。
  Future<void> _detachAndClose(
    AgentHost old,
    StreamSubscription<AgentHostEvent>? subscription,
  ) async {
    try {
      await old.close();
    } catch (_) {
      // close 为 best-effort；代理切换不因旧实例关闭失败而中断。
    }
    // 让广播流的异步派发先冲刷，确保退出事件被转发。
    await Future<void>.delayed(Duration.zero);
    try {
      await subscription?.cancel();
    } catch (_) {
      // 忽略取消失败。
    }
  }

  Future<HostStartInfo> _startNew(ResolvedAgentLaunchConfig config) async {
    _ensureOpen();
    final inner = _hostFactory();
    final subscription = _attach(inner);
    _inner = inner;
    _innerSubscription = subscription;
    try {
      final info = await inner.start(config);
      if (_closed) {
        // close 与 start 竞态：启动完成时宿主已关闭，立即回收实例。
        if (identical(_inner, inner)) {
          _inner = null;
          _innerSubscription = null;
          await _detachAndClose(inner, subscription);
        }
        throw AgentHostException(
          AgentHostErrorCode.hostClosed,
          'embedded agent host is closed',
        );
      }
      return info;
    } catch (_) {
      // 启动失败：内部实例已自行复位 stopped；这里关闭并置空，允许后续重试。
      if (identical(_inner, inner)) {
        _inner = null;
        _innerSubscription = null;
        await _detachAndClose(inner, subscription);
      }
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // AgentHost 接口
  // ---------------------------------------------------------------------------

  @override
  Stream<AgentHostEvent> get events => _events.stream;

  @override
  AgentCapabilities get capabilities =>
      _inner?.capabilities ?? AgentCapabilities.none;

  @override
  AgentHostState get state {
    if (_closed) return AgentHostState.closed;
    return _inner?.state ?? AgentHostState.stopped;
  }

  /// 当前内部 Web 宿主的本地地址；内部实例不是 [WebAgentHost]（未启动、
  /// 已停止或测试注入的 fake）时为 null。
  Uri? get webUri {
    final inner = _inner;
    return inner is WebAgentHost ? inner.webUri : null;
  }

  /// 启动宿主：若已有内部实例先停掉旧的，再创建新 [WebAgentHost] 并启动。
  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) {
    return _serial(() async {
      _ensureOpen();
      final old = _inner;
      final oldSubscription = _innerSubscription;
      _inner = null;
      _innerSubscription = null;
      if (old != null) {
        await _detachAndClose(old, oldSubscription);
      }
      return _startNew(config);
    });
  }

  /// [start] 的别名（供接线层语义化调用）。
  Future<HostStartInfo> startForConfig(ResolvedAgentLaunchConfig config) =>
      start(config);

  /// 停止旧内部实例（幂等、转发其退出事件）后用新配置创建并启动新实例。
  Future<HostStartInfo> restartWithConfig(ResolvedAgentLaunchConfig config) {
    return _serial(() async {
      _ensureOpen();
      final old = _inner;
      final oldSubscription = _innerSubscription;
      _inner = null;
      _innerSubscription = null;
      if (old != null) {
        await _detachAndClose(old, oldSubscription);
      }
      return _startNew(config);
    });
  }

  /// 关闭当前内部实例并置空；不进入终态，可再次 [start]。
  Future<void> stop() {
    return _serial(() async {
      _ensureOpen();
      final old = _inner;
      final oldSubscription = _innerSubscription;
      _inner = null;
      _innerSubscription = null;
      if (old != null) {
        await _detachAndClose(old, oldSubscription);
      }
    });
  }

  @override
  Future<List<AgentSessionSummary>> listSessions() => _requireInner().listSessions();

  @override
  Future<SessionOpenResult> newSession() => _requireInner().newSession();

  @override
  Future<SessionOpenResult> openSession(String sessionId) =>
      _requireInner().openSession(sessionId);

  @override
  Future<PromptReceipt> prompt(String sessionId, String text) =>
      _requireInner().prompt(sessionId, text);

  @override
  Future<void> respondApproval(RpcRequestId requestId, ApprovalDecision answer) =>
      _requireInner().respondApproval(requestId, answer);

  @override
  Future<void> answerQuestion(RpcRequestId requestId, QuestionAnswer answer) =>
      _requireInner().answerQuestion(requestId, answer);

  /// 经串行队列执行，避免与 start/stop/close 并发切换内部实例。
  @override
  Future<HostStartInfo> stopAndRestart() {
    return _serial(() {
      _ensureOpen();
      final inner = _inner;
      if (inner == null) {
        throw AgentHostException(
          AgentHostErrorCode.hostNotStarted,
          'embedded agent host is not started',
        );
      }
      return inner.stopAndRestart();
    });
  }

  /// 幂等关闭：不排在长 start 之后（直接并发关闭在途内部实例，内部实例 close
  /// 会中止在途启动），以 [closeGrace] 为界完成事件流关闭与 `closed` 终态。
  @override
  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    if (_closed) return;
    _closed = true;
    final old = _inner;
    final oldSubscription = _innerSubscription;
    _inner = null;
    _innerSubscription = null;
    if (old != null) {
      try {
        await old.close().timeout(closeGrace, onTimeout: () {});
      } catch (_) {
        // best-effort。
      }
    }
    try {
      await _queue.timeout(closeGrace, onTimeout: () {});
    } catch (_) {
      // best-effort：在途操作超时不再等待。
    }
    await Future<void>.delayed(Duration.zero);
    try {
      await oldSubscription?.cancel();
    } catch (_) {
      // 忽略取消失败。
    }
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}
