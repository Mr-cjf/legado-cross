# 路线图（Wave 2–7）

> （2026-12-25 更新）Wave 1–5 已完成（Wave 5 见下方章节；L1 离线与 L2 真实 dsh headless 自动化均有证据，GUI 人工路径待人工复验）；Wave 6 发布验收进行中（Android 模拟器已验证、Windows 部分验证（沙箱脚本 GUI、外接启停与关窗补测完成，原版人工签字仍缺）、iOS/macOS/Linux 待验证、HarmonyOS 暂不可行）；Wave 7 内嵌 dsh Agent 宿主 Windows 实现 + 本地 stub 及真实官方 DeepSeek 模型（`deepseek-v4-flash`）单次自动验收已完成（真实模型局限：非 GUI 人工操作、单次单样本，多样本/真实网站/质量未系统验证），见文末；Wave 7 验收后新增 Windows x64 受管运行时应用内独立更新/回退，已通过两版受管更新独立测试（`docs/evidence/wave-7/windows-update-smoke.md`：真实官方 0.2.2rc2→0.3.0rc2 wheel，夹具旧基线，仓库基线仍 0.3.0rc2）；Android 改为单 APK 内嵌 dsh 路线（随包 digidem/nodejs-mobile v24.24.0-0 / Node v24.24.0，官方 npm 纯 JS `@deepseek-ai/dsh` 走 `sdk-minimal`；rc.3 锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已落盘，当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留）；支持独立检查更新与回退；用户不另装任何服务、无配对，模型在应用内配置并可恢复默认 `DEEPSEEK_API_KEY` 凭据（不迁移/不删旧 Key），进程内可切换会话，重启后本地记录可看但上下文不可恢复、需新建会话，SDK 仅接阅读 MCP），**Android 16 x86_64 模拟器专用 debug 入口已通过（`docs/evidence/wave-7/android-single-app-smoke.md`），正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）**，不构成官方 Android/iOS 支持；另有多模型配置档案与按档案隔离的本地 API Key 作为 `1.0.2+3` 试用版候选已合入本地 `main`（2026-12-25 本地合并，未推送；密钥隔离修复 `c5eb3c0` 与读取失败守护/接口地址变更统一判定修复 `6ff7256` 已在其中，本地验证通过（main `2189e0b` 基线记录通过 2057/跳过 9/失败 0），`1.0.2+3` 试用版候选尚未发布，见文末）；以往 Android 模拟器证据（旧版阅读/三态面板、独立 Node 探针）与旧 Termux + 伴侣/PRoot 实验不作本路线验收依据。见 [dsh-updates.md](dsh-updates.md)、[android-dsh.md](android-dsh.md)、[android-js-dependencies.md](evidence/wave-7/android-js-dependencies.md)：
> - Wave 1：项目骨架初始化（根目录、文档、Flutter 工程 `apps/reader`、基础验证）。
> - Wave 2：跨平台可行性评估、兼容规范（`docs/compat/legado-compat-spec.md`）、交互设计（`docs/design/interaction-design.md`）。
> - Wave 3：纯 Dart 书源引擎（3A 契约/模型、3B 规则执行引擎与 HTTP/Cookie 实现、3C 书源解析层，统一由 `apps/reader/lib/core/legado_core.dart` 导出）。
> - Wave 4：阅读器（`apps/reader/lib/features/reader`，本地持久化）、MCP Server（`lib/services/mcp`，1236 `/mcp`，15 工具）、调试 WebSocket（`lib/services/debug_ws`，1235），并由 `lib/app/service_host.dart` 的 `ServiceHost` 在应用启动时装配启动、退出时释放。
> - Wave 5：外置 dsh Agent 接入闭环（「Agent 接入」面板与草案流程、`scripts/start-dsh-agent.ps1` + patch 模板、MCP token 鉴权/Host-Origin 校验、调试 WS 令牌鉴权；L1 离线集成 8/8、L2 真实 dsh 自动化闭环通过，证据见 `docs/evidence/wave-5/`）。
> 已知限制：JS 规则走 `JsEvaluator` 桩（MCP `eval_js` 为桩）；`proxy`/`dnsIp` 暂不支持；Web API 1234 未实现；MCP 无 SSE / Resources / notifications；调试 WS 的 `/rssSourceDebug` 为占位；本地服务默认仅监听回环地址且 Agent 接入总开关默认关闭；MCP 与调试 WS 启用后强制令牌保护（MCP 无令牌请求返回 401，调试 WS 握手令牌不匹配返回 403）；`debug_source` 的取消（`notifications/cancelled`）在阶段边界生效，单阶段内最长延迟至该阶段超时或 HTTP 返回；Wave 6 的部分 UI 对比度/层级目检需人工复核（faint/muted 色阶接近、disabled 色）；Windows 桌面 GUI 已由隔离沙箱脚本完成部分流程、Flutter 渲染截图与外接启停/关窗补测，原版窗口人工签字与 OS 窗口截图仍缺。
> 以下为后续波次的任务与验收条件摘要，详细计划在各 Wave 启动时补充。
> Wave 6（发布验收）**进行中**：Android 模拟器已验证（旧版见 `android.md`，现版三态面板见 `android-current.md`）、Windows 部分验证（隔离沙箱脚本 GUI 与 Flutter 渲染截图部分完成，外接启停与关窗补测通过，原版人工签字与 OS 窗口截图仍缺）、iOS/macOS/Linux 待验证、HarmonyOS 暂不可行；证据见 `docs/evidence/wave-6/`（`android.md`、`android-current.md`、`windows.md`、`not-built-platforms.md`、`screenshots/README.md`）。
> Wave 7（内嵌 dsh Agent 宿主）**Windows 实现、本地 stub 验收与真实模型单次验收已完成**（2026-12-23）：共享契约、内嵌 stdio 宿主 `SdkAgentHost`、runtime 下载/校验/安装、配置/凭据/会话存储、会话 UI 与三态模式均已落地；7K 以真实官方 runtime 0.3.0-rc.2 + 真实 App 内嵌接线 + 本地模型 stub 自动验收 6 步全过，证据 `docs/evidence/wave-7/acceptance-k.md`；7M 以 Windows x64 真运行时 `0.3.0-rc.2` + 官方 DeepSeek（`deepseek-official` / `deepseek-v4-flash`）自动验收 6 步全过（两个会话运行事件核实模型；1 次 prompt 即产生 verified 草案并经 App 本地控制器确认 applied；重启后会话恢复、书源保留并续聊），证据 `docs/evidence/wave-7/acceptance-real-model.md`、`logs/real/`、`sdk-model-options.md`；局限为非 GUI 人工操作、单次单样本，多样本/真实网站/质量未系统验证。Windows x64 另支持应用内 runtime 独立更新/回退，已通过两版受管更新独立测试（`docs/evidence/wave-7/windows-update-smoke.md`，夹具旧基线，仓库基线仍 `0.3.0rc2`）；Android 内置 PRoot 路线因合规阻塞未采纳；其后改为 Android 单 APK 内嵌 dsh 路线（随包 Node v24.24.0 + 官方 npm 纯 JS `sdk-minimal`，rc.3 锁清单已落盘：当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留）；模型凭据可恢复默认 `DEEPSEEK_API_KEY`（不迁移/不删旧 Key），进程内可切换会话，重启后本地记录可看但上下文不可恢复、需新建会话；Android 16 x86_64 模拟器专用 debug 入口已通过，正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）（`docs/evidence/wave-7/android-single-app-smoke.md`），不构成官方 Android 支持，iOS 不承诺，见 [android-dsh.md](android-dsh.md)、[android-js-dependencies.md](evidence/wave-7/android-js-dependencies.md)）；旧 Termux + 伴侣与 PRoot 探针不作验收依据。iOS/macOS/Linux/HarmonyOS 应用内嵌未构建/未验证。

