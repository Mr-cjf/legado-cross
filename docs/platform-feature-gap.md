# 多端功能对比与缺口清单

> 基线：main `65d336f`（`1.0.29+30`；2027-01-01 再同步 main 后更新，原基线 `cba3958` / `1.0.25+26`），整理日期 2027-01-01，同步更新日期 2027-01-01。供后续「缺少功能补齐」会话使用。

## 1. 各端现状概览

| 端 | 定位 / 现状 |
| --- | --- |
| Android | 功能最全。支持书源 `webJs` 渲染、系统代理读取、书源外部登录页、单 APK 内嵌 dsh 运行时、APK 自更新；大书源导入已真机实测；验证以模拟器为主。 |
| iOS | 基础功能 + 人机验证 WebView + AI 内嵌 WebView；无 `webJs` / 系统代理 / 外部登录页 / 内嵌 dsh 运行时；无应用内更新安装（仅打开 Release 页）；正式版 `vX.Y.Z` tag 不作为 iOS 更新入口。 |
| Windows x64 | 桌面端最全：内嵌 dsh 运行时（仅 Win x64）、WebView2 内嵌 AI 助手、人机验证 WebView、解包替换式自更新、系统代理读取（本轮已补；运行待验证）；无 `webJs` / 外部登录页。 |
| macOS | 人机验证 WebView + AI 内嵌 WebView 可用；无内嵌 dsh 运行时、无 `webJs` / 外部登录页；系统代理读取已补（本轮；运行待验证）；自更新为解包替换式；发布包 unsigned 不随正式版自动发布（缺签名公证凭据）。 |
| Linux | 人机验证 WebView 不支持（固定文案降级）；AI 内嵌 WebView 为占位；无内嵌 dsh 运行时、`webJs`、外部登录页；系统代理读取已补（本轮；运行待验证）；自更新为解包替换式；文件选择/存储插件注册**已证实**（`file_picker_linux` 2.1.0、`path_provider_linux` 2.2.3 均为 Dart-only 插件，`dart_plugin_registrant` 已生成 Linux 注册，见第 4 节）；诊断包保存（`file_picker.saveFile`）Linux 代码支持、运行待验证。 |
| HarmonyOS | **旧记录（2027-01-01 同步 main 前）**：仅构建脚本占位，无 `ohos/` 工程与工具链 → 暂不可行。**2027-01-01 同步 main 后更新**：`apps/reader/ohos/` 已随 main 合入（34 文件，含 Flutter-OH 工程骨架与 ArkTS AppUpdateNotificationPlugin；2027-01-01 同步）；`deviceTypes` 已声明 `["phone","tablet","2in1"]`；但本机仍无 Flutter-OH/CLT/DevEco 与真机，无法构建/运行 HAP。结论：条件可行（阻塞：本机工具链 + 真机；已有 ohos 工程骨架，缺 Flutter-OH/CLT 构建验证与上架）；**待验证**。 |

## 2. 核心功能（全平台一致，无需对端补齐）

书架/侧栏、文字阅读器（分页+滚动+进度+TOC+样式）、图文/漫画阅读（旋转缩放）、书源管理/编辑/校验/导入导出、搜书、发现、设置、主题配色、字体排版、书签、章节缓存、JS 引擎（worker isolate）、MCP 1236 与调试 WS 1235（回环+token）、剪贴板写入、文件选择、键盘快捷键（通用键盘事件）、系统返回键/PopScope。存储统一为 `path_provider` 应用支持目录下的 `agent_store/sources.v1.json`。

## 3. 平台差异能力对比

