# Wave 6 跨文件功能与发布验收复核（cross-file-review）

- 日期：2026-12-23
- 复核范围：Wave 6 原计划（`docs/roadmap.md:41-51`）各项验收条件在当前代码、测试、文档与已有证据中的落点；只做代码/测试/文档/已归档证据的功能一致性与发布证据复核。
- 方法边界：只读静态复核（grep/read/glob、文件时间戳核对、对已归档截图做目视核对）。**未运行任何构建、测试、网络访问、端口探测、真实模型或 GUI 操作**；不做凭据排查、漏洞发现、独立 GUI 验收。另有一路在补 Windows GUI 证据，本报告不依赖其结果，实时进展见 [windows.md](windows.md) 与 [screenshots/windows/](screenshots/windows/)。
- **结论：Wave 6 仍为「进行中」，不应标记完成。** 已归档的 Android/Windows 运行证据早于当前三态面板与内嵌接线代码；Windows GUI 人工清单与截图未完成；`dev.example` 与正式签名待办；另发现 1 处 ServiceHost 默认值/文档/测试与「启用后强制令牌」不一致（当前生产入口不受影响）。

> **状态补记（2026-12-23 晚追加）**：§1–§6 为 19:54 前后源码时点的复核历史，原文保留不改。其后取得的独立证据（现版 Android 模拟器、历史 Windows 构建日志、外接三态手册、退出与面板/控制器测试）与各条问题的当前状态见文末「7. 复测补记」。**当前状态请以文末 7.5 状态表为准，勿将已处理的历史问题当作当前阻塞。**

## 0. 证据与源码时间线（复核基线）

| 时间（2026-12-23） | 对象 |
| --- | --- |
| 01:25:14 / 14:34:52 / 14:35:14 / 14:35:51 | [windows.md](windows.md) 记录的 debug exe 时间戳 / release exe / release 启动 / debug 启动 |
| 14:36:39 / 14:40:04 | [android.md](android.md) 记录的 debug / release APK 时间戳 |
| 14:04 / 14:44 / 15:19–15:25 / 15:33–15:34 | wave-5 l2 文档 / wave-6 windows.md 与 not-built-platforms.md / android 截图 / android.md 与 screenshots README |
| 16:02–17:29 | wave-7 探针、许可、分发、Android 探测证据 |
| **18:57 / 19:01 / 19:38 / 19:40 / 19:54** | **当前源码 mtime：`app_runtime.dart` / `main.dart` / `agent_integration_panel.dart` / `embedded_agent_host.dart` / `agent_integration_controller.dart`** |
| 21:16–21:17 | wave-7 [acceptance-k.md](../wave-7/acceptance-k.md) 与 `logs/k/`（当前代码唯一运行级证据，Dart 集成测试内 AppRuntime，非打包 exe/GUI） |

## 1. Wave 6 原计划验收条件逐项核对

| # | 原计划条件（roadmap.md） | 判定 | 依据 / 缺口 |
| --- | --- | --- | --- |
| 1 | 各平台构建产物、签名/打包流程、平台能力验收（按 platform-matrix 规则逐端取证），行 42 | **部分满足** | Android：✅ 已验证（Android 16 模拟器、非真机；release 为 debug 签名回退、不可发布），但证据对应 14:36/14:40 的旧时点代码（见 D-1）。Windows：⚠️ 部分验证（debug/release 构建与进程级启动），证据对应 14:35 旧时点代码，GUI 未做（见 D-1/D-2）。iOS/macOS/Linux：待验证（未构建，仅静态核对，[not-built-platforms.md](not-built-platforms.md)）。HarmonyOS：暂不可行（工具链/ohos 工程缺失）。签名/打包：仅 Android 有 debug 签名回退；Windows 无签名/MSIX 验证；iOS/macOS 未构建。CI（`.github/workflows/ci.yml` 六 job + HarmonyOS 注释）未实测 |
| 2 | Windows 验收先按 `docs/evidence/wave-5/l2-dsh-web.md` 第 5 节执行面板人工清单并补截图，行 43 | **未满足** | 未执行、无截图（[screenshots/README.md](screenshots/README.md):11,20,52）；且清单步骤 2「启用总开关，打开 MCP 服务」（l2-dsh-web.md:94）与现 UI 三态选择器不符（见 D-3）。另一路正补，本报告不依赖 |
| 3 | 发布前将占位组织标识 `dev.example` 替换为真实标识（Wave 6 前确定），行 44 | **未满足（发布阻塞）** | 仍存在：`apps/reader/android/app/build.gradle.kts:23,34`、`apps/reader/windows/runner/Runner.rc:92,96`、`apps/reader/linux/CMakeLists.txt:10`、`apps/reader/ios/Runner.xcodeproj/project.pbxproj:386`；roadmap.md:51 已列为待办；需真实 org 标识输入 |
| 4 | 六端（或明确标注受限端）均有构建/运行证据，未验证项如实标注，行 45 | **部分满足** | 状态标注本身诚实（roadmap.md:11,46-51；platform-matrix.md:15-20 未误标完成）；但 Windows「正常终止」口径与当前代码时点证据需修正（D-1/D-2） |
| 5 | AGENTS 验收规则：未实际构建/运行一律标「待验证」，禁止以推断代替验证 | **满足** | iOS/macOS/Linux 标「待验证」、HarmonyOS「暂不可行」，静态核对未冒充实测（not-built-platforms.md:5,16） |

