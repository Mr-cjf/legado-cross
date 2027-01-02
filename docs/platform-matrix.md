# 六端平台矩阵

> 记录各目标平台的工具链与验证状态。有实测结果的填写证据；未验证的一律标"待验证"，不得以推断代替验证。

## 状态图例
- ✅ 已验证：有构建/运行命令与结果证据
- ⚠️ 部分验证：工具链可用但未完成端到端构建（或仅编译未运行）
- ⬜ 待验证：未在本机验证
- ❌ 不可用：环境缺失或阻塞

## 工具链与验证状态（2027-01-01 更新）

| 平台 | 目标产物 | 工具链 | 本机状态 | 验证状态 | 证据/备注 |
|---|---|---|---|---|---|
| Android | APK/AAB | Flutter 3.50.1 + Android SDK 36 + JDK 17；内置 Node 运行器另需 Python 3.10+ 与 Android NDK（优先 28.2.13676358） | 本机可用（flutter doctor 全绿，licenses accepted）；Python/NDK 条件见「本机环境摘要」，本机 NDK 未记录 | 历史 ✅ 已验证（仅旧版/三态面板与独立探针，Android 16 无窗口模拟器，非真机；不代表单 APK 内嵌路线）。**旧版记录**（`android.md`）：单开关面板旧包 `dev.example.legado_cross`，构建 debug/release、安装启动、UI 流程、MCP 15 工具握手/鉴权、WS 101。**现版三态面板**（隔离临时包 `.wave6verify`，`android-current.md`）：debug 构建安装启动、书架/阅读、外接 dsh 模式 MCP/调试 WS 启停与重启持久化、模式一致性核对；**当次内嵌 dsh 按设计提示「当前平台暂无内嵌 Agent 运行时（仅提供 Windows x64）」**，不下载、不启用 PRoot。真机、带令牌 MCP/WS 实连、草案确认保存与 Agent 对话页、旧版→v2 本地存储迁移未验证。**当前 Android 单 APK 内嵌 dsh 路线（模拟器专用 debug 入口已通过，正式入口 release APK 已通过模拟器 UI 验收，真实 API 模型与 ARM 真机待验收）**：Android 16 x86_64 模拟器（emulator-5556）专用 debug 入口已通过真实 AppRuntime、内置 Node、官方 npm 干净安装、真实 MCP `list_sources`（本地模拟模型）、rc.3→rc.4→回退 rc.3 与退出释放 PID/端口（`android-single-app-smoke.md`）；正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`android-release-ui.md`；debug 证书、仅本地验收、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）；新版构建 v3 APK 静态检查通过（包内资产、正常入口、16 KiB 静态对齐，`android-single-app-build.md` 第 12 节），仍 debug 签名；现有 Android 设备实测证据单列 | 证据 `docs/evidence/wave-6/android.md`、`docs/evidence/wave-6/android-current.md`、`docs/evidence/wave-6/screenshots/android/` 与 `screenshots/android-current/`；旧版产物 `apps/reader/build/app/outputs/flutter-apk/app-debug.apk`（194,704,090 B）与 `app-release.apk`（64,062,155 B，**debug 签名回退，仅本地验收、不可发布**）。engine 制品源问题已由 `scripts/build.ps1` 自动回退官方源解决；运行取证基于 WSL2 内模拟器（AVD `legado_test`，Android 16/API 36，x86_64），**非真机**。**内嵌 dsh（7I 探测）**：x86_64 模拟器技术可行（PRoot + rootfs + runtime `--profile sdk` 握手），ARM64 真机待验证；打包分发合规 **No-Go**（PRoot GPL-2.0、Ubuntu rootfs、Termux GPLv3），内置 PRoot 路线未采纳；旧 Termux + 本机伴侣路线已废弃，其脚本与探针证据仅存档，不作验收依据（`docs/evidence/wave-7/android-probe/report.md`、`distribution-review.md`、`legacy-mobile-bridge.md`）。**单 APK 内嵌 dsh（生产代码走随包 Node + 官方 npm；模拟器专用 debug 入口已通过，正式入口 release APK 已通过模拟器 UI 验收，真实 API 模型与 ARM 真机待验收）**：APK 内置 digidem/nodejs-mobile `v24.24.0-0` / Node v24.24.0（`libnode.so` + NDK 编译的 `liblegado_node.so`），首次启用在官方 npm 获取纯 JS `@deepseek-ai/dsh`（`sdk-minimal`）与锁定依赖（SHA-512 SRI 与目录树校验），支持独立检查更新与回退；rc.3 锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已落盘（当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留），见 `android-js-dependencies.md`）；用户不另装任何服务、无需配对，模型在应用内配置（可恢复默认 `DEEPSEEK_API_KEY` 凭据，不迁移/不删旧 Key），进程内可切换会话，重启后本地记录可看但上下文不可恢复、需新建会话，SDK 仅接阅读 MCP。离线单元测试覆盖 npm 元数据/版本筛选/tarball 校验/目录树/启动参数与凭据限制；**Android 真机、模拟器产品全程及本轮正式安装包仍需独立验收，不构成官方 Android 支持，iOS 不承诺**（详见 [android-dsh.md](android-dsh.md)）。独立探针 APK 已在 Android 16 x86_64 AVD 验证内置 Node v24.24.0 可运行（`android-node-smoke.md`，非产品 APK）；`android-single-app-smoke.md` 的 lock 缺失阻断为历史记录（锁清单已落盘）；旧伴侣实验（`legacy-mobile-bridge.md`、`mobile-runtime-update-smoke.md`，WSL2 Linux x64）与既有 Android 旧版阅读流程/独立探针均不代表该路线产品验收；**应用图标与显示名（app-icon，2026-12-31）**：静态校验通过；纯 ASCII 副本 debug APK 构建成功（修复 `launch_background.xml` 颜色字面量误用 `android:drawable` 后，官方制品源 `flutter build apk --debug --no-pub` exit 0，173,930,998 B，aapt2 校验 label=映想/roundIcon/五档图标与 anydpi-v26/v31 启动屏属性；见 `docs/evidence/app-icon/README.md`）——**部分验证（构建+资源校验通过，实机未验证）**，实机与 Android 12+ 冷启动**待验证** |
| iOS | IPA | Xcode（仅 macOS） | 本机 Windows 无 Xcode | 待验证（内嵌 dsh 内嵌宿主未构建/未验证，不涉及） | 需 macOS 构建机；构建入口 `scripts/build.sh ios` / `scripts/build.ps1 -Platform ios`（`--no-codesign`）；应用图标/启动屏/显示名：**待验证**（待设备验证，见 `docs/evidence/app-icon/README.md`） |
| Windows | exe/MSIX | Flutter 3.50.1 + Visual Studio Build Tools 2026 18.5 + Windows SDK 10.0.26100 | 本机可用 | ⚠️ 部分验证（debug/release 构建、进程级启动、主窗口标题已验证；隔离沙箱脚本驱动的 GUI 流程与两轮共 12 张 Flutter 渲染截图 + 机器证据部分完成，**原版窗口人工签字与 OS 窗口截图仍缺**）。**外接 dsh 模式**（`windows.md` §7/§8）：App 自有 MCP/调试 WS 由面板「外接 dsh」→「关闭」启停，端口 0 由系统分配临时回环端口，未连接真实外部客户端；沙箱 Release 的 `off`/外接两种 `WM_CLOSE` 观测到等待清理后自然退出；**内嵌模式实际关窗已补测通过**（`windows.md` §9：沙箱临时副本 Release 预置 embedded + 只读离线 runtime，`embeddedReady=true`、dsh 子进程存活时 `CloseMainWindow()` → `onExitRequested` 等待 `AppRuntime.close()` → 自然退出 exitCode=0，dsh 子进程与两个临时端口释放并独立重绑成功，占位模型端点 0 请求；非原版人工关窗，未覆盖对话进行中退出/Alt+F4/强杀）。**内嵌 dsh**：✅ 实现 + 本地 stub 自动验收通过 + 真实官方 DeepSeek 模型单次验收通过（Windows x64 真运行时 `0.3.0-rc.2`，`deepseek-official` / `deepseek-v4-flash`，6 步全过；局限：非 GUI 人工操作，单次运行/单样本，多样本、真实网站与质量未系统验证）；另单独 `AppRuntime` 内嵌启停/重启、两代 dsh 子进程退出与实际两端口释放通过，不代表原真实模型历史报告的回填；Windows x64 受管运行时另支持应用内独立更新/激活/回退（基线仍为 `0.3.0-rc.2`，见 [dsh-updates.md](dsh-updates.md)），未托管路径不更新；已通过两版受管更新独立测试（`docs/evidence/wave-7/windows-update-smoke.md`：真实官方 0.2.2rc2→0.3.0rc2 wheel，夹具旧基线，覆盖 check/stage/损坏保护/activate/回退与两版真实运行，不代表 App 已发布更新） | 证据 `docs/evidence/wave-6/windows.md`（第 6 节沙箱 GUI、第 7/8 节外接启停与关窗补测、第 9 节内嵌关窗补测）、`docs/evidence/wave-7/embedded-shutdown.md`、`docs/evidence/wave-6/screenshots/windows/`（含 `close-embedded.json`）、`docs/evidence/wave-7/acceptance-k.md`、`docs/evidence/wave-7/logs/k/acceptance-report.json`、`docs/evidence/wave-7/acceptance-real-model.md`、`docs/evidence/wave-7/logs/real/`：`scripts/build.ps1 -Platform windows` debug（22.1s）/ release（86.1s）均成功（Wave 7 基线复测 debug 20.4s，exe 1,162,240 B / release 59s，exe 90,112 B），产物 `apps/reader/build/windows/x64/runner/{Debug,Release}/legado_cross.exe`；原版人工验收清单见 `docs/evidence/wave-5/l2-dsh-web.md:91-99`（旧单开关措辞，按 `docs/evidence/wave-6/windows.md` 第 4 节订正版执行）；**应用图标与显示名（app-icon，2026-12-31）**：debug 构建成功（35.6s，exe 1,210,880 B）、VersionInfo `FileDescription=映想`、`ProductName=legado_cross`（数据目录兼容保留）、启动窗口标题「映想」并截图（`docs/evidence/app-icon/windows-window.png`）；任务栏/资源管理器图标观感与托盘功能未验证（仅资源） |
| macOS | app/dmg | Xcode（仅 macOS） | 本机 Windows 无 Xcode | 待验证（内嵌 dsh 内嵌宿主未构建/未验证，不涉及） | 需 macOS 构建机；构建入口 `scripts/build.sh macos` / `scripts/build.ps1 -Platform macos`；应用图标/显示名：**待验证**（待设备验证，见 `docs/evidence/app-icon/README.md`） |
| Linux | AppImage/deb | Linux 桌面工具链（clang/cmake/ninja/libgtk-3-dev，仅 Linux） | 本机 Windows 无 | 待验证（内嵌 dsh 内嵌宿主未构建/未验证，不涉及） | 需 Linux 构建机或 CI；构建入口 `scripts/build.sh linux` / `scripts/build.ps1 -Platform linux`；应用图标/显示名：**待验证**（CMake 安装路径、hicolor、`.desktop`、托盘资源待 Linux 实机，见 `docs/evidence/app-icon/README.md`） |
| HarmonyOS | HAP | OpenHarmony Flutter 适配（CPF-Flutter/flutter_flutter，锁 Flutter-OH `3.50.0+ohos-1.4.3`）+ DevEco Studio / Command Line Tools（含 HarmonyOS SDK） | 本机未配置（2026-12-23：无 DevEco Studio、hvigorw、ohpm、hdc、DEVECO_SDK_HOME；2027-01-01 探测（**2027-01-01 同步 main 前**）：aarch64 Ubuntu 24.04.5、无 java/docker/hvigorw/ohpm/hdc、当时无 `apps/reader/ohos`、无真机）。2027-01-01 同步 main 后：`apps/reader/ohos/` 已随 main 合入（34 文件，含 Flutter-OH 工程骨架与 ArkTS AppUpdateNotificationPlugin），但本机仍无 Flutter-OH/CLT/DevEco 与真机，无法构建/运行 HAP | ⬜ 待验证 · **条件可行**（2027-01-01 更新，同步 main 后复核；**旧记录 2026-12-23：❌ 暂不可行（阻塞）**）。阻塞：本机工具链 + 真机；前置条件 = Flutter-OH SDK + CLT/DevEco + 真机（`ohos/` 工程骨架已随 main 合入）；已有 ohos 工程骨架，缺 Flutter-OH/CLT 构建验证与上架；本轮只做前置准备（设计/文档/脚本/探测），未构建、未运行 HAP；内嵌 dsh 仍不涉及（无 nodejs-mobile） | 见下节「HarmonyOS 可行性评估」及其后「HarmonyOS 更新（2027-01-01）」；设计依据 `docs/design/platform-adaptation-layer.md` §4.2/§4.5；应用图标/显示名：ohos 工程已有占位资源（`AppScope/app_icon.png`、`entry` 图标、`string.json`），显示名仍为 `legado_cross`，待与其它端口径对齐并真机验证（**待验证**） |

