# 外置 Agent 接入（dsh / MCP / 调试 WebSocket）

> 适用版本：legado MCP Server（回环 `127.0.0.1:1236/mcp`）、调试 WebSocket（`127.0.0.1:1235`）与 dsh（DeepSeek Harness）`0.3.0-rc.3`（外接模式）。
> 本文 §1–§10 描述外置 dsh 回环接入；§11 描述 Wave 7 新增的**内嵌 dsh 模式**（App 直接启动官方 runtime 子进程，使用同一 MCP/调试服务）。协议细节见 `docs/compat/legado-compat-spec.md`，面板设计见 `docs/design/interaction-design.md`；运行时独立更新、回退与 Android 实验性本机伴侣见 [dsh-updates.md](dsh-updates.md)、[android-dsh.md](android-dsh.md)。
>
> **现行入口说明（Wave 6/7 三态面板）**：App「Agent 接入」面板现为三态选择器「关闭 / 外接 dsh / 内嵌 dsh」，没有单独的「总开关」或单独的 MCP/调试 WS 开关；选择「外接 dsh」即本文 §1–§10 所说的启用方式，本地 MCP 与调试 WS 一并启动并在面板中分别显示状态与令牌。Web 管理页 `1234` 未实现（不存在该页面）。旧单开关界面仅见 Wave 5 时点的历史截图与验收记录。

## 1. 适用范围与安全边界

- 所有本地服务只监听回环地址 `127.0.0.1`：MCP `1236`（路径 `/mcp`）、调试 WebSocket `1235`、Web 服务 `1234`（当前未实现）。外置 Agent 必须与 App 在同一台机器上运行。
- 「Agent 接入」默认关闭（模式为「关闭」），需用户在 App 中显式把接入模式切到「外接 dsh」（或 §11 的「内嵌 dsh」）；选择「外接 dsh」后仅在本机回环地址启动本地 MCP 与调试 WS，状态在面板分别显示。MCP 访问令牌必填，没有令牌的请求会被拒绝。
- MCP 使用请求头 `X-Legado-Token`；调试 WebSocket 使用握手子协议传递令牌。令牌只在 App「Agent 接入」面板中查看与轮换。
- 会话与草案数据仅保存在本机；本接入不提供任何远程访问或云端同步能力。
- `scripts/dsh/legado.patch.example.yml` 只含占位符；生成的 patch 文件包含真实令牌，请放在本地临时目录，不要提交到仓库或发给他人。
- 服务端校验 Host / Origin：仅接受回环主机（`localhost`、`127.0.0.1`、`[::1]`）及绑定地址/设备局域网地址策略，非回环 Host 或浏览器页面的 Origin 会被 `403` 拒绝。不要从网页前端直接连接 MCP / 调试 WS。

## 2. 前置条件

1. legado-cross App 已运行，并在 App「Agent 接入」面板的「接入模式」中选择**外接 dsh**；面板中 MCP 状态为运行中、调试 WS 状态按需查看（两者状态分别判断，任一异常会在对应状态卡显示错误）。
2. 已从同一面板复制 MCP 访问令牌（token）。
3. 已全局安装 dsh `0.3.0-rc.3`（`dsh --version` 应输出 `0.3.0-rc.3`）；dsh 需要 Node.js ≥ 24.9（`node --version` 检查）。
4. 可使用 PowerShell 5.1+（`powershell.exe`）或 PowerShell 7+（`pwsh`）运行启动脚本。脚本无第三方依赖。

## 3. 三步接入

### 第 1 步：复制 MCP token

打开 legado-cross App 的「Agent 接入」面板，确认接入模式已选「外接 dsh」且 MCP 状态为运行中，点击复制 MCP Token。令牌由用户持有，应用重启或轮换后以面板当前值为准。

### 第 2 步：运行启动脚本

在仓库根目录执行：

```powershell
pwsh scripts/start-dsh-agent.ps1 -Token '<从 App 面板复制的 token>'
```

只想检查生成的命令行而不启动 dsh：

```powershell
pwsh scripts/start-dsh-agent.ps1 -Token '<token>' -DryRun
```

脚本参数：

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `-Token` | （必填） | MCP 访问令牌；为空或仅空白会直接报错并提示从 App 面板复制。 |
| `-Port` | `3080` | dsh web 端口；`0` 表示由系统分配。 |
| `-DryRun` | 关 | 生成 patch、打印完整命令行与 patch 路径后退出 0，不启动 dsh。 |
| `-PatchOutput` | `$env:TEMP\legado-dsh\legado.patch.yml` | 生成的 patch 文件路径（UTF-8 无 BOM）。 |
| `-AppMcpUrl` | `http://127.0.0.1:1236/mcp` | legado MCP 端点；与模板默认值不同时替换模板中的 `url`。 |

脚本执行的动作：

1. 读取脚本同目录下的 `scripts/dsh/legado.patch.example.yml`（相对脚本位置解析）。
2. 把占位符 `__LEGADO_TOKEN__` 替换为令牌（YAML 双引号安全转义）；若 `-AppMcpUrl` 非默认则同步替换 `url`。
3. 创建输出目录并以 UTF-8 无 BOM 写入 `-PatchOutput`；写入失败会报错。脚本不会修改 `$DSH_HOME` 下的任何文件（若输出路径位于该目录下会直接拒绝）。
4. 以固定参数顺序启动：

   ```text
   dsh --profile web --patch <PatchOutput> --no-open --port <Port>
   ```

   参数顺序不可调换：dsh launcher 只解析自身已知 flag，遇到首个未知 token 后其余全部透传给 app；把 `--patch` 放到 `--no-open`/`--port` 之后会变成 app 参数而失效。dsh 的会话 URL 会出现在其 stdout 中，按提示在浏览器打开会话。脚本把 dsh 的退出码原样返回。
5. 输出提示：保持 App 运行且接入模式为「外接 dsh」；在 App 中轮换 token 后需重新运行本脚本。

### 第 3 步：在 dsh 会话中调用工具

打开 dsh 输出的会话 URL，在会话里让 Agent 使用 legado 工具。dsh 的 MCP 客户端（2.2.0）把工具命名为 `mcp__legado__<tool>`，例如：

- “列出 legado 里的书源” → `mcp__legado__list_sources`
- “用 legado 调试这个书源：... ” → `mcp__legado__debug_source`

如果 Agent 报连接失败：确认 App 仍在运行、接入模式为「外接 dsh」、面板 MCP 状态为运行中（MCP 1236 正在监听）且 token 与面板一致。

#### 可选：headless 一次性任务（自动化验证路径）

`start-dsh-agent.ps1` 固定以 `--profile web` 启动交互式 dsh；如需一次性任务（如 CI/本地自动化验证），可生成 patch 后直接用 headless profile（已用 dsh `0.3.0-rc.3` 实测）：

