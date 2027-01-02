import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/logging_bootstrap.dart';
import 'package:legado_cross/core/logging/log_event.dart';
import 'package:legado_cross/core/logging/log_preferences.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/main.dart' as app;
import 'package:legado_cross/main.dart'
    show
        BootstrapApp,
        ReaderEntryLogging,
        StartupFailureApp,
        readerEntryLogging,
        startupFailureCode;

final DateTime fixedClock = DateTime.utc(2027, 1, 2, 8, 30, 0);
final RegExp appNamePattern = RegExp(r'^app-\d{8}-\d{6}-\d{3}\.jsonl$');
final RegExp crashNamePattern = RegExp(r'^crash-\d{8}-\d{6}-\d{3}\.jsonl$');

String joinPath(String base, String child) =>
    '$base${Platform.pathSeparator}$child';

List<File> eventFiles(Directory dir, RegExp pattern) {
  if (!dir.existsSync()) return <File>[];
  return dir
      .listSync()
      .whereType<File>()
      .where((file) => pattern.hasMatch(file.uri.pathSegments.last))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
}

List<Map<String, Object?>> parsedEvents(Directory dir, RegExp pattern) {
  final result = <Map<String, Object?>>[];
  for (final file in eventFiles(dir, pattern)) {
    final text = file.readAsStringSync();
    for (final line in text.split('\n')) {
      if (line.trim().isEmpty) continue;
      result.add(jsonDecode(line) as Map<String, Object?>);
    }
  }
  return result;
}

/// flush/close 永不返回的引导实例，用于验证入口限时与幂等。
class _HangingBootstrap extends LoggingBootstrap {
  _HangingBootstrap()
    : super(supportDirProvider: () async => Directory.systemTemp);

  final Completer<void> _never = Completer<void>();
  int flushCalls = 0;
  int closeCalls = 0;

  @override
  void emit(LogEvent event) {}

  @override
  Future<void> flush() {
    flushCalls++;
    return _never.future;
  }

  @override
  Future<void> close() {
    closeCalls++;
    return _never.future;
  }
}

/// start() 抛错的引导实例，用于验证日志装配失败不影响启动壳继续装配。
class _FailingStartBootstrap extends LoggingBootstrap {
  _FailingStartBootstrap()
    : super(supportDirProvider: () async => Directory.systemTemp);

  @override
  Future<bool> start() => Future<bool>.error(StateError('start-failed'));
}

Future<void> pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  int rounds = 400,
}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (finder.evaluate().isNotEmpty) return;
  }
  fail('未在限定轮次内找到目标控件: $finder');
}

