import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/logging/log_sanitizer.dart';
import 'agent_host_errors.dart';
import 'agent_host_models.dart' show AgentHostProcessInfo;
import 'agent_model_config.dart';
import 'agent_patch_builder.dart';
import 'agent_process_launcher.dart';
import 'runtime_log.dart';
import 'source_generation_sop.dart';

/// 内嵌 dsh Web 宿主：启动 `dsh --profile web --patch <legado-mcp patch> --port 0 --no-open`，
/// 从 stdout 解析本地监听地址后返回给 WebView。
///
/// 与 [SdkAgentHost] 的区别：Web profile 不走 NDJSON / JSON-RPC 握手，而是
/// 输出一行带 token 的本地 URL；调用方拿到 [Uri] 后直接加载到 WebView，
/// 进程生命周期由 [stop] 管理。
///
/// 生命周期约定（可重入）：
/// - 每次 [start] 创建「一代」私有资源（进程、stdout/stderr 订阅、脱敏机密）；
///   [stop] 只清理自己那一代，所以旧的停止流程绝不会取消新一代的订阅或关掉
///   新一代的进程；
/// - [stop] 在 [start] 尚未就绪（launch 还没返回）时调用会「取消」这一代：
///   启动流程在下一个可中断点丢弃进程并抛 [AgentHostErrorCode.hostExited]；
/// - 成功启动后进程异常退出时清空内部状态并通知 [onUnexpectedExit]，供上层
///   提示重启。
///
/// 安全约束：
/// - 任何异常文本 / 诊断日志都经过 [_WebSession.redact] 脱敏，绝不出现 apiKey、
///   mcpToken 或 Web 访问 token 原文；
/// - 只接受 `scheme == http`、回环 host（`127.x.x.x` / `localhost` / `::1`）、
///   有效端口且 `token` 查询参数非空的 URL。
final class DshWebHost {
  DshWebHost({
    required ResolvedAgentLaunchConfig launchConfig,
    AgentProcessLauncher? launcher,
    this.startTimeout = defaultStartTimeout,
    this.terminateGrace = AgentHostTimeouts.terminateGrace,
    this.killWait = AgentHostTimeouts.killWait,
    this.onUnexpectedExit,
    this.onRuntimeLog,
    bool? isWindows,
    Map<String, String>? inheritedEnvironment,
  }) : _config = launchConfig,
       _launcher = launcher ?? IoAgentProcessLauncher(),
       _isWindows = isWindows ?? Platform.isWindows,
       _parentEnvironment = inheritedEnvironment;

  /// 启动等待监听地址的默认超时。
  static const Duration defaultStartTimeout = Duration(seconds: 30);

  /// dsh Web profile 名。
  static const String webProfile = 'web';

  /// 监听端口 `0`：由内核分配空闲端口，避免与已有 dsh 实例冲突。
  static const String ephemeralPort = '0';

  static final RegExp _httpUrlPattern = RegExp(r'''https?://[^\s"'<>]+''');

  /// stderr / 诊断保留上限（字符）。
  static const int _maxDiagnosticChars = 2048;

  /// 诊断条数上限。
  static const int _maxDiagnosticEntries = 32;

  /// 运行时日志保留条数上限。
  static const int maxRuntimeLogEntries = 300;

  /// 运行时日志保留的 UTF-8 文本总字节上限（64 KiB）。
  static const int maxRuntimeLogBytes = 64 * 1024;

  /// 单条运行时日志的 UTF-8 字节上限（2 KiB，超长保留尾部）。
  static const int maxRuntimeLogLineBytes = 2048;

  final ResolvedAgentLaunchConfig _config;

  final AgentProcessLauncher _launcher;

  /// 等待 stdout 输出监听 URL 的超时（默认 30s）。
  final Duration startTimeout;

  /// 发送 SIGTERM（[AgentHostProcess.terminate]）后等待退出的时长。
  final Duration terminateGrace;

  /// 强杀（[AgentHostProcess.killTree]）后等待退出的时长。
  final Duration killWait;

  /// 成功启动后进程异常退出（非 [stop] 触发）时的回调；参数为退出码，
  /// 拿不到退出码时为 null。实现里不做任何重试，由上层决定是否重启。
  final void Function(int? exitCode)? onUnexpectedExit;