## Wave 2：跨平台可行性 ‖ 兼容规范 ‖ 交互设计
- **跨平台可行性**：验证六端（Android/iOS/Windows/macOS/Linux/HarmonyOS）工具链与最小可运行工程；评估 HarmonyOS 的 Flutter 适配路径。
- **兼容规范**：整理 Legado 书源 JSON 格式的公开字段与规则类型，形成本项目独立的兼容规范文档（净室，不抄上游代码）。
- **交互设计**：输出书架、发现、搜索、阅读器、书源管理、设置的信息架构与低保真稿。
- 验收：可行性报告 + 兼容规范文档 + 交互设计文档评审通过；HarmonyOS 路径有明确结论。

## Wave 3：书源引擎与书籍解析
- 实现纯 Dart 书源引擎：书源模型、规则求值（JSONPath/正则/XPath/CSS/JS 策略）、HTTP 适配、搜索/发现/详情/目录/正文。
- 书籍解析与缓存、错误隔离、单元测试覆盖核心规则类型。
- 验收：用公开示例书源完成"搜索 → 详情 → 目录 → 正文"端到端链路，测试通过。

## Wave 4：阅读器 ‖ MCP Server ‖ 调试 WebSocket
- 阅读器：排版、翻页/滚动、主题、进度保存、目录跳转。
- MCP Server：回环 1236 端口 `/mcp`，15 个工具。
- 调试 WebSocket：回环 1235 端口，实时日志与调试会话。
- 验收：阅读器可用；MCP 工具可被外部客户端调用；调试 WS 能推送执行日志。

