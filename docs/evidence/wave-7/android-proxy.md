# Wave 7 / Android 裁剪安装 + 代理配置：`undici` 懒加载失败与补入实证（临时探针，非产品验收）

- 日期：2026-12-24（CST）
- 性质：**临时探针实证，不是产品验收**。未运行产品 App、未调用 Flutter 或设备、未访问外网、未调用真实模型或远程代理、未读取任何真实配置或用户凭据、未修改产品代码/依赖锁/下载目录布局、未提交。
- 运行环境：**本机 Windows x64 上的 Node v24.24.0**（`%TEMP%\opencode\dsh-probe-20261224-a7f3\node24\node-v24.24.0-win-x64\node.exe`，zip SHA256 匹配 SHASUMS256.txt），**不是 Android 设备 / 内置 Node**；产品环境与 `docs/evidence/wave-7/android-node-trimmed.md` 相同（同 Node 二进制、同 83+1 包干净副本、同产品 compat JS 原文、同 16 项产品禁用 patch、同独立 MCP patch）。
- 独占临时探针目录（不在仓库内）：`%TEMP%\opencode\dsh-proxy-verify-20261224`（下称 `$T`）；文中 `<LAN_IP>` 为测试机非回环网卡地址的示例化占位（测试时为测试机局域网私有 IPv4），`<llmPort>`/`<mcpPort>` 为一次性回环端口。
- 目的：验证报告所称「83 依赖 sdk-minimal 未包含 `undici`，配置模型代理时 `dsh-http-proxy` 懒加载它使启动完全失败」；确认懒加载代码位置与是否已被产品 patch 禁用；验证仅补入与官方依赖锁一致的 `undici@8.12.4` 后，代理配置下能否 `initialize` 并把模型请求真正经回环代理 stub 发到本地模型 stub，且 MCP 仍走回环直连；并对照代理不可达时是否无静默直连。

## 1. 环境与产物

