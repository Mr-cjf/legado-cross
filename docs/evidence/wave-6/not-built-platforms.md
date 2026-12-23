# Wave 6 未构建平台静态核对记录（iOS / macOS / Linux / HarmonyOS）

- 日期：2026-12-23
- 环境：Windows 11（10.0.26200，x64）、Flutter 3.50.1、Dart 3.14.0
- 结论：本机（Windows）无 Xcode / macOS 构建环境、无 Linux 构建工具链、无鸿蒙 DevEco Studio / Command Line Tools，故 iOS / macOS / Linux / HarmonyOS **本轮未构建、未运行**。以下仅为**静态配置核对**结果，**不得视为已验证**，对应状态均为「待验证」或「暂不可行」。

## 1. 状态总表

| 平台 | 本轮状态 | 静态核对 | 后续验证所需环境 |
| --- | --- | --- | --- |
| iOS | **待验证**（静态核对项通过，未构建） | 见 2.1 | macOS + Xcode（含 CocoaPods） |
| macOS | **待验证**（静态核对项通过，未构建） | 见 2.2 | macOS + Xcode |
| Linux | **待验证**（静态核对项通过，未构建） | 见 2.3 | Linux 构建工具链（clang / cmake / ninja / GTK3 开发库）或 GitHub Actions runner |
| HarmonyOS | **暂不可行** | 见 2.4 | DevEco Studio + Command Line Tools（HarmonyOS SDK）+ Flutter-OH SDK + `apps/reader/ohos` 工程 |

> 依据 `AGENTS.md` 验收规则：未实际构建或运行的一律标「待验证」，禁止以推断代替验证；静态 XML / 路径核对通过不等于构建或运行已验证。

## 2. 静态核对明细

### 2.1 iOS

| 核对项 | 位置 / 方式 | 结果 |
| --- | --- | --- |
| 本地网络 ATS 例外 | `apps/reader/ios/Runner/Info.plist:29-32` | 新增 `NSAppTransportSecurity → NSAllowsLocalNetworking=true`；XML 解析通过，键计数 `NSAppTransportSecurity` 1/1、`NSAllowsLocalNetworking` 1/1，无重复键 |
| Bundle ID | `apps/reader/ios/Runner.xcodeproj/project.pbxproj:386`（`.RunnerTests` 为 `:402,419,434`） | `dev.example.legadoCross` 未改（占位 org，发布前替换） |
| 部署目标 | `apps/reader/ios/Runner.xcodeproj/project.pbxproj:363,490` | `IPHONEOS_DEPLOYMENT_TARGET = 15.0` 未改 |

- 用途：允许 App 访问本地回环地址（`http://127.0.0.1:<port>`）上的本地服务 / 调试端点，同时不放开任意明文网络访问。
- **待验证**：需在 macOS + Xcode 下执行 `flutter build ios --no-codesign`（或 `flutter run` 到模拟器/真机）确认编译、签名配置与运行时本地网络访问行为。本次未执行任何 iOS 构建或运行。

### 2.2 macOS

| 核对项 | 位置 | 结果 |
| --- | --- | --- |
| Release 权限 | `apps/reader/macos/Runner/Release.entitlements` | 保留 `com.apple.security.app-sandbox`，新增 `com.apple.security.network.client=true`、`com.apple.security.network.server=true`；XML 解析通过，各键计数 1 |
| Debug / Profile 权限 | `apps/reader/macos/Runner/DebugProfile.entitlements` | 保留 `app-sandbox`、`allow-jit`、`network.server`，补 `com.apple.security.network.client=true`；XML 解析通过，各键计数 1 |

- **权限评估提示**：`com.apple.security.network.server`（允许沙盒应用接受入站连接）属于较宽权限，发布前可评估是否仅在 Debug / Profile 保留，Release 按需最小化。
- **待验证**：需在 macOS + Xcode 下执行 `flutter build macos`（debug / release）并运行 App，确认沙盒环境下回环服务监听与客户端连接正常。本次未执行任何 macOS 构建或运行。

### 2.3 Linux

| 核对项 | 位置 | 结果 |
| --- | --- | --- |
| 二进制名 | `apps/reader/linux/CMakeLists.txt:7` | `BINARY_NAME "legado_cross"` 未改 |
| 应用 ID | `apps/reader/linux/CMakeLists.txt:10` | `APPLICATION_ID "dev.example.legado_cross"` 未改 |
| CI 产物路径 | `.github/workflows/ci.yml:90` | `path: apps/reader/build/linux/x64/debug/bundle/`；对照 Flutter 3.50.1 工具链源码 `flutter_tools/lib/src/linux/build_linux.dart:84-87,109` 与 `flutter_tools/lib/src/build_info.dart:971-979`，debug 构建产出 `build/linux/x64/debug/bundle/`，与 `ci.yml:90` 一致（`ci.yml` 未改） |
| CI 定义语法 | `.github/workflows/ci.yml` | YAML `yaml.safe_load` 解析通过 |

- **待验证**：远程 GitHub Actions 未运行（仓库未建远端、未 push）；本机无 Linux 工具链，未执行 `flutter build linux`。需在 Linux 环境或 CI runner 上执行实构建与运行验证。

### 2.4 HarmonyOS

- 本轮**无新增改动**。
- 暂不可行原因：本机缺 DevEco Studio / Command Line Tools（含 HarmonyOS SDK、`hvigorw`/`ohpm`/`hdc`/`DEVECO_SDK_HOME`），且仓库当前无 `apps/reader/ohos` 工程。
- 版本兼容问题（Flutter-OH 需 `FLUTTER_OHOS_SDK`，且与本项目 Flutter 3.50.1 / Dart `^3.14.0` 存在版本差距）已记录在 `docs/platform-matrix.md` 的「HarmonyOS 构建可行性」章节，本轮不重复展开。

## 3. 结论

- iOS / macOS / Linux：**静态核对项通过，未构建、未运行 → 状态待验证**；其中 iOS / macOS 的 plist / entitlements 修改为可验证的配置改动，但本地网络行为需在 macOS 实机编译运行后确认。
- HarmonyOS：**暂不可行**（环境与工程缺失，无新增改动）。
- 后续获得对应环境后，应补充各平台的构建命令、退出码、耗时、产物路径与启动证据，并同步更新 `docs/platform-matrix.md`。