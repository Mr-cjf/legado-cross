import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'agent_host.dart';
import 'agent_host_event_mapper.dart';
import 'agent_patch_builder.dart';
import 'agent_process_launcher.dart';

/// 基于 `dsh --profile sdk` 的内嵌 Agent Host（NDJSON / JSON-RPC 2.0）。
///
/// 生命周期与事件契约见 `agent_host.dart`。实现约定：
/// - 会话列表索引不由本类维护（`listSessions` 返回空列表，由上层
///   `AgentSessionStore` 组合会话索引）；`newSession` 本地生成会话 id 且不
///   发送 RPC；`openSession` 默认尝试 `session/resume`，失败不抛而是返回
///   `contextState: lost` 并带脱敏 `notice`（`sessionNotFound` 由契约层/上层
///   组合判定）。仅当注入的 [sessionHasHistory] 明确返回 `false`（上层已确认
///   该会话有索引记录且从未产生回合）时跳过 `session/resume`，直接按 active、
///   `resumed=false` 开放；未注入、返回 `true` 或探测抛错一律保守走真实
///   resume。
/// - [memoryOnlySessions] 为 true（Android 内嵌 sdk-minimal 会话不跨进程持久化）：
///   本进程已建立且仍活跃的会话（`newSession`、空会话打开、resume 成功）记录在
///   内存活跃集合中，重选时跳过 `session/resume` 直接按 active 开放；进程失效、
///   异常退出、停止/重启/关闭后清空。不在活跃集合且已有历史记录的会话无法跨
///   进程恢复，直接按 lost 契约返回中文 `notice`，不发送 `session/resume` 冒充
///   恢复；空会话（`sessionHasHistory` 明确返回 `false`）语义不变。
/// - MCP token 只写入临时 patch 文件（`--patch <file>`），绝不进入 argv/事件/
///   日志；stderr 与协议错误帧在暴露前脱敏（apiKey / mcpToken）。
/// - 活动回合（发送 `session/query` 后至 `SessionTurnEnded` 或
///   `session.status == idle`）期间 `newSession`/`openSession`/`prompt` 抛
///   `hostBusy`；`stopAndRestart` 允许在活动回合中调用（先补
///   `SessionTurnEnded(interrupted)`）。
final class SdkAgentHost implements AgentHost {
  SdkAgentHost({
    AgentProcessLauncher? launcher,
    AgentHostEventMapper? eventMapper,
    this.initializeTimeout = AgentHostTimeouts.initialize,
    this.resumeTimeout = AgentHostTimeouts.shortRpc,
    this.shutdownTimeout = AgentHostTimeouts.shutdown,
    this.terminateGrace = AgentHostTimeouts.terminateGrace,
    this.killWait = AgentHostTimeouts.killWait,
    this.sessionHasHistory,
    this.memoryOnlySessions = false,
  }) : _launcher = launcher ?? IoAgentProcessLauncher() {
    _mapper =
        eventMapper ??
        AgentHostEventMapper(
          onMalformedEvent: _diagnostics.add,
          redact: _redact,
        );
  }

  /// 单类挂起交互请求（审批/提问各自）的上限；超限回 -32000 错误。
  static const int maxPendingRequests = 64;

  final AgentProcessLauncher _launcher;

  late final AgentHostEventMapper _mapper;

  /// initialize 握手超时（默认 [AgentHostTimeouts.initialize]）。
  final Duration initializeTimeout;

  /// `session/resume` 超时（默认 [AgentHostTimeouts.shortRpc]）。
  final Duration resumeTimeout;

  /// `shutdown` 请求等待（默认 [AgentHostTimeouts.shutdown]）。
  final Duration shutdownTimeout;

  /// `terminate()` 后等待退出（默认 [AgentHostTimeouts.terminateGrace]）。
  final Duration terminateGrace;

  /// `killTree()` 后等待退出（默认 [AgentHostTimeouts.killWait]）。
  final Duration killWait;

  /// 会话历史探测回调：仅当返回 `false` 时按空会话跳过 `session/resume`；
  /// 未提供、返回 `true` 或抛错一律保守走真实 resume。
  final Future<bool> Function(String sessionId)? sessionHasHistory;

  /// 会话仅存于当前进程内存（Android 内嵌 sdk-minimal 无持久化）时为 true：
  /// 本进程活跃会话重选跳过 `session/resume`；跨进程已发消息的历史会话按 lost
  /// 返回中文提示。默认 false，保留桌面端真实 `session/resume` 契约。
  final bool memoryOnlySessions;

  /// 内存会话失效时的中文提示（仅 [memoryOnlySessions] 为 true 时使用）。
  static const String memorySessionLostNotice = '本地聊天记录仍可查看，请新建会话继续';

  final StreamController<AgentHostEvent> _events =
      StreamController<AgentHostEvent>.broadcast();
  final List<String> _diagnostics = <String>[];

  AgentHostState _state = AgentHostState.stopped;
  ResolvedAgentLaunchConfig? _config;
  AgentHostProcess? _process;
  bool _closed = false;
  bool _closing = false;
  bool _everStarted = false;
  bool _expectedExit = false;
  bool _exitedEventSent = false;
  bool _restarting = false;
  bool _shutdownInProgress = false;
  bool _protocolTerminating = false;
  Future<void>? _protocolTermination;
  int? _lastExitCode;

  int _nextRpcId = 1;
  final Map<RpcRequestId, _PendingRpc> _pendingRpcs =
      <RpcRequestId, _PendingRpc>{};
  final Map<RpcRequestId, _PendingApproval> _pendingApprovals =
      <RpcRequestId, _PendingApproval>{};
  final Map<RpcRequestId, _PendingQuestion> _pendingQuestions =
      <RpcRequestId, _PendingQuestion>{};

  String? _currentSessionId;
  final Set<String> _seenSessionIds = <String>{};

  /// 本次宿主进程内已建立且真实可用的会话（仅 [memoryOnlySessions] 使用）。
  /// 不能用 [_seenSessionIds] 代替：后者包含历史/恢复失败等非活跃会话。
  final Set<String> _liveSessionIds = <String>{};
  int _sessionOpenSerial = 0;

  bool _turnActive = false;
  bool _turnSeen = false;
  int? _activeTurn;

