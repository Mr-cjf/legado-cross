/// 后台保活（`legado/keep_alive`）公共数据模型。
///
/// 描述原生通道 `status` 返回的保活状态与当前平台的支持形态；
/// 不包含控制器、设置页或原生实现。
library;

/// 当前平台可提供的后台保活形态。
enum KeepAlivePlatformSupport {
  /// 不支持后台保活（桌面端、Web，或原生通道未启用）。
  unsupported,

  /// Android：前台服务常驻，配合通知权限与电池优化豁免。
  androidForegroundService,

  /// iOS：有限的后台运行时间（由系统限时回收）。
  iosLimitedBackgroundTask,
}

/// 原生 `legado/keep_alive` 通道 `status` 返回的解析结果。
class KeepAliveNativeStatus {
  const KeepAliveNativeStatus({
    required this.supported,
    required this.running,
    required this.platform,
    required this.mode,
    this.notificationsAllowed,
    this.ignoringBatteryOptimizations,
    this.apiLevel,
  });

  /// 安全解析通道返回的 map：缺失或类型不符的字段按默认值处理。
  ///
  /// `supported` / `running` 默认 `false`；`platform` 缺失时按 `'android'`；
  /// `mode` 缺失时按平台推断（android → `foregroundService`、
  /// ios → `limitedBackground`、其它 → `unsupported`）。
  factory KeepAliveNativeStatus.fromChannel(Map<dynamic, dynamic> map) {
    final platform = _asString(map['platform']) ?? _defaultPlatform;
    final mode = _asString(map['mode']) ?? _defaultModeFor(platform);
    return KeepAliveNativeStatus(
      supported: _asBool(map['supported']) ?? false,
      running: _asBool(map['running']) ?? false,
      notificationsAllowed: _asBool(map['notificationsAllowed']),
      ignoringBatteryOptimizations: _asBool(
        map['ignoringBatteryOptimizations'],
      ),
      apiLevel: _asInt(map['apiLevel']),
      platform: platform,
      mode: mode,
    );
  }

  /// 原生是否支持后台保活。
  final bool supported;

  /// 保活是否正在运行（Android 前台服务 / iOS 后台任务）。
  final bool running;

  /// 通知权限是否已允许；原生未提供时为 `null`。
  final bool? notificationsAllowed;

  /// 是否已豁免电池优化；原生未提供时为 `null`。
  final bool? ignoringBatteryOptimizations;

  /// Android API level；非 Android 或未提供时为 `null`。
  final int? apiLevel;

  /// 平台标识（`android` / `ios` / `unsupported` 等）。
  final String platform;

  /// 原生保活模式（`foregroundService` / `limitedBackground` / `unsupported` 等）。
  final String mode;

  /// 平台支持形态；`supported == false` 或未知 `mode` 一律归为不支持。
  KeepAlivePlatformSupport get support {
    if (!supported) return KeepAlivePlatformSupport.unsupported;
    switch (mode) {
      case _modeForegroundService:
        return KeepAlivePlatformSupport.androidForegroundService;
      case _modeLimitedBackground:
        return KeepAlivePlatformSupport.iosLimitedBackgroundTask;
      default:
        return KeepAlivePlatformSupport.unsupported;
    }
  }
}

const String _defaultPlatform = 'android';
const String _modeForegroundService = 'foregroundService';
const String _modeLimitedBackground = 'limitedBackground';
const String _modeUnsupported = 'unsupported';

/// 按平台推断默认保活模式：android → foregroundService、ios → limitedBackground。
String _defaultModeFor(String platform) {
  switch (platform) {
    case 'android':
      return _modeForegroundService;
    case 'ios':
      return _modeLimitedBackground;
    default:
      return _modeUnsupported;
  }
}

String? _asString(Object? value) {
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isNotEmpty) return trimmed;
  }
  return null;
}

bool? _asBool(Object? value) => value is bool ? value : null;

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return null;
}