| 项 | 值 |
|---|---|
| 被测副本 A（失败证据） | `$T\clean\install`：83 包 + `@deepseek-ai/dsh-sdk-minimal` = **84 包**，无 `undici`（与 `android-node-trimmed.md` 的 `nonative\install` 同一裁剪闭包，属补入 `undici` 前的历史口径） |
| 被测副本 B（仅多一个包） | `$T\plus-undici\install`：由 `clean\install` 整目录复制后，仅加入 `node_modules\undici` = **85 包**；`clean` 保持不动 |
| 补入的 `undici` | 官方 npm `undici@8.12.4`（218 文件 / 2,185,656 B，无 dependencies），取自预备官方安装 `%TEMP%\opencode\dsh-probe-20261224-a7f3\install\node_modules\undici`；其 `package.json` 版本 `8.12.4`、`license: MIT`、`engines.node >=22.19.0` |
| 入口 | `$T\<副本>\install\node_modules\@deepseek-ai\dsh\lib\bin.js` |
| 产品 compat | `$T\product\android-node-compat.cjs`（产品 `androidNodeCompatModuleSource` 原文，SHA256 `1ff8bc17693923f99872f272151cdd720cbb248ae5f317e03956743be49f4091`） |
| 产品禁用 patch | `$T\product\android-sdk-compat.patch.yml`（16 项 `disabled: true`，SHA256 `69837da86007bf675cedcc0177ca2e4568b61aa47715e1ebbe1405cd415f4bc7`） |
| 独立 MCP patch | `$T\product\mcp-probe.patch.yml`（`- insert:` `@deepseek-ai/dsh-mcp-client`，`transport: streamable-http`，`url: {{MCP_URL}}`） |
| 本地 stub | `$T\probe\stub-llm.mjs`（Anthropic Messages SSE，仅 127.0.0.1）、`$T\probe\stub-mcp.mjs`（streamable-http `/mcp`，`ping`→`pong`，仅 127.0.0.1）、`$T\probe\proxy-relay-stub.mjs`（仅 127.0.0.1 的代理 stub，只把白名单目标的 absolute-form 请求转给本地 LLM stub，其它目标与 CONNECT 一律 502，无任何外转发） |
| 探针 | `$T\probe\probe-plus-undici.mjs`（支持 `--mode proxy|direct|proxy-refused`、`--mcp-patch-template`、`--model-host`、`--no-observe` 等）；模块观察 `$T\probe\observe-modules.mjs`（`NODE_OPTIONS=--import`，仅记录 resolve） |
| 证据输出 | `$T\runs\plus-undici-proxy\`、`$T\runs\plus-undici-direct\`、`$T\runs\plus-undici-proxy-refused\`（各含 `summary.json`、`raw.ndjson`、`stderr.log`、`modules.ndjson`、`llm-requests.ndjson`、`mcp-requests.ndjson`、`proxy-requests.ndjson`、`patch.applied.*.yml`）；此前失败证据 `$T\runs\with-proxy\out\` 与健康对照 `$T\runs\direct\out\` |
| 隔离运行态 | `$T\isolated\home-*\`（一次性临时 `DSH_HOME`）；环境变量清空所有 `DEEPSEEK*/DSH_*/NODE_OPTIONS/NODE_PATH/HTTP(S)_PROXY/ALL_PROXY/NO_PROXY` 后仅注入探针值；`DSH_TELEMETRY_MODE=DISABLED`、`DSH_TELEMETRY_DISABLED=1`、`DEEPSEEK_API_KEY=probe-local-dummy-key`（假 key）；无 `NODE_PATH`、无上级 `node_modules` |

### 1.1 与主树最终锁的一致性（离线核对）

- 主树 `apps/reader/assets/dsh/android-dsh-lock.json` 实际状态（2026-12-24 核对）：`schemaVersion 1`、`nodeVersion 24.24.0`、基线主包 `0.3.0-rc.3`；`packages` **84 条**（含 `@deepseek-ai/dsh-sdk-minimal`、`@deepseek-ai/dsh-http-proxy`、`undici`；加主包 `@deepseek-ai/dsh` 共 **85 包**），顶层 `dependencies` 98 项、`optionalDependencies` 为空。
- 主树锁 `undici` 条目：`path: node_modules/undici`、`name: undici`、`version: 8.12.4`、`uri: https://registry.npmjs.org/undici/-/undici-8.12.4.tgz`、`integrity: sha512-8Mx+uNKKER2bA4AdtedkqRbwUCIJFr2nJckXRe5yrDqzePqwLP7VNcctN8/XdmDSbF7mS+jJKIszlL+vbam1VA==`、`dependencies`/`optionalDependencies`/`peerDependencies` 均为 `{}`。
- 本次补入包所出自的预备官方安装 `package-lock.json` 中 `node_modules/undici` 条目与主树锁的 `version`、`resolved`（= `uri`）、`integrity` **逐字一致**（脚本比对三项均相等）；即实测所用 `undici@8.12.4` 与最终 pin、registry、integrity 一致。本次未对已解包文件另做 tarball 级完整性复算，核对依据为预备安装的官方 lock 条目与解包后的 `package.json` 版本。
- 因此：主树最终锁与安装闭包**已包含** `undici@8.12.4`；本文 83+1（84 包）副本仅用于复现补入前的失败，85 包副本与最终锁口径一致。

## 2. 懒加载代码位置与产品 patch 是否禁用

- 调用点：`@deepseek-ai/dsh\lib\profile-boot-CNviJeja.js:7` 静态 import `@deepseek-ai/dsh-http-proxy` 的 `installProxyFromEnvironment`；`:269` 在 `composeProfile` **之前**无条件 `const disposeProxy = await installProxyFromEnvironment(options.environment, …)`。
- 策略判定：`@deepseek-ai/dsh-http-proxy\lib\index.js:243-264` `resolveProxyPolicy(env)`：`HTTP_PROXY`/`HTTPS_PROXY` 非空 → `source: "env"`（另有 `all_proxy` 等）。
- 实际懒加载点：`@deepseek-ai/dsh-http-proxy\lib\index.js:433-474` `installGlobalProxy`：`source` 非 `none` 时 `:460` `const { getGlobalDispatcher, setGlobalDispatcher } = await import("undici")`；同文件 `:398` `createPolicyDispatcher` 也有 `const { Agent, Pool, ProxyAgent } = await import("undici")`（`:445`、`:558` 同）。无代理且无历史策略时提前 return，不会 import。
- 产品 patch 16 项只按插件 `id` 设置 `disabled: true`；`dsh-http-proxy` **不是插件**，且 `installProxyFromEnvironment` 在 `composeProfile` 装载插件之前执行 → **现有产品 patch 未禁用、也无法禁用它**。
- 首次失败证据（`$T\runs\with-proxy\out\summary.json`，`clean` 无 `undici`、`HTTP_PROXY=HTTPS_PROXY=http://127.0.0.1:59244`）：`exit code 1`，`steps: failure child exited before initialize response (code=1)`，stderr 1230 B，含 `Error [ERR_MODULE_NOT_FOUND]: Cannot find package 'undici' imported from …\clean\install\node_modules\@deepseek-ai\dsh-http-proxy\lib\index.js`；LLM 请求 0、代理请求 0、`initialize` 无响应。健康对照（`$T\runs\direct\out\summary.json`，无代理 env）：`exit 0`，`initialize` 3564 ms、query 23 ms、wait 91 ms、shutdown 4 ms，LLM 请求 1，stderr 0 B，`undici` 未 resolve。（注：旧对照的模型 base 为 `127.0.0.1`，仅作健康对照，不用于证明代理路径。）