```powershell
# 1) 生成包含真实令牌与动态 MCP 端口的 patch（不启动 dsh）
pwsh scripts/start-dsh-agent.ps1 -Token '<token>' -AppMcpUrl http://127.0.0.1:<mcp端口>/mcp -PatchOutput "$env:TEMP\legado-dsh\legado.patch.yml" -DryRun
# 2) 一次性任务：task 传 `-` 表示从 stdin 读取提示词（Windows 下含换行的长 prompt 建议走 stdin，避免命令行参数被截断）
'你的任务提示词…' | dsh --profile headless --patch "$env:TEMP\legado-dsh\legado.patch.yml" --approval-policy never -
```

- `--patch` 必须排在 app 级参数（如 `--approval-policy`）之前，否则 dsh 会报 `unknown option '--patch'`。
- 该路径仍需 App 侧本地服务（真实 `ServiceHost` 或测试驱动中的动态端口）已启动且 token 一致；自动化验证记录见 `docs/evidence/wave-5/l2-dsh-web.md`。

## 4. 鉴权与 token 轮换

- MCP：每个请求携带 `X-Legado-Token: <token>`。令牌不匹配或缺失时 MCP 返回 `401`，正文为 `Web 书源访问令牌未配置或不正确`。
- 调试 WebSocket：握手请求头 `Sec-WebSocket-Protocol: legado, legado.token.<base64url(令牌 UTF-8，无填充)>`；`legado` 必须为第一项，令牌保护开启时恰好两项。不匹配时握手返回 `403`，正文同上。
- Host / Origin 校验失败返回 `403`（MCP 为 `Forbidden host` / `Forbidden origin`；调试 WS 为 `Forbidden`）。
- 轮换：在 App「Agent 接入」面板轮换 token 后，旧 token 立即失效；重新运行 `scripts/start-dsh-agent.ps1 -Token '<新 token>'`（脚本重新生成 patch），并重启 dsh 进程使新 patch 生效。已运行的 dsh 不会热更新令牌。

## 5. 工具清单

当前 15 个工具（`apps/reader/lib/services/mcp/mcp_tools.dart`）。其中 `save_source`、`delete_sources`、`debug_source` 的远程调用只生成/验证书源草案，**不会直接写入正式库**；需在本机 App 的「Agent 接入」面板底部「书源草案」区确认保存（未验证的先点「调试」，过期需重新调试；覆盖已有书源、取消/删除草案均有二次确认）。最终工具总数与参数以 `tools/list` 返回为准，不要硬编码数量。

草案语义补充：

- 同一书源地址（`bookSourceUrl`）只保留一份草案（含已确认的 applied 草案；修订会重置为 unverified 并清空 applied）；后写的 `save_source` 或 `debug_source` 候选源会覆盖同 URL 草案并递增 `revision`（同 URL 的 delete 草案会被转为 upsert 草案）。
- `applied`（已确认保存）的草案不可再验证、不可取消；`debug_source(draftId)` 命中 applied 草案时返回错误「草案已确认保存，不能重新验证」。
- 客户端取消 `debug_source`（`notifications/cancelled`）会中止进行中的验证，并保持草案验证前的状态（不置为 failed/verified、不写盘）；取消在阶段边界生效，单阶段内最长延迟至该阶段超时或 HTTP 返回；已取消调用的响应可能不会再返回给客户端。
- `delete_sources` 逐 URL 隔离：某个地址创建失败不影响其余地址，返回错误时会同时给出已创建的草案清单与失败项；返回 JSON 含显式 `partial` 字段（部分成功/取消为 `true`，全部成功为 `false`），取消时另含 `cancelled: true` 并说明「已取消：剩余书源未处理」，已创建部分保留待本机确认。

| 工具（`mcp__legado__` 前缀） | 用途 | 关键参数 |
| --- | --- | --- |
| `save_source` | 创建或修订书源草案（不直接写入正式库；同 URL 自动修订 revision+1），需在本机 App 的「Agent 接入」面板确认保存；不要向用户声称已保存 | `source`（必填，JS 原文、JSON 文本或对象）；`format`：`js` / `json`，缺省自动识别 |
| `debug_source` | 候选/草案验证或按调试 key 调试书源，返回阶段结果与日志汇总。带 `draftId` 验证该草案；带 `source` 先创建草案再验证（仅生成草案，需本机确认，不要声称已保存）；仅带 `url` + `key` 沿用已保存书源调试（不建草案） | `draftId`（可选）；`source` / `sourceJson`（可选，候选书源）；`url`、`key`（仅 url 调试路径必填）；`timeoutSec`（10..600，默认 120） |
| `list_sources` | 列出书源摘要，可按名称或地址过滤 | `search`（可选关键词） |
| `get_source` | 按书源地址读取完整书源 JSON（美化输出） | `url`（必填） |
| `delete_sources` | 按书源地址批量创建删除草案（不直接删除正式书源），需在本机 App 的「Agent 接入」面板确认；不要向用户声称已删除 | `urls`（string[]，必填） |
| `get_http_logs` | 列出最近的 HTTP 日志摘要（新 → 旧） | `limit`（默认 50） |
| `get_http_log` | 按 id 读取单条 HTTP 日志详情（已脱敏） | `id`（integer，必填） |
| `set_http_log_recording` | 开启或关闭 HTTP 日志记录（不清空已有记录） | `enabled`（boolean，必填） |
| `get_cookies` | 读取指定地址适用的 Cookie 文本 | `url`（必填） |
| `set_cookie` | 将 `name=value`（分号分隔）合并写入指定地址的 Cookie，并在支持持久化时等待落盘完成 | `url`、`cookie`（必填） |
| `clear_cookies` | 清理指定地址适用域名的全部 Cookie，并在支持持久化时等待落盘完成 | `url`（必填） |
| `eval_js` | 在指定书源上下文中执行 JS（当前为桩，返回不支持错误） | `js`（必填，≤ 1 MiB）；`url`（可选）；`timeoutSec`（5..600，默认 60） |
| `check_source` | 批量校验书源可用性（最多 50 个） | `urls`（string[]，最多 50 项，必填） |
| `list_drafts` | 列出全部书源草案（按更新时间倒序），含操作类型、状态与验证结果 | 无（`{}`） |
| `get_draft` | 读取指定草案的完整内容（候选书源、验证阶段、`verifiedAgainstRevision` 与错误） | `id`（草案 id，必填） |

## 6. 调试 WebSocket 接入

