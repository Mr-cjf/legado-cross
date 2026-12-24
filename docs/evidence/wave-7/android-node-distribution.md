# Wave 7 / Android 单 APK 内置 Node 与 DSH 分发核实

- 日期：2026-12-24
- 范围：只读核对当前工作区的 Android 内置 Node 构建脚本、Gradle 集成、DSH npm 获取/解包/启动相关代码与随附许可证文件；仅更新 `THIRD_PARTY_NOTICES.md`、`docs/licensing.md` 并新增本文件。
- 未执行：构建、APK 安装、Android 测试运行、联网访问 npm registry、修改其它文档或代码、git 提交。
- 性质：**机制与义务核实，不是法律意见，也不构成合规保证**。下文凡标"待核实"的项目均未验证。

## 0. 后续更新（2026-12-24，按当前代码核对）

> 本节记录初版之后的事实变化；下文 §1–§6 保留初版记录，其中"未核实/未生成"等表述如与本节冲突，以本节为准，历史结论仍作为当时记录保留。

- **App 内许可入口已实现**：Android 内嵌模式下，Agent 接入面板滚动区底部新增「组件来源与开源许可」入口（`apps/reader/lib/features/reader/presentation/agent_integration_panel.dart:478, 997-1036`；页面与入口卡片见 `apps/reader/lib/features/reader/presentation/dsh_licenses_page.dart`），仅由 `controller.embeddedAndroid` 决定可见（无需先安装 dsh）；Windows 桌面内嵌运行时（`runtimeUpdatesSupported && !mobileRuntime`）显示 PyPI 来源与官方项目/声明地址。Android 侧经现有 `legado/embedded_node` 通道新增 `licenseText` 方法，按固定枚举读取 `embedded_node/nodejs-mobile-LICENSE.txt`、`ndk-llvm-libcxx-NOTICE.txt`、`ndk-sysroot-NOTICE.txt` 三份全文（`MainActivity.kt:20-40`），不接受任意路径、不联网、离线可读；`nodePath` 行为不变。页面不调用 `LicenseRegistry`/`showLicensePage`，也不展示 dsh 包自身许可文本（仅给出官方 npm、官方项目与第三方声明 URL）。
- **锁清单已存在**：`apps/reader/assets/dsh/android-dsh-lock.json` 为 `schemaVersion=1`、`nodeVersion=24.24.0`、`baseline.version=0.3.0-rc.3`、`entry=lib/bin.js`、`packages` 84 个依赖条目（另加主包共 85 个：83 个基线包 + 代理路径补入的 `undici@8.12.4`；已剔除 `node-addon-*` 原生包并保留 `@deepseek-ai/dsh-sdk-minimal`）；每包字段含 `path`/`name`/`version`/`uri`/`integrity` 及官方 `dependencies`/`optionalDependencies`/`peerDependencies` 三张声明表（共 418 条升级依赖声明，**无 license 字段**；undici 三表均为空，总数与基线一致），上游 dependency map 仍保留完整声明，但不代表全部安装。锁原文尺寸、摘要、结构与核验口径见 `docs/evidence/wave-7/android-js-dependencies.md`（其未含 undici 的 83 条记录为补入前基线历史），补入前包集合与许可见 `docs/evidence/wave-7/android-node-trimmed.md`（83 依赖+主包=84 包为历史探针口径，非当前锁规模）；解析实现见 `apps/reader/lib/services/agent_host/android_dsh_lock.dart`。该锁**尚未经依赖审计验收**，不得写成"锁清单已验收"；APK 内锁资产由 `scripts/dsh/android_node/check_apk.py:444, 609` 的 `check_lock` 检测（`check_apk.py:86` 的 `LOCK_REQUIRED_RUNTIME_PACKAGES` 已要求 `@deepseek-ai/dsh-http-proxy` 与 `undici`）。初版与本目录 `android-single-app-smoke.md` 记录的"lock 缺失导致资产打包阻断"为当时历史事实，保留不改。
- **undici 补入（代理路径需要）**：据 Android 实测反馈（2026-12-24），启用代理时 `@deepseek-ai/dsh-http-proxy` 安装全局 dispatcher 会动态 `import("undici")`（包内 `lib/index.js` 的 `installGlobalProxy`、`createPolicyDispatcher`、`createRouteDispatcher` 均存在 `await import("undici")`），缺少 undici 时代理路径加载失败（未启用代理时是否触发以运行时路径为准）。故锁新增官方 npm 的 `undici@8.12.4`（`https://registry.npmjs.org/undici/-/undici-8.12.4.tgz`，`integrity` `sha512-8Mx+uNKKER2bA4AdtedkqRbwUCIJFr2nJckXRe5yrDqzePqwLP7VNcctN8/XdmDSbF7mS+jJKIszlL+vbam1VA==`），取自 rc.3 基线 package-lock。核实结果：元数据 `license=MIT`、`engines.node >=22.19.0`（内置 Node 24.24.0 满足）、无 `dependencies`/`optionalDependencies`/`peerDependencies`；包内顶层 `LICENSE`（1,090 B，MIT，Copyright (c) Matteo Collina and Undici contributors），另含 `lib/milo/LICENSE.md`（ISC，Paolo Insogna/NearForm and other contributors）与 `lib/web/fetch/LICENSE`（MIT，Ethan Arrowood），无 NOTICE，三份许可文本随包保留。新增后锁依赖条目 84（主包+84 共 85），三张声明表总数仍为 418 条（undici 贡献 0，口径指向 `android-js-dependencies.md`）；许可见 `THIRD_PARTY_NOTICES.md`。本轮仅更新文档，未重打包、未运行 Android 测试，仍不构成产品实测或合规保证。
- **首开编排类已存在**：`apps/reader/lib/services/agent_host/android_embedded_runtime_backend.dart`、`android_npm_dsh_packages.dart` 已存在，`apps/reader/lib/app/app_runtime.dart:258-260` 已实例化 `AndroidEmbeddedRuntimeBackend` 与 `AndroidNpmDshPackages`；初版 §3.5 "未检索到类定义"为当时记录。相关测试 `dsh_licenses_page_test.dart`、`android_dsh_lock_test.dart` 等文件存在，但**本轮未运行 Flutter 测试、未构建 APK、未上真机**，不构成验收证据。
- **不保证**：以上均为代码与文件事实，不表示已实测通过或已合规上架；依赖闭包与许可证审计仍由另行负责的依赖审计清单核实。