| 能力 | Android | iOS | Windows | macOS | Linux | 代码入口 |
| --- | --- | --- | --- | --- | --- | --- |
| 书源 `webJs` 网页渲染 | ✅ | ❌ | ❌ | ❌ | ❌ | `app_runtime.dart:286-303`、`android_source_web_view.dart:60-62` |
| 人机验证 WebView | ✅ | ✅ | ✅ | ✅ | ❌ 固定文案降级 | `inappwebview_source_browser_await_host.dart:147-149` |
| 系统代理读取 | ✅ | ❌ | ✅（本轮，待验证） | ✅（本轮，待验证） | ✅（本轮，待验证） | `system_proxy_provider.dart:30-108,134`、`app_runtime.dart:317-318`、`core/engine/system_proxy/` |
| 诊断包保存（`file_picker.saveFile`） | ✅ 代码支持（运行待验证） | ✅ 代码支持（运行待验证） | ✅ 代码支持（运行待验证） | ◐ 源码支持，当前 read-only entitlements 阻断写入 | ✅ 代码支持（运行待验证） | `platform_capabilities.dart:137-148,204-209`（`diagnosticsSave` 能力位）；HarmonyOS 未适配，P0 禁用（见第 4 节 HarmonyOS） |
| 书源外部登录页 | ✅ | ❌ | ❌ | ❌ | ❌ | `source_login_link.dart:16-31` |
| 内嵌 dsh Agent 运行时 | ✅ APK 内嵌 node | ❌ | ✅ 仅 Win x64 | ❌ | ❌ | `app_runtime.dart:369-410`、`runtime-manifest.json` |
| AI 助手内嵌 WebView | ✅ | ✅ | ✅ WebView2 | ✅ | ❌ 占位 | `ai_assistant_tab.dart:52-54`、`ai_assistant_web_view.dart:50-62,121-123` |
| 应用内更新 | ✅ APK 安装 | ❌ 仅打开发布页 | ✅ 解包替换 | ✅ 解包替换 | ✅ 解包替换 | `app_update_models.dart:54-59`、`app_update_service.dart:35-101` |
| 桌面键盘快捷键/右键菜单 | ◐ 外设键盘可用 | ◐ | ✅ | ✅ | ✅ | `reader_page.dart:1532-1604`、`book_sources_page.dart:1250-1252` |
| 宽屏常驻侧栏 | 宽度断点 ≥1200（非平台判断） | 同 | 同 | 同 | 同 | `reader_page.dart:1606` |
| Android 本机伴侣（Termux 桥接） | ✅ | ❌ | ❌ | ❌ | ❌ | `mobile_runtime_backend.dart:111` |

## 4. 各端缺口清单

### Android
- 已是最全端；缺口为全端通用缺失（见第 5 节）。
- 内嵌 dsh 仅支持默认 `DEEPSEEK_API_KEY` 凭据（自定义凭据变量不能安全传递）。
- 文件选择器不过滤扩展名（`FileType.any`），可将导入限制为 json/txt。

### iOS
- 无 `webJs` 渲染、无系统代理、无书源外部登录页、无内嵌 dsh 运行时。
- 无应用内更新安装（只能打开发布页）；正式版 semver tag 不算可更新版本。

### Windows x64
- 无 `webJs` 渲染、无书源外部登录页；系统代理读取已补（本轮已实现：Windows；运行待验证）。
- 无窗口管理/托盘/全局快捷键（全端都无）；Windows 真机/净环境验收未完成。

### macOS
- 无内嵌 dsh 运行时；无 `webJs` 渲染、无外部登录页；系统代理读取已补（本轮已实现：macOS；运行待验证）。
- 发布包 unsigned（缺 Developer ID 签名/公证凭据）→ 不随正式版自动发布。
- 实机验收待完成。

