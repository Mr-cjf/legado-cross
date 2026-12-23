# Wave 7 真实模型验收（官方 DeepSeek 模型 × 真实 App 内嵌 dsh 链路）

- 日期：2026-12-23（复核修订同日晚）
- 平台：Windows 11（Build 26200），win-x64；Dart 3.14.0 stable；Flutter 3.50.1
- dsh runtime：`0.3.0-rc.2`（distribution `0.3.0rc2`，entry `152313344` B，
  sha256 `6b8cc6498a7ba84b58d1042754ded337fab176374a2e4a4b6fe49775d38bdc39`）
- 方法：真实官方 DeepSeek 模型 + 真实 App 内嵌接线（`AgentIntegrationController` /
  `AgentChatController` / `SdkAgentHost`）驱动 dsh `--profile sdk`，对本地回环 fixture 书站
  （`127.0.0.1` 随机端口）完成「搜索 → 详情 → 目录 → 正文」声明式书源任务，再回到 App 侧
  保存书源、验证读者链路、重启持久化。
- 端点/模型：dsh 内置默认端点（官方 `api.deepseek.com`，Anthropic Messages 协议），
  **配置输入** provider `deepseek-official` / model `deepseek-v4-flash`（baseURL 留空）；
  **运行时实测**（dsh `context.resolved` 事件与 projcache）：`deepseek-official` /
  `deepseek-v4-flash` / contextWindow `1000000`，与配置输入核对一致（详见下节）。
- 凭据处理（历史运行，2026-12-23 单次实跑）：官方 Key 来自
  `<USER_HOME>/.dsh/.credentials.yaml`，由**旧版 harness 自身**从该文件读取进测试进程内存
  （旧版当时未实现 `LEGADO_REAL_API_KEY` 入口；现有历史证据无法判断该文件此前由哪个外部程序
  写入，不能证明读取者为外层命令或 CC Switch）；测试进程内以**只读内存 `ModelCredentialsStore`** →
  `AgentSettingsGatewayImpl` → `buildResolvedAgentLaunchConfig` → dsh 子进程 env
  （`DEEPSEEK_API_KEY`）注入；不写 App 凭据文件、不写配置、不写证据、不写日志。
  **来源说明**：配置来自 harness 显式设置的 `AgentModelConfig`（provider/model 为默认值、
  baseURL 留空即 dsh 内置默认端点）；**没有证据表明**当时存在 CC Switch 进程内注入，CC Switch
  配置未被本次验收引用（详见「Key 来源：历史 vs 修订后入口」）。
- 凭据处理（修订后入口，本轮未重跑真实模型）：见下节，仅接受
  `LEGADO_REAL_ACCEPTANCE=1` + `LEGADO_REAL_API_KEY` 进程环境变量，缺失即报错，不回退，
  不读取任何本机凭据文件，默认 skip。

> 重要：本文件所述实测数字为 **2026-12-23 单次历史运行**结果，未重跑。复核后的判定口径
> 与旧报告的局限见「Errata 与核验范围」；离线回归由
> `apps/reader/test/integration/real_acceptance_checks_test.dart` 覆盖（不联网）。

## Key 来源：历史 vs 修订后入口

| 项 | 历史运行（2026-12-23 实测） | 修订后 harness 入口 |
| --- | --- | --- |
| 授权开关 | `LEGADO_REAL_ACCEPTANCE=1` | `LEGADO_REAL_ACCEPTANCE=1`（默认 skip） |
| Key 传入 | 旧版 harness 自身从 `<USER_HOME>/.dsh/.credentials.yaml` 读取进测试进程内存（当时未实现 `LEGADO_REAL_API_KEY` 入口；无法证明文件此前由外层命令或 CC Switch 写入） | 仅进程 env `LEGADO_REAL_API_KEY` |
| harness 自身读取凭据文件 | 旧版内置从凭据文件（默认 `~/.dsh/.credentials.yaml`，`LEGADO_REAL_CREDENTIALS_FILE` 可覆盖路径）读取 DeepSeek Key 的路径 | **已移除**：不读任何本机凭据文件、不自动回退；缺失即抛 `StateError` 明确报错 |
| CC Switch 进程注入 | 无证据；CC Switch 配置未被引用 | 不涉及 |
| 模型配置 | harness 显式 `AgentModelConfig(provider: deepseek-official, model: deepseek-v4-flash, baseURL: 空)` | 同左（可由 env 覆盖 model/provider，baseURL 默认空） |
| 默认行为 | 未设开关即 skip，不联网 | 同左，且默认不读用户文件 |

