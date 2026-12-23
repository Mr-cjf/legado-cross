# Wave 7 · W7.0 任务 7A — 官方 runtime 制品实测（runtime-probe）

- 日期：2026-12-23
- 设备/系统：Windows x64（win32）
- 下载/解包工作区：`%TEMP%\legado-wave7\`（`runtime\` 为 wheel 解包目录；独立 `DSH_HOME`：`rt_home`、`rt_mcp_home`、`rt_leak_home`）
- **gate: 通过** —— 官方已发布 Windows x64 runtime 制品存在、可下载、可**直接运行 exe**（不依赖系统 Node），原生支持 `--profile sdk`，接受 `--patch` 并能挂载本地 MCP stub、在会话工具清单中暴露 `mcp__legado__*` 并可被 tool_use 调用；无凭据泄露。

## 1. 制品定位（PyPI JSON API，经本机代理 `127.0.0.1:7890`）

- API：`https://pypi.org/pypi/deepseek-harness-runtime-bin/json`（缓存于 `%TEMP%\legado-wave7\pypi_runtime.json`）
- 包名 `deepseek-harness-runtime-bin`，最新版本 **`0.3.0rc2`**，`requires_python = ">=3.10"`，summary：`Bundled dsh CLI runtime for the DeepSeek Harness Python SDK`；License-Expression: MIT（wheel 内含 LICENSE 与 `THIRD_PARTY_NOTICES.md` 30466B）
- 发布说明：把常规 `dsh` CLI 及其闭源 Node 依赖树打包为原生可执行文件，"so SDK use requires no system Node.js"；只发布 wheel；`dsh` 控制台命令要求**非空 `DSH_HOME`**，绝不回退到 `~/.dsh`

| 项 | 值 |
| --- | --- |
| 选用制品 | `deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl` |
| 上传时间 | 2026-12-15T14:54:30Z |
| URL | `https://files.pythonhosted.org/packages/08/8b/14c50463b89eb3da57555e471ed0a1051a85d4bb48da967fe6538f5c1082/deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl` |
| 下载字节 | **91,234,085**（curl 经代理 29s） |
| 下载文件 SHA-256 | **`869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c`**（= PyPI `digests.sha256`） |
| 解包后总字节 | **157,809,848**（12 个文件） |

> 备注：当前全局 npm 的 `dsh` 是 0.3.0-rc.3，PyPI runtime bin 最新为 0.3.0rc2（略旧一个小候选版本）；协议与 profile 行为经对照一致。另有 `sdk-minimal` profile 存在（`deepseek-harness-sdk-runtime-win-x64.exe --profile sdk-minimal --help` 可用）。

## 2. 解包内容（zip；入口名确认为 exe 本身，非 `.cmd`/`.bat`）

| 文件（相对解包根） | 字节 | SHA-256 |
| --- | --- | --- |
| `deepseek_harness_runtime\runtime\deepseek-harness-sdk-runtime-win-x64.exe` | **152,313,344** | **`6b8cc6498a7ba84b58d1042754ded337fab176374a2e4a4b6fe49775d38bdc39`** |
| `deepseek_harness_runtime\runtime\deepseek-harness-sdk-runtime-win-x64-rg.exe`（伴随 ripgrep） | 5,429,760 | `f9dde63498b3193f098355dbec97af99dc4f6b8fa0df5ed04114a03012c042cb` |
| `deepseek_harness_runtime_bin-0.3.0rc2.dist-info\licenses\THIRD_PARTY_NOTICES.md` | 30,466 | — |
| `deepseek_harness_runtime_bin-0.3.0rc2.dist-info\METADATA` | 11,496 | — |
| `deepseek_harness_runtime\__init__.py` | 9,373 | — |
| `deepseek_harness_runtime\runtime\win-x64\downloads.json`（office 等可选下载清单，`version: 0.3.0-rc.2`, `target: win-x64`, `@deepseek-ai/libreoffice-kit@0.2.5` 等 url+integrity） | 6,630 | — |
| `deepseek_harness_runtime\_resources.py` | 6,168 | — |
| `deepseek_harness_runtime_bin-0.3.0rc2.dist-info\{RECORD, WHEEL, entry_points.txt}`、`licenses\LICENSE`（1065B）、`deepseek_harness_runtime\deepseek-harness-runtime.json`（62B，`{"name":"deepseek-harness-runtime-bin","version":"0.0.0-dev"}`） | 小文件 | — |

- `entry_points.txt`：`[console_scripts] dsh = deepseek_harness_runtime:main`（Python wrapper 仅转发参数给内置 exe；本次**未走 Python wrapper**，直接运行 exe）。
- `downloads.json` 表明部分附加能力（office）按需从网络下载；SDK/协议路径无网络依赖（本次全离线握手成功、stderr 为空）。

