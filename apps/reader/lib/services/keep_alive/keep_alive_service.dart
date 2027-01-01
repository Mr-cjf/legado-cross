/// 后台保活 Dart 服务层：封装 `MethodChannel('legado/keep_alive')`。
///
/// 外部应从本文件导入；`createKeepAliveService()` 按平台返回通道实现或
/// `UnsupportedKeepAliveService`。构造不调用原生通道；`PlatformException`
/// 不在服务层吞掉，交由调用方（控制器）捕获。
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show MethodChannel;

import 'keep_alive_models.dart';

export 'keep_alive_models.dart';

/// 后台保活原生通道名。
const MethodChannel kKeepAliveChannel = MethodChannel('legado/keep_alive');

/// 后台保活服务抽象：状态查询、启停与系统设置入口。
abstract class KeepAliveService {
  /// 查询原生保活状态。
  Future<KeepAliveNativeStatus> status();

  /// 启动保活；返回原生是否成功启动。
  Future<bool> start();

  /// 停止保活；返回原生是否成功停止。
  Future<bool> stop();

  /// 请求通知权限（Android 13+）；返回权限是否已授予。
  Future<bool> requestNotificationPermission();

  /// 打开系统通知设置页；返回是否成功跳转。
  Future<bool> openNotificationSettings();

  /// 请求忽略电池优化；返回是否已发起请求或已豁免。
  Future<bool> requestIgnoreBatteryOptimization();

  /// 打开应用详情设置页；返回是否成功跳转。
  Future<bool> openAppSettings();

  /// 打开厂商自启动管理入口；返回是否成功跳转。
  Future<bool> openAutoStartSettings();
}

/// 基于 `MethodChannel('legado/keep_alive')` 的实现（Android / iOS）。
class MethodChannelKeepAliveService implements KeepAliveService {
  MethodChannelKeepAliveService({MethodChannel? channel})
    : _channel = channel ?? kKeepAliveChannel;

  final MethodChannel _channel;

  @override
  Future<KeepAliveNativeStatus> status() async {
    final map = await _invokeMap('status');
    return KeepAliveNativeStatus.fromChannel(
      map ?? const <dynamic, dynamic>{},
    );
  }

  @override
  Future<bool> start() => _invokeMapFlag('start', 'started');

  @override
  Future<bool> stop() => _invokeMapFlag('stop', 'stopped');

  @override
  Future<bool> requestNotificationPermission() =>
      _invokeMapFlag('requestNotificationPermission', 'granted');

  @override
  Future<bool> openNotificationSettings() =>
      _invokeBool('openNotificationSettings');

  @override
  Future<bool> requestIgnoreBatteryOptimization() async {
    final map = await _invokeMap('requestIgnoreBatteryOptimization');
    if (map == null) return false;
    // 原生返回 `{requested, ignoring}`：成功发起系统对话框或已豁免电池优化
    // 均视为成功；其余情况按失败处理。
    final requested = map['requested'];
    final ignoring = map['ignoring'];
    return (requested is bool && requested) || (ignoring is bool && ignoring);
  }

  @override
  Future<bool> openAppSettings() => _invokeBool('openAppSettings');

  @override
  Future<bool> openAutoStartSettings() =>
      _invokeMapFlag('openAutoStartSettings', 'opened');

  /// 调用原生方法并按 map 解析；返回 null、非 map 或类型不符时返回 null。
  ///
  /// 这里用 `invokeMethod<Object?>` 而非 `invokeMapMethod`：原生返回非 map
  /// 时后者会抛类型转换异常，按缺省处理以保持容错。
  Future<Map<dynamic, dynamic>?> _invokeMap(String method) async {
    final raw = await _channel.invokeMethod<Object?>(method);
    return raw is Map ? raw : null;
  }

  /// 调用原生方法并读取 map 中的布尔标记；缺失或类型不符时为 false。
  Future<bool> _invokeMapFlag(String method, String key) async {
    final map = await _invokeMap(method);
    if (map == null) return false;
    final value = map[key];
    return value is bool && value;
  }

  /// 调用原生方法并直接读取布尔结果；非 bool 时为 false。
  Future<bool> _invokeBool(String method) async {
    final raw = await _channel.invokeMethod<Object?>(method);
    return raw is bool && raw;
  }
}

/// 不支持后台保活的平台（桌面端 / Web）使用的空实现。
class UnsupportedKeepAliveService implements KeepAliveService {
  const UnsupportedKeepAliveService();

  @override
  Future<KeepAliveNativeStatus> status() async => const KeepAliveNativeStatus(
    supported: false,
    running: false,
    platform: 'unsupported',
    mode: 'unsupported',
  );

  @override
  Future<bool> start() async => false;

  @override
  Future<bool> stop() async => false;

  @override
  Future<bool> requestNotificationPermission() async => false;

  @override
  Future<bool> openNotificationSettings() async => false;

  @override
  Future<bool> requestIgnoreBatteryOptimization() async => false;

  @override
  Future<bool> openAppSettings() async => false;

  @override
  Future<bool> openAutoStartSettings() async => false;
}

/// 创建当前平台的后台保活服务。
///
/// Web 恒返回不支持实现；`platformOverride` 优先于 `defaultTargetPlatform`
/// （供测试与平台能力验证）。Android / iOS 使用原生通道实现，其它平台返回
/// 不支持实现。构造不调用原生通道。
KeepAliveService createKeepAliveService({
  MethodChannel? channel,
  TargetPlatform? platformOverride,
}) {
  if (kIsWeb) return const UnsupportedKeepAliveService();
  final target = platformOverride ?? defaultTargetPlatform;
  switch (target) {
    case TargetPlatform.android:
    case TargetPlatform.iOS:
      return MethodChannelKeepAliveService(channel: channel);
    case TargetPlatform.fuchsia:
    case TargetPlatform.linux:
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
      return const UnsupportedKeepAliveService();
  }
}