## 3. 避免假阳性的方法要点

- **模型端点不用回环地址**：`dsh-http-proxy\lib\index.js:275-280` `proxyForUrl(policy, url)` 对 `isLoopbackHost(url.hostname)`（`:200-207`：`localhost`、`*.localhost`、`::1`、`::`、`0.0.0.0`、`::ffff:127.*`、整个 `127.0.0.0/8`）**一律返回 `undefined` 直连**，与 `NO_PROXY` 无关。若模型 stub 放在 `127.0.0.1`，测「代理生效」必为假阳性。本次模型 URL 用本机非回环网卡地址 `http://<LAN_IP>:<llmPort>`（实测本机直连可打到本机 stub），因此既能验证请求确实走了代理，也能在代理拒绝时识别「静默直连」。
- **不设置 `NO_PROXY`**（三次运行均为 `NO_PROXY=null`，探针清空后不再注入）：MCP 的 `http://127.0.0.1:<mcpPort>/mcp` 仍直连，只能来自 `dsh-http-proxy` 内置 loopback 规则（`:150-154` `withLoopback` 合并 `LOOPBACK_NO_PROXY`，`:19-24`）。
- **代理 stub 只回环、只白名单转发**：`proxy-relay-stub.mjs` 监听 `127.0.0.1`，仅当 absolute-form 请求目标为 `http://<LAN_IP>:<llmPort>` 时转发到 `127.0.0.1:<llmPort>`（本地 LLM stub）；其它主机/端口、CONNECT、非 absolute 请求一律记录并 502，**无任何外部转发**。
- 副本隔离：`plus-undici` 由 `clean` 复制后只加 `undici` 一个目录；无 `NODE_PATH`、无上级 `node_modules`、无系统代理 env 泄漏。

## 4. 实测结果（Node v24.24.0；产品 compat + 16 项产品 patch + 独立 MCP patch；`sdk-minimal`）

| 指标 | A. 代理生效 `runs\plus-undici-proxy` | B. 无代理健康对照 `runs\plus-undici-direct` | C. 代理拒绝 `runs\plus-undici-proxy-refused` |
|---|---|---|---|
| 副本 | `plus-undici`（85 包，+undici 8.12.4） | `plus-undici`（85 包） | `plus-undici`（85 包） |
| 代理环境 | `HTTP_PROXY=HTTPS_PROXY=http://127.0.0.1:60860`，`NO_PROXY=null` | 均无（`NO_PROXY=null`） | `HTTP_PROXY=HTTPS_PROXY=http://127.0.0.1:59847`（已关闭的回环端口），`NO_PROXY=null` |
| 模型 URL | `http://<LAN_IP>:60858` | `http://127.0.0.1:<llmPort>` | `http://<LAN_IP>:<llmPort>`（本机直连可达） |
| MCP URL | `http://127.0.0.1:<mcpPort>/mcp` | 同左 | 同左 |
| exit | 0，自然退出 | 0，自然退出 | 0，自然退出 |
| stderr | 0 字节 | 0 字节 | 0 字节 |
| initialize | ok 15626 ms | ok 1292 ms | ok 1375 ms |
| query / wait / shutdown | ok 55 / 131 / 3 ms | ok 21 / 71 / 3 ms | ok 19 / 14953 / 2 ms |
| LLM stub 请求 | **2 次**（1 `tool_use` 1 msg；2 `text` 3 msg，含 tool_result） | **2 次**（同左，直连） | **0 次** |
| 代理 stub 收到 | **2 条** `POST http://<LAN_IP>:60858/v1/messages`（均 `relayed`，absolute-form） | 未启动（0） | 未启动（0） |
| 代理是否见到 MCP 目标 | **否**（`proxySawMcpTarget=false`） | — | — |
| MCP RPC | 5 条：`server/discover → initialize → notifications/initialized → tools/list → tools/call(ping)`，`tools/call` 1 次 | 5 条，`tools/call` 1 次 | 4 条（到 `tools/list`），`tools/call` 0（无模型回合） |
| 模型错误/重试 | 无 | 无 | `assistant/attempt` finish error `{message:"DeepSeek Messages transport failed", code:"TRANSPORT"}` ×6 次，`llm/retry` ×5（delay 542/925/1982/3889/7535 ms），`turn/end` error `TRANSPORT` |
| 解析模块 | 84 包 / 440 文件；`undici` 被 resolve（110 文件）；`nodeFileUrls: []`；非 node_modules 仅产品 compat | **83 包**；`undici` **未 resolve**；`nodeFileUrls: []` | `undici` 被 resolve；`nodeFileUrls: []` |
| 运行时间（UTC） | 2026-12-23T17:34:36Z | 2026-12-23T17:35:02Z | 2026-12-23T17:35:44Z |

