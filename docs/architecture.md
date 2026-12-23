# 架构设计

> 状态（2026-12-23 更新）：Wave 1–5 已完成（书源引擎纯 Dart 核心落地于 `apps/reader/lib/core`，入口 `lib/core/legado_core.dart`；阅读器、MCP Server、调试 WebSocket 分别位于 `lib/features/reader`、`lib/services/mcp`、`lib/services/debug_ws`；本地服务启动/停服装配见 `lib/app/service_host.dart`；Wave 5 外置 dsh Agent 闭环含 L1 离线集成与 L2 真实 dsh headless 自动化证据，见 `docs/evidence/wave-5/`）；**Wave 6 发布验收进行中**（Android 模拟器已验证（现版三态面板见 `docs/evidence/wave-6/android-current.md`）、Windows 部分验证（隔离沙箱脚本 GUI 与渲染截图部分完成，原版人工签字仍缺）、iOS/macOS/Linux 待验证、HarmonyOS 暂不可行，证据见 `docs/evidence/wave-6/`）；**Wave 7 内嵌 dsh Agent 宿主 Windows 实现、本地 stub 自动验收与真实官方 DeepSeek 模型（`deepseek-v4-flash`）单次验收已完成**（证据 `docs/evidence/wave-7/`，真实验收见 `acceptance-real-model.md`、`logs/real/`；真实模型仅单次运行/单样本、非 GUI 人工操作，Android 内置 PRoot 路线未采纳、其他平台内嵌未构建/未验证，见 §2.5）。Wave 7 验收之后补充（不改变上述历史结论）：Windows x64 托管运行时支持应用内独立更新/回退，Android 提供需用户自装的实验性本机伴侣路线（真机未端到端验收，不构成官方 Android/iOS 支持），见 [dsh-updates.md](dsh-updates.md)、[android-dsh.md](android-dsh.md)。已知限制：JS 规则走 `JsEvaluator` 桩，`proxy`/`dnsIp` 暂不支持；Web API 1234 未实现；MCP 无 SSE / Resources / notifications（仅 Streamable HTTP 单 POST 端点）；`/rssSourceDebug` 占位；本地服务回环监听；MCP 与调试 WS 令牌强制（在 Agent 接入面板开启后 Provision）。本文档定义边界与模块划分，具体实现随后续波次逐步落地。

## 1. 总体分层

```
┌──────────────────────────────────────────────────────────────┐
│                      外置 Agent（dsh）                        │
│  通过 MCP 协议 + 调试 WebSocket 外置接入，不嵌入客户端进程      │
└───────────────┬──────────────────────────────┬───────────────┘
                │ MCP Streamable HTTP (1236)    │ 调试 WebSocket (端口 1235)
┌───────────────▼──────────────────────────────▼───────────────┐
│                    legado-cross 客户端                        │
│  ┌────────────────────┐   ┌───────────────────────────────┐  │
│  │  UI / 阅读器        │   │  本地服务（Loopback）          │  │
│  │  （Flutter）        │   │  - MCP Server /mcp（1236）     │  │
│  └─────────┬──────────┘   │  - 调试 WebSocket（1235）      │  │
│            │              │  - Web 服务 / 管理页（1234）    │  │
│            ▼              └───────────────┬───────────────┘  │
│  ┌────────────────────────────────────────▼───────────────┐  │
│  │               书源引擎（Dart 核心）                      │  │
│  │  书源 JSON 解析 · 规则执行 · 搜索/发现/详情/目录/正文     │  │
│  │  HTTP 请求 · 并发调度 · 缓存 · 错误隔离                  │  │
│  └────────────────────────┬───────────────────────────────┘  │
│  ┌────────────────────────▼───────────────────────────────┐  │
│  │              协议适配层（Net / Rule / Storage）          │  │
│  │  HTTP 客户端 · JSONPath/正则/XPath 求值 · 编码转换       │  │
│  │  HTML 解析 · 本地存储（书架/进度/缓存/书源）             │  │
│  └────────────────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────────────────┘
```

## 2. 模块边界

### 2.1 客户端（`apps/reader`）
- Flutter 应用，负责 UI、阅读器渲染、书架/发现/搜索/设置界面。
- 只依赖书源引擎暴露的接口，不直接实现书源规则求值。
- 六端目标：Android / iOS / Windows / macOS / Linux / HarmonyOS（HarmonyOS 见平台矩阵备注）。
- 本地服务集成：应用启动时由 `lib/app/service_host.dart` 的 `ServiceHost` 装配启动 MCP Server 与调试 WebSocket（单个失败只记录错误、不阻塞 UI），退出时停止服务并释放 `AppServices`。
- 自有代码默认 MIT。

### 2.2 书源引擎
- 纯 Dart 核心包（后续建议放在 `packages/source_engine`），与 UI 解耦，可单测。
- 负责解析与执行 Legado 书源格式（JSON），包括搜索、发现、书籍详情、目录、正文、登录/校验等规则类型。
- 不依赖 Flutter，便于在服务端/CLI/测试环境复用。
- 兼容性目标是"能运行 Legado 书源格式"，而非复刻上游实现代码（净室实现，见 `docs/licensing.md`）。

