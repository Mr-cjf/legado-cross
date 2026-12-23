import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'agent_host_errors.dart';
import 'agent_host_models.dart' show AgentHostLimits;

/// stdout 单帧：一行 NDJSON。
final class AgentStdoutFrame {
  const AgentStdoutFrame(this.line, {this.oversized = false});

  /// 帧文本（已去除行尾 `\n` 与 `\r`）。
  final String line;

  /// 帧超过 [AgentHostLimits.maxFrameBytes]：内容已截断到上限字节，该行
  /// 剩余字节丢弃到行尾。
  final bool oversized;

  @override
  String toString() =>
      oversized ? 'AgentStdoutFrame(oversized, ${line.length} chars)' : 'AgentStdoutFrame($line)';
}

/// 字节级 stdout 行切分器：按 `\n` 分行、去尾部 `\r`、限制单帧字节上限。
///
/// 单行超过 [maxFrameBytes] 字节时输出一个 [AgentStdoutFrame.oversized] 帧
/// （内容为前 [maxFrameBytes] 字节），该行剩余字节丢弃到下一个换行符，保证
/// 缓冲有界。带 `\r\n` 的 Windows 行尾会去掉 `\r`。
final class AgentStdoutLineSplitter {
  AgentStdoutLineSplitter({this.maxFrameBytes = AgentHostLimits.maxFrameBytes})
      : assert(maxFrameBytes > 0);

  static const int _lineFeed = 0x0A;
  static const int _carriageReturn = 0x0D;

  final int maxFrameBytes;

  final List<int> _buffer = <int>[];
  bool _discarding = false;

  /// 输入一个字节块，返回切分出的完整帧（可能为空）。
  List<AgentStdoutFrame> add(List<int> chunk) {
    final frames = <AgentStdoutFrame>[];
    var start = 0;
    for (var i = 0; i < chunk.length; i++) {
      if (_discarding) {
        if (chunk[i] == _lineFeed) {
          _discarding = false;
          start = i + 1;
        }
        continue;
      }
      if (chunk[i] == _lineFeed) {
        _buffer.addAll(chunk.sublist(start, i));
        frames.add(_finish());
        start = i + 1;
      }
    }
    if (!_discarding && start < chunk.length) {
      _buffer.addAll(chunk.sublist(start));
    }
    if (!_discarding && _buffer.length > maxFrameBytes) {
      frames.add(
        AgentStdoutFrame(
          utf8.decode(_buffer.sublist(0, maxFrameBytes), allowMalformed: true),
          oversized: true,
        ),
      );
      _buffer.clear();
      _discarding = true;
    }
    return frames;
  }

  /// 流结束时冲刷未换行的尾部（可能为空）。
  List<AgentStdoutFrame> flush() {
    if (_buffer.isEmpty || _discarding) return const <AgentStdoutFrame>[];
    return <AgentStdoutFrame>[_finish()];
  }

  AgentStdoutFrame _finish() {
    var bytes = _buffer.sublist(0);
    _buffer.clear();
    if (bytes.isNotEmpty && bytes.last == _carriageReturn) {
      bytes = bytes.sublist(0, bytes.length - 1);
    }
    if (bytes.length > maxFrameBytes) {
      return AgentStdoutFrame(
        utf8.decode(bytes.sublist(0, maxFrameBytes), allowMalformed: true),
        oversized: true,
      );
    }
    return AgentStdoutFrame(utf8.decode(bytes, allowMalformed: true));
  }
}

/// Windows 上 `.cmd`/`.bat`（或调用方显式要求）须经 `cmd.exe /d /s /c`
/// 启动；原生 `.exe` 直接启动；非 Windows 一律直接启动。
bool shouldSpawnViaShell(
  String executablePath, {
  required bool isWindows,
  bool explicitlyRequested = false,
}) {
  if (!isWindows) return false;
  final lower = executablePath.toLowerCase();
  return explicitlyRequested || lower.endsWith('.cmd') || lower.endsWith('.bat');
}

final RegExp _cmdSpecialChars = RegExp(r'[\s"&|<>^()%!]');

/// 构造 `cmd.exe /d /s /c` 的命令行文本。
///
/// - 可执行路径与参数含 `"`、`%`、`\r`/`\n` 时无法在 cmd 规则下安全引用，
///   直接抛 [AgentHostException]（invalidConfig）；
/// - 可执行路径总加双引号（含空格或 `&` 等元字符时安全）；
/// - 参数含空白或 cmd 元字符时加双引号，空参数写成 `""`；不含特殊字符的
///   参数原样保留。
String buildWindowsCmdCommandLine(String executablePath, List<String> arguments) {
  void rejectUnsafe(String value, String what) {
    if (value.contains('"') ||
        value.contains('%') ||
        value.contains('\r') ||
        value.contains('\n') ||
        value.contains('\u0000')) {
      throw AgentHostException(
        AgentHostErrorCode.invalidConfig,
        'unsupported character in Windows cmd $what',
      );
    }
  }

  rejectUnsafe(executablePath, 'executable path');
  String quoteArgument(String value) {
    rejectUnsafe(value, 'argument');
    if (value.isEmpty) return '""';
    if (!_cmdSpecialChars.hasMatch(value)) return value;
    return '"$value"';
  }

  final exe = '"$executablePath"';
  return <String>[exe, ...arguments.map(quoteArgument)].join(' ');
}