- 端点：`ws://127.0.0.1:1235`。路由：`/bookSourceDebug`、`/searchBook`（`/rssSourceDebug` 当前为占位）；其他路径握手返回 `404`。
- 握手子协议：`Sec-WebSocket-Protocol: legado, legado.token.<base64url(令牌 UTF-8，无填充)>`；`legado` 必须第一项，开启令牌保护时恰好两项。实现见 `apps/reader/lib/services/debug_ws/ws_protocol.dart:22`。
- 首条消息（10 秒内）：`{"key":"<关键词或入口>","tag":"<bookSourceUrl>"}`；`tag` 可选。超时或格式错误以 `1008` 关闭；缺 key / 书源不存在 / 通道被占用时发送提示文本后正常关闭。
- 调试输出：纯文本逐行日志（带耗时前缀）；中间态 `10/20/30/40` 不发送；遇到终态 `1000`（解析完成）或 `-1`（错误）发送对应日志后，服务端以 `1000` 正常关闭（原因 `调试结束`）。
- 心跳与限制：服务端每 30 秒发送 ping；单条消息（含首条）UTF-8 上限 `64 KiB`，超限以 `1009` 关闭；最多 16 个并发连接；调试通道同一时间只允许一个会话。配置见 `apps/reader/lib/services/debug_ws/debug_ws_config.dart`。
- `/searchBook`：发送 `{"key":"<关键词>"}`，返回 SearchBook 数组 JSON，每项含 `origin`（书源地址）、`originName`（书源名称）等字段，随后以 `1000` 关闭（原因 `Search finish`）。

## 7. 协议兼容说明

- MCP 协议版本：`2025-06-18`（`apps/reader/lib/services/mcp/mcp_server.dart:14`）。
- 连接顺序（与 dsh 的 MCP 客户端 2.2.0 一致）：客户端先 `POST /mcp` 发送 `server/discover`；服务端返回 HTTP `200`、JSON-RPC `error.code = -32601`（无 `Mcp-Session-Id` 头）。客户端据此回退到 legacy 流程：`initialize` → `notifications/initialized`（`202` 空体）→ `tools/list`。`server/discover` 的 `-32601` 是预期行为，不是故障。
- 会话与请求头：`POST /mcp` 要求 `Content-Type: application/json`；初始化响应返回 `Mcp-Session-Id`，后续请求携带该会话头；鉴权使用 `X-Legado-Token`。`DELETE /mcp` 可关闭会话。
- `GET /mcp`（SSE 流）返回 `405 Method Not Allowed`（`Allow: POST, DELETE`）；客户端应容忍并继续使用 POST 请求/响应模式，不要依赖 SSE。
- 已知限制：MCP 不支持 SSE、Resources 与 notifications 推送；工具结果均为文本内容。`eval_js` 为桩实现；Web API 1234 未实现；所有本地服务仅监听回环地址。
- Host / Origin 校验实现：`apps/reader/lib/services/shared/local_access_policy.dart`。

## 8. 冒烟取证

App 运行且已有 token 时，执行：

```powershell
node scripts/agent-smoke/mcp-smoke.mjs --token '<token>' --expect-tools 15
```

脚本按固定序列验证并逐步打印 PASS / FAIL：`server/discover`（HTTP 200、`-32601`、无 session 头）→ `initialize`（HTTP 200、读取 `protocolVersion` 与 `Mcp-Session-Id`）→ `notifications/initialized`（202 空体）→ `tools/list`（工具数量与名称）→ `GET` SSE 返回 405。全部通过输出 `SMOKE PASSED` 并退出 0；任一步失败立即退出 1。工具数量变化时可去掉 `--expect-tools 15` 或改为实际数量；支持 `--url`、`--timeout`（默认 8000ms）参数。

## 9. 故障排查

| 现象 | 可能原因与处理 |
| --- | --- |
| 端口被占用 / 服务起不来 | MCP `1236` 或调试 WS `1235` 被占用时，`ServiceHost` 只记录启动错误、不阻塞 App UI；关闭占用进程或调整端口后重启 App。dsh 的 `--port` 被占用时改用 `-Port <其他端口>` 或 `-Port 0` 让系统分配。 |
| token 不匹配 | MCP 返回 `401`（`Web 书源访问令牌未配置或不正确`），调试 WS 握手返回 `403`。从 App「Agent 接入」面板重新复制 token，重新运行脚本；轮换后需重启 dsh。 |
| `403 Forbidden host` / `Forbidden origin` / `Forbidden` | 请求的 Host 或 Origin 不是回环/允许的主机。不要用浏览器页面或其他主机访问；dsh 作为本机进程访问 `127.0.0.1` 不受影响。 |
| dsh 已启动但 MCP 工具不可用 | patch 中 `failOnStartupError: false` 使 MCP 未连接时不阻塞 dsh 启动。检查 App 是否运行、接入模式是否为「外接 dsh」、MCP 状态是否为运行中（1236 是否监听）、token 是否一致；然后重新启动 dsh 会话。 |
| 查看启动日志 | 查看 dsh 启动日志：Windows 为 `%USERPROFILE%\.dsh\logs\startup-*.log`（其他平台对应 `~/.dsh/logs/startup-*.log`）。 |
| 静态校验 patch | 运行 `dsh --profile web --patch <patch 文件> --dump-config` 打印合成后的配置树并退出，不启动会话。若报 `patch: entry not found`，通常是 patch 缺少 `- insert:` 顶层键（不能直接写裸 `- id:`）。 |
| 工具调用超时 | 模板已设 `toolCallTimeoutMs: 180000`；`debug_source` 默认超时 120 秒，调试耗时较长时确认 Agent 端超时不低于此值。 |

## 10. 相关文件

- `scripts/dsh/legado.patch.example.yml`：patch 模板（只含占位符）。
- `scripts/start-dsh-agent.ps1`：生成 patch 并以固定参数顺序启动 dsh。
- `scripts/agent-smoke/mcp-smoke.mjs`：MCP 冒烟取证脚本。
- `apps/reader/lib/services/mcp/mcp_server.dart`、`mcp_tools.dart`、`mcp_access.dart`、`mcp_config.dart`：MCP 实现。
- `apps/reader/lib/services/debug_ws/ws_protocol.dart`、`ws_sessions.dart`、`debug_ws_config.dart`、`debug_ws_server.dart`：调试 WebSocket 实现。
- `apps/reader/lib/services/shared/local_access_policy.dart`：Host / Origin 访问策略。
- `apps/reader/lib/app/service_host.dart`：本地服务装配与启动/停止。
- `docs/compat/legado-compat-spec.md`：协议兼容规范。
- `docs/evidence/wave-5/l1-offline.md`、`l2-dsh-web.md`：L1 离线 / L2 真实 dsh 闭环验证证据与人工确认清单。

## 11. 内嵌 dsh 模式（Wave 7）

外接 dsh（§1–§10）之外，App 可直接启动并管理官方 dsh runtime 子进程（内嵌模式），用户无需安装 Node/dsh。