> Wave 7 证据：`docs/evidence/wave-7/`（`runtime-probe.md`、`protocol-probe.md`、`acceptance-k.md`、`acceptance-real-model.md`、`sdk-model-options.md`、`runtime-license-inventory.md`、`distribution-review.md`、`android-probe/report.md`、`logs/k/`、`logs/real/`）。内嵌 dsh 的 runtime 首次进入时从官方 PyPI 下载（不随包分发），内置清单基线为 Windows x64 的 `0.3.0rc2` / `0.3.0-rc.2`（`apps/reader/assets/dsh/runtime-manifest.json`）；Windows x64 受管运行时支持应用内独立更新/回退并已通过两版独立测试（`windows-update-smoke.md`），未托管路径不更新；Android 单 APK 内嵌 dsh（随包 Node v24.24.0 + 官方 npm `sdk-minimal`，rc.3 锁清单已落盘：当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留）；Android 16 x86_64 模拟器专用 debug 入口已通过（`android-single-app-smoke.md`），正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）；旧本机伴侣实验已废弃且无需配对）见 [android-dsh.md](android-dsh.md)、`android-js-dependencies.md`；官方上游仅提供 Linux/Windows/macOS 等平台包。更新规则见 [dsh-updates.md](dsh-updates.md)。生产 PyPI 查询实测 6 组：`win-x64`、`linux-x64`、`linux-arm64` 最新均为 `0.3.0-rc.2`，实时请求曾中断、可重试；基线不代表用户机已完成升级。2026-12-28：内嵌 dsh 改为 WebView 渲染 dsh 官方 Web UI + 主导航第 4 个 tab「AI 助手」（宿主由接入控制器经统一 Web 宿主串行启停，单个 Web 进程；Android 走内置 Node 的 `--profile web` + 兼容补丁与系统 WebView）；实测证据仅 Linux 兼容树（Android Web 兼容树只在 Linux 环境启动验证，非真机），Android 真机与系统 WebView、真实模型、Windows 真机运行与 WebView2 实际渲染、iOS/macOS 未构建、正式签名均待验证。
> Android / Windows 的运行证据见 `docs/evidence/wave-6/`（`android.md`（旧版）、`android-current.md`（现版三态面板）、`windows.md` 含第 7/8 节第二轮补测与第 9 节内嵌关窗补测；单独 `AppRuntime` 内嵌关闭后端口释放补验见 `docs/evidence/wave-7/embedded-shutdown.md`）；iOS / macOS / Linux 本轮未构建，静态配置核对（bundle id、平台目录、构建入口等）见 `docs/evidence/wave-6/not-built-platforms.md`。发布标识仍为占位 `dev.example`，正式签名/打包材料未配置。