## 2. 已证实缺陷（按影响）

### D-1 [高] 已归档的 Android/Windows 运行证据早于当前三态面板与内嵌接线代码
- 事实：android.md:63-64 描述「Switch『启用本机 Agent 接入』（未启用）」「点开 Switch 启用」；目视核对 [03-agent-panel.png](screenshots/android/03-agent-panel.png) / [04-agent-enabled.png](screenshots/android/04-agent-enabled.png) 确为旧单开关界面。当前代码为三态 `SegmentedButton<AgentMode>`（`agent_integration_panel.dart:490-556`，文案 :481-482），且 `main.dart:66-89`、`app_runtime.dart`（18:57）已接入内嵌宿主/清单/凭证（当前源码 mtime 18:57–19:54，见 §0）。
- 影响：Wave 6 的 Android/Windows「启动、面板、启用、持久化」证据只能证明旧代码；当前代码的运行级证据只有 [acceptance-k.md](../wave-7/acceptance-k.md)（Dart 集成测试内 AppRuntime + 真实 runtime + stub，acceptance-k.md:5-6,83-84，非打包 exe、非 GUI）。roadmap.md:67 的 Windows Wave 7 基线（debug 20.4s / release 59s / Release 冒烟）在 `docs/evidence/wave-7/` 下检索不到记录（grep `20.4|59s|冒烟` 无命中），仅为文档断言。
- 修复：用当前代码重建并重跑 Android 模拟器（三态面板、v1→v2 迁移、启用/关闭、退出）与 Windows 进程级冒烟，更新证据文件和/或新增 wave-7 基线证据；在此之前 roadmap.md:47 / platform-matrix.md:15,17 的 Android/Windows 结论应注明「对应 Wave 6 时点代码（旧单开关面板）」。

### D-2 [高] Windows「正常终止」实为强制结束，优雅退出清理路径未验证
- 事实：windows.md:52 用 `Stop-Process -Id` 终止进程，却记作「正常终止」（:69）；应用真实退出路径为 `main.dart:200` `AppLifecycleListener(onExitRequested)` → `:218-229` `runtime.close()` → `app_runtime.dart` 的 `embeddedAgentHost.close()`（5s 宽限）→ `host.close()`；acceptance-k 步骤 6（acceptance-k.md:40）只验证了测试进程内 `close()`，未经过 GUI 窗口关闭。
- 影响：主应用退出时「停 MCP/WS、停内嵌 runtime 子进程、释放端口、无残留进程」在打包产物与 GUI 路径上未实测；Android 也无优雅退出记录。
- 修复：GUI 验收补「正常关闭窗口 → 数秒内进程退出、无 `legado_cross` 与 runtime 子进程残留、1235/1236 释放」；把 windows.md:52,69 措辞改为「强制终止（Stop-Process）」，单独列出优雅退出为未验证。

