/// 应用更新通知服务：把更新下载进度、完成与失败状态同步到系统通知栏。
///
/// 平台原生能力通过 MethodChannel `legado/app_update_notification` 调用；
/// 原生实现缺失（[MissingPluginException]）或调用失败（[PlatformException]）时
/// 静默忽略——通知只是体验增强，任何情况下都不阻断下载与安装流程。
///
/// 协议（各平台原生实现按此实现）：
/// - Dart → 原生：`showProgress`（`title`、`body`、`progress` 可空、
///   `indeterminate`、`cancellable`）、`showComplete`（`title`、`body`）、
///   `showFailed`（`title`、`body`）、`dismiss`；
/// - 原生 → Dart：`cancelRequested`（用户点击通知上的取消）。
library;

import 'package:flutter/services.dart';

/// 更新通知的 MethodChannel 名（原生侧须按此名称注册）。
const String kAppUpdateNotificationChannelName = 'legado/app_update_notification';

/// 应用更新通知器。
///
/// 只做通道封装与取消回调分发，不持有下载状态；节流由调用方
/// （`AppUpdateManager`）负责。
class AppUpdateNotifier {
  AppUpdateNotifier({MethodChannel? channel})
    : _channel =
          channel ?? const MethodChannel(kAppUpdateNotificationChannelName);

  final MethodChannel _channel;

  VoidCallback? _onCancel;
  bool _disposed = false;
  bool _handlerAttached = false;

  /// 注册「用户点击通知取消」回调（传 `null` 清除）。
  ///
  /// 原生侧通过 `invokeMethod('cancelRequested')` 触发该回调；未注册时忽略。
  void setOnCancel(VoidCallback? onCancel) {
    if (_disposed) return;
    _onCancel = onCancel;
    if (onCancel == null) {
      if (_handlerAttached) {
        _channel.setMethodCallHandler(null);
        _handlerAttached = false;
      }
      return;
    }
    _attachHandler();
  }

  /// 当前是否已初始化 Flutter 绑定。
  ///
  /// 纯 Dart 单元测试可能未初始化绑定，此时通道既不能收发消息，也不能注册
  /// 入站处理器——所有通知调用静默退化为空操作。
  bool get _hasBinding {
    try {
      ServicesBinding.instance;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 首次可用时注册入站方法处理器（绑定晚于构造初始化时延迟到调用时注册）。
  void _attachHandler() {
    if (_handlerAttached || _onCancel == null || !_hasBinding) return;
    _channel.setMethodCallHandler(_handleMethodCall);
    _handlerAttached = true;
  }

  Future<Object?> _handleMethodCall(MethodCall call) async {
    if (call.method == 'cancelRequested') {
      _onCancel?.call();
    }
    return null;
  }

  /// 展示 / 刷新下载进度通知。
  ///
  /// [progress] 为 0..1 的进度（未知时为 `null`）；[indeterminate] 为 `true`
  /// 表示不确定进度（如校验中），此时忽略 [progress]；[cancellable] 表示通知
  /// 上是否展示取消按钮（点击后原生回调 `cancelRequested`）。
  Future<void> showProgress({
    required String title,
    required String body,
    double? progress,
    bool indeterminate = false,
    bool cancellable = true,
  }) => _invoke('showProgress', <String, Object?>{
    'title': title,
    'body': body,
    'progress': progress,
    'indeterminate': indeterminate,
    'cancellable': cancellable,
  });

  /// 展示下载完成通知。
  Future<void> showComplete({
    required String title,
    required String body,
  }) => _invoke('showComplete', <String, Object?>{
    'title': title,
    'body': body,
  });

  /// 展示下载失败通知。
  Future<void> showFailed({required String title, required String body}) =>
      _invoke('showFailed', <String, Object?>{'title': title, 'body': body});

  /// 清除更新通知。
  Future<void> dismiss() => _invoke('dismiss', null);

  Future<void> _invoke(String method, Object? arguments) async {
    if (_disposed) return;
    if (!_hasBinding) return;
    _attachHandler();
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on PlatformException {
      // 原生通知调用失败：静默忽略，不影响下载流程。
    } on MissingPluginException {
      // 平台未实现通知通道：静默忽略，不影响下载流程。
    }
  }

  /// 释放通知器：清除取消回调，此后所有通知调用变为空操作。
  ///
  /// 幂等；不主动清除通道的入站处理器，避免多个实例并存时互相覆盖。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _onCancel = null;
  }
}
