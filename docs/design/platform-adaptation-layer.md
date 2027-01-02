# 全平台统一适配层总设计

> 一句话结论：legado-cross 的 `apps/reader` 用**一套 Flutter/Dart 应用代码**覆盖 Android、iOS、Windows x64、macOS、Linux 与 HarmonyOS（手机/平板/2in1 电脑）；平台差异集中在一份**纯数据能力矩阵**与极少数**平台读取器/原生通道**里，经由现有契约与装配根注入。不引入平台包/适配器注册表，不承诺消除原生实现；构建工具链、签名上架与分发形态不在适配层内。
>
> 文档状态：v1.1（2027-01-01，同步 `origin/main` `f87fd26` 后事实校正）｜适用范围：`apps/reader`｜六端：Android / iOS / Windows x64 / macOS / Linux / HarmonyOS（phone、tablet、2in1）
> 关联：需求 [platform-capability-p0](../versions/platform-capability-p0/README.md)；缺口 [platform-feature-gap](../platform-feature-gap.md)；平台状态 [platform-matrix](../platform-matrix.md)；兼容矩阵 [legado-capability-matrix](../compat/legado-capability-matrix.md)。

## 1. 背景、目标与非目标

### 1.1 背景
- 六端能力不齐（详见 `docs/platform-feature-gap.md`）：Android 最全（webJs 渲染、系统代理、外部登录页、单 APK 内嵌 dsh、APK 自更新）；Windows x64 有内嵌 dsh 运行时、WebView2 AI、人机验证 WebView、解包替换自更新；macOS 有人机验证 + AI WebView，缺内嵌 dsh/webJs/系统代理/外部登录页；Linux 人机验证直接降级、AI 占位，缺内嵌 dsh/webJs/系统代理/外部登录页；iOS 有人机验证 + AI WebView，缺 webJs/系统代理/外部登录页/内嵌运行时，更新只能打开发布页；HarmonyOS 在 2027-01-01 同步 main 前只有构建脚本占位、无 `ohos/` 工程与工具链，同步后 `apps/reader/ohos/` 工程骨架（34 文件）已入库，但本机无工具链与真机、HAP 未构建/未验证。
- 平台能力判定散落在多个文件、多种写法：约 23 个文件、约 50 处平台分支（不同检索口径为 233 处/43 文件，其中决定能力可用性的运行时分支约 30 处）；同时依赖两套不等价的 API（`dart:io Platform` 不可被 `debugDefaultTargetPlatformOverride` 覆盖，`defaultTargetPlatform` 可覆盖）与一个 `Platform.operatingSystem` 字符串判定（`agent_integration_controller.dart:219`）。
- 三套平台枚举互不对齐：`AppRuntimePlatform{android,windowsX64,other}`（`app_runtime.dart:42`，实为装配分支）、`AppUpdatePlatform` 五值（`app_update_models.dart:9`，只表达更新资产）、`SourceWebView.isSupported` 等各契约自判；鸿蒙接入时前两套都无 `ohos`。
- 降级不可区分：`SystemProxyProvider.getProxy()` 非 Android 直接返回 null（`system_proxy_provider.dart:132`），调用方当作「无代理」；诊断只记 `proxySource`/`pacFallback`（`logging_source_http_client.dart:181-189`），无法区分「平台不支持 / 规划中 / 用户未配置 / PAC 不支持」。用户可见文案也有过时处：`agent_integration_controller.dart:1175,1262,1266` 仍写「当前平台暂无内嵌 Agent 运行时（仅提供 Windows x64）」，而 `app_runtime.dart:351-365` 已给 Android 注入 `AndroidEmbeddedRuntimeBackend`。
- 用户要求：先补齐本总设计，再按它逐项补平台能力；鸿蒙要覆盖手机与鸿蒙电脑（2in1）的安装条件。

### 1.2 目标
1. **唯一事实来源**：新增集中式 `PlatformCapabilities`（纯数据、可纯 Dart 构造、可按平台+设备形态 fixture 测试），给出每个平台差异化能力的三态 `available / unavailable / planned`。
2. **统一平台标识**：新增 `PlatformId` + `TargetFormFactor`；保留领域枚举（`AppRuntimePlatform` 三态不扩、`AppUpdatePlatform` 五值保留），仅以 `fromPlatformId` 等桥接，不做大重构。
3. **门禁统一**：8 处能力门禁全部改读能力矩阵；行为继续走现有契约与装配根（`SourceWebView`、`SourceBrowserAwaitHost`、`SystemProxyProvider`、`AppUpdateService`、内嵌 Agent 运行时后端）；唯一真正的跨平台行为分叉（系统代理读取）用一个读取器抽象 + 各端实现 + factory 收敛。
4. **降级与诊断统一**：诊断码集中到 `lib/core/contracts/platform_diagnostic.dart`，区分「平台不支持 / 规划中 / 未配置 / PAC 不支持」；用户文案只在 UI 层从诊断码映射。
5. **边界清晰**：把六端构建、插件依赖、分发与更新差异写进本文；明确鸿蒙手机+2in1 的安装与适配前提。
6. **可执行**：给出分阶段迁移路线图、本会话 P0 的子任务分解（文件粒度、委派对象、依赖、并行批、验证）和验收命令。

### 1.3 非目标
- 不消除必要的原生实现与平台插件；不承诺「一套代码零平台差异」。
- 不引入 `PlatformAdapter` 基类、平台包、适配器注册表或 `lib/adapters/` 目录（YAGNI，7 处门禁里 6 处只是布尔开关）。
- 不改业务逻辑与 UI 行为：P0 重构以「逐平台运行路径不变」为判据。
- 本轮不构建/不验证 HAP、不上架（`apps/reader/ohos/` 已随 main 合入、非本轮新增；本机无 Flutter-OH/CLT/DevEco 与真机，见 4.2、4.5）。
- 不统一：构建工具链与 SDK 版本（官方 Flutter 与 Flutter-OH fork）、签名/公证/上架、分发形态（APK/ZIP/tar.gz/HAP/AGC）、内嵌 Node 运行时（鸿蒙无 nodejs-mobile）。

## 2. 现状盘点（改造前快照；现行位置见 §实施进展与各实现文件）

### 2.1 平台判定散落点与目标映射
| # | 能力域 | 现状位置 | 现状行为 | 目标 |
|---|---|---|---|---|
| 1 | 书源 webJs 装配 | `app_runtime.dart:283-289` | 仅 `android` 且 `isSupported` 时注入 `AndroidSourceWebView`；其它平台 `sourceWebView=null` → `source_parser.dart:1572-1580` 记能力未接入 | 读 `caps.sourceWebView` |
| 2 | 人机验证宿主 | `inappwebview_source_browser_await_host.dart:138-147,468,474-476` | 白名单 android/iOS/macOS/windows；Linux/Fuchsia 不支持；`supportsBrowserAwait = 平台支持 && navigatorKey.currentState != null` | 删白名单，注入 `caps.browserAwait`（保留 navigator 条件） |
| 3 | AI 助手入口 | `ai_assistant_tab.dart:52-57` | `Platform.isAndroid || isWindows || isIOS || isMacOS` | 读 `caps.aiAssistantWebView` |
| 4 | AI WebView 渲染 | `ai_assistant_web_view.dart:45-50,109-111,114-128` | 支持集合同上；实现选择：Windows→`webview_windows`，其余→`webview_flutter` | 支持判断读 caps；实现选择保留 `switch(PlatformId)` |
| 5 | 外部登录页 | `source_login_link.dart:13-16,30` | `defaultTargetPlatform==android && !kIsWeb`；非 Android 返回 null 且 `open()` 报「当前平台不支持」 | 读 `caps.sourceLoginExternal` |
| 6 | 系统代理 | `system_proxy_provider.dart:6-9,105-132` | 仅 Android 走 `legado/system_proxy`；非 Android `getProxy()` 直接 null | 去 `isAndroid` 布尔，改读取器策略；区分不支持/未配置 |
| 7 | 内嵌 Agent 运行时 | `app_runtime.dart:42,351-395`；`agent_integration_controller.dart:1175,1262,1266,1411-1418` | 装配按 `AppRuntimePlatform` 分支；文案与 manifest 判定硬编码平台描述（过时） | 能力读 `caps.embeddedAgentRuntime`；文案从诊断码映射、移出业务层 |
| 8 | 应用更新平台 | `app_update_models.dart:9,12-21,33-72,75-97` | `AppUpdatePlatform` 五值 + `AppUpdatePlatformCapabilities`（资产名/安装方式/版本策略）；`currentAppUpdatePlatform()` 读 dart:io Platform | 保留领域枚举，加 `fromPlatformId` 桥接；鸿蒙后续增 `ohos` |
| 9 | Android 书源 WebView | `android_source_web_view.dart:17-31,60,135` | `defaultTargetPlatform==android` | 读 `caps.sourceWebView`（`isSupported` 退为实现自检） |

