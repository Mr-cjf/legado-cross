import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show FlutterError, FlutterErrorDetails, FlutterExceptionHandler;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/global_error_capture.dart';
import 'package:legado_cross/core/logging/app_logger.dart';
import 'package:legado_cross/core/logging/log_event.dart';

typedef _Hooks = ({
  FlutterExceptionHandler? flutter,
  ui.ErrorCallback? platform,
  ErrorWidgetBuilder builder,
});

_Hooks _snapshotHooks() => (
  flutter: FlutterError.onError,
  platform: ui.PlatformDispatcher.instance.onError,
  builder: ErrorWidget.builder,
);

void _restoreHooks(_Hooks hooks) {
  FlutterError.onError = hooks.flutter;
  ui.PlatformDispatcher.instance.onError = hooks.platform;
  ErrorWidget.builder = hooks.builder;
}

/// 记录型 logger：仅收集事件，不落盘、不抛错。
class _RecordingLogger implements AppLogger {
  final List<LogEvent> events = <LogEvent>[];

  @override
  void emit(LogEvent event) {
    events.add(event);
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

/// 每次 emit 都抛错的 logger（模拟日志内部失败）。
class _ThrowingLogger implements AppLogger {
  int calls = 0;

  @override
  void emit(LogEvent event) {
    calls++;
    throw StateError('logger-broken');
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

/// emit 内同步重入钩子的 logger（模拟日志内部再次触发异常钩子）。
class _ReentrantLogger implements AppLogger {
  _ReentrantLogger(this.reenter);

  final void Function() reenter;
  int calls = 0;

  @override
  void emit(LogEvent event) {
    calls++;
    reenter();
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

void main() {
  group('classifyErrorCategory（契约 6.6：固定类型与结构化错误码）', () {
    test('按固定异常类型映射，不读取 message 文本做关键词分类', () {
      expect(classifyErrorCategory(null), LogErrorCategory.unknown);
      expect(
        classifyErrorCategory(TimeoutException('x')),
        LogErrorCategory.timeout,
      );
      expect(
        classifyErrorCategory(const TlsException('x')),
        LogErrorCategory.tls,
      );
      // HandshakeException 是 TlsException 的子类，一并归 tls。
      expect(
        classifyErrorCategory(const HandshakeException('x')),
        LogErrorCategory.tls,
      );
      expect(
        classifyErrorCategory(const HttpException('x')),
        LogErrorCategory.http,
      );
      expect(
        classifyErrorCategory(const FormatException('x')),
        LogErrorCategory.parse,
      );
      expect(
        classifyErrorCategory(const FileSystemException('x')),
        LogErrorCategory.storage,
      );
      expect(
        classifyErrorCategory(const SocketException('x')),
        LogErrorCategory.connection,
      );

      // StateError / ArgumentError / RangeError 及其他未知类型 → unknown，
      // 即使 message 中含其它类别的关键词也绝不改判。
      expect(
        classifyErrorCategory(StateError('TimeoutException TLS refused')),
        LogErrorCategory.unknown,
      );
      expect(
        classifyErrorCategory(ArgumentError('HttpException dns')),
        LogErrorCategory.unknown,
      );
      expect(
        classifyErrorCategory(RangeError('FormatException permission')),
        LogErrorCategory.unknown,
      );
      expect(
        classifyErrorCategory(Exception('SocketException reset')),
        LogErrorCategory.unknown,
      );
      expect(
        classifyErrorCategory('TimeoutException'),
        LogErrorCategory.unknown,
      );
      expect(classifyErrorCategory(42), LogErrorCategory.unknown);
    });

    test('SocketException 仅按本端结构化错误码表细分 refused/unreachable/reset', () {
      LogErrorCategory socket(int code, String os) => classifyErrorCategory(
        SocketException('ignored', osError: OSError('ignored', code)),
        operatingSystem: os,
      );

      expect(socket(10061, 'windows'), LogErrorCategory.refused);
      expect(socket(10051, 'windows'), LogErrorCategory.unreachable);
      expect(socket(10054, 'windows'), LogErrorCategory.reset);
      expect(socket(5, 'windows'), LogErrorCategory.connection);

      expect(socket(61, 'macos'), LogErrorCategory.refused);
      expect(socket(51, 'ios'), LogErrorCategory.unreachable);
      expect(socket(54, 'macos'), LogErrorCategory.reset);

      expect(socket(111, 'linux'), LogErrorCategory.refused);
      expect(socket(113, 'android'), LogErrorCategory.unreachable);
      expect(socket(104, 'linux'), LogErrorCategory.reset);

      // 不同端不混用错误码表：61 在 Linux 上不是 refused，10061 在 Linux 上未知。
      expect(socket(61, 'linux'), LogErrorCategory.connection);
      expect(socket(10061, 'linux'), LogErrorCategory.connection);
      expect(socket(61, 'unknown-os'), LogErrorCategory.connection);
    });

    test('FileSystemException 仅在结构化错误码为权限拒绝时归 permission', () {
      LogErrorCategory fileSystem(int? code, String os) =>
          classifyErrorCategory(
            FileSystemException(
              'ignored',
              'ignored-path',
              code == null ? null : OSError('ignored', code),
            ),
            operatingSystem: os,
          );

      expect(fileSystem(null, 'windows'), LogErrorCategory.storage);
      expect(fileSystem(2, 'windows'), LogErrorCategory.storage);
      expect(fileSystem(5, 'windows'), LogErrorCategory.permission);
      expect(fileSystem(13, 'linux'), LogErrorCategory.permission);
      expect(fileSystem(1, 'macos'), LogErrorCategory.permission);
      expect(fileSystem(2, 'linux'), LogErrorCategory.storage);
      expect(fileSystem(13, 'windows'), LogErrorCategory.storage);
    });
  });

  group('全局异常钩子', () {
    late _Hooks saved;
    late _RecordingLogger logger;
    late GlobalErrorCapture capture;

    setUp(() {
      saved = _snapshotHooks();
      logger = _RecordingLogger();
      capture = GlobalErrorCapture(logger: logger);
    });

    tearDown(() {
      capture.restore();
      _restoreHooks(saved);
    });

    /// 安装前把原回调设为给定函数（缺省为无副作用的记录/返回）。
    void installHooks({
      FlutterExceptionHandler? flutterOnError,
      ui.ErrorCallback? platformOnError,
    }) {
      FlutterError.onError = flutterOnError ?? (FlutterErrorDetails details) {};
      ui.PlatformDispatcher.instance.onError = platformOnError;
      capture.install();
    }

    test('install 安装钩子且幂等；FlutterError 记 error 并链式调用原回调', () {
      final presented = <FlutterErrorDetails>[];
      FlutterError.onError = presented.add;
      final originalBuilder = ErrorWidget.builder;
      capture.install();
      expect(capture.isInstalled, isTrue);
      expect(FlutterError.onError, isNot(same(presented.add)));
      expect(ui.PlatformDispatcher.instance.onError, isNotNull);
      expect(ErrorWidget.builder, isNot(same(originalBuilder)));

      // 重复安装不得把自身当成原回调。
      capture.install();

      final details = FlutterErrorDetails(
        exception: TimeoutException('sentinel-timeout-message'),
        stack: StackTrace.current,
      );
      FlutterError.onError!(details);

      expect(presented, hasLength(1));
      expect(presented.single, same(details));
      expect(logger.events, hasLength(1));

      final event = logger.events.single;
      expect(event.code, LogCode.unhandledError);
      expect(event.module, LogModule.app);
      expect(event.level, LogLevel.error);
      expect(event.errorCategory, LogErrorCategory.timeout);
      expect(event.toJson().keys.toSet(), <String>{
        'schemaVersion',
        'timestamp',
        'level',
        'module',
        'code',
        'errorCategory',
      });
      // 原始异常文本不进入事件。
      expect(event.toJson().toString(), isNot(contains('sentinel')));
    });

    test('PlatformDispatcher 记 fatal，链式调用原回调并原样返回其结果', () {
      final originalCalls = <(Object, StackTrace)>[];
      var originalResult = false;
      installHooks(
        platformOnError: (Object error, StackTrace stack) {
          originalCalls.add((error, stack));
          return originalResult;
        },
      );

      final stack = StackTrace.current;
      final first = const FormatException('sentinel-format');
      expect(ui.PlatformDispatcher.instance.onError!(first, stack), isFalse);
      expect(originalCalls, hasLength(1));
      expect(originalCalls.single.$1, same(first));
      expect(originalCalls.single.$2, same(stack));

      originalResult = true;
      final second = StateError('sentinel-state');
      expect(ui.PlatformDispatcher.instance.onError!(second, stack), isTrue);
      expect(originalCalls, hasLength(2));
      expect(originalCalls.last.$1, same(second));

      expect(logger.events, hasLength(2));
      expect(logger.events[0].code, LogCode.unhandledError);
      expect(logger.events[0].level, LogLevel.fatal);
      expect(logger.events[0].errorCategory, LogErrorCategory.parse);
      expect(logger.events[1].level, LogLevel.fatal);
      expect(logger.events[1].errorCategory, LogErrorCategory.unknown);
    });

    test('PlatformDispatcher 无原回调时返回 false（不吞未处理异常）', () {
      installHooks(platformOnError: null);
      final result = ui.PlatformDispatcher.instance.onError!(
        StateError('no-original'),
        StackTrace.current,
      );
      expect(result, isFalse);
      expect(logger.events, hasLength(1));
      expect(logger.events.single.level, LogLevel.fatal);
    });

    test('runGuarded 记 fatal，保留 body 返回值与原 onError 调用', () async {
      final recorded = <(Object, StackTrace)>[];
      final done = Completer<void>();
      final error = StateError('zone-error');
      final stack = StackTrace.current;

      final value = capture.runGuarded<int>(
        () {
          scheduleMicrotask(() => Error.throwWithStackTrace(error, stack));
          return 42;
        },
        onError: (Object error, StackTrace stack) {
          recorded.add((error, stack));
          done.complete();
        },
      );
      expect(value, 42);
      await done.future.timeout(const Duration(seconds: 5));

      expect(recorded, hasLength(1));
      expect(recorded.single.$1, same(error));
      expect(logger.events, hasLength(1));
      expect(logger.events.single.code, LogCode.unhandledError);
      expect(logger.events.single.level, LogLevel.fatal);
      expect(logger.events.single.errorCategory, LogErrorCategory.unknown);
    });

    test('runGuarded 未提供 onError 时把错误转发给父 Zone（不吞异常）', () async {
      final forwarded = Completer<(Object, StackTrace)>();
      final error = StateError('forwarded');
      final stack = StackTrace.current;

      runZonedGuarded<void>(
        () {
          capture.runGuarded<void>(() {
            scheduleMicrotask(() => Error.throwWithStackTrace(error, stack));
          });
        },
        (Object error, StackTrace stack) {
          forwarded.complete((error, stack));
        },
      );

      final result = await forwarded.future.timeout(const Duration(seconds: 5));
      expect(result.$1, same(error));
      expect(logger.events, hasLength(1));
      expect(logger.events.single.level, LogLevel.fatal);
    });

    test('同一错误经 FlutterError + PlatformDispatcher + zone 上报只记一条', () async {
      final flutterOriginal = <FlutterErrorDetails>[];
      final platformOriginal = <Object>[];
      installHooks(
        flutterOnError: flutterOriginal.add,
        platformOnError: (Object error, StackTrace stack) {
          platformOriginal.add(error);
          return true;
        },
      );

      final error = StateError('same-error');
      final stack = StackTrace.current;

      FlutterError.onError!(
        FlutterErrorDetails(exception: error, stack: stack),
      );
      expect(ui.PlatformDispatcher.instance.onError!(error, stack), isTrue);

      final zoneDone = Completer<void>();
      capture.runGuarded<void>(() {
        scheduleMicrotask(() => Error.throwWithStackTrace(error, stack));
      }, onError: (Object error, StackTrace stack) => zoneDone.complete());
      await zoneDone.future.timeout(const Duration(seconds: 5));

      // 去重只作用于事件：三个原回调仍各自被调用一次。
      expect(flutterOriginal, hasLength(1));
      expect(platformOriginal, hasLength(1));
      expect(logger.events, hasLength(1));
      // 第一条来自 FlutterError.onError，级别为 error。
      expect(logger.events.single.level, LogLevel.error);
      expect(logger.events.single.code, LogCode.unhandledError);
    });

    test('不同错误对象不被合并（即使栈相同）', () {
      installHooks();
      final stack = StackTrace.current;
      FlutterError.onError!(
        FlutterErrorDetails(exception: StateError('a'), stack: stack),
      );
      FlutterError.onError!(
        FlutterErrorDetails(exception: StateError('b'), stack: stack),
      );
      // 同一对象再次上报 → 去重。
      final repeated = StateError('c');
      FlutterError.onError!(
        FlutterErrorDetails(exception: repeated, stack: stack),
      );
      FlutterError.onError!(
        FlutterErrorDetails(exception: repeated, stack: stack),
      );
      expect(logger.events, hasLength(3));
    });

    test('去重窗口为最近 N 条：窗口外同一对象可再次记录', () {
      final small = GlobalErrorCapture(logger: logger, dedupeWindow: 1);
      addTearDown(small.restore);
      FlutterError.onError = (FlutterErrorDetails details) {};
      ui.PlatformDispatcher.instance.onError = null;
      small.install();

      final stack = StackTrace.current;
      final errorA = StateError('a');
      final errorB = StateError('b');
      FlutterError.onError!(
        FlutterErrorDetails(exception: errorA, stack: stack),
      );
      FlutterError.onError!(
        FlutterErrorDetails(exception: errorB, stack: stack),
      );
      FlutterError.onError!(
        FlutterErrorDetails(exception: errorA, stack: stack),
      );
      expect(logger.events, hasLength(3));
    });

    test('logger 抛错不影响原回调、不向外抛，且后续仍可继续捕获', () {
      final throwing = _ThrowingLogger();
      final presented = <FlutterErrorDetails>[];
      final platformCalls = <Object>[];
      final throwingCapture = GlobalErrorCapture(logger: throwing);
      addTearDown(throwingCapture.restore);

      FlutterError.onError = presented.add;
      ui.PlatformDispatcher.instance.onError =
          (Object error, StackTrace stack) {
            platformCalls.add(error);
            return true;
          };
      throwingCapture.install();

      final details = FlutterErrorDetails(
        exception: StateError('outer'),
        stack: StackTrace.current,
      );
      expect(() => FlutterError.onError!(details), returnsNormally);
      expect(presented, hasLength(1));
      expect(presented.single, same(details));
      expect(throwing.calls, 1);

      expect(
        ui.PlatformDispatcher.instance.onError!(
          StateError('platform'),
          StackTrace.current,
        ),
        isTrue,
      );
      expect(platformCalls, hasLength(1));
      expect(throwing.calls, 2);

      expect(
        () => FlutterError.onError!(
          FlutterErrorDetails(
            exception: TimeoutException('next'),
            stack: StackTrace.current,
          ),
        ),
        returnsNormally,
      );
      expect(presented, hasLength(2));
      expect(throwing.calls, 3);
      expect(logger.events, isEmpty);
    });

    test('logger.emit 内同步重入钩子不递归、不重复记录，原回调只调一次', () {
      late _ReentrantLogger reentrant;
      final inner = StateError('logger-internal');
      reentrant = _ReentrantLogger(() {
        FlutterError.onError!(
          FlutterErrorDetails(exception: inner, stack: StackTrace.current),
        );
        ui.PlatformDispatcher.instance.onError!(inner, StackTrace.current);
      });
      final reentrantCapture = GlobalErrorCapture(logger: reentrant);
      addTearDown(reentrantCapture.restore);

      final presented = <FlutterErrorDetails>[];
      FlutterError.onError = presented.add;
      ui.PlatformDispatcher.instance.onError = (
        Object error,
        StackTrace stack,
      ) => true;
      reentrantCapture.install();

      final details = FlutterErrorDetails(
        exception: StateError('outer'),
        stack: StackTrace.current,
      );
      expect(() => FlutterError.onError!(details), returnsNormally);
      expect(reentrant.calls, 1);
      expect(presented, hasLength(1));
      expect(presented.single, same(details));
    });

    test('logger 可在安装后替换（首帧后注入真实记录器）', () {
      installHooks();
      final replacement = _RecordingLogger();
      capture.logger = replacement;

      FlutterError.onError!(
        FlutterErrorDetails(
          exception: StateError('late-logger'),
          stack: StackTrace.current,
        ),
      );
      expect(logger.events, isEmpty);
      expect(replacement.events, hasLength(1));
      expect(replacement.events.single.code, LogCode.unhandledError);
    });

    test('未注入 logger 时默认 NoopLogger，捕获安全且原错误语义不变', () {
      final noLoggerCapture = GlobalErrorCapture();
      addTearDown(noLoggerCapture.restore);
      expect(noLoggerCapture.logger, same(NoopLogger.instance));

      final presented = <FlutterErrorDetails>[];
      final platformCalls = <Object>[];
      FlutterError.onError = presented.add;
      ui.PlatformDispatcher.instance.onError =
          (Object error, StackTrace stack) {
            platformCalls.add(error);
            return true;
          };
      noLoggerCapture.install();

      final details = FlutterErrorDetails(
        exception: StateError('no-logger'),
        stack: StackTrace.current,
      );
      expect(() => FlutterError.onError!(details), returnsNormally);
      expect(presented, hasLength(1));
      expect(presented.single, same(details));

      expect(
        ui.PlatformDispatcher.instance.onError!(
          ArgumentError('no-logger-platform'),
          StackTrace.current,
        ),
        isTrue,
      );
      expect(platformCalls, hasLength(1));

      final zoneSaw = <Object>[];
      final zoneDone = Completer<void>();
      noLoggerCapture.runGuarded<void>(
        () {
          scheduleMicrotask(
            () => Error.throwWithStackTrace(
              StateError('no-logger-zone'),
              StackTrace.current,
            ),
          );
        },
        onError: (Object error, StackTrace stack) {
          zoneSaw.add(error);
          zoneDone.complete();
        },
      );
      // 同步返回后等待微任务；此测试只验证“不抛错、原回调仍调用”。
      return zoneDone.future.then((_) {
        expect(zoneSaw, hasLength(1));
      });
    });

    test('restore 还原三个钩子，restore 后不再记录', () {
      void originalFlutter(FlutterErrorDetails details) {}
      bool originalPlatform(Object error, StackTrace stack) => true;
      final originalBuilder = ErrorWidget.builder;
      FlutterError.onError = originalFlutter;
      ui.PlatformDispatcher.instance.onError = originalPlatform;
      capture.install();
      expect(capture.isInstalled, isTrue);

      capture.restore();
      expect(capture.isInstalled, isFalse);
      expect(FlutterError.onError, same(originalFlutter));
      expect(ui.PlatformDispatcher.instance.onError, same(originalPlatform));
      expect(ErrorWidget.builder, same(originalBuilder));

      FlutterError.onError!(
        FlutterErrorDetails(
          exception: StateError('after-restore'),
          stack: StackTrace.current,
        ),
      );
      expect(logger.events, isEmpty);
      // 二次 restore 幂等。
      expect(capture.restore, returnsNormally);
    });
  });

  group('ErrorWidget 安全占位（P1-21）', () {
    testWidgets('固定文案，不暴露异常原文/堆栈/路径，且不产生事件', (WidgetTester tester) async {
      final saved = _snapshotHooks();
      addTearDown(() => _restoreHooks(saved));
      final logger = _RecordingLogger();
      final capture = GlobalErrorCapture(logger: logger);
      addTearDown(capture.restore);
      FlutterError.onError = (FlutterErrorDetails details) {};
      ui.PlatformDispatcher.instance.onError = null;
      capture.install();

      const sentinelPath = r'C:\sentinel-dir\sentinel-file.json';
      const sentinelUrl =
          'https://sentinel-user:sentinel-pass@sentinel-host.example/sentinel-path?token=sentinel-token';
      final details = FlutterErrorDetails(
        exception: StateError('sentinel-exception-message $sentinelUrl'),
        stack: StackTrace.fromString('#0 sentinelFrame ($sentinelPath:12)'),
      );

      final Widget placeholder = ErrorWidget.builder(details);
      expect(placeholder, isA<SafeErrorPlaceholder>());

      // 不依赖 Material/Theme/MediaQuery：仅给文字方向即可渲染。
      await tester.pumpWidget(
        Directionality(textDirection: TextDirection.ltr, child: placeholder),
      );

      expect(safeErrorPlaceholderText, '这部分内容暂时无法显示');
      expect(find.text(safeErrorPlaceholderText), findsOneWidget);
      expect(find.textContaining('sentinel'), findsNothing);
      expect(find.textContaining('StateError'), findsNothing);
      expect(find.textContaining('#0'), findsNothing);
      expect(find.textContaining(sentinelPath), findsNothing);
      expect(find.textContaining(sentinelUrl), findsNothing);

      final displayed = tester
          .widgetList<Text>(find.byType(Text))
          .map((Text widget) => widget.data ?? '')
          .toList();
      expect(displayed, <String>[safeErrorPlaceholderText]);

      // ErrorWidget.builder 只渲染占位，不产生 UNHANDLED_ERROR 事件。
      expect(logger.events, isEmpty);
    });

    testWidgets('占位不读取失败详情：任一 details 都渲染同一固定文案', (WidgetTester tester) async {
      final saved = _snapshotHooks();
      addTearDown(() => _restoreHooks(saved));
      final capture = GlobalErrorCapture();
      addTearDown(capture.restore);
      FlutterError.onError = (FlutterErrorDetails details) {};
      ui.PlatformDispatcher.instance.onError = null;
      capture.install();

      final first = ErrorWidget.builder(
        FlutterErrorDetails(
          exception: Exception('first sentinel'),
          stack: StackTrace.current,
        ),
      );
      final second = ErrorWidget.builder(
        FlutterErrorDetails(
          exception: Exception('second sentinel'),
          stack: StackTrace.current,
        ),
      );
      expect(first.runtimeType, second.runtimeType);
      expect(first is SafeErrorPlaceholder, isTrue);
      expect(second is SafeErrorPlaceholder, isTrue);

      await tester.pumpWidget(
        Directionality(textDirection: TextDirection.ltr, child: second),
      );
      expect(find.text(safeErrorPlaceholderText), findsOneWidget);
      expect(find.textContaining('second sentinel'), findsNothing);
    });
  });
}