> **现行入口（2026-12-27 起；已实现 / Windows 真机与 WebView2 渲染待验证）**：内嵌 dsh 不再在书架点「AI 助手」进入自研会话页，而是**主导航第 4 个 tab「AI 助手」**（顺序 书架 → 发现 → 书源 → AI 助手；`reader_shell.dart` 的 IndexedStack/底栏/侧栏与书架页自带 NavigationBar 均已加入，`shelf_page.dart` 新增 `onOpenAssistant` 参数，旧书架「AI 助手」按钮与 `_onOpenEmbeddedAgent` 已删除）。`embedded` 模式下该 tab 经 `AgentIntegrationController.resolveEmbeddedLaunchConfig()` → `DshWebHost.start()` 启动 `dsh --profile web --patch <legado-mcp patch> --port 0 --no-open`，解析 stdout 的 `http://127.0.0.1:<port>/?token=…`，用 WebView 渲染 dsh 官方 Web UI（Windows 走 `webview_windows` 0.4.0 / WebView2，iOS/macOS 代码层走 `webview_flutter` 4.14.1，其他平台显示中文占位；Android 当前在 `ai_assistant_tab.dart` 代码层阻止启动内置 Web 宿主并显示「当前平台暂不支持内嵌 dsh 界面」占位）。旧自研会话界面（`agent_chat/**`、`embedded_agent_gate.dart`、`model_config_dialog.dart` 等）仍在仓中但**已无入口（停用）**，待后续清理；下文 §11.1 步骤 2、§11.5 与 §11.8 中关于自研会话页/模型配置对话框的操作为停用前行为，现行以 dsh 官方 Web UI 为准。**双宿主现状（已知，待后续收敛）**：`embedded` 模式下 `AgentIntegrationController._startEmbeddedCore` 仍调用 `embeddedAgentHost.start(...)` 启动 SDK 宿主 `SdkAgentHost`（`--profile sdk`，stdio NDJSON-RPC，旧行为保留），而「AI 助手」tab 另经 `DshWebHost.start()` 启动 Web 宿主（`--profile web`），当前同时存在两个宿主进程；旧自绘会话 UI 已无入口（停用）。验收现状：`flutter analyze --no-pub` 0 issue，全量 `flutter test --no-pub` 2952 通过 / 0 失败 / 8 跳过（Linux 容器，Flutter 3.50.4）；**Windows 真机运行与 WebView2 实际渲染未验证**。

### 11.1 首次使用与开启方式（Windows x64）
1. 在书架点「Agent 接入」，把接入模式选为**内嵌 dsh**。若本机没有可用运行时（未设置 `LEGADO_DSH_PATH`、没有已校验的下载 runtime，且 PATH 中没有开发期 `dsh`），首次进入会从官方 PyPI 下载约 91 MB 的 wheel 并校验（wheel 大小与 SHA-256、解包文件集合及 entry/companions 校验，进度显示在横幅）；之后的进入直接复用已安装 runtime。
2. 关闭面板后打开主导航第 4 个 tab「AI 助手」（书架 → 发现 → 书源 → AI 助手；旧书架「AI 助手」按钮已删除）。`embedded` 模式下该 tab 启动内嵌 dsh Web 宿主并加载 dsh 官方 Web UI（见本节开头「现行入口」）。以下第 3、4 条中的模型配置对话框与横幅属于旧自研会话页（已无入口/停用）；现行模型配置在 dsh 官方 Web UI 中进行，Windows 真机与 WebView2 实际渲染待验证。
3. 模型配置对话框分为**模型列表页**与**编辑页**两级（多模型配置档案见 §11.8，已随 `1.0.3+4` 试用版发布）。列表页显示当前使用模型，可「添加模型」、对非当前档案「设为当前」、编辑或删除档案；编辑页填写 Provider（默认 `deepseek-official`）与 Model（默认 `deepseek-v4-flash`），Base URL、代理 URL、推理强度、Max Tokens 收在默认折叠的「高级设置」中，均可留空（Base URL 如填写须为绝对 http(s) URL，不含 userinfo/query/fragment，路径为空或 `/`；明文 http 会明文传输 API Key，建议 https）。API Key 必填，保存后不回显（已保存时显示「已保存（不显示）」，留空表示沿用）；清除需二次确认。各档案的 API Key 相互隔离，保存与清除只作用于当前档案；删除配置不清除已保存的 Key；变更接口地址后不沿用变更前地址的旧 Key。配置与 Key 仅以明文保存在本机（未加密）。
4. 内嵌模式已启用时，**只有影响当前使用模型（active）的保存才会自动重启内嵌宿主并生效**（设为当前、编辑当前模型参数、写入或清除当前模型的 API Key），**无需重启 App**；新增档案、编辑/删除非当前档案、清除其他档案的 Key 只保存不重启。重启会中断正在进行的回合并丢失会话上下文，本地历史仍可查看，需新建会话继续（重新打开历史会话时会尝试 `session/resume`，失败按新会话打开并提示上下文丢失）。
- **运行时更新与手机路径（Wave 7 验收后的新工作）**：当前发布基线为 `0.3.0rc2` / `0.3.0-rc.2`（不表示用户机已完成升级）。Windows x64 受管运行时支持应用内独立更新、激活与回退，保留旧版与数据；`LEGADO_DSH_PATH` 或 PATH 等未托管路径不参与更新和回退。Android 默认走 `AndroidEmbeddedRuntimeBackend`，只需安装一个 APK，内置 Node 运行器，首次启用内嵌 DSH 需联网准备运行依赖，无需另装 Termux、Ubuntu 或配对同机伴侣，App 不下载、不执行 Linux x64/arm64 runtime 二进制，也不新增 Android 权限。旧“用户自装 Termux + proot-distro Ubuntu 24.04 并配对同机伴侣”路线仅为历史实验，不是现行安装步骤或验收依据。Android 真机与真实 API 模型未验证，不构成官方 Android 支持，iOS 不承诺。详见 [dsh-updates.md](dsh-updates.md)、[android-dsh.md](android-dsh.md)。
- 书源草案确认：在书架「Agent 接入」面板底部「书源草案」区查看 Agent 生成的草案——未验证的点「调试」，通过后显示「已验证」，再点「确认保存」才写入正式书源库（Agent 不能自动写入正式库）；验证已过期显示「需重新调试」；覆盖已有书源、取消/删除草案均有二次确认。草案生命周期细节见 §5。
- App 不会自动导入 CC Switch 的配置，也不会把 App 内的模型设置或 API Key 发给外接 dsh；外接模式仍按 §1–§10 自行启动与配置。App 亦不支持账号登录或模型列表自动发现，Provider/Model 由用户手动填写。
- 模型可选项说明（Wave 7 修复后）：`推理强度` 可选 `不设置 / off / low / high / max`，`Max Tokens` 可选（正整数且不超过 `9007199254740991`）。只有显式选择/填写的值才会在 `initialize` 顶层下发给 runtime；留空保存为 `null` 并在重启后的宿主中省略该键，由运行时/模型决定默认值（关闭遥测的离线实测见 `docs/evidence/wave-7/sdk-model-options.md`）。`off` 是显式关闭推理，与“不设置”不同。历史越界配置不会被静默改写，打开对话框会提示原因并允许重新填写保存（不支持的值会以 `invalidConfig` 报错，不启动 runtime）。
- 旧版开关 `reader.agent.v1` 自动迁移为 `external`/`off`；外接模式保留 §1–§10 的面板与草案流程，**不带会话 UI**。
- 存储提醒：真实模型验收 harness 使用只读内存凭据存储，**不代表正式应用的实际存储方式**。正式应用把 API Key 以明文 JSON 保存在 `<应用支持目录>/agent_store/agent_host/model-credentials.v1.json`（MCP/WS 令牌在 `agent_store/tokens.v1.json`，与 `agent_host/` 并列），请勿分享数据目录。

