import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'system_proxy_types.dart';

/// 外部系统代理命令（如 `reg query`、`scutil --proxy`、`gsettings`）的执行结果。
///
/// [stdout]/[stderr] 已容错解码为字符串，非 UTF-8 字节不会导致抛出。
class SystemProxyCommandResult {
  const SystemProxyCommandResult({
    required this.exitCode,
    this.stdout = '',
    this.stderr = '',
  });

  /// 进程退出码；非 0 表示命令失败（含启动失败/超时降级值）。
  final int exitCode;

  /// 标准输出文本（容错解码，非法字节替换为 U+FFFD）。
  final String stdout;

  /// 标准错误文本（容错解码，非法字节替换为 U+FFFD）。
  final String stderr;
}

/// 外部命令执行器签名；测试可注入假实现，不启动真实进程。
typedef SystemProxyCommandRunner = Future<SystemProxyCommandResult> Function(
  String executable,
  List<String> arguments,
);

/// 命令超时或启动失败时的降级退出码。
const int kSystemProxyCommandFailureExitCode = -1;

/// 外部命令的默认超时。
const Duration kSystemProxyCommandTimeout = Duration(seconds: 5);

/// 用 `Process.start` 执行外部系统代理命令，带总超时、子进程回收与容错解码。
///
/// 不向调用方抛出异常：超时、可执行文件缺失、进程启动失败等一律返回
/// [exitCode] 非 0 的 [SystemProxyCommandResult]，由调用方按「无法读取」降级。
/// `stdout`/`stderr` 按 UTF-8 容错解码（非法字节替换为 U+FFFD）。
/// 超时或异常时终止子进程（先 SIGTERM，宽限期内未退出再 SIGKILL），不遗留进程。
/// 可用作 [SystemProxyCommandRunner] 的默认实现。
Future<SystemProxyCommandResult> runSystemProxyCommand(
  String executable,
  List<String> arguments, {
  Duration timeout = kSystemProxyCommandTimeout,
}) async {
  final Process process;
  try {
    process = await Process.start(executable, arguments);
  } catch (error) {
    return SystemProxyCommandResult(
      exitCode: kSystemProxyCommandFailureExitCode,
      stderr: error.toString(),
    );
  }
  final stdoutFuture = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  final stderrFuture = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  try {
    final outputs = await Future.wait<Object>(<Future<Object>>[
      stdoutFuture,
      stderrFuture,
      process.exitCode,
    ]).timeout(timeout);
    return SystemProxyCommandResult(
      exitCode: outputs[2] as int,
      stdout: outputs[0] as String,
      stderr: outputs[1] as String,
    );
  } on TimeoutException {
    await _terminateSystemProxyProcess(process);
    return const SystemProxyCommandResult(
      exitCode: kSystemProxyCommandFailureExitCode,
      stderr: 'system proxy command timed out',
    );
  } catch (error) {
    await _terminateSystemProxyProcess(process);
    return SystemProxyCommandResult(
      exitCode: kSystemProxyCommandFailureExitCode,
      stderr: error.toString(),
    );
  }
}

/// 终止超时/出错的子进程：先 SIGTERM，宽限期内未退出再 SIGKILL。
///
/// 终止过程的平台差异（Windows 强制终止、进程已退出）一律吞掉，
/// 避免超时/异常路径再次抛出，调用方按失败结果降级。
Future<void> _terminateSystemProxyProcess(Process process) async {
  try {
    process.kill(ProcessSignal.sigterm);
  } catch (_) {
    return;
  }
  try {
    await process.exitCode.timeout(const Duration(milliseconds: 100));
  } catch (_) {
    // 宽限期内未退出或平台不支持该信号：升级为强制终止，尽量不遗留子进程。
    try {
      process.kill(ProcessSignal.sigkill);
    } catch (_) {
      // 进程已退出或平台不支持强制信号：忽略，按失败结果返回。
    }
  }
}

/// 系统代理读取结果的三态。
enum SystemProxyReadStatus {
  /// 读取到系统代理配置（含 PAC-only 配置，由调用方按既有语义降级直连）。
  configured,

  /// 读取成功但当前未配置系统代理。
  unconfigured,

  /// 当前平台/宿主不支持读取系统代理（不访问通道、不启动进程）。
  unsupported,
}

/// 系统代理读取结果：[status] 三态 + 仅 configured 时非空的 [info]。
class SystemProxyReadResult {
  const SystemProxyReadResult.configured(this.info)
    : status = SystemProxyReadStatus.configured;

  const SystemProxyReadResult.unconfigured()
    : status = SystemProxyReadStatus.unconfigured,
      info = null;

  const SystemProxyReadResult.unsupported()
    : status = SystemProxyReadStatus.unsupported,
      info = null;

  final SystemProxyReadStatus status;

  /// 代理配置；unconfigured / unsupported 时为 null。
  final SystemProxyInfo? info;

  bool get isConfigured =>
      status == SystemProxyReadStatus.configured && info != null;

  bool get isUnconfigured => status == SystemProxyReadStatus.unconfigured;

  bool get isUnsupported => status == SystemProxyReadStatus.unsupported;
}

/// 系统代理读取器：各平台各自实现，调用方按能力矩阵选择实现。
abstract class SystemProxyReader {
  Future<SystemProxyReadResult> read();
}

/// 占位读取器：恒返回 [SystemProxyReadStatus.unsupported]。
///
/// 不访问 MethodChannel、不启动任何进程；用于不支持平台与测试默认值。
class NoopProxyReader implements SystemProxyReader {
  const NoopProxyReader();

  @override
  Future<SystemProxyReadResult> read() async =>
      const SystemProxyReadResult.unsupported();
}

/// Android 读取器：调用 `legado/system_proxy` 通道的 `getProxy`。
///
/// 解析语义与原 `SystemProxyProvider.getProxy()` 一致：通道缺失视为不支持；
/// 平台异常、超时或返回值类型错误不向上抛，降级为未配置（直连）。
class AndroidChannelProxyReader implements SystemProxyReader {
  const AndroidChannelProxyReader({
    this.channel = const MethodChannel(kSystemProxyChannelName),
  });

  /// 原生代理通道，可注入；默认 `legado/system_proxy`。
  final MethodChannel channel;

  @override
  Future<SystemProxyReadResult> read() async {
    final Map<Object?, Object?>? raw;
    try {
      raw = await channel
          .invokeMethod<Map<Object?, Object?>>(kSystemProxyGetProxyMethod)
          .timeout(const Duration(seconds: 2));
    } on MissingPluginException {
      // 原生通道未注册（非 Android 或未集成原生实现）：明确标为不支持。
      return const SystemProxyReadResult.unsupported();
    } catch (_) {
      // PlatformException、通道超时或返回值类型错误：不向上抛，按未配置代理
      // （直连）降级，与原 SystemProxyProvider.getProxy() 语义一致。
      return const SystemProxyReadResult.unconfigured();
    }
    if (raw == null || raw.isEmpty) {
      return const SystemProxyReadResult.unconfigured();
    }
    final info = parseProxyInfo(raw);
    if (info == null) {
      return const SystemProxyReadResult.unconfigured();
    }
    return SystemProxyReadResult.configured(info);
  }
}
