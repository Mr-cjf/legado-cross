import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/logging/app_logger.dart';
import 'package:legado_cross/core/logging/log_event.dart';

class _RecordingSink implements LogEventSink {
  final List<LogEvent> events = <LogEvent>[];
  final List<String> lines = <String>[];
  int flushCalls = 0;
  int closeCalls = 0;

  @override
  void add(LogEvent event) {
    events.add(event);
    lines.add(event.toJsonLine());
  }

  @override
  Future<void> flush() async {
    flushCalls++;
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }
}

class _ThrowingSink implements LogEventSink {
  @override
  void add(LogEvent event) {
    throw StateError('sink failure');
  }

  @override
  Future<void> flush() async {
    throw StateError('flush failure');
  }

  @override
  Future<void> close() async {
    throw StateError('close failure');
  }
}

class _RecordingSanitizer implements LogEventSanitizer {
  final List<LogEvent> received = <LogEvent>[];

  @override
  LogEvent sanitize(LogEvent event) {
    received.add(event);
    return event;
  }
}

class _ThrowingSanitizer implements LogEventSanitizer {
  @override
  LogEvent sanitize(LogEvent event) {
    throw StateError('sanitizer failure');
  }
}

final DateTime _ts = DateTime.utc(2027, 1, 2, 8, 30);

/// 按契约允许级别构造代表事件（契约第 4 节：没有任何事件码允许 `debug`）。
LogEvent _event(LogLevel level) => switch (level) {
  LogLevel.debug => throw ArgumentError('contract allows no debug event'),
  LogLevel.info => LogEvent.appStarted(timestamp: _ts),
  LogLevel.warn => LogEvent.uiStall(durationMs: 250, timestamp: _ts),
  LogLevel.error => LogEvent.unhandledError(
    level: LogLevel.error,
    errorCategory: LogErrorCategory.unknown,
    timestamp: _ts,
  ),
  LogLevel.fatal => LogEvent.unhandledError(
    level: LogLevel.fatal,
    errorCategory: LogErrorCategory.unknown,
    timestamp: _ts,
  ),
};

const List<LogLevel> _representableLevels = <LogLevel>[
  LogLevel.info,
  LogLevel.warn,
  LogLevel.error,
  LogLevel.fatal,
];

void main() {
  group('NoopLogger', () {
    test('emit/flush/close 无副作用、不抛错且可 const 共享', () async {
      const logger = NoopLogger();
      expect(identical(logger, NoopLogger.instance), isTrue);
      expect(() => logger.emit(_event(LogLevel.fatal)), returnsNormally);
      await expectLater(logger.flush(), completes);
      await expectLater(logger.close(), completes);
      expect(logger, isA<AppLogger>());
    });
  });

  group('PipelineLogger 级别过滤', () {
    test('契约允许级别表中没有 debug，debug 事件无法构造', () {
      final allowed = LogCode.values
          .expand((code) => code.allowedLevels)
          .toSet();
      expect(allowed.contains(LogLevel.debug), isFalse);
      expect(
        () => LogEvent.unhandledError(
          level: LogLevel.debug,
          errorCategory: LogErrorCategory.unknown,
          timestamp: _ts,
        ),
        throwsA(isA<LogValidationException>()),
      );
    });

    test('默认最低写入级别为 info：info/warn/error/fatal 全部进入 sink', () {
      final sink = _RecordingSink();
      final logger = PipelineLogger(sink: sink);
      expect(logger.minLevel, LogLevel.info);
      for (final level in _representableLevels) {
        logger.emit(_event(level));
      }
      expect(sink.events.map((e) => e.level).toList(), _representableLevels);
      expect(sink.lines.length, _representableLevels.length);
    });

    test('可自定义最低级别（warn 时 info 不写入）', () {
      final sink = _RecordingSink();
      final logger = PipelineLogger(sink: sink, minLevel: LogLevel.warn);
      for (final level in _representableLevels) {
        logger.emit(_event(level));
      }
      expect(sink.events.map((e) => e.level).toList(), <LogLevel>[
        LogLevel.warn,
        LogLevel.error,
        LogLevel.fatal,
      ]);
    });

    test('minLevel=debug 时契约允许的级别全部写入', () {
      final sink = _RecordingSink();
      final logger = PipelineLogger(sink: sink, minLevel: LogLevel.debug);
      for (final level in _representableLevels) {
        logger.emit(_event(level));
      }
      expect(sink.events.length, _representableLevels.length);
    });
  });

  group('PipelineLogger 可插拔 sanitizer / sink', () {
    test('emit 先经 sanitizer 再交给 sink，顺序一致', () {
      final sanitizer = _RecordingSanitizer();
      final sink = _RecordingSink();
      final logger = PipelineLogger(sink: sink, sanitizer: sanitizer);
      final first = _event(LogLevel.error);
      final second = _event(LogLevel.fatal);
      logger.emit(first);
      logger.emit(second);
      expect(sanitizer.received, <LogEvent>[first, second]);
      expect(sink.events, <LogEvent>[first, second]);
      expect(sink.lines.length, 2);
      expect(sink.lines[0].endsWith('\n'), isTrue);
    });

    test('低于最低级别的事件不会传给 sanitizer 或 sink', () {
      final sanitizer = _RecordingSanitizer();
      final sink = _RecordingSink();
      final logger = PipelineLogger(
        sink: sink,
        sanitizer: sanitizer,
        minLevel: LogLevel.warn,
      );
      logger.emit(_event(LogLevel.info));
      expect(sanitizer.received, isEmpty);
      expect(sink.events, isEmpty);
      logger.emit(_event(LogLevel.warn));
      expect(sanitizer.received.length, 1);
      expect(sink.events.length, 1);
    });

    test('sink.add 抛错不向业务传播，后续事件仍可写入', () {
      final sink = _ThrowingSink();
      final logger = PipelineLogger(sink: sink);
      expect(() => logger.emit(_event(LogLevel.error)), returnsNormally);

      final okSink = _RecordingSink();
      final okLogger = PipelineLogger(sink: okSink);
      expect(() => okLogger.emit(_event(LogLevel.error)), returnsNormally);
      expect(okSink.events.length, 1);
    });

    test('sanitizer 抛错被吞掉，事件不进入 sink', () {
      final sink = _RecordingSink();
      final logger = PipelineLogger(sink: sink, sanitizer: _ThrowingSanitizer());
      expect(() => logger.emit(_event(LogLevel.error)), returnsNormally);
      expect(sink.events, isEmpty);
    });

    test('flush/close 委托给 sink，sink 抛错也不向业务传播', () async {
      final sink = _RecordingSink();
      final logger = PipelineLogger(sink: sink);
      await logger.flush();
      await logger.close();
      expect(sink.flushCalls, 1);
      expect(sink.closeCalls, 1);

      final failing = PipelineLogger(sink: _ThrowingSink());
      await expectLater(failing.flush(), completes);
      await expectLater(failing.close(), completes);
    });

    test('flush/close 委托是异步完成语义', () async {
      final completer = Completer<void>();
      final sink = _BlockingSink(completer.future);
      final logger = PipelineLogger(sink: sink);
      var closed = false;
      final future = logger.close().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      completer.complete();
      await future;
      expect(closed, isTrue);
    });
  });
}

class _BlockingSink implements LogEventSink {
  _BlockingSink(this.gate);

  final Future<void> gate;

  @override
  void add(LogEvent event) {}

  @override
  Future<void> flush() => gate;

  @override
  Future<void> close() => gate;
}
