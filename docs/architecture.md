# 架构设计

> 状态（2026-12-24 更新）：Wave 1–5 已完成（书源引擎纯 Dart 核心落地于 `apps/reader/lib/core`，入口 `lib/core/legado_core.dart`；阅读器、MCP Server、调试 WebSocket 分别位于 `lib/features/reader`、`lib/services/mcp`、`lib/services/debug_ws`；本地服务启动/停服装配见 `lib/app/service_host.dart`；Wave 5 外置 dsh Agent 闭环含 L1 离线集成与 L2 真实 dsh headless 自动化证据，见 `docs/evidence/wave-5/`）；**Wave 6 发布验收进行中**（Android 模拟器已验证（现版三态面板见 `docs/evidence/wave-6/android-current.md`）、Windows 部分验证（隔离沙箱脚本 GUI 与渲染截图部分完成，原版人工签字仍缺）、iOS/macOS/Linux 待验证、HarmonyOS 暂不可行，证据见 `docs/evidence/wave-6/`）；**Wave 7 内嵌 dsh Agent 宿主 Windows 实现、本地 stub 自动验收与真实官方 DeepSeek 模型（`deepseek-v4-flash`）单次验收已完成**（证据 `docs/evidence/wave-7/`，真实验收见 `acceptance-real-model.md`、`logs/real/`；真实模型仅单次运行/单样本、非 GUI 人工操作，Android 内置 PRoot 路线未采纳、其他平台内嵌未构建/未验证，见 §2.5）。Wave 7 验收之后补充（不改变上述历史结论）：Windows x64 托管运行时支持应用内独立更新/回退，已通过两版受管更新独立测试（`docs/evidence/wave-7/windows-update-smoke.md`，夹具旧基线，仓库基线仍 `0.3.0rc2`）；Android 改为单 APK 内嵌 dsh 路线（生产代码走随包 digidem/nodejs-mobile v24.24.0-0 / Node v24.24.0 + 官方 npm 纯 JS `@deepseek-ai/dsh`（`sdk-minimal`），rc.3 锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已落盘：当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留）；支持独立检查更新与回退；用户不另装服务、无配对，模型在应用内配置并可恢复默认 `DEEPSEEK_API_KEY` 凭据（不迁移/不删旧 Key），进程内可切换会话，重启后本地记录可看但上下文不可恢复、需新建会话，SDK 仅接阅读 MCP），**Android 16 x86_64 模拟器专用 debug 入口已通过（`docs/evidence/wave-7/android-single-app-smoke.md`），正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）**，不构成官方 Android/iOS 支持，以往 Android 模拟器证据与旧 Termux + 伴侣/PRoot 实验不作本路线验收依据，见 [dsh-updates.md](dsh-updates.md)、[android-dsh.md](android-dsh.md)、[android-js-dependencies.md](evidence/wave-7/android-js-dependencies.md)。已知限制：JS 规则走 `JsEvaluator` 桩，`proxy`/`dnsIp` 暂不支持；Web API 1234 未实现；MCP 无 SSE / Resources / notifications（仅 Streamable HTTP 单 POST 端点）；`/rssSourceDebug` 占位；本地服务回环监听；MCP 与调试 WS 令牌强制（在 Agent 接入面板开启后 Provision）。本文档定义边界与模块划分，具体实现随后续波次逐步落地。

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

