import 'dart:async';
import 'dart:math';

import 'log_event.dart';

/// 关联 ID 上下文（`taskId` / `requestId`），通过 Zone 向下传递。
///
/// 契约第 7 节：
/// - `taskId`：一次书源操作或后台任务的标识；子操作以 [forTask] 新建作用域，
///   不携带父请求的 `requestId`；
/// - `requestId`：一次 HTTP 逻辑请求的标识，由 [generateRequestId] 生成并在
///   会话内唯一，随 [forRequest] 与当前 `taskId` 并存；
/// - 只沿调用链向下传递：晚到的异步回调只能看到自己原来的上下文；不使用任何
///   保存“当前 ID”的可变静态全局状态（仅静态持有 Zone 键与请求 ID 去重集合）。
///
/// 用法：
/// ```dart
/// await LogContext.run(context, () async {
///   final current = LogContext.current; // 读取本作用域上下文
///   await doWork();
/// });
/// ```
class LogContext {
  /// 构造并校验 ID 格式；非法格式抛 [LogValidationException]（含固定原因码，
  /// 不携带原始值）。
  LogContext({String? taskId, String? requestId})
    : taskId = _checkTaskId(taskId),
      requestId = _checkRequestId(requestId);

  /// 根上下文：既无 `taskId` 也无 `requestId`。
  factory LogContext.root() => LogContext();

  /// 书源操作标识（`t-…` 或 `op-<n>`）；无关联时为 null。
  final String? taskId;

  /// HTTP 逻辑请求标识（`r-…`）；无关联时为 null。
  final String? requestId;

  static final Object _zoneKey = Object();
  static final Random _random = Random.secure();
  static final Set<String> _issuedRequestIds = <String>{};

  static const String _alphabet = '0123456789abcdefghijklmnopqrstuvwxyz';
  static const int _generatedIdLength = 16;

  /// 当前 Zone 中的上下文；不在任何 [run]/[runSync] 作用域内时为 null。
  static LogContext? get current => Zone.current[_zoneKey] as LogContext?;

  /// 在 [context] 绑定的 Zone 中执行异步体 [body]；并发作用域互不干扰。
  static Future<T> run<T>(LogContext context, Future<T> Function() body) {
    return runZoned(body, zoneValues: <Object?, Object?>{_zoneKey: context});
  }

  /// 同步版本的 Zone 绑定（解析等同步链路使用）。
  static T runSync<T>(LogContext context, T Function() body) {
    return runZoned(body, zoneValues: <Object?, Object?>{_zoneKey: context});
  }

  /// 生成 `t-<16 位小写字母数字>` 本地任务标识（格式符合契约）。
  static String generateTaskId() =>
      't-${_randomAlphanumeric(_generatedIdLength)}';

  /// 生成 `r-<16 位小写字母数字>` 请求标识，保证同一进程会话内不重复。
  static String generateRequestId() {
    while (true) {
      final id = 'r-${_randomAlphanumeric(_generatedIdLength)}';
      if (_issuedRequestIds.add(id)) return id;
    }
  }

  /// 由既有书源操作号派生 `taskId`：`op-<操作号>`。
  ///
  /// 操作号为 0–999999999（`^op-\d{1,9}$`），越界抛 [LogValidationException]。
  static String operationTaskId(int operationNumber) {
    if (operationNumber < 0 || operationNumber > 999999999) {
      throw const LogValidationException('invalid_operation_number');
    }
    return 'op-$operationNumber';
  }

  /// 新建子任务作用域：替换 `taskId`，不继承当前 `requestId`。
  LogContext forTask(String taskId) => LogContext(taskId: taskId);

  /// 为当前作用域附加请求标识（保留现有 `taskId`）。
  LogContext forRequest(String requestId) =>
      LogContext(taskId: taskId, requestId: requestId);

  static String? _checkTaskId(String? value) {
    if (value == null) return null;
    if (!isValidLogTaskId(value)) {
      throw const LogValidationException('invalid_task_id');
    }
    return value;
  }

  static String? _checkRequestId(String? value) {
    if (value == null) return null;
    if (!isValidLogRequestId(value)) {
      throw const LogValidationException('invalid_request_id');
    }
    return value;
  }

  static String _randomAlphanumeric(int length) {
    final buffer = StringBuffer();
    for (var i = 0; i < length; i++) {
      buffer.write(_alphabet[_random.nextInt(_alphabet.length)]);
    }
    return buffer.toString();
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LogContext &&
          other.taskId == taskId &&
          other.requestId == requestId;

  @override
  int get hashCode => Object.hash(taskId, requestId);

  @override
  String toString() => 'LogContext(taskId: $taskId, requestId: $requestId)';
}
