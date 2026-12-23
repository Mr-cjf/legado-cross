# Wave 5 L2 真实 dsh Agent 闭环验证证据

- 日期：2026-12-23
- 环境：Windows（win32）、Flutter 3.50.1、Dart 3.14.0、Node.js v26.15.1、全局 dsh `0.3.0-rc.3`（`<USER_HOME>\AppData\Roaming\npm\dsh.cmd`）
- 结论：**L2 已验证（headless 自动化闭环）**；桌面 GUI 人工操作路径未自动化执行（见文末「GUI 人工确认清单」）。
- 说明：所有令牌、API Key 均未写入本文档或仓库；临时 patch 位于 `%TEMP%\legado-l2\`，未改动 `$DSH_HOME`（`<USER_HOME>\.dsh`）下任何配置。

## 1. 环境探测

| 探测项 | 命令 | 结果摘要 |
| --- | --- | --- |
| dsh 版本 | `dsh --version` | `0.3.0-rc.3` |
| dsh 能力 | `dsh --help`、`dsh headless --help` | 支持 `--profile <name>`、`--patch <file>`（叠加到 profile 配置）；`headless` profile 支持一次性任务（task 参数或 `-` 读 stdin），支持 `--approval-policy never`、`--permission-mode`、`--json`、`--session-id`、`--add-dir` |
| 模型 provider | 离线只读 `$DSH_HOME/profiles/web/cordis.patch.yml`、`profiles/headless/cordis.patch.yml`（仅看 provider 名/模型 id，不输出 apiKey） | 存在 llm-pi-ai providers（如 `guiyi`/`guiyi1`/`custom-pianyitoken-2` 与模型 id `deepseek-v4.1-flash` 等）；`.credentials.yaml` 中存在对应 API Key 条目；headless 默认模型来自 deepseek（stderr 显示 `[llm-deepseek-api-key] model listing from https://api.deepseek.com/models loaded 2 model(s)`） |
| 一次性任务可达性 | `dsh --profile headless --approval-policy never "Reply with exactly: OK"` | 退出 0，输出 `OK` |
| patch 静态校验 | `pwsh scripts/start-dsh-agent.ps1 -DryRun -Token <dummy> -PatchOutput %TEMP%\legado-l2\legado.patch.yml -Port 3098` | 退出 0，生成 patch 正确（含 `X-Legado-Token`，令牌值在此脱敏） |
| patch 叠加到 headless | `dsh --profile headless --patch <temp patch> --dump-config` | 退出 0，合成配置中出现 `id: mcp-legado`、`serverName: legado`（证明 headless profile 可加载 legado MCP patch） |

## 2. 执行方式

使用临时 Dart 驱动（运行后已删除，未入库；因依赖真实 dsh 与真实模型网络，不适合保留为常规测试）：

1. 启动 `LoopbackSite.start()`（回环 HTTP 夹具，端口由系统分配，提供搜索/详情/目录/正文页面；夹具书源 `test/fixtures/agent_loopback/source_broken.json` 的 `ruleToc.chapterList` 错误）。
2. 启动真实 `AppRuntime.create(dataDirectory: <临时目录>)` 与 `ServiceHost`（MCP 端口 `0` 动态分配、真实随机 MCP token、调试 WS 开启 token 保护）。
3. 用真实 token 调用 `scripts/start-dsh-agent.ps1 -DryRun -Token <redacted> -AppMcpUrl http://127.0.0.1:<mcpPort>/mcp -Port 3098 -PatchOutput %TEMP%\legado-l2\legado.patch.yml` 生成真实 patch（脚本对 `$DSH_HOME` 的拒绝逻辑未触发）。
4. 启动真实 dsh 一次任务：`dsh --profile headless --patch <patch> --approval-policy never -`，prompt 经 stdin 传入（UTF-8）。
5. prompt 摘要（要求 Agent 只用 `mcp__legado__*` 工具，不读写本地文件、不执行 shell）：给出已替换基址的破碎书源 JSON；要求 `save_source` 建草案 → `debug_source(draftId, timeoutSec: 60)` → 失败时依据失败阶段/HTTP 日志修订后再次 `save_source`（同 URL 复用草案并递增 revision）并 `debug_source`，直至 `verified=true`（**不要求确认保存**）；最后一行输出 JSON。
6. 驱动侧通过真实 MCP（`list_drafts`/`get_draft`/`initialize`）检测草案 → 用与 App 面板同一命令 `AgentIntegrationController.confirmDraft` 确认 → 用书源解析器搜索/目录/正文验证 → 重建 `AppRuntime` 复验重启持久化。