### D-3 [中] 三态面板落地后，多份文档/清单仍描述旧「总开关 / 打开 MCP 服务」
- 用户文档：`docs/agent-integration.md:9,17,26,64,73,160`（「总开关」「打开总开关」）——按现 UI 应为选择「外接 dsh」。
- 验收清单：[l2-dsh-web.md](../wave-5/l2-dsh-web.md):94「启用总开关，打开 MCP 服务」；:99 截图目录指向 `docs/evidence/wave-5/screenshots/`。而 `platform-matrix.md:17`、[screenshots/README.md](screenshots/README.md):11,52、windows.md:75,83 都把 Wave 6 Windows GUI 指向该清单 → 执行者找不到控件，且归档目录与 wave-6 要求冲突。
- 其他：windows.md:77,91；roadmap.md:9,38；screenshots/README.md:32（「总开关、MCP 服务启用状态」）。`docs/design/interaction-design.md:394` 旧面板描述与 :634 三态说明并存（:634 已注明替代，建议 :394 加指引）。
- 修复：统一为「Agent 接入 → 选择『外接 dsh』（或『内嵌 dsh』）」，GUI 截图归档到 `docs/evidence/wave-6/screenshots/windows/`。

### D-4 [中] windows.md 清单里的书源夹具路径不存在
- windows.md:79 写 `scripts/agent-smoke/source_broken.json`；仓库唯一文件为 `apps/reader/test/fixtures/agent_loopback/source_broken.json`（`scripts/agent-smoke/` 仅有 `mcp-smoke.mjs`）。l2-dsh-web.md:96 的 `test/fixtures/agent_loopback/source_broken.json` 是以 `apps/reader` 为工作目录的相对路径，建议两边都写仓库全路径。

### D-5 [中] ServiceHost 默认配置/类注释/测试仍是「无令牌」，与「启用后强制令牌」及自身默认值矛盾
- `apps/reader/lib/app/service_host.dart:9-10` 类注释写「无令牌，回环匿名可访问」「tokenRequired: false」；:19-20 构造默认 `const McpServerConfig()`（token 为空）+ `DebugWsConfig(tokenRequired: false)`。
- `apps/reader/lib/services/debug_ws/debug_ws_config.dart:7` 自身默认 `tokenRequired = true`（:29-30 注释「默认开启」）→ 默认语义分裂。
- `apps/reader/test/app/service_host_test.dart:203-214`「默认配置」断言默认无令牌，固化了不安全默认。
- 生产入口 `apps/reader/lib/app/app_runtime.dart:174-183` 显式传令牌且 `tokenRequired: true`，`app_runtime_test.dart:32-56` 断言；docs/agent-integration.md:9、compat spec:33,55,62 均称「默认开启保护」。
- 影响：当前无实际暴露路径（lib 内唯一生产构造点是 AppRuntime），但新调用方若省略配置会得到匿名可访问的本地服务，且注释/测试误导。
- 修复：ServiceHost 默认改为安全（或设为 required/具名构造），同步类注释、`DebugWsConfig` 默认与 service_host_test「默认配置」用例。

### D-6 [低-中] 三态控制器边界与并发细节
- `retry()`（`agent_integration_controller.dart:377-385`）不经 `_enqueueMode`、不查 `_disposed`，且只重启本地服务不重跑 `_startEmbedded`；面板状态卡「重试」绑 `controller.retry`，嵌入错误另走 `retryEmbedded`（:388-402）。
- `_startEmbedded`（:553-575 起）只确保 `host.mcpRunning`，不确保 `debugWsRunning`：WS 端口被占时仍进入内嵌并只显示 WS 错误；回退路径依赖面板禁用，程序化并发下无排队保护。
- `_rotateToken`（:935-992）不经 `_modeQueue`，仅靠 `_busy` 与面板禁用防并发；与程序化 `setMode` 并发时可能交错。
- `_persistMode`（:1010-1025）catch 分支在生产 `FileReaderStorage`（writeString 不抛、仅置 degraded 标记）下不可达 → 降级模式下模式写盘失败静默（重启回退到旧模式）。
- 修复：`retry()` 纳入 `_enqueueMode` 或在 embedded 且存在嵌入错误时转 `retryEmbedded`；`_rotateToken` 排队；降级模式下在面板呈现存储不可持久化提示。

