# 多端功能对比与缺口清单

> 基线：main `cba3958`（`1.0.25+26` ），整理日期 2027-01-01。供后续「缺少功能补齐」会话使用。

## 1. 各端现状概览

| 端 | 定位 / 现状 |
| --- | --- |
| Android | 功能最全。支持书源 `webJs` 渲染、系统代理读取、书源外部登录页、单 APK 内嵌 dsh 运行时、APK 自更新；大书源导入已真机实测；验证以模拟器为主。 |
| iOS | 基础功能 + 人机验证 WebView + AI 内嵌 WebView；无 `webJs` / 系统代理 / 外部登录页 / 内嵌 dsh 运行时；无应用内更新安装（仅打开 Release 页）；正式版 `vX.Y.Z` tag 不作为 iOS 更新入口。 |
| Windows x64 | 桌面端最全：内嵌 dsh 运行时（仅 Win x64）、WebView2 内嵌 AI 助手、人机验证 WebView、解包替换式自更新；无 `webJs` / 系统代理 / 外部登录页。 |
| macOS | 人机验证 WebView + AI 内嵌 WebView 可用；无内嵌 dsh 运行时、无 `webJs` / 系统代理 / 外部登录页；自更新为解包替换式；发布包 unsigned 不随正式版自动发布（缺签名公证凭据）。 |
| Linux | 人机验证 WebView 不支持（固定文案降级）；AI 内嵌 WebView 为占位；无内嵌 dsh 运行时、`webJs`、系统代理、外部登录页；自更新为解包替换式；文件选择/存储插件注册表待核实。 |
| HarmonyOS | 仅构建脚本占位，无 `ohos/` 工程与工具链 → 暂不可行。 |

## 2. 核心功能（全平台一致，无需对端补齐）

书架/侧栏、文字阅读器（分页+滚动+进度+TOC+样式）、图文/漫画阅读（旋转缩放）、书源管理/编辑/校验/导入导出、搜书、发现、设置、主题配色、字体排版、书签、章节缓存、JS 引擎（worker isolate）、MCP 1236 与调试 WS 1235（回环+token）、剪贴板写入、文件选择、键盘快捷键（通用键盘事件）、系统返回键/PopScope。存储统一为 `path_provider` 应用支持目录下的 `agent_store/sources.v1.json`。

## 3. 平台差异能力对比

| 能力 | Android | iOS | Windows | macOS | Linux | 代码入口 |
| --- | --- | --- | --- | --- | --- | --- |
| 书源 `webJs` 网页渲染 | ✅ | ❌ | ❌ | ❌ | ❌ | `app_runtime.dart:280-289`、`android_source_web_view.dart:60` |
| 人机验证 WebView | ✅ | ✅ | ✅ | ✅ | ❌ 固定文案降级 | `inappwebview_source_browser_await_host.dart:138-147` |
| 系统代理读取 | ✅ | ❌ | ❌ | ❌ | ❌ | `system_proxy_provider.dart:105-132` |
| 书源外部登录页 | ✅ | ❌ | ❌ | ❌ | ❌ | `source_login_link.dart:13-30` |
| 内嵌 dsh Agent 运行时 | ✅ APK 内嵌 node | ❌ | ✅ 仅 Win x64 | ❌ | ❌ | `app_runtime.dart:351-395`、`runtime-manifest.json` |
| AI 助手内嵌 WebView | ✅ | ✅ | ✅ WebView2 | ✅ | ❌ 占位 | `ai_assistant_tab.dart:52-57`、`ai_assistant_web_view.dart:45-50,109-111` |
| 应用内更新 | ✅ APK 安装 | ❌ 仅打开发布页 | ✅ 解包替换 | ✅ 解包替换 | ✅ 解包替换 | `app_update_models.dart:54-59`、`app_update_service.dart:35-101` |
| 桌面键盘快捷键/右键菜单 | ◐ 外设键盘可用 | ◐ | ✅ | ✅ | ✅ | `reader_page.dart:1232-1302`、`book_sources_page.dart:1250-1252` |
| 宽屏常驻侧栏 | 宽度断点 ≥1200（非平台判断） | 同 | 同 | 同 | 同 | `reader_page.dart:1306` |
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
- 无 `webJs` 渲染、无系统代理、无书源外部登录页。
- 无窗口管理/托盘/全局快捷键（全端都无）；Windows 真机/净环境验收未完成。