### 11.2 数据目录
`<应用支持目录>/agent_store/` 下：`drafts.v1.json`（书源草案）、`tokens.v1.json`（MCP/调试 WS 令牌）、`agent_host/`（内嵌宿主私有目录）。
`<应用支持目录>/agent_store/agent_host/` 下：`config.v2.json`（多模型配置：`modelProfiles` + `activeId`，顶层 `model` 为当前档案投影；原子写备份 `config.v2.json.bak`）、`config.v1.json`（旧版单模型配置，仅当 v2 主文件与备份均缺失时迁移读取，不再写入/修改）、`model-credentials.v1.json`（API Key，明文 JSON，按 `credentialRef` 键保存）、`sessions/index.v1.json` 与 `<sessionId>.events.v1.jsonl`、`dsh_home/`（`DSH_HOME`）、`runtimes/<platform>-<arch>/<runtimeVersion>/`、`patches/legado-mcp.patch.yml`、`downloads/`、`workspace/`、`resource_cache/`。这些文件均为明文，请勿分享数据目录。

### 11.3 runtime 下载与定位
- 内嵌 runtime **不随仓库/安装包分发**。首次进入内嵌模式时从官方 PyPI 下载 wheel `deepseek-harness-runtime-bin 0.3.0rc2`（MIT；`deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl`，91,234,085 B，sha256 `869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c`），按 `apps/reader/assets/dsh/runtime-manifest.json` 校验 wheel 大小/SHA-256、解包后 entry 与 companions（含 `-rg.exe`）SHA-256 及许可文件存在，再原子移入 `runtimes/`。安装需要联网访问 `files.pythonhosted.org`。
- 定位顺序：① 环境变量 `LEGADO_DSH_PATH`（若设置：指向文件则使用并标记未校验；已设置但无效直接报错，不回退）；② 已校验的下载 runtime（按版本状态优先当前版本，其次上一版本或基线）；③ 开发期 PATH 中的 `dsh`（如 `0.3.0-rc.3`，未校验）。
- Windows x64 受管运行时支持应用内独立更新、激活与回退，保留旧版与数据；未托管来源不参与更新。Android 由用户自装的实验性本机伴侣运行官方 Linux x64/arm64 wheel，App 不打包/不下载/不执行该二进制且无新增权限，真机未端到端验收、不构成官方 Android 支持，iOS 不承诺。校验来源、版本规则与限制见 [dsh-updates.md](dsh-updates.md)；手机步骤见 [android-dsh.md](android-dsh.md)。官方上游仅提供 Linux/Windows/macOS 等平台包。
- `scripts/dsh/runtime-manifest.json` 与 `apps/reader/assets/dsh/runtime-manifest.json` 保持逐字节一致。

### 11.4 进程与隔离
- 现行内嵌 Web 宿主（「AI 助手」tab）启动参数为 `--profile web --patch <patches/legado-mcp.patch.yml> --port 0 --no-open`（端口 0 由内核分配，`--no-open` 不拉起系统浏览器），从 stdout 解析 `http://127.0.0.1:<port>/?token=…` 供 WebView 加载；只接受回环 http URL 且 token 查询参数非空，异常文本与日志脱敏、不输出 token 原文；超时、进程退出与回收由 `DshWebHost` 管理（单测 11 项）。旧自研会话宿主的 `--profile sdk --patch <patches/legado-mcp.patch.yml>`（NDJSON-RPC over stdio）仍保留在 `SdkAgentHost`，且 `embedded` 模式下仍会由 `AgentIntegrationController._startEmbeddedCore` → `EmbeddedAgentHost.start()` 启动（旧行为保留）；它与「AI 助手」tab 启动的 `DshWebHost` 并存，当前为双宿主（已知，待后续收敛）。旧自绘会话 UI 已无入口（停用）。`DSH_HOME` 指向 `agent_host/dsh_home/`，不读写用户 `~/.dsh`；遥测关闭（`DSH_TELEMETRY_MODE=DISABLED`）。
- 子进程环境按白名单过滤，仅注入 `DSH_HOME`、遥测开关、`DEEPSEEK_API_KEY`、可选 `DEEPSEEK_BASE_URL`、`HTTP(S)_PROXY` 等；MCP 令牌只写入临时 patch（不进入 argv、事件或日志）。
- 内嵌模式共用本地 MCP Server（§5 的 15 工具，回环）与调试 WebSocket；草案确认保存仍由本机 UI 完成。

### 11.5 会话、审批、提问与停止（旧自研会话页，UI 已停用/无入口，待清理；SDK 宿主仍会启动）
- 以下为旧自研会话页（`agent_chat/**`、`embedded_agent_gate.dart`）的行为记录；现行为 dsh 官方 Web UI（见本节开头「现行入口」）。旧自绘会话 UI 已无入口（停用），但其底层 SDK 宿主 `SdkAgentHost` 在 `embedded` 模式下仍会启动（双宿主现状见 §11.4）。
- 支持会话列表/新建/打开（`session/resume`，失败不抛错而按新会话打开并提示上下文丢失）、发送消息、工具调用事件、审批（允许一次/拒绝）、提问（选项/补充/取消/提交）、`stopAndRestart`。
- `--profile sdk` 限制（SDK 宿主在 `embedded` 模式下仍会启动，协议限制仍适用；「停止并重启」界面已随旧自绘会话 UI 无入口）：**不支持取消单个回合**；旧自绘会话页的「停止并重启」会重启宿主、中断当前回合并丢失上下文（重启后持久化会话仍在，可重新打开；历史 7M 验收记录中 `openSession` 后 `contextState=active`、加载 16 条 App 本地历史事件，`resumed=true` 为旧 harness 推导字段、非独立核验，见 `docs/evidence/wave-7/acceptance-real-model.md` E4）；无协议级版本协商/能力探测（App 侧运行时版本由版本库管理，见 [dsh-updates.md](dsh-updates.md)）；会话标题取首条 prompt 前 32 字符；单类挂起交互请求上限 64。

### 11.6 验收 harness（两项可选，各自开关，默认跳过）
默认 `flutter test` 不运行这两项验收，仅在各自开关开启时才执行（stub 验收会联网下载 runtime 并运行本地 stub；真实模型验收会联网调用官方 API）；**不要在任何命令或文件中填写真实密钥**。