  /// 每新增一条已脱敏运行时日志时回调（供上层透传与变更通知）。
  final void Function(RuntimeLogEntry entry)? onRuntimeLog;

  final bool _isWindows;

  /// 仅用于测试注入父环境。
  final Map<String, String>? _parentEnvironment;

  /// 当前一代宿主实例；null 表示未启动 / 已停止。
  _WebSession? _current;

  /// 正在进行的 stop 及其作用的那一代（用于幂等且不误伤新实例）。
  Future<void>? _stopFuture;
  _WebSession? _stopTarget;

  Uri? _uri;
  final List<String> _diagnostics = <String>[];
  final RuntimeLogBuffer _runtimeLogBuffer = RuntimeLogBuffer(
    maxEntries: maxRuntimeLogEntries,
    maxBytes: maxRuntimeLogBytes,
  );
  final Set<AgentHostProcess> _ownedProcesses = <AgentHostProcess>{};
  int _pendingLaunches = 0;

  /// 最近一次成功解析出的 Web 地址；未启动或已停止时为 null。
  Uri? get uri => _uri;

  /// 是否持有运行中的 dsh Web 进程。
  bool get isRunning => _current?.process != null;

  /// 启动未返回或进程尚未确认退出时，不允许上层另起一个宿主。
  bool get hasPendingProcess =>
      _pendingLaunches != 0 || _ownedProcesses.isNotEmpty;

  /// 仅暴露真实运行进程的非敏感元数据，不包含 Web token。
  AgentHostProcessInfo? get processInfo {
    final process = _current?.process;
    if (process == null) return null;
    return AgentHostProcessInfo(
      processId: process.pid,
      executablePath: _config.runtime.executablePath,
      source: _config.runtime.source,
      spawnViaShell: process.spawnViaShell,
      runtimeVersion: _config.runtime.version,
    );
  }

  /// 脱敏后的诊断日志（stdout / stderr 尾部）。
  List<String> get diagnostics => List<String>.unmodifiable(_diagnostics);

  /// 持续采集的运行时日志（stdout / stderr，含 ready 之后；重启/停止不清空）。
  List<RuntimeLogEntry> get runtimeLogs => _runtimeLogBuffer.entries;

  /// 当前保留运行时日志的 UTF-8 总字节数（读取缓冲计数，不复制不重新编码）。
  int get runtimeLogBytes => _runtimeLogBuffer.bytes;

  // ---------------------------------------------------------------------------
  // 环境
  // ---------------------------------------------------------------------------

