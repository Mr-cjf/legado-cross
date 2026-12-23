# Wave 7 SDK 模型可选项（reasoningEffort / maxTokens）本地兼容性实测

- 日期：2026-12-23
- 平台：Windows x64（win32），Node v26.15.1
- 被测 runtime：仓库 manifest `runtimeVersion = 0.3.0-rc.2` 的官方 wheel exe
  - 只读复用路径：`%TEMP%\legado-wave7\k\data\agent_store\agent_host\runtimes\win-x64\0.3.0-rc.2\deepseek_harness_runtime\runtime\deepseek-harness-sdk-runtime-win-x64.exe`
  - SHA-256：`6b8cc6498a7ba84b58d1042754ded337fab176374a2e4a4b6fe49775d38bdc39`（与 `apps/reader/assets/dsh/runtime-manifest.json` 的 `entry.sha256` 一致）
  - `initialize.result.serverInfo = {"name":"deepseek-harness-sdk-runtime","version":"0.0.1"}`
- 公开 SDK 类型参考（本机 npm 全局安装，只读）：`@deepseek-ai/dsh` 0.3.0-rc.3
  - `.../node_modules/@deepseek-ai/dsh-sdk-protocol/src/types.ts:18-37`：`InitializeParams` 除 `cwd/provider/model/approvalRequests/capabilities` 外，含可选 `reasoningEffort?: ReasoningEffortId`（:28）与 `maxTokens?: number`（:30）
  - `.../node_modules/@deepseek-ai/dsh-sdk-jsonrpc-server/src/server.ts:288-330`：非空字符串校验 effort、正安全整数校验 maxTokens，并传入 `llm.resolveCallConfig(...)`
  - `.../node_modules/@deepseek-ai/dsh-llm-deepseek/src/serialize.ts:149-156`：effort 映射为 `thinking: {type: enabled|disabled}` 与 `output_config: {effort}`（`off` 时省略 `output_config`），`max_tokens` 取自入参/模型/连接默认
- **gate：通过（仅隔离本地兼容性实测）**；未调用任何真实模型，未使用真实凭据，未读取 k 的配置/凭据/会话，未改动产品源码/正式测试/构建。
- 说明：本文 §1–§3 为**修复前**探针原始记录；“静默忽略”仅指 2026-12-23 本次修复前的 `SdkAgentHost` 行为。修复落地、测试与修复后 Dart 复验见 §8。

## 1. 隔离方式

- 每次运行新建独立目录：独立空 `DSH_HOME`、独立空 `cwd`；结束后整体删除本次临时目录。
- 子进程环境为最小白名单：`SystemRoot/SystemDrive/ComSpec/WINDIR/PATHEXT/TEMP/TMP/PATH(System32 等)`，显式注入：
  - `DSH_HOME=<本次临时目录>/dsh_home`
  - `DSH_TELEMETRY_MODE=DISABLED`、`DSH_TELEMETRY_DISABLED=1`
  - `DEEPSEEK_API_KEY=sk-wave7-dummy-sdkopt`（假 key）
  - `DEEPSEEK_BASE_URL=http://127.0.0.1:<随机空闲端口>`（仅回环 stub）
  - `NO_PROXY=127.0.0.1,localhost`；未继承任何代理/HOME 凭据变量
- 仅回环 HTTP stub 实现 `POST /v1/messages` 的 Anthropic Messages SSE；每场景返回纯文本 `OK`（`end_turn`），**不返回 tool_use，不执行任何系统工具**。runtime 在 `sdk` profile 下仍会在 `request/header` 与请求体中声明内置 tools（32 个），但本测试没有任何工具调用。
- 每场景流程：`initialize` → `session/query`（文本「只回复 OK，不要调用任何工具。」）→ 等 `session.status=idle` / `turn/end` → `shutdown`；stub 仅记录请求体关键字段，不记录凭据。

## 2. 实测矩阵（rc.2 实际 exe）

“现状默认”指**修复前** `sdk_agent_host.dart:439-449` 的行为，只发送 `cwd/provider/model/approvalRequests/capabilities`；下表其余行额外在 `initialize` 顶层加入所示字段。修复后产品代码已不在默认场景发送这两个键，而是仅在显式设置时发送（见 §8）。