### D-7 [低] 文档小漂移
- windows.md:85「面板逻辑仅由 `agent_integration_panel_test.dart` 覆盖（见 Wave 5 证据）」过时：现有 controller 测试 :835-1150、contract 测试、panel 测试 28 项、embedded gate 测试。
- screenshots/README.md:9-10 对 03/04 的描述对应旧 UI。
- roadmap.md:67 的 Windows Wave 7 基准与 Release 冒烟无落盘证据（见 D-1）。

## 3. 未验证项（不得以静态/测试推断替代）

- **Windows GUI 人工清单**（按三态修订后）：启动 → Agent 接入选「外接 dsh」→ 复制 Token → `scripts/start-dsh-agent.ps1` → dsh 修复书源 → 面板确认草案 → 搜索/加入书架/阅读 → 重启复验持久化；含正常关闭窗口的退出清理。另一路进行中，实时链接：[windows.md](windows.md)、[screenshots/windows/](screenshots/windows/)。
- **当前代码（19:54 后）的打包产物**：Windows debug/release exe 启动与退出；Android APK 的启动、三态面板与迁移。
- **Android**：三态 UI、`reader.agent.v1`→`v2` 真机/模拟器迁移、启用→关闭→再启用、退出清理；ARM 真机。
- **内嵌模式 UI 交互**：gate 横幅、会话页、模型配置对话框、审批/提问点击（acceptance-k.md:82-84 已注明未点击自动化）；真实模型、真实 API Key。
- **iOS / macOS / Linux** 构建与运行；**HarmonyOS**；**CI 实跑**（ci.yml 未实测）；**正式签名**（Android `key.properties`/keystore，Windows 签名/MSIX）。
- **UI 对比度/层级目检**（roadmap.md:9 列为 Wave 6 待办），无证据。
- **测试缺口（非功能缺陷）**：无面板 widget 级点击 `SegmentedButton` 切换 external/embedded 的测试（三态切换仅控制器 fake 测试）；无 embedded 状态/进度/错误/重试 UI 的 widget 测试；无退出流程测试。

## 4. 静态/已有证据已满足项

- **三态与迁移实现**：`agent_model_config.dart` 的 `AgentModeSettings`（`reader.agent.v2` 含 `mode`）；`agent_integration_controller.dart:316-354` `init()`（v1 `enabled:true`→external 并启动本地服务、写 v2 删 v1；false→off；损坏 v2 不回落 v1）、`:358-370` `setMode`、`:414-453` `_applyMode`、`:553-735` `_startEmbedded`（清单/定位/安装/配置/凭证/启动或重启，错误脱敏）。
- **测试覆盖**：controller 测试 :835-1150（迁移、内嵌启动/安装失败脱敏/平台不匹配/重试/离开 embedded 释放 chatController/并发串行、幂等）；contract 测试；panel 测试 28 项（Wave 5 草案卡、覆盖/删除确认、令牌查看/复制/轮换仍全量保留；:1513-1536 未初始化时模式选择禁用）；`app_runtime_test.dart`（初始不监听且 `tokenRequired=true`、重启后书源/草案/令牌一致、close 幂等且先关内嵌宿主）。
- **MCP/WS 数据路径兼容**：external 模式下 MCP 1236/WS 1235 行为与 Wave 5 一致（`app_runtime.dart:174-183` 强制令牌），Wave 5 面板草案流程未被删除；embedded 模式由同一 MCP/WS 承载；Web API 1234 仍未实现（长期限制）。
- **真实内嵌链路**：acceptance-k 6 步全过（真实 runtime 0.3.0-rc.2 + 真实 App 接线 + 本地 stub；草案经 MCP 保存/调试 → App 确认 → 解析 → stopAndRestart → close 无残留、假 Key 不落 DSH_HOME）。
- **平台配置静态核对**（与 not-built-platforms.md 一致，复核源码）：`ios/Runner/Info.plist:29-33` ATS 本地网络；`macos/Runner/Release.entitlements:5-10`、`DebugProfile.entitlements:5-12`；`linux/CMakeLists.txt:7,10`；`android/app/build.gradle.kts:23,34`（占位）；`windows/runner/Runner.rc:92,96`（占位）。
- **构建入口/CI 定义**：`scripts/build.ps1` 六端、`scripts/build.sh` 同构（仅 `bash -n` 检查）、`ci.yml` 六 job + HarmonyOS 注释（未实测）。
- **状态标注诚实性**：roadmap.md:11,46-51、platform-matrix.md:15-20 均未将 Wave 6 标为完成，受限端与未验证项有标注。