  /// 构造子进程环境：继承父环境并清掉所有 `DSH_*` 变量（大小写不敏感，防止
  /// 父进程的 DSH 配置串入）、权威键与模型凭据键，再显式写入
  /// `DSH_HOME` / `DSH_TELEMETRY_MODE=DISABLED`，最后叠加
  /// [buildResolvedAgentLaunchConfig] 产出的 `environment`
  /// （`DEEPSEEK_API_KEY`、`DEEPSEEK_BASE_URL`、代理等）。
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
    environment.removeWhere((key, _) {
      final upper = key.toUpperCase();
      return upper.startsWith('DSH_') || filtered.contains(upper);
    });
    environment.addAll(config.environment);
    // 显式权威值，不依赖 config.environment 是否带齐。
    environment[AgentHostEnvironmentKeys.dshHome] = config.dshHome;
    environment[AgentHostEnvironmentKeys.telemetryMode] =
        AgentHostEnvironmentKeys.telemetryDisabled;
    return environment;
  }

  // ---------------------------------------------------------------------------
  // 生命周期
  // ---------------------------------------------------------------------------

  /// 启动 dsh Web 并返回校验过的本地地址。
  ///
  /// 失败（启动超时、进程提前退出、无法解析 URL、被 [stop] 取消）抛
  /// [AgentHostException] 或其子类，并回收已启动的子进程；异常文本不含 token
  /// 原文。
  Future<Uri> start() async {
    final existing = _current;
    if (existing != null && !existing.startSettledDone) {
      throw AgentHostException(
        AgentHostErrorCode.hostAlreadyStarted,
        'dsh Web host is already starting',
      );
    }
    if (existing != null && existing.process != null) {
      throw AgentHostException(
        AgentHostErrorCode.hostAlreadyStarted,
        'dsh Web host is already running',
      );
    }
    final session = _WebSession((existing?.generation ?? 0) + 1);
    _current = session;
    _uri = null;
    session.secrets
      ..clear()
      ..addAll(<String>[
        if (_config.apiKey != null && _config.apiKey!.isNotEmpty)
          _config.apiKey!,
        _config.mcpToken,
      ]);
    try {
      // 启动前统一校验模型配置：非法枚举/越界 maxTokens 以 invalidConfig 拒绝。
      _config.model.validate();
      await _ensureDirectory(_config.workingDirectory);
      await _ensureDirectory(_config.dshHome);
      await _ensureDirectory(_config.patchesDirectory);
      // 在启动 dsh 前注入书源生成 SOP（<DSH_HOME>/AGENTS.md）；写入失败只记录
      // 诊断，不阻断 dsh 启动（dsh 的 agent-instructions 会在首请求时读取）。
      final sopResult = await writeSourceGenerationSop(
        dshHome: _config.dshHome,
      );
      if (sopResult.status == SourceGenerationSopWriteStatus.failed) {
        _recordDiagnostic(
          session,
          'source generation SOP injection failed: '
          '${sopResult.error ?? 'unknown error'}',
        );
      }
      final patchContent = buildLegadoMcpPatch(
        mcpEndpoint: _config.mcpEndpoint,
        mcpToken: _config.mcpToken,
      );
      final patchFile = await writeLegadoMcpPatchFile(
        patchesDirectory: _config.patchesDirectory,
        content: patchContent,
      );
      final executablePath = _config.runtime.executablePath;
      final arguments = <String>[
        '--profile',
        webProfile,
        '--patch',
        patchFile.path,
        '--port',
        ephemeralPort,
        '--no-open',
      ];
      final environment = buildChildEnvironment(
        _config,
        parentEnvironment: _parentEnvironment,
      );
      final spawnViaShell = shouldSpawnViaShell(
        executablePath,
        isWindows: _isWindows,
      );
      if (session.cancelled) throw const _StartCancelled();
      final process = await _launch(
        executablePath: executablePath,
        arguments: arguments,
        workingDirectory: _config.workingDirectory,
        environment: environment,
        spawnViaShell: spawnViaShell,
      );
      // launch 返回前可能已被 stop 取消：不接管这个进程，立即回收，
      // 否则会留下一个没人管的 dsh Web 进程占着端口。
      if (session.cancelled) {
        await _releaseProcess(process);
        throw const _StartCancelled();
      }
      session.process = process;
      _attachStderr(session, process);
      final uri = await _waitForListenUri(session, process);
      if (session.cancelled) {
        await _releaseProcess(process);
        session.process = null;
        throw const _StartCancelled();
      }
      _uri = uri;
      _watchUnexpectedExit(session, process);
      return uri;
    } on _StartCancelled {
      await _abortSession(session);
      throw AgentHostException(
        AgentHostErrorCode.hostExited,
        'dsh Web host start was cancelled before it became ready',
      );
    } on AgentHostException {
      await _abortSession(session);
      rethrow;
    } catch (error) {
      await _abortSession(session);
      throw AgentHostException(
        AgentHostErrorCode.unknown,
        'failed to start dsh Web host: ${session.redact('$error')}',
      );
    } finally {
      session.markStartSettled();
    }
  }

  /// 停止 dsh Web 进程：关闭 stdin → 释放整棵进程树（见 [_releaseProcess]）。
  /// 幂等、best-effort 不抛；启动中调用会取消该次启动。
  ///
  /// 只清理自己绑定的那一代实例：stop → start → stop 时第二次 stop 会针对
  /// 新一代重新开始，而不是复用已完成的旧 future。
  Future<void> stop() {
    final target = _current;
    final existing = _stopFuture;
    if (existing != null && identical(_stopTarget, target)) return existing;
    final future = _stopInternal(target);
    _stopFuture = future;
    _stopTarget = target;
    return future.whenComplete(() {
      if (identical(_stopFuture, future)) {
        _stopFuture = null;
        _stopTarget = null;
      }
    });
  }

  Future<void> _stopInternal(_WebSession? session) async {
    if (session == null) return;
    if (identical(_current, session)) {
      _current = null;
      _uri = null;
    }
    // 让仍在进行中的 start 在下一个可中断点退出（取消 + 打断 URL 等待）。
    session.cancel();
    if (!session.startSettledDone) {
      // 有界等待：launch 卡死时不让 stop 无限挂起；此时启动流程仍持有取消
      // 标记，launch 返回后会自行回收进程。
      try {
        await session.startSettled.timeout(startTimeout);
      } on TimeoutException {
        // 已在 start 里登记取消：放弃等待即可。
      }
    }
    final process = session.process;
    session.process = null;
    if (process != null) {
      await _releaseProcess(process);
    }
    _flushStderrLine(session);
    await session.cancelStreams();
  }

  Future<void> _abortSession(_WebSession session) async {
    if (identical(_current, session)) {
      _current = null;
      _uri = null;
    }
    final process = session.process;
    session.process = null;
    if (process != null) {
      await _releaseProcess(process);
    }
    _flushStderrLine(session);
    await session.cancelStreams();
  }

  Future<AgentHostProcess> _launch({
    required String executablePath,
    required List<String> arguments,
    required String workingDirectory,
    required Map<String, String> environment,
    required bool spawnViaShell,
  }) async {
    _pendingLaunches++;
    try {
      final process = await _launcher.launch(
        executablePath: executablePath,
        arguments: arguments,
        workingDirectory: workingDirectory,
        environment: environment,
        spawnViaShell: spawnViaShell,
      );
      _ownedProcesses.add(process);
      unawaited(
        process.exitCode.then<void>(
          (_) {
            _ownedProcesses.remove(process);
          },
          // 无法确认退出时保留所有权，阻止上层并行启动另一进程。
          onError: (Object _) {},
        ),
      );
      return process;
    } finally {
      _pendingLaunches--;
    }
  }

  /// 释放一个子进程，确保整棵进程树都被清掉。
  ///
  /// 经 `cmd.exe` 包装启动时（[AgentHostProcess.spawnViaShell]，Windows 上的
  /// `.cmd`/`.bat`），外层 `cmd.exe` 退出并不等于 dsh 子进程退出，所以必须
  /// 在父进程仍存活时先整棵树强杀，不能只 terminate 外层就收工。
  Future<void> _releaseProcess(AgentHostProcess process) async {
    try {
      await process.closeStdin().timeout(AgentHostTimeouts.shutdown);
    } catch (_) {
      // 进程已退出 / stdin 已关闭：EOF 尽力而为。
    }
    if (process.spawnViaShell) {
      // 先杀整棵树（此时父 cmd 还活着，taskkill /T 才能枚举到子进程），
      // 再补一次软终止（幂等）。
      await _killTree(process);
      _terminate(process);
      await _waitExit(process, killWait);
      return;
    }
    _terminate(process);
    var exited = await _waitExit(process, terminateGrace);
    if (!exited) {
      await _killTree(process);
      await _waitExit(process, killWait);
    }
  }

  void _terminate(AgentHostProcess process) {
    try {
      process.terminate();
    } catch (_) {
      // 软终止失败仍继续有界等待 / 强杀。
    }
  }

  Future<void> _killTree(AgentHostProcess process) async {
    try {
      await process.killTree().timeout(killWait);
    } catch (_) {
      // 强杀失败：继续等待并复位。
    }
  }

  Future<bool> _waitExit(AgentHostProcess process, Duration timeout) async {
    try {
      await process.exitCode.timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    } catch (_) {
      // 无退出码不能证明已终止，继续尝试强杀。
      return false;
    }
  }

  /// 成功启动后监视异常退出：清空进程状态与 [uri]，通知 [onUnexpectedExit]。
  ///
  /// 只处理「仍属于该代且未被 stop 认领」的退出，避免与 stop 重复释放。
  void _watchUnexpectedExit(_WebSession session, AgentHostProcess process) {
    void handle(int? code) {
      if (!identical(_current, session)) return;
      if (!identical(session.process, process)) return;
      session.process = null;
      _uri = null;
      _recordDiagnostic(
        session,
        'dsh Web host exited unexpectedly (exitCode: ${code ?? 'unknown'})',
      );
      _flushStderrLine(session);
      unawaited(session.cancelStreams());
      onUnexpectedExit?.call(code);
    }

    unawaited(
      process.exitCode.then(handle, onError: (Object _) => handle(null)),
    );
  }

  // ---------------------------------------------------------------------------
  // stdout / stderr
  // ---------------------------------------------------------------------------

  /// 等待 stdout 中出现本地监听 URL。
  Future<Uri> _waitForListenUri(_WebSession session, AgentHostProcess process) {
    final completer = Completer<Uri>();
    Timer? timer;

    void fail(Object error) {
      if (completer.isCompleted) return;
      completer.completeError(error);
    }

    timer = Timer(startTimeout, () {
      fail(
        AgentTimeoutException(
          operation: 'dsh web start',
          timeout: startTimeout,
        ),
      );
    });

    // stop 取消本代时立即打断等待，不必等满 startTimeout。
    unawaited(session.cancelSignal.then((_) => fail(const _StartCancelled())));

    session.stdoutSub = process.stdoutLines.listen(
      (line) {
        Uri? parsed;
        final match = _httpUrlPattern.firstMatch(line);
        if (match != null) {
          parsed = _parseListenUri(match.group(0)!);
          if (parsed != null) {
            // 先记住 Web token 再记录日志，保证 URL 行中的 token 被脱敏。
            session.rememberSecret(parsed.queryParameters['token']);
          }
        }
        // 日志记录与 URL 解析解耦：ready 之后（completer 已完成）的 stdout
        // 行也持续进入环形缓冲。
        _recordRuntimeLog(session, RuntimeLogSource.stdout, line);
        if (completer.isCompleted) return;
        if (match == null) {
          _recordDiagnostic(session, line);
          return;
        }
        if (parsed == null) {
          _recordDiagnostic(session, line);
          fail(
            AgentHostException(
              AgentHostErrorCode.protocolError,
              'dsh Web host announced an invalid listen URL '
              '(expected http://127.0.0.1:<port>/?token=<token>)',
            ),
          );
          return;
        }
        completer.complete(parsed);
      },
      onError: (Object _) {},
      onDone: () {},
      cancelOnError: false,
    );

    unawaited(
      process.exitCode.then(
        (code) {
          if (completer.isCompleted) {
            // 启动成功后的异常退出交给 _watchUnexpectedExit 处理。
            return;
          }
          final tail = session.stderrDiagnostic();
          fail(
            AgentHostException(
              AgentHostErrorCode.hostExited,
              'dsh Web host exited before announcing a listen URL '
              '(exitCode: $code)${tail.isEmpty ? '' : '; stderr: $tail'}',
            ),
          );
        },
        onError: (Object error) {
          if (completer.isCompleted) return;
          fail(
            AgentHostException(
              AgentHostErrorCode.hostExited,
              'dsh Web host exited before announcing a listen URL: '
              '${session.redact('$error')}',
            ),
          );
        },
      ),
    );

    return completer.future.whenComplete(() {
      timer?.cancel();
    });
  }

  void _attachStderr(_WebSession session, AgentHostProcess process) {
    session.stderrSub = process.stderr.listen(
      (chunk) {
        session.recordStderr(chunk);
        _consumeStderrLine(session, chunk);
      },
      onError: (Object _) {},
      onDone: () => _flushStderrLine(session),
      cancelOnError: false,
    );
  }

  /// 把 stderr 原始字节按换行拆成日志行（跨 chunk 缓冲，非法 UTF-8 容错）。
  void _consumeStderrLine(_WebSession session, List<int> chunk) {
    if (chunk.isEmpty) return;
    final pending = session.stderrLineBuffer;
    var start = 0;
    for (var i = 0; i < chunk.length; i++) {
      if (chunk[i] != 0x0A) continue;
      pending.addAll(chunk.sublist(start, i));
      _emitStderrLine(session, pending);
      pending.clear();
      start = i + 1;
    }
    if (start < chunk.length) {
      pending.addAll(chunk.sublist(start));
    }
    // 不完整超长行保护：只保留尾部，避免缓冲无限增长。
    const maxPendingBytes = maxRuntimeLogLineBytes * 4;
    if (pending.length > maxPendingBytes) {
      pending.removeRange(0, pending.length - maxPendingBytes);
    }
  }

  void _flushStderrLine(_WebSession session) {
    if (session.stderrLineBuffer.isEmpty) return;
    _emitStderrLine(session, session.stderrLineBuffer);
    session.stderrLineBuffer.clear();
  }

  void _emitStderrLine(_WebSession session, List<int> bytes) {
    final line = utf8.decode(bytes, allowMalformed: true);
    _recordRuntimeLog(session, RuntimeLogSource.stderr, line);
  }

  /// 记录一条运行时日志：先截取尾部有界前缀（保留尾部），再经本代机密
  /// redact，最后交给 [LogSanitizer.sanitizeRuntimeText] 轻量脱敏：
  /// 仅去掉 URL 查询值/userinfo 与令牌、密钥，保留主机、端口与路径以便排障。
  void _recordRuntimeLog(
    _WebSession session,
    RuntimeLogSource source,
    String rawLine,
  ) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) return;
    final bounded = _tailBytes(trimmed, maxRuntimeLogLineBytes);
    final redacted = session.redact(bounded);
    final sanitized = LogSanitizer.instance.sanitizeRuntimeText(
      redacted,
      maxBytes: maxRuntimeLogLineBytes,
    );
    if (sanitized.isEmpty) return;
    final entry = RuntimeLogEntry(
      at: DateTime.now(),
      source: source,
      text: sanitized,
    );
    _runtimeLogBuffer.add(entry);
    onRuntimeLog?.call(entry);
  }

  /// 按 UTF-8 字节截取尾部（保留最新内容，不截断多字节字符）。
  static String _tailBytes(String text, int maxBytes) {
    if (maxBytes <= 0) return '';
    var candidate = text;
    if (candidate.length > maxBytes) {
      candidate = candidate.substring(candidate.length - maxBytes);
      // 避免从代理对中间开始。
      if (candidate.isNotEmpty) {
        final first = candidate.codeUnitAt(0);
        if (first >= 0xDC00 && first <= 0xDFFF) {
          candidate = candidate.substring(1);
        }
      }
    }
    final bytes = utf8.encode(candidate);
    if (bytes.length <= maxBytes) return candidate;
    var start = bytes.length - maxBytes;
    while (start < bytes.length && (bytes[start] & 0xC0) == 0x80) {
      start++;
    }
    return utf8.decode(bytes.sublist(start), allowMalformed: true);
  }

  void _recordDiagnostic(_WebSession session, String line) {
    if (_diagnostics.length >= _maxDiagnosticEntries) {
      _diagnostics.removeAt(0);
    }
    _diagnostics.add(session.clip(session.redact(line.trim())));
  }

  // ---------------------------------------------------------------------------
  // 工具
  // ---------------------------------------------------------------------------

  /// 解析并校验监听 URL；不合法返回 null（绝不回显原始文本）。
  static Uri? _parseListenUri(String raw) {
    var candidate = raw.trim();
    while (candidate.isNotEmpty &&
        ').,;:'.contains(candidate[candidate.length - 1])) {
      candidate = candidate.substring(0, candidate.length - 1);
    }
    if (candidate.isEmpty) return null;
    final uri = Uri.tryParse(candidate);
    if (uri == null) return null;
    if (uri.scheme != 'http') return null;
    if (!_isLoopbackHost(uri.host)) return null;
    if (!uri.hasPort || uri.port <= 0 || uri.port > 65535) return null;
    final token = uri.queryParameters['token'];
    if (token == null || token.trim().isEmpty) return null;
    return uri;
  }

  static final RegExp _loopbackIPv4Pattern = RegExp(
    r'^127\.\d{1,3}\.\d{1,3}\.\d{1,3}$',
  );

  static bool _isLoopbackHost(String host) {
    final lower = host.toLowerCase();
    if (lower == 'localhost' || lower == '::1') return true;
    return _loopbackIPv4Pattern.hasMatch(lower);
  }

  Future<void> _ensureDirectory(String path) async {
    final dir = Directory(path);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
  }
}