不属能力、留在原处（不进矩阵）：架构/路径语义——`app_runtime.dart:486-497`（`_detectPlatform`、`_isX64Process`）、`main.dart:83`（清单加载）、`source_file_picker.dart:24,45`、launcher 路径分隔符（`dsh_web_host.dart:44`、`agent_process_launcher.dart:191`、`runtime_locator_impl.dart:126-129` 等）、`app_update_downloader.dart:72,77` 路径大小写。

### 2.2 为什么不能直接「统一判定」
- `defaultTargetPlatform` 可在测试中被 `debugDefaultTargetPlatformOverride` 覆盖，`dart:io Platform` 不可；现有门禁两种写法混用，flutter_test 下 `defaultTargetPlatform` 默认 android 而宿主机 dart:io 是 linux，二者本就不同。迁移规则定稿：`PlatformCapabilities.current` 只经 `forPlatform(platformIdForCurrent())` 构造，`platformIdForCurrent()` 用 dart:io `Platform`（`kIsWeb` 时返回 `unknown`）；另提供 `PlatformCapabilities.forTarget(TargetPlatform)` 供原本读 `defaultTargetPlatform` 的门禁使用。各门禁判定源：① 书源 webJs 装配（`app_runtime.dart`）→ `current`；② 人机验证宿主（`inappwebview_source_browser_await_host.dart`）→ `forTarget(platform ?? defaultTargetPlatform)`（保留 `platform:` 测试参数）；③ AI 助手入口（`ai_assistant_tab.dart`）→ `current`；④ AI WebView 支持判断（`ai_assistant_web_view.dart`）→ `current`，实现选择仍用 `Platform.isWindows`；⑤ 外部登录页（`source_login_link.dart`）→ `forTarget(defaultTargetPlatform)` 并保留 `kIsWeb` 短路；⑥ 系统代理（`system_proxy_provider.dart`）→ `current`；⑦ 内嵌运行时（`app_runtime.dart`）→ `current`（x64 判定留 `app_runtime.dart:486-497`）；⑧ 更新平台（`app_update_models.dart`）→ `platformIdForCurrent()`；⑨ `android_source_web_view.dart` → `forTarget(_targetPlatform ?? defaultTargetPlatform)`。既有测试全部通过是等价性判据；`current` 不得服务原 `defaultTargetPlatform` 系门禁。
- `AppRuntimePlatform.other` 不能当「Linux/鸿蒙」用：它是装配分支，扩成六端会让装配代码里 `other` 分裂成 5 个 case。
- 更新资产、安装方式属领域概念（`AppUpdatePlatformCapabilities`），不要搬进能力矩阵；`AppUpdateInstallMethod` 在鸿蒙上需新增 AGC 值（不能复用 `desktopReplace`）。

### 2.3 现有契约、原生通道与装配点
- 契约：`lib/core/contracts/source_web_view.dart:12-39`（`E_WEBVIEW_*` 诊断码风格）、`:119-128`（`SourceWebView`）、`:185-197`（`SourceBrowserAwaitHost`）；`SystemProxyInfo`/`SystemProxyProvider`（`system_proxy_provider.dart:15-103`；PAC→DIRECT `:64-73`；排除列表 `:52-59`；30s TTL `:115`；`parseProxyInfo` `:166-197`）；`AppUpdatePlatformCapabilities`（`app_update_models.dart:33-72`）；内嵌运行时后端（`app_runtime.dart:351-395`）。
- 原生通道：`legado/app_update`、`legado/source_webview`、`legado/source_login_link`、`legado/system_proxy`（`android/app/src/main/kotlin/.../MainActivity.kt:19,55,59,63`；`SourceWebViewChannel.kt`、`SourceLoginLinkChannel.kt`、`SystemProxyChannel.kt`）。
- 装配：`app_runtime.dart:280-289`（sourceWebView）、`:292-294`（browserAwaitHost）、`:301`（SystemProxyProvider）、`:351-395`（内嵌 runtime）；`app_services.dart:252,266-274`（显式注入优先）。
- 消费：`dart_io_source_http_client.dart:84-101,334-360`（`findProxy` 应用与 PAC fallback 诊断）；`app_update_manager.dart:1137-1157`（`cmd start`/`open`/`xdg-open`/`am start` 外链命令，后续桌面外部登录可复用，不新增 `url_launcher`）。

### 2.4 依赖、插件与工具链现状
- `apps/reader/pubspec.yaml`：`:22` `sdk: ^3.14.0`；`:42` `path_provider ^2.1.6`；`:46` `file_picker 13.4.1`；`:49` `webview_flutter ^4.14.1`；`:51` `webview_windows ^0.4.0`；`:54` `flutter_inappwebview 6.1.5`；无 `url_launcher`。`flutter_inappwebview 6.1.5` 支持 Android/iOS/macOS/Windows/Web，**无 Linux**；`linux/flutter/generated_plugins.cmake:5-10` 的 `FLUTTER_PLUGIN_LIST` 为空（只有 FFI `jni`）→ Linux 当前无 WebView 插件。
- 构建与 CI：项目 Flutter 3.50.1（`ci.yml` `FLUTTER_VERSION`；`AGENTS.md:84` 本机 Flutter 3.50.1；本机基线 `flutter --version` 为 3.50.4）；六端入口 `scripts/build.sh|ps1`（`AGENTS.md:105-112`）；CI（`ci.yml`）只在 push `main` 与手动 `workflow_dispatch` 触发发行构建（`select-targets` → `build-android-test-artifact`/`build-windows-release`/`build-linux-release`/`build-macos-release`/`build-ios-release` → `sign-android`/`merge-checksums` → `build-summary`），不运行测试与静态检查，`analyze-test`、`test-shards`、PR debug 构建与 `pr-targets` 均已删除（测试仍在仓库中，需本地手动运行 `flutter analyze`/`flutter test`/Python `unittest`）；`build-macos-release` 只产出 unsigned 包（artifact 名带 `-unsigned`），签名与公证由 `release-auto.yml` 的 `notarize-macos` 完成；合并 `main` 自动 `release-auto`（`release-auto.yml:10-20,35-39`）；`build-harmony` 仍为注释占位。原行号引用（`ci.yml:127-159`/`:1180-1196`/`:164`/`:1347-1352`，按 2027-01-01 的 `origin/main`（`9f27db3`）重核）已随本次 CI 变更失效。
- 鸿蒙现状与探测（2027-01-01，b0-probe 当时事实）：同步 main 前无 `apps/reader/ohos/`；`docs/platform-matrix.md:57-74` 旧结论（3.44.9）过时（同文件「HarmonyOS 更新（2027-01-01）」已给新结论）；本机为 aarch64 Ubuntu 24.04.5（Android 内核）、8 核/14Gi 内存/530G 可用磁盘，无 `java`/`docker`/`hvigorw`/`ohpm`/`hdc`/Flutter-OH；`git ls-remote` 可达 Flutter-OH tag `3.50.0+ohos-1.4.3`（无需凭据），但 HarmonyOS CLT/DevEco 官方下载需华为账号（`ide-commandline-get` 返回 403），社区镜像需用户确认；CLT linux-x64 包（2.15GB）与 arm64 主机不匹配；无真机。→ 本轮无法构建/运行 HAP，HAP spike 不做。
- 鸿蒙工程（2027-01-01 同步 main 后，提交 `fff3497`）：`apps/reader/ohos/` 已入库 34 文件——Flutter-OH 工程模板 + ArkTS `AppUpdateNotificationPlugin`（通道 `legado/app_update_notification`，全平台通知栏下载进度）；`entry/src/main/module.json5` 已声明 `deviceTypes: ["phone","tablet","2in1"]`；根 `build-profile.json5` 的 `compatibleSdkVersion=targetSdkVersion=5.0.5(17)`；`AppScope/app.json5` 为 bundleName=`dev.example.legado_cross`、versionCode=1000000、versionName=1.0.0（未随 pubspec 同步）；`entry/.gitignore` 忽略 `GeneratedPluginRegistrant.ets`（未入库，需 Flutter-OH `flutter pub get` 生成）。待对齐（待验证）：`compatibleSdkVersion` 5.0.5(17) 低于 3.50 线最低 API 26、versionName 1.0.0 与 `apps/reader/pubspec.yaml:19` 的 `1.0.29+30` 不一致；本机仍无 Flutter-OH/CLT/DevEco 与真机 → 仍无法构建/运行 HAP，本轮不构建/不验证、不上架。