| # | initialize 追加字段 | initialize | `request/header` 的 `config`（实测） | `adapterDefaults`（实测） | stub 实收关键字段 | 回合 |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | 无（现状默认） | 成功 | `{provider:"deepseek-official", model:"deepseek-v4-flash", maxTokens:256000, reasoningEffort:"high"}` | `{reasoningEffort:true, maxTokens:true}` | `max_tokens=256000`, `output_config={effort:"high"}`, `thinking={type:"enabled"}` | `completed` |
| 2 | `reasoningEffort:"low", maxTokens:4096` | 成功 | `{maxTokens:4096, provider, model, reasoningEffort:"low"}` | **字段缺失**（header 仅 `["config","tools"]`） | `max_tokens=4096`, `output_config={effort:"low"}`, `thinking={type:"enabled"}` | `completed` |
| 3 | `reasoningEffort:"off", maxTokens:2048` | 成功 | `{maxTokens:2048, provider, model, reasoningEffort:"off"}` | **字段缺失** | `max_tokens=2048`, `thinking={type:"disabled"}`，无 `output_config` | `completed` |
| 4 | 仅 `reasoningEffort:"high"` | 成功 | `{provider, model, reasoningEffort:"high", maxTokens:256000}` | `{maxTokens:true}` | `max_tokens=256000`, `output_config={effort:"high"}`, `thinking={type:"enabled"}` | `completed` |
| 5 | `reasoningEffort:"max", maxTokens:8192` | 成功 | `{maxTokens:8192, provider, model, reasoningEffort:"max"}` | **字段缺失** | `max_tokens=8192`, `output_config={effort:"max"}`, `thinking={type:"enabled"}` | `completed` |
| 6 | 仅 `maxTokens:12345` | 成功 | `{maxTokens:12345, provider, model, reasoningEffort:"high"}` | `{reasoningEffort:true}` | `max_tokens=12345`, `thinking={type:"enabled"}`（该轮未记录 `output_config` 值，头配置为 high） | `completed` |
| 7 | 仅 `reasoningEffort:"low"` | 成功 | `{provider, model, reasoningEffort:"low", maxTokens:256000}` | `{maxTokens:true}` | `max_tokens=256000`, `thinking={type:"enabled"}`（该轮未记录 `output_config` 值，头配置为 low） | `completed` |
| 8 | `reasoningEffort:"medium", maxTokens:4096` | **报错** `-32603` | — | — | 未发出任何模型请求 | 无 |
| 9 | `reasoningEffort:"", maxTokens:4096` | **报错** `-32603` | — | — | 未发出任何模型请求 | 无 |
| 10 | `maxTokens:0` | **报错** `-32603` | — | — | 未发出任何模型请求 | 无 |

报错原始文本：

- #8：`provider "deepseek-official" model "deepseek-v4-flash" does not support reasoning effort "medium"`
- #9：`initialize reasoningEffort must be a non-empty string`
- #10：`initialize maxTokens must be a positive safe integer`

所有成功场景的 stub 请求体中均**没有**顶层 `reasoning_effort` 字段；effort 的线上落点是 `output_config.effort`（low/high/max）或 `thinking.type="disabled"`（off）。请求体 `max_tokens` 与 `request/header.header.config.maxTokens` 一致。

## 3. 结论（修复前探针）：请求被忽略 / 报错 / 成功

1. **被忽略（修复前产品缺陷）**：#1。**时间范围：本次修复前至 2026-12-23 本次修复。**修复前 UI 保存的 `reasoningEffort`/`maxTokens` 未进入 `initialize`，runtime 不报错，直接采用 adapter 默认：`reasoningEffort=high`、`maxTokens=256000`，且 `adapterDefaults` 两字段均为 `true`。用户设置被静默忽略。该行为已在本次修复中消除（见 §8），修复后未设置时仍省略两键，但显式设置会下发。
2. **成功（显式设置）**：#2–#7。rc.2 runtime 实际支持这两个可选字段（与公开 SDK 0.3.0-rc.3 的 `InitializeParams` 契约一致）：
   - `reasoningEffort` 支持 `off | low | high | max`（`deepseek-v4-flash` 实测四值均成功；与 `agent_model_config.dart:45-50` 的枚举一致）。
   - `maxTokens` 任意正安全整数成功，并实际下发到模型请求体 `max_tokens`。
   - 未传的字段保留 adapter 默认，对应 `adapterDefaults.<field>=true`；显式传入的字段不再出现在 `adapterDefaults`；两字段都显式传入时 `adapterDefaults` 字段整体缺失。上述 `high` / `256000` 仅为 rc.2 + `deepseek-v4-flash` 的实测默认，不能当作所有 runtime/模型的通用规则。