## 应用图标与显示名验收（app-icon，2026-12-31）

| 端 | 图标/启动图/显示名状态 | 证据/备注 |
| --- | --- | --- |
| Windows | ✅ 已验证（debug 构建 + 启动窗口标题 + FileDescription=映想；ProductName=legado_cross 保留；窗口截图） | `docs/evidence/app-icon/README.md`、`docs/evidence/app-icon/windows-window.png`；任务栏/资源管理器图标观感未另取证，托盘仅资源未接代码 |
| Android | ⚠️ 部分验证（纯 ASCII 副本 debug APK 构建成功 + aapt2 资源校验通过；实机未验证） | 根因与修复：`drawable/launch_background.xml` 与 `drawable-v21/launch_background.xml` 把颜色字面量写进 `android:drawable`，aapt2 报 `'#F8F7F3' is incompatible with attribute drawable (attr) reference`；改为 `<shape><solid android:color="#F8F7F3" /></shape>` 后 `flutter build apk --debug --no-pub`（`FLUTTER_STORAGE_BASE_URL=https://storage.googleapis.com`）exit 0，`app-debug.apk` 173,930,998 B（sha256 `CDBFD825AE5291C3EF56D81D5794208366E62F5177A301AA8A9292D611DBD385`），aapt2 校验 label=映想、roundIcon、五档图标与 anydpi-v26、v31 启动屏属性通过；Android 12+ 冷启动与实机待验证，见 `docs/evidence/app-icon/README.md` |
| iOS | ⬜ 待验证（AppIcon/LaunchImage/Info.plist 静态校验通过） | 需 macOS 构建机；启动屏与图标实机待设备验证 |
| macOS | ⬜ 待验证（AppIcon/Info.plist 静态校验通过） | 需 macOS 构建机；托盘 template 渲染未验证 |
| Linux | ⬜ 待验证（图标/CMake/`.desktop` 静态核对） | 需 Linux 构建机；CMake 安装路径、hicolor、`.desktop` 与托盘资源实机待验证 |
| HarmonyOS | ⬜ 待验证（2027-01-01 同步 main 后复核：`apps/reader/ohos/` 工程骨架已合入（34 文件），`AppScope/app.json5` 声明占位图标与显示名 `legado_cross`；未构建/运行） | `apps/reader/ohos/` 含占位 `AppScope/app_icon.png`、`entry` 图标与 `string.json`（`app_name`/`EntryAbility_label` 仍为 `legado_cross`）；本机仍无 Flutter-OH/CLT/DevEco 与真机，无法构建/运行 HAP；图标/启动图/显示名**待验证**（需 Flutter-OH 与 CLT/真机就绪后按其他端口径补齐） |

## 应用更新能力现状（background-app-update，2027-01-01）

| 端 | 应用内更新能力（本分支实现范围） | 本机验证状态 | 证据/备注 |
| --- | --- | --- | --- |
| Android | 应用内下载 APK → 校验长度与 SHA-256 → 原生复验包名、签名与版本 → 用户授权后调起系统安装器（复用 `AppUpdateChannel`） | ⚠️ 部分验证（debug APK 构建成功、单测通过；真机安装器未验证） | `docs/evidence/background-app-update/android-build.md`（ASCII 副本 debug APK 构建 exit 0、aapt2 校验通过）；无 Android 真机/模拟器运行记录 |
| Windows | 应用内下载 ZIP → 校验 → 暂存 `<support>\app_updates\staging` → 退出后 `apply_update.ps1` 备份/替换/失败回滚/重启 | ⚠️ 部分验证（release 构建成功、单测通过、启动存活并检查到新版本；真实下载/替换/重启未验证） | `docs/evidence/background-app-update/windows-release-build.md`、`windows-release.png`；真实替换与重启链路待真机验证 |
| macOS | 新增 `legado-cross-macos-universal.zip`（关闭沙盒、Developer ID 签名并公证）；应用内下载后 `apply_update.sh` 替换 `.app`（替换前 `codesign --verify --deep --strict`），失败回滚 | ⬜ 待验证 | 本机 Windows 无 Xcode/macOS 构建机，签名/公证与实机未验证 |
| Linux | 新增 `legado-cross-linux-x64.tar.gz`；应用内下载后 `apply_update.sh` 替换可写安装目录，失败回滚；不可写位置写入失败结果并提示更新失败 | ⬜ 待验证 | 本机 Windows 无 Linux 构建机，实机未验证 |
| iOS | 仅检查版本并打开官方发布页（`AppDelegate.swift` 注册 `currentVersion`/`openReleasePage`），不提供应用内安装 | ⬜ 待验证 | 本机 Windows 无 Xcode/设备，实机未验证 |

> 能力描述为本分支（`feature/background-app-update`）实现范围；本地验证证据见 `docs/evidence/background-app-update/analyze-test.md`、`android-build.md`、`windows-release-build.md`，未实测项一律标「待验证」。更新行为与发行流程见 [background-app-update](versions/background-app-update/README.md)、[windows-install.md](windows-install.md)。当前公开试用预发布为 `preview-d0b1b26`（1.0.16+17，Android APK / Windows x64 ZIP 与 `SHA256SUMS.txt` 三资产）；前序 `preview-3356371`（5 资产含 macOS universal ZIP / Linux x64 tar.gz）与 `preview-b306b7d`（4 资产，macOS unsigned 未上传）的发布证据见 [release.md](evidence/background-app-update/release.md)。

## 平台能力现状：系统代理读取（2027-01-01）