## 3. 目标架构（轻量分层，C≈A）

### 3.1 分层与边界
```
[共享 Dart 应用/UI/业务]
        │ 只读能力矩阵（纯数据、无 I/O）
[PlatformId · PlatformCapabilities · PlatformDiagnostic]
        │ 现有契约 + 装配根注入（app_runtime.dart / app_services.dart）
[端上适配实现：Android Kotlin 通道 / WKWebView / WebView2 / 进程读取器 / 占位降级]
        │
[原生与插件：Android WebView、iOS/macOS WKWebView、Windows WebView2、Linux 无（将来 webview_cef）、鸿蒙 ArkWeb（待验证）]
```
- 能力判定只允许出现在 `platform_capabilities.dart`；行为仍走现有契约与装配根。
- 不新建 `lib/adapters/`，不引入适配器注册表/基类；新增平级目录只有 `lib/core/platform/`（与 `core/{contracts,engine,services,parser,models,persistence,codec,impl}` 一致）。
- `MethodChannel` 留在 app/features 层；`SystemProxyProvider` 位于 `core/engine` 却 import `flutter/services` 属既存债务，本轮不搬，记入技术债。

### 3.2 新增文件与契约
1) `lib/core/platform/platform_id.dart`
   - `enum PlatformId { android, ios, windows, macos, linux, ohos, unknown }`；`enum TargetFormFactor { phone, tablet, desktop, twoInOne }`。
   - `PlatformId platformIdForCurrent()`（dart:io `Platform` 归一化，`kIsWeb` 时返回 `unknown`，测试可注入）与 `PlatformId platformIdForTargetPlatform(TargetPlatform)`（兼容现有 `defaultTargetPlatform` 覆盖类测试的桥接）。
   - 鸿蒙下 `Platform.operatingSystem` 真实取值与设备形态识别**待验证**：先按 `unknown`/`phone` 保守降级，真机验证后再定；`AppRuntimePlatform` 三态保留不扩，`_isX64Process` 留在 `app_runtime.dart`（架构维度）。
2) `lib/core/platform/platform_capabilities.dart`
   - `enum CapabilityStatus { available, unavailable, planned }`（`isAvailable` 仅 `available` 为真；`planned` 渲染结果与 `unavailable` 相同但诊断码不同）。
   - `class PlatformCapabilities`：纯数据、可纯 Dart `const` 构造；`factory PlatformCapabilities.forPlatform(PlatformId, {TargetFormFactor formFactor = ...})`；`factory PlatformCapabilities.forTarget(TargetPlatform, {TargetFormFactor formFactor = ...})`（原 `defaultTargetPlatform` 系门禁的桥接）；`static PlatformCapabilities get current`（= `forPlatform(platformIdForCurrent())`，不把全局状态写死，测试可构造替换）。
   - 首批能力位与初始值（改造前逐平台等价；`systemProxyRead` 的桌面值在本轮实现后生效）：

| 能力位 | android | ios | windows | macos | linux | ohos phone/tablet | ohos 2in1 |
|---|---|---|---|---|---|---|---|
| `sourceWebView`（书源 webJs 渲染） | available | unavailable | unavailable | unavailable | unavailable | planned | planned |
| `browserAwait`（人机验证 InAppWebView 宿主） | available | available | available | available | planned | planned | planned |
| `aiAssistantWebView`（AI 内嵌 WebView） | available | available | available | available | planned | planned | planned |
| `embeddedAgentRuntime`（内嵌 dsh 运行时） | available | unavailable | available（仅 Windows x64，由装配按架构再判） | unavailable | unavailable | unavailable（无 nodejs-mobile） | unavailable |
| `appUpdateInstall`（应用内更新安装） | available | unavailable（外链发布页） | available | available | available | planned | planned |
| `sourceLoginExternal`（书源外部登录页） | available | planned | planned | planned | planned | planned | planned |
| `systemProxyRead`（系统代理读取） | available | unavailable | available（本轮） | available（本轮） | available（本轮） | planned | planned |
| `diagnosticsSave`（诊断包保存，2027-01-02 新增） | available（`file_picker.saveFile` 代码支持，运行待验证） | available（同左，运行待验证） | available（同左，运行待验证） | planned（源码支持，当前 read-only entitlements 阻断写入） | available（同左，运行待验证） | unavailable（无 `file_picker` 适配，P0 禁用导出） | unavailable（同左） |

   - 不进矩阵：实现选择（Windows `webview_windows` vs 移动 `webview_flutter`）、路径/架构、PAC 不支持（走诊断）、工具链/签名/分发/内嵌 Node。
   - `diagnosticsSave`（本地诊断日志导出，日志模块前置探测）：Android/iOS/Windows/Linux 代码支持 `file_picker.saveFile`，三态记 `available` 并标「运行待验证」；macOS 源码支持但当前 `apps/reader/macos/Runner/DebugProfile.entitlements` 与 `Release.entitlements` 仅声明 `com.apple.security.files.user-selected.read-only`，写入被阻断，按「已规划、尚不可用」记 `planned`；HarmonyOS 无 `file_picker` 适配，记 `unavailable`（P0 禁用导出入口）。**不新增诊断码**：消费侧复用既有通用诊断码映射三态——`available` 不记诊断，`planned` → `platform_capability_planned`，`unavailable` → `platform_capability_unavailable`。fixture 断言见 `apps/reader/test/core/platform/platform_capabilities_test.dart`。
3) `lib/core/contracts/platform_diagnostic.dart`
   - 纯 Dart、不 import Flutter；诊断码集中（命名对齐 `source_web_view.dart:12-39` 与既有 `pac_unsupported_fallback_direct`）：`platform_capability_unavailable`、`platform_capability_planned`、`platform_capability_unconfigured`、`proxy_pac_unsupported`；`SourceRequestDiagnostics` 增加 `proxyStatus`；`logging_source_http_client.dart` 按现有白名单写法（`:150-162`）增列这 4 个值并在 metadata（`:188-193`）尾部追加 `proxyStatus`；既有 `proxySource`/`pacFallback`/`pac_unsupported_fallback_direct` 的取值与文本顺序保持不变（保护 `logging_source_http_client_diagnostics_test.dart:185,257,262` 断言）。用户文案只在 UI 层映射：`agent_integration_controller.dart` 的能力门禁前置为「先判 `caps.embeddedAgentRuntime.isAvailable` 再给文案」，过时的硬编码平台描述删除，「支持平台」文案由能力矩阵的可用平台集合生成。
