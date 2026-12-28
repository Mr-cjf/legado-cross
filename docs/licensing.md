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
- **DSH 运行时获取机制**：Android 首次使用按内置锁清单与版本策略从官方 `https://registry.npmjs.org` 下载 `@deepseek-ai/dsh` 纯 JS 包及依赖到 App 私有目录，校验 npm `sha512` SRI，拒绝原生制品（`.so`/`.node`/`.dll`/`.exe` 等），不运行 npm 安装脚本，不调用 `npm`，包内许可证随包保留，主包与子包按官方版本独立升级。锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已存在（schemaVersion 1，基线主包 `0.3.0-rc.3`；`packages` 84 个依赖条目，另加主包共 85 个：83 个基线包 + 代理路径所需的 `undici@8.12.4`；已剔除 `node-addon-*` 原生包并保留 `@deepseek-ai/dsh-sdk-minimal`；条目不含 license 字段；每包另含官方依赖声明表共 418 条供升级核对，undici 三表均为空、总数与基线一致，口径见 `docs/evidence/wave-7/android-js-dependencies.md`，上游 dependency map 保留完整声明但不代表全部安装）。`undici@8.12.4` 取自 rc.3 基线 package-lock 的官方 npm 条目，许可为 MIT（包内顶层 `LICENSE`；另有 `lib/milo/LICENSE.md` ISC、`lib/web/fetch/LICENSE` MIT，无 NOTICE），`engines.node >=22.19.0` 由内置 Node 24.24.0 满足；启用代理时由 `@deepseek-ai/dsh-http-proxy` 安装 dispatcher 动态 `import`，缺少时该代理路径失败（未启用代理时是否触发以运行时路径为准）。`android-node-trimmed.md` 的 84 包（83 依赖+主包）与 `android-js-dependencies.md` 的 83 条为补入 undici 前的历史探针/基线口径，不代表当前锁规模；该锁**尚未经依赖审计验收**，APK 内锁资产由 `scripts/dsh/android_node/check_apk.py` 的 `check_lock` 核对（`LOCK_REQUIRED_RUNTIME_PACKAGES` 已要求 `@deepseek-ai/dsh-http-proxy` 与 `undici`）。
- **未完成与不保证事项**：锁清单已生成但完整传递依赖闭包与许可证审计由另行负责的依赖审计清单核实（检测状态见 `check_apk.py` 与 `docs/evidence/wave-7/android-npm-metadata.md`、`android-node-distribution.md`），**不得把 npm 所有包称为 MIT，也不得笼统保证合规**；Node 随包 LICENSE 中未检索到 GPL/LGPL/MPL 字样，但未逐组件法务确认；Android 首开编排与端到端构建/运行/测试尚未验证（相关测试未在本轮运行）。详见 `docs/evidence/wave-7/android-node-distribution.md`。

## 7. 内嵌 WebView 渲染与平台外部组件（WebView2 / 系统 WebView）
- **新增依赖许可**：`apps/reader/pubspec.yaml` 新增直接依赖 `webview_flutter` 4.14.1（BSD-3-Clause，Copyright 2013 The Flutter Authors）与 `webview_windows` 0.4.0（BSD-3-Clause，Copyright (c) 2021 Niklas Schulze），用于在 App 内嵌渲染 dsh 官方 Web UI；传递依赖 `webview_flutter_android` 4.14.1、`webview_flutter_wkwebview` 3.27.2、`webview_flutter_platform_interface` 2.15.1 同为 BSD-3-Clause。均为宽松许可，**未引入 GPL/AGPL/LGPL/MPL 类著佐权组件**（上一节 Linux 的 MPL-2.0 `dbus` 条目不受影响）。登记明细见 `THIRD_PARTY_NOTICES.md`「内嵌 dsh Web UI 的 WebView 渲染依赖」。
- **平台外部组件（不随包分发）**：Windows 端 `webview_windows` 依赖系统中已安装的 **Microsoft Edge WebView2 Runtime**（Microsoft 专有许可，非开源许可；Windows 10 1809+，需在初始化前以 `getWebViewVersion()` 检测，缺失时引导用户从 Microsoft 官方页面自行安装）；Android 端（`webview_flutter_android` 依赖随 APK 编译，当前入口层阻止启动内置 Web 宿主）使用系统 WebView，iOS/macOS 端使用系统 `WKWebView`，均由操作系统与系统更新提供。三者**均不随本仓库或安装包分发，本项目不打包、不镜像、不重分发**，因此不承担其再分发声明义务；用户机上该组件的许可与更新由操作系统/微软负责。
- **随产物编译的间接组件**：Android 侧 `webview_flutter_android` 4.14.1 经 Gradle 编译进 APK 的 `androidx.annotation:annotation:1.10.0`、`androidx.webkit:webkit:1.15.0` 为 Apache-2.0（AndroidX，未单独归档 NOTICE 文本，与第 6 节及 `androidx.core:core` 条目同口径）；Windows 侧构建期经 NuGet 拉取的 `Microsoft.Web.WebView2` 1.0.1210.39 与 `Microsoft.Windows.ImplementationLibrary` 1.0.220914.1（WIL，MIT）不随本仓库源码分发。上述均**未逐条法务核对，不构成合规保证**。
- **既有缺口（非本次修复）**：`js_interpreter`（`^0.0.5`，`apps/reader/pubspec.yaml`）长期为直接依赖但**未在 `THIRD_PARTY_NOTICES.md` 登记**，属既有登记缺口，未在本次变更中补登。
