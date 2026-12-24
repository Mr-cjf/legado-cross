# 六端平台矩阵

> 记录各目标平台的工具链与验证状态。有实测结果的填写证据；未验证的一律标"待验证"，不得以推断代替验证。

## 状态图例
- ✅ 已验证：有构建/运行命令与结果证据
- ⚠️ 部分验证：工具链可用但未完成端到端构建（或仅编译未运行）
- ⬜ 待验证：未在本机验证
- ❌ 不可用：环境缺失或阻塞

## 工具链与验证状态（2026-12-23 更新）

| 平台 | 目标产物 | 工具链 | 本机状态 | 验证状态 | 证据/备注 |
|---|---|---|---|---|---|
| Android | APK/AAB | Flutter 3.50.1 + Android SDK 36 + JDK 17 | 本机可用（flutter doctor 全绿，licenses accepted） | ✅ 已验证（Android 16 无窗口模拟器，非真机）。**旧版记录**（`android.md`）：单开关面板旧包 `dev.example.legado_cross`，构建 debug/release、安装启动、UI 流程、MCP 15 工具握手/鉴权、WS 101。**现版三态面板**（隔离临时包 `.wave6verify`，`android-current.md`）：debug 构建安装启动、书架/阅读、外接 dsh 模式 MCP/调试 WS 启停与重启持久化、模式一致性核对；**当次内嵌 dsh 按设计提示「当前平台暂无内嵌 Agent 运行时（仅提供 Windows x64）」**，不下载、不启用 PRoot。真机、带令牌 MCP/WS 实连、草案确认保存与 Agent 对话页、旧版→v2 本地存储迁移未验证 | 证据 `docs/evidence/wave-6/android.md`、`docs/evidence/wave-6/android-current.md`、`docs/evidence/wave-6/screenshots/android/` 与 `screenshots/android-current/`；旧版产物 `apps/reader/build/app/outputs/flutter-apk/app-debug.apk`（194,704,090 B）与 `app-release.apk`（64,062,155 B，**debug 签名回退，仅本地验收、不可发布**）。engine 制品源问题已由 `scripts/build.ps1` 自动回退官方源解决；运行取证基于 WSL2 内模拟器（AVD `legado_test`，Android 16/API 36，x86_64），**非真机**。**内嵌 dsh（7I 探测）**：x86_64 模拟器技术可行（PRoot + rootfs + runtime `--profile sdk` 握手），ARM64 真机待验证；打包分发合规 **No-Go**（PRoot GPL-2.0、Ubuntu rootfs、Termux GPLv3），内置路线未采纳；验收后另行提供实验性本机伴侣路线（[android-dsh.md](android-dsh.md)）：用户需自装 Termux + proot-distro Ubuntu，手机内运行 Linux x64/arm64 目标，App 不打包/不下载/不执行该二进制且无新增权限，UI 与真实组合未完整验收、真机未端到端验证；不构成官方 Android 支持，iOS 不承诺。既有 Android 实测为旧版阅读流程与独立探针，不代表该路线已验收（`docs/evidence/wave-7/android-probe/report.md`、`distribution-review.md`） |
| iOS | IPA | Xcode（仅 macOS） | 本机 Windows 无 Xcode | 待验证（内嵌 dsh 内嵌宿主未构建/未验证，不涉及） | 需 macOS 构建机；构建入口 `scripts/build.sh ios` / `scripts/build.ps1 -Platform ios`（`--no-codesign`） |
| Windows | exe/MSIX | Flutter 3.50.1 + Visual Studio Build Tools 2026 18.5 + Windows SDK 10.0.26100 | 本机可用 | ⚠️ 部分验证（debug/release 构建、进程级启动、主窗口标题已验证；隔离沙箱脚本驱动的 GUI 流程与两轮共 12 张 Flutter 渲染截图 + 机器证据部分完成，**原版窗口人工签字与 OS 窗口截图仍缺**）。**外接 dsh 模式**（`windows.md` §7/§8）：App 自有 MCP/调试 WS 由面板「外接 dsh」→「关闭」启停，端口 0 由系统分配临时回环端口，未连接真实外部客户端；沙箱 Release 的 `off`/外接两种 `WM_CLOSE` 观测到等待清理后自然退出；**内嵌模式实际关窗已补测通过**（`windows.md` §9：沙箱临时副本 Release 预置 embedded + 只读离线 runtime，`embeddedReady=true`、dsh 子进程存活时 `CloseMainWindow()` → `onExitRequested` 等待 `AppRuntime.close()` → 自然退出 exitCode=0，dsh 子进程与两个临时端口释放并独立重绑成功，占位模型端点 0 请求；非原版人工关窗，未覆盖对话进行中退出/Alt+F4/强杀）。**内嵌 dsh**：✅ 实现 + 本地 stub 自动验收通过 + 真实官方 DeepSeek 模型单次验收通过（Windows x64 真运行时 `0.3.0-rc.2`，`deepseek-official` / `deepseek-v4-flash`，6 步全过；局限：非 GUI 人工操作，单次运行/单样本，多样本、真实网站与质量未系统验证）；另单独 `AppRuntime` 内嵌启停/重启、两代 dsh 子进程退出与实际两端口释放通过，不代表原真实模型历史报告的回填；Windows x64 受管运行时另支持应用内独立更新/激活/回退（基线仍为 `0.3.0-rc.2`，见 [dsh-updates.md](dsh-updates.md)），未托管路径不更新 | 证据 `docs/evidence/wave-6/windows.md`（第 6 节沙箱 GUI、第 7/8 节外接启停与关窗补测、第 9 节内嵌关窗补测）、`docs/evidence/wave-7/embedded-shutdown.md`、`docs/evidence/wave-6/screenshots/windows/`（含 `close-embedded.json`）、`docs/evidence/wave-7/acceptance-k.md`、`docs/evidence/wave-7/logs/k/acceptance-report.json`、`docs/evidence/wave-7/acceptance-real-model.md`、`docs/evidence/wave-7/logs/real/`：`scripts/build.ps1 -Platform windows` debug（22.1s）/ release（86.1s）均成功（Wave 7 基线复测 debug 20.4s，exe 1,162,240 B / release 59s，exe 90,112 B），产物 `apps/reader/build/windows/x64/runner/{Debug,Release}/legado_cross.exe`；原版人工验收清单见 `docs/evidence/wave-5/l2-dsh-web.md:91-99`（旧单开关措辞，按 `docs/evidence/wave-6/windows.md` 第 4 节订正版执行） |
| macOS | app/dmg | Xcode（仅 macOS） | 本机 Windows 无 Xcode | 待验证（内嵌 dsh 内嵌宿主未构建/未验证，不涉及） | 需 macOS 构建机；构建入口 `scripts/build.sh macos` / `scripts/build.ps1 -Platform macos` |
| Linux | AppImage/deb | Linux 桌面工具链（clang/cmake/ninja/libgtk-3-dev，仅 Linux） | 本机 Windows 无 | 待验证（内嵌 dsh 内嵌宿主未构建/未验证，不涉及） | 需 Linux 构建机或 CI；构建入口 `scripts/build.sh linux` / `scripts/build.ps1 -Platform linux` |
| HarmonyOS | HAP | OpenHarmony Flutter 适配（CPF-Flutter/flutter_flutter）+ DevEco Studio / Command Line Tools（含 HarmonyOS SDK） | 本机未配置（无 DevEco Studio、hvigorw、ohpm、hdc、DEVECO_SDK_HOME） | ❌ 暂不可行（阻塞；内嵌 dsh 未构建/未验证，不涉及） | 见下节「HarmonyOS 可行性评估」 |