- 与外置接入（2.4）并存：Agent 接入为三态模式（持久化键 `reader.agent.v2`，旧 `reader.agent.v1` 自动迁移）——`off` 关闭 / `external` 外接 dsh（沿用 2.4 的 MCP/调试 WS 与 Wave 5 面板/草案流程，不带会话 UI）/ `embedded` 内嵌 dsh（App 启动并管理官方 `dsh` runtime 子进程，以 WebView 渲染 dsh 官方 Web UI，入口为主导航第 4 个 tab「AI 助手」；旧自研会话界面仍在仓中但已无入口（停用），待后续清理）。**双宿主现状（已知，待后续收敛）**：`embedded` 模式下 `_startEmbeddedCore` 仍会启动 stdio JSON-RPC 的 SDK 宿主 `SdkAgentHost`（`--profile sdk`，旧行为保留），同时 AI 助手 tab 另经 `DshWebHost` 启动 Web 宿主（`--profile web`），二者并存。
- **数据根**：`<应用支持目录>/agent_store/`（`drafts.v1.json` 草案、`tokens.v1.json` MCP/WS 令牌、`agent_host/` 内嵌宿主私有目录）。`agent_host/` 下：`config.v2.json`（多模型配置：`modelProfiles` + `activeId`，顶层 `model` 为当前档案投影；原子写备份 `config.v2.json.bak`）、`config.v1.json`（旧版单模型配置，仅 v2 主文件与备份均缺失时迁移读取，不再写入/修改）、`model-credentials.v1.json`（API Key，按 `credentialRef` 键保存）、`sessions/index.v1.json` + `sessions/<sessionId>.events.v1.jsonl`、`dsh_home/`（`DSH_HOME`）、`runtimes/<platform>-<arch>/<runtimeVersion>/`、`patches/legado-mcp.patch.yml`、`downloads/`、`workspace/`、`resource_cache/`（布局见 `lib/services/agent_host/agent_host_layout.dart`）。

