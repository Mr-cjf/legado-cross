# Wave 7 · 任务 7K — 本地模型 stub 自动验收（acceptance-k）

- 日期：2026-12-23
- 环境：Windows 11 专业版中文版 10.0.26200（windows x64）· Dart 3.14.0 stable · Flutter 3.50.1 · Node（仅用于跑 stub 脚本，dsh runtime 本身不依赖 Node）
- 隔离工作区：`%TEMP%\legado-wave7\k\`（`data\` 为 App `dataDirectory`，`stub\` 为 stub 场景与请求日志，`logs\` 为报告）。**未触碰真实 `%APPDATA%` 下的 `agent_store`**。
- 方法：**真实官方 dsh runtime（PyPI wheel 下载 → SHA-256 校验 → 解包 → 校验文件集合）+ 真实 App 内嵌链路（`AppRuntime` → `AgentIntegrationController.setMode(embedded)` → `EmbeddedAgentHost`/`SdkAgentHost` → 真实 `McpServer`/`ServiceHost`）+ 本地回环的脚本化模型 stub（不联网大模型、不使用真实 API Key）**。
- **gate: 通过（主流程）** —— 6 个验收步骤主流程通过，`acceptance-report.json` 的 `status = "passed"`，`hostEventCount = 23`，`interactions = []`。**端口证据校订（2026-12-23）**：步骤 6 旧记录中“调试 WS 端口释放=true”的断言无效（在 `close()` 之后才读取 `debugWsPort`，旧逻辑将 `null` 当作 `true`），不能据此称“WS 释放已证”；详见 3.3 节。

## 1. 验收入口与复跑方式

```powershell
# 在 apps/reader 目录；默认 flutter test 会跳过该用例（不联网、不下载）
$env:LEGADO_ACCEPTANCE='1'
$repoRoot = (Resolve-Path '..\..').Path  # 仓库根目录（apps/reader 的上两级）
$env:LEGADO_ACCEPTANCE_EVIDENCE_DIR="$repoRoot\docs\evidence\wave-7\logs\k"  # 可选：复制小体积证据
& "$env:USERPROFILE\sdk\flutter-3.50.1\bin\flutter.bat" test test/integration/embedded_agent_acceptance_test.dart -r expanded
# 可选：$env:LEGADO_ACCEPTANCE_REUSE='1' 复用已校验的 runtime 安装（跳过约 10 分钟下载）
```

- 说明：复跑命令已脱敏并改为相对仓库根 + 环境变量形式（原记录中的本机用户目录路径已替换），执行效果与原记录一致。
- 用例文件：`apps/reader/test/integration/embedded_agent_acceptance_test.dart`（`LEGADO_ACCEPTANCE=1` 才运行，否则 `skip`）。
- 模型 stub：`scripts/dsh/stub-model-server.mjs`（Anthropic Messages 兼容 SSE 端点；复用 7A `probe-llm-stub.mjs` 的线协议形状）。
- 书源/书站 fixture：复用 L1 的 `apps/reader/test/fixtures/agent_loopback/loopback_site.dart`（本地回环 HTTP 书站，提供搜索/详情/目录/正文页）及其纯声明式书源。
- 本次实跑：冷安装全流程 `10:44` 通过（`00:00 +0: … 10:44 +1: All tests passed!`）；另一次 `LEGADO_ACCEPTANCE_REUSE=1` 复跑 `00:17 +1` 通过（安装复用 2053ms）。两次均通过。

## 2. 模型 stub 的线协议与接入方式

- dsh `--profile sdk` 对模型端点发 `POST {baseURL}/v1/messages`（实测 `path=/v1/messages`，`stream=true`，头含 `x-api-key`、`anthropic-version`、`x-deepseek-harness-session-id` 等）。stub 用 Node 内置 `http` 监听 `127.0.0.1:0`（随机端口），返回 `text/event-stream`：`message_start → content_block_start → content_block_delta → content_block_stop → message_delta → message_stop`。
- App 侧接线（全部走产品真实代码，无测试旁路）：`AgentChatController.applyModelConfig(AgentModelConfig(baseURL: stub.baseUrl), newApiKey: 'sk-local-stub-wave7k-0001')` 保存到 `model-credentials.v1.json` → `AgentIntegrationController.setMode(embedded)` → `_startEmbedded` 用 `buildResolvedAgentLaunchConfig` 把 `DEEPSEEK_BASE_URL`（= stub baseUrl）、`DEEPSEEK_API_KEY`（假值）、`DSH_HOME`、`DSH_TELEMETRY_MODE=DISABLED` 等注入子进程环境（**假 Key 不进 argv/patch 文件**，见第 4 节断言）→ `SdkAgentHost` 以 `--profile sdk --patch <legado-mcp.patch.yml>` 启动 runtime exe。patch 由真实 `buildLegadoMcpPatch` 生成（含 `mcp-legado` 服务器与当前临时 MCP 端口/token）。
- 剧本（`stub\scenario.json`，由测试生成）：`tool mcp__legado__save_source → tool mcp__legado__debug_source(draftId="{{DRAFT_ID}}") → tool mcp__legado__list_drafts → text "书源已完成验证，请在本机 App 确认保存" → text "会话已恢复，书源可用。" → text "OK"`。推进规则：发出 `tool_use` 后，只有当**下一次请求**里出现同 `tool_use_id` 的 `tool_result` 才推进到下一条；`{{DRAFT_ID}}` 从最近一条 `tool_result` 文本的 JSON `draftId` 解析（即 stub 必须“读懂” MCP 真实返回才能发下一步，证明返回值真的回到模型侧）。
- 说明：推进只看 `tool_result`，文本步骤不推进索引，因此回合 2 的第二次请求仍命中第 4 步文本（详见第 3 节步骤 5 的如实记录）；不影响验收目标。

## 3. 逐步实测结果

| 步骤 | 结果 | 关键实测值（来自 `logs/k/acceptance-report.json`） |
| --- | --- | --- |
| 1. runtime 下载与安装 | **通过** | `reusedExistingInstall=false`；`installElapsedMs=627704`（约 10 分 28 秒）；阶段 `downloading → verifyingArtifact → extracting → verifyingPayload → completed`；`ResolvedRuntime(source=downloaded, verification=verified, version=0.3.0-rc.2, distributionVersion=0.3.0rc2)`；安装后 `downloads/` 为空（wheel 已清理） |
| 2. 内嵌启动真实链路 | **通过** | `setModeElapsedMs=5139`（含等待事件到达）、`initializeElapsedMs=3416`；`serverName=deepseek-harness-sdk-runtime`、`serverVersion=0.0.1`、`pid=27736`；capabilities `approvals/userQuestions/sessionResume = true`；MCP `127.0.0.1:62847/mcp`、调试 WS `62848`；patch 351B 含 `mcp-legado` 与实际端口，**不含** 假 Key / `apiKey` |
| 3. stub 驱动回合 + 真实 MCP 工具 | **通过** | `session-27b72b56b5209eef9f761986b16827f6`；整回合 `837ms`；`turnEnd.kind=completed`；工具序列 `mcp__legado__save_source → mcp__legado__debug_source → mcp__legado__list_drafts`（3 次 tool_call 均 `isError=false`）；stub 共收到 4 次请求（3 tool + 1 final text）；`save_source` 返回 `draftId=draft-1798031800038310-1, revision=1, status=unverified`；`debug_source` 返回 `verified=true`，stages `search/bookInfo/toc/content` 全 `ok=true`；最终 assistant 文本 = `书源已完成验证，请在本机 App 确认保存`；审批/提问交互 **未触发**（`interactions=[]`） |
| 4. App 确认 + 阅读器闭环 | **通过** | `AgentIntegrationController.confirmDraft` → 提示 `已保存书源 回环夹具源（修复）`，`reloadCount=1`；草案状态 `verified → applied`；正式书源 `回环夹具源（修复）`（`bookSourceUrl=http://127.0.0.1:54934`）入库；`SourceParser`：搜索 2 条（首选《我的修仙路》`/book/1.html`）→ 详情《我的修仙路》→ 目录 2 章（首章《第一章 初见》`/book/1/toc.html`）→ 正文 **190 字**；MCP `list_sources` 亦含该书源 |
| 5. 重启与持久化 | **通过** | `stopAndRestart`：新进程 `pid=69224`（`pidChanged=true`）、`restartInitializeElapsedMs=1854`；正式书源仍在（repository + MCP `list_sources` = true）；草案仍 `applied`；`chat.sessions` 读回 1 条（`FileAgentSessionStore` 持久化），条目 `{id: session-27b7…, contextState: active, lastStatus: idle}`；`openSession` → `contextState=active, contextLost=false, notice=null, loadedEventCount=16, resumed=true`；回合 2 复用同一会话（`usedNewSession=false`，`174ms`，`endKind=completed`），事件数 16 → 22；assistant 文本记录为 `[书源已完成验证，请在本机 App 确认保存, 书源已完成验证，请在本机 App 确认保存]`（首条为重新加载的历史事件，第二条为回合 2 新回复；stub 推进只按 `tool_result`，故回的是同一句文本，**不影响**“重启后可再次发起回合”的验证） |
| 6. 停止与残留清理 | **通过** | `close()` 后：`dshPids=[27736, 69224]` → `alivePidsAfterClose=[]`、`remainingRuntimeProcessesByName=0`；MCP 实际端口 62847 重新 bind 成功、stub 端口释放检查为 `true`；**旧“调试 WS 端口释放”断言无效（校订）**：旧检查在 `close()` 之后才读取 `debugWsPort`（此时为 `null` 且旧逻辑把 `null` 视为 `true`），并未对运行中实际调试 WS 端口 62848 执行关闭后重绑，故旧 7K 记录不能作为“调试 WS 端口释放已证”；假 Key 字面值扫描：`dsh_home` / `patches` / `workspace` / `logs` / `stub` 全部 **0 命中**（`dshHomeHits=0`，`hits={}`）；仅 App 自己的 `model-credentials.v1.json` 按设计保存假 Key（`appCredentialStoreContainsFakeKey=true`）；磁盘：root **157,883,618 B（~157.9 MB）**，其中 runtimes 157,808,364 B、sessions 9,936 B、dsh_home 49,727 B、patches 351 B、stub 10,520 B |