> Wave 7 证据：`docs/evidence/wave-7/`（`runtime-probe.md`、`protocol-probe.md`、`acceptance-k.md`、`acceptance-real-model.md`、`sdk-model-options.md`、`runtime-license-inventory.md`、`distribution-review.md`、`android-probe/report.md`、`logs/k/`、`logs/real/`）。内嵌 dsh 的 runtime 首次进入时从官方 PyPI 下载（不随包分发），内置清单基线为 Windows x64 的 `0.3.0rc2` / `0.3.0-rc.2`（`apps/reader/assets/dsh/runtime-manifest.json`）；Windows x64 受管运行时支持应用内独立更新/回退，未托管路径不更新；Android 实验性本机伴侣见 [android-dsh.md](android-dsh.md)；官方上游仅提供 Linux/Windows/macOS 等平台包。更新规则见 [dsh-updates.md](dsh-updates.md)。生产 PyPI 查询实测 6 组：`win-x64`、`linux-x64`、`linux-arm64` 最新均为 `0.3.0-rc.2`，实时请求曾中断、可重试；基线不代表用户机已完成升级。
> Android / Windows 的运行证据见 `docs/evidence/wave-6/`（`android.md`（旧版）、`android-current.md`（现版三态面板）、`windows.md` 含第 7/8 节第二轮补测与第 9 节内嵌关窗补测；单独 `AppRuntime` 内嵌关闭后端口释放补验见 `docs/evidence/wave-7/embedded-shutdown.md`）；iOS / macOS / Linux 本轮未构建，静态配置核对（bundle id、平台目录、构建入口等）见 `docs/evidence/wave-6/not-built-platforms.md`。发布标识仍为占位 `dev.example`，正式签名/打包材料未配置。

