# 许可与合规

## 1. 自有代码许可
- 本项目自有代码默认采用 **MIT** 许可（见根目录 `LICENSE`）。
- 版权行占位：`Copyright (c) 2026 legado-cross contributors`。

## 2. 净室实现规则
本项目是 **独立项目、非官方**，与上游 Legado 项目不存在隶属或背书关系。为规避版权与许可风险，必须遵守：

1. **禁止复制上游代码**：不得复制、翻译、改写 Legado 的 Kotlin/Java 源码（包括函数体、类结构、注释）。
2. **禁止复制界面资源**：不得复用上游的图标、图片、字体、布局文件、字符串资源等。
3. **只以公开格式为输入**：书源兼容性以公开的 Legado 书源 JSON 格式规范为输入，通过独立设计的数据模型与规则求值器实现。
4. **独立设计**：模块划分、数据结构、命名、实现细节由本项目自行设计；如需参考上游行为，仅参考可观察的外部行为（如"某书源能搜到结果"），不参考实现代码。
5. **记录来源**：任何外部素材（图标、字体、示例书源）必须记录来源与许可，放入 `THIRD_PARTY_NOTICES.md` 或对应资源目录。

## 3. 禁止引入的许可
- 不得引入 **GPL / AGPL / LGPL 等强著佐权** 代码到本项目源码中（除非走第 4 节流程）。
- 依赖引入前需检查其许可证并记录到 `THIRD_PARTY_NOTICES.md`。

## 4. 未来若需引入 GPL/AGPL 代码
原则上避免。若确有必要（例如某个必需组件仅有 GPL 实现），必须：
1. 先评估是否存在 MIT/BSD/Apache 替代方案；
2. 若仍要引入，须将相关代码隔离为独立可选组件/独立进程，并通过进程边界或动态链接调用；
3. 在 `THIRD_PARTY_NOTICES.md` 与 `docs/licensing.md` 中明确标注来源、许可证、隔离方式；
4. 由项目负责人审批，并评估对整体分发许可的影响（可能需调整整体许可声明）。

## 5. 素材来源
- Wave 1 阶段未引入任何第三方素材；Flutter 模板默认资源仅用于占位。
- 后续引入的图标/字体/图片须在此登记：名称、来源 URL、许可证。