4) 系统代理行为层（唯一真分叉）：`lib/core/engine/system_proxy/`
   - `system_proxy_types.dart`：`SystemProxyInfo` 与现有解析工具**一次迁出**；`P1-2` 同时在 `system_proxy_provider.dart` 顶部 `export` 并删除本地重复定义，不留双定义过渡（外部 `import 'system_proxy_provider.dart'` 的调用方不变）。
   - `system_proxy_reader.dart`：`SystemProxyReadResult`（`configured(SystemProxyInfo)` / `unconfigured` / `unsupported`）、`abstract class SystemProxyReader { Future<SystemProxyReadResult> read(); }`、`typedef SystemProxyCommandRunner`（默认实现用 `Process.start` 执行命令并按总超时 kill 子进程、容错解码，可注入）、`kSystemProxyCommandFailureExitCode = -1`（**启动失败/超时 → `unsupported`；其它非零退出码 → `unconfigured`**）、`NoopProxyReader`（恒 unsupported，不访问通道/进程）、`AndroidChannelProxyReader`（持有 `MethodChannel('legado/system_proxy')`）；三端读取器（Windows/macOS/Linux）在 P1-5/6/7 实现，退出码口径一致：`WindowsSystemProxyReader`（`reg query HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`，仅 `ProxyEnable=0x1` 视手动代理开启；`http=...;https=...` 优先 `https=`、`ProxyOverride` 分号与 `<local>`；**手动代理有效时优先使用手动代理且不携带 `pacUrl`，仅在没有有效手动代理时才取 `AutoConfigURL` 作 PAC**）、`MacosSystemProxyReader`（`scutil --proxy`：`HTTPEnable/HTTPProxy/HTTPPort`、`HTTPSEnable/HTTPSProxy/HTTPSPort`、`ProxyAutoConfigEnable/ProxyAutoConfigURLString`、`ExceptionsList`；手动优先不携带 `pacUrl` 同 Windows）、`LinuxSystemProxyReader`（env 优先、小写优先：`http_proxy/https_proxy/all_proxy/no_proxy`，**env 仅接受 `http://`（scheme 大小写不敏感）或无 scheme 的值，`socks5`/`socks5h`/`socks4`/`https`/`ftp` 等其它 scheme 拒绝并继续回退**；否则 GNOME `gsettings`：`mode` manual/auto、`http/https host/port`、`ignore-hosts`、`autoconfig-url`；KDE 暂不支持并在文档标出）。
   - `system_proxy_provider.dart` 构造签名：`SystemProxyProvider({SystemProxyReader? reader, DateTime Function()? now, Duration cacheTtl = const Duration(seconds: 30), Duration readTimeout = const Duration(seconds: 8)})`，默认 `const NoopProxyReader()`（测试安全）；删除 `isAndroid` 与 `channel` 参数。API：新增 `Future<SystemProxyReadResult> read()`（内部处理 TTL/PAC/异常降级；**`readTimeout` 默认 8s 限制单次读取总耗时，并发调用合并到同一个 in-flight Future，失败/超时降级为 `unconfigured` 且不写入缓存**）；`getProxy()` 保留（configured→info，其他→null）。
   - 语义不变：30s TTL、PAC 非空仍 DIRECT+诊断、排除列表匹配、`SourceRequest.proxy` 优先于系统代理的既有优先级；读取失败/超时/异常降级为 `unconfigured` 并记诊断、不写入缓存（下次读取重试），不抛到 UI。
   - 消费侧：`DartIoSourceHttpClient`（`dart_io_source_http_client.dart:334-360`）改调 `read()`；unsupported/planned/unconfigured 分别写诊断码 `platform_capability_unavailable` / `platform_capability_planned` / `platform_capability_unconfigured`；configured 路径语义不变。
   - 装配：`app_runtime.dart` 用按 `platformOverride` 解析出的 `capabilities` 调用 `createSystemProxyReader(capabilities)`；`app_services.dart` 默认兜底为 `SystemProxyProvider()`（Noop，恒 unsupported，测试安全）；`createSystemProxyReader(PlatformCapabilities caps)` factory 由 **P1-10** 在 `system_proxy_provider.dart` 提供（实现按平台选端）；`dart_io_source_http_client.dart:90` 保留 `?? SystemProxyProvider()`（Noop，测试安全）。
5) 新增能力接入清单（强制）：
   a. 在 `PlatformCapabilities` 加能力位与初始矩阵（三态）；
   b. 需要新契约则放 `lib/core/contracts/`；需要诊断语义则加 `platform_diagnostic.dart` 码；
   c. 各端实现适配器或占位；装配根按能力矩阵选择；
   d. 单测：6 端 + ohos 两形态的矩阵 fixture 快照；反向断言「不支持平台不调用通道」；
   e. 同步 `docs/platform-matrix.md`、`docs/platform-feature-gap.md`（如已合入）状态；未构建/未运行标「待验证」；
   f. 新依赖核许可并登记 `THIRD_PARTY_NOTICES.md`（禁止 GPL/AGPL，`AGENTS.md:178-181`）。

## 4. 六端能力与构建/分发边界

### 4.1 能力矩阵（目标态；本轮后）
| 能力 | Android | iOS | Windows x64 | macOS | Linux | HarmonyOS 手机/平板 | HarmonyOS 2in1 |
|---|---|---|---|---|---|---|---|
| 基础功能（书架/阅读器/漫画/书源管理/导入导出/搜书/发现/设置/主题字体/书签/缓存/JS 引擎/MCP+调试端口） | 可用 | 可用 | 可用 | 可用 | 可用 | 鸿蒙实装后可用（待验证） | 同左（待验证） |
| 人机验证 WebView | 可用（InAppWebView） | 可用 | 可用 | 可用 | 占位（规划） | 规划（ArkWeb，待验证） | 规划 |
| AI 内嵌 WebView | 可用（webview_flutter） | 可用 | 可用（WebView2） | 可用 | 占位（规划） | 规划 | 规划 |
| 书源 webJs 渲染 | 可用 | 规划 | 规划 | 规划 | 规划 | 规划 | 规划 |
| 书源外部登录页 | 可用（系统浏览器） | 规划 | 规划 | 规划 | 规划 | 规划 | 规划 |
| 系统代理读取 | 可用 | 不可用 | 本轮可用（单测；运行待验证） | 本轮可用（单测；运行待验证） | 本轮可用（env+gsettings，单测） | 规划 | 规划 |
| 诊断包保存（本地诊断日志导出为单个 JSON 文件） | 可用（`file_picker.saveFile` 代码支持；运行待验证） | 可用（代码支持；运行待验证） | 可用（代码支持；运行待验证） | 规划（源码支持，当前 read-only entitlements 阻断写入） | 可用（代码支持；运行待验证） | 不可用（无 `file_picker` 适配，P0 禁用导出） | 不可用（同左） |
| 应用内更新安装 | 可用（APK 自更新） | 不可用（外链发布页） | 可用（解包替换） | 可用（解包替换；未签名产物仅用于测试，不得正式发行） | 可用（解包替换） | 规划（AGC updateManager，不能自更新） | 规划 |
| 内嵌 Agent 运行时 | 可用（AndroidEmbeddedRuntimeBackend） | 不可用 | 可用（仅 Windows x64） | 不可用 | 不可用 | 不可用（无 nodejs-mobile） | 不可用 |
| 桌面体验（窗口记忆/托盘/开机自启/全局快捷键） | — | — | 规划（P1） | 规划（P1） | 规划（P1） | — | 规划 |
| 通用缺失（TTS/后台播放/屏幕常亮等 P2） | 规划 | 规划 | 规划 | 规划 | 规划 | 规划 | 规划 |
注：「本轮」= 本会话 P0 新增；「规划」= 未接；「不可用」= 不成立/无插件基座。表内为现状/目标能力描述，不构成逐项验收证据；验收按 `AGENTS.md` 平台验收规则口径（`AGENTS.md:188-192`，未构建/未运行标待验证）。任何「可用」必须有单测或实机证据，否则标「待验证」。