| 模块 | 位置 | 职责 |
|---|---|---|
| 共享契约 | `lib/services/agent_host/agent_host.dart`、`agent_host_models.dart`、`agent_host_errors.dart`、`agent_host_event_mapper.dart` | `AgentHost` 接口、事件/会话/审批/提问模型、错误码、dsh 事件映射 |
| 内嵌宿主 | `lib/services/agent_host/dsh_web_host.dart`（现行）、`sdk_agent_host.dart`（旧自研会话宿主；`embedded` 模式下仍随内嵌启动流程启动，旧行为保留；与 `DshWebHost` 并存为双宿主，已知待后续收敛）、`agent_process_launcher.dart`、`agent_patch_builder.dart` | `DshWebHost`：另起 `dsh --profile web --patch <patches/legado-mcp.patch.yml> --port 0 --no-open`，解析 stdout 的 `http://127.0.0.1:<port>/?token=…` 供 WebView 加载，只接受回环 http URL 且 token 非空，超时/退出/回收/脱敏（单测 11 项）；`SdkAgentHost`（旧）：NDJSON-RPC 2.0 over stdio，initialize / prompt / stopAndRestart / shutdown，挂起交互请求上限 64；`embedded` 模式下仍会启动（双宿主现状之一）；生成临时 MCP patch |
| runtime 管理 | `lib/services/agent_host/agent_runtime.dart`、`runtime_locator_impl.dart`、`runtime_installer_impl.dart`、`zip_extract.dart`；Android 另见 `android_dsh_catalog.dart`、`android_dsh_lock.dart`、`android_dsh_dependencies.dart`、`android_dsh_tree.dart`、`android_npm_archive.dart`、`android_npm_dsh_packages.dart`、`android_node_launcher.dart`、`runtime_update_backend.dart`（`EmbeddedAndroidRuntime`） | 桌面：manifest 解析校验；定位顺序 `LEGADO_DSH_PATH`（已设置但无效时报错、不回退）→ 已校验下载 runtime → 开发期 PATH 中 `dsh`；PyPI wheel 下载 + 大小/SHA-256 校验 + 解压 + entry/companions 校验安装。Android：`runtimeInstaller` 为 null，`runtimeLocator` 为 `AndroidEmbeddedRuntimeBackend`（不读 `LEGADO_DSH_PATH`/PATH），以 `sdk-minimal` profile 运行；首次进入时 `ensureInstalled` 经官方 npm registry 获取 `@deepseek-ai/dsh` 元数据与 tarball，按已落盘的 rc.3 锁清单 `assets/dsh/android-dsh-lock.json`（当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留））校验 SHA-512 SRI、包结构、版本与兼容约束、MIT 许可，解包并做目录树哈希校验；独立检查更新/下载/激活/回退复用 `RuntimeUpdateBackend` 接口 |
| 配置/凭据/会话存储 | `lib/services/agent_host/agent_model_config.dart`、`file_agent_host_config_store.dart`、`file_model_credentials_store.dart`、`model_credentials_store.dart`、`agent_session_store.dart`、`file_agent_session_store.dart`、`agent_host_layout.dart` | 多模型配置档案（`modelProfiles` + `activeId`，默认 provider `deepseek-official`、model `deepseek-v4-flash`、credentialRef `DEEPSEEK_API_KEY`）；`FileAgentHostConfigStore` 优先读 v2、v2 损坏/非法报 `invalidConfig` 不回退 v1 不覆盖、v2 主备均缺失时只读迁移 v1 为单 `default` 档案、首次保存才原子写 v2 与 `.bak`、不写 v1；API Key 以明文 JSON 保存在本机、各档案相互隔离（`1.0.2+3` 阶段；存储标识由 `effectiveCredentialStorageRef` 计算：自定义 `credentialRef` 原样、`default` 档案用 `DEEPSEEK_API_KEY`、其它档案用按 id 派生的 `PROFILE_` 标识，仅用于凭据存储；保存时拒绝复用遗留旧 Key 或变更提供方/Base URL 后沿用旧 Key；提供方/服务地址变化判定统一为 `modelEndpointChanged`/`normalizedModelBaseUrl`（忽略域名大小写、默认端口与尾斜杠），对话框提示与保存拦截共用；模型配置读取失败时对话框只提供重试/关闭、不覆盖原数据）；会话索引与事件落盘、目录布局 |
| App 接线 | `lib/app/app_runtime.dart`、`embedded_agent_host.dart`、`agent_credentials.dart`、`lib/features/reader/application/agent_integration_controller.dart`、`agent_settings_gateway_impl.dart`、`agent_chat_controller.dart` | `EmbeddedAgentHost` 代理（稳定身份、串行生命周期、事件转发、close 宽限）、三态模式切换、内嵌启动序（本地服务 → runtime 定位/安装 → 配置/凭证 → 启动或重启；`embeddedAgentHost` 即 `SdkAgentHost` 仍会启动）、`resolveEmbeddedLaunchConfig()`（不启动宿主，供 AI 助手 tab 启动 `DshWebHost` 复用本地服务/运行时/配置链）、会话控制器（旧自绘会话界面用，UI 已无入口）；Android 分支在 `app_runtime.dart` 装配 `AndroidEmbeddedRuntimeBackend` 与 `AndroidNodeLauncher`，控制器经 `EmbeddedAndroidRuntime.ensureInstalled` 触发首次安装 |
| UI | `lib/features/reader/presentation/ai_assistant/`（`ai_assistant_tab.dart`、`ai_assistant_web_view.dart`）、`reader_shell.dart`、`agent_integration_panel.dart`、`shelf_page.dart`；旧自绘会话 UI `agent_chat/**`（`agent_chat_page.dart`、`agent_chat_cards.dart`、`agent_chat_widgets.dart`、`model_config_dialog.dart`）、`embedded_agent_gate.dart`（旧自绘会话 UI 已停用/无入口，待清理；Web 宿主由「AI 助手」tab 启动） | 三态选择器、主导航第 4 个 tab「AI 助手」（WebView 渲染 dsh 官方 Web UI：加载态与启动失败重试中文占位）、旧界面保留的会话列表/对话页/工具卡/审批卡/提问卡与模型配置两级对话框（已停用）、启动/安装/错误横幅（`agent_integration_panel.dart`） |