### 3.1 制品与哈希（步骤 1）

| 项 | 值 |
| --- | --- |
| wheel 文件名 | `deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl` |
| wheel 字节 | **91,234,085**（约 87 MiB） |
| wheel SHA-256（manifest） | `869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c` |
| 入口 exe（相对解包根） | `deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-win-x64.exe` |
| 入口 exe 字节 / SHA-256（实测） | **152,313,344** / `6b8cc6498a7ba84b58d1042754ded337fab176374a2e4a4b6fe49775d38bdc39`（= manifest，校验通过） |
| 解包总体积 / 文件数 | 157,809,848 B / 12（与 manifest `unpackedTotalBytes`/`unpackedFileCount` 一致） |
| 安装路径（隔离） | `%TEMP%\legado-wave7\k\data\agent_store\agent_host\runtimes\win-x64\0.3.0-rc.2\…` |

### 3.2 Host 事件序列摘要（23 条，`logs/k/host-events-summary.txt`）

`#1 AgentHostStarted(init=3416ms, pid=27736)` → `#2 SessionStatusChanged(running)` → `#3 SessionTurnStarted(turn=1)` → `#4 SessionContextResolved(provider=deepseek-official, model=deepseek-v4-flash, contextWindow=1000000)` → `#5/#6/#7 AssistantMessage(tool_calls=[save_source]) / ToolCallStarted / ToolResultReceived(draftId=draft-1798031800038310-1)` → `#8/#9/#10 … debug_source / ToolResultReceived(verified=true)` → `#11/#12/#13 … list_drafts / ToolResultReceived` → `#14 AssistantMessage(text="书源已完成验证，请在本机 App 确认保存")` → `#15 SessionTurnEnded(completed)` → `#16 SessionStatusChanged(idle)` → `#17 AgentHostExited(exitCode=0, expected=true)` → `#18 AgentHostStarted(init=1854ms, pid=69224)` → `#19–#23 回合 2（SessionTurnStarted → AssistantMessage → SessionTurnEnded(completed) → idle）`。