## 构建入口

| 入口 | 说明 |
|---|---|
| `scripts/build.ps1` | Windows / PowerShell 构建入口：`-Platform android\|ios\|windows\|macos\|linux\|harmony`，`-Mode debug\|release`，`-TargetPlatform`（透传 `--target-platform`），`-FlutterStorageBaseUrl`（覆盖 engine 制品源）。Android 构建会探测当前 `FLUTTER_STORAGE_BASE_URL` 是否含当前版本 engine 制品，缺失时自动回退官方源并告警。已实测：`pwsh scripts/build.ps1 -Platform android -TargetPlatform android-arm64` 成功（自动回退官方源，9.3s，产物存在）；Windows debug/release 构建成功（`docs/evidence/wave-6/windows.md` 第 1 节） |
| `scripts/build.sh` | macOS / Linux / Git Bash 构建入口：`scripts/build.sh <platform> [debug\|release] [target-platform]`，逻辑与 ps1 一致。已通过 `wsl bash -n` 语法检查，未实际执行构建 |
| `.github/workflows/ci.yml` | 自动构建 CI 定义：5 个平台构建（Android APK、Windows、Linux、macOS、iOS，均为 debug，iOS 不签名）+ 代码分析与测试，共 6 个构建/检查 job；末尾 `build-summary` 仅用 `needs.<id>.result` 生成中文结果汇总表写入运行页 Summary（不改变各任务行为与原生 GitHub 通知）。GitHub 原生通知的固定状态文字与按钮无法通过工作流翻译；中文失败项出现在汇总任务名，完整中文结果表在运行页。HarmonyOS job 以注释占位（需自托管 runner 带 DevEco 工具链）。**中文汇总未在 GitHub Actions 上实测** |

## HarmonyOS 可行性评估（Wave 2，2026-12-23）

**获取途径（已核实可达）**
- SDK：`gitcode.com/CPF-Flutter/flutter_flutter`（OpenHarmony-SIG 的 gitee 仓库已迁移到 gitcode）。`git ls-remote --tags` 可达，`https://gitcode.com/api/v5/repos/CPF-Flutter/flutter_flutter/releases` 可达。
- 获取方式：`git clone --branch <tag> --depth 1 https://gitcode.com/CPF-Flutter/flutter_flutter.git` 或 gitcode 标签页下载 ZIP。
- 版本（截至 2026-12-23）：最新稳定 `3.44.9+ohos-1.0.0`（上游 Flutter 3.44.9）；另有 `3.41.10-ohos-1.0.1`（上游 Flutter 3.41.9）、`3.35.8-ohos-1.0.4` 等。3.35 起 SDK 与 Engine 合仓，构建时 engine 制品从云端拉取（`FLUTTER_STORAGE_BASE_URL=https://flutter-ohos.obs.cn-south-1.myhuaweicloud.com`）。
- 体积：**未实测**（按要求未下载超大包）。SDK 为源码检出（`--depth 1`），预计 GB 级；另需 HarmonyOS 工具链（DevEco Studio 或 Command Line Tools，内嵌 HarmonyOS SDK，同样 GB 级）。