### 2.3 协议适配层
- HTTP 请求与响应处理、字符集转换、Cookie/Header 管理、重试与超时。
- 规则求值器：JSONPath、正则、XPath/CSS 选择器、JS 片段执行策略（需评估安全与跨端一致性）。
- 存储层：书架、阅读进度、书源配置、缓存，使用本地存储（移动端 SQLite / 桌面文件），接口抽象以适配六端。

### 2.4 外置 Agent（dsh）
- Agent 不嵌入客户端进程，而是作为外部进程通过本机回环接口接入。
- 接入方式（参考 LegadoTeam api 约定）：
  - **MCP Server**：监听 `127.0.0.1:1236`，路径 `/mcp`，提供 15 个工具（书源/书籍/调试相关操作，含 `list_drafts` / `get_draft`）。传输为 Streamable HTTP：单 POST 端点，GET 返回 405，不使用 SSE / Resources / notifications。
  - **调试 WebSocket**：监听 `127.0.0.1:1235`，用于实时调试会话与日志推送。
  - **Web 服务**：监听 `127.0.0.1:1234`，提供管理页面与健康检查。
- 所有本地服务默认仅绑定回环地址，是否启用由用户显式开关控制。

### 2.5 内嵌 Agent 宿主（Wave 7）

- 与外置接入（2.4）并存：Agent 接入为三态模式（持久化键 `reader.agent.v2`，旧 `reader.agent.v1` 自动迁移）——`off` 关闭 / `external` 外接 dsh（沿用 2.4 的 MCP/调试 WS 与 Wave 5 面板/草案流程，不带会话 UI）/ `embedded` 内嵌 dsh（App 启动并管理官方 `dsh` runtime 子进程，提供会话 UI 与模型配置）。
- **数据根**：`<应用支持目录>/agent_store/`（`drafts.v1.json` 草案、`tokens.v1.json` MCP/WS 令牌、`agent_host/` 内嵌宿主私有目录）。`agent_host/` 下：`config.v1.json`（模型配置）、`model-credentials.v1.json`（API Key）、`sessions/index.v1.json` + `sessions/<sessionId>.events.v1.jsonl`、`dsh_home/`（`DSH_HOME`）、`runtimes/<platform>-<arch>/<runtimeVersion>/`、`patches/legado-mcp.patch.yml`、`downloads/`、`workspace/`、`resource_cache/`（布局见 `lib/services/agent_host/agent_host_layout.dart`）。

| 模块 | 位置 | 职责 |
|---|---|---|
| 共享契约 | `lib/services/agent_host/agent_host.dart`、`agent_host_models.dart`、`agent_host_errors.dart`、`agent_host_event_mapper.dart` | `AgentHost` 接口、事件/会话/审批/提问模型、错误码、dsh 事件映射 |
| 内嵌宿主 | `lib/services/agent_host/sdk_agent_host.dart`、`agent_process_launcher.dart`、`agent_patch_builder.dart` | 启动 runtime 子进程，NDJSON-RPC 2.0 over stdio；生成临时 MCP patch；initialize / prompt / stopAndRestart / shutdown；挂起交互请求上限 64 |
| runtime 管理 | `lib/services/agent_host/agent_runtime.dart`、`runtime_locator_impl.dart`、`runtime_installer_impl.dart`、`zip_extract.dart` | manifest 解析校验；定位顺序 `LEGADO_DSH_PATH`（已设置但无效时报错、不回退）→ 已校验下载 runtime → 开发期 PATH 中 `dsh`；PyPI wheel 下载 + 大小/SHA-256 校验 + 解压 + entry/companions 校验安装 |
| 配置/凭据/会话存储 | `lib/services/agent_host/agent_model_config.dart`、`file_agent_host_config_store.dart`、`file_model_credentials_store.dart`、`model_credentials_store.dart`、`agent_session_store.dart`、`file_agent_session_store.dart`、`agent_host_layout.dart` | 模型配置（默认 provider `deepseek-official`、model `deepseek-v4-flash`、credentialRef `DEEPSEEK_API_KEY`）、API Key、会话索引与事件落盘、目录布局 |
| App 接线 | `lib/app/app_runtime.dart`、`embedded_agent_host.dart`、`agent_credentials.dart`、`lib/features/reader/application/agent_integration_controller.dart`、`agent_settings_gateway_impl.dart`、`agent_chat_controller.dart` | `EmbeddedAgentHost` 代理（稳定身份、串行生命周期、事件转发、close 宽限）、三态模式切换、内嵌启动序（本地服务 → runtime 定位/安装 → 配置/凭证 → 启动或重启）、会话控制器 |
| UI | `lib/features/reader/presentation/agent_chat/**`（`agent_chat_page.dart`、`agent_chat_cards.dart`、`agent_chat_widgets.dart`、`model_config_dialog.dart`）、`embedded_agent_gate.dart`、`agent_integration_panel.dart`、`shelf_page.dart` | 三态选择器、会话列表/对话页/工具卡/审批卡/提问卡、模型配置对话框、启动/安装/错误横幅与书架「AI 助手」入口 |