## 模型来源区分（配置输入 / 连通性探测 / 运行时返回 / 服务端响应）

1. **配置输入（非实测，仅作核对基准）**：`AgentModelConfig(provider: deepseek-official,
   model: deepseek-v4-flash, baseURL: 空)`，由 harness 传入内嵌链路。
2. **连通性探测**（独立 Node 脚本直连官方 HTTPS 端点，密钥仅在探测进程内存，未保留原始响应）：
   `POST https://api.deepseek.com/anthropic/v1/messages` + `deepseek-v4-flash` → HTTP 200、216 ms、
   `stop_reason=end_turn`、返回文本 `OK`、响应 `model=deepseek-v4-flash`；带 `tools` 的极简请求 →
   HTTP 200、166 ms、`stop_reason=tool_use`（tools 字段被接受）；`deepseek-v4-pro` → HTTP 200
   （158 ms，`max_tokens=32` 截断）；`GET https://api.deepseek.com/models`（Bearer）→ HTTP 200、
   93 ms，列出 `deepseek-flash`、`deepseek-v4-pro`（OpenAI `/v1` 模型命名；Anthropic 端点接受
   `deepseek-v4-flash` / `deepseek-v4-pro`）。
3. **dsh 运行时返回的模型（实测）**：两个会话各有一条 `context.resolved` 事件
   （`SessionContextResolved`，见 `hostEventSummary` #4 / #11）：
   `provider=deepseek-official`、`model=deepseek-v4-flash`、`contextWindow=1000000`；
   与 dsh 自身 projcache（`dsh_home/storages/session_projcache/sessions/*.json`，两个会话）记录
   手工核对一致；`matchesRequested=true`（与配置输入核对一致）。该字段**不是** App 输入回填：
   来源为 dsh 运行时事件与 dsh 持久化记录两处对照；注意旧 harness 未把该核对纳入失败汇聚，
   修订版已按会话逐项 check（见 Errata E6）。
4. **服务端实际响应**：验收回合按白名单要求未落盘原始 HTTP 响应；探测阶段服务端响应已确认
   `model=deepseek-v4-flash`；预检回合 assistant 文本长度 2（与「只回复 OK」一致）为间接证据，
   `context.resolved` 显示 `contextWindow=1000000`。

> 结论：配置输入、连通性探测服务端响应、dsh 运行时返回的模型三者一致（`deepseek-v4-flash` /
> `deepseek-official`）；配置值本身未充当实测，运行时字段取自本次隔离会话已有事件与持久化记录，
> 未额外发 prompt。

## 结果总览（历史单次运行原值）

| 步骤 | 结果 | 关键数据 |
| --- | --- | --- |
| 1 runtime 定位 | 通过 | 复用隔离目录中已校验缓存（不重新下载），定位 2901 ms |
| 2 内嵌启动 | 通过 | `setMode(embedded)` 5028 ms，initialize 2833 ms，pid 47804，MCP 端口 56358，debug WS 56359 |
| 3a 预检回合（官方端点可用） | 通过 | 2319 ms，`completed`，assistant 文本 2 字符，`SessionContextResolved` provider/model 正确 |
| 3b 书源任务回合（1 次 prompt） | 通过 | 5181 ms，3 次 `mcp__legado__*` 调用，draft `verified` |
| 4 确认草案 + 读者链路 | 通过 | 草案 `verified → applied`，书源入库；搜索 2 本、目录 2 章、正文 190 字（原始书名/章节名已脱敏为长度） |
| 5 重启与持久化 | 通过（口径见 E4/E5） | 重启 initialize 2124 ms，pid 变为 34124；会话 `active`（16 事件），书源仍在，草案仍 `applied`；新回合 1995 ms `completed`（turn 2 文本 2 字符） |
| 6 收尾与残留 | 部分通过（见 E2） | dsh 进程 0 残留；初始 MCP 端口 56358 关闭后经旧 harness 自动 `_canBind` 回环探测有效；重启后 MCP 端口记录为 0、debug WS 端口为 null（`close()` 后才读取），**不能计为已核验**；Key 扫描 0 命中 |

## 3b 工具调用序列（单回合，无重试）