> 说明：本节记录本分支（`feat/platform-capability-p0`，工作区未提交）新增的桌面三端系统代理读取、集中式平台能力矩阵与消费侧诊断；**本轮未做真机/实机运行，也无附件级证据，只区分「已实现（定向单测已通过，结果见 PR 验证记录）」与「待验证」**。设计依据见 [platform-adaptation-layer](design/platform-adaptation-layer.md) §3.2（新增文件与契约、能力位矩阵）与 §4.1（能力矩阵目标态）；既有语义不变：30 秒 TTL、PAC 非空仍 DIRECT + 诊断、排除列表匹配、「显式 `SourceRequest.proxy` 优先于系统代理」。

| 端 | 系统代理读取能力（本分支实现范围） | 本机验证状态 | 证据/备注 |
| --- | --- | --- | --- |
| Android | 沿用既有 `legado/system_proxy` 原生通道（本轮包装为 `AndroidChannelProxyReader`，读取行为不变） | 已实现（定向单测已通过，结果见 PR 验证记录）；运行 ⬜ 待验证 | `apps/reader/lib/core/engine/system_proxy/system_proxy_reader.dart:174`；既有系统代理通道实现背景见 [icu-live-acceptance](versions/icu-live-acceptance/README.md)；本轮未在 Android 真机/模拟器运行代理读取 |
| Windows | `reg query HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`：先判 `ProxyEnable=1`，再解析 `ProxyServer`（分协议 `http=`/`https=` 时优先 `https=`）；手动代理有效时优先使用且不带 `pacUrl`（与 macOS 一致），无有效手动代理时才把 `AutoConfigURL` 作为 `pacUrl` 携带；`ProxyOverride`→`exclusionList`；命令启动失败/超时（退出码 -1）→ `unsupported`，其它非零退出码 → `unconfigured` | 已实现（定向单测已通过，结果见 PR 验证记录）；运行 ⬜ 待验证（本机无 Windows 真机/环境） | `apps/reader/lib/core/engine/system_proxy/windows_system_proxy_reader.dart:40,52-56,108-130`；`reg query` 实际输出编码、分协议与 IPv6 待真机验证（[platform-adaptation-layer](design/platform-adaptation-layer.md) §6 第 8 项） |
| macOS | `scutil --proxy`：`HTTPEnable`/`HTTPProxy`/`HTTPPort`、`HTTPSEnable`/`HTTPSProxy`/`HTTPSPort`（优先 HTTPS）、`ProxyAutoConfigEnable`/`ProxyAutoConfigURLString`（PAC）、`ExceptionsList`（排除列表）；手动代理有效时优先且不带 `pacUrl`；命令启动失败/超时（退出码 -1）→ `unsupported`，其它非零 → `unconfigured` | 已实现（定向单测已通过，结果见 PR 验证记录）；运行 ⬜ 待验证（本机无 macOS 环境） | `apps/reader/lib/core/engine/system_proxy/macos_system_proxy_reader.dart:24,36-41,113-119`；`ExceptionsList` 实际格式待真机验证 |
| Linux | 环境变量优先（`https_proxy` > `http_proxy` > `all_proxy`，小写优先，`no_proxy`→`exclusionList`）；**仅接受 `http://`（scheme 大小写不敏感）或无 scheme 的值**，`socks5`/`socks5h`/`socks4`/`https`/`ftp` 等其它 scheme 视为无效候选并继续回退；未命中时读 GNOME `gsettings`（`mode` manual/auto、`https`/`http` host/port、`ignore-hosts`、`autoconfig-url`）；KDE 暂不支持 | 已实现（定向单测已通过，结果见 PR 验证记录）；环境变量路径可测，运行 ⬜ 待验证（GNOME `gsettings` 键名待验证） | `apps/reader/lib/core/engine/system_proxy/linux_system_proxy_reader.dart:34-37,127-137,181-190` |
| iOS | 能力矩阵 `systemProxyRead=unavailable`；读取器为 `NoopProxyReader`（恒 unsupported，不访问通道/进程）；消费侧记诊断 `platform_capability_unavailable`（诊断快照 `proxyStatus=unavailable`）并直连 | 已实现（定向单测已通过，结果见 PR 验证记录）；运行 ⬜ 待验证 | `apps/reader/lib/core/platform/platform_capabilities.dart:117-125`；`apps/reader/lib/core/engine/system_proxy/system_proxy_reader.dart:162` |
| HarmonyOS | 能力矩阵 `systemProxyRead=planned`（手机/平板与 2in1 同）；本轮未接入读取，消费侧记诊断 `platform_capability_planned`（`proxyStatus=planned`）并直连 | 规划中（planned）；未验证（本轮未构建/未运行 HAP） | 鸿蒙整体现状见下节「HarmonyOS 更新（2027-01-01）」；能力位见 [platform-adaptation-layer](design/platform-adaptation-layer.md) §3.2、§4.1 |

> 实现分布：共享类型/读取器契约 `apps/reader/lib/core/engine/system_proxy/system_proxy_types.dart`、`system_proxy_reader.dart`；三端读取器同目录 `windows_system_proxy_reader.dart`、`macos_system_proxy_reader.dart`、`linux_system_proxy_reader.dart`；`SystemProxyProvider`（`apps/reader/lib/core/engine/system_proxy_provider.dart:30-46,50`）带 30 秒 TTL、单次读取 `readTimeout` 为 8 秒（`:15`）、并发读取合并（`_inFlight`）、异常降级不抛 UI 且失败降级结果不缓存（`:89,99`），装配根经 `createSystemProxyReader(capabilities)`（`system_proxy_provider.dart:134`，注入点 `apps/reader/lib/app/app_runtime.dart:317-318`、`apps/reader/lib/core/services/app_services.dart:253-258`；后者默认装配 `SystemProxyProvider()` 的 `Noop` 读取器，不读环境变量/不起进程，真实读取由 `AppRuntime.create` 按能力矩阵显式注入）。消费侧 `apps/reader/lib/core/engine/dart_io_source_http_client.dart:610-667` 按能力位与读取三态写诊断：能力可用但未配置记 `platform_capability_unconfigured`（`proxyStatus=unconfigured`）；`SourceRequestDiagnostics` 增 `proxyStatus`（`configured`/`unconfigured`/`unavailable`/`planned`，白名单 `logging_source_http_client.dart:166-171`），HTTP 日志 metadata 尾部追加 `proxyStatus`（`logging_source_http_client.dart:204-207`，既有字段顺序不变）。诊断码集中在 `apps/reader/lib/core/contracts/platform_diagnostic.dart:16-29`：`platform_capability_unavailable` / `platform_capability_planned` / `platform_capability_unconfigured` / `proxy_pac_unsupported`；PAC 非空时消费侧仍按既有约定 DIRECT 并记既有 `pac_unsupported_fallback_direct`（`pacFallback=true`）。定向单测：`apps/reader/test/core/engine/system_proxy/`（三端读取器、共享 reader 契约与 provider）、`apps/reader/test/core/engine/system_proxy_test.dart`、`apps/reader/test/core/engine/dart_io_source_http_client_proxy_status_test.dart`、`apps/reader/test/core/services/logging_source_http_client_diagnostics_test.dart`、`apps/reader/test/core/platform/`；全量验收结果以 PR 记录为准。