## 1. 结论摘要

| 事项 | 当前事实 | 状态 |
|---|---|---|
| APK 内 Node 运行时 | 改用官方 `digidem/nodejs-mobile` 发行包 `v24.24.0-0`（Node.js 24.24.0 Android 版），随 APK 分发 `libnode.so`、本项目编译的 CLI 入口 `liblegado_node.so` 与 NDK sysroot 的 `libc++_shared.so` | 构建脚本与 Gradle 集成已核对；APK 产物与真机运行**未验证** |
| 许可证随包位置 | 上游 Node.js LICENSE 与 NDK NOTICE 由构建脚本写入 APK assets 的 `embedded_node/`；App 内提供「组件来源与开源许可」入口离线读取三份文本（固定枚举，见 §0） | 写入逻辑与 App 入口代码已核对；APK 内实际文件清单与真机展示**未验证** |
| APK 不含内容 | 不含 DSH 包、Ubuntu rootfs、PRoot、Termux、proot-distro 等 | 依据构建脚本与 Gradle 配置核对；未见相关打包路径 |
| DSH 获取方式 | 首次使用按内置策略从 `https://registry.npmjs.org` 下载 `@deepseek-ai/dsh` 纯 JS 包及依赖到 App 私有目录，校验 SHA-512 SRI，不运行 npm 安装脚本 | 目录/归档/启动组件已核对；**首开编排端到端未核实**（见 §3.5） |
| npm lock | 内置锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已存在（schemaVersion 1、基线 `0.3.0-rc.3`、`packages` 84 个依赖条目、另加主包共 85 个、含代理路径所需的 `undici@8.12.4`、无 license 字段，见 §0）；仓库内未找到 `package-lock.json` | 锁存在但**未经依赖审计验收**；APK 内锁资产由 `check_apk.py` 的 `check_lock` 检测（已要求 `undici`）；完整依赖闭包与许可清单由另行负责的依赖审计清单核实 |
| Android 测试 | 存在 `android_dsh_catalog_test.dart`、`android_npm_archive_test.dart`、`android_node_launcher_test.dart`、`android_dsh_tree_test.dart`、`android_npm_archive_acceptance_tmp_test.dart`、`android_dsh_lock_test.dart`、`dsh_licenses_page_test.dart` 等测试文件 | 本轮**未运行**，不能写成已通过；Android 端到端仍待验证 |
| 旧路线 | 原 Android 伴侣路径（用户自装 Termux + proot-distro Ubuntu）与内置 PRoot 实验均仅作历史记录，未纳入本单 APK | 历史说明 |
| Windows 事实 | `deepseek-harness-runtime-bin 0.3.0rc2` 仍由 App 首次启用内嵌 dsh 时从官方 PyPI 下载，不随包分发 | 保持不变 |