**版本落差**
- 当前项目基线 Flutter 3.50.1 / Dart 3.14.0（`apps/reader/pubspec.yaml` 的 `environment: sdk: ^3.14.0`）；Flutter-OH 最新稳定 3.44.9+ohos-1.0.0 落后 6 个 minor 版本，其 Dart 版本低于 3.14，`^3.14.0` 约束下无法直接解析依赖。
- 若接入 HarmonyOS，需要：把 `environment.sdk` 下限降到 Flutter-OH 对应 Dart 版本（或单独维护分支/构建配置），并验证 `material_ui`、`cupertino_icons`、`flutter_lints` 在 Flutter-OH 下的兼容性。

**阻塞项（本机）**
1. 无 HarmonyOS 工具链：`hvigorw`、`ohpm`、`hdc` 均 not found，`C:\Program Files\Huawei` 与 `%LOCALAPPDATA%\Huawei` 不存在，无 `DEVECO_SDK_HOME`。DevEco Studio / Command Line Tools 从华为下载中心获取需登录华为账号，无法脚本化自动安装。
2. 无 `apps/reader/ohos` 平台工程：需在 Flutter-OH SDK 下执行 `flutter create --platforms ohos .` 生成（依赖第 1 项 SDK 到位），本次未生成。
3. 官方 Flutter 模板不含 HarmonyOS 平台（`flutter create --platforms` 无 `ohos`），只能用 Flutter-OH SDK。

**结论**：Flutter-OH SDK 可获取（gitcode 可达，需下载 GB 级包），但本机缺 HarmonyOS 工具链且下载需华为账号登录，**暂不可行**；`flutter build hap` 无法在本机验证。`scripts/build.ps1 -Platform harmony` 与 CI 注释占位已就绪，工具链与 ohos 工程到位后即可启用。

## 本机环境摘要（2026-12-23）
- 说明：以下路径中 `<USER_HOME>` 为已脱敏的本机用户目录前缀。
- OS：Windows 11 25H2（10.0.26200.10253）
- Flutter（PATH）：3.50.1 stable，Dart 3.14.0，位于 `<USER_HOME>\sdk\flutter-3.50.1`（Engine revision `4d35714800`）
- Flutter（scoop 侧另有 3.44.7，未采用；环境变量 `FLUTTER_ROOT` 指向该处，实际构建以 PATH 中的 3.50.1 与 `android/local.properties` 的 `flutter.sdk` 为准）
- Android SDK：`<USER_HOME>\scoop\apps\android-clt\current`，platform android-36，build-tools 36.0.0
- JDK：BellSoft LibericaJDK 17（`C:\Program Files\BellSoft\LibericaJDK-17`）
- Visual Studio 生成工具 2026 18.5.0，Windows 10 SDK 10.0.26100.0
- 环境变量 `FLUTTER_STORAGE_BASE_URL=https://mirrors.tuna.tsinghua.edu.cn/flutter`、`PUB_HOSTED_URL=https://mirrors.tuna.tsinghua.edu.cn/dart-pub`：pub 镜像可用；flutter 镜像**缺少 3.50.1 engine 制品**，Android 构建需用官方源（`scripts/build.ps1` 已自动处理）

## 平台能力验收规则
每个平台在标记"已验证"前，必须提供：
1. 构建命令与实际输出（成功产物路径）；
2. 启动运行证明（截图/日志/可执行文件存在）；
3. 若仅完成编译未运行，标记为"部分验证"。