### 尝试过程（如实记录）

| 次序 | 结果 | 原因 / 处理 |
| --- | --- | --- |
| 1 | 失败：`error: unknown option '--patch'` | 参数顺序错误：`--patch` 作为 launcher flag 必须位于 app flag（`--approval-policy`）之前；调整顺序后继续 |
| 2 | dsh 退出 0，Agent 调用了 `list_sources`/`list_drafts`/`get_http_logs` 并报告连通成功，但称 prompt 被截断（只收到第一段） | `Process.run` 把含换行的中文 prompt 作为命令行参数，在 Windows 上被截断；改为 `Process.start` + stdin（`-`）传入完整 prompt |
| 3 | **成功**（`dsh exit=0 elapsed=23s`） | 见下方证据 |

> 前两次失败均为驱动侧缺陷而非环境前置不满足；修复后第 3 次完成闭环。

## 3. 成功证据（第 3 次运行，2026-12-23）

### 3.1 dsh 侧

- 驱动日志：`site=http://127.0.0.1:58250`、`mcp=http://127.0.0.1:58251/mcp`、`token=<redacted>`、`patch gen exit=0`、`dsh exit=0 elapsed=23s`。
- dsh stdout 最后一行：

```json
{"draftId":"draft-1798005652690358-1","revision":2,"verified":true}
```

- dsh stderr（reasoning 摘要）：先 `save_source` 创建草案；再 `debug_source`；失败后通过 `get_http_logs`/`get_http_log` 查看目录页 HTML，发现目录章节类名为 `.chapter`（而非错误夹具中的 `.chapter-item`），修正 `ruleToc.chapterList` 为 `@css:.chapter@html`；以 revision 2 再次验证通过；未调用确认保存。
- MCP 客户端连通：驱动侧 `mcp session=ok`（`server/discover` → `initialize` → `tools/list` 正常，Agent 实际调用了 `mcp__legado__save_source` / `debug_source` / `get_http_logs` / `get_http_log`）。

### 3.2 草案验证（`get_draft`，经 MCP 读取）

| 字段 | 值 |
| --- | --- |
| 草案 id | `draft-1798005652690358-1` |
| bookSourceUrl | `http://127.0.0.1:58250` |
| name | `回环夹具源（初始版）` |
| operation | `upsert` |
| revision | **2** |
| status / verified | `verified` / `true` |
| `verifiedAgainstRevision` | `0`（`verified` 状态按 rev 2 验证通过） |
| `applied` / `lastError` / `errors` | `false` / `null` / `[]` |
| 修订点（候选书源 vs 破碎夹具） | `ruleToc.chapterList`: `@css:.chapter-item@html` → **`@css:.chapter@html`** |
| 验证阶段（4/4 ok） | `search`：搜索到 2 条结果，选用《我的修仙路》；`bookInfo`：详情解析成功《我的修仙路》；`toc`：目录解析成功共 2 章，首章《第一章 初见》；`content`：正文解析成功 190 字 |
| checkedAt | `2026-12-23T14:00:59.646204` |

### 3.3 确认、解析与重启复验

| 步骤 | 结果 |
| --- | --- |
| 控制器状态 | `draft.status=DraftStatus.verified revision=2 confirmEnabled=true` |
| `AgentIntegrationController.confirmDraft`（与 App 面板确认同一命令） | 成功：`error=null`，`msg=已保存书源 回环夹具源（初始版）` |
| 正式书源库 | 已保存：`name=回环夹具源（初始版）` |
| 解析验证（确认后，重启前） | `search=2`（首条《我的修仙路》）、`toc=2`、`contentLen=190` |
| 重启复验（停止服务、重建 `AppRuntime`） | `name=回环夹具源（初始版）`、`search=2`、`toc=2`、`contentLen=190` |
| 驱动最终结果行 | `L2_RESULT {"draftId":"draft-1798005652690358-1","revision":2,"status":"verified","dshExit":0,"elapsedSec":23,"searchResults":2,"tocChapters":2,"contentLen":190,"afterRestartContentLen":190}` |
| 测试执行结果 | `flutter test test/integration/l2_live_test.dart --reporter expanded` → `00:24 +1: All tests passed!`（临时驱动，已删除） |