## 2. 随 APK 分发的组件与声明义务

### 2.1 digidem/nodejs-mobile（Node.js 24.24.0）

- 来源：`https://github.com/digidem/nodejs-mobile/releases/download/v24.24.0-0/nodejs-mobile-android-24.24.0-0.zip`（`scripts/dsh/android_node/build_android_node.py:41-45`：`RELEASE_TAG="v24.24.0-0"`、`ZIP_SIZE=78653788`、`ZIP_SHA256="8d563b4b51c3308a5ae97553294c890725b0bd71d7a2d24a2ba77d74115dbbc7"`）。
- 构建脚本从 zip 提取各 ABI 的 `libnode.so` 与 `include/**/node.h`；默认请求 ABI 为 `arm64-v8a`、`x86_64`、`armeabi-v7a`，仅发行包实际包含的 ABI 才会进入构建（`build_android_node.py:47-48, 331-367, 458-480`）。
- 许可：随包 `scripts/dsh/android_node/licenses/nodejs-mobile-LICENSE.txt`（158,804 B、2,969 行）是 Node.js 官方 LICENSE 全文。开头为 Node.js contributors 与 Joyent 的两段 MIT 式许可，随后逐项列出四十余个第三方组件（含 Apache-2.0 的 `swc`、`OpenSSL`，以及 ICU、libuv、V8、zlib、nghttp2、undici、npm 等）。**不能把 Node 二进制概括为"全部 MIT"**。
- 该文本中未检索到 GPL/LGPL/MPL 字样；但这只是对随包文本的检索，未逐组件做最终法务确认（待核实）。

### 2.2 liblegado_node.so

- 本项目自有 CLI 入口（`CLI_SOURCE`，`build_android_node.py:70-77`，注释标 MIT）：仅 `#include <node.h>` 并 `return node::Start(argc, argv);`。
- 由 Android NDK clang++ 编译为 PIE，输出 `liblegado_node.so`，链接 `libnode.so` 与 `libc++_shared.so`（`-Wl,-rpath,$ORIGIN`，`build_android_node.py:403-431`）。
- 随 APK 放置于 `nativeLibraryDir`（Gradle `useLegacyPackaging = true`，`apps/reader/android/app/build.gradle.kts:80-95`），Android 侧由 `MainActivity.kt` 的 MethodChannel `legado/embedded_node` 返回 `nativeLibraryDir/liblegado_node.so`（可执行且为普通文件时）。

### 2.3 libc++_shared.so（Android NDK）

- 发行包只提供 `libnode.so`，其 `NEEDED` 为 `libc++_shared.so`；构建脚本从同版本 Android NDK sysroot 复制（`build_android_node.py:61-66, 370-380`），本机使用 NDK `28.2.13676358`（与 Flutter 默认一致）。
- 许可：libc++ 通常为 MIT / Apache-2.0 WITH LLVM-exception 双许可，具体以 NDK 附带的 NOTICE 为准（待法务逐项确认）。
- 构建脚本 `stage_licenses()` 会把 NDK 的 `toolchains/llvm/prebuilt/<host>/NOTICE` 与 `sysroot/NOTICE` 复制到打包 assets，命名为 `ndk-llvm-libcxx-NOTICE.txt`、`ndk-sysroot-NOTICE.txt`（`build_android_node.py:383-400`）。本机 NDK 下两份 NOTICE 均存在（130,424 B 与 494,921 B）。

