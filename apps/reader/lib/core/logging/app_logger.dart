import 'log_event.dart';

/// 日志记录入口（纯 Dart 接口）。
///
/// - [emit] 同步返回、不得向业务抛错（内部完成为异步入队）；
/// - [flush] 限时落盘；[close] 关闭并释放资源；
/// - 实现必须吞掉日志内部异常，不向业务传播。
abstract interface class AppLogger {
  /// 提交一条事件；低于最低写入级别（默认 `info`，`debug` 不落盘）的事件被丢弃。
  void emit(LogEvent event);

  /// 刷新已入队事件。
  Future<void> flush();

  /// 关闭记录器。
  Future<void> close();
}

/// 空实现：不记录任何事件，所有操作无副作用且不抛错（默认 OFF 时使用）。
class NoopLogger implements AppLogger {
  const NoopLogger();

  /// 共享的无状态实例。
  static const NoopLogger instance = NoopLogger();

  @override
  void emit(LogEvent event) {}

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

/// 可插拔落盘端（后续由 `rolling_log_sink.dart` 实现）。
///
/// 实现负责：序列化校验（单行 ≤ 4096 字节，见 [LogEvent.toJsonLine]）、
/// 队列/丢弃统计与写入；[add] 不得向调用方抛错，超限事件拒写并计入丢弃统计。
abstract interface class LogEventSink {
  /// 接收一条已通过级别过滤的事件。
  void add(LogEvent event);

  /// 刷新待写事件。
  Future<void> flush();

  /// 关闭并释放资源。
  Future<void> close();
}

/// 可插拔脱敏端（后续由 `log_sanitizer.dart` 实现）。
///
/// 按字段白名单重建并脱敏事件；返回值必须是符合契约的 [LogEvent]。
abstract interface class LogEventSanitizer {
  /// 返回脱敏后的事件；不得向调用方抛错。
  LogEvent sanitize(LogEvent event);
}

/// 默认组合记录器：级别过滤 → 可选脱敏 → sink。
///
/// 级别过滤：低于 [minLevel] 的事件直接丢弃（默认 `info`，即 `debug` 永不
/// 进入 sink/落盘/导出）。日志内部任何异常（sanitizer 或 sink 抛出）都被
/// 吞掉，不影响业务。
class PipelineLogger implements AppLogger {
  PipelineLogger({
    required this.sink,
    this.sanitizer,
    this.minLevel = LogLevel.info,
  });

  /// 下游落盘端。
  final LogEventSink sink;

  /// 可选脱敏端；为空时不脱敏（事件字段本身已由契约白名单约束）。
  final LogEventSanitizer? sanitizer;

  /// 最低写入级别（默认 [LogLevel.info]）。
  final LogLevel minLevel;

  @override
  void emit(LogEvent event) {
    if (event.level.weight < minLevel.weight) return;
    try {
      final sanitized = sanitizer == null
          ? event
          : sanitizer!.sanitize(event);
      if (sanitized.level.weight < minLevel.weight) return;
      sink.add(sanitized);
    } on Object {
      // 日志内部失败不得影响业务。
    }
  }

  @override
  Future<void> flush() async {
    try {
      await sink.flush();
    } on Object {
      // 落盘失败不向业务抛出。
    }
  }

  @override
  Future<void> close() async {
    try {
      await sink.close();
    } on Object {
      // 关闭失败不向业务抛出。
    }
  }
}