1. `mcp__legado__save_source`（arguments 986 字符）→ 成功，返回 151 字符
2. `mcp__legado__debug_source`（arguments 57 字符）→ 成功，返回 700 字符
3. `mcp__legado__list_drafts`（arguments 2 字符）→ 成功，返回 296 字符

草案 `draft-1798034725393339-1`，`revision=1`，`verified=true`，阶段：
`search` / `bookInfo` / `toc` / `content` 全部 `ok=true`，无 `lastError`。
（历史三条调用与结果按 callId 一一对应且 `isError=false`，见 `hostEventSummary` #14/#15、
#18/#19、#22/#23。）

- prompt 轮次：1（第 2 个修正 prompt 未使用）
- 审批/提问：本回合无（events 中无 `ApprovalRequested` / `QuestionAsked`）；
  harness 策略为「非本地回环 fixture 工具动作一律拒绝」，且任何审批一律拒绝、提问一律取消。

## Key 处理与残留核查（历史运行）

- `memoryStoreWriteAttempts = 0`（内存存储拒绝任何写入）
- App 凭据文件 `data/agent_store/agent_host/model-credentials.v1.json` 不存在
- 补丁文件校验：`patchHasKey = false`
- **自动扫描**（harness 内，报告有记录）：运行后扫描隔离根目录与证据目录
  （`scannedRoots`），`remainingHits = 0`、`firstPassHits = 0`（无自建副本需要清除）。
  旧文档另称“运行前扫描 `%TEMP%\legado-wave7` 共 260 个文本文件，Key 命中 0”，该数据**不在**
  报告 JSON 字段内且范围超出报告记录的 `scannedRoots`，无法由现有证据复核，仅作历史文字声明。