### 2.4 许可证放置位置与声明义务

- 打包位置：Gradle 将 `build/generated/embeddedNode/assets` 作为 `assets` 源目录（`build.gradle.kts:12-14, 90-95`），构建脚本在其中生成 `embedded_node/`：
  - `nodejs-mobile-LICENSE.txt`
  - `ndk-llvm-libcxx-NOTICE.txt`
  - `ndk-sysroot-NOTICE.txt`
  - `manifest.json`（记录 release、zip sha256、NDK 版本、ABI、各文件大小/SHA-256 与许可证文件清单，`build_android_node.py:490-507`）
- 义务：APK 内再分发 Node.js 二进制与 libc++ 动态库，属于再分发第三方代码，需保留上游版权声明、许可全文与第三方声明；当前做法是把上游 LICENSE 与 NDK NOTICE 原样放入 APK assets。**App 内可访问入口已实现**（见 §0）：Android 内嵌模式的「组件来源与开源许可」页通过 `legado/embedded_node` 的 `licenseText` 固定枚举离线展示上述三份文本，不调用 `LicenseRegistry`/`showLicensePage`；dsh 包自身许可文本未离线展示（仅列官方 npm、项目与第三方声明 URL），Windows 入口仅显示 PyPI 与官方地址。该入口未构建 APK 或真机验证；各第三方组件声明形式与是否满足上游署名展示要求仍待法务/验收确认。
- Flutter SDK：`THIRD_PARTY_NOTICES.md` 既有条目为 Flutter SDK 3.50.1、BSD-3-Clause；本次未复核 Flutter engine/嵌入产物的第三方声明完整性（待核实），内置 Node 不改变该条目。

## 3. 首次使用时获取 DSH（npm）的机制

> 初版时未生成 npm lock；现锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已存在（`packages` 84 个依赖条目、另加主包共 85 个、含 `undici@8.12.4`、基线 `0.3.0-rc.3`、无 license 字段，见 §0），但**尚未经依赖审计验收**。以下为已落地组件所体现的机制，不代表完整依赖闭包已经审计或固定。

### 3.1 元数据与版本策略（`apps/reader/lib/services/agent_host/android_dsh_catalog.dart`）

- 包名 `@deepseek-ai/dsh`；仅允许 `https://registry.npmjs.org` 默认端口的官方路径（packument `/@deepseek-ai%2Fdsh`，tarball `/@deepseek-ai/dsh/-/dsh-<version>.tgz`），不跟随重定向，20 秒超时，响应上限 4 MiB，不携带凭据。
- 版本：仅接受规范 stable/rc 版本（`MAJOR.MINOR.PATCH` 或 `-rc.N`）；仅升不降；当前稳定版只跟稳定版，当前 rc 可跟更高 rc 或稳定版。
- 主包元数据校验：非 deprecated；`license` 必须为 `MIT`（仅顶层元数据字段，**不代表所有传递依赖均为 MIT**）；`type` 为 `module`；`bin` 恰为 `{"dsh": "lib/bin.js"}`；`exports` 映射符合策略；`engines.node` 必须被内置 Node `24.24.0` 满足；拒绝 `os`/`cpu` 平台限制与 `peerDependencies`；tarball URL 必须为官方地址；`dist.integrity` 必须为规范 `sha512-<base64>`（64 字节摘要，registry 不提供 SHA-256）。
- 依赖闭包：`@deepseek-ai/dsh-*` 内部包必须精确 pin 到主包版本；其它直接依赖必须在内置 `knownDependencyVersions` 策略表中且版本范围被该固定版本满足（`android_dsh_catalog.dart:617-626`：`js-yaml 4.3.2`、`commander 15.0.0`、`@deepseek-ai/cordis 4.2.1`、`@deepseek-ai/schemastery 3.20.1`、`node-addon-require-builtin 0.1.10`、`@deepseek-ai/cordis-plugin-timer 1.3.1`、`@deepseek-ai/cordis-plugin-loader 1.2.1`、`@deepseek-ai/cordis-plugin-include 1.2.1`）。`knownDependencyVersions` 是代码内置策略表，**不是 npm lock 文件**；现另有锁清单 `assets/dsh/android-dsh-lock.json`（`packages` 84 条目，含 path/name/version/uri/integrity 与每包官方依赖声明表共 418 条；上游 dependency map 保留完整声明，不代表安装这些包；结构见 `docs/evidence/wave-7/android-js-dependencies.md`），其传递依赖与许可仍需依赖审计清单核对与验收。
- 主包与子包按同一官方版本策略独立升级；策略拒绝向旧版本或降级切换。