## 5. 建议修复优先顺序

1. **P0（发布阻塞）**：替换 `dev.example` 与落实正式签名（需真实 org 标识与 keystore 输入；位置见 §1 第 3 项）。
2. **P0（证据时效）**：用当前代码重跑 Android 模拟器与 Windows 进程级启动/优雅退出证据，更新 android.md / windows.md（含修正「正常终止」口径，D-1/D-2）；补 roadmap.md:67 基线证据落盘。
3. **P0（Windows GUI）**：按三态修订 l2-dsh-web.md 第 5 节（D-3/D-4）后执行人工清单并补 `docs/evidence/wave-6/screenshots/windows/`（另一路），完成后同步 windows.md、screenshots/README.md、platform-matrix.md、roadmap.md。
4. **P1（文档一致）**：同步三态措辞：agent-integration.md:9,17,26,64,73,160；l2-dsh-web.md:94,99；windows.md:77,79,85,91；screenshots/README.md:9-10,32；roadmap.md:9,38；interaction-design.md:394。
5. **P1（代码）**：ServiceHost 安全默认/注释/测试（D-5）；控制器 `retry`/`_rotateToken` 排队与降级提示（D-6）。
6. **P2（测试）**：补面板三态点击、embedded 状态/错误/重试 UI、退出流程测试。

## 6. 复核方法与局限

- 复核基于当前工作区快照（2026-12-23，非 git 仓库）；证据与源码先后关系用文件 LastWriteTime 判定，截图 03/04 做目视核对。
- 未执行构建/测试/运行/GUI，未联网；因此「已满足项」仅指静态代码与既有测试/证据层面成立，不能替代实测；「未验证项」不得由静态推断替代。
- 本报告不修改源码与其他文档，不重复另一路 Windows GUI 验收；Wave 6 完成判定以补充实测证据后为准。

## 7. 复测补记（追加，不覆盖原审查记录）

- 追加时点：2026-12-23 晚（相关证据产出 21:59–22:34 之后）。
- 性质：只读对应性补记。把 §1–§6（源码 19:54 前后时点）记录的问题与之后由其他独立任务已取得的证据、产物、用例逐项对应，更新当前状态。**本轮未重新运行任何构建、测试、模拟器、GUI 或网络访问**，未访问其他正在运行的验证任务的临时目录、模型验收或窗口验证结果；测试计数为相关任务回传的实测结果，本轮只核对测试文件、用例位置与相对链接。
- 只读范围：`AGENTS.md`、[android-current.md](android-current.md)、[windows-build.md](../wave-7/windows-build.md)、[l2-dsh-web.md](../wave-5/l2-dsh-web.md)、`apps/reader/lib/main.dart`、`agent_integration_controller.dart`、`agent_chat_controller.dart` 及对应测试（`apps/reader/test/features/reader/` 下 controller / 聊天 / 页面 / 对话框 / gate / panel 测试与 `apps/reader/test/app/app_exit_test.dart`）。

### 7.1 Android 现版模拟器证据与快照/修订差异（对应 D-1）