3. **报错（非法值）**：#8–#10。非法值在 `initialize` 握手阶段即返回 JSON-RPC 错误 `-32603`，不创建会话、不发出模型请求；错误文本明确可读。

## 4. 最小补丁（已落地）与约束

> 本节补丁已于 2026-12-23 按原方案落地；实际代码与验证见 §8。

实现位置：`apps/reader/lib/services/agent_host/sdk_agent_host.dart` 的 `_startProcess` 中 `initialize` 参数（修复前位于 `sdk_agent_host.dart:439-449`），按需追加顶层可选字段：

```dart
final result = await _rpc(
  'initialize',
  <String, Object?>{
    'cwd': config.workingDirectory,
    'provider': config.model.provider,
    'model': config.model.model,
    if (config.model.reasoningEffort != null)
      'reasoningEffort': config.model.reasoningEffort,
    if (config.model.maxTokens != null)
      'maxTokens': config.model.maxTokens,
    'approvalRequests': true,
    'capabilities': <String, Object?>{'userQuestions': true},
  },
  timeout: initializeTimeout,
);
```

约束：

- **默认留空**：`null` 时不要发送该键（不要发 `""` 或 `0`），以保留 runtime/adapter 默认语义（rc.2 + `deepseek-v4-flash` 实测不设置时默认 `high/256000`；其他模型/运行时以实际为准）。
- **effort 枚举**：仅 `off | low | high | max`；`AgentModelConfig.validate()` 已校验（`agent_model_config.dart:73-79`），无需新增取值。注意 `off` 是显式合法值，必须原样下发，不能与 `null`（不设置）混淆。
- **maxTokens**：正安全整数；本次已补充上界 `<= 9007199254740991`（JSON/JS safe integer，runtime 报错文案要求 positive safe integer）并在 `validate()` 与对话框校验中拒绝越界值。
- **映射位置**：`initialize` 顶层参数；不要映射到 patch YAML、环境变量或 `session/query`。`initialize` 是进程级握手，修改配置后需重启 host（`stopAndRestart`）才能生效。
- `request/header` 事件当前被 `agent_host_event_mapper.dart:401` 忽略；如后续要展示实际生效参数，可再映射 `header.config` / `adapterDefaults`，但非本次最小补丁必需。
- 若未来切换 provider/model 而模型不支持某 effort，runtime 会在 `initialize` 返回明确错误（如 #8）；Host 启动失败路径已会把 `AgentRpcException` 透出，UI 可显示该错误或按模型限制选项。

## 5. UI 标注/禁用建议（随修复更新）

- **当前模型不需要禁用**：rc.2 + `deepseek-v4-flash` 实测支持全部四个 effort 值；对话框 `_reasoningOptions`（`model_config_dialog.dart:40-46`）与支持枚举一致。该结论不可直接外推到其他模型。
- 保留「不设置」：对应不传字段、使用 runtime/adapter 默认（rc.2 + `deepseek-v4-flash` 实测 `high` / `256000`，非通用规则）；「off」应标注为显式关闭推理，与「不设置」区分。
- `Max Tokens` 保持可选；本次修复后对话框/配置层均拒绝非整数、`<=0` 与 `> 9007199254740991`，并给出友好提示（`model_config_dialog.dart`、`agent_model_config.dart`）。留空会保存为 `null` 并清除旧值。
- 若接入其他模型：仅在确知模型不支持时禁用/隐藏 effort 选项；否则交给 runtime 在 `initialize` 返回明确错误（如旧探针 #8），避免猜测。`initialize` 仅在宿主启动时发送，保存新配置后需重启内嵌宿主生效。

## 6. 可复用的离线验证步骤

1. 新建临时根目录（不放入仓库），准备空 `dsh_home`、空 `cwd` 和回环 stub；stub 监听 `127.0.0.1:0`（随机端口），对 `/v1/messages` 返回纯文本 SSE `OK`，并记录 `body.model / max_tokens / output_config / thinking / tools.length`。
2. 用最小环境启动 rc.2 exe：`--profile sdk`，环境仅含 `DSH_HOME`、`DSH_TELEMETRY_MODE=DISABLED`、`DSH_TELEMETRY_DISABLED=1`、`DEEPSEEK_API_KEY=sk-wave7-dummy-sdkopt`、`DEEPSEEK_BASE_URL=http://127.0.0.1:<port>`、`NO_PROXY=127.0.0.1,localhost` 与系统必需变量（不继承代理/用户凭据）。
3. 通过 stdin/stdout 发送 NDJSON JSON-RPC：
   - `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"cwd":...,"provider":"deepseek-official","model":"deepseek-v4-flash","approvalRequests":true,"capabilities":{"userQuestions":true},"reasoningEffort":"low","maxTokens":4096}}`
   - 记录 `session.event` 中 `event.type=request/header` 的 `data.header.config`、`data.header.adapterDefaults`（是否存在）；
   - 发送 `session/query`，等待 `session.status=idle` 或 `turn/end`；
   - 读取 stub 日志，比对 `max_tokens`、`output_config.effort`、`thinking.type`；
   - 发送 `shutdown` 并结束进程。