- **手工补充检查**（不属于自动扫描）：历史运行后人工核对 dsh projcache 与事件一致；
  初始 MCP 端口 56358 关闭后的回环 bind 为旧 harness 内 `_canBind(mcpPort)` 自动探测（非人工；
  报告 JSON 内嵌 E2/`verificationScope` 写成“人工”不准确，以本文件为准）；额外日志
  （`%TEMP%\legado-wave7\real-run.log`、`%TEMP%\legado-wave7\real\logs\`）不在自动扫描范围
- 结论：在报告记录的扫描范围内（隔离根目录与证据目录）未发现 Key 写入磁盘，也无残留副本需要清理；
  历史运行入口来源见 E8

## Errata 与核验范围

- **E1 脱敏**：历史报告已把本地用户名/绝对路径替换为占位符
  `<ACCEPTANCE_ROOT>` / `<USER_HOME>` / `<EVIDENCE_DIR>`；`step4.reader` 原始书名/章节名移除，
  仅保留长度（`firstBookNameLength=5`、`infoNameLength=5`、`firstChapterTitleLength=6`）；
  其余实测数值未改动。
- **E2 端口释放**：旧 harness 在 `close()` 之后才读取 `debugWsPort`（`null`）并短路为 `true`，
  且未在关闭前缓存该端口 → 调试 WS 端口 56359 释放**未核验**（与 7K 旧检查相同）；重启后
  `mcpPortAfterRestart=0` 的 bind 探测无意义。初始 MCP 端口 56358 在 step2 已记录，关闭后由旧
  harness 自动 `_canBind(56358)` 实际回环重绑（有效）；报告 JSON 内嵌 E2 与
  `verificationScope.manualChecksAfterRun` 将其写成“人工复核”不准确，以本文件为准。
- **E4 会话恢复**：旧 `openSession.resumed=true` 为 harness 推导（`!contextLost`），非独立核验；
  旧 harness 在 `contextLost` 时回退 `newSession()` 继续，**未强制断言恢复成功**。历史可用证据为
  `contextState=active`（openSession 后）、`contextLost=false`、`hasNotice=false`、
  `loadedEventCount=16`（**App 本地会话存储**事件，不等于 runtime 上下文恢复）、历史回合 1
  已完成（`hostEventSummary` #26 turn=1 completed），且 `turn2.sessionId` 与源任务会话相同
  （观察结果，未退化为新会话）。
- **E5 回合文本归属**：历史 `turn2.assistantTextLengths=[226,2]` 中 226 字符来自重启前回合 1
  （`hostEventSummary` #25），turn 2 自身助手文本为 2 字符（#33）；旧 harness 按会话过滤未按
  回合起点过滤，也未断言持久化事件严格增加（仅在修订版校验）。
- **E6 模型证据**：历史 `matchesRequested=true` 仅计算未纳入 check；两个会话均存在
  `context.resolved` 且与配置一致（#4/#11），据原事件可佐证；`sourceCrossCheck` 为人工核对。
- **E7 工具配对**：历史 3 条调用与结果按 callId 一一对应且无 `isError`；旧汇总为聚合计数。
- **E8 历史来源**：Key 来自 `<USER_HOME>/.dsh/.credentials.yaml`，由旧版 harness 自身读取进
  测试进程内存（旧版当时未实现 `LEGADO_REAL_API_KEY` 入口）；无 CC Switch 注入证据，CC Switch
  配置未被引用；无法从历史证据判断该文件由谁写入。模型配置为 harness 显式设置。报告 JSON 内嵌
  `credentialSourceNote`/E8 中“经运行命令解析后写入进程 env `LEGADO_REAL_API_KEY`”的表述无证据
  支撑，以本文件为准（JSON 保持原样未再改动）。
- **E9 未重写历史**：本文件与报告均为单次历史运行原值 + errata；报告 JSON 日期与原始记录保持
  完整、未再修改（其内嵌 E1–E9/Note 为复核阶段文字，与本次更正冲突处以本文件为准）；本轮**未**
  重跑真实模型、**未**访问凭据/用户数据/真实临时目录、**未**联网。

### 核验范围区分

- 历史 harness 自动断言：step1–6 主流程（旧口径）、工具调用/结果聚合、Key 目录扫描、初始 MCP
  端口 56358 关闭后回环 bind 探测（`_canBind`）。
- 历史人工检查：dsh projcache 与事件对照、额外日志边界。
- 历史未有效核验：step6 调试 WS 端口释放（close 后读 `null` 短路；重启后 MCP 端口 0 无意义）、
  `openSession.resumed`（未强制断言恢复成功）、turn2 文本归属、
  模型证据按会话 check、工具配对自动校验（均已在修订版 harness 中补为自动判定，
  但**修订版尚未重跑真实模型**）。
- 修订版判定的离线验证：`apps/reader/test/integration/real_acceptance_checks_test.dart`
  以正反例覆盖模型证据（缺事件/不一致）、假恢复/历史回复、空端口/占用/重绑、工具配对、
  最终 status 与每步 ok 一致、脱敏与泄漏扫描（不联网、不读凭据）。

## 证据文件

- `docs/evidence/wave-7/logs/real/real-acceptance-report.json`（历史单次运行报告，
  经 E1 脱敏并附 `errata` / `verificationScope`；保留历史原值，未改写为新结论；本次未再修改 JSON，
  其内嵌 E2/E8 等文字与本次更正冲突处以本文件为准）
- `docs/evidence/wave-7/logs/real/host-events-summary.txt`（35 条宿主/会话事件，仅保留类型与长度/状态）
- 大日志留在 `%TEMP%\legado-wave7\real-run.log`（测试运行输出）与 `%TEMP%\legado-wave7\real\logs\`

## 局限

- 非 UI 点击自动化：验证的是 App 内嵌接线与控制器链路，不是窗口交互。
- 仅 Windows x64 实测；macOS/Linux 未测。
- 真实模型输出存在不确定性：本次 1 次运行 1 次 prompt 即通过，未覆盖更多轮次/多样本稳定性。
- 书站为本地回环 fixture（4 页面静态 HTML），不代表复杂站点。
- 报告中的模型生成文本（如书源名、确认文案）仅以长度字段记录，原文未保留；运行时模型字段
  （provider/model/contextWindow）取自会话 `context.resolved` 事件与 dsh projcache（人工核对），
  已与配置输入核对。
- 修订版 harness 的加强判定（真实 resume、turn2 按起点过滤并校验存储增加、端口缓存+实际回环
  重绑、模型按会话 check、工具配对、步骤 ok 最终汇聚、凭据入口仅 env）**只经过离线单测**，
  尚未用真实模型重新执行；历史报告中的相应 `true` 字段不能替代修订版核验。
- 报告 JSON 内嵌 `errata`/Note 为复核阶段附加文字，个别表述（初始 MCP 端口“人工复核”、E8
  经 `LEGADO_REAL_API_KEY` 传递）已被本文件更正；JSON 本身按“保持历史记录”原则未再修改。