/// 内部信号：启动过程被 [DshWebHost.stop] 取消。
final class _StartCancelled implements Exception {
  const _StartCancelled();

  @override
  String toString() => 'dsh web start cancelled';
}

/// 一代宿主实例的私有资源。
///
/// 每次 [DshWebHost.start] 新建一代；[DshWebHost.stop] 只清理自己绑定那一代，
/// 因此旧的停止流程绝不会取消新一代的 stdout/stderr 订阅或关掉它的进程。
final class _WebSession {
  _WebSession(this.generation);

  /// 单调递增的代次号（用于复用判断与诊断）。
  final int generation;

  AgentHostProcess? process;
  StreamSubscription<String>? stdoutSub;
  StreamSubscription<List<int>>? stderrSub;

  /// 本代需要脱敏的机密（apiKey、mcpToken、Web 访问 token）。
  final List<String> secrets = <String>[];

  /// 已脱敏前的单个 stderr 行缓冲（跨 chunk）。
  final List<int> stderrLineBuffer = <int>[];

  final List<int> _stderrTail = <int>[];
  int _stderrBytes = 0;

  /// 已被 [DshWebHost.stop] 取消：启动流程必须在下一个可中断点退出。
  bool cancelled = false;

  final Completer<void> _cancelSignal = Completer<void>();
  final Completer<void> _startSettled = Completer<void>();