### macOS
- 无内嵌 dsh 运行时；无 `webJs` 渲染、无系统代理、无外部登录页。
- 发布包 unsigned（缺 Developer ID 签名/公证凭据）→ 不随正式版自动发布。
- 实机验收待完成。

### Linux
- 人机验证 WebView 直接降级失败（`当前平台暂不支持自动人机验证`）；AI 助手内嵌 WebView 为占位。
- 无 `webJs`、无系统代理、无外部登录页、无内嵌 dsh 运行时。
- 文件选择/存储插件（`file_picker_linux`/`path_provider_linux`）在生成注册表中未见，需 `flutter pub get` 后核实。

### HarmonyOS
- 暂不可行：仅 `scripts/build.*` 有 harmony 目标，无 `apps/reader/ohos/` 工程与工具链。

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
3. 桌面端系统代理读取（Windows WinHTTP/注册表、macOS `scutil --proxy`、Linux `http_proxy`）或手动代理设置。
4. `webJs` 渲染扩展到 Windows（WebView2）/macOS（webview_flutter），Linux 保持占位。

### P1（体验对齐）
5. AI 助手内嵌 WebView 的 Linux 占位补齐。
6. macOS/Linux 内嵌 dsh 运行时（补齐 runtime manifest / 安装器 / 更新后端）。
7. 桌面体验：窗口管理（尺寸记忆/全屏/最小化）、托盘/最小化到托盘、开机自启、全局快捷键。
8. 核实 Linux 插件注册表（`flutter pub get` 后确认 file_picker/path_provider 可用）。

### P2（全端新增功能，按产品需要）
9. TTS/朗读、后台播放与通知、听书/音视频媒体。
10. 手机端：屏幕常亮、振动、分享、文件关联/深链、剪贴板读取、快捷方式/小组件。
11. 桌面端：多窗口、托盘、鼠标滚轮专项、系统菜单。

## 7. 文档与配置不一致（顺带清单）

- README 下载区只列 Android APK / Windows ZIP（Linux tar.gz、macOS zip 未列入）。
- `docs/versions/dsh-web-ui/README.md`、`docs/versions/android-dsh-web-single-host/README.md` 仍写「Android 阻止内置 Web」；当前 `ai_assistant_tab.dart:52-57` 已支持 Android（文档待同步）。
- `main.dart:215-216` 注释称「仅 Android/Windows 有更新服务」；实际 macOS/Linux 也有（`app_update_service.dart:35-101`）。
- `pubspec.yaml:48` 注释与 `ai_assistant_tab.dart:54` 不一致。
- `updates/preview.json` 首条仍为 `v1.0.23`，未随 1.0.24/1.0.25 同步。
- `docs/platform-matrix.md` 中 iOS/macOS/Linux 多数「待验证」；HarmonyOS 暂不可行。

## 8. 关键代码入口与验证

- 能力判定：`AppUpdatePlatformCapabilities`（`app_update_models.dart`）；`AppRuntimePlatform`/`_detectPlatform`（`app_runtime.dart:42,486-492`）；`AndroidSourceWebView.isSupported`；`isInAppWebViewSupportedPlatform()`；`AiAssistantTab._supportsEmbeddedWebView`；`SourceLoginLink._supported`；`SystemProxyProvider._isAndroid`。
- 无集中能力文件（无 `capabilities.dart`），平台能力散在各服务自述；可考虑集中为一个 `PlatformCapabilities`。
- 验证：`export PATH="/tmp/flutter-run/bin:$PATH"; cd apps/reader && flutter analyze --no-pub && flutter test --no-pub`；六端构建入口 `scripts/build.sh|ps1`（HarmonyOS 需 Flutter-OH SDK + DevEco）。
