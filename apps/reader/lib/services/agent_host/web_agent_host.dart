import 'dart:async';

import 'agent_host.dart';
import 'agent_process_launcher.dart';
import 'dsh_web_host.dart';
import 'runtime_log.dart';

/// AgentHost 的 Web 实现：只管理一个真实的 dsh Web 进程。
///
/// 会话、提示词和交互全部由 Web UI 管理；这里不创建 SDK 宿主，也不伪造
/// SDK 能力或会话索引。调用方应在 ready 后将 [webUri] 交给 WebView。
final class WebAgentHost implements AgentHost, RuntimeLogProvider {
  WebAgentHost({AgentProcessLauncher? launcher})
    : _launcher = launcher ?? IoAgentProcessLauncher();

  final AgentProcessLauncher _launcher;
  final StreamController<AgentHostEvent> _events =
      StreamController<AgentHostEvent>.broadcast();
  final RuntimeLogBuffer _runtimeLogBuffer = RuntimeLogBuffer();
  final StreamController<RuntimeLogEntry> _runtimeLogEntries =
      StreamController<RuntimeLogEntry>.broadcast();
  AgentHostState _state = AgentHostState.stopped;
  ResolvedAgentLaunchConfig? _config;
  _WebRun? _run;
  Future<void>? _closeFuture;

  // 包含启动取消等待、EOF、软终止、强杀和订阅回收的最坏等待预算。
  static const Duration _stopTimeout = Duration(seconds: 60);

  @override
  Stream<AgentHostEvent> get events => _events.stream;

  @override
  AgentHostState get state => _state;

  /// Web 页面内部的能力不能冒充 Flutter 侧 SDK 的能力。
  @override
  AgentCapabilities get capabilities => AgentCapabilities.none;

  Uri? get webUri => _state == AgentHostState.ready ? _run?.host.uri : null;

  /// 跨重启累计的运行时日志（stdout / stderr，已脱敏）。
  @override
  List<RuntimeLogEntry> get runtimeLogs => _runtimeLogBuffer.entries;

  /// 新增运行时日志条目的广播流（不重放历史）。
  @override
  Stream<RuntimeLogEntry> get runtimeLogEntries => _runtimeLogEntries.stream;