- **§1–§6（21:59 快照）**：`android-current.md` §1–§6 记录临时包 `dev.example.legado_cross.wave6verify`（仅临时快照加 `applicationIdSuffix`，主工作区未改）在 `legado_test`（Android 16/API 36，x86_64）上的完整实测：三态面板（`关闭` / `外接 dsh` / `内嵌 dsh`）、外接开→关→再开（端口 1235/1236 与选中态一致）、`force-stop` 后重启持久化、内嵌按设计报错「当前平台暂无内嵌 Agent 运行时（仅提供 Windows x64）」、无凭据探测 401/404。截图 8 张已归档至 [screenshots/android-current/](screenshots/android-current/)（01–08，见 `android-current.md` §4）。
- **快照 vs 修订**：21:59 快照为 131 文件旧口径指纹 `594d82e9…bb020f`（含 8 条 `ephemeral` 符号链接）；测试期间并行修改了 `agent_integration_controller.dart`（`584f3b29…`→`a44fdd6a…`）与 `agent_chat_controller.dart`（`f11163fa…`→`122d6ec7…`）**未进入该安装包**。§7（22:17–22:27）在 controller 再次修订后（controller `0333a7cc…`，mtime 22:15:39；chat controller `122d6ec7…`，mtime 22:09:38）以 clean 口径 123 文件指纹 `6566588b…f68fce` 重新打包补测，相对 21:59 仅差这两个 controller，其余 121 文件一致。
- **§7 实际覆盖边界**：仅「关闭 → 外接 → 关闭 → 再外接 → 重启恢复 → 关闭 → 重启仍关闭」的 9 个观察点，面板选中段 / MCP·WS 状态药丸 / 端口监听 / 存储 `mode` 四者全部一致；**未点内嵌 dsh、未重测书架与阅读、未做网络探测与令牌操作、未新增归档截图**（`screenshots/android-current/` 仍为 8 张）；补测为同后缀**全新安装**，**未覆盖 `reader.agent.v1`→`v2` 迁移与旧包升级路径**；结论只对 clean 指纹 `6566588b…` 负责（补测窗口内主工作区 `lib/` 无变化）。
- 因此 D-1 中「Android 缺当前三态代码运行证据」已被上述证据取代，但上列未覆盖项与原 §5 局限仍成立。

### 7.2 新增/补测用例与测试结果（对应 D-6、D-7）

- 控制器修订（`agent_integration_controller.dart`）：`_modeExplicitlySet`（:191）、`_modeQueue` / `_enqueueMode`（:203、:420-427）；`setMode` 入队（:358-370）、`retry()` 入队并在内嵌模式重跑 `_startEmbedded`（:381-400）、`retryEmbedded` 入队（:403-417）、`_rotateToken` 入队（:960-962）；降级提示（:1056-1057「存储不可持久化：模式可能无法在重启后保留」）。
- 已确认的新增用例：controller 队列与提示 2 项——`agent_integration_controller_test.dart:427`（`setMode` 进行中 `rotateMcpToken` 排队不丢弃、令牌写回宿主）、`:447`（`isDegraded` 时提示模式可能无法在重启后保留，`actionError` 为该文案）；面板交互 3 项——`agent_integration_panel_test.dart:1826`（实点分段按钮：关闭→内嵌→外接→关闭，宿主调用与状态对应）、`:1886`（安装中进度条与文案，完成后自动就绪并收起）、`:1962`（定位失败显示脱敏错误与重试，点重试后恢复就绪），面板测试数由 28 增至 31。另见同文件 `:1194`（并发 `setMode` 串行）、`:1222`/`:1242`（`retry` 内嵌重跑与串行）、`:1275`（dispose 后不再拉起内嵌宿主）、`:1300`（仅调试 WS 失败仍按 MCP 可用启动）。
- 回传测试结果（本轮未重跑）：控制器 + 聊天 controller / 页面 / 对话框 / gate 共 **168 通过** = `agent_integration_controller_test.dart` 40 + `agent_chat_controller_test.dart` 77 + `agent_chat_page_test.dart` 14 + `agent_chat_dialog_test.dart` 21 + `embedded_agent_gate_test.dart` 16（此前已报的 117 项已含在内）；`agent_integration_panel_test.dart` 另 **31 通过**。以上说明 D-6 的排队与降级提示、§3「测试缺口」中的面板三态实点与内嵌状态/进度/错误/重试 UI 已有用例覆盖；但均为 fake 宿主/运行时或 widget 测试，不等于打包产物或整机实测。

### 7.3 `app_exit_test.dart` 两项通过：实际覆盖与不可扩大之处（对应 D-2）

- 两项用例（`apps/reader/test/app/app_exit_test.dart:124`、`:163`，回传均通过）：走真实 `main()` → `_BootstrapApp` → `_ReaderRoot` 回调链（`main.dart:166-174`），仅重定向 `path_provider` 到临时目录，不启动本地服务/模型、不联网。
  1. `:124`：模拟引擎可取消退出消息 `System.requestAppExit(type: 'cancelable')` → `AppLifecycleListener(onExitRequested)`（`main.dart:200`）→ `_handleExitRequested`（:218-221）→ `runtime.close()`（:225），返回 `exit` **之前**运行时已关闭（以 `FileCookieStore.flush()` 抛出 `AtomicJsonStore 已关闭` 为观测点）；第二次重复请求不报错、仍返回 `exit`（重复关闭幂等）。
  2. `:163`：卸载应用根触发 `_ReaderRoot.dispose`（`main.dart:232-236`：`_lifecycle.dispose()`、`agentController.dispose()`、`unawaited(_closeRuntime())`）后存储关闭；随后退出请求仍返回 `exit` 且无异常，说明 `AppLifecycleListener` 已取消订阅，不再触碰已释放监听器。
