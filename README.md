# legado-cross

**独立项目、非官方**：本项目是受 Legado（Android 阅读 APP）使用体验启发的跨平台重写项目，与上游 Legado 项目无隶属或背书关系；当前已完成 Wave 1–5（书源引擎、阅读器、MCP/调试 WebSocket、外置 dsh Agent 接入闭环），发布验收（Wave 6）进行中；Wave 7 内嵌 dsh Agent 宿主（Windows）已实现并通过本地 stub 与真实官方 DeepSeek 模型自动验收（证据 `docs/evidence/wave-7/acceptance-real-model.md`；Android 内置 PRoot 路线未采纳，另提供实验性本机伴侣路线）。详见 `docs/roadmap.md`，运行时更新与手机路径见 [dsh-updates.md](docs/dsh-updates.md)、[android-dsh.md](docs/android-dsh.md)。

## 定位与目标

- 借鉴 Legado 的使用体验，以净室方式独立打造自己的跨平台阅读客户端：手机（Android / iOS）+ 桌面（Windows / macOS / Linux）+ HarmonyOS。
- 兼容 Legado 书源 JSON 格式（净室独立实现，不复制上游代码与界面资源）。
- 集成外置 dsh Agent，通过 MCP + 调试 WebSocket 辅助生成与调试书源。
- 自有代码默认 **MIT** 许可；不得引入 GPL/AGPL 代码（详见 `docs/licensing.md`）。

## 协作规范与版本文档

- [AGENTS.md](AGENTS.md)：所有 Agent 与贡献者共用的任务入口、协作流程与项目专属工程规则。
- [CONTRIBUTING.md](CONTRIBUTING.md)：贡献者上手步骤、提交与评审要求。
- [规范索引](docs/standards/README.md)：工作区与信息保护、Git 工作流、配置与发布、外部系统接入、验证与交付等主题规范。
- [版本与功能分支规范](docs/versions/README.md) 与[需求文档模板](docs/versions/_template.md)：版本与功能分支绑定的需求文档组织、模板及需求索引。
- [.project-standards.yml](.project-standards.yml)：项目元数据、保护分支、对比基线、验证命令与验证预算配置。

## 目录结构

```
legado-cross/
├─ .agents/
│  └─ skills/git-commit/ # git-commit 协作技能与脚本
├─ .github/
│  └─ workflows/         # CI 构建矩阵与检查
├─ apps/
│  └─ reader/            # Flutter 客户端工程（书源引擎、阅读器、MCP/调试 WS、Agent 接入）
├─ docs/
│  ├─ architecture.md    # 架构与模块边界
│  ├─ design/            # 交互设计（书架、阅读、书源调试、Agent 会话；Wave 2 设计稿）
│  ├─ agent-integration.md # 外置/内嵌 dsh Agent 接入（MCP / 调试 WS / 内嵌 runtime / 脚本）
│  ├─ evidence/          # 波次验证证据（wave-5：L1 离线 / L2 真实 dsh；wave-6：Android 模拟器 / Windows 构建与沙箱 GUI / 未构建平台核对 / 截图；wave-7：内嵌 dsh 探针、stub 自动验收 `acceptance-k.md`、真实模型验收 `acceptance-real-model.md`（`logs/real/`）、关闭后端口重绑离线补验 `embedded-shutdown.md`、模型可选项实测 `sdk-model-options.md`、许可清单、分发评估、Android 探测）
│  ├─ licensing.md       # 许可与净室实现规则
│  ├─ platform-matrix.md # 六端工具链与验证状态
│  ├─ dsh-updates.md     # 内嵌 runtime 更新、回退与手机伴侣（维护者指南）
│  ├─ android-dsh.md     # Android 本机伴侣安装与排障（实验性，用户自装）
│  ├─ roadmap.md         # Wave 2–7 路线图
│  ├─ standards/         # 协作规范（工作区、Git、验证、配置与发布等）
│  └─ versions/          # 版本/功能分支需求文档与模板
├─ scripts/              # 六端构建入口、dsh 维护与 Android 探针脚本
├─ test/                 # 仓库级测试夹具（Agent Host 录制等）
├─ .gitignore
├─ .project-standards.yml # 项目元数据、保护分支与验证配置
├─ AGENTS.md             # 工程命令、文件归属与验收规则
├─ CLAUDE.md / CODEX.md / GEMINI.md / OPENCODE.md # 各 Agent 兼容入口
├─ CONTRIBUTING.md       # 贡献者上手、提交与评审要求
├─ THIRD_PARTY_NOTICES.md
├─ LICENSE               # MIT
└─ README.md
```

