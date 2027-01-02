import 'dart:async';
import 'dart:io';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/persistence/file_cookie_store.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';
import 'package:legado_cross/main.dart' as app;

/// 离线回归：走真实 `main()` → `_BootstrapApp` → `_ReaderRoot` 回调链，
/// 只把 `path_provider` 的目录重定向到本地临时目录，不启动任何本地服务/模型。
void main() {
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  late Directory temp;

  TestDefaultBinaryMessenger messenger() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<void> setUpTemp() async {
    temp = await Directory.systemTemp.createTemp('legado_app_exit_');
    messenger().setMockMethodCallHandler(pathProviderChannel, (call) async {
      return temp.path;
    });
  }

  Future<void> tearDownTemp() async {
    messenger().setMockMethodCallHandler(pathProviderChannel, null);
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  }

  /// 启动真实装配并等待 `ReaderApp` 挂载（运行时已在临时目录装配完成）。
  ///
  /// [logging] 为空时走真实 `app.main()`（验证全局入口与钩子安装）；传入
  /// 独立入口日志实例时直接挂载 `BootstrapApp`。后者用于同一文件的后续
  /// 用例：全局 `readerEntryLogging.startAfterFirstFrame()` 缓存的 Future
  /// 完成于上一个 testWidgets 的 fake-async zone，跨 zone await 会被调度到
  /// 已停用的旧 zone，永远不会继续（与 rootBundle 字符串缓存同类的问题）。
  Future<ReaderApp> bootRealApp(
    WidgetTester tester, {
    app.ReaderEntryLogging? logging,
  }) async {
    if (logging == null) {
      // 上一用例若在断言失败路径上遗留了钩子安装，先撤销，保证本次 app.main()
      // 重新 install 时以当前用例的钩子为原值。
      app.readerEntryLogging.capture.restore();
    }
    // 每个 testWidgets 的 fake clock 从同一初始时刻重新计时；重置调度 epoch，
    // 避免跨用例时帧时间戳回退触发 CircularProgressIndicator 动画断言。
    SchedulerBinding.instance.resetEpoch();
    // 清掉上一用例缓存的 rootBundle 字符串 Future，避免跨 FakeAsync zone
    // 复用导致后续用例的启动装配停滞。
    rootBundle.clear();
    if (logging == null) {
      app.main();
    } else {
      await tester.pumpWidget(app.BootstrapApp(logging: logging));
    }
    await tester.pump();
    final finder = find.byType(ReaderApp);
    for (var i = 0; i < 300; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (finder.evaluate().isNotEmpty) {
        return tester.widget<ReaderApp>(finder);
      }
    }
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data)
        .whereType<String>()
        .take(8)
        .toList();
    fail(
      '真实应用未能在超时内完成启动装配'
      '（capture=${app.readerEntryLogging.capture.isInstalled}'
      ' bootstrapClosed=${app.readerEntryLogging.bootstrap.isClosed}'
      ' bootstrapApp=${find.byType(app.BootstrapApp).evaluate().length}'
      ' failureApp=${find.byType(app.StartupFailureApp).evaluate().length}'
      ' readerApp=${finder.evaluate().length} texts=$texts'
      ' exception=${tester.takeException()}）',
    );
  }

  /// 模拟引擎发出可取消的 `System.requestAppExit`，返回框架的退出响应。
  Future<String> requestCancelableExit(WidgetTester tester) async {
    final future = messenger().handlePlatformMessage(
      SystemChannels.platform.name,
      SystemChannels.platform.codec.encodeMethodCall(
        const MethodCall('System.requestAppExit', <String, Object?>{
          'type': 'cancelable',
        }),
      ),
      null,
    );
    ByteData? responseBytes;
    var completed = false;
    unawaited(
      future.then((value) {
        completed = true;
        responseBytes = value;
      }),
    );
    for (var i = 0; i < 300 && !completed; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      if (completed) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(completed, isTrue, reason: '退出请求未在限定轮次内完成');
    expect(responseBytes, isNotNull);
    final decoded = SystemChannels.platform.codec.decodeEnvelope(
      responseBytes!,
    );
    return (decoded as Map<Object?, Object?>)['response']! as String;
  }

  /// 交替推进 fake 微任务队列与真实事件循环，等待应用内后台异步清理完成。
  Future<void> drainAppAsync(WidgetTester tester, {int rounds = 100}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
  }

  Future<void> expectCookieStoreClosed(
    WidgetTester tester,
    FileCookieStore store,
  ) {
    return tester.runAsync(() async {
      store.saveFromResponse(
        'https://example.test/',
        <String>['sid=2; Path=/; Max-Age=3600'],
      );
      await expectLater(
        store.flush(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('AtomicJsonStore 已关闭'),
          ),
        ),
      );
    });
  }

  testWidgets('真实退出请求回调关闭运行时，清理完成后才返回 exit；重复请求幂等', (tester) async {
    try {
      await tester.runAsync(setUpTemp);
      addTearDown(() => tester.runAsync(tearDownTemp));

      // 走真实 app.main()（全局入口、钩子安装与退出回调链）。
      final readerApp = await bootRealApp(tester);
      final store =
          readerApp.importService.services.cookieStore as FileCookieStore;

      // 关闭前存储可用：写入并落盘成功。
      await tester.runAsync(() async {
        store.saveFromResponse(
          'https://example.test/',
          <String>['sid=1; Path=/; Max-Age=3600'],
        );
        await store.flush();
      });
      final cookieFile = File(
        '${temp.path}${Platform.pathSeparator}agent_store'
        '${Platform.pathSeparator}cookies.v1.json',
      );
      expect(cookieFile.existsSync(), isTrue);

      // 第一次退出请求：真实绑定 → AppLifecycleListener → _ReaderRoot 回调链。
      final first = await requestCancelableExit(tester);
      expect(first, 'exit');
      // 响应返回时运行时已关闭（关闭动作在返回前已完成）。
      await expectCookieStoreClosed(tester, store);

      // 第二次重复退出请求：不报错、仍返回 exit，重复关闭幂等。
      final second = await requestCancelableExit(tester);
      expect(second, 'exit');
      await expectCookieStoreClosed(tester, store);

      // 结束前卸载真实应用根，释放页面内可能仍在运行的动画/生命周期资源。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    } finally {
      // main() 安装了全局异常钩子（含 ErrorWidget.builder）。testWidgets 的
      // postTest 钩子校验先于 addTearDown 执行，必须在用例主体内恢复。
      app.readerEntryLogging.capture.restore();
    }
  });

  testWidgets('dispose 后关闭运行时并取消退出订阅，后续退出请求不再触发已释放监听器', (tester) async {
    try {
      await tester.runAsync(setUpTemp);
      addTearDown(() => tester.runAsync(tearDownTemp));

      // 本用例不复用全局 readerEntryLogging（其缓存的启动 Future 属于上一
      // 用例的 fake-async zone）；用独立入口日志实例挂载装配壳，dispose 与
      // 退出请求链和真实 main() 完全相同。
      final readerApp = await bootRealApp(
        tester,
        logging: app.ReaderEntryLogging(),
      );
      final store =
          readerApp.importService.services.cookieStore as FileCookieStore;

      // 卸载真实应用根：触发 _ReaderRoot.dispose（关闭运行时 + 释放生命周期监听）。
      await tester.pumpWidget(const SizedBox.shrink());
      await drainAppAsync(tester);
      await expectCookieStoreClosed(tester, store);

      // 若监听器未取消订阅，已 dispose 的 AppLifecycleListener 会在退出请求时
      // 触发 FlutterError，测试将失败。
      final response = await requestCancelableExit(tester);
      expect(response, 'exit');
      expect(tester.takeException(), isNull);
    } finally {
      app.readerEntryLogging.capture.restore();
    }
  });
}