/// 已启动子进程的宿主侧抽象（真实实现为 [IoAgentHostProcess]；测试可用假实现）。
abstract class AgentHostProcess {
  int get pid;

  /// 是否经 `cmd.exe`/shell 启动（写入 [AgentHostProcessInfo.spawnViaShell]）。
  bool get spawnViaShell;

  Stream<List<int>> get stderr;

  /// 按行切分后的 stdout 帧（见 [AgentStdoutLineSplitter]）。
  Stream<AgentStdoutFrame> get stdoutFrames;

  /// 便利视图：仅行文本（丢弃 oversized 标记）。
  Stream<String> get stdoutLines => stdoutFrames.map((frame) => frame.line);

  Future<int> get exitCode;

  /// 写一行到 stdin（追加 `\n`）。
  void writeLine(String line);

  /// 关闭 stdin（EOF）。
  Future<void> closeStdin();

  /// 请求进程终止（软终止）。
  void terminate();

  /// 强杀整个进程树（Windows `taskkill /PID <pid> /T /F`，≤5s；其它 `SIGKILL`）。
  /// 失败忽略；不抛。
  Future<void> killTree();
}

/// 进程启动抽象；[IoAgentProcessLauncher] 为 dart:io 实现。
abstract interface class AgentProcessLauncher {
  /// [environment] 为完整环境 map（调用方合并且已去除需覆盖的键；本层不再
  /// 合并）；为 null 时继承父进程环境。
  Future<AgentHostProcess> launch({
    required String executablePath,
    required List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
    bool spawnViaShell = false,
  });
}

/// dart:io 实现：Windows `.cmd`/`.bat`（或显式要求）经
/// `cmd.exe /d /s /c`，原生可执行文件直接启动。
final class IoAgentProcessLauncher implements AgentProcessLauncher {
  IoAgentProcessLauncher({bool? isWindows}) : _isWindows = isWindows ?? Platform.isWindows;

  final bool _isWindows;

  @override
  Future<AgentHostProcess> launch({
    required String executablePath,
    required List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
    bool spawnViaShell = false,
  }) async {
    final useShell = shouldSpawnViaShell(
      executablePath,
      isWindows: _isWindows,
      explicitlyRequested: spawnViaShell,
    );
    final Process process;
    if (useShell) {
      final commandLine = buildWindowsCmdCommandLine(executablePath, arguments);
      process = await Process.start(
        'cmd.exe',
        <String>['/d', '/s', '/c', commandLine],
        workingDirectory: workingDirectory,
        environment: environment,
        includeParentEnvironment: environment == null,
      );
    } else {
      process = await Process.start(
        executablePath,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
        includeParentEnvironment: environment == null,
      );
    }
    return IoAgentHostProcess(process, _isWindows, spawnViaShell: useShell);
  }
}

/// dart:io [Process] 的 [AgentHostProcess] 包装。
final class IoAgentHostProcess implements AgentHostProcess {
  IoAgentHostProcess(this._process, this._isWindows, {required this.spawnViaShell}) {
    _pumpStdout();
  }

  final Process _process;

  final bool _isWindows;

  @override
  final bool spawnViaShell;

  final StreamController<AgentStdoutFrame> _frames = StreamController<AgentStdoutFrame>();

  void _pumpStdout() {
    final splitter = AgentStdoutLineSplitter();
    _process.stdout.listen(
      (List<int> chunk) {
        for (final frame in splitter.add(chunk)) {
          if (!_frames.isClosed) _frames.add(frame);
        }
      },
      onError: (Object _) {},
      onDone: () {
        if (_frames.isClosed) return;
        for (final frame in splitter.flush()) {
          _frames.add(frame);
        }
        _frames.close();
      },
      cancelOnError: false,
    );
  }

  @override
  int get pid => _process.pid;

  @override
  Stream<AgentStdoutFrame> get stdoutFrames => _frames.stream;

  @override
  Stream<String> get stdoutLines => _frames.stream.map((frame) => frame.line);

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  void writeLine(String line) {
    _process.stdin.writeln(line);
    unawaited(_process.stdin.flush());
  }

  @override
  Future<void> closeStdin() async {
    try {
      await _process.stdin.close();
    } catch (_) {
      // 进程已退出时可能抛出；EOF 尽力而为。
    }
  }

  @override
  void terminate() {
    try {
      _process.kill();
    } catch (_) {
      // 进程已退出；忽略。
    }
  }

  @override
  Future<void> killTree() async {
    if (_isWindows) {
      try {
        await Process.run(
          'taskkill',
          <String>['/PID', '${_process.pid}', '/T', '/F'],
        ).timeout(const Duration(seconds: 5));
      } catch (_) {
        // taskkill 失败/超时/进程已退出：忽略。
      }
      return;
    }
    try {
      _process.kill(ProcessSignal.sigkill);
    } catch (_) {
      // 进程已退出；忽略。
    }
  }
}