## 6. Android 单 APK 内置 Node 与 DSH 运行时（Wave 7 起）
- **随 APK 分发的第三方二进制**：`digidem/nodejs-mobile` v24.24.0-0（Node.js 24.24.0 Android 发行包，sha256 `8d563b4b51c3308a5ae97553294c890725b0bd71d7a2d24a2ba77d74115dbbc7`）的 `libnode.so`、本项目用 NDK 编译的 CLI 入口 `liblegado_node.so`（自有代码，MIT），以及取自 Android NDK sysroot 的 `libc++_shared.so`（libnode 的 NEEDED 依赖）。
- **声明与放置**：Node.js 二进制再分发需保留上游版权声明、许可全文与第三方组件声明；上游 `LICENSE`（Node.js 主许可为 MIT 式，同时列出四十余个第三方组件，含 Apache-2.0 组件，**不能概括为全部 MIT**）与 NDK 的 `NOTICE`、`sysroot/NOTICE` 由构建脚本放入 APK 的 `assets/embedded_node/`。App 内已在 Android 内嵌模式的 Agent 接入面板滚动区底部提供「组件来源与开源许可」入口（`apps/reader/lib/features/reader/presentation/agent_integration_panel.dart:478, 997-1036`；页面见 `dsh_licenses_page.dart`），经现有 `legado/embedded_node` 通道的 `licenseText` 方法按固定枚举读取上述三份文本（`MainActivity.kt:20-40`），离线可查看、不读取任意路径、不联网，原有 `nodePath` 行为不变；Windows 桌面内嵌运行时入口展示 PyPI 来源与官方项目/声明地址。该入口为代码层实现，未构建 APK 或在真机验证，不构成合规保证。Flutter SDK 沿用 BSD-3-Clause 条目，其 engine 第三方声明未逐项复核。
- **APK 含与不含内容**：APK 随附原生 Node 运行时（`libnode.so`、`liblegado_node.so`、`libc++_shared.so`）；不含 `@deepseek-ai/dsh` JS 包（由用户启用内嵌模式后从官方 npm 下载），也不含 Ubuntu rootfs、PRoot、Termux、proot-distro 等；旧伴侣路径（用户自装 Termux + proot-distro Ubuntu）与内置 PRoot 实验仅作历史记录，不构成官方 Android 支持。Windows 事实不变（`deepseek-harness-runtime-bin` 0.3.0rc2 仍首次使用时从官方 PyPI 下载，不随包分发）。
- **DSH 运行时获取机制**：Android 首次使用按内置锁清单与版本策略从官方 `https://registry.npmjs.org` 下载 `@deepseek-ai/dsh@0.3.0-rc.3` 及纯 JS 依赖到 App 私有目录；受控安装范围从 SDK 扩充至官方网页资源、前端及相应 JS 模块（`@deepseek-ai/dsh-web`、`@deepseek-ai/dsh-web-app`、`@deepseek-ai/dsh-web-frontend` 等）。闭包白名单与预期规模以生成器 `scripts/dsh/android_js/closure.mjs`（`SELECTED_PACKAGES` / `EXPECTED_SELECTED_PACKAGES`）为准；`apps/reader/assets/dsh/android-dsh-lock.json` 已按 Web 闭包生成（schemaVersion 1，`packages` 468 个包，另加主包共 469 个；`@deepseek-ai/dsh*` 298 个均为 0.3.0-rc.3；依赖解包 253,206,412 B，主包以 `baseline` 独立记录、不在 `packages` 内，其 `unpackedBytes` 10,885,572 B 另计），逐包版本、tarball、SRI 与依赖声明以该锁为准。校验 npm `sha512` SRI，拒绝原生制品（`.so`/`.node`/`.dll`/`.exe` 等；原生排除项为 `@deepseek-ai/node-addon-system`、`node-addon-native-custom-loader`、`node-addon-require-builtin`，均不在闭包与锁内），不运行 npm 安装脚本、不调用 `npm`；各包 LICENSE / NOTICE 随解包原样保留在 App 私有目录 payload 的 `node_modules/<包名>/` 下，主包与子包按官方版本独立升级；上游完整 dependency map 不代表全部安装。旧 SDK 的依赖条目、声明与许可计数均为历史口径，不适用于扩充后的 Web 闭包；APK 锁资产的技术核验见 `scripts/dsh/android_node/check_apk.py` 的 `check_lock`，不等于依赖法律审查验收。
- **新增组合许可核对**：Web 闭包白名单中的 `@mixmark-io/domino`（锁内固定为 2.3.0），按实际 `package.json` 与 `LICENSE` 为 **(BSD-2-Clause AND MIT)，两项同时适用、均须遵守，不可任选其一**。锁 `apps/reader/assets/dsh/android-dsh-lock.json` 已列出该包（`@mixmark-io/domino@2.3.0`）；其不随 APK 分发，但用户启用内嵌模式后会随受控安装下载到 App 私有目录 payload 的 `node_modules/@mixmark-io/domino/`，须一并履行两项许可：保留 `Copyright (c) 2011 The Mozilla Foundation. All rights reserved.` 与 `Copyright (c) 2010-2026 Google LLC. https://angular.dev/license`；BSD-2-Clause 要求源码再分发保留版权、条件与免责声明，二进制再分发在随附文档或其他材料中重现；MIT 要求所有副本或实质部分包含版权与许可声明。两段许可全文及免责声明均存于同一原文 `node_modules/@mixmark-io/domino/LICENSE`（解包后随包保留、不删改），登记见 `THIRD_PARTY_NOTICES.md`；App 内「组件来源与开源许可」页面只按固定枚举读取 `assets/embedded_node/` 的三份文本，不含该文件。生成器仅放行精确表达式，不可推定任意组合许可均可接受；该白名单通过属技术校验，不构成法律审查结论。
- **未完成与不保证事项**：锁清单已生成但完整传递依赖闭包与许可证审计由另行负责的依赖审计清单核实（检测状态见 `check_apk.py` 与 `docs/evidence/wave-7/android-npm-metadata.md`、`android-node-distribution.md`），**不得把 npm 所有包称为 MIT，也不得笼统保证合规**；Node 随包 LICENSE 中未检索到 GPL/LGPL/MPL 字样，但未逐组件法务确认；Android 首开编排与端到端构建/运行/测试尚未验证（相关测试未在本轮运行）。详见 `docs/evidence/wave-7/android-node-distribution.md`。