  void _onRuntimeLog(RuntimeLogEntry entry) {
    _runtimeLogBuffer.add(entry);
    if (!_runtimeLogEntries.isClosed) _runtimeLogEntries.add(entry);
  }

  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) async {
    _checkOpen();
    if (_state == AgentHostState.starting || _state == AgentHostState.ready) {
      throw AgentHostException(
        AgentHostErrorCode.hostAlreadyStarted,
        'dsh Web host is already starting or ready',
      );
    }
    if (_state == AgentHostState.restarting ||
        (_run?.host.hasPendingProcess ?? false)) {
      throw AgentHostException(
        AgentHostErrorCode.hostBusy,
        'previous dsh Web process has not finished stopping',
      );
    }
    _config = config;
    return _startProcess(config);
  }

  Future<HostStartInfo> _startProcess(ResolvedAgentLaunchConfig config) async {
    final run = _WebRun();
    run.host = DshWebHost(
      launchConfig: config,
      launcher: _launcher,
      onUnexpectedExit: (code) => _onUnexpectedExit(run, code),
      onRuntimeLog: _onRuntimeLog,
    );
    _run = run;
    _state = AgentHostState.starting;
    final elapsed = Stopwatch()..start();
    try {
      await Future.any<Uri>([
        run.host.start(),
        run.cancelled.future.then<Uri>((_) {
          throw AgentHostExitedException(expected: true);
        }),
      ]).timeout(
        AgentHostTimeouts.initialize,
        onTimeout: () => throw AgentTimeoutException(
          operation: 'dsh web start',
          timeout: AgentHostTimeouts.initialize,
        ),
      );
      _checkOpen();
      final process = run.host.processInfo;
      if (!identical(_run, run) || run.exited || process == null) {
        throw AgentHostExitedException(expected: false, exitCode: run.exitCode);
      }
      elapsed.stop();
      final info = HostStartInfo(
        process: process,
        serverName: 'dsh web',
        // Web 无 initialize RPC；只使用已解析的真实 runtime 版本。
        serverVersion: config.runtime.version,
        capabilities: AgentCapabilities.none,
        startedAt: DateTime.now(),
        initializeElapsed: elapsed.elapsed,
      );
      run.started = true;
      _state = AgentHostState.ready;
      _events.add(AgentHostStarted(info, at: info.startedAt));
      return info;
    } catch (_) {
      await _stopRun(run);
      if (identical(_run, run) &&
          _state != AgentHostState.closing &&
          _state != AgentHostState.closed) {
        _state = AgentHostState.stopped;
      }
      rethrow;
    }
  }

  void _onUnexpectedExit(_WebRun run, int? code) {
    run.exited = true;
    run.exitCode = code;
    if (!identical(_run, run) ||
        _state == AgentHostState.closing ||
        _state == AgentHostState.closed ||
        run.cancelled.isCompleted) {
      return;
    }
    _state = AgentHostState.stopped;
    _emitExit(run, expected: false);
  }

  void _emitExit(_WebRun run, {required bool expected}) {
    if (!run.started || run.exitSent || _events.isClosed) return;
    run.exitSent = true;
    _events.add(
      AgentHostExited(
        at: DateTime.now(),
        exitCode: run.exitCode,
        expected: expected,
      ),
    );
  }

  Future<void> _stopRun(_WebRun run) =>
      run.stopFuture ??= _stopRunInternal(run);

  Future<void> _stopRunInternal(_WebRun run) async {
    if (!run.cancelled.isCompleted) run.cancelled.complete();
    try {
      await run.host.stop().timeout(_stopTimeout);
    } catch (_) {
      // 关闭是 best-effort；hasPendingProcess 防止回收未确认时重启。
    }
    _emitExit(run, expected: true);
  }

  @override
  Future<HostStartInfo> stopAndRestart() async {
    _checkOpen();
    if (_state == AgentHostState.starting ||
        _state == AgentHostState.restarting) {
      throw AgentHostException(
        AgentHostErrorCode.hostBusy,
        'dsh Web lifecycle operation is already in progress',
      );
    }
    final config = _config;
    if (config == null) {
      throw AgentHostException(
        AgentHostErrorCode.hostNotStarted,
        'dsh Web host has no launch configuration',
      );
    }
    _state = AgentHostState.restarting;
    try {
      final old = _run;
      if (old != null) {
        await _stopRun(old);
        _checkOpen();
        if (old.host.hasPendingProcess) {
          throw AgentHostException(
            AgentHostErrorCode.hostBusy,
            'previous dsh Web process exit could not be confirmed',
          );
        }
      }
      _checkOpen();
      return await _startProcess(config);
    } catch (_) {
      if (_state != AgentHostState.closing && _state != AgentHostState.closed) {
        _state = AgentHostState.stopped;
      }
      rethrow;
    }
  }

  @override
  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    _state = AgentHostState.closing;
    final run = _run;
    if (run != null) await _stopRun(run);
    _state = AgentHostState.closed;
    // 广播流的 paused 订阅可能无限等待 done；不能让它阻塞 close。
    unawaited(_events.close());
    unawaited(_runtimeLogEntries.close());
  }

  void _checkOpen() {
    if (_state == AgentHostState.closing || _state == AgentHostState.closed) {
      throw AgentHostException(
        AgentHostErrorCode.hostClosed,
        'dsh Web host is closed',
      );
    }
  }

  Never _unsupported(String operation) {
    _checkOpen();
    throw UnsupportedError(
      '$operation is managed by the dsh Web UI, not the AgentHost SDK',
    );
  }

  @override
  Future<List<AgentSessionSummary>> listSessions() async =>
      _unsupported('listSessions');

  @override
  Future<SessionOpenResult> newSession() async => _unsupported('newSession');

  @override
  Future<SessionOpenResult> openSession(String sessionId) async =>
      _unsupported('openSession');

  @override
  Future<PromptReceipt> prompt(String sessionId, String text) async =>
      _unsupported('prompt');

  @override
  Future<void> respondApproval(
    RpcRequestId requestId,
    ApprovalDecision answer,
  ) async => _unsupported('respondApproval');

  @override
  Future<void> answerQuestion(
    RpcRequestId requestId,
    QuestionAnswer answer,
  ) async => _unsupported('answerQuestion');
}

final class _WebRun {
  late final DshWebHost host;
  final Completer<void> cancelled = Completer<void>();
  Future<void>? stopFuture;
  bool started = false;
  bool exited = false;
  bool exitSent = false;
  int? exitCode;
}