### 4.2 构建与工具链
- 官方 Flutter：项目 3.50.1（CI）/本机 3.50.4；六端入口 `scripts/build.sh|ps1`（`debug|release`、`-TargetPlatform` 透传）；CI（`ci.yml`，仅 push `main` / 手动触发，不跑测试与静态检查）：`select-targets`、`build-*-release`、`build-android-test-artifact`、`sign-android`、`merge-checksums`、`build-summary`；`release-auto`（合并 main 触发，含 `notarize-macos` 做 macOS 签名/公证）；`flutter analyze`/`flutter test`/Python 离线测试改为本地手动运行。
- 鸿蒙必须锁 Flutter-OH `3.50.0+ohos-1.4.3`（上游 3.50.0，Dart 3.14.0，与 `sdk ^3.14.0` 对齐；最低运行 API 26.0.0）；3.41 线最低 API 17 但 Dart 3.9 不兼容 `^3.14.0`（若要兼容旧设备需放宽约束/独立分支，**未决**）。
- 鸿蒙工具链：CLT 26.0.0/26.0.1（Linux x64 宿主，JDK 21）、DevEco Studio 26.0.0、hvigor/ohpm/hdc；官方 CLT 需华为账号下载，社区镜像需用户确认；本轮探测（aarch64 主机、无 java/docker/CLT、无真机）→ 无法在本地构建 HAP；`apps/reader/ohos/` 工程已入库（见 2.4），工具链与真机仍缺。
- 构建入口：Android Gradle/Kotlin；iOS/macOS Xcode；Windows CMake/WebView2；Linux CMake/GTK；鸿蒙 `ohos/`（已随 main 入库 34 文件；`GeneratedPluginRegistrant.ets` 未入库，需 Flutter-OH `flutter pub get` 生成；构建需 Flutter-OH SDK）。

### 4.3 插件与依赖边界
- `flutter_inappwebview 6.1.5`：Android WebView / iOS·macOS WKWebView / Windows WebView2（Web）；**无 Linux** → Linux 人机验证与 AI WebView 维持占位（将来可选 `webview_cef` 4–5 人天，CEF 首次下载约 330MB、产物 150–250MB、CI timeout 需放宽，待评估）；鸿蒙需 CPF-Flutter OHOS fork（6.1.5-ohos，待验证）。
- `webview_flutter ^4.14.1`（Android/iOS/macOS）+ `webview_windows ^0.4.0`（WebView2）：AI WebView 各端实现选择保留 `switch(PlatformId)`；鸿蒙需 git 覆盖 4.14.1。
- `path_provider`：鸿蒙需覆盖社区 2.1.5（当前 `^2.1.6`）；`file_picker 13.4.1` 鸿蒙适配不确定（降级粘贴/示例导入或换 `file_selector`，待验证）；`crypto`/`js_interpreter` 纯 Dart 无适配成本；无 `url_launcher`（桌面外部打开复用 `app_update_manager.dart:1137-1157` 的进程策略）。
- 许可：新依赖查许可并登记 `THIRD_PARTY_NOTICES.md`，禁止 GPL/AGPL。

### 4.4 分发与更新
- Android：APK 自更新（`inAppInstaller`）；Windows/macOS/Linux：解包替换（`desktopReplace`）；iOS：外链发布页（`externalReleasePage`）；五端发行产物/资产名固定（`AGENTS.md:124-130`）；合并 main 自动 `release-auto`（`release-auto.yml:10-20,35-39`）。当前 `apps/reader/pubspec.yaml:19` 为 `1.0.29+30`；若确认合并并发布，合并前递增为 `1.0.30+31`；发布说明首行独占行版本标记（`AGENTS.md:161`）；试用版人工 `gh release`。
- 鸿蒙：上架 AGC + AppGallery Kit `updateManager`（审核指南 §3.13 禁止绕过应用商店自动更新；不能沿用桌面式自更新）；需新增 `AppUpdateInstallMethod` 值（不复用 `desktopReplace`）；不上架则只能侧载/内测（**未决**）。工程侧待对齐：`AppScope/app.json5` 现为 versionName `1.0.0`、versionCode `1000000`、bundleName `dev.example.legado_cross`（占位 org，发布前须替换），未随 `pubspec.yaml:19` 的 `1.0.29+30` 同步（待验证）。
- 未签名 macOS 产物仅用于测试、不得作为正式发行（`AGENTS.md:145`），iOS 正式版 tag 不算更新入口。

### 4.5 鸿蒙手机 / 2in1 专项
- **安装条件**：同一 HAP 需在 `module.json5` 的 `deviceTypes` 声明 `["phone","tablet","2in1"]` 才能在鸿蒙电脑（2in1）原生安装/分发；不声明 `2in1` 只能走兼容小窗（固定比例、不可最大化）或在 AGC 勾选兼容分发；`pc` 不是合法枚举值。工程现状（2027-01-01 同步 main）：`apps/reader/ohos/entry/src/main/module.json5` 已按此声明 `["phone","tablet","2in1"]`；根 `build-profile.json5` 的 `compatibleSdkVersion=targetSdkVersion=5.0.5(17)` 低于 3.50 线最低 API 26，待对齐（待验证）。
- **系统版本**：Flutter-OH 3.50 线最低运行 API 26.0.0（只覆盖最新 HarmonyOS 设备）；HarmonyOS ≤4 可装 Android APK，HarmonyOS 5+ 只跑 HAP；APK 不能作为鸿蒙交付物。
- **PC 适配**：大屏/自由窗口拉伸与最大化、鼠标悬停/右键/滚轮/触控板/键盘焦点与快捷键、多窗口生命周期与状态恢复；Flutter-OH 的 PC 多窗口为实验能力（仅 2in1，需 `flutter config --enable-windowing`，Impeller Vulkan）。v1 建议「单窗口 + 响应式」，多窗口列非目标（待确认）。
- **AGC**：勾选设备范围必须 ≤ 包内 `deviceTypes` 声明；发布后只能增加设备类型、不能减少；功能一致可一包多端，功能有差异需分包/分项目（待确认）。
- **能力差异**：首版不含内嵌 dsh（无 nodejs-mobile）；人机验证/AI WebView 依赖鸿蒙插件 fork（ArkWeb，行为待真机验证）；文件选择可能降级；更新只能 `updateManager`。
- **验收**：需 Flutter-OH SDK + CLT + 真机（模拟器仅 macOS arm64/Windows x64，无 Linux 模拟器）；`ohos/` 工程已入库（34 文件，含 ArkTS `AppUpdateNotificationPlugin`），但缺 SDK 与真机，本轮不构建/不验证 HAP；Linux CI 可出包但无真机回归；真机验收项：安装、阅读主流程、书架持久化、导入导出、书源 JS、人机验证、AI WebView、更新提示。

### 4.6 明确不能统一（适配层非目标）
工具链与 SDK 版本、签名/公证/上架、分发形态、内嵌 Node 运行时——由各平台流程解决，适配层不为其设计抽象。

## 5. 迁移路线图

