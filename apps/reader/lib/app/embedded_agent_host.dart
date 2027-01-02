import 'dart:async';

import '../services/agent_host/agent_host.dart';
import '../services/agent_host/runtime_log.dart';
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
class EmbeddedAgentHost implements AgentHost, RuntimeLogProvider {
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
  final RuntimeLogBuffer _runtimeLogBuffer = RuntimeLogBuffer();
  final StreamController<RuntimeLogEntry> _runtimeLogEntries =
      StreamController<RuntimeLogEntry>.broadcast();

  AgentHost? _inner;
  StreamSubscription<AgentHostEvent>? _innerSubscription;
  StreamSubscription<RuntimeLogEntry>? _innerLogSubscription;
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

  /// 订阅内部宿主的运行时日志（仅 [RuntimeLogProvider] 支持）；先补录历史。
  StreamSubscription<RuntimeLogEntry>? _attachRuntimeLogs(AgentHost host) {
    if (host is! RuntimeLogProvider) return null;
    final provider = host as RuntimeLogProvider;
    for (final entry in provider.runtimeLogs) {
      _onRuntimeLog(entry);
    }
    return provider.runtimeLogEntries.listen(
      _onRuntimeLog,
      onError: (Object _) {},
    );
  }

  void _onRuntimeLog(RuntimeLogEntry entry) {
    if (_closed) return;
    _runtimeLogBuffer.add(entry);
    if (!_runtimeLogEntries.isClosed) _runtimeLogEntries.add(entry);
  }

  /// 关闭并解绑旧内部实例：等待其退出事件（如 expected exit）经代理转发后再
  /// 取消订阅，避免切换瞬间丢失旧实例的终态事件。
  Future<void> _detachAndClose(
    AgentHost old,
    StreamSubscription<AgentHostEvent>? subscription, [
    StreamSubscription<RuntimeLogEntry>? logSubscription,
  ]) async {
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
    try {
      await logSubscription?.cancel();
    } catch (_) {
      // 忽略取消失败。
    }
  }

  Future<HostStartInfo> _startNew(ResolvedAgentLaunchConfig config) async {
    _ensureOpen();
    final inner = _hostFactory();
    final subscription = _attach(inner);
    final logSubscription = _attachRuntimeLogs(inner);
    _inner = inner;
    _innerSubscription = subscription;
    _innerLogSubscription = logSubscription;
    try {
      final info = await inner.start(config);
      if (_closed) {
        // close 与 start 竞态：启动完成时宿主已关闭，立即回收实例。
        if (identical(_inner, inner)) {
          _inner = null;
          _innerSubscription = null;
          _innerLogSubscription = null;
          await _detachAndClose(inner, subscription, logSubscription);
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
        _innerLogSubscription = null;
        await _detachAndClose(inner, subscription, logSubscription);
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

  /// 跨内部实例切换累计的运行时日志（stdout / stderr，已脱敏）。
  @override
  List<RuntimeLogEntry> get runtimeLogs => _runtimeLogBuffer.entries;

  /// 当前保留运行时日志的 UTF-8 总字节数（读取缓冲计数，不复制不重新编码）。
  int get runtimeLogBytes => _runtimeLogBuffer.bytes;

  /// 新增运行时日志条目的广播流（不重放历史）。
  @override
  Stream<RuntimeLogEntry> get runtimeLogEntries => _runtimeLogEntries.stream;

  /// 清空跨内部实例累计的运行时日志缓冲（不影响当前宿主进程）。
  void clearRuntimeLogs() {
    _runtimeLogBuffer.clear();
  }

  /// 启动宿主：若已有内部实例先停掉旧的，再创建新 [WebAgentHost] 并启动。
  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) {
    return _serial(() async {
      _ensureOpen();
      final old = _inner;
      final oldSubscription = _innerSubscription;
      final oldLogSubscription = _innerLogSubscription;
      _inner = null;
      _innerSubscription = null;
      _innerLogSubscription = null;
      if (old != null) {
        await _detachAndClose(old, oldSubscription, oldLogSubscription);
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
      final oldLogSubscription = _innerLogSubscription;
      _inner = null;
      _innerSubscription = null;
      _innerLogSubscription = null;
      if (old != null) {
        await _detachAndClose(old, oldSubscription, oldLogSubscription);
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
      final oldLogSubscription = _innerLogSubscription;
      _inner = null;
      _innerSubscription = null;
      _innerLogSubscription = null;
      if (old != null) {
        await _detachAndClose(old, oldSubscription, oldLogSubscription);
      }
    });
  }

  @override
  Future<List<AgentSessionSummary>> listSessions() =>
      _requireInner().listSessions();

  @override
  Future<SessionOpenResult> newSession() => _requireInner().newSession();

  @override
  Future<SessionOpenResult> openSession(String sessionId) =>
      _requireInner().openSession(sessionId);

  @override
  Future<PromptReceipt> prompt(String sessionId, String text) =>
      _requireInner().prompt(sessionId, text);

  @override
  Future<void> respondApproval(
    RpcRequestId requestId,
    ApprovalDecision answer,
  ) => _requireInner().respondApproval(requestId, answer);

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
    final oldLogSubscription = _innerLogSubscription;
    _inner = null;
    _innerSubscription = null;
    _innerLogSubscription = null;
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
    try {
      await oldLogSubscription?.cancel();
    } catch (_) {
      // 忽略取消失败。
    }
    if (!_events.isClosed) {
      await _events.close();
    }
    if (!_runtimeLogEntries.isClosed) {
      await _runtimeLogEntries.close();
    }
  }
}
