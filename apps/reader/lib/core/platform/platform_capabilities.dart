/// 集中式平台能力矩阵（`CapabilityStatus` / `PlatformCapabilities`）。
///
/// 设计依据：`docs/design/platform-adaptation-layer.md` §3.2（初始矩阵）与
/// §5.1（各门禁改读）。本文件是**唯一**允许出现平台能力判定的地方：纯数据、无
/// I/O、可 `const` 构造；行为仍走既有契约与装配根（`app_runtime.dart` /
/// `app_services.dart`）。
///
/// 不进矩阵的内容（§3.2）：实现选择（Windows `webview_windows` vs 移动
/// `webview_flutter`）、路径与架构（`_isX64Process` 留在 `app_runtime.dart`）、
/// PAC 不支持（走诊断码）、工具链 / 签名 / 分发 / 内嵌 Node。
library;

import 'package:flutter/foundation.dart' show TargetPlatform;

import 'platform_id.dart';

/// 单条能力的三种状态。
///
/// [planned] 与 [unavailable] 的渲染结果相同（都不可用），但诊断码不同：
/// [planned] 记「已规划、尚未接入」，[unavailable] 记「该端不成立」。
enum CapabilityStatus {
  available,
  unavailable,
  planned;

  /// 是否真正可用：仅 [CapabilityStatus.available] 为真。
  bool get isAvailable => this == CapabilityStatus.available;
}

/// 各平台能力矩阵（纯数据、可 `const` 构造、可整体注入替换）。
///
/// 初始值严格对应设计 §3.2 的矩阵（改造前逐平台等价；`systemProxyRead` 的桌面
/// 三端值在本轮实现后生效）。[formFactor] 目前不改变任何能力位取值，仅作为保留
/// 字段供后续按形态分叉（鸿蒙手机 / 2in1）。
class PlatformCapabilities {
  /// 直接构造一份能力矩阵（能力位全部显式给出，不查表）。
  const PlatformCapabilities({
    required this.platform,
    required this.formFactor,
    required this.sourceWebView,
    required this.browserAwait,
    required this.aiAssistantWebView,
    required this.browserTab,
    required this.embeddedAgentRuntime,
    required this.appUpdateInstall,
    required this.sourceLoginExternal,
    required this.systemProxyRead,
    required this.diagnosticsSave,
  });

  /// 按 [PlatformId] 构造对应端的初始矩阵。
  ///
  /// [formFactor] 省略时取 [defaultFormFactorFor] 的默认形态；显式传入只写入
  /// [formFactor] 字段，当前不改变能力取值。
  factory PlatformCapabilities.forPlatform(
    PlatformId platform, {
    TargetFormFactor? formFactor,
  }) {
    return PlatformCapabilities(
      platform: platform,
      formFactor: formFactor ?? defaultFormFactorFor(platform),
      // 书源 webJs 渲染：仅 Android 有实现；鸿蒙规划中；其余端不成立。
      sourceWebView: switch (platform) {
        PlatformId.android => CapabilityStatus.available,
        PlatformId.ohos => CapabilityStatus.planned,
        PlatformId.ios ||
        PlatformId.windows ||
        PlatformId.macos ||
        PlatformId.linux ||
        PlatformId.unknown => CapabilityStatus.unavailable,
      },
      // 人机验证 InAppWebView 宿主：Linux 无插件基座（规划）；鸿蒙依赖 fork（规划）。
      browserAwait: switch (platform) {
        PlatformId.android ||
        PlatformId.ios ||
        PlatformId.windows ||
        PlatformId.macos => CapabilityStatus.available,
        PlatformId.linux || PlatformId.ohos => CapabilityStatus.planned,
        PlatformId.unknown => CapabilityStatus.unavailable,
      },
      // AI 内嵌 WebView：与 browserAwait 同源（同一插件基座）。
      aiAssistantWebView: switch (platform) {
        PlatformId.android ||
        PlatformId.ios ||
        PlatformId.windows ||
        PlatformId.macos => CapabilityStatus.available,
        PlatformId.linux || PlatformId.ohos => CapabilityStatus.planned,
        PlatformId.unknown => CapabilityStatus.unavailable,
      },
      // 浏览器 tab（内嵌浏览 + 交给 DSH 生成书源）：与 aiAssistantWebView 同源插件基座。
      browserTab: switch (platform) {
        PlatformId.android ||
        PlatformId.ios ||
        PlatformId.windows ||
        PlatformId.macos => CapabilityStatus.available,
        PlatformId.linux || PlatformId.ohos => CapabilityStatus.planned,
        PlatformId.unknown => CapabilityStatus.unavailable,
      },
      // 内嵌 dsh 运行时：Windows 为 available，但仅 x64 可用，由装配层
      // （`app_runtime.dart` 的 `_isX64Process`）按架构再判；鸿蒙无 nodejs-mobile。
      embeddedAgentRuntime: switch (platform) {
        PlatformId.android || PlatformId.windows => CapabilityStatus.available,
        PlatformId.ios ||
        PlatformId.macos ||
        PlatformId.linux ||
        PlatformId.ohos ||
        PlatformId.unknown => CapabilityStatus.unavailable,
      },
      // 应用内更新安装：iOS 走外链发布页（不成立）；鸿蒙规划 AGC updateManager。
      appUpdateInstall: switch (platform) {
        PlatformId.android ||
        PlatformId.windows ||
        PlatformId.macos ||
        PlatformId.linux => CapabilityStatus.available,
        PlatformId.ohos => CapabilityStatus.planned,
        PlatformId.ios || PlatformId.unknown => CapabilityStatus.unavailable,
      },
      // 书源外部登录页：仅 Android 有原生通道；其余端规划中。
      sourceLoginExternal: switch (platform) {
        PlatformId.android => CapabilityStatus.available,
        PlatformId.ios ||
        PlatformId.windows ||
        PlatformId.macos ||
        PlatformId.linux ||
        PlatformId.ohos => CapabilityStatus.planned,
        PlatformId.unknown => CapabilityStatus.unavailable,
      },
      // 系统代理读取：Android 原生通道；桌面三端本轮实现后生效；iOS 不成立。
      systemProxyRead: switch (platform) {
        PlatformId.android ||
        PlatformId.windows ||
        PlatformId.macos ||
        PlatformId.linux => CapabilityStatus.available,
        PlatformId.ohos => CapabilityStatus.planned,
        PlatformId.ios || PlatformId.unknown => CapabilityStatus.unavailable,
      },
      // 诊断包保存（file_picker.saveFile）：Android/iOS/Windows/Linux 代码支持、
      // 运行待验证（已接入 → available）；macOS 源码支持但当前 read-only
      // entitlements 阻断写入（已规划、尚不可用 → planned）；鸿蒙无适配 →
      // unavailable（P0 禁用导出）。
      diagnosticsSave: switch (platform) {
        PlatformId.android ||
        PlatformId.ios ||
        PlatformId.windows ||
        PlatformId.linux => CapabilityStatus.available,
        PlatformId.macos => CapabilityStatus.planned,
        PlatformId.ohos || PlatformId.unknown => CapabilityStatus.unavailable,
      },
    );
  }

