/// 应用更新通知器测试：通道参数、异常容错与 `cancelRequested` 回调分发。
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_notifier.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(kAppUpdateNotificationChannelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final codec = const StandardMethodCodec();

  late List<MethodCall> calls;

  setUp(() {
    calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  /// 模拟原生侧 `invokeMethod('cancelRequested')`。
  Future<void> deliverCancelRequested() async {
    await messenger.handlePlatformMessage(
      kAppUpdateNotificationChannelName,
      codec.encodeMethodCall(const MethodCall('cancelRequested')),
      (_) {},
    );
  }

  test('showProgress 按协议透传全部参数', () async {
    final notifier = AppUpdateNotifier(channel: channel);
    addTearDown(notifier.dispose);

    await notifier.showProgress(
      title: '正在下载更新',
      body: 'v1.1.0+2 下载进度 25%',
      progress: 0.25,
      indeterminate: false,
      cancellable: true,
    );

    final call = calls.single;
    expect(call.method, 'showProgress');
    expect(call.arguments, <String, Object?>{
      'title': '正在下载更新',
      'body': 'v1.1.0+2 下载进度 25%',
      'progress': 0.25,
      'indeterminate': false,
      'cancellable': true,
    });
  });

  test('showProgress 支持可空进度与不确定进度', () async {
    final notifier = AppUpdateNotifier(channel: channel);
    addTearDown(notifier.dispose);

    await notifier.showProgress(
      title: '正在校验更新',
      body: 'v1.1.0+2 正在校验安装包…',
      progress: null,
      indeterminate: true,
      cancellable: false,
    );

    final args = calls.single.arguments as Map<Object?, Object?>;
    expect(args['progress'], isNull);
    expect(args['indeterminate'], isTrue);
    expect(args['cancellable'], isFalse);
  });

  test('showComplete / showFailed / dismiss 调用对应方法', () async {
    final notifier = AppUpdateNotifier(channel: channel);
    addTearDown(notifier.dispose);

    await notifier.showComplete(title: '更新已下载完成', body: 'v1.1.0+2 已就绪');
    await notifier.showFailed(title: '更新下载失败', body: '请检查网络后重试');
    await notifier.dismiss();

    expect(calls.map((call) => call.method).toList(), <String>[
      'showComplete',
      'showFailed',
      'dismiss',
    ]);
    expect(calls[0].arguments, <String, Object?>{
      'title': '更新已下载完成',
      'body': 'v1.1.0+2 已就绪',
    });
    expect(calls[1].arguments, <String, Object?>{
      'title': '更新下载失败',
      'body': '请检查网络后重试',
    });
    expect(calls[2].arguments, isNull);
  });

  test('原生抛 PlatformException 时静默忽略', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      throw PlatformException(code: 'unavailable', message: '通知不可用');
    });
    final notifier = AppUpdateNotifier(channel: channel);
    addTearDown(notifier.dispose);

    await notifier.showProgress(title: '正在下载更新', body: 'v1.1.0+2 下载进度 10%');
    await notifier.showComplete(title: '完成', body: '完成');
    await notifier.showFailed(title: '失败', body: '失败');
    await notifier.dismiss();

    expect(calls.map((call) => call.method).toList(), <String>[
      'showProgress',
      'showComplete',
      'showFailed',
      'dismiss',
    ]);
  });

  test('原生未实现通道（MissingPluginException）时静默忽略', () async {
    messenger.setMockMethodCallHandler(channel, null);
    final notifier = AppUpdateNotifier(channel: channel);
    addTearDown(notifier.dispose);

    await notifier.showProgress(title: '正在下载更新', body: 'v1.1.0+2 下载进度 10%');
    await notifier.showComplete(title: '完成', body: '完成');
    await notifier.showFailed(title: '失败', body: '失败');
    await notifier.dismiss();

    // 不抛异常即通过。
    expect(calls, isEmpty);
  });

  test('原生 cancelRequested 触发注册的取消回调', () async {
    final notifier = AppUpdateNotifier(channel: channel);
    addTearDown(notifier.dispose);
    var cancelCount = 0;
    notifier.setOnCancel(() => cancelCount++);

    await deliverCancelRequested();
    expect(cancelCount, 1);

    await deliverCancelRequested();
    expect(cancelCount, 2);
  });

  test('setOnCancel(null) 后不再触发回调', () async {
    final notifier = AppUpdateNotifier(channel: channel);
    addTearDown(notifier.dispose);
    var cancelCount = 0;
    notifier.setOnCancel(() => cancelCount++);
    notifier.setOnCancel(null);

    await deliverCancelRequested();
    expect(cancelCount, 0);
  });

  test('dispose 后不再调用通道且不再触发取消回调', () async {
    final notifier = AppUpdateNotifier(channel: channel);
    var cancelCount = 0;
    notifier.setOnCancel(() => cancelCount++);
    notifier.dispose();

    await notifier.showProgress(title: '正在下载更新', body: 'v1.1.0+2 下载进度 10%');
    await notifier.dismiss();
    await deliverCancelRequested();

    expect(calls, isEmpty);
    expect(cancelCount, 0);
  });
}