/// 关闭入口日志并等待其真正落盘完成（fake-async 环境专用）。
///
/// `testWidgets` 下卸载启动壳/根节点时，`dispose()` 会以 unawaited 方式启动
/// `ReaderEntryLogging.closeWithTimeout()`：其中 2s 限时计时器创建在 fake 时钟上，
/// 且 `_closeFuture` 被记忆化（main.dart）。此时直接 `await
/// tester.runAsync(closeWithTimeout)` 只是继续等待同一个 fake-zone future——
/// runAsync 既不推进 fake 时钟也不冲刷 fake 微任务队列，于是用例永久挂起。
/// 这里交替推进 fake 时钟与真实事件循环，让真实落盘与超时放行都能完成；若仍未
/// 完成，再推进 fake 时钟让限时计时器兜底放行（限时语义本身即「超时即放行」），
/// 并继续交替冲刷直到完成回调执行，保证不阻塞、不挂起。
Future<void> settleClose(
  WidgetTester tester,
  Future<void> Function() close, {
  int rounds = 100,
}) async {
  var finished = false;
  unawaited(close().whenComplete(() => finished = true));
  for (var i = 0; i < rounds && !finished; i++) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  if (!finished) {
    // 推进 fake 时钟让限时计时器兜底放行（超时即放行）。
    await tester.pump(
      ReaderEntryLogging.defaultTimeout + const Duration(seconds: 1),
    );
    for (var i = 0; i < rounds && !finished; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
  }
}

void main() {
  late Directory temp;
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  TestDefaultBinaryMessenger messenger() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('main_entry_test_');
  });

  tearDown(() async {
    messenger().setMockMethodCallHandler(pathProviderChannel, null);
    try {
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    } on Object {
      // 忽略清理失败
    }
  });

  LoggingBootstrap newBootstrap(Directory supportDir) => LoggingBootstrap(
    supportDirProvider: () async => supportDir,
    clock: () => fixedClock,
  );

  group('ReaderEntryLogging：注入、首帧后装配与生命周期', () {
    test('构造即把 bootstrap.logger 注入 GlobalErrorCapture', () async {
      final bootstrap = newBootstrap(temp);
      final entry = ReaderEntryLogging(bootstrap: bootstrap);
      addTearDown(entry.closeWithTimeout);
      expect(identical(entry.capture.logger, bootstrap.logger), isTrue);
      expect(identical(entry.capture.logger, bootstrap), isTrue);
    });

    test('首帧前 Zone 异常进入早期缓存；start 回放 UNHANDLED_ERROR 后只发一次 APP_STARTED', () async {
      await LogPreferences(supportDir: temp).setRecording(true);
      final bootstrap = newBootstrap(temp);
      final entry = ReaderEntryLogging(bootstrap: bootstrap);
      addTearDown(entry.closeWithTimeout);

      // 首帧前：未捕获异步异常经捕获组件记录，原 onError 语义保留（不吞）。
      final seen = <Object>[];
      entry.capture.runGuarded(() {
        scheduleMicrotask(() => throw StateError('secret-detail'));
      }, onError: (Object error, StackTrace stack) {
        seen.add(error);
      });
      await Future<void>.delayed(Duration.zero);
      expect(seen, hasLength(1));
      expect(seen.single, isA<StateError>());
      expect(bootstrap.pendingPreBootstrapCount, 1);
      expect(bootstrap.isEnabled, isFalse);

      final logsDir = Directory(joinPath(temp.path, 'logs'));
      final crashDir = Directory(joinPath(logsDir.path, 'crash'));
      expect(eventFiles(crashDir, crashNamePattern), isEmpty);

      await entry.startAfterFirstFrame();
      await entry.startAfterFirstFrame(); // 幂等：不重复启动/不重复发 APP_STARTED
      await entry.closeWithTimeout();

      final appEvents = parsedEvents(logsDir, appNamePattern);
      expect(appEvents.map((e) => e['code']).toList(), ['APP_STARTED']);
      expect(appEvents.single['level'], 'info');

      final crashEvents = parsedEvents(crashDir, crashNamePattern);
      expect(crashEvents.map((e) => e['code']).toList(), ['UNHANDLED_ERROR']);
      expect(crashEvents.single['level'], 'fatal');
      expect(crashEvents.single['errorCategory'], 'unknown');
      expect(crashEvents.single.containsKey('message'), isFalse);
      expect(crashEvents.single.containsKey('stackTrace'), isFalse);
    });

    test('授权 OFF：start 后不产生事件文件，APP_STARTED 丢弃', () async {
      final bootstrap = newBootstrap(temp);
      final entry = ReaderEntryLogging(bootstrap: bootstrap);
      addTearDown(entry.closeWithTimeout);

      await entry.startAfterFirstFrame();
      await entry.startAfterFirstFrame();
      await entry.closeWithTimeout();

      expect(bootstrap.isEnabled, isFalse);
      expect(bootstrap.isClosed, isTrue);
      final logsDir = Directory(joinPath(temp.path, 'logs'));
      expect(
        eventFiles(Directory(joinPath(logsDir.path, 'crash')), crashNamePattern),
        isEmpty,
      );
      expect(eventFiles(logsDir, appNamePattern), isEmpty);
    });

    test('recordBootFailure 写 BOOT_FAILED（固定分类），不含原始异常文本/路径', () async {
      await LogPreferences(supportDir: temp).setRecording(true);
      final bootstrap = newBootstrap(temp);
      final entry = ReaderEntryLogging(bootstrap: bootstrap);
      addTearDown(entry.closeWithTimeout);
      await entry.startAfterFirstFrame();

      entry.recordBootFailure(
        FileSystemException('secret-message', '/private/secret/path'),
      );
      entry.recordBootFailure(ArgumentError('token=abc'));
      await entry.closeWithTimeout();

      final crashDir = Directory(joinPath(joinPath(temp.path, 'logs'), 'crash'));
      final crashEvents = parsedEvents(crashDir, crashNamePattern);
      expect(
        crashEvents.map((e) => e['code']).toList(),
        ['BOOT_FAILED', 'BOOT_FAILED'],
      );
      expect(
        crashEvents.map((e) => e['errorCategory']).toList(),
        ['storage', 'unknown'],
      );
      expect(
        crashEvents.map((e) => e['level']).toList(),
        ['error', 'error'],
      );
      final raw = eventFiles(
        crashDir,
        crashNamePattern,
      ).map((f) => f.readAsStringSync()).join();
      expect(raw.contains('secret'), isFalse);
      expect(raw.contains('private'), isFalse);
      expect(raw.contains('token'), isFalse);
    });

    test('暂停 flush 与退出 close 均限时且不阻塞；close 幂等', () async {
      final hanging = _HangingBootstrap();
      final entry = ReaderEntryLogging(
        bootstrap: hanging,
        timeout: const Duration(milliseconds: 30),
      );
      final watch = Stopwatch()..start();
      await entry.flushWithTimeout();
      await entry.flushWithTimeout();
      await entry.closeWithTimeout();
      await entry.closeWithTimeout();
      watch.stop();
      expect(hanging.flushCalls, 2);
      expect(hanging.closeCalls, 1);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('bootstrap.start 抛错不阻塞启动流程（首帧后装配仍完成）', () async {
      final failing = _FailingStartBootstrap();
      final entry = ReaderEntryLogging(bootstrap: failing);
      addTearDown(entry.closeWithTimeout);

      await entry.startAfterFirstFrame().timeout(const Duration(seconds: 2));

      expect(failing.isEnabled, isFalse);
      expect(failing.isClosed, isFalse);
    });
  });

  group('启动失败页与启动壳', () {
    testWidgets('启动失败页显示错误码 BOOT_FAILED 与清理说明，重试期间防重复点击', (tester) async {
      var retries = 0;
      final completer = Completer<void>();
      await tester.pumpWidget(
        StartupFailureApp(
          onRetry: () {
            retries++;
            return completer.future;
          },
        ),
      );
      expect(find.text('启动失败'), findsOneWidget);
      expect(find.text('错误码'), findsOneWidget);
      expect(find.text(startupFailureCode), findsOneWidget);
      expect(
        find.text('已清理本次启动创建的运行时资源。书架、下载和设置均已保留。'),
        findsOneWidget,
      );
      expect(find.textContaining('Exception'), findsNothing);

      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(retries, 1);
      expect(find.text('正在重试…'), findsOneWidget);

      // 重试进行中再次点击不重复触发。
      await tester.tap(find.text('正在重试…'));
      await tester.pump();
      expect(retries, 1);

      completer.complete();
      await tester.pump();
      expect(find.text('重试'), findsOneWidget);
    });

    testWidgets('装配失败：记录 BOOT_FAILED、回显固定错误码、保留清理与重试且不提前关闭日志', (tester) async {
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {};
      addTearDown(() {
        debugPrint = originalDebugPrint;
      });

      const rawMessage = 'raw-unavailable-/private/secret/path';
      messenger().setMockMethodCallHandler(pathProviderChannel, (call) async {
        throw PlatformException(code: 'unavailable', message: rawMessage);
      });

      final supportDir = Directory(joinPath(temp.path, 'support'));
      await tester.runAsync(() async {
        await supportDir.create(recursive: true);
        await LogPreferences(supportDir: supportDir).setRecording(true);
      });

      final bootstrap = newBootstrap(supportDir);
      final entry = ReaderEntryLogging(bootstrap: bootstrap);
      // 幂等兜底：主体已用 settleClose 完成关闭。注意不能在 testWidgets 的
      // addTearDown 里 await 这个记忆化 Future：它由 fake zone 创建，在 fake
      // zone 之外 await 只会把完成回调排进已不再冲刷的 fake 微任务队列，用例
      // 永久挂起（真正的等待已由 settleClose 在 fake 时钟内完成）。
      // closeWithTimeout 幂等且限时，这里只需在失败路径发起即可。
      addTearDown(() {
        unawaited(entry.closeWithTimeout());
      });

      final onErrorBefore = FlutterError.onError;
      final builderBefore = ErrorWidget.builder;

      rootBundle.clear();
      await tester.pumpWidget(BootstrapApp(logging: entry));
      await pumpUntilFound(tester, find.text(startupFailureCode));

      expect(bootstrap.isEnabled, isTrue);
      expect(bootstrap.isClosed, isFalse);
      // 装配壳不安装/替换全局钩子，也不提前关闭日志实例。
      expect(entry.capture.isInstalled, isFalse);
      expect(FlutterError.onError, same(onErrorBefore));
      expect(ErrorWidget.builder, same(builderBefore));
      // 页面只回显固定错误码，不泄露原始异常文本/路径/堆栈。
      expect(find.text('错误码'), findsOneWidget);
      expect(
        find.text('已清理本次启动创建的运行时资源。书架、下载和设置均已保留。'),
        findsOneWidget,
      );
      expect(find.textContaining('unavailable'), findsNothing);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('PlatformException'), findsNothing);

      // 重试：仍失败则留在错误页，不重复发出 APP_STARTED。
      await tester.tap(find.text('重试'));
      await tester.pump();
      await pumpUntilFound(tester, find.text(startupFailureCode));
      expect(bootstrap.isClosed, isFalse);
      expect(find.text(startupFailureCode), findsOneWidget);

      // 卸载启动壳（入口关闭权）并关闭日志，核对落盘内容。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await settleClose(tester, entry.closeWithTimeout);

      final logsDir = Directory(joinPath(supportDir.path, 'logs'));
      final crashDir = Directory(joinPath(logsDir.path, 'crash'));
      final appEvents = parsedEvents(logsDir, appNamePattern);
      expect(appEvents.map((e) => e['code']).toList(), ['APP_STARTED']);
      final crashEvents = parsedEvents(crashDir, crashNamePattern);
      expect(
        crashEvents.map((e) => e['code']).toList(),
        ['BOOT_FAILED', 'BOOT_FAILED'],
      );
      expect(crashEvents.every((e) => e['level'] == 'error'), isTrue);
      final raw = eventFiles(
        crashDir,
        crashNamePattern,
      ).map((f) => f.readAsStringSync()).join();
      expect(raw.contains('secret'), isFalse);
      expect(raw.contains('unavailable'), isFalse);
    });

    testWidgets('main() 在受保护 Zone 内安装钩子，捕获器与装配链共享 bootstrap.logger 且 APP_STARTED 落盘', (
      tester,
    ) async {
      messenger().setMockMethodCallHandler(
        pathProviderChannel,
        (call) async => temp.path,
      );
      await tester.runAsync(
        () => LogPreferences(supportDir: temp).setRecording(true),
      );

      final originalOnError = FlutterError.onError;
      final originalBuilder = ErrorWidget.builder;
      readerEntryLogging.capture.restore();
      SchedulerBinding.instance.resetEpoch();
      rootBundle.clear();
      addTearDown(readerEntryLogging.capture.restore);

      app.main();
      await tester.pump();

      expect(readerEntryLogging.capture.isInstalled, isTrue);
      expect(FlutterError.onError, isNot(same(originalOnError)));
      expect(ErrorWidget.builder, isNot(same(originalBuilder)));
      expect(
        identical(
          readerEntryLogging.capture.logger,
          readerEntryLogging.bootstrap.logger,
        ),
        isTrue,
      );

      final readerFinder = find.byType(ReaderApp);
      await pumpUntilFound(tester, readerFinder);
      final readerApp = tester.widget<ReaderApp>(readerFinder);
      expect(
        identical(
          readerApp.importService.services.logger,
          readerEntryLogging.bootstrap.logger,
        ),
        isTrue,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      // 退出路径关闭运行时与日志均为异步：交替推进 fake 与真实事件循环，
      // 待清理完成后再核对落盘内容（与 app_exit_test 同一模式）。
      await settleClose(tester, readerEntryLogging.closeWithTimeout);
      readerEntryLogging.capture.restore();

      final logsDir = Directory(joinPath(temp.path, 'logs'));
      final appEvents = parsedEvents(logsDir, appNamePattern);
      expect(
        appEvents.map((e) => e['code']).toList(),
        contains('APP_STARTED'),
      );
    });
  });
}