### 3.2 下载与解包（`apps/reader/lib/services/agent_host/android_npm_archive.dart`）

- 仅接受 `https://registry.npmjs.org/<name>/-/<unscopedName>-<version>.tgz` 形式的官方 URL，拒绝重定向与其他主机。
- 流式下载并校验 npm `sha512` SRI；默认上限：下载 128 MiB、解包 256 MiB、20,000 个文件、单文件 64 MiB，并有总超时。
- 在独立 isolate 中解包 tar.gz：只接受 `package/` 前缀下的普通文件与目录；拒绝路径穿越、绝对路径、反斜杠/盘符/控制符、Windows 保留名、重复或大小写冲突路径、符号链接、硬链接、设备/FIFO 等非常规条目。
- 拒绝原生制品：`.so`（含 `.so.<版本>`）、`.node`、`.dll`、`.exe`、`.dylib`、`.a`、`.lib`、`.o`、`.obj`、`.pdb`、`.sym` 等，确保只安装纯 JS 包。
- **不执行任何 npm 安装脚本/生命周期脚本**，也不调用 `npm` 可执行文件；解包后核对 `package.json` 的 `name`/`version`，成功后原子 rename 到目标目录（App 私有目录）。
- 主包必需文件包含 `LICENSE`（`android_npm_dsh_packages.dart:46-50`），包内 LICENSE 文件随包保留在安装目录（是否所有传递包都实际携带 LICENSE、以及缺失时如何处理，**待核实**）。

### 3.3 运行入口（`apps/reader/lib/services/agent_host/android_node_launcher.dart`）

- 用 `nativeLibraryDir/liblegado_node.so` 直接启动已安装的 JS 入口，不经 shell（`spawnViaShell = false`）。
- 入口必须是 `AgentHostLayout.runtimesDirectory` 下的普通 `.js`/`.mjs`/`.cjs` 文件，解析符号链接后仍须位于该目录内。
- 子进程环境不继承父环境，只固定设置 `DSH_HOME`、遥测关闭开关、`HOME`、`TMPDIR`、`PATH=/system/bin`、`LD_LIBRARY_PATH=nativeLibraryDir`、`NO_PROXY=127.0.0.1,localhost,[::1]`，并仅从输入环境转发 `DEEPSEEK_API_KEY`、`DEEPSEEK_BASE_URL`、`HTTP_PROXY`、`HTTPS_PROXY`；自定义凭据类变量会被拒绝。

### 3.4 目录完整性指纹（`apps/reader/lib/services/agent_host/android_dsh_tree.dart`）

- `androidDshTreeHash` 计算安装目录树 SHA-256 指纹（域标签 `legado-cross/android-dsh-tree/v1\0`，上限 80,000 文件 / 512 MiB），拒绝符号链接与非常规条目；当前未检索到 lib 内其他文件引用它（可能由后续编排使用，待核实）。

### 3.5 首开编排与端到端状态（未核实）

- 初版核对时 `apps/reader/lib/app/app_runtime.dart:253-255` 在 Android 分支引用 `AndroidEmbeddedRuntimeBackend` 与 `AndroidNpmDshPackages` 而未见类定义（历史记录）。**现两个类已存在**：`apps/reader/lib/services/agent_host/android_embedded_runtime_backend.dart`、`apps/reader/lib/services/agent_host/android_npm_dsh_packages.dart`，`apps/reader/lib/app/app_runtime.dart:258-260` 已实例化。
- 但首次开启内嵌 dsh 时的完整下载→校验→安装→启动→升级流程**尚未核实为可运行**；本轮也未运行任何测试或构建，APK 产物与真机表现未验证。
- 已存在相关测试文件（`android_dsh_catalog_test.dart`、`android_npm_archive_test.dart`、`android_npm_archive_acceptance_tmp_test.dart`、`android_node_launcher_test.dart`、`android_dsh_tree_test.dart`、`android_dsh_lock_test.dart`、`dsh_licenses_page_test.dart`、`runtime_update_wiring_test.dart` 等），但**均未在本轮运行**，不能作为通过证据。