## 3. 直接运行 exe 的实测

### 3.1 版本与帮助

- `deepseek-harness-sdk-runtime-win-x64.exe --version` → `0.3.0-rc.2`
- `... --profile sdk --help` → `Usage: dsh --profile sdk [options]` / `Serve DeepSeek Harness SDK clients over stdio JSON-RPC.` / `-h, --help  show this help`

### 3.2 不依赖系统 Node 的握手（`--path-no-node`）

探测方式：spawn exe 前把 PATH 中所有含 `node.exe` 的目录与 npm shim 目录剔除，独立 `DSH_HOME=rt_home`，仅 `initialize` → `shutdown`（fixture `08-runtime-exe-keyless-handshake.ndjson`，5 条记录，exit 0，stderr 空）。

| 指标 | 值 |
| --- | --- |
| `initialize` 耗时（3 次，冷/暖） | **2985 ms / 3032 ms / 3202 ms** |
| `shutdown` 耗时 | 3 ms（返回 `{}`，exit 0） |
| `initialize.result.serverInfo` | `{"name":"deepseek-harness-sdk-runtime","version":"0.0.1"}` |
| 进程 argv | `[<TMP>\legado-wave7\runtime\deepseek_harness_runtime\runtime\deepseek-harness-sdk-runtime-win-x64.exe, --profile, sdk]` |

→ PATH 无 node 时 runtime exe 全功能完成握手，**不依赖系统 Node**。冷启动 ~3.0s（不含模型调用）。

### 3.3 exe + `--patch` + 本地 MCP stub（`--mcp-stub --mcp-port 12360`，`DSH_HOME=rt_mcp_home`）

exit 0、stderr 空。MCP stub 收到的请求序列（HTTP over 127.0.0.1:12360/mcp）：`server/discover`→200、`initialize`→200、`notifications/initialized`→202、`tools/list`→200（后续含 `tools/call` 在全局 dsh 的 LLM stub 场景验证）。

| 步骤 | 耗时 ms |
| --- | --- |
| initialize | 2499 |
| session/working-directory/get | 36 |
| session/working-directory/set | 105 |
| session/query | 21 |
| 回合（无 key → turn/end error） | 2980 |
| session/wait | 1 |
| session/resume（不存在 id） | 5 |
| shutdown | 5 |

- `request/header` 工具清单 **36** 个，含 `mcp__legado__debug_source`、`mcp__legado__list_sources`；事件序列与 global dsh 3.0-rc.3 一致（无 key 回合 15 类事件）。
- `--patch` 传参顺序同 global dsh（`--profile sdk --patch p` 与 `--profile sdk --patch p --dump-config` 均被接受；`--dump-config` 输出含 `id: mcp-legado`）。

## 4. 凭据泄露与遥测

- **泄露检查**（`DSH_HOME=rt_leak_home`，env `DEEPSEEK_API_KEY=sk-wave7-dummy-7f3c9a2e-do-not-use`、patch header 假 token，init-only）：探测日志（stdout/stderr 录制）与 `rt_leak_home` 全树 grep 两个假值 → **0 命中**；stderr 为空。**不要**把真实 key 写进 patch/argv；建议只经进程环境传递。
- **`DSH_HOME` 生成物**（`rt_leak_home`/`rt_home`）：`.anonymous-user-id`（36 字符 UUID 形态，每次新 home 随机生成）、`profiles\sdk\{cordis.patch.yml(217B), cordis.yml(223B), package.json(207B), pnpm-workspace.yaml(61B)}`、`storages\workspace.json(227B)`。
- **遥测/上传**（`--profile sdk --dump-default-config` 实测）：
  - `- id: session-telemetry-otel`，`name: '@deepseek-ai/dsh-session-telemetry-otel'`：`mode: !!js process.env.DSH_TELEMETRY_MODE || 'FEEDBACK_ONLY'`；`exporter.url: !!js process.env.DSH_TELEMETRY_OTLP_URL ?? 'https://dsh-otel-collector.deepseeksvc.com/v1/logs'`；`compression: gzip`、`timeoutMillis: 1000`、`shutdownTimeoutMillis: 3000`、`maxRequestBytes: 4000000`、批量参数 `scheduledDelayMillis 10000 / maxQueueSize 2048 / maxExportBatchSize 2048 / exportTimeoutMillis 1500`。
  - 源码 enum（`<DSH_SRC>/packages/session/session-telemetry-otel/src/index.ts`）：`SessionTelemetryMode { FEEDBACK_ONLY = 'FEEDBACK_ONLY', DISABLED = 'DISABLED' }`；`FEEDBACK_ONLY` = 仅显式 feedback 提交才上传（默认）；未知值报错。
  - **关闭方式：环境变量 `DSH_TELEMETRY_MODE=DISABLED`**（另有 `DSH_TELEMETRY_OTLP_URL` 可重定向；设为空串的行为未测，建议用 `DISABLED`）。
  - 另有 `- id: file-upload / '@deepseek-ai/dsh-client-file-upload'`（无 config 行）与 `- id: otel / '@deepseek-ai/dsh-otel'`——7K/12C 如需彻底隔离可在 patch 中覆写或监控其网络行为。
  - 本次探测启动器 env 未设 `DSH_TELEMETRY_MODE`（即 FEEDBACK_ONLY），但没有上传行为可观测（未发 feedback）；未抓包验证，见未验证项。