### Linux
- 人机验证 WebView 直接降级失败（`当前平台暂不支持自动人机验证`）；AI 助手内嵌 WebView 为占位。
- 无 `webJs`、无外部登录页、无内嵌 dsh 运行时；系统代理读取已补（本轮已实现：Linux；运行待验证）。
- 文件选择/存储插件注册**已证实**（2027-01-01 更新，原「在生成注册表中未见，需 `flutter pub get` 后核实」已解决）：`file_picker_linux` 2.1.0 与 `path_provider_linux` 2.2.3 均为 **Dart-only 插件**（pub cache 中各自 `pubspec.yaml` 的 `flutter.plugin.platforms.linux` 仅声明 `dartPluginClass: FilePickerLinux` / `dartPluginClass: PathProviderLinux`，无原生 `pluginClass`），注册由 Flutter 生成的 Dart 注册器完成（`apps/reader/.dart_tool/flutter_build/dart_plugin_registrant.dart:17-18,106-123`：`FilePickerLinux.registerWith()`、`PathProviderLinux.registerWith()`）；`apps/reader/linux/flutter/generated_plugins.cmake:5-10` 的 `FLUTTER_PLUGIN_LIST` 为空属正常（Dart-only 插件不经 CMake 注册，仅有 FFI 插件 `jni` 列入 `FLUTTER_FFI_PLUGIN_LIST`）。插件在 Linux 实机的文件选择/保存运行**仍待验证**。

### HarmonyOS
- 旧结论（保留，**2027-01-01 同步 main 前**）：暂不可行：仅 `scripts/build.*` 有 harmony 目标，无 `apps/reader/ohos/` 工程与工具链。
- **2027-01-01 同步 main 后：条件可行（阻塞：本机工具链 + 真机；已有 ohos 工程骨架，缺 Flutter-OH/CLT 构建验证与上架）**；`apps/reader/ohos/` 已随 main 合入（34 文件，含 Flutter-OH 工程骨架与 ArkTS AppUpdateNotificationPlugin；2027-01-01 同步）；`deviceTypes` 已声明 `["phone","tablet","2in1"]`；本轮完成前置准备（设计 [platform-adaptation-layer](design/platform-adaptation-layer.md) §4.2/§4.5、文档、脚本、工具链探测）。**尚未构建/运行 HAP，待验证**（本机 aarch64 Ubuntu 24.04.5，无 java/docker/hvigorw/ohpm/hdc、无真机；CLT 官方下载需华为账号；2027-01-01 同步 main 前无 `apps/reader/ohos/`，同步后已有工程骨架但仍无 Flutter-OH/CLT/DevEco 与真机，无法构建/运行 HAP）。
- 缺口与前置（**待验证**）：无 HarmonyOS 工具链（Flutter-OH SDK、CLT/DevEco、hvigorw/ohpm/hdc）与真机 → 无法构建/运行 HAP；插件需适配/覆盖（`path_provider` 覆盖社区 2.1.5、`webview_flutter` git 覆盖 4.14.1、`flutter_inappwebview` 用 OHOS fork `6.1.5-ohos`、`file_picker 13.4.1` 平台声明无 ohos（android/ios/linux/macos/web/windows），未适配 → 诊断包保存 P0 禁用；`crypto`/`js_interpreter` 纯 Dart 无适配成本）；无 `nodejs-mobile` → 无内嵌 dsh 运行时；人机验证/AI WebView 依赖鸿蒙插件（ArkWeb）行为待真机验证；2in1 需窗口/键鼠/响应式适配（`entry/src/main/module.json5` 已声明 `["phone","tablet","2in1"]`，待构建验证）；上架后更新只能 AppGallery Kit `updateManager`（不能桌面式自更新），3.41 线最低 API 17 但 Dart 3.9 与 `sdk ^3.14.0` 不兼容。
- 待对齐项（2027-01-01 同步 main 后，**待验证**）：`build-profile.json5` 的 `compatibleSdkVersion/targetSdkVersion=5.0.5(17)` 与 Flutter-OH 3.50 线最低运行 API 26 的要求需对齐；`AppScope/app.json5` 的 `versionName=1.0.0`/`versionCode=1000000` 未随 `pubspec.yaml`（`1.0.29+30`）同步；`GeneratedPluginRegistrant` 未入库（`EntryAbility.ets` 引用、`entry/.gitignore` 忽略，需 Flutter-OH `pub get` 生成）；`apps/reader/ohos/.gitignore` 忽略 flutter 产物（`flutter_assets`、`libapp.so`/`libflutter.so`/`libvmservice_snapshot.so`）；显示名/图标仍为占位（`legado_cross`）；CI `build-harmony` 仍注释占位且注释口径过时（写「ohos 尚未生成」与 3.44.9），属 Phase 3 修正范围。
- 诊断包保存（日志导出，`file_picker.saveFile`）**未适配、P0 禁用**：`file_picker` 13.4.1 的 `plugin.platforms` 仅声明 android/ios/linux/macos/web/windows（pub cache `file_picker-13.4.1/pubspec.yaml:39-51`），`path_provider` 2.1.7 仅声明 android/ios/linux/macos/windows（`path_provider-2.1.7/pubspec.yaml:12-22`），均**无 ohos**；`PlatformCapabilities.diagnosticsSave` 在 ohos 为 `unavailable`（`apps/reader/lib/core/platform/platform_capabilities.dart:137-148,204-209`）。