## Wave 5：外置 dsh Agent 闭环 — 已完成（L1 已验证；L2 已验证-headless 自动化，Windows GUI 人工签字并入 Wave 6 待办）
- 外置 dsh Agent 通过 MCP + 调试 WebSocket 接入，完成"生成/修复书源 → 调试 → 验证"闭环。
- 验收：演示一个书源从调试到可用的完整闭环流程。
- 状态（2026-12-23）：
  - 代码与脚本：Agent 接入面板、草案生命周期、MCP 15 工具、调试 WS、token 鉴权、`scripts/start-dsh-agent.ps1`、`scripts/dsh/legado.patch.example.yml`、`scripts/agent-smoke/mcp-smoke.mjs`、`docs/agent-integration.md`。
  - L1（离线回环集成）：8/8 用例通过，全量 672 测试通过，`flutter analyze` 0 问题；证据 `docs/evidence/wave-5/l1-offline.md`。
  - L2（真实 dsh `0.3.0-rc.3`）：headless profile + 临时真实 patch + 真实 `AppRuntime`/`ServiceHost`（端口 0、随机 token）完成闭环——Agent 用 `mcp__legado__save_source`/`debug_source`/`get_http_logs`/`get_http_log` 定位并修正目录选择器（revision 2 验证 4 阶段通过），再经与面板同一 `confirmDraft` 命令落库，搜索/目录/正文解析与重启持久化均通过；dsh 退出 0、耗时约 23s；证据 `docs/evidence/wave-5/l2-dsh-web.md`。
  - 待人工：Windows 桌面 GUI 面板点击路径（切到「外接 dsh」→复制 token→`scripts/start-dsh-agent.ps1`→dsh 会话修复→面板底部「书源草案」确认→阅读→重启），清单见 `docs/evidence/wave-6/windows.md` 第 4 节（按三态模式订正自 `docs/evidence/wave-5/l2-dsh-web.md` 第 5 节）；沙箱脚本已部分覆盖并补测外接启停与关窗（`windows.md` §7/§8），未连真实外部客户端、未做内嵌实际关窗，原版窗口人工签字仍缺。
  - 限制：L2 自动化目标站为本地回环夹具站点；JS 规则桩、proxy/dnsIp 不支持、Web API 1234 未实现、`/rssSourceDebug` 占位、MCP 无 SSE/Resources/notifications、本地服务仅回环。