## 7. 内嵌 WebView 渲染与平台外部组件（WebView2 / 系统 WebView）
- **新增依赖许可**：`apps/reader/pubspec.yaml` 新增直接依赖 `webview_flutter` 4.14.1（BSD-3-Clause，Copyright 2013 The Flutter Authors）与 `webview_windows` 0.4.0（BSD-3-Clause，Copyright (c) 2021 Niklas Schulze），用于在 App 内嵌渲染 dsh 官方 Web UI；传递依赖 `webview_flutter_android` 4.14.1、`webview_flutter_wkwebview` 3.27.2、`webview_flutter_platform_interface` 2.15.1 同为 BSD-3-Clause。均为宽松许可，**未引入 GPL/AGPL/LGPL/MPL 类著佐权组件**（上一节 Linux 的 MPL-2.0 `dbus` 条目不受影响）。登记明细见 `THIRD_PARTY_NOTICES.md`「内嵌 dsh Web UI 的 WebView 渲染依赖」。
- **平台外部组件（不随包分发）**：Windows 端 `webview_windows` 依赖系统中已安装的 **Microsoft Edge WebView2 Runtime**（Microsoft 专有许可，非开源许可；Windows 10 1809+，需在初始化前以 `getWebViewVersion()` 检测，缺失时引导用户从 Microsoft 官方页面自行安装）；Android 端（`webview_flutter_android` 依赖随 APK 编译）使用系统 WebView，iOS/macOS 端使用系统 `WKWebView`，均由操作系统与系统更新提供。三者**均不随本仓库或安装包分发，本项目不打包、不镜像、不重分发**，因此不承担其再分发声明义务；用户机上该组件的许可与更新由操作系统/微软负责。Android Web 应用及前端 JS 模块另按第 6 节受控安装，不属于系统 WebView。
- **随产物编译的间接组件**：Android 侧 `webview_flutter_android` 4.14.1 经 Gradle 编译进 APK 的 `androidx.annotation:annotation:1.10.0`、`androidx.webkit:webkit:1.15.0` 为 Apache-2.0（AndroidX，未单独归档 NOTICE 文本，与第 6 节及 `androidx.core:core` 条目同口径）；Windows 侧构建期经 NuGet 拉取的 `Microsoft.Web.WebView2` 1.0.1210.39 与 `Microsoft.Windows.ImplementationLibrary` 1.0.220914.1（WIL，MIT）不随本仓库源码分发。上述均**未逐条法务核对，不构成合规保证**。
- **既有登记缺口已补齐（2027-01-02，分支 `fix/explore-11`）**：`js_interpreter`（`^0.0.5`，`apps/reader/pubspec.yaml:47`）长期为直接依赖但未在 `THIRD_PARTY_NOTICES.md` 登记；本次把它 **vendored** 到 `apps/reader/third_party/js_interpreter`（上游 0.0.5 副本，`apps/reader/pubspec.yaml:67-71` 用 `dependency_overrides` 指向该路径）并修改 `lib/src/lexer/lexer.dart` 与 `lib/src/parser/parser.dart` 使 `as` 可作普通标识符，许可为 MIT（`Copyright (c) 2026 Moustapha Kodjo Amadou`，MIT 允许修改且须保留版权与许可声明——`LICENSE` 原样保留在 vendored 目录内）；登记明细与本地修改声明见 `THIRD_PARTY_NOTICES.md`「书源引擎 JS 运行时依赖」。

## 8. 统一书源验证 WebView 依赖（flutter_inappwebview）
- **新增依赖许可**：`apps/reader/pubspec.yaml` 精确锁定直接依赖 `flutter_inappwebview` 6.1.5（**Apache-2.0**，`Copyright 2023 Lorenzo Pichilli`），用于统一 Android/iOS/macOS/Windows 的 Dart 书源验证宿主（内嵌 WebView + CookieManager）；pub 解析带入的传递依赖 `flutter_inappwebview_android` 1.1.3、`flutter_inappwebview_ios` 1.1.2、`flutter_inappwebview_macos` 1.1.2、`flutter_inappwebview_windows` 0.6.0、`flutter_inappwebview_web` 1.1.2、`flutter_inappwebview_platform_interface` 1.3.0+1、`flutter_inappwebview_internal_annotations` 1.3.0 同为 Apache-2.0（已逐个核对 pub cache 中各包 `LICENSE` 文件全文）。均为宽松许可，**未引入 GPL/AGPL/LGPL/MPL 类著佐权组件**。来源：pub.dev https://pub.dev/packages/flutter_inappwebview ，上游 https://github.com/pichillilorenzo/flutter_inappwebview 。登记明细见 `THIRD_PARTY_NOTICES.md`「统一 Dart 书源验证 WebView 依赖（flutter_inappwebview）」。
- **随产物编译的间接组件**：Android 侧 `flutter_inappwebview_android` 1.1.3 经 Gradle `implementation` 编译进 APK 的 `androidx.webkit:webkit:1.12.0`、`androidx.browser:browser:1.8.0`、`androidx.appcompat:appcompat:1.6.1`、`androidx.swiperefreshlayout:swiperefreshlayout:1.1.0` 为 Apache-2.0（AndroidX，未单独归档 NOTICE 文本）；Windows 侧构建期经 NuGet 拉取的 `Microsoft.Web.WebView2` 1.0.2792.45、`Microsoft.Windows.ImplementationLibrary` 1.0.231216.1（WIL，MIT）与 `nlohmann.json` 3.11.2（MIT）不随本仓库源码分发；iOS/macOS 侧 podspec 声明 CocoaPods 依赖 `OrderedSet ~>6.0.3`，本机无 CocoaPods 缓存、其许可未在本地核实。上述均**未逐条法务核对，不构成合规保证**。
- **平台外部组件（不随包分发）**：沿用第 7 节口径，Windows 端依赖系统已安装的 Microsoft Edge WebView2 Runtime（Microsoft 专有许可），Android 端使用系统 WebView、iOS/macOS 端使用系统 `WKWebView`，均由操作系统与系统更新提供，本项目不打包、不镜像、不重分发。