4. 可复用最小 Node 探针骨架（放临时目录，场景 JSON 经环境变量传入；运行时 `PROBE_EXE` 指向 rc.2 exe）：

```js
// 关键片段：仅示意流程，stub 返回纯文本 OK
const exe = process.env.PROBE_EXE
const child = spawn(exe, ['--profile', 'sdk'], { cwd, env: {
  SystemRoot: process.env.SystemRoot, SystemDrive: process.env.SystemDrive,
  ComSpec: process.env.ComSpec, WINDIR: process.env.WINDIR, PATHEXT: process.env.PATHEXT,
  TEMP: process.env.TEMP, TMP: process.env.TMP,
  PATH: `${process.env.SystemRoot}\\System32;${process.env.SystemRoot}`,
  DSH_HOME: home, DSH_TELEMETRY_MODE: 'DISABLED', DSH_TELEMETRY_DISABLED: '1',
  DEEPSEEK_API_KEY: 'sk-wave7-dummy-sdkopt', DEEPSEEK_BASE_URL: baseUrl,
  NO_PROXY: '127.0.0.1,localhost',
}, stdio: ['pipe', 'pipe', 'pipe'] })
// 读取 stdout 行：对 method=session.event 且 event.type=request/header 记录
//   { config: event.data.header.config, adapterDefaults: event.data.header.adapterDefaults,
//     adapterDefaultsPresent: Object.hasOwn(event.data.header, 'adapterDefaults') }
// initialize 示例（现状默认：去掉 reasoningEffort/maxTokens 两行）：
// { jsonrpc:'2.0', id:1, method:'initialize', params:{
//   cwd, provider:'deepseek-official', model:'deepseek-v4-flash',
//   approvalRequests:true, capabilities:{userQuestions:true},
//   reasoningEffort:'low', maxTokens:4096 } }
// 随后 session/query + shutdown；stub 记录 body.max_tokens/output_config/thinking。
```

5. 复验断言：
   - 默认：`config = {maxTokens:256000, reasoningEffort:"high"}`，`adapterDefaults = {reasoningEffort:true, maxTokens:true}`，stub `max_tokens=256000`、`output_config.effort="high"`；
   - 显式 `low/4096`：`config.reasoningEffort="low"`、`config.maxTokens=4096`，`adapterDefaults` 字段缺失，stub `max_tokens=4096`、`output_config.effort="low"`；
   - 非法 `medium` / `maxTokens=0`：`initialize` 返回 `error`（`-32603`），无模型请求、无 `request/header`。

## 7. 清理与未覆盖

- 修复前离线探针：已结束所有临时 runtime 进程并删除临时探针目录；修复后 Dart 复验同样使用独立临时目录、独立 `DSH_HOME`、回环 stub 与假 key，结束后删除临时测试文件/目录并确认无残留进程。
- 未覆盖：真实 DeepSeek API 回合、其他模型/provider 的 effort 枚举与默认值、真实代理/网络环境、runtime 0.3.0-rc.3 实际 exe 行为（其公开类型定义与 rc.2 实测行为一致，但本文档事实以 rc.2 实测为准）。`high` / `256000` 等默认值仅是 rc.2 + `deepseek-v4-flash` 的实测事实，不是通用规则。

## 8. 修复落地与 Dart SdkAgentHost 复验（2026-12-23）

### 8.1 产品修复