结论：

1. **问题成立（针对补入前的 83+1 闭包）**：裁剪闭包缺 `undici` 时，只要 `HTTP_PROXY`/`HTTPS_PROXY` 非空，`dsh-http-proxy` 在 `initialize` 前懒加载 `undici` 即 `ERR_MODULE_NOT_FOUND` 退出（进程 code 1）；该懒加载不受现有 16 项产品 patch 影响（非插件、早于插件装载）。
2. **仅补 `undici@8.12.4` 一个包即恢复**：代理配置下 `initialize`/`query`/`wait`/`shutdown` 正常；模型请求**确实经代理 stub**（absolute-form `POST http://<LAN_IP>:60858/v1/messages`，由代理 stub 转发给本地 LLM stub，LLM stub 收到 2 次请求）；MCP 仍走回环直连（MCP 5 条 RPC，代理 stub 未见任何 `127.0.0.1:<mcpPort>` 目标）。
3. **无代理时不加载 `undici`**：对照 B 中 `undici` 未 resolve（仍 83 包），说明它只在代理策略生效时懒加载，因此 `clean` 副本在无代理下健康（与 `runs\direct\out` 一致）。
4. **代理不可达时无静默直连**：对照 C 中模型主机 `<LAN_IP>` 本机可直连，但代理端口关闭后 LLM stub 收到 **0** 次请求，dsh 以 `TRANSPORT` 错误重试 5 次后结束回合，未回退直连。

## 5. 解决办法及其与现有下载目录布局、锁的关系

- 现有 16 项产品 patch 无法禁用该懒加载（见第 2 节）；且禁用代理会让用户配置的代理失效，不建议。
- **现状（主树已落盘）**：主树锁 `apps/reader/assets/dsh/android-dsh-lock.json` 已把 `undici@8.12.4` 作为唯一新增包纳入闭包（`packages` 84 条 + 主包 = 85 包；MIT，218 文件 / 约 2.1 MiB，无传递依赖、无 native、无安装脚本），下载布局仍是原有 `node_modules/<name>` 平铺（无新增目录层级或布局变更），完整性仍按 lock 的 `integrity`/SRI 与目录树校验。本实证证明仅此一个包即可修复；rc.4 的 `dsh-http-proxy`（0.3.0-rc.4）元数据仍 pin 同一版本 `undici 8.12.4`，升级 rc.4 不改变该依赖。
- **若遇到补入前的旧 83+1 闭包（例如旧安装目录或旧副本）**：低风险且不改目录布局与锁的可选缓解，是产品侧在启动前检测代理 env（`HTTP_PROXY`/`HTTPS_PROXY`/`ALL_PROXY`）非空且闭包缺 `undici` 时，给出明确错误提示并拒绝启动（不静默直连、不无提示请求模型、不恢复代理）。该缓解**本次未实现、仅为建议**；它只把「进程崩溃 + 难以理解的 `ERR_MODULE_NOT_FOUND`」变为可诊断提示，不恢复代理功能；按现行锁重新准备运行时（含 `undici`）后代理路径正常（见第 4 节 A 组）。