## 启动步骤

```powershell
cd apps\reader
flutter pub get
flutter analyze
flutter test
flutter run -d windows
```

> Android：在 `apps\reader` 下先运行 `flutter devices` 查看设备 ID，再运行 `flutter run -d <设备ID>`。
>
> 本机 Flutter 位于 `%USERPROFILE%\sdk\flutter-3.50.1\bin\flutter.bat`（PowerShell 为 `$env:USERPROFILE\sdk\flutter-3.50.1\bin\flutter.bat`；默认使用 Flutter 3.50.1，PATH 已可用）。
>
> 当前为 Wave 7 功能集（书源引擎、阅读器、MCP/调试 WS、外置 dsh Agent 接入、内嵌 dsh Agent 宿主与三态模式）；平台构建/发布状态与证据见 `docs/platform-matrix.md`、`docs/roadmap.md` 与 `docs/evidence/`。内嵌模式首次使用说明见 `docs/agent-integration.md` §11，验收证据见 `docs/evidence/wave-7/acceptance-k.md`（本地模型 stub）与 `docs/evidence/wave-7/acceptance-real-model.md`（真实官方 DeepSeek 模型）；Windows x64 应用内独立更新/回退与 Android 实验性本机伴侣见 [dsh-updates.md](docs/dsh-updates.md)、[android-dsh.md](docs/android-dsh.md)。内嵌关闭后端口重绑的单独离线补验见 [embedded-shutdown.md](docs/evidence/wave-7/embedded-shutdown.md)（仅本次独立 AppRuntime 生命周期：两阶段实际 MCP/调试 WS 端口去重重绑、两代 dsh 退出；不能回填 7K/7M 旧结论，非 Windows GUI 关窗）。
>
> 可选验收 harness 均默认跳过，默认测试不联网、不调用模型，**不要在任何命令、文档或文件中写明文密钥**：stub 自动验收 `LEGADO_ACCEPTANCE=1`；真实模型验收（后续新版脚本）须显式 `LEGADO_REAL_ACCEPTANCE=1` 并由进程环境注入 `LEGADO_REAL_API_KEY`，缺失直接失败、不读取任何本机凭据文件；Windows 双版本验收 `LEGADO_RUNTIME_UPDATE_ACCEPTANCE=1`；手机互通 `python3 scripts/dsh/mobile_interop_smoke.py --run-dart`（均见 `AGENTS.md` 工程命令及 `docs/dsh-updates.md` §7.1）。2026-12-23 的 7M 历史实测为旧版脚本行为（从 dsh 的 `~/.dsh/.credentials.yaml` 只读进测试进程内存），与后续运行方式不同。详见 `docs/agent-integration.md` §11.6。

## 当前完成范围与状态（Wave 1–5 完成，Wave 6 进行中，Wave 7 Windows 实现 + stub/真实模型验收完成）

- Wave 1–4：项目骨架、跨平台可行性/兼容规范/交互设计、纯 Dart 书源引擎、阅读器、MCP Server（15 工具）、调试 WebSocket。
- Wave 5（外置 dsh Agent 闭环）：Agent 接入面板与草案生命周期、token 鉴权与 Host/Origin 门禁、`scripts/start-dsh-agent.ps1` 与 patch 模板、MCP 冒烟脚本、接入文档。
  - L1 离线集成：8/8 通过；全量测试 672 通过；`flutter analyze` 无问题（证据 `docs/evidence/wave-5/l1-offline.md`）。
  - L2 真实 dsh `0.3.0-rc.3`：headless 自动化闭环通过（构建草案→调试定位→修订验证→确认落库→搜索/目录/正文解析→重启持久化），证据 `docs/evidence/wave-5/l2-dsh-web.md`；桌面 GUI 人工点击路径并入 Wave 6 待办，三态订正版清单见 `docs/evidence/wave-6/windows.md` 第 4 节（沙箱脚本已部分覆盖，原版人工签字仍缺）。