## 4. APK 不含内容与历史路线

- 本单 APK 随附原生 Node 运行时（§2 的 `libnode.so`、`liblegado_node.so`、`libc++_shared.so`），不包含 `@deepseek-ai/dsh` 包本身（由用户启用内嵌模式后从官方 npm 下载）、Ubuntu rootfs、PRoot、Termux、proot-distro 或 Windows runtime 二进制。
- 原 Android 内置 PRoot 实验与用户自装 Termux + proot-distro Ubuntu 的旧伴侣路径仅作为历史记录（见 `docs/evidence/wave-7/android-probe/report.md`、`docs/evidence/wave-7/distribution-review.md`、`docs/android-dsh.md`）；旧路线存在 GPL/商标/rootfs 分发问题且未采纳，App 不打包、不下载、不执行该伴侣二进制。
- Windows 事实不变：`deepseek-harness-runtime-bin 0.3.0rc2`（Windows x64）首次启用内嵌 dsh 时从官方 PyPI 下载并校验，不随包分发。

## 5. 待核实项

1. **npm lock 与完整闭包**：仓库内未找到 `package-lock.json`；内置锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已存在（schemaVersion 1、基线 `0.3.0-rc.3`、`packages` 84 个依赖条目、另加主包共 85 个、含代理路径所需的 `undici@8.12.4`、字段不含 license；已剔除 `node-addon-*` 原生包并保留 `dsh-sdk-minimal`；上游 dependency map 保留完整声明但不代表全部安装），但**尚未经依赖审计验收**；`knownDependencyVersions` 仅是策略表白名单。锁清单检测可指向 `scripts/dsh/android_node/check_apk.py`（`check_lock`，检测 APK 内 `assets/flutter_assets/assets/dsh/android-dsh-lock.json`；第 86 行 `LOCK_REQUIRED_RUNTIME_PACKAGES` 已要求 `@deepseek-ai/dsh-http-proxy` 与 `undici`）、`android_dsh_lock_test.dart`（本轮未运行）、`android-js-dependencies.md`（锁结构、每包依赖声明表共 418 条、规模与核验口径；undici 三表为空，总数与基线一致；其未含 undici 的 83 条记录为补入前基线历史）、`android-node-trimmed.md`（补入 undici 前的 Windows x64 临时探针口径：83 依赖+主包=84 包为 MIT 77、ISC 5、Apache-2.0 1 `jsbi`、BSD-3-Clause 1 `rrule`，属历史探针，非当前锁规模、非 Android 产品验收；补入 MIT 的 undici 后当前 85 包为 MIT 78、ISC 5、Apache-2.0 1、BSD-3-Clause 1，undici 包内另含 ISC 的 `lib/milo/LICENSE.md` 与 MIT 的 `lib/web/fetch/LICENSE`）与 `android-npm-metadata.md`（仅 rc.3→rc.4 临时 lock 元数据核对，非最终锁审计）。所有传递依赖的版本、许可证（是否存在 MPL/LGPL 等弱 copyleft 或其它非 MIT 许可）、包内 LICENSE 是否完整，需由另行负责的依赖审计清单逐项核实，不能笼统称"全部 MIT"，也不能写成"锁已验收"。
2. **Android 端到端验证**：未构建 APK、未在模拟器/真机安装启动、未运行 Android 相关测试；不得写成"已验证/测试通过"。`android-single-app-smoke.md` 记录的 lock 缺失阻断属历史事实，保留作记录。
3. **许可证在 App 内的可访问性**：Android 内嵌模式入口已实现（§0，固定枚举离线读取 Node LICENSE 与两份 NDK NOTICE 全文）；未构建/真机验证，dsh 包自身许可文本未离线展示，是否满足上游署名展示要求仍待核实。
4. **Node 第三方组件义务**：Node.js LICENSE 中各组件的声明/通知义务（Apache-2.0 NOTICE、其他组件条款）需逐项法务确认；本次仅确认随包文本存在且未检索到 GPL/LGPL/MPL 字样。
5. **digidem/nodejs-mobile fork 自身**：本次仅核对随包 Node.js LICENSE；fork 仓库自身 LICENSE、补丁与发行包元数据未另行核对。
6. **libc++ / Flutter SDK**：libc++ 许可以 NDK NOTICE 为准，Flutter SDK/engine 的第三方声明完整性未复核。
7. **应用商店与平台分发政策**：运行时从网络下载 JS 代码在 Google Play 等商店的动态代码政策下的合规性未评估。
8. **其它文档同步**：`README.md`、`docs/platform-matrix.md`、`docs/android-dsh.md`、`docs/roadmap.md`、`AGENTS.md` 等仍可能描述旧伴侣路径或 PRoot 状态；不在本任务允许修改范围，需由主任务统一同步。

