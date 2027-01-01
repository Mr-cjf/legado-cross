/// 平台能力相关的稳定诊断码（纯 Dart、零依赖、不 import Flutter）。
///
/// 设计依据：`docs/design/platform-adaptation-layer.md` §3.2「新增文件与契约」3)。
/// 诊断码集中在本文件；命名对齐 `source_web_view.dart` 的 `E_WEBVIEW_*` 与既有
/// `pac_unsupported_fallback_direct`。调用方按诊断码做编程判别与日志白名单
/// （`logging_source_http_client.dart`），用户文案只在 UI 层由诊断码映射，
/// 不要在业务层写死平台描述。
///
/// 注意：本文件**不** import `platform_capabilities.dart`——后者 import
/// `package:flutter/foundation.dart`（`TargetPlatform`），会破坏本契约「纯 Dart、
/// 不 import Flutter」的约束。`CapabilityStatus` → 诊断码的映射由消费侧
/// （app / features 层）按本文件的常量自行完成。
library;

/// 平台能力与系统代理相关的诊断码（字符串常量，供跨层传递与日志白名单）。
abstract final class PlatformDiagnosticCode {
  /// 能力在当前平台不成立（对应 `CapabilityStatus.unavailable`）。
  static const String platformCapabilityUnavailable =
      'platform_capability_unavailable';

  /// 能力已规划、尚未接入（对应 `CapabilityStatus.planned`）。
  static const String platformCapabilityPlanned = 'platform_capability_planned';

  /// 能力可用但当前未配置 / 未注入（如读取器或通道未装配）。
  static const String platformCapabilityUnconfigured =
      'platform_capability_unconfigured';

  /// 系统代理返回 PAC 脚本：本轮不支持 PAC 解析，按既有约定 DIRECT 并记此诊断。
  static const String proxyPacUnsupported = 'proxy_pac_unsupported';
}