- 已知限制：JS 规则为桩、`proxy`/`dnsIp` 不支持、Web API 1234 未实现、`/rssSourceDebug` 占位、MCP 无 SSE/Resources/notifications、本地服务仅回环监听。
- Wave 6 发布验收（进行中）：Android 在 WSL Android 16 无窗口模拟器上验证（旧版记录见 `docs/evidence/wave-6/android.md`：debug/release 构建、安装启动、UI 流程、MCP 15 工具握手与鉴权、调试 WS 101；现版三态面板与当前包见隔离验证 `docs/evidence/wave-6/android-current.md`：外接模式本地服务启停正常，当次内嵌 dsh 按设计提示不支持、仅提供 Windows x64；Android 既有实测为旧版阅读流程与独立探针，不代表后续本机伴侣路线已验收）；Windows 部分验证（构建与进程级启动；隔离沙箱脚本驱动的 GUI 流程、Flutter 渲染截图与正常关窗脚本验证已部分完成，但原版窗口人工签字与 OS 窗口截图仍缺，外接 dsh 启用步骤未验证，证据 `docs/evidence/wave-6/windows.md` 第 6 节）；iOS/macOS/Linux 待验证、HarmonyOS 暂不可行（`docs/evidence/wave-6/not-built-platforms.md`、`docs/platform-matrix.md`）；截图归档见 `docs/evidence/wave-6/screenshots/`。

- **Wave 7（内嵌 dsh Agent 宿主，Windows 实现 + 本地 stub 与真实模型自动验收）**：Agent 接入三态模式（`off` / `external` 外接 dsh / `embedded` 内嵌 dsh，`reader.agent.v2`）；内嵌宿主 `SdkAgentHost` 以 `--profile sdk --patch` 启动官方 runtime（`DSH_HOME` 隔离、遥测关闭）；runtime 首次进入时从官方 PyPI 下载发布基线 `deepseek-harness-runtime-bin 0.3.0rc2`（MIT）并校验 SHA-256/文件集合后安装；`agent_store/agent_host/` 保存配置、API Key、会话索引与事件、runtime；会话 UI（会话列表/对话/工具卡/审批卡/提问卡/模型配置对话框/停止并重启）与书架「AI 助手」入口。
  - 验收：7K 真实 runtime `0.3.0-rc.2` + 真实 App 内嵌接线 + 本地模型 stub（`scripts/dsh/stub-model-server.mjs`）自动验收 6 步主流程通过（冷安装→启动→MCP 草案/调试验证→App 确认落库后解析→重启持久化→关闭无残留/凭据不落 DSH_HOME），证据 `docs/evidence/wave-7/acceptance-k.md` 与 `docs/evidence/wave-7/logs/k/acceptance-report.json`。**端口证据校订**：7K 原步骤 6 的“调试 WS 端口释放”断言无效（`close()` 后才读取 `debugWsPort`，`null` 被当作 `true`），不能据此称“WS 释放已证”；仅 MCP 与 stub 端口重绑为真实探测。单独的离线补验见 [embedded-shutdown.md](docs/evidence/wave-7/embedded-shutdown.md)（不改变 7K 历史记录，也不回填 7M 结论；非 Windows GUI 关窗）。
  - 真实模型验收（7M，2026-12-23）：Windows x64 真运行时 `0.3.0-rc.2` + 官方 DeepSeek（provider `deepseek-official` / model `deepseek-v4-flash`）经真实 App 内嵌链路（**当次历史实测事实**：旧版脚本从 dsh 的 `~/.dsh/.credentials.yaml` 只读进测试进程内存 + dsh 子进程 env，不落 App 凭据文件/配置/日志；该凭据历史标签为 dsh 的该文件，未证明来自 CC Switch；后续新版脚本的运行方式见 §11.6 与上方说明）单次验收 6 步全过——两个会话的运行事件核实了实际模型（`context.resolved`：`deepseek-official` / `deepseek-v4-flash` / `contextWindow=1000000`，与配置输入一致）；对本地回环四页测试站 1 次 prompt 产出书源提示 → 草案 `verified` → 在 App 本地控制器确认 `applied` → `SourceParser` 搜索 2 本 / 目录 2 章 / 正文 190 字；重启宿主后 `openSession` 得 `contextState=active`、App 本地加载 16 条历史并在原会话完成 turn 2（旧 harness 未强制断言恢复成功，turn2 文本长度混入历史回合，见 Errata E4/E5）；关闭后 dsh 进程 0 残留、初始 MCP 端口 56358 经旧 harness 回环 bind 探测有效、Key 扫描（隔离根目录+证据目录）0 命中（原记录中重启后 MCP 端口记录 0 与调试 WS 端口释放检查无效，不作为实测结论）。证据 `docs/evidence/wave-7/acceptance-real-model.md`、`docs/evidence/wave-7/logs/real/`；模型可选项（推理强度 / Max Tokens）默认与显式取值见 `docs/evidence/wave-7/sdk-model-options.md`。独立的离线端口重绑补验见 [embedded-shutdown.md](docs/evidence/wave-7/embedded-shutdown.md)（仅独立 AppRuntime 正常关闭生命周期，未重跑真实模型、不能回填 7M 的调试 WS 端口释放结论，非 Windows GUI 关窗）。
  - 局限（区分 stub 与真实验收）：**仅针对 7K stub 验收**——模型为本地脚本 stub，不是真实 LLM，不代表模型质量与真实多轮；审批/提问 UI 逐步点击未自动化。**真实验收**——只验证 App 内嵌接线与控制器链路，非 GUI 人工点击；仅 1 次运行、1 次 prompt、单样本，多样本稳定性、真实网站与输出质量未系统验证；仅 Windows x64，下载依赖网络；iOS/macOS/Linux/HarmonyOS 内嵌未构建/未验证；Android 内置 PRoot 因合规阻塞（PRoot GPL-2.0 等）未采纳（`docs/evidence/wave-7/android-probe/report.md`）；`--profile sdk` 无取消单个回合（停止=重启并丢上下文）与协议级版本协商。

