/// 平台标识与设备形态归一化（`PlatformId` / `TargetFormFactor`）。
///
/// 设计依据：`docs/design/platform-adaptation-layer.md` §2.2、§3.2。
/// 本文件只回答两件事：「把操作系统归一化成 [PlatformId]」与「给一份默认设备
/// 形态」。平台能力判定只允许出现在 `platform_capabilities.dart`，本文件不含任何
/// 能力判断、也不做 I/O。
///
/// 判定源约定（§2.2）：`platformIdForCurrent()` 用 `dart:io` `Platform`（不可被
/// `debugDefaultTargetPlatformOverride` 覆盖，`kIsWeb` 时返回 [PlatformId.unknown]）；
/// 原本读 `defaultTargetPlatform` 的门禁必须改用 [platformIdForTargetPlatform] 桥接
/// （flutter_test 下两者本就不同：`defaultTargetPlatform` 默认 android，宿主机
/// `dart:io` 为 linux）。
library;

import 'dart:io' as io;

import 'package:flutter/foundation.dart' show TargetPlatform, kIsWeb;

/// 归一化后的运行平台标识（六端 + 未知）。
///
/// [ohos] 为鸿蒙（HarmonyOS）预留值：本轮不构建 HAP、不接鸿蒙工具链，能力矩阵中
/// 该端只有 `planned` / `unavailable`（见 `platform_capabilities.dart`）。
enum PlatformId {
  android,
  ios,
  windows,
  macos,
  linux,
  ohos,

  /// 未能识别的平台（Web、Fuchsia 以及不在六端内的运行环境）。
  ///
  /// 保守降级：能力矩阵中 [PlatformId.unknown] 全部为 `unavailable`。
  unknown,
}

/// 设备形态（手机 / 平板 / 桌面 / 二合一电脑）。
///
/// 目前仅作为 `PlatformCapabilities.formFactor` 的保留字段：能力矩阵尚无按形态
/// 分叉的条目，保留用于后续鸿蒙手机与 2in1 电脑的区分（§4.5）。
enum TargetFormFactor { phone, tablet, desktop, twoInOne }

/// 当前运行平台的 [PlatformId]。
///
/// 经 `dart:io` `Platform.operatingSystem` 归一化；Web 环境下 `dart:io` 不可用，
/// 直接按 [PlatformId.unknown] 保守降级。
///
/// 注意：与 `defaultTargetPlatform` 不同，`dart:io` `Platform` 不受
/// `debugDefaultTargetPlatformOverride` 影响，因此**不得**用它服务原本读
/// `defaultTargetPlatform` 的门禁（那些人机验证宿主 / 外部登录页 / Android 书源
/// WebView 门禁请改用 [platformIdForTargetPlatform]）。
PlatformId platformIdForCurrent() {
  if (kIsWeb) {
    return PlatformId.unknown;
  }
  return platformIdForOperatingSystem(io.Platform.operatingSystem);
}

/// 把 `dart:io` `Platform.operatingSystem` 的取值归一化为 [PlatformId]。
///
/// 未识别的取值一律落到 [PlatformId.unknown]（保守降级）。
///
/// 鸿蒙的 `Platform.operatingSystem` 真实取值**待验证**（无真机、无 Flutter-OH
/// 工具链）：这里按 `ohos` 识别；若 Flutter-OH 实际返回其它字符串，会落到
/// [PlatformId.unknown]，而 `unknown` 在能力矩阵中全部为 `unavailable`，行为安全。
PlatformId platformIdForOperatingSystem(String operatingSystem) =>
    switch (operatingSystem) {
      'android' => PlatformId.android,
      'ios' => PlatformId.ios,
      'windows' => PlatformId.windows,
      'macos' => PlatformId.macos,
      'linux' => PlatformId.linux,
      'ohos' => PlatformId.ohos,
      _ => PlatformId.unknown,
    };

/// 把 `defaultTargetPlatform` 的取值桥接成 [PlatformId]（原 `defaultTargetPlatform`
/// 系门禁的兼容入口）。
///
/// 只认当前 Flutter 版本已有的 [TargetPlatform] 枚举值：android / iOS / windows /
/// macOS / linux 一一映射；**不得**引用 `TargetPlatform.ohos`（当前 Flutter 3.50.1
/// / 3.50.4 没有该值），其余取值（Fuchsia 以及将来的鸿蒙值）统一走 [PlatformId.unknown]
/// 保守降级。
PlatformId platformIdForTargetPlatform(TargetPlatform platform) =>
    switch (platform) {
      TargetPlatform.android => PlatformId.android,
      TargetPlatform.iOS => PlatformId.ios,
      TargetPlatform.windows => PlatformId.windows,
      TargetPlatform.macOS => PlatformId.macos,
      TargetPlatform.linux => PlatformId.linux,
      _ => PlatformId.unknown,
    };

/// 给定平台的默认设备形态。
///
/// 规则：android / ios / ohos / unknown → [TargetFormFactor.phone]；
/// windows / macos / linux → [TargetFormFactor.desktop]。
///
/// 平板与 2in1 需运行时识别（鸿蒙设备形态识别**待验证**），本轮不做；调用方可显式
/// 传 `formFactor` 覆盖（见 `PlatformCapabilities.forPlatform`）。
TargetFormFactor defaultFormFactorFor(PlatformId platform) =>
    switch (platform) {
      PlatformId.windows ||
      PlatformId.macos ||
      PlatformId.linux => TargetFormFactor.desktop,
      PlatformId.android ||
      PlatformId.ios ||
      PlatformId.ohos ||
      PlatformId.unknown => TargetFormFactor.phone,
    };