### 5.1 8 处门禁 → 目标映射
| # | 现门禁 | 位置 | 目标 |
|---|---|---|---|
| 1 | 书源 webJs 装配 | `app_runtime.dart:283-289` | 读 `caps.sourceWebView`（`isSupported` 退为实现自检） |
| 2 | 人机验证白名单 | `inappwebview_source_browser_await_host.dart:138-147,474-476` | 删白名单，构造注入 `caps.browserAwait` |
| 3 | AI 助手入口 | `ai_assistant_tab.dart:52-57` | 读 `caps.aiAssistantWebView` |
| 4 | AI WebView 渲染层 | `ai_assistant_web_view.dart:45-50,109-111` | 同 3；实现选择保留 `switch(PlatformId)` |
| 5 | 外部登录页 | `source_login_link.dart:13-16` | 读 `caps.sourceLoginExternal` |
| 6 | 系统代理 | `system_proxy_provider.dart:105-132` | 去 `isAndroid` 布尔，改读取器策略；区分不支持/未配置 |
| 7 | 内嵌运行时装配+文案 | `app_runtime.dart:42,351-395`、`agent_integration_controller.dart:1175,1262,1266,1411-1418` | 读 `caps.embeddedAgentRuntime`；文案移出业务层（诊断码映射） |
| 8 | 更新平台映射 | `app_update_models.dart:33-72,91-97` | 保留领域枚举，加 `fromPlatformId` 桥接 |

### 5.2 阶段
- **Phase 0（本轮，先行）**：本设计文档定稿并评审；不写业务代码。
- **Phase 1a（本轮 P0，零行为变化重构）**：新增 `platform_id.dart`、`platform_capabilities.dart`、`platform_diagnostic.dart` + 单测；8 处门禁改读矩阵；`SystemProxyProvider` 去 `isAndroid` 改读取器抽象（Android 行为不变）；过时文案改由诊断码驱动。验收：`flutter analyze --no-pub` 0 issue；全量 `flutter test --no-pub` 0 失败且通过数不低于改动前实测基线（新增用例使其增加、skipped 不增加）；grep 平台判定白名单（`lib/` 下 `Platform.is|defaultTargetPlatform` 仅剩 `_detectPlatform`/`_isX64Process`/路径语义等白名单，不新增）；`docs/platform-matrix.md` 同步。
- **Phase 1b（本轮 P0，新能力）**：三端系统代理读取器（Windows `reg query`、macOS `scutil --proxy`、Linux env+gsettings）+ factory + 装配；矩阵 `systemProxyRead` 的 Windows/macOS/Linux 扩为 available；fixture 单测；Windows/macOS 运行标「待验证」，Linux env 路径可测（gsettings 视环境）。
- **Phase 2（后续 P0/P1，需排期）**：桌面外部/内嵌登录页（复用 `InAppWebView` 弹窗 + `CookieManager` 回写，3–4 人天；或外部浏览器+回环 3–5 人天，适用面窄）；Linux WebView（`webview_cef` 0.7.0，4–5 人天；或维持占位）；webJs Windows/macOS（先做隔离能力探针；复用插件 4–7 人天或自写平台通道 8–15 人天）；AI Linux 占位补齐；内嵌 dsh 扩 macOS/Linux（待评估）；窗口记忆/托盘/开机自启/全局快捷键（P1 桌面体验）。
- **Phase 3（鸿蒙实装，需工具链+真机，另开分支/需求）**：工具链 → Flutter-OH 3.50.0+ohos-1.4.3 → `ohos/` 工程已随 main 入库（34 文件，无需重新生成；缺 `GeneratedPluginRegistrant.ets`，需 Flutter-OH `flutter pub get` 生成）→ 依赖覆盖（path_provider/webview_flutter/inappwebview/file_picker）→ 平台守卫（`PlatformId.ohos` + 能力矩阵 ohos 行）→ 对齐 `compatibleSdkVersion`（现 5.0.5(17)）到 3.50 线最低 API 26 与 `AppScope/app.json5` versionName/versionCode（`module.json5` 已声明 `deviceTypes: ["phone","tablet","2in1"]`）→ HAP 构建（`--no-codesign`/签名）→ 真机验收 → CI `build-harmony` 启用（替换注释占位，且改 `scripts/ci_changed_targets.py` 与契约测试）→ 上架/更新（若上架则 `updateManager`）→ 文档。估算：unsigned HAP 出包 2–4 人天；可安装+真机主流程 6–12 人天；上架 10–18 人天（不含备案/审核）。
- **Phase 4（P2 通用缺失，排期后）**：TTS/朗读、后台播放+通知、音视频/听书、手机端屏幕常亮/振动/分享/深链/剪贴板/小组件、桌面多窗口/托盘/滚轮/系统菜单等（见 `docs/platform-feature-gap.md` §5）。

### 5.3 验收口径（所有阶段）
- `flutter analyze --no-pub` → `No issues found!`；`flutter test --no-pub` → 0 失败（全量；新增测试使 passed 增加、skipped 不增加）；Python 契约测试 OK（改脚本/CI 时）；PR 前 `git diff origin/main...HEAD` 全量审查；平台结论标「已验证/部分验证/待验证」，未构建/未运行标「待验证」；平台状态同步 `docs/platform-matrix.md`；提交/PR/合并按授权（提交+开 PR 已获授权，合并前再确认；合并 main 会触发正式版发布，需递增版本号）。
- 并发纪律（本会话）：写作用域不重叠；仅 A1 与 F1 做 git 写；`flutter`/`dart pub` 用 `flock /tmp/legado-flutter.lock -c` 串行；全量测试只由验收批跑一份。