> 排错备注（非产品 bug）：测试首版在 `setMode(embedded)` 返回后立即断言事件，因 `EmbeddedAgentHost` 广播流转发经多个微任务跳，偶发 `events=0` 的假失败；现改为轮询等待 `AgentHostStarted`（≤5s，通常 25ms 内到达）后断言。

### 3.3 关闭后端口重绑的独立离线补验（校订引用，不改写本次 7K 历史记录）

- 单独离线补验记录（相对链接）：[embedded-shutdown.md](embedded-shutdown.md)（2026-12-23 22:54:50–22:55:28 本机时间，单次运行）。
- 方法概要：仅复制既有官方 runtime `0.3.0-rc.2` 的隔离副本并按 manifest 复核（`locate()` 返回 `downloaded` + `verified`，`downloads/` 不存在、未调用安装器）；`McpServerConfig(port: 0)` 与 `DebugWsConfig(port: 0)` 动态回环端口；假 API Key 与本地回环占位模型端点（0 次请求，不发 prompt）；沿真实 `AppRuntime → AgentIntegrationController → embedded` 链路进入 ready，运行中记录两阶段实际 MCP/调试 WS 端口及监听，并在运行中尝试重绑确认占用；`stopAndRestart` 后再次记录；`await AppRuntime.close()` 后将两阶段实际端口全集去重逐个重新 bind 成功，并确认本次 dsh PID 全部退出。
- 实测要点：阶段 1 实际端口 MCP `61765` / 调试 WS `61766`（均非 null、> 0，`127.0.0.1` 监听，dsh PID `71548`）；`stopAndRestart` 后仍为 `61765`/`61766`，dsh PID 变为 `54456`，旧 PID 已退出；`close()` 后宿主状态 `closed`，去重端口 `[61765, 61766]` 均无监听且逐个重绑成功，PID `71548`、`54456` 均 GONE。
- 边界与不可回填：该补验是**另外一次独立 AppRuntime 生命周期**，不是 7K 本次历史运行（7K 当时端口为 `62847`/`62848`），不能回填或修改 7K 的旧记录，也不改变 7K 旧 `debugWsPort` 在 `close()` 后读取无效（`null` 当作 `true`）这一事实；同样不能回填 7M 真实模型记录的无效 `debugWsPort` 检查，7M 仍不能称“两端口均验证释放”。该补验只验证正常 `AppRuntime.close()` 路径，**不是 Windows GUI 关窗**、强杀或崩溃场景，也未使用真实模型或真实凭据。