- **进程模型**：内嵌运行时为单个官方 runtime exe（`deepseek-harness-sdk-runtime-win-x64.exe`，另有 `-rg.exe` 伴随文件），启动参数现行走 Web profile：`--profile web --patch <patches/legado-mcp.patch.yml> --port 0 --no-open`（Windows 桌面端；Android 当前内嵌运行时仅 `sdk-minimal`，入口层阻止 Web 宿主；端口 0 由内核分配，`--no-open` 不拉起系统浏览器），宿主从 stdout 解析 `http://127.0.0.1:<port>/?token=…` 交给 WebView，只接受回环 http URL 且 token 查询参数非空，异常文本/日志脱敏、不输出 token 原文；旧自研会话宿主仍使用 `--profile sdk --patch <patches/legado-mcp.patch.yml>`（NDJSON-RPC 2.0 over stdio），`embedded` 模式下仍由 `EmbeddedAgentHost`/`SdkAgentHost` 启动（旧行为保留），与 AI 助手 tab 启动的 `DshWebHost` 并存，当前为双宿主（已知，待后续收敛）；旧自绘会话 UI 已无入口（停用）；环境变量注入 `DSH_HOME`（指向 `agent_host/dsh_home/`，与用户 `~/.dsh` 隔离）、`DSH_TELEMETRY_MODE=DISABLED`（关闭遥测）、模型/凭证键（由当前 active 档案决定：只把 active 档案自己的 API Key 注入默认环境变量名 `DEEPSEEK_API_KEY`（Android 启动同样如此），接口地址变更后不沿用变更前地址的旧 Key；可选 `DEEPSEEK_BASE_URL` 来自 active 的 baseURL、`HTTP(S)_PROXY` 来自 active 的 proxyURL），其余环境键按白名单过滤；凭据不进 argv、事件或日志（统一脱敏）。`initialize` 声明 `approvalRequests: true` 与 `capabilities.userQuestions: true`，宿主经 stdio 发起 `approval/request`、`user-question/ask`。
- **AI 助手 tab 与 WebView 渲染（已实现，Windows 真机与 WebView2 渲染待验证）**：主导航（`reader_shell.dart` 的 IndexedStack/底栏/侧栏与书架页自带 NavigationBar）共 4 个 tab，顺序 书架 → 发现 → 书源 → AI 助手（`shelf_page.dart` 新增 `onOpenAssistant` 参数；旧书架「AI 助手」按钮与 `_onOpenEmbeddedAgent` 已删除）。`lib/features/reader/presentation/ai_assistant/ai_assistant_tab.dart` 在 `embedded` 模式下经 `AgentIntegrationController.resolveEmbeddedLaunchConfig()` 取启动配置 → `DshWebHost.start()` 拿带 token 的本地 URL → `AiAssistantWebView` 加载；`ai_assistant_web_view.dart` 在 Windows 用 `webview_windows` 0.4.0（WebView2），Android/iOS/macOS 用 `webview_flutter` 4.14.1，其他平台显示中文占位；加载失败可重试，界面/异常/日志不含完整地址或 token。依赖许可登记见 `THIRD_PARTY_NOTICES.md` 与 [licensing.md](licensing.md) §7。旧自绘会话界面（`agent_chat/**`、`embedded_agent_gate.dart`、`model_config_dialog.dart`）仍在仓但已无入口（停用），待后续清理。**双宿主现状（已知，待后续收敛）**：`embedded` 模式下 `SdkAgentHost`（`--profile sdk`）仍会随内嵌启动流程启动，与本 tab 启动的 `DshWebHost`（`--profile web`）并存；旧自绘会话 UI 已无入口（停用）。验收：`flutter analyze --no-pub` 0 issue；全量 `flutter test --no-pub` 2952 通过 / 0 失败 / 8 跳过（Linux 容器，Flutter 3.50.4；含 `dsh_web_host_test.dart` 11 项）；**Windows 真机运行与 WebView2 实际渲染未验证**。
- **runtime 分发与更新**：**不随仓库/安装包分发**。内置清单基线为 Windows x64 的 `deepseek-harness-runtime-bin 0.3.0rc2`（MIT，91,234,085 B，sha256 `869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c`）；首次进入内嵌模式时从官方 PyPI 下载该基线 wheel，按 `apps/reader/assets/dsh/runtime-manifest.json`（与 `scripts/dsh/runtime-manifest.json` 逐字节一致）校验后解包安装。Windows x64 的受管运行时另支持应用内独立更新、激活与回退（保留旧版与数据），已通过两版受管更新独立测试（`docs/evidence/wave-7/windows-update-smoke.md`：真实官方 0.2.2rc2→0.3.0rc2 wheel，夹具旧基线，仓库基线仍 `0.3.0rc2`）；`LEGADO_DSH_PATH` 或 PATH 等未托管来源不参与更新。**Android 单 APK 内嵌（模拟器专用 debug 入口已通过，正式入口 release APK 已通过模拟器 UI 验收，真实 API 模型与 ARM 真机待验收）**：APK 通过 Gradle 任务 `buildEmbeddedNode` 调用 `scripts/dsh/android_node/build_android_node.py` 打包 digidem/nodejs-mobile `v24.24.0-0` / Node v24.24.0（按 ABI 取 `libnode.so`、`libc++_shared.so`，用 NDK 编译 PIE 入口 `liblegado_node.so`），dsh 包不随 APK 分发，首次启用在官方 npm 获取纯 JS 包（`sdk-minimal`）与锁定依赖（按 rc.3 锁清单 `assets/dsh/android-dsh-lock.json` 校验 SHA-512 SRI 与目录树；当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留）），版本目录、`DSH_HOME`、工作区与会话/阅读侧数据相互独立，升级 App 保留；支持独立检查更新与回退（回退一次后清空上一版本）。用户不另装 Termux/Ubuntu/伴侣、无配对，模型在应用内配置（可恢复默认 `DEEPSEEK_API_KEY` 凭据，不迁移/不删旧 Key），进程内可切换会话，重启后本地记录可看但上下文不可恢复、需新建会话，SDK 仅接阅读 MCP。旧 Termux + 伴侣路线与 PRoot 探针不作验收依据；Android 16 x86_64 模拟器专用 debug 入口已通过（`docs/evidence/wave-7/android-single-app-smoke.md`），正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证），新版构建 v3 APK 已通过静态检查（`docs/evidence/wave-7/android-single-app-build.md` 第 12 节），仍 debug 签名、ARM 真机未验证，现有 Android 设备实测证据单列，[android-dsh.md](android-dsh.md) 未在真机端到端验收。更新、校验来源与回退规则见 [dsh-updates.md](dsh-updates.md)；许可与合规要点见 `THIRD_PARTY_NOTICES.md`、`docs/evidence/wave-7/runtime-license-inventory.md`。
- **MCP/WS 关系**：内嵌与外接共用同一本地 MCP Server（15 工具）与调试 WebSocket。进入内嵌模式时先确保 `ServiceHost` 本地服务运行，再把回环 `mcpEndpoint` 与令牌写入 patch 供内嵌 runtime 的 MCP 客户端连接；草案确认保存仍只由本机 UI（`AgentIntegrationController.confirmDraft`）发起。
- **多模型配置档案与按档案隔离的本地 API Key（`1.0.2+3` 候选已随 `1.0.3+4` 试用版发布）**：`config.v2.json`（schemaVersion 2）保存 `modelProfiles`（≥1、`id` 唯一、`^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`，`name` 可空、展示名回退为 model 值）与 `activeId`，顶层 `model` 仍为 active 投影；每档案含 provider/model/credentialRef/baseURL/proxyURL/reasoningEffort/maxTokens（校验同模型配置，非法按 `invalidConfig` 报错）。只有 active 被启动与重启使用；新增/编辑/删除非 active 档案或清除其 Key 只落盘不重启；改为当前、编辑 active、写入/清除 active Key 会重启宿主（中断当前回合、丢失会话上下文，本地历史可看、需新建会话；失败时配置回滚或提示错误，清 Key 后重启失败不回滚）。删除当前档案顺位切换并重启，仅剩一个拒绝删除；删除配置不清理已保存 Key（删除配置不等于清除 Key）。各档案的本地 API Key 相互隔离：清除 Key 只影响该档案，接口地址（Base URL）变更后不沿用变更前地址的旧 Key，Android 启动仍只注入当前档案到默认环境变量名 `DEEPSEEK_API_KEY`；失败恢复沿用回滚/提示规则。只读 v1 迁移：v2 主备均缺失时才读 `config.v1.json` 并迁为单 `default` 档案，不写不改 v1，首次保存才写 v2；v2 存在但损坏/非法报 `invalidConfig` 且不回退 v1、不覆盖；v2 与其 `.bak` 均缺失时重新按 v1/default 读取（单向迁移，无 v2→v1 回写）。不支持账号登录、模型自动发现或自动导入外部配置。Key 存储标识由 `effectiveCredentialStorageRef` 计算（自定义 `credentialRef` 原样、`default` 档案 `DEEPSEEK_API_KEY`、其它档案按 id 派生 `PROFILE_` 标识，仅用于凭据存储）；保存时新档案（非 `default`）存在遗留旧 Key 或已有档案变更提供方/Base URL 后仍保留旧 Key 的，拒绝保存并提示填写新 Key 或先清除原 Key。接口地址变化按 `modelEndpointChanged` 统一判定（忽略域名大小写、默认端口、尾斜杠，等价地址不拦截；scheme/host/非默认端口/路径差异仍拦截）；模型配置读取失败（v2 损坏/非法、字段越界）时对话框显示读取失败并只提供重试/关闭，不进入编辑保存、不写入默认值、不覆盖原数据。详见 [agent-integration.md](agent-integration.md) §11.8。
- **安全边界与限制**：`mcpEndpoint` 必须为回环 http(s) URL；所有本地服务仅回环监听。模型 `baseURL` 允许绝对 http(s) URL（无 userinfo/query/fragment），使用明文 `http` 时 API Key 与请求内容会明文传输，应使用 `https`。API Key 与 MCP/WS 令牌以明文 JSON 存于应用私有数据目录（`agent_store/agent_host/model-credentials.v1.json`、`agent_store/tokens.v1.json`）；多模型配置文件本身不含 API Key，各档案的本地 API Key 相互隔离并明文保存在本机（未加密，删除配置不等于清除 Key）；Android 启动仅注入当前 active 档案到默认环境变量名 `DEEPSEEK_API_KEY`，非默认凭据的 active 启动仍被拒并可显式恢复为默认凭据（不迁移/不删除旧 Key、不显示旧键名）；变更接口地址后不沿用变更前地址的旧 Key（防止误用旧 Key，保存时校验并拒绝，需重新填写或先清除旧 Key）；`patches/` 中临时 patch 含 MCP 令牌明文；操作系统账号即隔离边界，界面与文档应提示不要分享数据目录。`--profile sdk` 不支持取消单个回合（界面提供「停止并重启」，会中断回合并丢失上下文）；无协议级版本协商/能力探测（运行时版本由 App 侧版本库管理，见 [dsh-updates.md](dsh-updates.md)）；会话标题取首条 prompt 前 32 字符。真实模型已用官方 `deepseek-v4-flash` 单次验收（1 次 prompt；`docs/evidence/wave-7/acceptance-real-model.md`），多样本稳定性、真实网站与输出质量未系统验证；7K stub 仅验证链路。Android 内置 PRoot 因许可阻塞未采纳（`docs/evidence/wave-7/android-probe/report.md`）；Android 单 APK 内嵌 dsh 的模拟器专用 debug 入口已通过，正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证），不构成官方 Android 支持，iOS 不承诺（见 [android-dsh.md](android-dsh.md)）；iOS/macOS/Linux/HarmonyOS 的应用内嵌未构建/未验证。**Android 会话与凭据边界**：同一宿主进程内可切换会话并继续上下文；dsh 是 APK 进程内的子进程，系统回收后台进程、用户划掉应用、停止并重启或切换运行时都会结束 dsh 进程，会话上下文保存在 dsh 侧、不随聊天记录持久化，重启后本地聊天记录可看但上下文不可恢复，界面提示“会话上下文已丢失，请新建会话继续”。聊天记录与书源等阅读侧数据保留，但不等于对话上下文保留。Android 内嵌只支持默认凭据变量 `DEEPSEEK_API_KEY`，可恢复默认凭据（不迁移/不删旧 Key）。Android 16 x86_64 模拟器专用 debug 入口已通过（`docs/evidence/wave-7/android-single-app-smoke.md`），正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）（以往模拟器证据与旧伴侣实验不等同本路线验收）。官方上游仅提供 Linux/Windows/macOS 等平台包。

## 3. 数据流（示意）

1. 用户搜索 → 客户端调用书源引擎 → 引擎对每个启用书源执行搜索规则 → 协议适配层发出 HTTP 请求并求值 → 返回书籍列表。
2. 打开书籍 → 拉取详情与目录 → 获取正文 → 阅读器渲染并缓存。
3. 外置 Agent → 通过 MCP 工具读取/写入书源与调试任务 → 客户端通过调试 WebSocket 回传执行日志。

## 4. 待定事项（Wave 2 设计阶段确认）
- 书源 JS 规则执行方案（跨端一致性、安全沙箱）。
- HarmonyOS 的 Flutter 适配路径（OpenHarmony Flutter 分支或独立方案）。
- 本地服务端口冲突处理与鉴权策略。