## Wave 6：六端发布验收
- 各平台构建产物、签名/打包流程、平台能力验收（按 `docs/platform-matrix.md` 规则逐端取证）。
- Windows 验收按 `docs/evidence/wave-6/windows.md` 第 4 节（三态模式订正版人工清单）补原版窗口人工签字与 OS 窗口截图；隔离沙箱脚本化 GUI、Flutter 渲染截图及外接启停/关窗补测（同上第 6–8 节）不能替代人工签字。
- 发布前将占位组织标识 `dev.example` 替换为真实标识（Wave 6 前确定）。
- 验收：六端（或明确标注受限端）均有构建/运行证据，未验证项如实标注。
- 当前状态（2026-12-23，进行中）：
  - **Android**：✅ 已验证（基于 Android 16 无窗口模拟器，非真机）。旧版记录（`android.md`，旧单开关面板/旧包）：构建 debug/release、安装启动、主要 UI 流程、启用态令牌持久化、设备上 MCP 15 工具握手/鉴权负例、调试 WS 子协议握手 101；release 走 debug 签名回退，不可发布。现版三态面板（隔离临时包，`android-current.md`）：debug 构建安装启动、书架/阅读、外接 dsh 模式本地服务启停与持久化、模式一致性；当次内嵌 dsh 按设计提示「当前平台暂无内嵌 Agent 运行时（仅提供 Windows x64）」，不下载、不启用 PRoot（既有 Android 实测为旧版阅读流程与独立探针，不代表后续 Android 单 APK 内嵌 dsh 路线已验收，见 [android-dsh.md](android-dsh.md)）。真机、带令牌 MCP/WS 实连、草案确认保存与 Agent 对话页未验证。证据 `docs/evidence/wave-6/android.md`、`docs/evidence/wave-6/android-current.md` 与对应截图目录。
  - **Windows**：⚠️ 部分验证——debug/release 构建、进程级启动、窗口标题已验证；隔离沙箱脚本驱动的 GUI 流程与 Flutter 渲染截图（两轮共 12 张；历史首轮 10 张）部分完成。外接模式：面板「外接 dsh」→「关闭」启停 App 自有 MCP/调试 WS 通过（端口 0，系统分配临时回环端口，未连真实外部客户端）；沙箱 Release 的 `off`/外接两种 `WM_CLOSE` 观测到等待清理后自然退出（`windows.md` §7/§8）。内嵌：独立 `AppRuntime` 启停/重启、两代 dsh 子进程退出与实际两端口释放通过（`docs/evidence/wave-7/embedded-shutdown.md`），不代表原真实模型历史报告回填；内嵌模式实际 GUI 关窗已补测通过（`windows.md` §9：独立临时沙箱 Release 预置 embedded + 只读离线 runtime，`embeddedReady=true`、dsh 子进程存活时 `CloseMainWindow()` → `onExitRequested` 等待 `AppRuntime.close()` → 自然退出 exitCode=0，dsh 子进程与两个临时端口释放并独立重绑成功，占位模型端点 0 请求；未覆盖对话进行中退出、Alt+F4/强杀，非原版人工关窗）。**原版窗口人工签字与 OS 窗口截图仍缺**。证据 `docs/evidence/wave-6/windows.md` 第 6–9 节、`docs/evidence/wave-6/screenshots/windows/`（含 `close-embedded.json`）、`docs/evidence/wave-7/embedded-shutdown.md`。
  - **iOS / macOS / Linux**：待验证（本机无对应工具链，静态配置核对见 `docs/evidence/wave-6/not-built-platforms.md`）。
  - **HarmonyOS**：❌ 暂不可行（缺 HarmonyOS 工具链与 ohos 工程，详见 `docs/platform-matrix.md`）。
  - 发布前仍待办：替换 `dev.example` 占位标识、补齐正式签名材料（不入库）。

## Wave 7：内嵌 dsh Agent 宿主 — 已完成（Windows 实现 + 本地 stub 与真实模型自动验收；Android 内置 PRoot 未采纳；Android 单 APK 内嵌 dsh 的 rc.3 锁清单已落盘，模拟器专用 debug 入口已通过，正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证））

