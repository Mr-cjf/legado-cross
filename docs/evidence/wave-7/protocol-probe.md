# Wave 7 · W7.0 任务 7A — SDK profile NDJSON 协议实测（protocol-probe）

- 日期：2026-12-23
- 设备/系统：Windows x64（win32），用户主目录已脱敏为 `<USER_HOME>`
- 工具链：Node v26.15.1、npm 11.21.3；全局 `dsh.cmd` **0.3.0-rc.3**（`%APPDATA%\npm\dsh.cmd`，入口 `%APPDATA%\npm\node_modules\@deepseek-ai\dsh\lib\bin.js`）
- 参考源码：`<DSH_SRC>`（`dsh-src-022rc5`，dsh 0.2.2-rc.5，MIT，与仓库同级的本地副本）仅用于核对 SSE/审批/遥测形态，未用于构建
- 探测脚本（仓库内）：`scripts/dsh/probe-sdk-ndjson.mjs`、`scripts/dsh/probe-llm-stub.mjs`（本地 Anthropic Messages SSE stub）
- 临时工作区：`%TEMP%\legado-wave7\`（独立 `DSH_HOME`：`dsh_home`、`probe1_home`、`probe3_home`、`rt_home`、`rt_mcp_home`、`rt_leak_home`；不触碰 `~/.dsh`）
- **gate: 通过**（协议部分；未跑真实模型回合，原因见「未验证项」）

## 1. 启动方式与 Windows 坑

| 方式 | 结果 |
| --- | --- |
| Node `spawn('dsh.cmd', ['--version'])` | **抛 `Error: spawn EINVAL`**（Node v26 Windows 禁止不经过 shell 直接 spawn `.cmd`） |
| `cmd.exe /d /s /c "\"<dsh.cmd>\" --version"`（`windowsVerbatimArguments:true`） | exit 0，输出 `0.3.0-rc.3` |
| `node <npm全局>\node_modules\@deepseek-ai\dsh\lib\bin.js --version` | exit 0，输出 `0.3.0-rc.3`（**探测脚本默认路径**，无需 shell） |

> 12C 侧在 Dart/Windows 实现 spawn 时同样会踩 `.cmd` 坑：建议解析 npm 全局 `dsh` 的 `bin.js` 直接用 `node` 启动，或显式经 `cmd.exe /d /s /c`；不要裸 `CreateProcess("dsh.cmd")` 期望其自动走 cmd 解释器。

## 2. `--patch` 验证（`--profile sdk`）

patch 文件（临时，`%TEMP%\legado-wave7\legado.patch.yml`）：

```yaml
- insert:
    id: mcp-legado
    name: '@deepseek-ai/dsh-mcp-client'
    config:
      serverName: legado
      transport: streamable-http
      url: http://127.0.0.1:12360/mcp
      headers:
        X-Legado-Token: wave7-dummy-token   # 假 token，仅本地 stub 测试
      toolCallTimeoutMs: 180000
      failOnStartupError: false