- **实际证明的**：真实 Flutter 侧可取消退出消息路径会等到 `runtime.close()` 完成后才返回 `exit`；默认 `off` 状态下能以存储关闭为观测点确认运行时关闭；重复退出请求幂等；`dispose` 后取消退出订阅且无异常。
- **不能扩大为**：① 无异常不等于所有监听器/所有子系统必然已退订或已停止——测试只观测 `cookieStore` 关闭，未启用 Agent 接入，未启动 MCP/WS 或内嵌 runtime；② 不能证明**打包 exe 的窗口关闭**或 Windows **系统级关窗**；③ 不能证明 **Agent 开启（外接/内嵌）状态**下退出时 1235/1236 释放与 runtime 子进程无残留。

### 7.4 Windows 构建证据与外接三态手册（对应 D-1/D-2/D-3/D-4）

- [windows-build.md](../wave-7/windows-build.md) 已补为历史日志整理（19:24–20:28 时点，非当下复测）：debug/release 构建成功（4 份构建日志，判断刷新看 `data/app.so` 与 `flutter_assets` 时间而非 exe 时间）、`analyze.log` No issues found、Release 进程级冒烟字段（存活/响应/标题/无子进程/1234–1236 无监听/未建内嵌宿主目录/收尾无残留/无应用错误事件）。
- **口径已明确**：冒烟收尾采用强制结束（`Stop-Process` 一类），**强杀不代表正常关窗**，不经过 `onExitRequested` → `runtime.close()` → `embeddedAgentHost.close()` 优雅退出路径；`REMAIN_COUNT=0`、`APP_ERROR_EVENTS=0` 只说明强杀后无残留与无应用错误事件（`windows-build.md:47-49`）。历史 `windows-build.md` 还列明未验证项：优雅退出与 GUI 级退出、三态面板与内嵌 GUI 操作、外接闭环与真实 dsh GUI 会话、真实模型/Key、正式签名/MSIX、整理时点之后的当前代码重跑。
- [l2-dsh-web.md](../wave-5/l2-dsh-web.md) §5 已按三态修订（:93-101）：步骤 2/4/7 改为现行三态选择器与全路径夹具 `apps/reader/test/fixtures/agent_loopback/source_broken.json`，明确现行无总开关/无单独「打开 MCP 服务」、无 1234 管理页，截图归档目录指向 `docs/evidence/wave-6/screenshots/windows/`；§1–§4 的 Wave 5 headless 闭环结论保留原样。
- **Windows GUI 与系统级关窗**：属另一路进行中的验收，本文与 §1–§6 均不预判其通过与否，以 [windows.md](windows.md) 后续记录为准（[screenshots/windows/](screenshots/windows/) 归档状态同样以该记录为准）。

### 7.5 各原条目当前状态（以此表为准）