### 已完成（2026-12-23）
- **7A 探针与合规评估**：官方 runtime 探测（`docs/evidence/wave-7/runtime-probe.md`）、协议探测（`protocol-probe.md`）、许可清单（`runtime-license-inventory.md`）、分发初评（`distribution-review.md`）、Android 探测（`android-probe/report.md`）。
- **7B–7H 实现**：
  - 共享契约与内嵌宿主：`apps/reader/lib/services/agent_host/`（18 文件，含 `agent_host.dart`、`sdk_agent_host.dart`、`agent_runtime.dart`、`agent_model_config.dart`、`agent_host_layout.dart`、`agent_patch_builder.dart`、`agent_process_launcher.dart`、`agent_host_event_mapper.dart`、配置/凭据/会话存储、`runtime_installer_impl.dart`、`runtime_locator_impl.dart`、`zip_extract.dart` 等）。
  - 内嵌 stdio 宿主 `SdkAgentHost`：启动官方 runtime exe `--profile sdk --patch <patch>`，NDJSON-RPC 2.0 over stdio；`DSH_HOME` 隔离到数据目录，`DSH_TELEMETRY_MODE=DISABLED` 关闭遥测。
  - runtime 下载/校验/安装：PyPI 官方源 `deepseek-harness-runtime-bin 0.3.0rc2`（MIT；wheel 91,234,085 B，sha256 `869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c`），校验 wheel 大小 + SHA-256、解包文件集合与 entry/companions SHA-256；`LEGADO_DSH_PATH` 可指定本机已有 runtime（未校验）。
  - 配置/凭据/会话存储（`<应用支持目录>/agent_store/agent_host/`）：`config.v1.json`、`model-credentials.v1.json`、`sessions/index.v1.json` + `<sessionId>.events.v1.jsonl`、`dsh_home/`、`runtimes/`、`patches/`、`downloads/`、`workspace/`、`resource_cache/`。
  - 会话 UI（`lib/features/reader/presentation/agent_chat/`）：会话列表、对话页、工具调用卡、审批卡（允许一次/拒绝）、提问卡（选项/补充/提交）、模型配置对话框（provider/model/baseURL/代理/推理强度/maxTokens/API Key）、停止并重启。
  - App 三态模式（`reader.agent.v2`）：`off`（关闭）/ `external`（外接 dsh，保留原面板/草案流程，不带会话 UI）/ `embedded`（内嵌 dsh）；`reader.agent.v1` 自动迁移；内嵌模式书架提供「AI 助手」入口，未启用/未配置/启动失败/安装进度由 `EmbeddedAgentGate` 横幅呈现。
- **7K 本地 stub 自动验收通过**：真实官方 runtime `0.3.0-rc.2` + 真实 App 内嵌接线 + 本地模型 stub（`scripts/dsh/stub-model-server.mjs`，Anthropic Messages SSE）6 步全过——冷安装（installElapsedMs 627704）→ `setMode`（5139ms）→ `initialize`（3416ms）→ 模型回合（837ms）→ 草案 `draft-1798031800038310-1` 经 MCP 保存/调试验证 → App 确认落库后 `SourceParser` 搜索 2 条/详情/目录 2 章/正文 190 字 → `stopAndRestart` 新 pid 且 `openSession` resumed=true loaded=16、再发回合 174ms → close 后 0 进程残留/端口释放/假 Key 在 DSH_HOME 0 命中（数据根约 157.9 MB）。证据 `docs/evidence/wave-7/acceptance-k.md`、`docs/evidence/wave-7/logs/k/acceptance-report.json`。
- **7M 真实模型自动验收通过**（2026-12-23）：官方 DeepSeek `deepseek-v4-flash` 经真实 App 内嵌链路（Key 仅测试进程内存 → 只读 `ModelCredentialsStore` → dsh 子进程 env，不落盘）完成 6 步：启动 5028ms / initialize 2833ms → 预检回合 2319ms → 书源任务 1 次 prompt 5181ms（`save_source`→`debug_source`→`list_drafts`，草案 `draft-1798034725393339-1` verified，4 阶段全 ok）→ App 确认 `applied` + 读者链路搜索 2 本/目录 2 章/正文 190 字 → 重启新 pid 34124、会话 active 恢复、书源保留、新回合 1995ms → 关闭 0 残留/端口释放/Key 扫描 0 命中。证据 `docs/evidence/wave-7/acceptance-real-model.md`、`docs/evidence/wave-7/logs/real/`。
- **7M 审查与修复**：oracle/designer 审查发现的 Blocker/Major/Minor 已修复（脱敏统一、子进程环境过滤凭据键、close/start 竞态、挂起交互上限 64、openSession 合并、ZIP/安装器集合校验、cmd 参数拒绝、滚动/错误展示/Gate 横幅等），`_driveIo` 条件轮询修复测试 flaky。
- **7L 文档收口**：本文件与 `architecture.md`、`agent-integration.md`、`interaction-design.md`、`platform-matrix.md`、`README.md`、`AGENTS.md`、`THIRD_PARTY_NOTICES.md` 同步 Wave 7 现状。
- 基线：`flutter analyze` 0；全量 `flutter test` 默认并发 `+1067 ~2` 通过（2 个 skip 为新增验收 harness 与既有 POSIX 用例）；Windows debug 20.4s（exe 1,162,240 B）/ release 59s（exe 90,112 B）；Release 冒烟默认 `off` 无监听/无子进程/无 `agent_host` 目录。