  /// stop 取消本代时完成，用于打断监听 URL 的等待。
  Future<void> get cancelSignal => _cancelSignal.future;

  /// 本代 start() 结束（成功 / 失败 / 取消）时完成，供 stop 串行等待。
  Future<void> get startSettled => _startSettled.future;

  bool get startSettledDone => _startSettled.isCompleted;

  void cancel() {
    cancelled = true;
    if (!_cancelSignal.isCompleted) _cancelSignal.complete();
  }

  void markStartSettled() {
    if (!_startSettled.isCompleted) _startSettled.complete();
  }

  void rememberSecret(String? secret) {
    if (secret == null || secret.isEmpty) return;
    if (!secrets.contains(secret)) secrets.add(secret);
  }

  /// 任意 `token=<值>` 形态的兜底脱敏（即使 token 尚未被解析出来）。
  static final RegExp _tokenQueryPattern = RegExp(
    r'''(token=)[^\s&"'<>]+''',
    caseSensitive: false,
  );

  String redact(String text) {
    var redacted = text;
    for (final secret in secrets) {
      if (secret.isEmpty) continue;
      redacted = redacted.replaceAll(secret, '***');
    }
    redacted = redacted.replaceAllMapped(
      _tokenQueryPattern,
      (match) => '${match.group(1)}***',
    );
    return redacted;
  }