## 整本下载与章节预加载验收（reader-unicode-preload-download，2027-01-01）

> 需求文档：[reader-unicode-preload-download](versions/reader-unicode-preload-download/README.md)；视觉口径：[视觉规范 §16.7](design/modu-ui-handoff/visual-spec.md)。本需求只改 Flutter 单工程 `apps/reader`（共用 Dart 代码）＋ Android 原生壳；**没有任何一端的构建或真机验收证据**，下表「验证状态」仅为本地静态分析与离线测试事实（本机 Linux 容器：`flutter analyze --no-pub` 0 issue（exit 0）、全量 `flutter test --no-pub --concurrency=4` 4252 通过 / 0 失败 / 14 跳过，Flutter 3.50.4 / Dart 3.14.4）。

| 端 | 本次改动范围 | 验证状态 | 证据/备注 |
| --- | --- | --- | --- |
| Linux（本机测试环境） | 共用 Dart 侧：`unicode_escapes.dart`、`json_content_extractor.dart`、`body_text_normalizer.dart`、`html_formatter.dart`、`source_parser.dart`、`content_block_extractor.dart`、`reader_content_repository.dart`、`reader_controller.dart`、`reader_settings.dart`、`services/reader_download/`、`reader_download_sheet.dart` 与各入口（`json_content_extractor.dart`、`body_text_normalizer.dart` 为 2027-01-02 [reader-body-json-residue](versions/reader-body-json-residue/README.md) 新增；既有 `literal_image_array_rule.dart` 未列入本行清单，属既有文件清单欠账） | ⚠️ 部分验证（**仅本机（Linux 容器）分析与测试实跑**：`flutter analyze --no-pub` 0 issue（exit 0）、全量 `flutter test --no-pub --concurrency=4` `05:58 +4252 ~14: All tests passed!`（4252 通过 / 0 失败 / 14 跳过）、定向测试 `+265 All tests passed!`（Flutter 3.50.4 / Dart 3.14.4，`PATH=/tmp/flutter-run/bin`）；**未做过 Linux 端构建与运行**） | 测试命令与结果见需求文档「验收记录」（日志 `/tmp/legado-verify/analyze-r2.log`、`/tmp/legado-verify/full-r2.log`）；Linux 构建（`scripts/build.sh linux`）与实机运行**未执行** |
| Android | 共用 Dart 侧 ＋ 原生壳：`ReaderDownloadService.kt`（前台服务与通知渠道 `reader_download`）、`ReaderDownloadChannel.kt`（通道 `legado/reader_download`）、`MainActivity.kt` 通道注册与销毁 `stopAll`、`AndroidManifest.xml` 三项权限（`FOREGROUND_SERVICE` / `FOREGROUND_SERVICE_DATA_SYNC` / `POST_NOTIFICATIONS`）与 `.ReaderDownloadService` 组件、`res/drawable/ic_reader_download.xml` | ⚠️ 部分验证（Dart 侧实现与 widget/单元测试在本机通过；**原生壳已实现但未编译、未实机——本端验收标待验证**） | **无 Android 构建产物与设备证据**；前台服务 `dataSync` 类型在 Android 14+ 的限制、通知权限拒绝、切后台保活、通知点击回应用均未验证；Dart 桥对通道不可用/报错静默容错，缺原生侧不影响下载调度 |
| iOS | 共用 Dart 侧（应用内调度，`ReaderDownloadBridge.isSupported` 为假、平台桥空操作） | ⬜ 待验证 | 本机无 Xcode/设备，未构建、未实机 |
| Windows | 同上 | ⬜ 待验证 | 未构建、未实机 |
| macOS | 同上 | ⬜ 待验证 | 本机无 macOS 工具链，未构建、未实机 |
| HarmonyOS | 同上 | ⬜ 待验证（本轮未涉及本需求；见下节「HarmonyOS 更新（2027-01-01）」：`apps/reader/ohos/` 工程骨架已随 main 合入（34 文件），本机仍无 Flutter-OH/CLT/DevEco 与真机，无法构建/运行 HAP，条件可行、HAP 待验证） | 无 DevEco/OpenHarmony 工具链（见上「HarmonyOS 可行性评估」），未涉及 |

> 已知限制与未完成点：`@js:` 正文后处理截断不在本期；在飞章节请求无法中止（暂停/取消停在下一章之前）；六端真机、真实书源站点联网均未做（全量 `flutter test --no-pub --concurrency=4` 已于 2027-01-01 在本机 Linux 容器实跑通过：4252 通过 / 0 失败 / 14 跳过）；Android 前台服务壳未编译、未实机。预加载章数上限 24 与 `-`/`+` 步进、下载面板状态文案与进度条规格、下载入口图标与摆放顺序为「已落地 · 参数待确认」（U-44）。

## 后台保活能力现状（background-keep-alive，2027-01-02）

| 端 | 后台保活能力（本分支实现范围） | 本机验证状态 | 证据/备注 |
| --- | --- | --- | --- |
| Android | 可选前台服务常驻（`KeepAliveService`，`foregroundServiceType=specialUse`）+ 通知权限、电池优化豁免、厂商自启动入口引导；设置页「后台保活」手动开关，应用更新下载/校验/安装、内嵌 Agent 运行时安装与内嵌 Node 运行期间按运行期租约自动启停（`main.dart` 已装配租约来源 `app_update` / `agent_install` / `agent_host`） | ⬜ 待验证（Dart 离线验证通过：`flutter analyze --no-pub` 无 issue、全量 `flutter test --no-pub` 4 分片单实例逐片合计 4198 通过 / 14 跳过 / 0 失败、定向 75 通过（测试代码已于 2027-01-02 按用户要求删除，历史验证记录）；**APK 未构建、aapt2 合并后权限未核验、无真机/模拟器运行证据**） | 需求文档 [background-keep-alive](versions/background-keep-alive/README.md)；离线证据 [docs/evidence/background-keep-alive/README.md](evidence/background-keep-alive/README.md)；Dart 侧 `apps/reader/lib/services/keep_alive/`、`main.dart` 装配、设置页 `settings_keep_alive_section.dart`、路由 `settings_route.dart`、原生 `KeepAliveChannel.kt`/`KeepAliveService.kt` 与 `AndroidManifest.xml` 权限/服务声明；厂商 ROM 电池优化与自启动策略无真机记录 |
| iOS | 仅系统允许的有限后台延长（`beginBackgroundTask`，`limitedBackground`），无前台服务、不提供常驻 | ⬜ 待验证（Dart 离线验证通过（全量 4198 通过 / 14 跳过 / 0 失败；测试代码已于 2027-01-02 按用户要求删除，历史验证记录）；本机无 Xcode/macOS，未构建、无真机证据；Swift 未编译，仅人工审查） | 原生 `apps/reader/ios/Runner/AppDelegate.swift` 的 `legado/keep_alive` 通道；后台时长由系统决定，不保证长时保活 |
| 桌面（Windows/macOS/Linux）与 Web | 不适用：`UnsupportedKeepAliveService` 返回 `supported:false`，不显示设置入口 | 不适用（桌面端无保活实现；Dart 单测覆盖不支持分支，未在桌面端实机运行） | Dart 平台选择与降级见 `apps/reader/lib/services/keep_alive/keep_alive_service.dart`；桌面与 Web 无原生保活代码 |