### 已知局限与待验证（如实标注）
- **7K stub 验收局限（仅针对 stub）**：模型为本地脚本 stub，不是真实 LLM，仅验证真实 runtime + App 内嵌接线 + MCP/草案/确认/持久化链路；不代表模型质量与真实多轮。
- **7M 真实模型验收**（2026-12-23，Windows x64 真运行时 `0.3.0-rc.2` + `deepseek-official` / `deepseek-v4-flash`）：单次运行 1 次 prompt 通过，两个会话运行事件核实模型；证据 `docs/evidence/wave-7/acceptance-real-model.md`、`docs/evidence/wave-7/logs/real/`、`sdk-model-options.md`。局限：非 GUI 人工操作（仅 App 内嵌接线与控制器链路）；单次单样本，多样本稳定性、真实网站与输出质量未系统验证；审批/提问 UI 逐步点击未自动化；只读内存凭据存储仅用于验收，不代表正式存储；原记录中调试 WS 端口释放检查无效，不作两端口实测结论（内嵌关闭后端口释放另由独立 `AppRuntime` 补验，见 `docs/evidence/wave-7/embedded-shutdown.md`，不回填本历史记录）。
- 仅 Windows x64 构建/运行（Wave 7 时点；之后 Windows x64 支持受管运行时应用内独立更新/回退并已通过两版独立测试 `docs/evidence/wave-7/windows-update-smoke.md`；Android 单 APK 内嵌 dsh 生产代码走随包 Node v24.24.0 + npm `sdk-minimal`，rc.3 锁清单已落盘，模拟器专用 debug 入口已通过，正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证），见 [dsh-updates.md](dsh-updates.md)、[android-dsh.md](android-dsh.md)、`docs/evidence/wave-7/android-single-app-smoke.md`）；runtime 下载安装需联网访问 `files.pythonhosted.org`；iOS/macOS/Linux/HarmonyOS 应用内嵌未构建/未验证。
- `--profile sdk` 能力缺口：不支持取消单个回合（界面提供「停止并重启」，会中断回合并丢失上下文）；无协议级版本协商/能力探测（App 侧运行时版本由版本库管理，见 [dsh-updates.md](dsh-updates.md)）；会话标题取首条 prompt 前 32 字符。
- 既有已知限制沿用：JS 规则桩、`proxy`/`dnsIp` 不支持、Web API 1234 未实现、`/rssSourceDebug` 占位、MCP 无 SSE/Resources/notifications；本地服务仅回环。
- Android 内置 PRoot 路线（7I）：x86_64 模拟器技术可行（Go），ARM64 真机待验证；打包分发合规 No-Go（PRoot GPL-2.0、Ubuntu rootfs、Termux GPLv3），未采纳。其后改为 **Android 单 APK 内嵌 dsh（模拟器专用 debug 入口已通过，正式入口 release APK 已通过模拟器 UI 验收，真实 API 模型与 ARM 真机待验收）**：生产代码走随包 Node v24.24.0（Gradle 任务 `buildEmbeddedNode` 调用 `scripts/dsh/android_node/build_android_node.py` 内置 digidem/nodejs-mobile `v24.24.0-0`，`libnode.so` + `liblegado_node.so`）+ 官方 npm 纯 JS `@deepseek-ai/dsh`（`sdk-minimal`），dsh 不随 APK 分发，首次启用在官方 npm 获取包与锁定依赖（SHA-512 SRI 与目录树校验）；rc.3 锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已落盘（当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留），证据 `docs/evidence/wave-7/android-js-dependencies.md`）；支持独立检查更新与回退；用户不另装 Termux/Ubuntu/伴侣、无配对，模型在应用内配置（可恢复默认 `DEEPSEEK_API_KEY` 凭据，不迁移/不删旧 Key），进程内可切换会话，重启后本地记录可看但上下文不可恢复、需新建会话，SDK 仅接阅读 MCP。旧 Termux + 伴侣路线与 PRoot 探针不作为验收依据；**Android 16 x86_64 模拟器专用 debug 入口已通过（`docs/evidence/wave-7/android-single-app-smoke.md`），正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）**；新版构建 v3 APK 已通过静态检查（包内资产、正常入口、16 KiB 静态对齐，`docs/evidence/wave-7/android-single-app-build.md` 第 12 节），仍 debug 签名、ARM 真机未验证，现有 Android 设备实测证据单列，不构成官方 Android 支持，iOS 不承诺，见 [android-dsh.md](android-dsh.md)。