### 5.4 本会话 P0 实施分解（子任务清单、委派、依赖、并行策略、验证）
> 单包上限：≤3 诉求 / ≤2 模块域；每项一行。`@fixer=co-fixer`、`@oracle=co-oracle`、`@rule=co-rule-project`、`@explorer=co-explorer`。
> 已完成前置（不在本表）：A1 分支 `feat/platform-capability-p0` 自 `origin/main` `c69341e` 建立 + 需求文档 `docs/versions/platform-capability-p0/README.md`；H-probe 本机不可得 HAP 构建（无 java/CLT/docker/真机）；S0 设计已完成（本文档，待评审意见回填）。`origin/main` 已于 2027-01-01 同步至 `f87fd26`（含 `apps/reader/ohos/` 34 文件与 `AGENTS.md` 改动），现已至 `65d336f`（`1.0.29+30`）；PR 前仍需 `git fetch` 并确认与 `origin/main` 无新分歧。
| 批 | ID | 范围（文件粒度） | 诉求/域 | 委派 | 依赖 | 验证 |
|---|---|---|---|---|---|---|
| 1 | P1-1 | 新建 `lib/core/platform/platform_id.dart`、`platform_capabilities.dart`、`test/core/platform/platform_capabilities_test.dart`（`contracts/platform_diagnostic.dart` 可并入或单独） | 3/2 | @fixer | A1 | analyze + 定向 test |
| 1 | P1-2 | 新建 `lib/core/engine/system_proxy/system_proxy_types.dart`（`SystemProxyInfo` 与解析工具一次迁出）、`system_proxy_reader.dart`（`SystemProxyReader`/`SystemProxyReadResult`/`SystemProxyCommandRunner`/默认 runner/`NoopProxyReader`/`AndroidChannelProxyReader`），`system_proxy_provider.dart` 顶部 `export` 并删本地重复定义，对应测试 | 3/2 | @fixer | P1-1 | 定向 test |
| 1 | P1-3 | 鸿蒙文档事实更新：`docs/platform-matrix.md`、`docs/platform-feature-gap.md` 鸿蒙部分 | 2/2 | @fixer | A1 | 文档核对 |
| 1 | P1-4 | 鸿蒙脚本修正：`scripts/build.sh`、`scripts/build.ps1`、必要时 `scripts/test_*.py` | 2/2 | @fixer | A1 | Python 契约 |
| 2 | P1-5 | 新建 `lib/core/engine/system_proxy/windows_system_proxy_reader.dart` + 测试 | 2/1 | @fixer | P1-2 | fixture test |
| 2 | P1-6 | 新建 `lib/core/engine/system_proxy/macos_system_proxy_reader.dart` + 测试 | 2/1 | @fixer | P1-2 | fixture test |
| 2 | P1-7 | 新建 `lib/core/engine/system_proxy/linux_system_proxy_reader.dart` + 测试 | 2/1 | @fixer | P1-2 | fixture test |
| 2 | P1-8 | gates-webview：`inappwebview_source_browser_await_host.dart`（`forTarget(platform ?? defaultTargetPlatform)`，保留 `platform:` 测试参数）、`android_source_web_view.dart`（`forTarget(_targetPlatform ?? defaultTargetPlatform)`）改读 `caps`；含 `inappwebview_source_browser_await_host_test.dart:577-673` 的 `platform:`→`caps:` | 2/2 | @fixer | P1-1 | 定向 test |
| 2 | P1-9 | gates-ai-login：`ai_assistant_tab.dart`、`ai_assistant_web_view.dart`（含 `ai_assistant_web_view_test.dart:8-12` skip 判据）、`source_login_link.dart`（`forTarget(defaultTargetPlatform)` + `kIsWeb` 短路）、`app_update_models.dart`（`platformIdForCurrent()`）改读矩阵/桥接 | 3/2 | @fixer | P1-1 | 定向 test |
| 2 | P1-12 | `agent_integration_controller.dart`：能力门禁前置（先判 `caps.embeddedAgentRuntime.isAvailable` 再给文案）；「支持平台」文案由能力矩阵的可用平台集合生成（原 1175/1262/1266 硬编码删除） | 2/1 | @fixer | P1-1 | 定向 test/analyze |
| 3 | P1-10 | `system_proxy_provider.dart` 集成：构造签名 `SystemProxyProvider({SystemProxyReader? reader, DateTime Function()? now, Duration cacheTtl})`、新增 `read()`、`getProxy()` 兼容、factory `createSystemProxyReader(PlatformCapabilities)` 落在此处、保留 TTL/PAC/exclusion 语义；含 `system_proxy_test.dart`、`logging_source_http_client_diagnostics_test.dart:128` super、`dart_io_source_http_client_doh_test.dart:134` fake 改为覆写 `read` | 3/1 | @fixer | P1-1, P1-2, P1-5, P1-6, P1-7 | 定向 test |
| 4 | P1-11 | `app_runtime.dart` 唯一写入者：sourceWebView 门禁、browserAwaitHost 注入参数、内嵌 runtime 门禁改读矩阵（行为等价）；`app_runtime.dart:301` 与 `app_services.dart:252` 注入 `SystemProxyProvider(reader: createSystemProxyReader(capabilities))` | 3/2 | @fixer | P1-1, P1-10 | analyze |
| 4 | P1-13 | 消费侧诊断：`dart_io_source_http_client.dart`（`:334-360`）改调 `read()`、unsupported/planned/unconfigured 写 `platform_capability_*`；`logging_source_http_client.dart` 白名单 + metadata 尾部 `proxyStatus`；`logging_source_http_client_diagnostics_test.dart` proxyStatus 断言 | 3/2 | @fixer | P1-1, P1-10 | 定向 test |
| 5 | D1 | 文档回填：`docs/platform-matrix.md`、`docs/compat/legado-capability-matrix.md` 代理状态（写入者 A） | 2/2 | @fixer | Batch 4 完成 | 文档核对 |
| 5 | D2 | 文档回填：`docs/platform-feature-gap.md` P0-3 状态 + 需求文档阶段成果（写入者 B） | 2/2 | @fixer | Batch 4 完成 | 文档核对 |
| 5 | R1 | `@oracle` 只读审：能力矩阵 + 门禁等价性/YAGNI/回归风险 | 1/1 | @oracle | Batch 4 完成 | 审查意见 |
| 5 | R2 | `@oracle` 只读审：代理读取器/provider 边界、错误处理与消费侧诊断 | 1/1 | @oracle | Batch 4 完成 | 审查意见 |
| 5 | R3 | `@rule` 只读审：需求文档/索引/平台文档/PR 准备合规 | 1/1 | @rule | Batch 4 完成 | 规则核对意见 |
| 5 | V1 | 全量验收：`flutter analyze --no-pub` + `flutter test --no-pub`（`flock` 唯一全量执行） | 2/1 | @fixer | Batch 4 完成 | 退出码 0；failed 0；通过数不低于改动前基线，skipped 不增加 |
| 5 | V2 | `python3 -m unittest discover -s scripts -p 'test_*.py' -v` + `scripts/dsh` `test_mobile*.py` | 2/1 | @fixer | Batch 4 完成 | 全部 OK |
| 5 | V3 | `@explorer` 只读审计：`git diff origin/main...HEAD --stat`、旧门禁 grep、写作用域核对 | 1/1 | @explorer | Batch 4 完成 | 仅预期文件 |
| 6 | E1 | 按 R1/R2/R3/V3 发现修复（唯一写入者；`flock` 定向测试） | — | @fixer | V1..V3 | 修复后复验 |
| 6 | E2 | 复验：若 E1 有改动，重跑 analyze + 全量 test + 受影响 Python 测试 | 2/1 | @fixer | E1 | 最终数字 |
| 7 | F1 | 提交 + push + `gh pr create --base main`（Why + powered-by-dsh 徽章），`gh pr checks` 等 CI | 1/1 | @fixer | E2 | `gh pr view` OPEN；CI 全绿 |
| 7 | F2 | 合并/发布：**等用户确认**；确认后按流程递增 `1.0.29+30` → `1.0.30+31` 并同步发布文档 | — | @fixer（用户确认后） | F1 | 用户确认 |
- 并行策略：峰值 Batch 2/5 各 6–8 并发（Batch 2：P1-5/P1-6/P1-7/P1-8/P1-9/P1-12 六并发；Batch 5：D1/D2/R1/R2/R3/V1/V2/V3 八并发）；Batch 3 单任务、Batch 4 两并发（P1-11 与 P1-13 写文件不相交：`app_runtime.dart`/`app_services.dart` vs `dart_io_source_http_client.dart`/`logging_source_http_client.dart`）；有依赖必须等前批验收。Batch 5 全部依赖 Batch 4 完成；Batch 6/7 依次依赖上一批。
- 后续 Phase 2/3 的子任务拆分在每阶段启动前按同一表格格式补齐（文件粒度、委派、依赖、并行批、验证）。

## 6. 风险与未决问题（需用户拍板）
1. **鸿蒙工具链与分支策略**：锁 Flutter-OH 3.50.0+ohos-1.4.3 + 最低运行 API 26；是否接受独立分支/双 SDK 管理；CLT 官方需华为账号（本轮本机 aarch64、无 java/CLT/docker，无法构建 HAP；`apps/reader/ohos/` 工程已随 main 入库，工具链/真机仍缺）；社区镜像/SDK 来源是否接受；`ohos/` 工程的 `compatibleSdkVersion` 5.0.5(17) 与 `AppScope/app.json5` versionName 1.0.0 待对齐（待验证）。
2. **是否上云 AGC**：上架需签名/备案/资质 + `updateManager` + 设备类型勾选；不上架只能侧载/内测，影响更新安装方式枚举与合规（内嵌 dsh 审核风险）。
3. **2in1 适配范围**：v1 建议「单窗口 + 响应式」，多窗口（Flutter-OH PC 多窗口实验性）列非目标。
4. **Linux WebView**：维持占位成本 0；`webview_cef` 4–5 人天 + CEF 体积/CI/许可（Apache-2.0）→ 建议 P1 再定。
5. **file_picker 13.4.1 鸿蒙适配不确定**：降级粘贴/示例导入或换 `file_selector`，待验证。
6. **系统代理实现取舍**：纯 Dart 进程解析（`reg query`/`scutil`/`gsettings`）vs 原生 WinHTTP/CFNetwork 通道；本轮选纯 Dart（可测、不增原生构建），Win/macOS 运行待验证；PAC 仍 DIRECT。
7. **债务**：`SystemProxyProvider` 是否搬出 `core/engine`（建议不搬）；`agent_integration_controller` 过时文案顺带由诊断码驱动。
8. **未验证项清单**：ohos 下 `Platform.operatingSystem`/设备形态识别；鸿蒙插件 fork 行为（WebView/Cookie/JS 桥）；`ohos/` 工程 `compatibleSdkVersion` 5.0.5(17) 与 3.50 线最低 API 26、`AppScope/app.json5` versionName 1.0.0 与 `pubspec.yaml` 1.0.29+30 的对齐；`GeneratedPluginRegistrant.ets` 需 Flutter-OH `flutter pub get` 生成；Windows `reg query` 编码/分协议/IPv6 实际输出；macOS `scutil --proxy` 键名与例外列表；Linux GNOME `gsettings` 键名与本机实测；社区镜像可信度。