> 能力描述为本分支（`dsh-e8a92c28-408d`）已落地的代码范围（含 `main.dart` 装配与运行期租约来源）；验证仅限 Dart 离线验证（`flutter analyze --no-pub` 无 issue、全量 `flutter test --no-pub` 4 分片单实例逐片合计 4198 通过 / 14 跳过 / 0 失败、定向 `test/services/keep_alive` + `settings_keep_alive_section_test.dart` + `app_exit_test.dart` 75 通过、设计稿 `validate_flows.py` 0 失败（测试代码已于 2027-01-02 按用户要求删除，历史验证记录），证据 [evidence/background-keep-alive/README.md](evidence/background-keep-alive/README.md)），**APK 未构建、aapt2 合并后权限未核验、无真机证据**，不得据此认为后台保活或后台下载已可用，未实测项一律标「待验证」。Android 用户提示同步见 [android-dsh.md](android-dsh.md)，更新与调度限制见 [dsh-updates.md](dsh-updates.md)。

## 多角色阅读 / 朗读验收（multi-role-reading，2027-01-02）

> 需求文档：[multi-role-reading](versions/multi-role-reading/README.md)；设计稿：[multi-role-reading 交接稿](design/modu-ui-handoff/multi-role-reading/README.md)。本需求只改 Flutter 单工程 `apps/reader`（共用 Dart 代码）＋ Android 原生 `<queries>` 清单；**没有任何一端的构建/真机运行或真实语音（flutter_tts）验收证据**，下表「验证状态」仅为本地离线测试与静态分析事实（`flutter analyze --no-pub` 最近一次 No issues found；`speech/` 底座、引擎与状态机、设置页与朗读面板定向测试通过，详见需求文档「验收标准」）。真实语音、各端构建运行一律标「待验证」，不把单测 mock 写作已验证。

| 端 | 本次改动范围 | 验证状态 | 证据/备注 |
| --- | --- | --- | --- |
| Android | 共用 Dart 侧：`speech/` 底座（含 `tts_engine.dart`、`flutter_tts_engine.dart`、`speech_controller.dart`）、`speech_panel.dart`、`reader_page.dart`、`settings_preferences_section.dart`；原生清单 `apps/reader/android/app/src/main/AndroidManifest.xml:76-85` 补 `TTS_SERVICE` `<queries>` | ⚠️ 部分验证（仅本机离线单测/widget 测试 + `flutter analyze --no-pub` 无 issue）；真机运行与真实语音 ⬜ 待验证 | 未构建 APK、未在真机/模拟器运行；`flutter_tts` 4.2.5 有 Android 插件实现（`THIRD_PARTY_NOTICES.md:106-123`）；`TTS_SERVICE` 查询见清单 `:81-84` |
| iOS | 共用 Dart 侧 | ⬜ 待验证 | 本机无 Xcode/设备；`flutter_tts` 有 iOS 插件实现，真实语音待验证 |
| Windows | 共用 Dart 侧 | ⬜ 待验证 | 有 `flutter_tts` Windows 插件实现（SAPI/WinRT），未构建、未运行、未实际发声 |
| macOS | 共用 Dart 侧 | ⬜ 待验证 | 本机无 macOS 工具链；`flutter_tts` 有 macOS 插件实现（AVSpeechSynthesizer），未构建、未实机 |
| Linux | 共用 Dart 侧 | ⬜ 待验证（**`flutter_tts` 无 Linux 插件实现**：运行时 `isAvailable()` 判定不可用 → 降级 `SilentTtsEngine` 静音跟读，只推进不发声） | 未构建、未运行；降级路径由单测 mock 覆盖，真实 Linux 运行待验证（`THIRD_PARTY_NOTICES.md:114`） |
| HarmonyOS | 未涉及（无 `flutter_tts` 鸿蒙适配，不随本需求交付） | ⬜ 待验证（本需求未构建/未运行 HAP） | 鸿蒙整体现状见上「HarmonyOS 更新（2027-01-01）」 |

> 另：`flutter_tts` 另有 Web（浏览器 `SpeechSynthesis`）实现，Web 不在六端验收矩阵内，未在浏览器运行验证。正文当前句高亮、角色着色（`castTint`）正文消费、小进度行朗读版与自动翻页已在本分支接入（`reader_page.dart`），由本机离线单测覆盖；真实语音与真机/桌面运行仍待验证，不计入本轮验收。


## 构建入口