- **运行时更新与手机路径（Wave 7 验收后的新工作，独立于上述历史验收）**：Windows x64 受管运行时支持应用内独立更新、激活与回退，保留旧版与数据；`LEGADO_DSH_PATH` 或 PATH 等未托管路径不更新、不回退。Android 通过用户自装的实验性可信本机伴侣，在手机内 Termux + proot-distro Ubuntu 运行 Linux x64/arm64 目标；App 不打包、不下载、不执行该二进制，也不新增权限；UI 与真实组合未完整验收，真机未端到端验证，不构成官方 Android 支持，iOS 不承诺。官方上游仅提供 Linux/Windows/macOS 等平台包；当前发布基线仍为 `0.3.0rc2` / `0.3.0-rc.2`，不代表用户机已完成升级。生产 PyPI 查询实测 6 组：win-x64、linux-x64、linux-arm64 最新均为 `0.3.0-rc.2`；实时请求曾中断，可重试。详见 [dsh-updates.md](docs/dsh-updates.md)、[android-dsh.md](docs/android-dsh.md)。

## 后续路线（摘要，详见 `docs/roadmap.md`）

- **Wave 2**：跨平台可行性 ‖ 兼容规范 ‖ 交互设计
- **Wave 3**：书源引擎与书籍解析
- **Wave 4**：阅读器 ‖ MCP Server ‖ 调试 WebSocket
- **Wave 5**：外置 dsh Agent 闭环（已完成；L1 已验证，L2 headless 自动化已验证，Windows GUI 人工签字并入 Wave 6 待办）
- **Wave 6**：六端发布验收（进行中：Android 模拟器已验证（现版三态面板见 `android-current.md`）、Windows 部分验证（沙箱脚本 GUI 与渲染截图部分完成，人工签字仍缺）、iOS/macOS/Linux 待验证、HarmonyOS 暂不可行；证据见 `docs/evidence/wave-6/`）
- **Wave 7**：内嵌 dsh Agent 宿主（Windows 实现 + 本地 stub 与真实模型自动验收已完成；Android 内置 PRoot 路线未采纳，实验性本机伴侣路线未真机端到端验收；其他平台内嵌未验证）

## 发布前待办

- 将 org 占位 `dev.example` 替换为实际组织标识（影响 Android applicationId、iOS/macOS bundle id 等）。
- 补全各平台图标、签名材料（不入库）与发布配置。