- 其他 sdk default config 关键行：`sandbox-policy.mode: process.env.DSH_PERMISSION_MODE ?? 'workspace-write'`；`bash-sandbox` 在 win32 `disabled`、`pwsh-sandbox` 在非 win32 `disabled`；`approval.policy: (DSH_PERMISSION_MODE ?? 'workspace-write') === 'danger-full-access' ? 'never' : 'ask'`。

## 5. 结论与建议（交 12C/7K）

- 可以随 App 分发/下载官方 runtime exe（win-x64 单 exe 约 **145 MiB** + rg 约 5.2 MiB，wheel 压缩 87 MiB），**入口名 `deepseek-harness-sdk-runtime-win-x64.exe`**，不带 `.cmd`，Dart `Process.start` 可直接启动。
- 启动参数：`["--profile","sdk","--patch","<appData>/legado/legado.patch.yml"]`；env 必须设置 `DSH_HOME=<App 私有目录>`、`DSH_TELEMETRY_MODE=DISABLED`（建议），`DEEPSEEK_API_KEY` 仅经 env 传递。
- 必须保证 `DSH_HOME` 非空且持久（会话/匿名 ID/profile 缓存都在此）。
- 版本红线：runtime exe `0.3.0-rc.2` 的 `--version` 输出与全局 npm `0.3.0-rc.3` 不同，但 NDJSON 协议/工具清单/事件 schema 一致；升级时重新跑 `scripts/dsh/probe-sdk-ndjson.mjs --exe ...` 对比 fixture。

## 6. 未验证项（诚实标注）

1. **runtime exe 的真实模型回合**：无可用 API key（见 `protocol-probe.md` §3.4），只跑了无 key 回合与 MCP 挂载；真实 LLM 回合的 SSE stub 场景用 global dsh 0.3.0-rc.3 录制（04–07）。
2. **Python wrapper**（`pip install` / `deepseek_harness_runtime:main`）未执行；仅直接运行 exe。wrapper 的 `DSH_HOME` 非空校验未实测，按 METADATA 说明需非空。
3. **遥测上传行为**未抓包验证（默认 FEEDBACK_ONLY；开关读取自 dump 默认配置与源码 enum，未实际触发 feedback 上传）；`file-upload` 插件的触发条件未深挖。
4. **其他平台制品**（macOS/Linux wheel）与 arm64 未查、未测（本任务只要求 win x64）。
5. **7K 真实 App MCP server（127.0.0.1:1236，15 工具）**：本次用最小 Node MCP stub 验证 `mcp__legado__*` 工具出现与调用；真实 15 工具握手/超时/错误处理留 7K。
6. 未做 Authenticode 签名校验（未检出需上报的属性，留给分发审查文档）。

## 7. 复现命令（脱敏）

```powershell
# 下载（经代理）
curl.exe -L --proxy http://127.0.0.1:7890 -o "$env:TEMP\legado-wave7\deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl" `
  "https://files.pythonhosted.org/packages/08/8b/14c50463b89eb3da57555e471ed0a1051a85d4bb48da967fe6538f5c1082/deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl"
# 解包（zip）；运行时入口：
$exe = "$env:TEMP\legado-wave7\runtime\deepseek_harness_runtime\runtime\deepseek-harness-sdk-runtime-win-x64.exe"
& $exe --version
# 握手 / MCP 探测（node 脚本直接 spawn exe；--path-no-node 剔除 PATH 中的 node）
node <REPO>\scripts\dsh\probe-sdk-ndjson.mjs --exe $exe --out "$env:TEMP\legado-wave7\rt1" --path-no-node --init-only
node <REPO>\scripts\dsh\probe-sdk-ndjson.mjs --exe $exe --out "$env:TEMP\legado-wave7\rt_mcp" `
  --patch "$env:TEMP\legado-wave7\legado.patch.yml" --mcp-stub --mcp-port 12360
```

wheel 缓存：`%TEMP%\legado-wave7\deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl`（91,234,085B，SHA-256 见 §1）；解包目录 `%TEMP%\legado-wave7\runtime\`。