### 待办 / 待决策
1. 真实模型扩展验收（更多样本/多轮/审批提问/错误分支、真实网站与输出质量；单次单样本已通过，见 `docs/evidence/wave-7/acceptance-real-model.md`）。
2. Android 单 APK 内嵌 dsh 的剩余独立验收（真实 API 模型与 ARM 真机；正式入口 release APK 已通过模拟器 UI 验收，见 `docs/evidence/wave-7/android-release-ui.md`；Android 16 x86_64 模拟器专用 debug 入口已通过真实 AppRuntime、内置 Node、官方 npm 干净安装、真实 MCP `list_sources`（本地模拟模型）、rc.3→rc.4→回退 rc.3 与退出释放 PID/端口，见 `docs/evidence/wave-7/android-single-app-smoke.md`；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证，非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；以往 Android 模拟器证据与旧伴侣实验不等同本路线验收；内置 PRoot 合规仍 No-Go，旧伴侣路线已废弃）。
3. 外置 dsh 会话 UI：`docs/design/interaction-design.md` §6 规划的会话列表/草案卡/回修环对外接 dsh 未实现（外接模式保持 Wave 5 面板与草案确认流程，不带会话 UI）。

## 试用版候选（尚未发布）

- **多模型配置档案与按档案隔离的本地 API Key（`1.0.2+3` 试用版候选，尚未发布）**：内嵌 dsh 由单模型配置扩展为多档案（`config.v2.json`：`modelProfiles` + `activeId`，顶层 `model` 为当前档案投影）；模型配置对话框改为模型列表 + 编辑页两级（添加、编辑、设为当前、删除、清除 API Key 二次确认、高级设置默认折叠）。只读迁移旧版 `config.v1.json` 为单个 `default` 档案，首次保存才写 v2，不写/不改 v1；v2 损坏或结构非法报 `invalidConfig`，不回退 v1、不覆盖原文件；v2 主文件与备份均缺失时再次按 v1/默认读取；仅 v1→v2 单向迁移，无 v2→v1 回写。只有影响当前使用档案（设为当前、编辑当前模型参数、写入/清除当前模型 Key）才重启内嵌宿主（中断回合、丢上下文，本地历史可看、需新建会话；重启失败回滚配置或提示错误），非当前档案改动只保存不重启；删除当前档案顺位切换并重启，仅剩一个拒绝删除，删除配置不清理已保存 Key（删除配置不等于清除 Key）；配置/Key 保存失败有错误提示与回滚（失败恢复）；各档案的本地 API Key 相互隔离：保存/清除 Key 只影响该档案，Android 启动仍只注入当前档案到默认环境变量名 `DEEPSEEK_API_KEY`，变更接口地址后不沿用变更前地址的旧 Key（防止误用旧 Key）。Android 仅支持默认 `DEEPSEEK_API_KEY` 凭据（非默认凭据 active 启动被拒，可显式恢复默认凭据，不迁移/不删除旧 Key、不显示旧键名；非默认凭据相关的设为当前/保存/删除顺位操作被拒且不落盘）。不支持账号登录、模型自动发现或自动导入外部配置；密钥隔离修复 `c5eb3c0` 与读取失败守护/接口地址变更统一判定修复 `6ff7256` 已合入本地 `main`（2026-12-25，未推送），本地验证通过（结果见需求文档），尚未发布。读取配置失败时对话框只提供重试/关闭、不覆盖原数据；等价地址（域名大小写/默认端口/尾斜杠）不提示不拦截。需求文档见 [versions/multi-model-profiles-v2/README.md](versions/multi-model-profiles-v2/README.md)，实现说明见 [agent-integration.md](agent-integration.md) §11.8、[architecture.md](architecture.md) §2.5。试用最短路径：书架 → Agent 接入 → 内嵌 dsh → 等待联网准备（旧版已启用跳过）→ 关闭 → AI 助手 → 模型配置；真实模型请求非必需。本地统一验证结果见需求文档验收标准；真机与真实 API 模型未验证；尚未发布，不在下载入口或发布说明宣称可用。