  final List<List<int>> _stderrChunks = <List<int>>[];
  int _stderrBytes = 0;
  List<String> _secrets = const <String>[];

  // ---------------------------------------------------------------------------
  // AgentHost 表面
  // ---------------------------------------------------------------------------

  /// 广播流：不缓冲、不重放；`start` 前可订阅，`close` 后以 done 结束。
  @override
  Stream<AgentHostEvent> get events => _events.stream;

  @override
  AgentCapabilities get capabilities => _state == AgentHostState.ready
      ? AgentCapabilities.sdkProfile
      : AgentCapabilities.none;

  @override
  AgentHostState get state => _state;

  /// 协议层诊断（畸形 `session.event` 等；不抛、不崩溃，仅供排查）。
  List<String> get protocolDiagnostics =>
      List<String>.unmodifiable(_diagnostics);

  @override
  Future<HostStartInfo> start(ResolvedAgentLaunchConfig config) async {
    if (_closed || _closing) throw _hostClosed();
    if (_state == AgentHostState.starting ||
        _state == AgentHostState.restarting ||
        _protocolTerminating) {
      throw AgentHostException(
        AgentHostErrorCode.hostBusy,
        'Agent Host is already starting',
      );
    }
    if (_state == AgentHostState.ready) {
      throw AgentHostException(
        AgentHostErrorCode.hostAlreadyStarted,
        'Agent Host is already started',
      );
    }
    return _startProcess(config);
  }

  /// 本地会话索引由上层 `AgentSessionStore` 组合；本类不维护索引，返回空列表。
  @override
  Future<List<AgentSessionSummary>> listSessions() async {
    if (_closed) throw _hostClosed();
    return const <AgentSessionSummary>[];
  }

  @override
  Future<SessionOpenResult> newSession() async {
    _checkReadyForSessionOperation();
    _sessionOpenSerial++;
    final config = _config!;
    var id = AgentSessionId.generate();
    while (_seenSessionIds.contains(id)) {
      id = AgentSessionId.generate();
    }
    _seenSessionIds.add(id);
    if (memoryOnlySessions) _liveSessionIds.add(id);
    _currentSessionId = id;
    final now = DateTime.now();
    final summary = AgentSessionSummary(
      id: id,
      title: '',
      createdAt: now,
      updatedAt: now,
      runtimeVersion: config.runtime.version,
      model: config.model.model,
      contextState: AgentSessionContextState.active,
      draftRefs: const <String>[],
      lastStatus: AgentSessionLastStatus.idle,
    );
    return SessionOpenResult(
      session: summary,
      contextState: AgentSessionContextState.active,
      resumed: false,
    );
  }