  /// 原 `defaultTargetPlatform` 系门禁的桥接入口。
  ///
  /// 语义等价于 `forPlatform(platformIdForTargetPlatform(target), ...)`：保证
  /// `debugDefaultTargetPlatformOverride` 可以覆盖（既有测试等价性判据）。
  factory PlatformCapabilities.forTarget(
    TargetPlatform target, {
    TargetFormFactor? formFactor,
  }) {
    return PlatformCapabilities.forPlatform(
      platformIdForTargetPlatform(target),
      formFactor: formFactor,
    );
  }

  /// 当前运行端的能力矩阵。
  ///
  /// 只经 `forPlatform(platformIdForCurrent())` 构造（不写死全局状态，测试可自行
  /// 构造替换）；`platformIdForCurrent()` 走 `dart:io` `Platform`，`kIsWeb` 时落到
  /// [PlatformId.unknown]。
  static PlatformCapabilities get current =>
      PlatformCapabilities.forPlatform(platformIdForCurrent());

  /// 归一化后的运行平台。
  final PlatformId platform;

  /// 设备形态；当前不改变任何能力位取值，仅保留供后续分叉。
  final TargetFormFactor formFactor;

  /// 书源 `webJs` 渲染（Android 原生 WebView 通道）。
  final CapabilityStatus sourceWebView;

  /// 人机验证 InAppWebView 宿主能力。
  final CapabilityStatus browserAwait;

  /// AI 助手内嵌 WebView 能力。
  final CapabilityStatus aiAssistantWebView;

  /// 浏览器 tab（内嵌浏览 + 交给 DSH 生成书源）能力。
  final CapabilityStatus browserTab;

  /// 内嵌 dsh Agent 运行时能力（Windows 仅 x64，架构由装配层再判）。
  final CapabilityStatus embeddedAgentRuntime;

  /// 应用内更新安装能力。
  final CapabilityStatus appUpdateInstall;

  /// 书源外部登录页能力。
  final CapabilityStatus sourceLoginExternal;

  /// 系统代理读取能力。
  final CapabilityStatus systemProxyRead;

  /// 诊断包保存（本地诊断日志导出为单个 JSON 文件）能力。
  ///
  /// Android/iOS/Windows/Linux 代码支持 `file_picker.saveFile`（运行待验证）；
  /// macOS 源码支持但当前 read-only entitlements 阻断（[CapabilityStatus.planned]）；
  /// 鸿蒙未适配（[CapabilityStatus.unavailable]）。
  final CapabilityStatus diagnosticsSave;

  @override
  String toString() {
    return 'PlatformCapabilities(platform: $platform, formFactor: $formFactor, '
        'sourceWebView: $sourceWebView, browserAwait: $browserAwait, '
        'aiAssistantWebView: $aiAssistantWebView, '
        'browserTab: $browserTab, '
        'embeddedAgentRuntime: $embeddedAgentRuntime, '
        'appUpdateInstall: $appUpdateInstall, '
        'sourceLoginExternal: $sourceLoginExternal, '
        'systemProxyRead: $systemProxyRead, '
        'diagnosticsSave: $diagnosticsSave)';
  }
}