| 入口 | 说明 |
|---|---|
| `scripts/build.ps1` | Windows / PowerShell 构建入口：`-Platform android\|ios\|windows\|macos\|linux\|harmony`，`-Mode debug\|release`，`-TargetPlatform`（透传 `--target-platform`），`-FlutterStorageBaseUrl`（覆盖 engine 制品源）。Android 构建会探测当前 `FLUTTER_STORAGE_BASE_URL` 是否含当前版本 engine 制品，缺失时自动回退官方源并告警。**Android 内置 Node 运行器构建**：Gradle preBuild 前调用 `scripts/dsh/android_node/build_android_node.py`（只依赖 Python 标准库），需要 Python 3.10+（`LEGADO_PYTHON` 或 PATH 中 `python`/`python3`）与 Android NDK（`ANDROID_NDK_HOME`/`ANDROID_NDK_ROOT`/`NDK_HOME`，或 SDK `ndk/` 目录，优先 28.2.13676358），首次构建需联网下载 nodejs-mobile `v24.24.0-0` 归档（约 75 MB，固定大小与 SHA-256）并缓存到 `LEGADO_NODEJS_MOBILE_CACHE` 或默认 `%LOCALAPPDATA%\legado-cross\nodejs-mobile`（非 Windows 为 `~/.cache/legado-cross/nodejs-mobile`），支持 `--download-only` 预取；`scripts/build.ps1` 对缺失/过低 Python 与缺失 NDK 环境变量给出警告提示。默认 ABI `arm64-v8a`/`x86_64`/`armeabi-v7a`，minSdk 24。已实测（加入内置 Node 运行器之前的旧版构建）：`pwsh scripts/build.ps1 -Platform android -TargetPlatform android-arm64` 成功（自动回退官方源，9.3s，产物存在）；Windows debug/release 构建成功（`docs/evidence/wave-6/windows.md` 第 1 节）。独立探针 APK 已在 Android 16 x86_64 AVD 验证内置 Node v24.24.0 可运行（`docs/evidence/wave-7/android-node-smoke.md`，非产品 APK）；含内置 Node 的产品 APK 全程及本轮正式安装包待验收 |
| `scripts/build.sh` | macOS / Linux / Git Bash 构建入口：`scripts/build.sh <platform> [debug\|release] [target-platform]`，逻辑与 ps1 一致。已通过 `wsl bash -n` 语法检查，未实际执行构建 |
| `.github/workflows/ci.yml` | 自动构建 CI 定义：**只在 push `main` 与手动 `workflow_dispatch` 触发发行构建**（`on` 已移除 `pull_request`），不运行测试与静态检查（`analyze-test`、`test-shards` 已删除），PR 的 5 个 debug 构建与 `pr-targets` 已删除；`main` push 按 `scripts/ci_changed_targets.py` 选择 `android`/`windows`/`linux`/`macos`/`ios`，手动 `workflow_dispatch` 的 `target` 取 `both`（`android`+`windows`，默认）/`android`/`windows`/`linux`/`macos`/`ios`/`desktop`（`linux`+`macos`）/`all`（全部五端，含 iOS）；工作流共 8 个 job（`select-targets`、`build-android-test-artifact`、`sign-android`、`build-windows-release`、`build-linux-release`、`build-macos-release`、`build-ios-release`、`build-summary`）。release 产物由 `build-windows-release`（artifact `legado-cross-windows-<版本>-<sha>`）、`build-linux-release`（`legado-cross-linux-<版本>-<sha>`，含 `legado-cross-linux-x64.tar.gz` 与 `SHA256SUMS.txt`）、`build-macos-release`（只产出 unsigned 包，artifact `legado-cross-macos-<版本>-<sha>-unsigned`，不在 `ci.yml` 内签名/公证；构建前缓存 Xcode 内容寻址 compilation cache，key 含文件 hash 与 `github.run_id`，env `FLUTTER_XCODE_COMPILATION_CACHE_ENABLE_CACHING`/`FLUTTER_XCODE_COMPILATION_CACHE_CAS_PATH`（Flutter 只转发 `FLUTTER_XCODE_` 前缀），与历史回退的 `Intermediates.noindex` 目录缓存不同）、`build-ios-release`（同样启用 Xcode compilation cache）上传，Android 正式签名另由 `android-signing.yml` 门禁；独立 `merge-checksums` job 已删除，其下载五端附件、合并并逐条校验 `SHA256SUMS.txt`、上传 `legado-cross-release-checksums-<版本>-<sha>` 的步骤内嵌到 `build-summary` 前部，`build-summary` 汇总 7 个上游 needs 并写入中文结果表。macOS 签名/公证已迁至 `.github/workflows/release-auto.yml` 的 `notarize-macos` job（`codesign` + `notarytool` + `stapling` + 重打包，结果交给 `release` job）；测试（`flutter analyze`/`flutter test`/Python `unittest`）仍在仓库中，需本地手动运行。最新实测：全量五端 run #258 端到端 6.72 min（macOS release ZIP 5.68 min / 构建 4.40 min，iOS 2.27 min / 构建 1.68 min，Android 暖缓存 2.65–3.15 min）。HarmonyOS job 仍以注释占位（`ci.yml` 内 `# build-harmony:`，需自托管 runner 带 DevEco 工具链）；注释口径过时（仍写「`apps/reader/ohos` 平台工程尚未生成」与「最新稳定 3.44.9+ohos-1.0.0，落后当前 3.50.1」），`apps/reader/ohos/` 已随 main 合入，属 Phase 3 修正范围（**待验证**）。 |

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
2. 无 `apps/reader/ohos` 平台工程：需在 Flutter-OH SDK 下执行 `flutter create --platforms ohos .` 生成（依赖第 1 项 SDK 到位），本次未生成。（**2027-01-01 同步 main 前**的探测结论；`apps/reader/ohos/` 已随 main 合入，见下节。）
3. 官方 Flutter 模板不含 HarmonyOS 平台（`flutter create --platforms` 无 `ohos`），只能用 Flutter-OH SDK。

**结论**：Flutter-OH SDK 可获取（gitcode 可达，需下载 GB 级包），但本机缺 HarmonyOS 工具链且下载需华为账号登录，**暂不可行**；`flutter build hap` 无法在本机验证。`scripts/build.ps1 -Platform harmony` 与 CI 注释占位已就绪，工具链与 ohos 工程到位后即可启用。

> 2027-01-01 更新：以上为 2026-12-23（Wave 2）旧记录，原样保留；最新结论见下节「HarmonyOS 更新（2027-01-01）」——**条件可行**（前置条件未就绪，仍标「待验证」）。

## HarmonyOS 更新（2027-01-01，检索 2026-12-29～2027-01-01）

> 说明：本节为本次研究/本机探测事实，**本轮未构建、未运行 HAP，一律「待验证」**；设计与分阶段路线见 `docs/design/platform-adaptation-layer.md`（§4.2 构建与工具链、§4.5 鸿蒙手机/2in1 专项、附录 C 参考来源）。

### 版本与工具链
- Flutter-OH 稳定线：`3.50.0+ohos-1.4.3`（上游 Flutter 3.50.0、Dart 3.14.0、最低运行 API 26.0.0），Dart 与 `apps/reader/pubspec.yaml` 的 `sdk: ^3.14.0` 对齐；Linux x64 宿主自 1.4.3 起支持。
- 其它线：CPF-Flutter/flutter_flutter 另有 `3.47.9`、`3.41.9` 等；3.41 线最低运行 API 17 但 Dart 3.9 与本项目 `sdk ^3.14.0` **不兼容**（兼容旧设备需放宽约束或维护独立分支，未决）。
- 定位差异：社区对 3.50 线的定位有「stable 自声」与「先锋预览」两种说法，**待验证**。
- 工具链：CLT 26.0.0/26.0.1（Linux x64 宿主、JDK 21）、DevEco Studio 26.0.0、hvigor/ohpm/hdc；CLT 官方下载需华为账号、无官方免登录镜像，社区镜像/重打包接需用户确认；Linux 可命令行构建 HAP。
- 本机探测（2027-01-01，b0-probe，**2027-01-01 同步 main 前**）：aarch64 Ubuntu 24.04.5（Android 内核）、8 核/14Gi 内存/530G 可用磁盘；无 `java`/`docker`/`hvigorw`/`ohpm`/`hdc`、无 Flutter-OH、当时无 `apps/reader/ohos`、无真机；Flutter-OH 源码 tag 可无凭据访问（`git ls-remote` 可达），CLT 官方下载需华为账号（`ide-commandline-get` 返回 403），CLT linux-x64 包（约 2.15GB）与 arm64 主机不匹配 → **无法本地构建/运行 HAP**。
- 2027-01-01 同步 main 后复核：`apps/reader/ohos/` 已随 main 合入（提交 `fff3497`，34 文件，含 Flutter-OH 工程骨架与 ArkTS `AppUpdateNotificationPlugin`）；`entry/src/main/module.json5` 已声明 `deviceTypes: ["phone","tablet","2in1"]`；但本机仍无 Flutter-OH/CLT/DevEco 与真机，**无法构建/运行 HAP**（HAP 构建与真机运行**待验证**）。
- 构建入口：`scripts/build.sh|ps1` 已有 `harmony` 目标；`.github/workflows/ci.yml` 的 HarmonyOS job（`build-harmony`）仍为注释占位（需自托管 runner 带 DevEco 工具链），且注释口径过时（写「`apps/reader/ohos` 平台工程尚未生成」与「最新稳定 3.44.9+ohos-1.0.0」），属 Phase 3 修正范围；本轮未启用、未改 `ci.yml`。