  @override
  Future<SessionOpenResult> openSession(String sessionId) async {
    _checkReadyForSessionOperation();
    if (!AgentSessionId.isValid(sessionId)) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'invalid session id: ${truncateForDisplay(sessionId, AgentHostLimits.maxPreviewChars)}',
      );
    }
    final config = _config!;
    final now = DateTime.now();
    final serial = ++_sessionOpenSerial;
    final process = _process;
    AgentSessionSummary summary(AgentSessionContextState contextState) =>
        AgentSessionSummary(
          id: sessionId,
          title: '',
          createdAt: now,
          updatedAt: now,
          runtimeVersion: config.runtime.version,
          model: config.model.model,
          contextState: contextState,
          draftRefs: const <String>[],
          lastStatus: AgentSessionLastStatus.idle,
        );
    // 内存会话（Android sdk-minimal）：本次进程已建立且真实可用的会话重选时
    // 无需再探测或 session/resume，直接按 active 开放。
    if (memoryOnlySessions && _liveSessionIds.contains(sessionId)) {
      _currentSessionId = sessionId;
      _seenSessionIds.add(sessionId);
      return SessionOpenResult(
        session: summary(AgentSessionContextState.active),
        contextState: AgentSessionContextState.active,
        resumed: false,
      );
    }
    final probe = sessionHasHistory;
    if (probe != null) {
      bool hasHistory;
      try {
        hasHistory = await probe(sessionId);
      } catch (_) {
        // 探测失败不能证明是空会话，保守走真实 session/resume。
        hasHistory = true;
      }
      // 探测期间宿主可能已关闭、重启、终止，或出现新回合/新会话操作；
      // 此时不能再开放会话，也不能发送 session/resume。
      _checkSessionOpenStillValid(process, serial);
      if (!hasHistory) {
        _currentSessionId = sessionId;
        _seenSessionIds.add(sessionId);
        if (memoryOnlySessions) _liveSessionIds.add(sessionId);
        return SessionOpenResult(
          session: summary(AgentSessionContextState.active),
          contextState: AgentSessionContextState.active,
          resumed: false,
        );
      }
    }
    if (memoryOnlySessions) {
      // 跨进程已发消息的历史会话无法在无持久化进程内恢复，不能以空对话冒充
      // 恢复：按既有 lost 契约返回中文提示，不发送 session/resume。
      _currentSessionId = sessionId;
      _seenSessionIds.add(sessionId);
      _liveSessionIds.remove(sessionId);
      return SessionOpenResult(
        session: summary(AgentSessionContextState.lost),
        contextState: AgentSessionContextState.lost,
        resumed: false,
        notice: memorySessionLostNotice,
      );
    }
    _currentSessionId = sessionId;
    _seenSessionIds.add(sessionId);
    try {
      await _rpc('session/resume', <String, Object?>{
        'sessionId': sessionId,
      }, timeout: resumeTimeout);
      if (memoryOnlySessions) _liveSessionIds.add(sessionId);
      return SessionOpenResult(
        session: summary(AgentSessionContextState.active),
        contextState: AgentSessionContextState.active,
        resumed: true,
      );
    } on AgentHostException catch (error) {
      final notice = _redact(error.message);
      return SessionOpenResult(
        session: summary(AgentSessionContextState.lost),
        contextState: AgentSessionContextState.lost,
        resumed: false,
        notice: notice,
      );
    }
  }

  @override
  Future<PromptReceipt> prompt(String sessionId, String text) async {
    if (_closed || _closing) throw _hostClosed();
    if (_restarting) {
      throw AgentHostException(
        AgentHostErrorCode.hostBusy,
        'Agent Host is restarting',
      );
    }
    if (_state != AgentHostState.ready) {
      throw AgentHostException(
        AgentHostErrorCode.hostNotStarted,
        'Agent Host is not ready',
      );
    }
    if (_turnActive) {
      throw AgentHostException(
        AgentHostErrorCode.hostBusy,
        'a turn is already in progress',
      );
    }
    final current = _currentSessionId;
    if (current == null) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'no open session',
      );
    }
    if (sessionId != current) {
      throw AgentHostException(
        AgentHostErrorCode.sessionNotFound,
        'session is not the current session: $sessionId',
      );
    }
    if (text.trim().isEmpty) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'prompt text must not be empty',
      );
    }
    _turnActive = true;
    _turnSeen = false;
    _activeTurn = null;
    final acceptedAt = DateTime.now();
    try {
      final result = await _rpc('session/query', <String, Object?>{
        'sessionId': sessionId,
        'contentBlocks': <Object?>[
          <String, Object?>{'type': 'text', 'text': text},
        ],
      });
      final kind = result['kind'];
      final messageId = result['messageId'];
      final commandId = result['commandId'];
      return PromptReceipt(
        sessionId: sessionId,
        kind: kind == 'command' ? PromptKind.command : PromptKind.prompt,
        messageId: messageId is String ? messageId : null,
        commandId: commandId is String ? commandId : null,
        acceptedAt: acceptedAt,
      );
    } catch (error) {
      if (!_turnSeen) {
        _turnActive = false;
        // 查询被拒绝且未进入回合：会话可能已失效，移除内存活跃标记。
        if (memoryOnlySessions) _liveSessionIds.remove(sessionId);
      }
      rethrow;
    }
  }

  @override
  Future<void> respondApproval(
    RpcRequestId requestId,
    ApprovalDecision answer,
  ) async {
    if (_closed || _closing) throw _hostClosed();
    if (!_pendingApprovals.containsKey(requestId)) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'no pending approval request for $requestId',
      );
    }
    await _writeMessage(<String, Object?>{
      'jsonrpc': '2.0',
      'id': requestId.toJson(),
      'result': <String, Object?>{'outcome': answer.wireValue},
    });
    // 写入成功后才移除；写入失败保留 pending，调用方（controller）可重试。
    _pendingApprovals.remove(requestId);
  }

  @override
  Future<void> answerQuestion(
    RpcRequestId requestId,
    QuestionAnswer answer,
  ) async {
    if (_closed || _closing) throw _hostClosed();
    final pending = _pendingQuestions[requestId];
    if (pending == null) {
      throw AgentHostException(
        AgentHostErrorCode.invalidArgument,
        'no pending question request for $requestId',
      );
    }
    await _writeMessage(<String, Object?>{
      'jsonrpc': '2.0',
      'id': requestId.toJson(),
      'result': answer.toJson(),
    });
    _pendingQuestions.remove(requestId);
    _emit(
      QuestionAnswered(
        at: DateTime.now(),
        requestId: requestId,
        businessRequestId: pending.businessRequestId,
        sessionId: pending.sessionId,
        cancelled: answer.cancelled,
        answers: answer.answers,
      ),
    );
  }

  @override
  Future<HostStartInfo> stopAndRestart() async {
    if (_closed || _closing) throw _hostClosed();
    if (_state == AgentHostState.starting ||
        _state == AgentHostState.restarting) {
      throw AgentHostException(
        AgentHostErrorCode.hostBusy,
        'Agent Host is already restarting',
      );
    }
    final config = _config;
    if (config == null || !_everStarted) {
      throw AgentHostException(
        AgentHostErrorCode.hostNotStarted,
        'Agent Host has not been started',
      );
    }
    _restarting = true;
    _state = AgentHostState.restarting;
    try {
      if (_turnActive) {
        _emitInterruptedTurn();
      }
      await _shutdownProcess(expected: true);
      final info = await _startProcess(config);
      return info;
    } catch (_) {
      if (!_closed) {
        _state = AgentHostState.stopped;
        _process = null;
      }
      rethrow;
    } finally {
      _shutdownInProgress = false;
      _restarting = false;
    }
  }

  @override
  Future<void> close() async {
    if (_closed || _closing) return;
    _closing = true;
    _state = AgentHostState.closing;
    try {
      if (_turnActive) {
        _emitInterruptedTurn();
      }
      if (_everStarted) {
        await _shutdownProcess(expected: true);
      } else {
        final process = _process;
        _process = null;
        if (process != null) {
          _expectedExit = true;
          try {
            await process.killTree();
          } catch (_) {
            // best-effort
          }
          try {
            await process.exitCode.timeout(killWait);
          } catch (_) {
            // best-effort
          }
        }
        _rejectAllPending(expected: true, exitCode: _lastExitCode);
      }
      _currentSessionId = null;
      _liveSessionIds.clear();
      _turnActive = false;
      _turnSeen = false;
    } catch (_) {
      // close 为 best-effort，不向外抛。
    } finally {
      _shutdownInProgress = false;
      _closed = true;
      _state = AgentHostState.closed;
      _closing = false;
      if (!_events.isClosed) {
        await _events.close();
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 启动 / 停止
  // ---------------------------------------------------------------------------

  void _checkReadyForSessionOperation() {
    if (_closed) throw _hostClosed();
    if (_restarting) {
      throw AgentHostException(
        AgentHostErrorCode.hostBusy,
        'Agent Host is restarting',
      );
    }
    if (_state != AgentHostState.ready) {
      throw AgentHostException(
        AgentHostErrorCode.hostNotStarted,
        'Agent Host is not ready',
      );
    }
    if (_turnActive) {
      throw AgentHostException(
        AgentHostErrorCode.hostBusy,
        'a turn is already in progress',
      );
    }
  }

  void _checkSessionOpenStillValid(AgentHostProcess? process, int serial) {
    if (_closed || _closing) throw _hostClosed();
    if (_restarting) {
      throw AgentHostException(
        AgentHostErrorCode.hostBusy,
        'Agent Host is restarting',
      );
    }
    if (_state != AgentHostState.ready) {
      throw AgentHostException(
        AgentHostErrorCode.hostNotStarted,
        'Agent Host is not ready',
      );
    }
    if (_turnActive) {
      throw AgentHostException(
        AgentHostErrorCode.hostBusy,
        'a turn is already in progress',
      );
    }
    if (!identical(_process, process) || serial != _sessionOpenSerial) {
      throw AgentHostException(
        AgentHostErrorCode.hostBusy,
        'Agent Host state changed during session open',
      );
    }
  }

  Future<HostStartInfo> _startProcess(ResolvedAgentLaunchConfig config) async {
    if (_closed || _closing) throw _hostClosed();
    // 启动前统一校验模型配置，非法枚举/越界 maxTokens 以 invalidConfig 拒绝，不启动进程。
    config.model.validate();
    _state = AgentHostState.starting;
    _config = config;
    _secrets = <String>[
      if (config.apiKey != null && config.apiKey!.isNotEmpty) config.apiKey!,
      config.mcpToken,
    ];
    _stderrChunks.clear();
    _stderrBytes = 0;
    _lastExitCode = null;
    _expectedExit = false;
    _exitedEventSent = false;
    _protocolTerminating = false;
    _protocolTermination = null;
    _liveSessionIds.clear();
    _turnActive = false;
    _turnSeen = false;
    _activeTurn = null;
    final startedAt = DateTime.now();
    final stopwatch = Stopwatch()..start();
    try {
      await _ensureDirectory(config.workingDirectory);
      await _ensureDirectory(config.dshHome);
      await _ensureDirectory(config.patchesDirectory);
      final patchContent = buildLegadoMcpPatch(
        mcpEndpoint: config.mcpEndpoint,
        mcpToken: config.mcpToken,
      );
      final patchFile = await writeLegadoMcpPatchFile(
        patchesDirectory: config.patchesDirectory,
        content: patchContent,
      );
      // 父环境继承前先过滤权威键与凭据键（不区分大小写，Windows 环境变量
      // 大小写不敏感），再叠加显式配置变量，确保父值不覆盖 App 的显式值。
      final environment = buildChildEnvironment(config);
      final executablePath = config.runtime.executablePath;
      final arguments = <String>['--profile', 'sdk', '--patch', patchFile.path];
      final spawnViaShell =
          Platform.isWindows && !executablePath.toLowerCase().endsWith('.exe');
      if (_closed || _closing) {
        throw _hostClosed();
      }
      final process = await _launcher.launch(
        executablePath: executablePath,
        arguments: arguments,
        workingDirectory: config.workingDirectory,
        environment: environment,
        spawnViaShell: spawnViaShell,
      );
      _process = process;
      _attach(process);
      if (_closed || _closing) {
        throw _hostClosed();
      }
      final result = await _rpc('initialize', <String, Object?>{
        'cwd': config.workingDirectory,
        'provider': config.model.provider,
        'model': config.model.model,
        // 仅在用户显式设置时下发；未设置保持省略，沿用 runtime 默认。
        if (config.model.reasoningEffort != null)
          'reasoningEffort': config.model.reasoningEffort,
        if (config.model.maxTokens != null) 'maxTokens': config.model.maxTokens,
        'approvalRequests': true,
        'capabilities': <String, Object?>{'userQuestions': true},
      }, timeout: initializeTimeout);
      final rawServerInfo = result['serverInfo'];
      final serverInfo = rawServerInfo is Map
          ? _stringKeyMap(rawServerInfo)
          : null;
      final name = serverInfo?['name'];
      final version = serverInfo?['version'];
      if (serverInfo == null || name is! String || version is! String) {
        throw AgentProtocolException(
          AgentHostErrorCode.protocolIncompatible,
          'initialize result must contain serverInfo{name,version}',
        );
      }
      if (_closed || _closing) {
        throw _hostClosed();
      }
      _everStarted = true;
      final info = HostStartInfo(
        process: AgentHostProcessInfo(
          processId: process.pid,
          executablePath: executablePath,
          source: config.runtime.source,
          spawnViaShell: process.spawnViaShell,
          runtimeVersion: config.runtime.version,
        ),
        serverName: name,
        serverVersion: version,
        capabilities: AgentCapabilities.sdkProfile,
        startedAt: startedAt,
        initializeElapsed: stopwatch.elapsed,
      );
      _state = AgentHostState.ready;
      _emit(AgentHostStarted(info, at: DateTime.now()));
      return info;
    } on AgentHostException {
      await _abortStart();
      rethrow;
    } catch (error) {
      await _abortStart();
      throw AgentHostException(
        AgentHostErrorCode.unknown,
        'failed to start Agent Host: ${_redact(error.toString())}',
        cause: error,
      );
    }
  }

  Future<void> _abortStart() async {
    final pendingTermination = _protocolTermination;
    if (_protocolTerminating && pendingTermination != null) {
      await pendingTermination;
    }
    final process = _process;
    _process = null;
    if (process != null) {
      _expectedExit = true;
      try {
        await process.killTree();
      } catch (_) {
        // best-effort
      }
      try {
        _lastExitCode = await process.exitCode.timeout(killWait);
      } catch (_) {
        // 进程没有按时退出：仍继续复位
      }
    }
    _rejectAllPending(expected: true, exitCode: _lastExitCode);
    _liveSessionIds.clear();
    if (!_closed && !_closing) {
      _state = AgentHostState.stopped;
    }
  }

  /// 构造子进程环境：父环境移除权威键 + 模型凭据键（大小写不敏感）后，
  /// 再叠加显式配置变量。[parentEnvironment] 仅用于测试注入父环境。
  /// 对外公开仅为可测试性。
  static Map<String, String> buildChildEnvironment(
    ResolvedAgentLaunchConfig config, {
    Map<String, String>? parentEnvironment,
  }) {
    final environment = Map<String, String>.of(
      parentEnvironment ?? Platform.environment,
    );
    final filtered = <String>{
      ...AgentHostEnvironmentKeys.authoritativeKeys,
      config.model.credentialRef,
      AgentModelConfig.defaultCredentialRef,
    }.map((key) => key.toUpperCase()).toSet();
    environment.removeWhere((key, _) => filtered.contains(key.toUpperCase()));
    environment.addAll(config.environment);
    return environment;
  }

  Future<void> _ensureDirectory(String path) async {
    final dir = Directory(path);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
  }

  Future<void> _shutdownProcess({required bool expected}) async {
    _shutdownInProgress = true;
    // 协议违规终止已在进行时并入同一流程，不重复 shutdown/terminate/kill。
    final pendingTermination = _protocolTermination;
    if (_protocolTerminating && pendingTermination != null) {
      await pendingTermination;
    }
    final process = _process;
    if (process == null) {
      _shutdownInProgress = false;
      _rejectAllPending(expected: expected, exitCode: _lastExitCode);
      return;
    }
    _expectedExit = true;
    if (!_processExitRecorded) {
      try {
        await _rpc('shutdown', null, timeout: shutdownTimeout);
      } catch (_) {
        // 无响应/进程已退出：继续兜底流程。
      }
    }
    try {
      await process.closeStdin();
    } catch (_) {
      // best-effort EOF。
    }
    var exited = await _waitExit(process, shutdownTimeout);
    if (!exited) {
      process.terminate();
      exited = await _waitExit(process, terminateGrace);
    }
    if (!exited) {
      await process.killTree();
      exited = await _waitExit(process, killWait);
    }
    _rejectAllPending(expected: expected, exitCode: _lastExitCode);
    if (!_exitedEventSent && _everStarted) {
      _emit(
        AgentHostExited(
          at: DateTime.now(),
          exitCode: _lastExitCode,
          expected: expected,
          stderrTail: _stderrTail(),
        ),
      );
      _exitedEventSent = true;
    }
    _process = null;
    _currentSessionId = null;
    _liveSessionIds.clear();
    _turnActive = false;
    _turnSeen = false;
    _activeTurn = null;
    _shutdownInProgress = false;
    if (!_closed) {
      _state = AgentHostState.stopped;
    }
  }

  bool get _processExitRecorded => _lastExitCode != null;

  Future<bool> _waitExit(AgentHostProcess process, Duration timeout) async {
    if (_lastExitCode != null) return true;
    try {
      _lastExitCode = await process.exitCode.timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    } catch (_) {
      return true;
    }
  }

  void _emitInterruptedTurn() {
    final sessionId = _currentSessionId;
    _emit(
      SessionTurnEnded(
        at: DateTime.now(),
        sessionId: sessionId ?? '',
        turn: _activeTurn ?? 0,
        kind: SessionTurnEndKind.interrupted,
      ),
    );
    _turnActive = false;
    _turnSeen = false;
    _activeTurn = null;
  }

  // ---------------------------------------------------------------------------
  // 进程 IO
  // ---------------------------------------------------------------------------

  void _attach(AgentHostProcess process) {
    process.stdoutFrames.listen(
      _onFrame,
      onError: (Object _) {
        _diagnostics.add('stdout stream error');
      },
      onDone: () {},
      cancelOnError: false,
    );
    process.stderr.listen(
      _onStderr,
      onError: (Object _) {},
      cancelOnError: false,
    );
    unawaited(
      process.exitCode.then((code) => _onProcessExit(process, code)).catchError(
        (Object _) {
          // exitCode 极少以错误完成；忽略。
        },
      ),
    );
  }

  void _onStderr(List<int> chunk) {
    if (chunk.isEmpty) return;
    _stderrChunks.add(chunk);
    _stderrBytes += chunk.length;
    while (_stderrBytes > AgentHostLimits.stderrRingBytes &&
        _stderrChunks.isNotEmpty) {
      final first = _stderrChunks.first;
      final excess = _stderrBytes - AgentHostLimits.stderrRingBytes;
      if (first.length <= excess) {
        _stderrChunks.removeAt(0);
        _stderrBytes -= first.length;
      } else {
        _stderrChunks[0] = first.sublist(excess);
        _stderrBytes -= excess;
      }
    }
  }

  String _stderrTail() {
    final bytes = <int>[];
    for (final chunk in _stderrChunks) {
      bytes.addAll(chunk);
    }
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.length > AgentHostLimits.maxStderrTailChars) {
      text = text.substring(text.length - AgentHostLimits.maxStderrTailChars);
    }
    return _redact(text);
  }

  String _redact(String text) => redactSecrets(text, _secrets);

  String? _framePreview(String line) {
    if (line.isEmpty) return null;
    return truncateForDisplay(
      _redact(line),
      AgentHostLimits.maxProtocolFramePreviewChars,
    );
  }

  void _onProcessExit(AgentHostProcess process, int exitCode) {
    // 已被关闭/协议终止流程清理或替换的旧进程退出：不得干扰当前进程与事件。
    if (!identical(_process, process)) {
      if (_expectedExit) _lastExitCode ??= exitCode;
      return;
    }
    _lastExitCode = exitCode;
    if (_expectedExit) return;
    // 非预期退出：先补断链回合事件，再收敛挂起 RPC，再发退出事件。
    if (_turnActive) {
      _emitInterruptedTurn();
    }
    final stderrTail = _stderrTail();
    _rejectAllPending(
      expected: false,
      exitCode: exitCode,
      stderrTail: stderrTail,
    );
    if (!_exitedEventSent && _everStarted) {
      _emit(
        AgentHostExited(
          at: DateTime.now(),
          exitCode: exitCode,
          expected: false,
          stderrTail: stderrTail,
        ),
      );
      _exitedEventSent = true;
    }
    _process = null;
    _currentSessionId = null;
    _liveSessionIds.clear();
    _turnActive = false;
    _turnSeen = false;
    _activeTurn = null;
    if (!_closed) {
      _state = AgentHostState.stopped;
    }
  }

  // ---------------------------------------------------------------------------
  // JSON-RPC 入站
  // ---------------------------------------------------------------------------

  void _onFrame(AgentStdoutFrame frame) {
    if (_closed || _protocolTerminating) return;
    if (frame.oversized) {
      _emit(
        AgentHostProtocolError(
          at: DateTime.now(),
          code: AgentHostErrorCode.protocolError,
          message:
              'frame exceeds maxFrameBytes (${AgentHostLimits.maxFrameBytes})',
          framePreview: _framePreview(frame.line),
        ),
      );
      unawaited(_terminateForProtocolViolation());
      return;
    }
    final line = frame.line;
    if (line.trim().isEmpty) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException catch (error) {
      _emitProtocolError('invalid JSON frame: ${error.message}', line);
      return;
    }
    if (decoded is! Map) {
      _emitProtocolError('frame is not a JSON object', line);
      return;
    }
    final message = _stringKeyMap(decoded);
    final method = message['method'];
    final rawId = message['id'];
    if (method is String) {
      if (rawId == null) {
        _onNotification(method, message);
      } else {
        _onServerRequest(method, rawId, message, line);
      }
      return;
    }
    if (rawId != null) {
      final RpcRequestId requestId;
      try {
        requestId = RpcRequestId.fromWire(rawId);
      } on AgentHostException {
        _emitProtocolError('invalid JSON-RPC id in response', line);
        return;
      }
      _onResponse(requestId, message);
      return;
    }
    _emitProtocolError('frame has neither method nor id', line);
  }

  void _emitProtocolError(String message, String line) {
    _emit(
      AgentHostProtocolError(
        at: DateTime.now(),
        code: AgentHostErrorCode.protocolError,
        message: message,
        framePreview: _framePreview(line),
      ),
    );
  }

  /// 协议违规终止：单次、幂等。同步阶段立即退出 ready、补发断链回合并收敛
  /// 挂起请求（等待进程退出的窗口内不接新工作、不再发其他入站事件）；随后
  /// terminate → terminateGrace → killTree → killWait，收尾时发退出事件。
  Future<void> _terminateForProtocolViolation() {
    if (_protocolTerminating) {
      return _protocolTermination ?? Future<void>.value();
    }
    if (_closed || _closing || _shutdownInProgress) {
      return Future<void>.value();
    }
    final process = _process;
    if (process == null) return Future<void>.value();
    _protocolTerminating = true;
    _expectedExit = true;
    if (_turnActive) {
      _emitInterruptedTurn();
    }
    _rejectAllPending(
      expected: false,
      exitCode: _lastExitCode,
      stderrTail: _stderrTail(),
    );
    _liveSessionIds.clear();
    _state = AgentHostState.stopped;
    final future = _finishProtocolTermination(process);
    _protocolTermination = future;
    return future;
  }

  Future<void> _finishProtocolTermination(AgentHostProcess process) async {
    try {
      process.terminate();
    } catch (_) {
      // best-effort
    }
    final exited = await _waitExit(process, terminateGrace);
    if (!exited) {
      try {
        await process.killTree();
      } catch (_) {
        // best-effort
      }
      await _waitExit(process, killWait);
    }
    _rejectAllPending(
      expected: false,
      exitCode: _lastExitCode,
      stderrTail: _stderrTail(),
    );
    if (!_exitedEventSent && _everStarted) {
      _emit(
        AgentHostExited(
          at: DateTime.now(),
          exitCode: _lastExitCode,
          expected: false,
          stderrTail: _stderrTail(),
          signal: null,
        ),
      );
      _exitedEventSent = true;
    }
    if (identical(_process, process)) {
      _process = null;
    }
    _currentSessionId = null;
    _liveSessionIds.clear();
    _turnActive = false;
    _turnSeen = false;
    _activeTurn = null;
    _protocolTerminating = false;
    if (!_closed && !_closing && !_restarting) {
      _state = AgentHostState.stopped;
    }
  }

  void _onResponse(RpcRequestId id, Map<String, Object?> message) {
    final pending = _pendingRpcs.remove(id);
    if (pending == null) {
      return; // 孤儿响应（未知/已超时 id）：忽略。
    }
    final error = message['error'];
    if (error is Map) {
      final errorMap = _stringKeyMap(error);
      final code = errorMap['code'];
      final codeText = errorMap['message'];
      pending.completer.completeError(
        AgentRpcException(
          rpcCode: code is int ? code : -32603,
          rpcMessage: codeText is String ? _redact(codeText) : 'unknown error',
          rpcData: errorMap['data'],
          method: pending.method,
        ),
      );
      return;
    }
    final result = message['result'];
    pending.completer.complete(
      result is Map ? _stringKeyMap(result) : const <String, Object?>{},
    );
  }

  void _onServerRequest(
    String method,
    Object rawId,
    Map<String, Object?> message,
    String line,
  ) {
    final RpcRequestId requestId;
    try {
      requestId = RpcRequestId.fromWire(rawId);
    } on AgentHostException {
      _emitProtocolError('invalid JSON-RPC id in request', line);
      return;
    }
    final rawParams = message['params'];
    final params = rawParams is Map
        ? _stringKeyMap(rawParams)
        : const <String, Object?>{};
    if (method == 'approval/request') {
      _onApprovalRequest(requestId, params);
    } else if (method == 'user-question/ask') {
      _onUserQuestionRequest(requestId, params);
    } else {
      _replyError(requestId, -32601, 'Method not found: $method');
    }
  }

  void _onApprovalRequest(RpcRequestId requestId, Map<String, Object?> params) {
    final sessionId = params['sessionId'];
    final toolName = params['toolName'];
    final reason = params['reason'];
    final callId = params['callId'];
    if (sessionId is! String ||
        toolName is! String ||
        reason is! String ||
        (callId != null && callId is! String)) {
      _replyError(requestId, -32602, 'invalid approval/request params');
      return;
    }
    if (!_pendingApprovals.containsKey(requestId) &&
        _pendingApprovals.length >= maxPendingRequests) {
      _replyError(requestId, -32000, 'too many pending approval requests');
      return;
    }
    _pendingApprovals[requestId] = _PendingApproval(
      sessionId: sessionId,
      toolName: toolName,
      callId: callId as String?,
    );
    _emit(
      ApprovalRequested(
        at: DateTime.now(),
        requestId: requestId,
        approvalEventId: null,
        sessionId: sessionId,
        toolName: toolName,
        callId: callId,
        reason: truncateForDisplay(
          _redact(reason),
          AgentHostLimits.maxPreviewChars,
        ),
      ),
    );
  }

  void _onUserQuestionRequest(
    RpcRequestId requestId,
    Map<String, Object?> params,
  ) {
    final businessId = params['requestId'];
    final sessionId = params['sessionId'];
    final rawQuestions = params['questions'];
    if (businessId is! String ||
        sessionId is! String ||
        rawQuestions is! List) {
      _replyError(requestId, -32602, 'invalid user-question/ask params');
      return;
    }
    final questions = <AgentQuestion>[];
    for (final raw in rawQuestions) {
      if (raw is! Map) {
        _replyError(requestId, -32602, 'invalid question entry');
        return;
      }
      final q = _stringKeyMap(raw);
      final id = q['id'];
      final questionText = q['question'];
      final header = q['header'];
      final detail = q['detail'];
      final rawMulti = q['multiSelect'];
      final rawOptions = q['options'];
      if (id is! String ||
          questionText is! String ||
          (header != null && header is! String) ||
          (detail != null && detail is! String) ||
          (rawMulti != null && rawMulti is! bool) ||
          (rawOptions != null && rawOptions is! List)) {
        _replyError(requestId, -32602, 'invalid question fields');
        return;
      }
      List<AgentQuestionOption>? options;
      if (rawOptions is List) {
        options = <AgentQuestionOption>[];
        for (final rawOption in rawOptions) {
          if (rawOption is! Map) {
            _replyError(requestId, -32602, 'invalid question option');
            return;
          }
          final option = _stringKeyMap(rawOption);
          final label = option['label'];
          final description = option['description'];
          if (label is! String ||
              (description != null && description is! String)) {
            _replyError(requestId, -32602, 'invalid question option fields');
            return;
          }
          options.add(
            AgentQuestionOption(
              label: label,
              description: description as String?,
            ),
          );
        }
      }
      questions.add(
        AgentQuestion(
          id: id,
          question: questionText,
          header: header as String?,
          detail: detail as String?,
          options: options,
          multiSelect: rawMulti is bool ? rawMulti : false,
        ),
      );
    }
    if (!_pendingQuestions.containsKey(requestId) &&
        _pendingQuestions.length >= maxPendingRequests) {
      _replyError(requestId, -32000, 'too many pending question requests');
      return;
    }
    _pendingQuestions[requestId] = _PendingQuestion(
      businessRequestId: businessId,
      sessionId: sessionId,
      questions: questions,
    );
    _emit(
      QuestionAsked(
        at: DateTime.now(),
        requestId: requestId,
        businessRequestId: businessId,
        sessionId: sessionId,
        questions: questions,
      ),
    );
  }

  void _onNotification(String method, Map<String, Object?> message) {
    final rawParams = message['params'];
    final params = rawParams is Map
        ? _stringKeyMap(rawParams)
        : const <String, Object?>{};
    if (method == 'session.event') {
      final sessionId = params['sessionId'];
      final rawEvent = params['event'];
      if (sessionId is! String || rawEvent is! Map) {
        _emitProtocolError('invalid session.event params', jsonEncode(params));
        return;
      }
      final mapped = _mapper.map(
        sessionId: sessionId,
        event: _stringKeyMap(rawEvent),
        at: DateTime.now(),
      );
      for (final event in mapped) {
        _trackTurn(event);
        _emit(event);
      }
      return;
    }
    if (method == 'session.status') {
      final sessionId = params['sessionId'];
      final status = params['status'];
      if (sessionId is! String || status is! String) {
        _emitProtocolError('invalid session.status params', jsonEncode(params));
        return;
      }
      final SessionStatus parsed;
      switch (status) {
        case 'idle':
          parsed = SessionStatus.idle;
        case 'running':
          parsed = SessionStatus.running;
        default:
          parsed = SessionStatus.unknown;
      }
      final event = SessionStatusChanged(
        at: DateTime.now(),
        sessionId: sessionId,
        status: parsed,
        rawStatus: status == 'idle' || status == 'running' ? null : status,
      );
      _trackTurn(event);
      _emit(event);
      return;
    }
    // 其它通知忽略。
  }

  void _trackTurn(AgentHostEvent event) {
    if (event is SessionTurnStarted) {
      _turnSeen = true;
      _turnActive = true;
      _activeTurn = event.turn;
    } else if (event is SessionTurnEnded) {
      _turnActive = false;
      _turnSeen = false;
      _activeTurn = null;
    } else if (event is SessionStatusChanged &&
        event.status == SessionStatus.idle) {
      _turnActive = false;
      _activeTurn = null;
    }
  }

  // ---------------------------------------------------------------------------
  // JSON-RPC 出站
  // ---------------------------------------------------------------------------

  Future<Map<String, Object?>> _rpc(
    String method,
    Map<String, Object?>? params, {
    Duration? timeout,
  }) {
    final process = _process;
    if (process == null) {
      return Future<Map<String, Object?>>.error(
        AgentHostException(
          AgentHostErrorCode.hostNotStarted,
          'Agent Host is not running',
        ),
      );
    }
    final id = _nextRpcId++;
    final requestId = RpcRequestId.fromWire(id);
    final pending = _PendingRpc(method);
    _pendingRpcs[requestId] = pending;
    try {
      _writeMessage(<String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': ?params,
      });
    } catch (error) {
      _pendingRpcs.remove(requestId);
      return Future<Map<String, Object?>>.error(error);
    }
    final future = pending.completer.future;
    if (timeout == null) return future;
    return future.timeout(
      timeout,
      onTimeout: () {
        _pendingRpcs.remove(requestId);
        throw AgentTimeoutException(operation: method, timeout: timeout);
      },
    );
  }

  Future<void> _writeMessage(Map<String, Object?> message) async {
    final process = _process;
    if (process == null) {
      throw AgentHostException(
        AgentHostErrorCode.hostNotStarted,
        'Agent Host is not running',
      );
    }
    process.writeLine(jsonEncode(message));
  }

  void _replyError(RpcRequestId requestId, int code, String message) {
    final process = _process;
    if (process == null) return;
    try {
      process.writeLine(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': requestId.toJson(),
          'error': <String, Object?>{'code': code, 'message': message},
        }),
      );
    } catch (_) {
      // 进程已退出：忽略。
    }
  }

  void _rejectAllPending({
    required bool expected,
    int? exitCode,
    String? stderrTail,
  }) {
    final error = AgentHostExitedException(
      expected: expected,
      exitCode: exitCode,
      stderrTail: stderrTail,
    );
    final pendingRpcs = _pendingRpcs.values.toList();
    _pendingRpcs.clear();
    for (final pending in pendingRpcs) {
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(error);
      }
    }
    _pendingApprovals.clear();
    _pendingQuestions.clear();
  }

  void _emit(AgentHostEvent event) {
    if (!_events.isClosed) {
      _events.add(_redactEvent(event));
    }
  }

  /// 对所有出站事件文本字段做脱敏兜底（自定义 mapper 或非 mapper 事件均覆盖）。
  AgentHostEvent _redactEvent(AgentHostEvent event) {
    if (_secrets.isEmpty) return event;
    if (event is AssistantMessage) {
      return AssistantMessage(
        at: event.at,
        sessionId: event.sessionId,
        turn: event.turn,
        step: event.step,
        messageId: event.messageId,
        text: _redact(event.text),
        toolCalls: <AssistantToolCall>[
          for (final call in event.toolCalls)
            AssistantToolCall(
              callId: call.callId,
              name: _redact(call.name),
              argumentsPreview: _redact(call.argumentsPreview),
            ),
        ],
        usage: event.usage,
      );
    }
    if (event is ToolCallStarted) {
      return ToolCallStarted(
        at: event.at,
        sessionId: event.sessionId,
        turn: event.turn,
        step: event.step,
        callId: event.callId,
        toolName: _redact(event.toolName),
        argumentsPreview: _redact(event.argumentsPreview),
      );
    }
    if (event is ToolResultReceived) {
      return ToolResultReceived(
        at: event.at,
        sessionId: event.sessionId,
        turn: event.turn,
        step: event.step,
        callId: event.callId,
        isError: event.isError,
        textPreview: _redact(event.textPreview),
      );
    }
    if (event is SessionTurnEnded) {
      return SessionTurnEnded(
        at: event.at,
        sessionId: event.sessionId,
        turn: event.turn,
        kind: event.kind,
        rawKind: event.rawKind == null ? null : _redact(event.rawKind!),
        errorCode: event.errorCode == null ? null : _redact(event.errorCode!),
        errorMessage: event.errorMessage == null
            ? null
            : _redact(event.errorMessage!),
      );
    }
    if (event is SessionContextResolved) {
      return SessionContextResolved(
        at: event.at,
        sessionId: event.sessionId,
        provider: _redact(event.provider),
        model: _redact(event.model),
        contextWindow: event.contextWindow,
      );
    }
    if (event is SessionStatusChanged) {
      return SessionStatusChanged(
        at: event.at,
        sessionId: event.sessionId,
        status: event.status,
        rawStatus: event.rawStatus == null ? null : _redact(event.rawStatus!),
      );
    }
    if (event is ApprovalRequested) {
      return ApprovalRequested(
        at: event.at,
        requestId: event.requestId,
        approvalEventId: event.approvalEventId,
        sessionId: event.sessionId,
        toolName: _redact(event.toolName),
        callId: event.callId,
        reason: _redact(event.reason),
      );
    }
    if (event is ApprovalResolved) {
      return ApprovalResolved(
        at: event.at,
        approvalEventId: event.approvalEventId,
        callId: event.callId,
        toolName: event.toolName == null ? null : _redact(event.toolName!),
        outcome: event.outcome,
        rawOutcome: event.rawOutcome == null
            ? null
            : _redact(event.rawOutcome!),
        sessionId: event.sessionId,
      );
    }
    if (event is QuestionAsked) {
      return QuestionAsked(
        at: event.at,
        requestId: event.requestId,
        businessRequestId: event.businessRequestId,
        sessionId: event.sessionId,
        questions: <AgentQuestion>[
          for (final q in event.questions)
            AgentQuestion(
              id: q.id,
              question: _redact(q.question),
              header: q.header == null ? null : _redact(q.header!),
              detail: q.detail == null ? null : _redact(q.detail!),
              options: q.options == null
                  ? null
                  : <AgentQuestionOption>[
                      for (final option in q.options!)
                        AgentQuestionOption(
                          label: _redact(option.label),
                          description: option.description == null
                              ? null
                              : _redact(option.description!),
                        ),
                    ],
              multiSelect: q.multiSelect,
            ),
        ],
      );
    }
    if (event is QuestionAnswered) {
      return QuestionAnswered(
        at: event.at,
        requestId: event.requestId,
        businessRequestId: event.businessRequestId,
        sessionId: event.sessionId,
        cancelled: event.cancelled,
        answers: <QuestionAnswerItem>[
          for (final answer in event.answers)
            QuestionAnswerItem(
              id: answer.id,
              selected: <String>[for (final s in answer.selected) _redact(s)],
              custom: answer.custom == null ? null : _redact(answer.custom!),
            ),
        ],
      );
    }
    if (event is UnknownSessionEvent) {
      return UnknownSessionEvent(
        at: event.at,
        sessionId: event.sessionId,
        type: _redact(event.type),
        seq: event.seq,
        dataPreview: _redact(event.dataPreview),
        truncated: event.truncated,
      );
    }
    if (event is AgentHostProtocolError) {
      return AgentHostProtocolError(
        at: event.at,
        code: event.code,
        message: _redact(event.message),
        method: event.method == null ? null : _redact(event.method!),
        framePreview: event.framePreview == null
            ? null
            : _redact(event.framePreview!),
      );
    }
    return event;
  }

  AgentHostException _hostClosed() =>
      AgentHostException(AgentHostErrorCode.hostClosed, 'Agent Host is closed');

  static Map<String, Object?> _stringKeyMap(Map<Object?, Object?> map) =>
      <String, Object?>{
        for (final e in map.entries)
          if (e.key is String) e.key as String: e.value,
      };
}

final class _PendingRpc {
  _PendingRpc(this.method);

  final String method;
  final Completer<Map<String, Object?>> completer =
      Completer<Map<String, Object?>>();
}

final class _PendingApproval {
  _PendingApproval({
    required this.sessionId,
    required this.toolName,
    required this.callId,
  });

  final String sessionId;
  final String toolName;
  final String? callId;
}

final class _PendingQuestion {
  _PendingQuestion({
    required this.businessRequestId,
    required this.sessionId,
    required this.questions,
  });

  final String businessRequestId;
  final String sessionId;
  final List<AgentQuestion> questions;
}