## 6. 限制、范围差异与未验证项

- **平台范围差异**：仅在本机 Windows x64 上以官方 Node v24.24.0 二进制实证；**不是 Android 设备，也不是 APK 内置的 nodejs-mobile 内置 Node**。未调用 Flutter、未操作设备、未运行产品 App；Android 端的启动参数/环境变量注入方式（App 传给子进程的 env 集合）与 Node 构建差异未在此验证。
- **`NO_PROXY` 实际环境差异**：三次运行均在清空后保持 `NO_PROXY=null`，以证明 MCP 回环直连来自 dsh 内置 loopback 规则；产品/Android 实际环境可能由系统或宿主设置 `NO_PROXY`（或系统代理），本次未在带 `NO_PROXY` 的环境实测。若实际环境设置了 `NO_PROXY`，模型请求可能按该变量被跳过代理——本次结论仅覆盖 `NO_PROXY` 未设置的情形。
- **传输形态差异**：本次模型端点是 `http://` 的本机非回环网卡地址，代理 stub 收到的是 absolute-form 请求；真实模型端点是 `https://` 域名，dsh-http-proxy 对 https 目标走 CONNECT 隧道（`shouldProxyTunnel`，`ProxyAgent` 未设 `proxyTunnel`），本次代理 stub 对 CONNECT 一律 502、**未覆盖 HTTPS/CONNECT 路径**，也未验证 TLS 隧道下的行为。
- **rc.4 未单独实测**：离线仅有 rc.4 元数据（`%TEMP%\opencode\dsh-rc4-meta-20261224-b4d1`，其中 `at_deepseek-ai__dsh-http-proxy.json` 为 0.3.0-rc.4、依赖 `undici 8.12.4`，且 rc.3→rc.4 依赖图差异为 0），无 rc.4 包体可离线启动；「代理断开/拒绝时无静默直连」对照已由 C 组在 rc.3 上覆盖，rc.4 运行期行为未实测。
- 探针在临时目录新增了 `proxy-relay-stub.mjs`、`probe-plus-undici.mjs`、`product\mcp-probe.patch.yml`、`plus-undici\` 副本；仓库仅新增本证据文件，未改产品代码/锁/其它文件，未提交。
- 假 key、假模型、一次性临时 `DSH_HOME`、遥测禁用；模型主机使用本机网卡地址 `<LAN_IP>`（仅本机 stub），代理 stub 仅 127.0.0.1 且仅白名单转发到本地 LLM stub，无外部网络请求。

## 7. 复现

```powershell
$T = "$env:TEMP\opencode\dsh-proxy-verify-20261224"
$node24 = "$env:TEMP\opencode\dsh-probe-20261224-a7f3\node24\node-v24.24.0-win-x64\node.exe"
$LAN_IP = '<测试机非回环网卡地址>'   # 示例化占位；须为本机可直连的非回环 IPv4
$entry = "$T\plus-undici\install\node_modules\@deepseek-ai\dsh\lib\bin.js"
# A. 代理生效（HTTP(S)_PROXY 指向回环代理 stub，NO_PROXY 不设置）
& $node24 "$T\probe\probe-plus-undici.mjs" --mode proxy --entry $entry `
  --out "$T\runs\plus-undici-proxy" --home "$T\isolated\home-proxy-plus" --cwd "$T\work" `
  --node $node24 --compat "$T\product\android-node-compat.cjs" `
  --patch-template "$T\product\android-sdk-compat.patch.yml" --mcp-patch-template "$T\product\mcp-probe.patch.yml" `
  --model-host $LAN_IP --timeout 90000
# B. 无代理健康对照
& $node24 "$T\probe\probe-plus-undici.mjs" --mode direct --entry $entry `
  --out "$T\runs\plus-undici-direct" --home "$T\isolated\home-direct-plus" --cwd "$T\work" `
  --node $node24 --compat "$T\product\android-node-compat.cjs" `
  --patch-template "$T\product\android-sdk-compat.patch.yml" --mcp-patch-template "$T\product\mcp-probe.patch.yml" --timeout 90000
# C. 代理拒绝（指向已关闭回环端口）
& $node24 "$T\probe\probe-plus-undici.mjs" --mode proxy-refused --entry $entry `
  --out "$T\runs\plus-undici-proxy-refused" --home "$T\isolated\home-refused-plus" --cwd "$T\work" `
  --node $node24 --compat "$T\product\android-node-compat.cjs" `
  --patch-template "$T\product\android-sdk-compat.patch.yml" --mcp-patch-template "$T\product\mcp-probe.patch.yml" `
  --model-host $LAN_IP --timeout 30000
```