- `apps/reader/lib/services/agent_host/sdk_agent_host.dart`：`initialize` 顶层仅当 `reasoningEffort != null` 时发送 `reasoningEffort`，仅当 `maxTokens != null` 时发送 `maxTokens`；`off` 原样发送，`null` 保持省略。启动子进程前调用 `config.model.validate()`，非法配置以 `invalidConfig` 失败，不再启动 runtime。
- `apps/reader/lib/services/agent_host/agent_model_config.dart`：`maxTokens` 校验为正安全整数 `1..9007199254740991`（新增 `maxTokensLimit` 常量）；`reasoningEffort` 仅允许 `off|low|high|max`；`fromJson` 保持兼容，历史越界值不会被静默改写，可在对话框中重新编辑。
- 模型配置对话框：保存时校验 `maxTokens` 范围并给出友好提示；清空 `Max Tokens`/推理强度会保存为 `null` 并清除旧值；历史非法配置读取失败时显示中文原因，允许重新填写保存。
- 回归测试（定向）：`flutter test test/services/agent_host/contract_test.dart test/services/agent_host/sdk_agent_host_test.dart test/features/reader/agent_chat_dialog_test.dart`，共 **135 例全部通过**；`flutter analyze` 定向相关 6 个 Dart 文件无问题。未运行全量回归/构建（留给后续统一执行）。

单元测试覆盖（使用真实 `SdkAgentHost` + fake 进程拦截发出的 `initialize`，非仅 map 组装）：

- 默认（两项未设置）：`initialize` 顶层两键均缺失；
- 单独设置 `reasoningEffort` 或单独设置 `maxTokens`：仅对应键出现；
- 显式 `off` + `maxTokens`：两键均下发，`off` 不被当作空；重启（`stopAndRestart`）后仍保持；
- 配置变更/清除后启动新宿主：发送新值或重新省略；
- 边界：`maxTokens=1` 与 `9007199254740991` 接受；`0`、`-1`、`9007199254740992`、`reasoningEffort=""`、`"medium"` 拒绝为 `invalidConfig` 且不启动进程；对话框拒绝越界并允许保存上限值。

### 8.2 修复后真实 rc.2 请求复验

通过临时 Dart 测试直接实例化修复后的 `SdkAgentHost`（使用真实 `IoAgentProcessLauncher` 包装器仅保留最小环境白名单），驱动只读复用的 rc.2 exe，连接 `127.0.0.1:0` 的 Dart 回环 SSE stub（仅返回纯文本 `OK`，无工具调用、无联网、无真实模型请求），独立临时 `DSH_HOME`、关闭遥测、假 `DEEPSEEK_API_KEY`、`DEEPSEEK_BASE_URL` 仅指向回环 stub。观测：

| 场景（显式配置） | stub `POST /v1/messages` 实收 | 回合 |
| --- | --- | --- |
| `reasoningEffort:"low", maxTokens:4096` | `model=deepseek-v4-flash`, `max_tokens=4096`, `output_config={effort:"low"}`, `thinking={type:"enabled"}`, `tools.length=35` | `completed` |
| `reasoningEffort:"off", maxTokens:2048` | `model=deepseek-v4-flash`, `max_tokens=2048`, 无 `output_config`, `thinking={type:"disabled"}`, `tools.length=35` | `completed` |

说明：`tools.length=35` 为经产品 `SdkAgentHost`/MCP patch 启动 `sdk` profile 时随请求声明的工具数（修复前直接 NDJSON 探针观察为 32，附录场景不同）；本轮未触发任何工具，stub 未返回 `tool_use`。两次请求均由修复后的 Dart 宿主发出，证明显式字段实际链路为：

`AgentModelConfig` → `SdkAgentHost` `initialize` 顶层可选字段 → rc.2 runtime → 请求体 `max_tokens` / `output_config.effort` / `thinking.type`。

### 8.3 保存后行为与约束

- **未设置/清空**：对话框清空并保存后配置为 `null`；`initialize` 省略对应键，不使用 `""`/`0`/`off` 代替。运行时采用其自身默认值（rc.2 + `deepseek-v4-flash` 实测 `reasoningEffort=high`、`maxTokens=256000`，但不应硬编码为所有模型/运行时通用规则）。
- **显式 `off`**：作为合法枚举原样下发；rc.2 映射为 `thinking.type=disabled` 且不发送 `output_config`。
- **显式 `low/high/max` 与 `maxTokens`**：原样下发；rc.2 映射为 `output_config.effort` + `thinking.type=enabled`，`max_tokens` 与配置一致。
- **保存/重启生效**：`initialize` 是进程级握手，配置变更需重启宿主（内嵌模式保存模型配置会自动重启）后生效；测试覆盖配置变更/清除后新宿主及 `stopAndRestart` 保持。
- **限制**：仅验证 rc.2 + `deepseek-v4-flash` 的离线回环请求；不代表真实模型服务质量或真实 API 验收；其他 runtime/provider/模型的支持枚举与默认值可能不同。若未来模型不支持某 effort，runtime 会在 `initialize` 返回明确错误并由宿主透出。
