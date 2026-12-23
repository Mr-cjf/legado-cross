# Agent Host 录制 fixture（Wave 7 · W7.0 任务 7A 实测产出）

来源：真实 `dsh` / 官方 runtime 可执行文件经 `scripts/dsh/probe-sdk-ndjson.mjs` 走 stdio 实测录制的**双向 NDJSON 流**（2026-12-23，Windows x64，Node v26.15.1、npm 11.21.3）。
非合成（除 `synthetic/` 目录外）。所有记录已脱敏：无 API key、token、邮箱、用户名；占位符约定：

| 占位符 | 原值语义 |
| --- | --- |
| `<TMP>` | 临时目录（`%TEMP%\legado-wave7\...`） |
| `<PROBE_OUT>` | 探测输出目录（fixture 元数据/日志目录） |
| `<USER_HOME>` | 用户主目录（npm 全局包路径中出现） |
| `<CWD>` | 探测工作目录 |

真实密钥从未写入任何 fixture / 文档 / 日志：真实录制用的 stub 凭据就是假值 `sk-wave7-dummy-*`，未进入录制流（`request/header` 事件只含工具/配置元数据，无凭据）。

## 记录格式

每行一条 JSON，共三类记录（`dir` 字段区分）：

```json
{"t": 0, "dir": "meta|spawn|stderr|stdin-error", ...}
{"t": 1, "dir": "c2s", "message": { ... JSON-RPC 2.0 ... }}          // Host → dsh（stdin 写入）
{"t": 2, "dir": "s2c", "message": { ... JSON-RPC 2.0 ... }}          // dsh → Host（stdout 读出）
{"t": 3, "dir": "s2c-request", "message": { "method": "...", ... }}  // 仅作标记重复该行，便于扫描 server→client 请求
```

- `dir: "spawn"` 记录启动命令（argv 已把临时路径替换为 `<TMP>` 等占位符）；`stderr` 记录子进程 stderr 行；`stub-*`/`llm-stub-*` 为探测桩自身日志（stderr 行）。
- 顺序即时间顺序（`t` 单调递增）；同一行在 `s2c` 出现一次，若为 dsh→Host 的**请求**（带 `id` 与 `method`，如 `approval/request`、`user-question/ask`），紧随其后会多一条 `dir: "s2c-request"` 的记录副本（同 `t`）。
- `dir: "c2s"` 中 `message` 无 `method` 的为 Host 对 dsh 请求的**回包**（`{"jsonrpc":"2.0","id":"<dsh req id>","result":{...}}`）。
- `dir: "c2s-eof"`：stdin 关闭标记（EOF）。

## 文件清单（顺序即录制顺序；sha256 为 fixture 文件本身摘要）

| 文件 | 录制来源 | 场景 | 行数 | 字节 | SHA-256 |
| --- | --- | --- | --- | --- | --- |
| `01-keyless-full-flow.ndjson` | 全局 `dsh.cmd --profile sdk`（0.3.0-rc.3） | 无 API key：initialize → wd/get → wd/set → session/query（文本回合）→ session/wait → session/resume（不存在 id）→ shutdown；含 `--patch legado.patch.yml --mcp-stub`（dsh 成功挂载 `mcp__legado__*` 工具、无审批） | 41 | 62247 | `648e784e09c0c448fcf05a0c7d5810005db4c46d0fa35b9f85d05f0611fb0201` |
| `02-eof-without-shutdown.ndjson` | 同上 dsh.cmd 0.3.0-rc.3 | 同上但不发 `shutdown`，stdin 直接 EOF：观测到 dsh 自行退出（异常退出路径的对照样本） | 38 | 59033 | `255bec2196a32ab70a4ba10b1f8407b82a087d3d0ab85622eb9d8e94deccc5b1` |
| `03-session-resume.ndjson` | 同上 dsh.cmd 0.3.0-rc.3 | `--resume <已知 sessionId>` 启动后 `initialize` → `session/resume`（成功 `{}`）→ `shutdown` | 9 | 1270 | `31198120e2f52f646b8f85e178aef66a882a19360280f018fbef9f997e290de3` |
| `04-llm-stub-mcp-tool-call.ndjson` | 全局 dsh.cmd 0.3.0-rc.3 + 本地 MCP stub + 本地 LLM SSE stub | 模型以 tool_use 调 `mcp__legado__debug_source`：录到 `assistant/message`、`tool/call`、`tool/result`；**不产生审批/提问请求** | 46 | 65709 | `4781df99cdef87fd45118f1ca2ffdaf5b98ed1b912a45360ac6551e071a25ae6` |
| `05-llm-stub-user-question.ndjson` | 同上 | 模型调 `ask_user_question`：录到 dsh→Host 的 `user-question/ask` 请求与 Host 回包 `{"answers":[{"id":"q1","selected":["选项A"]}]}` | 48 | 64733 | `cdb0aabe99064a171bda95183d54a79a881476ef2563616920a44f2bd3f7b629` |
| `06-llm-stub-approval-allowed-once.ndjson` | 同上 | 模型以 `pwsh` + `sandbox_permissions: "danger-full-access"` + `justification` 触发审批：录到 `approval/request`、回包 `{"outcome":"allowed-once"}`、`approval/asked`/`approval/decided`、`job/registered`/`job/settled`、`tool/result` 成功 | 52 | 66699 | `695bd734c015949af17236c186a7b9d865321321f553880b76675b590e146bb5` |
| `07-llm-stub-approval-rejected.ndjson` | 同上 | 同上但回包 `{"outcome":"rejected"}`：`tool/result` `isError:true`，无 job 事件 | 50 | 65908 | `0f1f566a238fb5755958f42ab1f181060ab15f3eb69c6e8f852bf77c7887da3d` |
| `08-runtime-exe-keyless-handshake.ndjson` | **官方 runtime wheel 内 exe**（`deepseek-harness-sdk-runtime-win-x64.exe` 0.3.0-rc.2）`--profile sdk --path-no-node --init-only` | PATH 去掉 node，仅握手：`initialize` → `shutdown`；独立 `DSH_HOME` | 5 | 770 | `21f73f46651fd8347970e1ea1e9cd61c177561bde7629857c806ecdaa4c0829e` |