```

| 调用 | 结果 |
| --- | --- |
| `dsh.cmd --profile sdk --patch p.yml --dump-config` | exit 0，dump 含 `id: mcp-legado` / `@deepseek-ai/dsh-mcp-client` / `serverName: legado` |
| `dsh.cmd --profile sdk --dump-config --patch p.yml`（顺序互换） | exit 0，同样生效 → 启动器标志相对顺序无关 |
| runtime exe `--profile sdk --patch p.yml --dump-config` | 同样接受 |
| 无效 config（`url: not-a-url`、无 `id`）`--dump-config` | **仍 exit 0**（dump 不校验 config 值；校验发生在 mount，`failOnStartupError:false` 时不致命） |
| `--patch` 位置语义 | 是**启动器标志**，须位于 app 参数之前（`dsh --profile sdk` 无 app 参数，故当前写法均可）；见 `dsh --help` |

MCP 不可达（未起 stub、端口无监听）时 dsh 不崩溃，会话仍可 `initialize`/`session/query`（见 `01-keyless-full-flow.ndjson` 前的无 stub 探测）。起最小 Node MCP stub（`--mcp-stub --mcp-port 12360`，实现 `server/discover`、`initialize`、`notifications/initialized`、`tools/list`、`tools/call`）后：`request/header` 工具清单 36 个，含 `mcp__legado__debug_source`、`mcp__legado__list_sources`；模型 tool_use 能实际调用 `tools/call` 收到 stub 返回值（`04-llm-stub-mcp-tool-call.ndjson`）。**MCP 工具调用不产生审批/提问请求。**

## 3. 实测流程与耗时（global dsh 0.3.0-rc.3，`--profile sdk`）

### 3.1 无 API key 全流程 —— `probe3`（`01-keyless-full-flow.ndjson`，41 条，exit 0，stderr 空）

| 步骤 | 耗时 ms |
| --- | --- |
| initialize | 4710 |
| session/working-directory/get | 27 |
| session/working-directory/set (`sub`) | 17 |
| session/query（"只回复 OK，不要调用工具"） | 13 |
| 回合结束（turn 1 → error） | 5195 |
| session/wait | 1 |
| session/resume（不存在 id `probe-missing-...`） | 19 |
| shutdown | 8 |

- 通知计数：`session.event` × 22，`session.status` × 2（`running` → `idle`）。
- 无 key 时：`session/query` 立即受理，回合以 `turn/end.data.reason.kind="error"` 结束，`error.message = llm-deepseek: no API key for provider route "deepseek-official"; store DEEPSEEK_API_KEY through the credentials service ... or export DEEPSEEK_API_KEY ...`；`assistant/attempt.stream[0].chunk = {type:"finish", reason:{kind:"error", failure:{message}}}`。宿主**不要**把该错误当成协议断链——`session/status` 回到 `idle`，后续 `session/wait` 正常。
- `session/working-directory/set` 后 dsh 注入 `agent/inbox/spliced`（`source.kind: "working-directory"`）与 `workspace-root/change`，下一次 `request/header` 的 cwd 变到 `...\sub`。

### 3.2 异常退出（EOF 不 shutdown）—— `probe_eof`（`02-eof-without-shutdown.ndjson`，38 条，exit 0）

stdin `end()` 后（`c2s-eof`，t≈6168ms）dsh 自行退出，退出码 0、stderr 空、无挂起；不产生最终 `shutdown` 回包。→ 宿主崩溃/强退场景下子进程不残留（仍建议宿主负责 kill 兜底）。

### 3.3 `session/resume` —— `probe_resume`（`03-session-resume.ndjson`，9 条，exit 0）

- `--resume <已知 sessionId>`：`initialize` 4445ms → `session/resume` 5ms 返回 `{}` → `shutdown` 1ms。
- 对不存在的 sessionId：`session/resume` 返回 19ms 的错误响应（对象见 `01-keyless-full-flow.ndjson`）。
- 结论：`session/resume` **存在可用**，不产生新事件（仅恢复会话状态）。

### 3.4 真实凭据检查（只读，未打印任何值）

- 环境变量 `DEEPSEEK_API_KEY`：不存在；`%USERPROFILE%\.dsh\.env`：不存在；其他 `DSH_*`/`DEEPSEEK_*`：无。
- 因此**未完成真实模型回合**；`04`–`07` 用本地 LLM SSE stub 驱动 dsh 真实协议路径（见下）。

## 4. LLM stub 场景实测（均 global dsh 0.3.0-rc.3，exit 0，stderr 空）

LLM stub 为本地 HTTP server（127.0.0.1:12361，`POST /v1/messages`，Anthropic SSE：`message_start → content_block_start → content_block_delta(input_json_delta|text_delta) → content_block_stop → message_delta(stop_reason, usage) → message_stop`）；通过 `--provider deepseek-official` 的 base URL 覆盖接入（源码对照 `packages/llm/llm-deepseek/src/serialize.ts|translate.ts|sse.ts|adapter.ts`）。stub 只记录 header 名与 `hasCredential` 布尔，不记录值；假 key `sk-wave7-dummy-llm`。

| fixture | 事件/请求增量 | 关键字段 |
| --- | --- | --- |
| `04-llm-stub-mcp-tool-call.ndjson` | 26 个 event；无 dsh→Host 请求 | `tool/call.data = {turn:1, step:1, callId:"toolu_wave7_stub_1", name:"mcp__legado__debug_source", arguments:"{\"source\":\"Stub源A\",...}"}`；`tool/result.data = {turn, step, message:{role:"tool", source:{kind:"tool", callId}, toolCallId, content:[{type:"text", text:"{\"stages\":[...]}"}], isError:false, id:<uuid>}}`；MCP stub 实收 `tools/call name=debug_source`；LLM stub 第 1 请求 tools 37 个（含 `mcp__legado__*`），第 2 请求 messageCount=3 且带 tool_result；请求头含 `x-api-key`、`anthropic-version`、`x-deepseek-harness-session-id`、`x-deepseek-harness-user-id` |
| `05-llm-stub-user-question.ndjson` | 1 条 dsh→Host 请求 | `{"jsonrpc":"2.0","id":"req_<32hex>","method":"user-question/ask","params":{"requestId":"<uuid>","sessionId":"probe-...","questions":[{"id":"q1","question":"请选择一个选项","header":"Confirm","options":[{"label":"选项A"},{"label":"选项B"}]}]}}`；Host 回包 `{"jsonrpc":"2.0","id":"req_<32hex>","result":{"answers":[{"id":"q1","selected":["选项A"]}]}}`；`tool/result` 文本为回包 JSON |
| `06-llm-stub-approval-allowed-once.ndjson` | 1 条 dsh→Host 请求 + approval/job 事件 | `{"id":"req_<32hex>","method":"approval/request","params":{"sessionId":"probe-...","toolName":"pwsh","callId":"toolu_wave7_stub_1","reason":"escalate sandbox to danger-full-access: ..."}}`；回包 `result:{"outcome":"allowed-once"}`；事件 `approval/asked.data={id:<uuid>, toolName, callId, reason}`、`approval/decided.data={id:<uuid>, outcome:"allowed-once"}`、`job/registered`/`job/settled`（`jobId:"pwsh-<12hex>"`, `owner:sessionId`, `kind:"pwsh"`, `label`, `startedAt/finishedAt`, `toolCall:{callId, rootCallId}`）；`tool/result.isError=false` 文本 `wave7-approval-ok` |
| `07-llm-stub-approval-rejected.ndjson` | 同上 | 回包 `{"outcome":"rejected"}`；`tool/result.isError=true`，文本 `Error: the user rejected escalating this command to "danger-full-access"; it stays denied, so stop and explain instead of working around it`；无 job 事件 |

**审批触发条件**（7D/7K 造用例用）：仅在工具调用带 `sandbox_permissions`（只能比当前沙箱更大：`workspace-write` → `danger-full-access`）且带 `justification` 时才向 Host 发 `approval/request`；普通 `pwsh`、`write` 与 MCP 工具在 `workspace-write` 下不触发（源码 `packages/sandbox/sandbox/src/escalation.ts`）。**宿主需在 `initialize` 传 `approvalRequests:true` 与 `capabilities:{userQuestions:true}`**（probe 在 `--approval`/`--ask` 场景下如此发送；否则 dsh 可能不向客户端发这两类请求——待 7K 以真实 App 确认）。

## 5. NDJSON 事件 / 消息 schema 摘要（实测字段，供 7C 冻结契约）

### 5.1 通知（dsh → Host，无 `id`）

```json
{"jsonrpc":"2.0","method":"session.event","params":{"sessionId":"probe-<epoch>","event":{"type":"<type>","seq":0,"time":<ms>,"data":{...}}}}
{"jsonrpc":"2.0","method":"session.status","params":{"sessionId":"probe-<epoch>","status":"running"}}
```

- `event.seq` 每会话单调递增（0 起）；`event.time` 为 epoch ms；`sessionId` 格式由宿主传或 dsh 生成（probe 传 `probe-<epoch>` 风格，实际由 `initialize` 会话创建返回，见 `initialize.result`）。
- `session/query.result` 与 `initialize.result` 形态见 fixture 01 首尾（`result.sessionId`、`serverInfo` 等）。

### 5.2 Host → dsh 请求（`id` 为整数递增或字符串；`initialize` 的 `id=1` 数值）

| method | params | 备注 |
| --- | --- | --- |
| `initialize` | `{cwd, provider:"deepseek-official", model:"deepseek-v4-flash"}` | 审批/提问能力需 `approvalRequests:true, capabilities:{userQuestions:true}`；`cwd` 必须是存在的目录 |
| `session/query` | `{sessionId, contentBlocks:[{type:"text", text}]}` | 立即返回；回合推进通过 `session.event` 观察 |
| `session/wait` | `{sessionId}` | 等到 `session/status: idle` 后返回 |
| `session/working-directory/get` | `{sessionId}` | |
| `session/working-directory/set` | `{sessionId, path}` | 相对路径以当前 cwd 为基准 |
| `session/resume` | `{sessionId}` | 已知会话成功 `{}`；未知会话返回 error |
| `shutdown` | 无（或省略） | 回 `{}` 后退出 |

> 另测存在（见 dsh `--profile sdk --help` 及源码）：`session.cancel` 等未在本次流程触发；以 7C 对源码 `packages/sdk/client/src/types.ts` 的核对为准。

### 5.3 dsh → Host 请求（带 `id: "req_<32 hex>"` 与 `method`）

| method | params | Host 回包 result |
| --- | --- | --- |
| `approval/request` | `{sessionId, toolName, callId, reason}` | `{"outcome":"allowed-once"\|"rejected"}`（其他 outcome 参考源码：`allowed-session` 等） |
| `user-question/ask` | `{requestId:<uuid>, sessionId, questions:[{id, question, header, options:[{label}]}]}` | `{"answers":[{"id":"q1","selected":["选项A"]}]}`（取消分支未实测，参考源码） |

### 5.4 `session.event.event.type` 及 `data` 关键字段

| type | data（实测） |
| --- | --- |
| `permission/preset` | `{preset:"workspace-write"}` |
| `sandbox/mode` | `{mode:"workspace-write"}` |
| `approval/policy` | `{policy:"ask"}` |
| `workspace-root/change` | `{cwd}` |
| `agent/inbox/spliced` | `{target:"next-step", start, inserted:[{content, source:{kind}, role:"user", id}]}` |
| `turn/start` / `turn/end` | `{turn}` / `{turn, reason}`（`reason.kind: "error"` 时 `reason.error.message`；成功 `reason.kind` 见 fixture 04/06 的 `turn/end`） |
| `step/start` / `step/end` | `{turn, step}` |
| `request/header` | `{header:{config:{provider, model, maxTokens:256000, reasoningEffort:"high"}, adapterDefaults:{reasoningEffort:true, maxTokens:true}, tools:[{name, description, ...}]}}` |
| `request/context` | `{provider, model, contextWindow:1000000}` |
| `system/message` | `{turn, step, message:{role:"system", content:[{type:"text", text}]}}` |
| `user/message` | `{content:[{type:"text", text}], source:{kind:"user"\|"working-directory"}, role:"user", id:<uuid>}` + `surfaceOp` |
| `session/title` | `{title, messageSeqs, source:{kind:"fallback"}}` |
| `assistant/attempt` | `{turn, step, stream:[{type:"chunk", time, chunk:{type:"finish"\|..., reason}}]}` |
| `assistant/message` | `{turn, step, message:{role:"assistant", content:[{type:"text"\|"tool-call", ...}]}}` |
| `tool/call` | `{turn, step, callId, name, arguments}`（`arguments` 为 JSON 字符串） |
| `tool/result` | `{turn, step, message:{role:"tool", source:{kind:"tool", callId}, toolCallId, content:[{type:"text", text}], isError:boolean, id:<uuid>}}` |
| `approval/asked` | `{id:<uuid>, toolName, callId, reason}`（`id` 与 `approval/request.params` 无直接同值——`approval/request` 的 JSON-RPC `id` 是 `req_...`，`approval/asked.data.id` 是事件内部 uuid；映射通过 `callId`/`reason` 对齐，7C 需注意） |
| `approval/decided` | `{id:<uuid>, outcome:"allowed-once"\|"rejected"}` |
| `job/registered` / `job/settled` | `{jobId, owner, kind, label, startedAt, toolCall:{callId, rootCallId}}` / 同 + `finishedAt` 等 |

- 无 key 的会话事件序列（01）：`permission/preset` → `sandbox/mode` → `approval/policy` → `workspace-root/change` → `agent/inbox/spliced` → `turn/start` → `step/start` → `system/message` → `user/message` → `request/header` → `request/context` → `session/title` → `assistant/attempt`(error) → `step/end` → `turn/end`(error)。
- 完整样本见 `test/fixtures/agent_host/recorded/*.ndjson` 及该目录 `README.md`。

## 6. `DSH_HOME` 隔离验证

- 本机 `~/.dsh`（`<USER_HOME>\.dsh`）**原本就存在**（用户既有数据，约 76 个顶层条目）。probe 以 `--home-snapshot` 在运行前后对该目录递归快照：before = after = 115 条，added/removed/changed = 0 → 以独立 `DSH_HOME` 启动 `--profile sdk`（含 `--mcp-stub`、带 patch）**不读写真实 `~/.dsh`**。
- 探测全部通过环境变量 `DSH_HOME=<临时目录>` 注入；所有生成物落在 `DSH_HOME` 内（`probe3_home` 实测）：`.anonymous-user-id`（随机 UUID 形态，新 home 每次随机生成）、`profiles\sdk\{cordis.patch.yml, cordis.yml, package.json, pnpm-workspace.yaml}`、`sessions\<cwd-slug>\<sessionId>\session.v4.jsonl.zstd`（会话持久化，zstd 压缩 jsonl）、`storages\workspace.json`、`storages\session_projcache\sessions\<sessionId>.json`。
- 结论：`DSH_HOME` 是 profile 缓存、会话存储、投影缓存与匿名 ID 的根；未设置时 dsh 会退回 `~/.dsh`。宿主必须显式把 `DSH_HOME` 设为 App 私有目录（安装/首次运行后固定该目录，保持 `.anonymous-user-id` 稳定），否则会污染用户全局 dsh 数据。
- 运行期 stdout 无凭据泄露：`DEEPSEEK_API_KEY=sk-wave7-dummy-...` + patch `X-Legado-Token: wave7-dummy-token` 下，探测日志与 `DSH_HOME` 全树 grep 假值 = 0 命中。

## 7. 未验证项（诚实标注）

1. **真实模型回合**：本机无可用 `DEEPSEEK_API_KEY`（环境变量/`~/.dsh/.env` 均无），未跑真实 DeepSeek API。`04`–`07` 为本地 SSE stub 驱动；7K 真机验收需补真实回合录制。
2. **审批/提问的取消与 `allowed-session` 等分支**：仅实测 `allowed-once` 与 `rejected`；取消/本会话允许分支参考源码 `packages/sdk/client/src/types.ts`（7D 补 fixture）。
3. **`approvalRequests`/`capabilities.userQuestions` 不传时 dsh 是否仍发请求**：未对照实测；probe 显式发送后 dsh 才发出这两类请求。
4. **会话中断/进程崩溃期间的 pending 请求**、多会话并发、`session.cancel`、`session/fork` 等方法未测（留 7K/7D）。
5. **7K 真实 App MCP server（127.0.0.1:1236）**：本次仅用本地最小 MCP stub 验证 `mcp__legado__*` 可见且可调用，真实 Legado MCP 工具集与超时行为留 7K。

## 8. 复现命令（脱敏）

```powershell
# 独立 DSH_HOME；Node 直接跑 dsh bin.js（避免 .cmd spawn EINVAL）
$env:DSH_HOME = "$env:TEMP\legado-wave7\probe_home"
node <REPO>\scripts\dsh\probe-sdk-ndjson.mjs `
  --out "$env:TEMP\legado-wave7\probe_run" --profile sdk `
  --patch "$env:TEMP\legado-wave7\legado.patch.yml" --mcp-stub --mcp-port 12360
# EOF 场景: --eof   恢复场景: --resume probe-<epoch> --no-prompt
# 审批/提问/工具调用（本地 LLM stub）: --llm-stub --llm-port 12361 --llm-scenario ask|approval|mcp `
#   （--approval-response allowed-once|rejected --question-answer first|cancel）
```

fixture 落盘：`test/fixtures/agent_host/recorded/01..08-*.ndjson`（来源=`probe-*` 的 `raw.ndjson`，仅做了占位符 scrub，见该目录 README）；合成异常样本 `synthetic/01-malformed-wire.ndjson`、`synthetic/02-protocol-anomalies.ndjson`。