  /// 截断到诊断长度上限（保留尾部）。
  String clip(String text) => text.length <= DshWebHost._maxDiagnosticChars
      ? text
      : text.substring(text.length - DshWebHost._maxDiagnosticChars);

  void recordStderr(List<int> chunk) {
    if (chunk.isEmpty) return;
    _stderrTail.addAll(chunk);
    _stderrBytes += chunk.length;
    final limit = DshWebHost._maxDiagnosticChars * 2;
    final overflow = _stderrBytes - limit;
    if (overflow > 0) {
      _stderrTail.removeRange(0, overflow);
      _stderrBytes -= overflow;
    }
  }

  String stderrDiagnostic() {
    if (_stderrTail.isEmpty) return '';
    final text = utf8
        .decode(_stderrTail, allowMalformed: true)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (text.isEmpty) return '';
    return clip(redact(text));
  }

  /// 取消本代的 stdout / stderr 订阅（不影响新一代）。
  Future<void> cancelStreams() async {
    final stdoutSub = this.stdoutSub;
    final stderrSub = this.stderrSub;
    this.stdoutSub = null;
    this.stderrSub = null;
    if (stdoutSub != null) {
      try {
        await stdoutSub.cancel().timeout(AgentHostTimeouts.killWait);
      } catch (_) {
        // 已结束：忽略。
      }
    }
    if (stderrSub != null) {
      try {
        await stderrSub.cancel().timeout(AgentHostTimeouts.killWait);
      } catch (_) {
        // 已结束：忽略。
      }
    }
  }
}
