/// Agent Host 错误码（跨 7D/7E/7F 共享契约）。
enum AgentHostErrorCode {
  hostNotStarted,
  hostAlreadyStarted,
  hostClosed,
  hostBusy,
  invalidConfig,
  invalidArgument,
  sessionNotFound,
  sessionContextLost,
  hostExited,
  rpcError,
  rpcTimeout,
  protocolError,
  protocolIncompatible,
  runtimeUnavailable,
  runtimeEnvironmentPathInvalid,
  runtimeDownloadFailed,
  runtimeVerificationFailed,
  runtimeInstallFailed,
  storeFailure,
  credentialsInvalid,
  unknown,
}

/// 契约层基础异常：所有具体异常继承于此。
class AgentHostException implements Exception {
  AgentHostException(this.code, this.message, {this.cause});

  final AgentHostErrorCode code;

  final String message;

  final Object? cause;

  @override
  String toString() => 'AgentHostException(${code.name}): $message';
}

final class AgentHostExitedException extends AgentHostException {
  AgentHostExitedException({
    this.exitCode,
    this.signal,
    required this.expected,
    this.stderrTail,
    String? message,
  }) : super(
          AgentHostErrorCode.hostExited,
          message ??
              'Agent Host exited (exitCode: $exitCode, signal: $signal, expected: $expected)',
        );

  final int? exitCode;

  final String? signal;

  final bool expected;

  /// 已脱敏的 stderr 尾部（≤2048 字符）。
  final String? stderrTail;
}

final class AgentRpcException extends AgentHostException {
  AgentRpcException({
    required this.rpcCode,
    required this.rpcMessage,
    this.rpcData,
    this.method,
  }) : super(
          AgentHostErrorCode.rpcError,
          'JSON-RPC error $rpcCode${method == null ? '' : ' ($method)'}: $rpcMessage',
        );

  final int rpcCode;

  final String rpcMessage;

  final Object? rpcData;

  final String? method;
}

final class AgentTimeoutException extends AgentHostException {
  AgentTimeoutException({required this.operation, required this.timeout})
      : super(
          AgentHostErrorCode.rpcTimeout,
          'Agent Host operation "$operation" timed out after ${timeout.inMilliseconds} ms',
        );

  final String operation;

  final Duration timeout;
}

/// 协议层异常；[code] 仅使用 [AgentHostErrorCode.protocolError] 或
/// [AgentHostErrorCode.protocolIncompatible]。
final class AgentProtocolException extends AgentHostException {
  AgentProtocolException(super.code, super.message, {super.cause});
}

final class AgentRuntimeException extends AgentHostException {
  AgentRuntimeException(this.runtimeCode, String message, {super.cause})
      : super(runtimeCode, message);

  final AgentHostErrorCode runtimeCode;
}

final class AgentStoreException extends AgentHostException {
  AgentStoreException(String message, {super.cause})
      : super(AgentHostErrorCode.storeFailure, message);
}

final class ModelCredentialsException extends AgentHostException {
  ModelCredentialsException(super.code, super.message, {super.cause});
}

/// 生命周期各阶段的有界超时（固定契约值）。
abstract final class AgentHostTimeouts {
  static const Duration initialize = Duration(seconds: 60);
  static const Duration shortRpc = Duration(seconds: 30);
  static const Duration shutdown = Duration(seconds: 5);
  static const Duration terminateGrace = Duration(seconds: 3);
  static const Duration killWait = Duration(seconds: 5);
}