# 架构设计

> 现状（2026-12-28）：生产内嵌入口已统一为单一 Web 宿主，Android 与桌面共用控制器生命周期；AI 助手 tab 只显示官方 dsh Web UI，不另起进程。实现与验证边界见 §2.5。
>
> 历史验收：Wave 1–5 已完成；Wave 6 发布验收仍有平台与人工签字缺项。Wave 7 旧 SDK 路线曾完成 Windows stub 与官方 `deepseek-v4-flash` 单次验收，不能作为现行 Web 入口的真实模型验收。原始证据保留在 `docs/evidence/wave-5/`、`wave-6/`、`wave-7/`。
>
> 已知限制：JS 规则仍走 `JsEvaluator` 桩；`proxy`/`dnsIp` 暂不支持；Web API 1234 未实现；MCP 不提供 SSE、Resources 或 notifications 推送。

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
│            │              │  - Web 1234（预留，未实现）     │  │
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
  - **Web 服务**：`127.0.0.1:1234` 为预留接口，管理页与健康检查未实现；与 dsh 动态端口的 Web UI 不同。
- 所有本地服务默认仅绑定回环地址，是否启用由用户显式开关控制。

### 2.5 内嵌 Agent 宿主（现行 Web 入口）

#### 入口与单宿主约束

- 接入模式为 `off` / `external` / `embedded`，持久化键 `reader.agent.v2`，兼容迁移旧 `reader.agent.v1`。外接模式沿用 §2.4，不带应用内会话 UI。
- 生产链路：`AgentIntegrationController` → `EmbeddedAgentHost` → `WebAgentHost` → `DshWebHost`。控制器负责本地服务、运行时准备、启动、重试、更新与回退；`EmbeddedAgentHost` 串行切换 `WebAgentHost`，内部唯一 `DshWebHost`，同一时间只管理一个内嵌 Web 运行时进程。
- 主导航第 4 个 tab「AI 助手」只读控制器的 `embeddedWebUri` 与状态，并用 WebView 加载页面。切换 tab 不创建或停止宿主；失败重试也交给控制器，不另起进程。
- 旧 `SdkAgentHost` 仅用于兼容测试，生产不创建；旧自绘会话页已无入口。会话、模型配置、审批和提问由官方 Web UI 管理，不把 Web 页面能力冒充 Flutter SDK 能力。

#### 模块边界

以下路径以 `apps/reader/` 为根：

| 模块 | 主要位置 | 职责 |
|---|---|---|
| 统一装配 | `lib/app/app_runtime.dart`、`embedded_agent_host.dart` | 桌面与 Android 均创建 `WebAgentHost`；代理保持稳定身份并串行处理生命周期 |
| Web 宿主 | `lib/services/agent_host/web_agent_host.dart`、`dsh_web_host.dart` | 启动单个 Web 进程、解析就绪 URI、报告退出、等待回收；未确认旧进程退出时拒绝新启动 |
| 接入控制 | `lib/features/reader/application/agent_integration_controller.dart`、`agent_runtime_update.dart` | 三态切换、本地 MCP、安装/重试、更新/激活/回退及重连 |
| 页面呈现 | `lib/features/reader/presentation/ai_assistant/ai_assistant_tab.dart`、`ai_assistant_web_view.dart` | 就绪后加载 URI；未启用、准备中、失败和不支持的平台显示中文提示 |
| 运行时 | `lib/services/agent_host/runtime_locator_impl.dart`、`runtime_installer_impl.dart`、`android_embedded_runtime_backend.dart`、`android_node_launcher.dart`、`android_web_profile.dart` | 桌面 wheel 定位与校验；Android 内置 Node、npm 包与专用 Web 兼容 patch |
| 存储与兼容 | `lib/services/agent_host/agent_host_layout.dart`、`file_agent_host_config_store.dart`、`file_model_credentials_store.dart`、`file_agent_session_store.dart` | 应用私有目录、既有配置/凭据及旧 SDK 记录兼容；不代表 Web 会话由 Flutter 索引管理 |

#### 启动、安全与更新

- 桌面运行参数为 `--profile web --patch <legado-mcp patch> --port 0 --no-open`。动态端口由内核分配，不打开系统浏览器；宿主只接受带非空 token 的回环 HTTP URI，异常与日志不输出完整地址、API Key 或 token。
- Android 由 `AndroidNodeLauncher` 用 APK 内置 Node v24.24.0 执行已校验的 npm JS 入口。生产使用官方 `web` profile，并依次加载专用 `android-web-compat.patch.yml` 与阅读 MCP patch，不替换为 `sdk-minimal`。兼容 patch 保留认证、网页、会话、MCP 与权限服务，禁用不适用的桌面/原生功能；旧 SDK profile 只用于兼容测试。
- 本地 Web 与 MCP/调试 WS 只监听回环。Android Web 参数仅允许动态端口 `0`，显式 host 只能为 `127.0.0.1`；回环请求直连，不经代理。Node 子进程不经过 shell，环境按白名单构造。
- `DSH_HOME` 位于应用私有目录并与用户 `~/.dsh` 隔离；遥测关闭。MCP 令牌写入本地临时 patch，不进 argv；API Key 经子进程环境传递，不写入日志。
- 更新、激活、回退与重启走同一生命周期串行链：等待旧进程退出后启动目标版本，验证就绪后才切换默认版本；控制器发布新 URI，tab 随之重连。未确认退出或切换结果时提示错误，不并发补起第二个宿主。退出应用时先阻止续启，再由 `AppRuntime.close()` 关闭统一宿主和本地服务。
- 内嵌与外接共用 MCP `127.0.0.1:1236/mcp`（当前 15 工具）及调试 WS `1235`。Agent 生成的草案仍须本机「Agent 接入」面板确认，不能直接写入正式书源库。