| 原条目 | 当前状态 | 依据 / 仍存缺口 |
| --- | --- | --- |
| §1 #1 各平台构建/签名/验收 | 仍**部分满足** | Android 模拟器现版已实测（`android-current.md` §1–§7，临时测试包、非真机）；Windows 仅历史构建日志 + 进程级强杀冒烟（`windows-build.md`）；iOS/macOS/Linux 待验证、HarmonyOS 暂不可行、CI 未实测（原判） |
| §1 #2 / D-3 GUI 清单与三态措辞 | 手册**已修订**，GUI **未验证** | `l2-dsh-web.md` §5 已改三态；`windows.md`、`screenshots/README.md`、`agent-integration.md`、`interaction-design.md`、`roadmap.md` 等其余文档不在本轮范围，状态未随本轮更新；Windows GUI 执行与截图以 [windows.md](windows.md) 后续记录为准 |
| §1 #3 `dev.example` 与正式签名 | **仍为发布阻塞（未处理）** | 占位仍在 `android/app/build.gradle.kts:23,34`、`windows/runner/Runner.rc:92,96`、`linux/CMakeLists.txt:10`、`ios/Runner.xcodeproj/project.pbxproj:386`；`.wave6verify` 是临时测试包名，非正式标识/签名；Windows 冒烟非正式签名/MSIX |
| D-1 证据时效 | **已部分处理** | Android 现版三态（21:59 快照 8 图 + §7 修订后 9 观察点）取代旧证据；Windows 侧只有历史时点日志，整理后当前代码未重跑；旧包/旧 `reader.agent.v1`→`v2` 真实迁移仍未验证 |
| D-2 Windows「正常终止」口径 | **口径已修正，优雅退出未在打包产物验证** | `windows-build.md:47-49` 明确强杀不代表正常关窗；`app_exit_test.dart` 2 项通过仅覆盖 Flutter 侧可取消退出消息与默认 off、cookieStore 观测点（见 7.3），不代表打包 exe / 系统级关窗 / Agent 开启状态；GUI 以 [windows.md](windows.md) 为准 |
| D-4 夹具路径 | **手册已修正** | `l2-dsh-web.md:98` 已写仓库全路径；`windows.md` 是否同步不在本轮只读范围 |
| D-5 ServiceHost 默认值 | **未处理（原记录有效）** | 本轮未涉及该文件；当前生产入口仍显式传令牌，结论同 §2 D-5 |
| D-6 控制器边界与并发 | **已处理（测试级）** | 见 7.2：队列化、`_modeExplicitlySet`、降级提示及对应用例通过；仍属 fake/单元与 widget 测试，不等于整机/打包产物验证 |
| D-7 文档小漂移 | **部分处理** | Windows 历史日志已落盘 `wave-7/windows-build.md`；面板测试数更新为 31；`screenshots/README.md`、`roadmap.md:67` 基准等未在本轮核对 |
| §3 测试缺口（面板三态实点、内嵌状态/进度/错误/重试 UI、退出流程） | **已有用例** | 面板 3 项（7.2）与退出 2 项（7.3）通过；内嵌 UI 仅 widget/fake 端口，真实模型与真实 GUI 点击仍未验证 |
| 正式包标识/签名、其他平台、真实模型与 API Key、UI 对比度目检 | **未验证/未处理** | 不因本轮补记扩大结论 |

### 7.6 相对链接核对

- 本文 §0–§6 既有相对链接目标均存在：`windows.md`、`android.md`、`not-built-platforms.md`、`../wave-5/l2-dsh-web.md`、`../wave-7/acceptance-k.md`、`screenshots/README.md`、`screenshots/windows/`、`screenshots/android/03-agent-panel.png`、`screenshots/android/04-agent-enabled.png`。
- 本轮新增/引用的链接同为既有路径：`android-current.md`、`windows-build.md`（即 `../wave-7/windows-build.md`）、`../wave-5/l2-dsh-web.md`、`windows.md`、`screenshots/android-current/`（8 张截图）、`screenshots/windows/`。
- 未修改其他文件、未提交 git；原 §0–§6 文本仅顶部加了一条指向本节的状态补记。

### 7.7 后续进展（Windows 隔离补测，2026-12-23）

> 以下为后续补记，不改动 §0–§6 历史结论。

- 外接模式：沙箱面板「外接 dsh」→「关闭」启停 App 自有 MCP / 调试 WS（`port: 0`，系统分配临时回环端口）通过；未连接真实外部客户端（`windows.md` §7）。
- 正常关窗：沙箱 Release 的 `off` / 外接两种变体 `WM_CLOSE` 观测到走 `onExitRequested` → 清理后自然退出，§6.4「不回调」的推断据此更正；未做原版人工签字、内嵌模式实际关窗或其它退出路径（`windows.md` §8）。
- 内嵌关闭：独立 `AppRuntime` 内嵌 `stopAndRestart`、两代 dsh 进程退出、关闭后实际两端口重绑通过（`../wave-7/embedded-shutdown.md`），不代表原真实模型历史报告的回填。
- 证据链接：`windows.md`、`../wave-7/embedded-shutdown.md`、`screenshots/windows/`（`08-agent-external.png`、`09-agent-off.png`、`close-window-probe-r2.log`、`close-window-probe-r2.json`）。