**stub 验收**（`apps/reader/test/integration/embedded_agent_acceptance_test.dart`，开关 `LEGADO_ACCEPTANCE=1`）
- 真实官方 runtime + 真实 App 内嵌接线 + 本地模型 stub（`scripts/dsh/stub-model-server.mjs`，Anthropic Messages 兼容 SSE 端点 `POST /v1/messages`，按剧本 JSON 发起 `mcp__legado__*` 工具调用，仅本地回环，不使用真实 API Key）；不触碰真实 `%APPDATA%` 数据，使用 `%TEMP%\legado-wave7\k\` 隔离目录。
- 在 `apps/reader` 下执行（运行时会联网从官方 PyPI 下载 runtime）：
  ```powershell
  $env:LEGADO_ACCEPTANCE = '1'
  flutter test test/integration/embedded_agent_acceptance_test.dart
  ```
  - `LEGADO_ACCEPTANCE_REUSE=1`：复用已下载/安装的 runtime，跳过冷安装。
  - `LEGADO_ACCEPTANCE_EVIDENCE_DIR=<dir>`：把结构化报告与事件摘要复制到指定目录。
- 证据：`docs/evidence/wave-7/acceptance-k.md`、`docs/evidence/wave-7/logs/k/acceptance-report.json`（6 步主流程：冷安装 → `setMode` → `initialize` → 真实 MCP 草案/调试/确认/解析 → `stopAndRestart` 持久化与新会话 → close 残留与凭据检查）。**端口证据校订**：7K 旧步骤 6 在 `close()` 之后才读取 `debugWsPort`（得到 `null` 并被旧断言当作 `true`），因此旧 7K 的“调试 WS 端口释放已证”无效，不能作为两端口均释放的结论；MCP 与 stub 端口重绑为真实探测。单独离线补验见 [embedded-shutdown.md](evidence/wave-7/embedded-shutdown.md)（`embedded ready → stopAndRestart → AppRuntime.close` 两阶段实际 MCP/调试 WS 端口去重重绑、两代 dsh 退出；属独立 AppRuntime 生命周期，不能回填 7K/7M 旧结论，非 Windows GUI 关窗）。

**真实模型验收**（`apps/reader/test/integration/embedded_agent_real_model_test.dart`）
- **后续新版脚本的运行方式**：必须显式设置 `LEGADO_REAL_ACCEPTANCE=1`，并在进程环境中注入 `LEGADO_REAL_API_KEY`；未提供时直接失败，**不会读取任何本机凭据文件**（自动访问本机凭据文件及 `LEGADO_REAL_CREDENTIALS_FILE` 路径开关已移除）。Key 只存在于测试进程内存：只读 `ModelCredentialsStore` 经 dsh 子进程环境变量 `DEEPSEEK_API_KEY` 使用，不落盘、不打印、不写入仓库/证据/日志；正式 App 的凭据存储与流程不变。**不要在任何命令、文档或文件中写明文密钥**；`LEGADO_REAL_API_KEY` 应由运行环境注入，下列命令示例只设置开关、不写密钥。
  ```powershell
  $env:LEGADO_REAL_ACCEPTANCE = '1'
  flutter test test/integration/embedded_agent_real_model_test.dart
  ```
  其他可选项：`LEGADO_REAL_PROVIDER`（默认 `deepseek-official`）、`LEGADO_REAL_MODEL`（默认 `deepseek-v4-flash`）、`LEGADO_REAL_BASE_URL`（默认空，用官方端点）、`LEGADO_REAL_ACCEPTANCE_EVIDENCE_DIR`。
- **2026-12-23 的 7M 历史实测（旧版脚本，与后续运行方式不同）**：当次 Key 由旧版脚本从 dsh 的 `~/.dsh/.credentials.yaml` 读取并只读进测试进程内存（这是当次执行的事实；该凭据的历史标签为 dsh 的该文件，并未证明来自 CC Switch）。结果：Windows x64 真运行时 `0.3.0-rc.2`、`deepseek-official` / `deepseek-v4-flash` 单次验收 6 步全过——两个会话运行事件核实模型；本地回环四页测试站 1 次 prompt 产生书源提示 → `verified` → App 本地控制器确认 `applied` → `SourceParser` 搜索 2 本/目录 2 章/正文 190 字；重启宿主后 `openSession` 得 `contextState=active`、App 本地加载 16 条历史并在原会话完成 turn 2（旧 harness 未强制断言恢复成功，turn2 文本长度混入历史回合，见该证据 Errata E4/E5）；关闭后 dsh 进程 0 残留、初始 MCP 端口 56358 经旧 harness 回环 bind 探测有效、Key 扫描（隔离根目录+证据目录）0 命中。证据 `docs/evidence/wave-7/acceptance-real-model.md`、`docs/evidence/wave-7/logs/real/`。原真实模型记录中的调试 WS 端口释放检查无效（与 7K 旧检查相同：`close()` 之后才读取 `debugWsPort`，`null` 被当作 `true`），不作为实测结论，勿据此称两端口均验证释放；单独的离线端口重绑补验见 [embedded-shutdown.md](evidence/wave-7/embedded-shutdown.md)，仅覆盖独立 AppRuntime 正常关闭生命周期，不重跑真实模型、不能回填 7M 结论，也不是 Windows GUI 关窗验证。
- 测试用内存凭据存储仅用于验收，不代表正式应用的存储方式（正式应用为明文 JSON，见 §11.1/§11.2）。

**局限（区分）**
- 仅针对 stub 验收：模型是本地脚本 stub，不是真实 LLM，不代表模型质量与真实多轮；审批/提问 UI 逐步点击未自动化。
- 针对真实验收：非 GUI 人工点击自动化（验证的是 App 内嵌接线与控制器链路）；单次运行、单样本，多样本稳定性、真实网站与输出质量未系统验证；仅 Windows x64；下载依赖网络。
- 通用：Android 内置 PRoot 因合规阻塞（`docs/evidence/wave-7/android-probe/report.md`）未采纳。Android 默认走 `AndroidEmbeddedRuntimeBackend`，只需安装一个 APK，内置 Node 运行器，首次启用内嵌 DSH 需联网准备运行依赖，无需另装 Termux、Ubuntu 或配对同机伴侣，App 不下载、不执行 Linux x64/arm64 runtime，也无新增权限。旧“用户自装 Termux + proot-distro Ubuntu 24.04 并配对同机伴侣”路线仅为历史实验，不是现行安装步骤或验收依据。Android 真机与真实 API 模型未验证，不构成官方 Android 支持，iOS 不承诺，见 [android-dsh.md](android-dsh.md)。iOS/macOS/Linux/HarmonyOS 应用内嵌未构建/未验证。官方上游仅提供 Linux/Windows/macOS 等平台包。

### 11.7 相关文件
- 现行 AI 助手（WebView 渲染 dsh 官方 Web UI）：`apps/reader/lib/services/agent_host/dsh_web_host.dart`、`lib/features/reader/presentation/ai_assistant/ai_assistant_tab.dart`、`ai_assistant_web_view.dart`、`lib/features/reader/presentation/reader_shell.dart`、`shelf_page.dart`、`lib/features/reader/application/agent_integration_controller.dart`（`resolveEmbeddedLaunchConfig`）；测试 `apps/reader/test/services/agent_host/dsh_web_host_test.dart`（11 项）、`test/features/reader/reader_shell_navigation_test.dart`、`reader_shell_responsive_test.dart`、`shelf_page_test.dart`、`embedded_agent_gate_test.dart`。
- 共享服务层与 SDK 宿主（`embedded` 模式下仍在使用；其中 `SdkAgentHost` 与 Web 宿主并存，双宿主已知待后续收敛）：`apps/reader/lib/services/agent_host/`（契约/宿主/runtime/存储）、`lib/app/embedded_agent_host.dart`、`lib/app/agent_credentials.dart`、`agent_chat_controller.dart`。
- （旧自绘会话界面，UI 已停用/无入口，待清理）`lib/features/reader/presentation/agent_chat/`、`embedded_agent_gate.dart`、`model_config_dialog.dart`。
- `scripts/dsh/stub-model-server.mjs`、`scripts/dsh/runtime-manifest.json`、`apps/reader/assets/dsh/runtime-manifest.json`、`scripts/android-probe/`（Android 探测产物）。
- 测试与证据：`docs/evidence/wave-7/acceptance-real-model.md`、`docs/evidence/wave-7/logs/real/`、`docs/evidence/wave-7/sdk-model-options.md`、`docs/evidence/wave-7/acceptance-k.md`、`docs/evidence/wave-7/logs/k/`、[embedded-shutdown.md](evidence/wave-7/embedded-shutdown.md)（关闭后端口重绑独立离线补验），以及 `runtime-probe.md`、`protocol-probe.md`、`runtime-license-inventory.md`、`distribution-review.md`、`android-probe/report.md`。
- 验收 harness：`apps/reader/test/integration/embedded_agent_acceptance_test.dart`（stub）、`embedded_agent_real_model_test.dart`（真实模型），均默认跳过，见 §11.6。

### 11.8 多模型配置档案（`1.0.2+3` 候选已随 `1.0.3+4` 试用版发布）

> 该能力原在 `feature/multi-model-profiles-v2` 实现（基线 `dcb4e03`、`ca703e8`、`b96b5e6`、`929891f`，版本 `1.0.2+3`），按 `1.0.2+3` 试用版候选准备，含各档案本地 API Key 隔离与接口地址变更防误用旧 Key（修复 `c5eb3c0`、`6ff7256` 已无损合入集成分支候选）；**已合入 `main`（2026-12-25 本地合并）并已推送，随 `1.0.3+4` 试用版发布**。本地验证结果见验收点与 [versions/multi-model-profiles-v2/README.md](versions/multi-model-profiles-v2/README.md)；真机与真实 API 模型未验证。本节按当前实现与文档口径描述。需求记录见 [versions/multi-model-profiles-v2/README.md](versions/multi-model-profiles-v2/README.md)。

**配置与 active**
- `config.v2.json`（schemaVersion 2）保存 `modelProfiles`（至少一个、`id` 唯一、`^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`，`name` 可空、展示名回退为 `model` 字符串）、`activeId`（指向当前使用档案，默认 `default`）和顶层 `model`（active 档案投影）；未知顶层字段保留。每个档案含 provider、model、credentialRef（默认 `DEEPSEEK_API_KEY`）、baseURL、proxyURL、reasoningEffort、maxTokens。
- `activeId` 指向的档案是运行时实际使用的模型：启动/重启宿主按 active 生成模型参数与 `DEEPSEEK_API_KEY`/`DEEPSEEK_BASE_URL`/`HTTP(S)_PROXY`，API Key 取自 active 的 `credentialRef`。非 active 档案只保存备用，可增删改与清除其 Key 而不重启；设为当前后才影响宿主。各档案的本地 API Key 相互隔离：每档案保存、读取并清除自己的 Key；清除 Key 只影响该档案，不影响其它档案；删除配置不删除已保存的 Key（删除配置不等于清除 Key）；变更接口地址（Base URL）后不自动沿用变更前地址的旧 Key，需重新填写并保存（防止误用旧 Key）；提供方/服务地址是否变化由 `modelEndpointChanged` 统一判定（对话框提示与保存拦截共用）：忽略域名大小写、默认端口与尾斜杠的等价地址不提示、不拦截、不要求重填 Key，scheme/host/非默认端口/路径或非法文本不同判为变化并拦截，仅改 model 名不算换地址；Android 启动仍只把当前 active 档案的 Key 注入默认环境变量名 `DEEPSEEK_API_KEY`。Key 的存储标识由档案计算（`effectiveCredentialStorageRef`）：自定义非默认 `credentialRef` 原样作存储标识（仍按运行时环境变量名传给宿主）；`default` 档案用 `DEEPSEEK_API_KEY`（沿用旧 v1/default 已保存 Key）；其它使用默认 `credentialRef` 的档案用按档案 `id` 派生的 `PROFILE_` + 16 位十六进制标识（仅用于凭据存储，不传给宿主进程）。保存时若新档案（非 `default`）的存储位置已保留旧 Key（如删除后重建同名档案）且未填新 Key，或已有档案变更提供方/服务地址（provider 或 Base URL 变化）且旧 Key 仍保留，保存被拒并提示需填写新 Key 或先清除原 Key（提示文本见 [versions/multi-model-profiles-v2/README.md](versions/multi-model-profiles-v2/README.md)）。

**入口与操作**
- 会话页顶栏「模型配置」与未保存 Key 横幅「去配置」打开两级对话框：列表页（当前使用摘要、添加模型、当前项「当前使用」徽章、非当前项「设为当前」、所有项「编辑」「删除」、取消/完成）与编辑页（Provider/Model、默认折叠的「高级设置」含 Base URL/代理 URL/推理强度/Max Tokens、API Key 输入与状态（针对该档案自己的 Key：「已保存（不显示）」/「未填写」）、清除 API Key、取消/保存）。已存 Key 不回显，留空表示不修改；保存进行中禁止返回/遮罩关闭。新增档案 `id` 自动取首个未使用的 `profile-N`。
- 设为当前、编辑 active、为 active 写入或清除 Key 会重启内嵌宿主并提示「已保存，正在重启内嵌 Agent…」；新增、编辑/删除非当前档案、清除其他档案的 Key 不重启，关闭后提示「模型配置已保存」。
- 删除档案需确认（「删除模型配置？」/「将删除「<展示名>」；不会删除已保存的 API Key。」）：删除不清理已存 Key；删除非当前档案不重启；删除当前档案顺位取剩余第一个为新 active 并重启；仅剩一个时拒绝并提示「至少保留一个模型配置」。清除 Key 需确认（「清除已保存的 API Key？」/「清除后需要重新填写并保存 API Key，内嵌 Agent 才能调用模型。」），只清除所选档案自己的 Key（不影响其它档案）；清除后该档案需重新填写保存才能调用模型；删除配置不等于清除 Key。

**存储、迁移与损坏**
- 读取顺序：`config.v2.json`（主文件损坏时可回退有效 `config.v2.json.bak`）→ 仅当 v2 主文件与备份均不存在时读 `config.v1.json` → 均不存在时用默认单档案（`deepseek-official`/`deepseek-v4-flash`/`DEEPSEEK_API_KEY`）。
- 只读 v1 迁移：仅 v1 时迁移为单个 `default` 档案（`name` 空，展示名为 model 值），保留 v1 的模型字段与未知顶层字段；不写、不改 `config.v1.json`，读取不生成 v2。**首次保存**（添加/编辑/设为当前/删除等）才原子写入 `config.v2.json` 并把有效旧主文件轮转为 `.bak`；之后优先读 v2，v1 不再读取或更新。
- v2 存在但损坏或结构非法（schemaVersion 非 2、`modelProfiles` 缺失/为空、`activeId` 缺失或不存在等）→ `invalidConfig`（`agent host config is corrupt/invalid: ...`），**不回退 v1、不覆盖原文件**；v1 损坏/非法同样报错。启动内嵌读取失败时不启动宿主，Gate 显示「读取内嵌 Agent 模型配置失败：…」可点「去配置」；对话框显示「读取模型配置失败：…」，不进入编辑/保存、不写入默认值也不清除已存 Key、不覆盖原数据，只提供「重试」「关闭」，重试成功后恢复原档案；读取失败期间保存被阻止并提示先重试读取。
- **v2 文件缺失会再次按 v1/default 读取**：`config.v2.json` 与其 `.bak` 均不存在时重新读取 v1（存在时）或默认配置；v1 保持迁移前内容，迁移后的多档案改动不会保留。
- **单向降级语义**：仅 v1→v2 单向迁移，无 v2→v1 回写，v1 永不被更新；不认识 v2 的旧版只会读到未更新的 v1 快照，回退旧版不会得到多档案或迁移后的改动；删除 v2 回到 v1/default 不等于降级写回 v1。

**重启、历史与失败**
- 影响 active 的保存/切换/清除会重启宿主：当前回合被中断、会话上下文丢失，本地历史仍可查看，需新建会话继续（提示「内嵌 Agent 已重启，会话上下文已丢失，本地历史仍可查看，请新建会话继续」/「已中断当前回合，…」）；重启后重新打开历史会话仍尝试 `session/resume`，失败按新会话打开并提示。宿主已重启但原会话未恢复时新配置已生效且不回滚，界面保留切换锁、旧会话视图禁止发送，直到重新打开或新建会话。
- 配置与凭据保存失败：配置写盘失败 →「保存模型配置失败：…」，不写 Key、不重启；Key 写入失败 → 尽力回滚先前配置并报错，不重启；清除 Key 失败 →「清除 API Key 失败：…」，Key 保留。错误在对话框/会话错误区展示，对话框保持打开。
- 重启失败：修改 active/切 active/写 Key 后失败 → 回滚到先前配置并提示「已保存配置，但重启内嵌 Agent 失败…」；仅清除 active Key 后失败 → 配置未变不回滚（Key 已清除），提示「已清除 API Key，但重启内嵌 Agent 失败…」；回滚本身失败仅记调试日志；残留切换锁可由下一次模型配置保存接管重试。
- 配置读取失败：模型配置对话框读取配置失败（v2 损坏/非法、字段越界如 maxTokens 超出范围等）→ 显示「读取模型配置失败：…」，不进入编辑/保存，不写入默认值或清除已存 Key，不覆盖原数据，只提供「重试」「关闭」；重试成功后恢复原档案；读取失败期间保存被阻止并提示先重试读取。

**试用路径与真实限制**
- 首次启用最短路径：书架 → 「Agent 接入」→ 选择「内嵌 dsh」→ 等待联网准备（下载/安装运行时或 npm 包）→ 关闭 → 书架「AI 助手」→ 会话页顶栏「模型配置」。旧版（如 `1.0.1+2`）已启用内嵌 dsh 时运行时已准备，跳过重新准备，直接从「AI 助手」→「模型配置」开始。
- 真实模型请求不是必需：只验证配置档案的添加、编辑、设为当前、删除、保存与重启提示时不需要发起模型对话；只有实际发送消息验证模型切换效果才需要联网与真实 API Key。
- 真实限制：API Key 以明文 JSON 保存在本机（未加密），请勿分享数据目录；删除配置不等于清除 Key；影响 active 的保存/切换/删除会重启内嵌宿主，当前回合可能被中断且会话上下文可能丢失（本地历史仍可查看，需新建会话继续）。
- `1.0.2+3` 候选已实现并在本地验证（修复 `c5eb3c0`、`6ff7256`），已随 `1.0.3+4` 试用版发布，真机与真实 API 模型未验证。

**Android 约束**
- Android 启动仍只把当前 active 档案的 Key 注入默认环境变量名 `DEEPSEEK_API_KEY`；Android 本机内嵌只支持默认凭据 `DEEPSEEK_API_KEY`：active 的 `credentialRef` 非默认且该凭据已存 Key 时启动被拒（「当前安卓内嵌运行时只支持默认 DEEPSEEK_API_KEY，请改用默认凭据后再启动内嵌 Agent」）。对话框显示本机凭据/联网说明；active 使用非默认凭据时显示恢复横幅，「恢复默认凭据」只把 active 的 `credentialRef` 改回默认（不迁移/不删除旧 Key、不显示旧键名、不自动保存），恢复后仍需确认/填写 API Key 并保存（默认凭据已有 Key 时显示「已保存（不显示）」，留空不覆盖）。
- Android 下把非默认凭据档案设为当前、保存仍为非默认凭据的 active、删除 active 后顺位为非默认凭据均被拒且不落盘；非 active 档案编辑不触发该限制，非 Android 模式不显示恢复入口并沿用原 `credentialRef`。现有 Android 模拟器证据（`docs/evidence/wave-7/android-single-app-smoke.md`、`android-release-ui.md`）沿用，真实 API 模型与 ARM 真机未在 Android 验证。
- 相关测试：`apps/reader/test/services/agent_host/contract_test.dart`、`file_agent_host_config_store_test.dart`、`test/features/reader/agent_chat_controller_test.dart`、`agent_chat_dialog_test.dart`、`test/services/agent_host/agent_model_endpoint_test.dart`、`android_embedded_agent_test.dart`、`test/features/reader/model_profile_key_reopen_blackbox_test.dart`（黑盒独立测试）等；按档案隔离 Key、删除不清除 Key、接口地址变更防误用旧 Key、遗留旧 Key 拒绝复用与失败恢复已由这些测试覆盖，`flutter analyze --no-pub` 与全量 `flutter test --no-pub --concurrency=2 -r expanded` 本地通过（本轮通过 2057、跳过 9、失败 0；前一轮 2051/9/0；修复 `c5eb3c0`、`6ff7256`）。真机与真实 API 模型未验证，已随 `1.0.3+4` 试用版发布。