## 6. 依据文件

- `scripts/dsh/android_node/build_android_node.py`（第 41-45、47-48、61-66、70-77、331-431、458-507 行）
- `scripts/dsh/android_node/licenses/nodejs-mobile-LICENSE.txt`
- `apps/reader/android/app/build.gradle.kts`（第 10-16、80-95、98-120 行）
- `apps/reader/android/app/src/main/kotlin/dev/example/legado_cross/MainActivity.kt`（第 20-40 行 `licenseText` 固定枚举）
- `apps/reader/lib/features/reader/presentation/agent_integration_panel.dart`（第 478、997-1036 行许可入口）
- `apps/reader/lib/features/reader/presentation/dsh_licenses_page.dart`
- `apps/reader/lib/services/agent_host/android_dsh_catalog.dart`
- `apps/reader/lib/services/agent_host/android_npm_archive.dart`
- `apps/reader/lib/services/agent_host/android_node_launcher.dart`
- `apps/reader/lib/services/agent_host/android_dsh_tree.dart`
- `apps/reader/lib/services/agent_host/android_dsh_lock.dart`
- `apps/reader/assets/dsh/android-dsh-lock.json`（`packages` 84 个依赖条目，另加主包共 85 个，含 `undici@8.12.4`，基线 `0.3.0-rc.3`）
- `docs/evidence/wave-7/android-node-trimmed.md`（零 native 裁剪探针实测与 84 包许可口径；补入 undici 前的历史探针，83 依赖+主包，非当前锁规模、非产品验收）
- `docs/evidence/wave-7/android-js-dependencies.md`（锁原文结构、每包依赖声明表 418 条、规模与核验口径；未含 undici 的 83 条为补入前基线历史）
- `undici@8.12.4` 官方包内 `package.json`、`LICENSE`、`lib/milo/LICENSE.md`、`lib/web/fetch/LICENSE`（经 rc.3 基线只读探针 `%TEMP%\opencode\dsh-probe-20261224-a7f3\install\node_modules\undici` 核实：MIT、`engines.node >=22.19.0`、无依赖、无 NOTICE；上游 `@deepseek-ai/dsh-http-proxy/lib/index.js` 在安装代理 dispatcher 时动态 `import("undici")`）
- `apps/reader/lib/services/agent_host/android_embedded_runtime_backend.dart`、`android_npm_dsh_packages.dart`
- `scripts/dsh/android_node/check_apk.py`（第 86 行 `LOCK_REQUIRED_RUNTIME_PACKAGES` 含 `undici`；第 444、609 行 `check_lock`）
- `apps/reader/test/features/reader/dsh_licenses_page_test.dart`、`apps/reader/test/services/agent_host/android_dsh_lock_test.dart`（均未在本轮运行）
- `docs/evidence/wave-7/android-npm-metadata.md`、`android-single-app-smoke.md`（临时 lock 元数据核对与当时 lock 缺失的历史记录）
- `apps/reader/lib/app/app_runtime.dart`（第 184、258-260 行）
- `docs/evidence/wave-7/distribution-review.md`、`docs/evidence/wave-7/runtime-license-inventory.md`（Windows/旧路线背景）