- **进程模型**：内嵌运行时为单个官方 runtime exe（`deepseek-harness-sdk-runtime-win-x64.exe`，另有 `-rg.exe` 伴随文件），启动参数 `--profile sdk --patch <patches/legado-mcp.patch.yml>`；环境变量注入 `DSH_HOME`（指向 `agent_host/dsh_home/`，与用户 `~/.dsh` 隔离）、`DSH_TELEMETRY_MODE=DISABLED`（关闭遥测）、模型/凭证键（`DEEPSEEK_API_KEY`、可选 `DEEPSEEK_BASE_URL`、`HTTP(S)_PROXY`），其余环境键按白名单过滤；凭据不进 argv、事件或日志（统一脱敏）。`initialize` 声明 `approvalRequests: true` 与 `capabilities.userQuestions: true`，宿主经 stdio 发起 `approval/request`、`user-question/ask`。
- **runtime 分发与更新**：**不随仓库/安装包分发**。内置清单基线为 Windows x64 的 `deepseek-harness-runtime-bin 0.3.0rc2`（MIT，91,234,085 B，sha256 `869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c`）；首次进入内嵌模式时从官方 PyPI 下载该基线 wheel，按 `apps/reader/assets/dsh/runtime-manifest.json`（与 `scripts/dsh/runtime-manifest.json` 逐字节一致）校验后解包安装。Windows x64 的受管运行时另支持应用内独立更新、激活与回退（保留旧版与数据）；`LEGADO_DSH_PATH` 或 PATH 等未托管来源不参与更新。Android 通过实验性、用户自装的本机伴侣（Termux + proot-distro Ubuntu）使用 Linux x64/arm64 runtime，App 不打包、不下载、不执行该二进制且不新增权限，[android-dsh.md](android-dsh.md) 未在真机端到端验收。更新、校验来源与回退规则见 [dsh-updates.md](dsh-updates.md)；许可与合规要点见 `THIRD_PARTY_NOTICES.md`、`docs/evidence/wave-7/runtime-license-inventory.md`。
- **MCP/WS 关系**：内嵌与外接共用同一本地 MCP Server（15 工具）与调试 WebSocket。进入内嵌模式时先确保 `ServiceHost` 本地服务运行，再把回环 `mcpEndpoint` 与令牌写入 patch 供内嵌 runtime 的 MCP 客户端连接；草案确认保存仍只由本机 UI（`AgentIntegrationController.confirmDraft`）发起。
- **安全边界与限制**：`mcpEndpoint` 必须为回环 http(s) URL；所有本地服务仅回环监听。模型 `baseURL` 允许绝对 http(s) URL（无 userinfo/query/fragment），使用明文 `http` 时 API Key 与请求内容会明文传输，应使用 `https`。API Key 与 MCP/WS 令牌以明文 JSON 存于应用私有数据目录（`agent_store/agent_host/model-credentials.v1.json`、`agent_store/tokens.v1.json`），`patches/` 中临时 patch 含 MCP 令牌明文；操作系统账号即隔离边界，界面与文档应提示不要分享数据目录。`--profile sdk` 不支持取消单个回合（界面提供「停止并重启」，会中断回合并丢失上下文）；无协议级版本协商/能力探测（运行时版本由 App 侧版本库管理，见 [dsh-updates.md](dsh-updates.md)）；会话标题取首条 prompt 前 32 字符。真实模型已用官方 `deepseek-v4-flash` 单次验收（1 次 prompt；`docs/evidence/wave-7/acceptance-real-model.md`），多样本稳定性、真实网站与输出质量未系统验证；7K stub 仅验证链路。Android 内置 PRoot 因许可阻塞未采纳（`docs/evidence/wave-7/android-probe/report.md`）；Android 实验性本机伴侣路线需用户自装 Termux + Ubuntu，真机未端到端验收、不构成官方 Android 支持，iOS 不承诺（见 [android-dsh.md](android-dsh.md)）；iOS/macOS/Linux/HarmonyOS 的应用内嵌未构建/未验证。官方上游仅提供 Linux/Windows/macOS 等平台包。

## 3. 数据流（示意）

1. 用户搜索 → 客户端调用书源引擎 → 引擎对每个启用书源执行搜索规则 → 协议适配层发出 HTTP 请求并求值 → 返回书籍列表。
2. 打开书籍 → 拉取详情与目录 → 获取正文 → 阅读器渲染并缓存。
3. 外置 Agent → 通过 MCP 工具读取/写入书源与调试任务 → 客户端通过调试 WebSocket 回传执行日志。

## 4. 待定事项（Wave 2 设计阶段确认）
- 书源 JS 规则执行方案（跨端一致性、安全沙箱）。
- HarmonyOS 的 Flutter 适配路径（OpenHarmony Flutter 分支或独立方案）。
- 本地服务端口冲突处理与鉴权策略。