`%TEMP%\legado-l2\` 下保留了本次运行的原始日志副本（`dsh-stdout.txt`、`dsh-stderr.txt`、`headless-dump.txt`、`legado.patch.yml`）；其中 patch 含真实令牌，**不得入库或外传**。

## 4. 结论与边界

- 结论：**L2 已验证（headless 自动化闭环）**。真实 dsh `0.3.0-rc.3` 通过真实 `ServiceHost` 的 MCP（真实随机 token + `X-Legado-Token` 鉴权、Host/Origin 校验）调用 `mcp__legado__*` 工具，完成"读取破碎书源 → 建草案 → 调试失败 → 查日志定位 → 修订 rev 2 → 验证通过 → 上游确认命令落库 → 搜索/目录/正文解析 → 重启持久化"的完整闭环。
- 与"桌面 GUI 面板操作"的差异：本自动化未启动 Windows 桌面 GUI，确认步骤调用的是面板同源控制器命令 `AgentIntegrationController.confirmDraft`；面板按钮本身的端到端点击验证由 `test/features/reader/agent_integration_panel_test.dart` 覆盖（全量 672 测试内），**桌面 GUI 人工流程建议按下节清单人工复验一次**。
- 本次 L2 目标站为本地回环夹具站点（非外网真实站点），用于可重复、离线的闭环验证；对接真实外网书源不在本次自动化范围。
- 不支持/已知限制（与 `docs/roadmap.md` 一致）：JS 规则为桩（`JsEvaluator`，`eval_js` 不支持）；Web API 1234 未实现；调试 WS `/rssSourceDebug` 为占位；`proxy`/`dnsIp` 不支持；MCP 无 SSE/Resources/notifications；本地服务仅回环监听。

## 5. GUI 人工确认清单（待人工，非阻塞）

> **适用时点说明**：本文件是 Wave 5 的历史验收记录，§1–§4 的 headless 自动化闭环结论保持原状。第 5 节最初写于 Wave 5 单开关界面时期；Wave 6/7 现行 UI 已改为「关闭 / 外接 dsh / 内嵌 dsh」三态选择器，下面步骤 2、4、7 已按现行操作补充修订，步骤 1、3、5、6 仍适用。

1. `cd apps\reader; flutter build windows --debug`，运行 `apps\reader\build\windows\x64\runner\Debug\legado_cross.exe`（现行也可在仓库根目录执行 `pwsh scripts/build.ps1 -Platform windows -Mode debug`）。
2. 书架 →「Agent 接入」：在「接入模式」三态选择器中选择**外接 dsh**（现行 UI 无单独总开关、无单独「打开 MCP 服务」开关；选中后本地 MCP 与调试 WS 启动，面板分别显示 MCP / 调试 WS 状态与令牌，状态分别判断；不存在 1234 Web 管理页），复制 MCP Token（面板显示，勿外传）。
3. 仓库根目录执行：`pwsh scripts/start-dsh-agent.ps1 -Token '<token>'`，按 dsh 输出打开会话 URL。
4. 对 dsh 说：修复该书源（粘贴 `apps/reader/test/fixtures/agent_loopback/source_broken.json`——以 `apps/reader` 为工作目录时的相对路径为 `test/fixtures/agent_loopback/source_broken.json`——并把基址换成可访问站点或本地回环夹具），要求先 `mcp__legado__debug_source` 验证、失败则修订再验证，成功后告知 draftId，不要保存。
5. 回到 App「Agent 接入」面板：确认该草案保存；随后搜索/加入书架/阅读验证。
6. 重启 App 复验书源与草案状态持久化。
7. 截图按现行归档规范保存到 `docs/evidence/wave-6/screenshots/windows/`（规范见 `docs/evidence/wave-6/screenshots/README.md`；原 Wave 5 占位目录 `docs/evidence/wave-5/screenshots/` 保持无截图，见该目录 README）。面板截图需能看到三态选择器与「外接 dsh」选中态且令牌脱敏。