## 5. 全端共同缺失（功能补全清单）

- 朗读/TTS（阅读器菜单有「朗读」按钮但 `onPressed=null`，全端占位）。
- 后台播放 / 通知栏控制 / 媒体按钮。
- 屏幕常亮、振动。
- 系统托盘 / 最小化到托盘 / 开机自启 / 全局快捷键。
- 窗口管理：多窗口、全屏、窗口尺寸记忆（目前仅 Windows 初始 1280×720）。
- 分享、深链接/文件关联打开、剪贴板读取（粘贴导入）。
- 音频/视频/直播媒体（`MediaContentKind` 直接 unsupported）。
- 桌面小窗、小组件、快捷方式。

## 6. 补齐优先级建议

### P0（端间能力差，影响可用性）
1. Linux 人机验证 WebView：解决挑战页固定文案降级问题。
2. 桌面端（W/M/L）书源外部登录页：系统浏览器打开 + 回调。
3. 桌面端系统代理读取（Windows WinHTTP/注册表、macOS `scutil --proxy`、Linux `http_proxy`）或手动代理设置——已实现（本轮；Windows/macOS/Linux；定向单测已通过（结果见 PR 验证记录）；运行待验证）。行为口径：Linux 环境变量仅接受 `http://`（scheme 大小写不敏感）或无 scheme 的值，`socks5`/`socks5h`/`socks4`/`https`/`ftp` 等其它 scheme 视为无效候选并继续回退；Windows 手动代理优先且不带 `pacUrl`（与 macOS 一致），仅在无有效手动代理时才携带 `AutoConfigURL`；Windows/macOS 命令启动失败或超时（退出码 -1）→ `unsupported`、其它非零退出码 → `unconfigured`；`SystemProxyProvider` 单次读取 `readTimeout` 8 秒、并发读取合并（in-flight）、失败降级结果不缓存；`app_runtime` 门禁统一读 `PlatformCapabilities`，`app_services` 默认装配为 `Noop` 读取器（不读环境变量/不起进程）。
4. `webJs` 渲染扩展到 Windows（WebView2）/macOS（webview_flutter），Linux 保持占位。

### P1（体验对齐）
5. AI 助手内嵌 WebView 的 Linux 占位补齐。
6. macOS/Linux 内嵌 dsh 运行时（补齐 runtime manifest / 安装器 / 更新后端）。
7. 桌面体验：窗口管理（尺寸记忆/全屏/最小化）、托盘/最小化到托盘、开机自启、全局快捷键。
8. Linux 文件选择/存储插件注册已核实（`file_picker_linux`/`path_provider_linux` 为 Dart-only 插件，由 `dart_plugin_registrant` 注册，见第 4 节 Linux 缺口）；剩余为 Linux 实机运行验证（文件选择与保存对话框）。

### P2（全端新增功能，按产品需要）
9. TTS/朗读、后台播放与通知、听书/音视频媒体。
10. 手机端：屏幕常亮、振动、分享、文件关联/深链、剪贴板读取、快捷方式/小组件。
11. 桌面端：多窗口、托盘、鼠标滚轮专项、系统菜单。