## 附录 A 验证命令（在 `apps/reader` 下；项目配置命令见 `.project-standards.yml:9`）
| 检查 | 命令 | 期望 |
|---|---|---|
| 依赖就绪 | `dart pub get --offline --enforce-lockfile` | 退出码 0 |
| 项目配置验收 | `flutter analyze --no-pub && flutter test --no-pub`（`.project-standards.yml:9`） | 退出码 0 |
| 静态检查 | `flutter analyze --no-pub` | 退出码 0，`No issues found!` |
| 全量单测 | `flutter test --no-pub` | 退出码 0，failed 0，通过数不低于改动前实测基线（基线以本次验证记录为准），skipped 不增加 |
| 空白/冲突检查 | `git diff --check` | 无输出 |
| 能力矩阵测试 | `flutter test --no-pub test/core/platform/platform_capabilities_test.dart` | 全通过 |
| 代理读取测试 | `flutter test --no-pub test/core/engine/system_proxy/` 及 provider 相关测试 | 全通过（fixture 覆盖 ProxyEnable=0、分协议、ProxyOverride、scutil、gsettings、env） |
| Python 契约 | `python3 -m unittest discover -s scripts -p 'test_*.py' -v` | OK（退出码 0） |
| 手机伴侣契约 | `python3 -m unittest discover -s scripts/dsh -p 'test_mobile*.py' -v` | OK（退出码 0） |
| 范围 | `git diff origin/main...HEAD --stat` | 仅预期文件 |

## 附录 B 关联文档
[需求](../versions/platform-capability-p0/README.md)、[平台能力缺口](../platform-feature-gap.md)、[平台状态](../platform-matrix.md)、[兼容矩阵](../compat/legado-capability-matrix.md)、[架构](../architecture.md)、[AGENTS.md](../../AGENTS.md)（平台规则/验收口径/许可红线）、[THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md)、[许可规则](../licensing.md)。

## 附录 C 参考来源（检索日期 2026-12-29～2027-01-01）
- Flutter-OH `3.50.0+ohos-1.4.3` ReleaseNote 与 `docs/ohos-pc-development.md`（oh-flutter/flutter_flutter 仓库；Dart 3.14.0、API 26、Linux 宿主、PC 2in1）。
- 华为开发者文档：module.json5 `deviceTypes`（phone/tablet/2in1 等）、多设备工程部署与发布、AGC 设备类型配置 FAQ、应用审核指南 §3.13（禁止绕过应用市场自动更新）、AppGallery Kit `updateManager` FAQ、应用内版本更新 FAQ、CLT/流水线构建（Linux 宿主、JDK）。
- pub.dev：flutter_inappwebview 6.1.5、webview_flutter 4.14.1、webview_windows 0.4.0、url_launcher、path_provider、file_picker、native_proxy_resolver 等平台标签与限制（2027-01 读取）。
- 本机探测记录（b0-probe，2027-01-01）：aarch64 Ubuntu 24.04.5；无 java/docker/hvigorw/ohpm/hdc；Flutter-OH tag 可达；CLT 需华为账号（403）。2027-01-01 同步 `origin/main` `f87fd26` 后：`apps/reader/ohos/`（34 文件，提交 `fff3497`）已入库，本机工具链/真机仍缺。

## 实施进展（2027-01-01）

> 口径：以下均为**工作区已完成（未提交）**；Phase 1a/1b 已落盘，全量验收进行中，结果以 PR 记录为准。既有设计结论、§6 未决问题与「待验证」口径不变。

- Phase 1a：新增 `apps/reader/lib/core/platform/platform_id.dart`（`PlatformId`/`TargetFormFactor`）、`platform_capabilities.dart`（`CapabilityStatus`/`PlatformCapabilities`）、`apps/reader/lib/core/contracts/platform_diagnostic.dart`（`PlatformDiagnosticCode`）；新增测试 `apps/reader/test/core/platform/platform_id_test.dart`、`platform_capabilities_test.dart`。
- Phase 1b：新增 `apps/reader/lib/core/engine/system_proxy/`（`system_proxy_types.dart`、`system_proxy_reader.dart`、`windows_system_proxy_reader.dart`、`macos_system_proxy_reader.dart`、`linux_system_proxy_reader.dart`）；`system_proxy_provider.dart` 改为注入读取器并新增 `read()`/`createSystemProxyReader()`（TTL、PAC → DIRECT、排除列表与优先级语义不变）；8 处平台门禁改读能力矩阵（`app_runtime.dart`、`android_source_web_view.dart`、`inappwebview_source_browser_await_host.dart`、`ai_assistant_tab.dart`、`ai_assistant_web_view.dart`、`source_login_link.dart`、`app_update_models.dart`、`system_proxy_provider.dart`）；`app_runtime.dart`/`app_services.dart` 装配注入；消费侧 `dart_io_source_http_client.dart` 改调 `read()` 并写 `platform_capability_*` 诊断，`logging_source_http_client.dart` 诊断快照新增 `proxyStatus`（白名单 + metadata 尾部）；`agent_integration_controller.dart` 文案/判定改读能力矩阵；测试 `apps/reader/test/core/engine/system_proxy/`、`apps/reader/test/core/engine/dart_io_source_http_client_proxy_status_test.dart` 与门禁测试同步。
- 鸿蒙前置：`docs/platform-matrix.md`、`docs/platform-feature-gap.md`、`docs/versions/platform-capability-p0/README.md` 的鸿蒙事实更新；`scripts/build.sh`/`scripts/build.ps1` 的 harmony 产物路径修正为 `build/ohos/hap/`；工具链探测与 `apps/reader/ohos/` 工程事实记录（均为文档/脚本改动）。
- 验收状态：系统代理读取定向单测已通过（结果见 PR 验证记录）；运行待验证（fixture/注入），全量 `flutter analyze --no-pub`、`flutter test --no-pub`、Python 契约测试与范围核对进行中，结果以 PR 记录为准；Windows/macOS 运行与鸿蒙相关结论仍为「待验证」。
- 日志模块前置（2027-01-02）：`PlatformCapabilities` 新增三态能力位 `diagnosticsSave`（诊断包保存）——Android/iOS/Windows/Linux 记 `available`（`file_picker.saveFile` 代码支持，运行待验证）、macOS 记 `planned`（源码支持，当前 read-only entitlements 阻断写入）、HarmonyOS 与 `unknown` 记 `unavailable`（鸿蒙未适配，P0 禁用导出）；复用既有诊断码 `platform_capability_planned` / `platform_capability_unavailable`，未新增诊断码；fixture 快照与三态→诊断码映射断言见 `apps/reader/test/core/platform/platform_capabilities_test.dart`。
