/// 网络类型探测：为「仅 WiFi 预加载」（`ReaderSettings.preloadWifiOnly`）提供
/// 可注入、fail-open 的判断入口。
///
/// 语义统一为「是否 WiFi 或无法判断（可预取）」：
/// - Android：经 `MethodChannel('legado/network_type')` 的 `isWifi` 查
///   ConnectivityManager；明确非 WiFi 时返回 false；
/// - 非 Android（桌面 / iOS / 未知）：不做系统检测，直接放行（返回 true）；
/// - 通道缺失、权限不足、超时或任何异常：返回 true（fail-open，绝不因检测
///   失败阻塞预加载或阅读）。
library;

import 'dart:io' show Platform;

import 'package:flutter/services.dart' show MethodChannel;

/// Android 网络类型通道名（与原生 `NetworkTypeChannel` 约定）。
const String kNetworkTypeChannelName = 'legado/network_type';

/// 网络门控判定回调：返回 true 表示 WiFi 或无法判断（放行），false 表示
/// 明确处于非 WiFi 网络（跳过预加载）。
typedef WifiOrUnknownProbe = Future<bool> Function();

/// 默认网络类型探测实现（fail-open）。
class NetworkTypeProbe {
  const NetworkTypeProbe({
    this.channel = const MethodChannel(kNetworkTypeChannelName),
    this.timeout = const Duration(milliseconds: 800),
    this.isAndroid = _platformIsAndroid,
  });

  /// 原生网络类型通道（测试可注入替身）。
  final MethodChannel channel;

  /// 原生查询超时；超时按未知处理（放行）。
  final Duration timeout;

  /// 是否 Android 平台（测试可注入；默认读 `dart:io` `Platform.isAndroid`）。
  final bool Function() isAndroid;

  static bool _platformIsAndroid() => Platform.isAndroid;

  /// 是否 WiFi 或无法判断（可预取）。
  ///
  /// 任何异常、超时、原生返回 null 或平台不支持，一律返回 true（放行）。
  Future<bool> isWifiOrUnknown() async {
    try {
      if (!isAndroid()) return true;
      final isWifi = await channel.invokeMethod<bool>('isWifi').timeout(timeout);
      return isWifi ?? true;
    } catch (_) {
      return true;
    }
  }
}