### 插件适配（均**待验证**）
| 依赖 | 项目现状 | 鸿蒙适配要求 |
|---|---|---|
| `path_provider` | `^2.1.6` | 需覆盖为社区版 `2.1.5` |
| `webview_flutter` | `^4.14.1` | 需 git 覆盖 `4.14.1` |
| `flutter_inappwebview` | `6.1.5` | 用 OHOS fork `6.1.5-ohos`（ArkWeb，行为待真机验证） |
| `file_picker` | `13.4.1` | 适配不确定（降级粘贴/示例导入或换 `file_selector`） |
| `crypto` / `js_interpreter` | 当前版本 | 纯 Dart，无适配成本 |
| 内嵌 dsh 运行时 | Android/Windows 可用 | 无 `nodejs-mobile` → 鸿蒙**不可行** |

### 安装与鸿蒙电脑（2in1）
- 同一 HAP 需在 `module.json5` 的 `deviceTypes` 声明 `["phone","tablet","2in1"]`，才能在鸿蒙电脑（2in1）原生安装分发；不声明只能兼容小窗（固定比例、不可最大化）或在 AGC 勾选兼容分发；`pc` 不是合法枚举值。（`apps/reader/ohos/entry/src/main/module.json5` 已声明 `["phone","tablet","2in1"]`，满足该声明要求，待构建验证。）
- 系统版本：HarmonyOS ≤4 可装 APK，HarmonyOS 5+ 只跑 HAP（APK 不能作为鸿蒙交付物）；Flutter-OH 3.50 线最低运行 API 26.0.0。
- 鸿蒙 PC 需窗口/键鼠/响应式适配（大屏拉伸与最大化、悬停/右键/滚轮/触控板/键盘焦点与快捷键）；Flutter-OH 的 PC 多窗口为实验能力（仅 2in1，需 `flutter config --enable-windowing`，Impeller Vulkan）。
- AGC：勾选设备范围需 ≤ 包内 `deviceTypes` 声明，发布后只能增加、不可缩容；功能一致可一包多端，功能有差异需分包/分项目。
- 更新：上架后只能走 AppGallery Kit `updateManager`（审核指南 §3.13 禁止绕过应用市场自动更新），不能沿用桌面式自更新；需新增 `AppUpdateInstallMethod` 值（不复用 `desktopReplace`）。

### 待对齐项（2027-01-01 同步 main 后，**待验证**）
- `entry/src/main/module.json5` 已含 `deviceTypes: ["phone","tablet","2in1"]`（满足 2in1 声明要求，待构建验证）。
- `build-profile.json5` 的 `compatibleSdkVersion/targetSdkVersion = "5.0.5(17)"` 与 Flutter-OH 3.50 线最低运行 API 26 的要求需对齐（待验证）。
- `AppScope/app.json5` 的 `versionName = 1.0.0` / `versionCode = 1000000` 未随 `apps/reader/pubspec.yaml`（`1.0.29+30`）同步（待对齐）。
- `GeneratedPluginRegistrant` 未入库：`EntryAbility.ets` 引用 `../plugins/GeneratedPluginRegistrant`，`entry/.gitignore` 忽略 `GeneratedPluginRegistrant.ets`，需 Flutter-OH `pub get`/构建生成。
- `apps/reader/ohos/.gitignore` 忽略 flutter 产物（`**/src/main/resources/rawfile/flutter_assets/`、`**/libs/**/libapp.so`、`libflutter.so`、`libvmservice_snapshot.so`）。
- 显示名/图标仍为占位：`AppScope` 的 `app_name` 与 `EntryAbility_label` 为 `legado_cross`，图标为占位资源（待与其它端口径对齐并真机验证）。
- CI `build-harmony` 仍注释占位且注释口径过时（写「`apps/reader/ohos` 平台工程尚未生成」与「最新稳定 3.44.9+ohos-1.0.0」），属 Phase 3 修正范围（本轮未改 `ci.yml`，只记入文档）。

### 结论（2027-01-01）
**条件可行**（替代 2026-12-23 的「暂不可行」）：阻塞 = 本机工具链 + 真机；`apps/reader/ohos/` 工程骨架已随 main 合入（34 文件，含 Flutter-OH 工程骨架与 ArkTS `AppUpdateNotificationPlugin`；2027-01-01 同步），`deviceTypes` 已声明 `["phone","tablet","2in1"]`，但本机仍无 Flutter-OH/CLT/DevEco 与真机，无法构建/运行 HAP——已有 ohos 工程骨架，缺 Flutter-OH/CLT 构建验证与上架；本轮只做前置准备（设计/文档/脚本/工具链探测），实装另开阶段；HAP 构建与真机运行**待验证**。用户已定目标：先出 HAP + 真机主流程，覆盖手机 + 2in1；暂不上架、不内嵌 dsh。

## 本机环境摘要（2026-12-23）
- 说明：以下路径中 `<USER_HOME>` 为已脱敏的本机用户目录前缀。
- OS：Windows 11 25H2（10.0.26200.10253）
- Flutter（PATH）：3.50.1 stable，Dart 3.14.0，位于 `<USER_HOME>\sdk\flutter-3.50.1`（Engine revision `4d35714800`）
- Flutter（scoop 侧另有 3.44.7，未采用；环境变量 `FLUTTER_ROOT` 指向该处，实际构建以 PATH 中的 3.50.1 与 `android/local.properties` 的 `flutter.sdk` 为准）
- Android SDK：`<USER_HOME>\scoop\apps\android-clt\current`，platform android-36，build-tools 36.0.0
- Android 内置 Node 运行器构建条件：Python 3.10+（`LEGADO_PYTHON` 或 PATH 中 `python`）与 Android NDK（`ANDROID_NDK_HOME`/`ANDROID_NDK_ROOT`/`NDK_HOME` 或 SDK `ndk/`）；**本机 NDK 与 nodejs-mobile 缓存状态未验证**，首次构建需联网下载约 75 MB 归档并缓存（`LEGADO_NODEJS_MOBILE_CACHE` 或 `%LOCALAPPDATA%\legado-cross\nodejs-mobile`）
- JDK：BellSoft LibericaJDK 17（`C:\Program Files\BellSoft\LibericaJDK-17`）
- Visual Studio 生成工具 2026 18.5.0，Windows 10 SDK 10.0.26100.0
- 环境变量 `FLUTTER_STORAGE_BASE_URL=https://mirrors.tuna.tsinghua.edu.cn/flutter`、`PUB_HOSTED_URL=https://mirrors.tuna.tsinghua.edu.cn/dart-pub`：pub 镜像可用；flutter 镜像**缺少 3.50.1 engine 制品**，Android 构建需用官方源（`scripts/build.ps1` 已自动处理）

## 平台能力验收规则
每个平台在标记"已验证"前，必须提供：
1. 构建命令与实际输出（成功产物路径）；
2. 启动运行证明（截图/日志/可执行文件存在）；
3. 若仅完成编译未运行，标记为"部分验证"。