> fixture 04–07 的模型响应来自**本地 Anthropic Messages SSE stub**（`scripts/dsh/probe-llm-stub.mjs`），不是真实 DeepSeek API；dsh 侧协议行为为真实版本录制。本机无可用 `DEEPSEEK_API_KEY`（环境变量与 `~/.dsh/.env` 均无），故**未完成真实模型回合**。07K/7D 补真实回合样本时沿用同一记录格式。

## `synthetic/`（合成异常样本，**不得**与真实录制混同）

| 文件 | 用途 |
| --- | --- |
| `synthetic/01-malformed-wire.ndjson` | 截断的 JSON 行（非法 JSON）、JSON 数组消息、`session.event` params 缺 `event`：解析端应跳过并记录，不崩溃、不丢后续行。除截断行外各行含 `"_synthetic": true` 标记 |
| `synthetic/02-protocol-anomalies.ndjson` | 孤儿响应 id 999、未知通知 `session.futureNotification`、未知 server 请求 `future/request`、对未知 Host 请求回 `-32601`、未知 C2S 方法 `-32601`。各行含 `"_synthetic": true` |

## 事件与请求 schema 摘要（供 7C 冻结契约；细节与字段以 fixture 为准）

- 通知：`session.event` params `{sessionId, event:{type, seq, time, data}}`；`session.status` params `{sessionId, status: "running"|"idle"}`。
- Host→dsh 请求：`initialize {cwd, provider, model}`（审批探测时附 `approvalRequests:true, capabilities:{userQuestions:true}`）、`session/query {sessionId, contentBlocks:[{type:"text", text}]}`、`session/wait {sessionId}`、`session/working-directory/get|set`、`session/resume {sessionId}`、`shutdown`（无 params）。
- dsh→Host 请求（`id` 形如 `req_<32 hex>`，回包 result 结构见下）：
  - `approval/request` params `{sessionId, toolName, callId, reason}` → result `{outcome: "allowed-once"|"rejected"}`（另见 `approval/asked`/`approval/decided` 事件 `data.outcome`）。
  - `user-question/ask` params `{requestId:<uuid>, sessionId, questions:[{id, question, header, options:[{label}]}]}` → result `{answers:[{id, selected:[label...]}]}`（取消分支参考源码）。
- 观察到的 `event.type`：`permission/preset`、`sandbox/mode`、`approval/policy`、`workspace-root/change`、`agent/inbox/spliced`、`turn/start`、`turn/end`、`step/start`、`step/end`、`request/header`、`request/context`、`system/message`、`user/message`、`session/title`、`assistant/attempt`、`assistant/message`、`tool/call`、`tool/result`、`approval/asked`、`approval/decided`、`job/registered`、`job/settled`。另有错误回合（无 key）：`turn/end.data.reason.kind = "error"`。

完整实测证据见 `docs/evidence/wave-7/protocol-probe.md` 与 `runtime-probe.md`。