关联证据：`$T\runs\with-proxy\out\summary.json`（缺 undici 失败原始证据）、`$T\runs\direct\out\summary.json`（旧健康对照）、`apps/reader/assets/dsh/android-dsh-lock.json`（最终主树锁，含 `undici@8.12.4`）、`docs/evidence/wave-7/android-node-trimmed.md`（83+1 裁剪闭包与产品环境）。

## 8. 追加：HTTPS 模型 + CONNECT 本机模拟（2026-12-24）

- 环境：同一 `$T`、同一本机 Windows x64 Node v24.24.0（**非 Android 设备 / 内置 Node**）、同一 85 包 rc.3 副本（`plus-undici`，84 依赖 + 主包）、产品 compat 原文 + 16 项产品 patch + 独立 MCP patch（`sdk-minimal`），未改工程代码/锁。
- 代理 env 贴近产品：`HTTP_PROXY=HTTPS_PROXY=http://127.0.0.1:<proxyPort>`，`NO_PROXY=127.0.0.1,localhost,[::1]`；`NODE_TLS_REJECT_UNAUTHORIZED` 未设置（`null`，TLS 校验保持开启）。
- 一次性测试证书：临时目录 `$T\https\` 内自建测试 CA 与叶子证书（SAN `DNS:model.probe.test`，`.test` 保留域名，本机不可解析），仅通过子进程 env `NODE_EXTRA_CA_CERTS` 注入（进程级信任）；未导入/修改系统证书库或真实凭据，证书内容不写入文档。
- 信任预检（同 Node 二进制，`tls.connect` 到本地 TLS stub，默认校验）：不带该测试 CA → `SELF_SIGNED_CERT_IN_CHAIN`（失败）；带 `NODE_EXTRA_CA_CERTS` → 成功（`TLSv1.3`、`authorized=true`）。证明未关闭 TLS 校验，信任仅来自本次一次性测试 CA。
- 本地服务：`proxy-connect-stub.mjs` 仅监听 127.0.0.1，仅允许 `CONNECT model.probe.test:<llmPort>` 隧道到 `127.0.0.1:<llmPort>` 的本地 HTTPS 假模型 stub（`stub-llm-tls.mjs`，Anthropic Messages SSE），其它 CONNECT 与普通代理请求一律 502，不解析目标域名、无外转发；MCP stub 仍为回环 `http://127.0.0.1:<mcpPort>/mcp`。
- 结果（`$T\runs\https-connect\summary.json`）：`exit 0` 自然退出，stderr 0 字节；`initialize` ok 2005 ms、query 32 ms、wait 108 ms、shutdown 4 ms；**代理 stub 收到 1 条 `CONNECT model.probe.test:<llmPort>`**，`outcome: tunneled`（`bytesUp 6365 / bytesDown 5842`），普通代理请求 0；**HTTPS 假模型 stub 收到 2 次 `POST /v1/messages`**（`host: model.probe.test:<llmPort>`，`tls: true`，`TLSv1.3`，`servername: model.probe.test`；第 1 次 `tool_use` 含 `mcp__probe__ping`，第 2 次含 `tool_result` → `text`）；MCP 5 条 RPC（`server/discover → initialize → notifications/initialized → tools/list → tools/call(ping)`，`tools/call` 1 次），`proxySawMcpTarget=false`；`undici` 被 resolve（84 包，110 文件），`nodeFileUrls: []`。TLS stub 另记 1 条 `ECONNRESET`（`requestsServedSoFar: 0`），来自预检 `tls.connect` 结束连接，非模型请求。
- 与 Android 系统 CA 的差别：本次是本机 Node 用 `NODE_EXTRA_CA_CERTS` 进程级信任一次性测试 CA；Android 产品走系统 CA 存储校验真实证书链，App 不内置测试 CA。本次**未验证**：真实 HTTPS 域名与证书链、代理 CONNECT 到真实域名/443、代理认证、Android 内置 Node 的 TLS/SNI 行为及系统代理/`NO_PROXY` 注入差异；全程无任何对外模型或第三方代理请求，全部为本机回环 stub。