#### 分发与数据

- Windows x64 受管基线为 `deepseek-harness-runtime-bin 0.3.0rc2`，按 `apps/reader/assets/dsh/runtime-manifest.json` 下载并校验 wheel、入口与伴随文件；它与 `scripts/dsh/runtime-manifest.json` 保持一致。定位顺序为有效 `LEGADO_DSH_PATH` → 已校验受管版本 → 开发期 PATH；显式路径无效即报错。
- Windows 受管版本支持独立更新与回退，未托管来源不参与。既有两版测试见 [windows-update-smoke.md](evidence/wave-7/windows-update-smoke.md)，不等同于现行 Web 入口或发布验收。
- Android 只需一个 APK，不另装 Termux、Ubuntu 或伴侣，也不下载/执行桌面 Linux wheel。Node 随 APK 分发，dsh JS 包首次启用时从官方 npm 获取；安装校验沿用 `assets/dsh/android-dsh-lock.json`、SRI 与目录树规则。旧 npm/模拟器验收范围见 [android-js-dependencies.md](evidence/wave-7/android-js-dependencies.md)、[android-single-app-smoke.md](evidence/wave-7/android-single-app-smoke.md) 与 [android-release-ui.md](evidence/wave-7/android-release-ui.md)，不可直接外推为当前 Web 路线通过。
- 数据根为 `<应用支持目录>/agent_store/`：`drafts.v1.json` 保存草案，`tokens.v1.json` 保存 MCP/WS 令牌；`agent_host/` 下保存既有 `config.v2.json`/备份、API Key、旧 SDK 会话记录、`dsh_home/`、`runtimes/`、`patches/`、`workspace/` 等。配置迁移与按档案隔离 Key 的兼容规则见 [agent-integration.md](agent-integration.md) §11.8；旧记录可读不等于 Web 能恢复旧 SDK 上下文。
- API Key 与令牌在应用私有目录明文保存，不能分享数据目录；删除模型配置不等于清除 Key。模型地址建议使用 HTTPS，明文 HTTP 会明文传输 Key 与请求内容。许可与更新规则见 [licensing.md](licensing.md)、[dsh-updates.md](dsh-updates.md)。

#### 验证边界

- Linux ARM64 隔离环境已用真实官方 `0.3.0-rc.2` 补验重启：进程峰值 **1**、退出码 **0**、关闭后残留 **0**、停止后端口重绑通过；不调用真实模型。早期启动、登录跳转与静态资源探针另见 [verify.md](evidence/dsh-web-ui/verify.md)，两次验证范围分开记录。
- Android Web 兼容树仅在 Linux 环境启动验证，**不是 Android 真机或系统 WebView 实测**，不能据此确认设备兼容性、真实 MCP 业务、设备更新/回退或发布通过。
- 当前 Web 入口的 Android 实机、真实模型、Windows WebView2 渲染与关窗流程，以及本轮构建、签名和发布产物均未据此验收。历史 Android 模拟器记录、Windows 旧 SDK 单样本模型验收和旧 PRoot/伴侣实验各自保留，不替代当前验收；其余平台的应用内 Web 集成仍待验证。

## 3. 数据流（示意）

1. 用户搜索 → 客户端调用书源引擎 → 引擎对每个启用书源执行搜索规则 → 协议适配层发出 HTTP 请求并求值 → 返回书籍列表。
2. 打开书籍 → 拉取详情与目录 → 获取正文 → 阅读器渲染并缓存。
3. 外置 Agent → 通过 MCP 工具读取/写入书源与调试任务 → 客户端通过调试 WebSocket 回传执行日志。
4. 内嵌模式 → 控制器准备本地服务与运行时 → 统一 Web 宿主发布 URI → AI 助手 tab 加载官方页面；工具调用仍经本地 MCP，草案由用户确认。

## 4. 待定事项（Wave 2 设计阶段确认）
- 书源 JS 规则执行方案（跨端一致性、安全沙箱）。
- HarmonyOS 的 Flutter 适配路径（OpenHarmony Flutter 分支或独立方案）。
- 本地服务端口冲突处理与鉴权策略。