## 4. 假 Key 与凭据路径

- 假 Key：`sk-local-stub-wave7k-0001`（仅用于本地 stub；stub 不校验其值，只记录请求是否带凭据头 `hasCredential=true`）。
- 注入方式：经 `model-credentials.v1.json`（App 凭据存储）+ `buildResolvedAgentLaunchConfig` → 子进程 env `DEEPSEEK_API_KEY`；**未出现在** argv、`legado-mcp.patch.yml`、`settings` 模型配置（`baseURL` 为公开的 stub 地址，属模型配置）。
- 落盘核查（`step6.fakeKeyScan`）：扫描 `dsh_home`、`patches`、`workspace`、`logs`、`stub` 五个根 **0 命中**（dsh 自身未把 Key 写入 `DSH_HOME`/日志）；唯一命中为 App 自身凭据文件 `data\agent_store\agent_host\model-credentials.v1.json`（设计如此）。stub 请求日志按 `sk-***` 规则脱敏，且只写头名称集合不写头值。
- `DSH_HOME = <temp>\data\agent_store\agent_host\dsh_home`（显式注入；`DSH_TELEMETRY_MODE=DISABLED`）。

## 5. 新增文件与改动

- `apps/reader/test/integration/embedded_agent_acceptance_test.dart`（新增，默认 skip 的验收 harness）
- `scripts/dsh/stub-model-server.mjs`（新增，本地模型 stub）
- `docs/evidence/wave-7/acceptance-k.md`（本文件）
- `docs/evidence/wave-7/logs/k/acceptance-report.json`（结构化完整报告，18KB）
- `docs/evidence/wave-7/logs/k/host-events-summary.txt`（23 条事件摘要，3.5KB）
- `docs/evidence/wave-7/logs/k/stub-requests.jsonl`（stub 收到的 4 次请求摘要，含脱敏预览与解析出的 draftId/verified/stages）
- **未修改任何产品源码、既有文档、未 `git commit`**。
- 大日志/隔离工作区保留在 `%TEMP%\legado-wave7\k\`（`data\`、`stub\`、`logs\`）及 `%TEMP%\legado-wave7\k-cold.log`，可用 `LEGADO_ACCEPTANCE_REUSE=1` 复跑后清理。

## 6. 未验证与局限

- **不是真实 LLM**：模型侧完全由脚本 stub 驱动，只验证“真实 runtime + 真实 App 接线 + 真实 MCP/草案/确认/持久化”的机制闭环；**未验证**真实 DeepSeek API Key、真实模型的理解/规划/工具选择质量、真实模型下的多轮对话与失败重试行为。
- 回合 2 的回复文本来自 stub 的文本步骤（同句重复），未覆盖“模型输出新文本/新工具调用”的多样性。
- 未触发审批/提问（`approvals/userQuestions` 能力为 true 但本流程未出现审批请求，`interactions=[]`）；审批/提问的 UI 交互未在本次自动化中逐步点击，只走了控制器 API 与真实事件流。
- 仅在 Windows x64 实测；macOS/Linux/ARM、`.cmd`/shell 启动分支、Android/iOS 平台壳均**未涉及**。
- UI 层（真实 App 窗口点击“确认保存”等）未自动化；步骤 4 走的是 `AgentIntegrationController.confirmDraft`（真实确认入口语义，不经过按钮点击）。
- 下载耗时取决于网络（本次 10 分 28 秒，经本机代理环境波动大）；`LEGADO_ACCEPTANCE=1` 时需联网到 `files.pythonhosted.org`。