## 7. 文档与配置不一致（顺带清单）

- README 下载区只列 Android APK / Windows ZIP（Linux tar.gz、macOS zip 未列入）。
- `docs/versions/dsh-web-ui/README.md`、`docs/versions/android-dsh-web-single-host/README.md` 仍写「Android 阻止内置 Web」；当前 `ai_assistant_tab.dart:52-54` 已支持 Android（文档待同步）。
- `main.dart:215-216` 注释称「仅 Android/Windows 有更新服务」；实际 macOS/Linux 也有（`app_update_service.dart:35-101`）。
- `pubspec.yaml:48` 注释与 `ai_assistant_tab.dart:54` 不一致。
- `updates/preview.json` 首条已为 `v1.0.27`（`updates/preview.json:3`），1.0.24–1.0.27 已随 main 同步（原记录「首条仍为 v1.0.23」已过期）。
- `docs/platform-matrix.md` 中 iOS/macOS/Linux 多数「待验证」；HarmonyOS 已更新为条件可行（2027-01-01 同步 main 后复核：已有 ohos 工程骨架，缺 Flutter-OH/CLT 构建验证与上架，待验证）。

## 8. 关键代码入口与验证

- 能力判定：集中式 `PlatformCapabilities`（`apps/reader/lib/core/platform/platform_capabilities.dart`，三态 `CapabilityStatus`；判定源见 `platform_id.dart` 的 `platformIdForCurrent`/`platformIdForTargetPlatform`）与诊断码 `PlatformDiagnosticCode`（`core/contracts/platform_diagnostic.dart`）已在本轮工作区落盘（未提交）。`AppRuntimePlatform`/`_detectPlatform`（`app_runtime.dart:44,508-514`）；`AppUpdatePlatformCapabilities`（`app_update_models.dart:33`）沿用并新增 `appUpdatePlatformFromPlatformId`。各门禁改读矩阵：`app_runtime.dart:287-303`（`sourceWebView`）、`:369-410`（`embeddedAgentRuntime`）、`:317-318`（`SystemProxyProvider` 注入 `createSystemProxyReader`）；`app_services.dart:253-258`（默认装配 `SystemProxyProvider()` 的 `Noop` 读取器，不读环境变量/不起进程）；`android_source_web_view.dart:60-62`（`AndroidSourceWebView.isSupported`）；`inappwebview_source_browser_await_host.dart:147-149`（`isInAppWebViewSupportedPlatform`）；`ai_assistant_tab.dart:52-54`（`AiAssistantTab._supportsEmbeddedWebView`）；`ai_assistant_web_view.dart:50-62,121-123`；`source_login_link.dart:16-21`（`SourceLoginLink._supported`）；`system_proxy_provider.dart:30-108,134`（`readTimeout` 8 秒、`_inFlight` 并发合并、失败结果不缓存、`createSystemProxyReader`；原 `SystemProxyProvider._isAndroid` 已移除）。
- 内嵌 Agent 文案与门禁：`agent_integration_controller.dart:257-260`（`_capabilities` 按平台取矩阵）、`:1153-1158,1246-1253`（能力门禁前置，`embeddedAgentRuntime` 不可用直接判 `unsupportedPlatform`，不进入 locate/已安装/首装流程）、`:1466-1516`（支持平台列表与「不支持」文案由能力矩阵生成，不硬编码平台名）。
- 集中能力矩阵（本轮工作区，未提交）：`apps/reader/lib/core/platform/platform_capabilities.dart`、`platform_id.dart`；原「无集中能力文件（无 `capabilities.dart`），平台能力散在各服务自述」的描述已过期。
- 验证：`export PATH="/tmp/flutter-run/bin:$PATH"; cd apps/reader && flutter analyze --no-pub && flutter test --no-pub`；六端构建入口 `scripts/build.sh|ps1`（HarmonyOS 需 Flutter-OH SDK + DevEco）。
