# Wave 7 / Android 内置 Node 零 native 裁剪 DSH 实证（临时探针，非产品验收）

- 日期：2026-12-24（CST）
- 性质：**临时探针实证，不是产品验收**。未运行产品阅读 App、未调用 Flutter 或设备、未访问外网或真实模型、未读取任何凭据、未修改产品代码或依赖锁、未提交。
- 目的：用产品 `android_node_compat.dart` 的 JS 原文（`androidNodeCompatModuleSource`）与 `android_sdk_profile.dart` 的禁用清单（`androidSdkDisabledEntryIds`）生成预加载适配与禁用 patch，单独挂一个真实 MCP patch，在**零 native（0 个 `.node`）** 裁剪安装上以实际 Node 参数顺序验证：`initialize`、MCP 工具调用、A→B→A 会话、`shutdown` 是否与探针自写兼容层等效；并测 `--version` 是否必须预加载。
- 独占临时探针目录（不在仓库内）：`%TEMP%\opencode\dsh-probe-20261224-a7f3`（下称 `$root`）

## 1. 环境与产物

| 项 | 值 |
|---|---|
| 宿主 | Windows x64；Node v24.24.0（`$root\node24\node-v24.24.0-win-x64\node.exe`，zip SHA256 匹配 SHASUMS256.txt） |
| 被测包 | 官方 npm `@deepseek-ai/dsh@0.3.0-rc.3`，`profile sdk-minimal`（非原生裁剪安装 `$root\nonative\install\node_modules`） |
| 入口 | `$root\nonative\install\node_modules\@deepseek-ai\dsh\lib\bin.js` |
| 产品 JS 原文提取 | `$root\probe\extract-product-compat.mjs` 从 dart 源 `r'''…'''` 逐字节提取 → `$root\product\android-node-compat.cjs`（1,242 B，SHA256 `1ff8bc17693923f99872f272151cdd720cbb248ae5f317e03956743be49f4091`） |
| 产品禁用 patch | `$root\product\android-sdk-compat.patch.yml`（按 `buildAndroidSdkCompatPatch()` 格式生成，16 项，SHA256 `69837da86007bf675cedcc0177ca2e4568b61aa47715e1ebbe1405cd415f4bc7`） |
| 独立 MCP patch | `$root\product\mcp-probe.patch.yml`（`- insert:` 官方 `@deepseek-ai/dsh-mcp-client`，`transport: streamable-http`，SHA256 `5a2e73a38da831f63acb2744294454c13bf529290ad804adc31ec43302ee27c5`） |
| 本地 stub | `$root\probe\stub-llm.mjs`（Anthropic Messages SSE）、`$root\probe\stub-mcp.mjs`（streamable-http `/mcp`，工具 `ping`→`pong`） |
| 探针 | `$root\probe\probe-sdk-nonative.mjs`（支持重复 `--patch-template`） |
| 证据输出 | `$root\evidence\product-compat\`（`summary.json`、`module-packages.json`、`patch.applied.0.yml`、`patch.applied.1.yml`、`llm-requests.ndjson`、`mcp-requests.ndjson`、`modules.ndjson`、`raw.ndjson`、`stderr.log` 空） |
| 隔离运行态 | `$root\isolated\dsh-home-product-compat\`（仅 `.anonymous-user-id` 37 B 与 `profiles\sdk-minimal\{cordis.yml, cordis.patch.yml, package.json, pnpm-workspace.yaml}`） |

## 2. 裁剪安装与必含 `sdk-minimal` 配置包

- 来源：第一轮全量 `npm ci --ignore-scripts --omit=dev`（lock 含 integrity 校验）的 86 个实际加载包，剔除 3 个 native 包（`node-addon-require-builtin`、`node-addon-native-custom-loader`、`node-addon-require-builtin-win32-x64-msvc`）= 83 包。
- **必含 `@deepseek-ai/dsh-sdk-minimal`**（bundle 配置包）：仅 11 文件 27,339 B（MIT），运行时**只读 `package.json` 与 `cordis.patch.yml`**，`lib/index.js` 未被 import（`module-packages.json` 中该包不在 resolve 列表）。首跑缺此包时实测报错 `dsh: skipping profile bundle "@deepseek-ai/dsh-sdk-minimal" … cannot resolve profile bundle`，随后 `initialize` 120 s 超时；补入整包后通过。Dart 安装裁剪必须包含它（至少 `package.json` + `cordis.patch.yml`）。
- 裁剪后：`nonative\install\node_modules` = 84 个包目录、41,815,138 B（约 39.9 MiB）、递归扫描 **0 个 `.node`**；实际加载 83 包 / 330 文件；非 `node_modules` 被 resolve 的文件只有产品兼容文件 `$root\product\android-node-compat.cjs`。
- 许可口径同第一轮 86 已加载包：MIT 79 / ISC 5 / Apache-2.0 1 / BSD-3-Clause 1；唯一 LGPL 的 `@img/sharp-win32-x64` 未加载。未做逐包剔除验证，83 加载包 + `dsh-sdk-minimal` 为实测上界。

## 3. 与产品代码的一致性

- 禁用清单：从 `android_sdk_profile.dart` 解析出 16 个 id，与探针 patch 的 disabled 清单逐项一致：`sessions`、`session-checkpoint-policy`、`pty`、`terminal-bash`、`terminal-pwsh`、`persistent-bash`、`persistent-pwsh`、`tool-fs`、`sandbox`、`sandbox-policy`、`subprocess`、`jobs`、`attachment-local`、`session-log-deepseek`、`plugin-package-inventory-deepseek`、`working-directory-context`；生成文本与 `buildAndroidSdkCompatPatch()`（两行注释 + `- id: …` / `  disabled: true`）格式一致。
- 产品 JS 原文：`androidNodeCompatModuleSource`（`node --expose-internals --require <file> <entry>`；`registerHooks({resolve})` 仅将精确包名 `node-addon-require-builtin` 解析到自身；`requireBuiltin(id)` 白名单 5 个 internal 模块，`nativeRequire(id)`）。与探针自写兼容层的差异：产品 JS **不拦截 `process.dlopen`、不写日志、不导出 `isAllowedInternalId` / `getBindingInfo`**。实测 dsh-app-boot 只调用 `requireBuiltin`（未调用另外两个导出），运行中 `nodeFileUrls: []`、0 个 `.node` 被 resolve，`dlopen` 未被触发（产品 JS 无 dlopen 拦截，本路径不依赖它）。
- 参数顺序（实测 argv）：`<node24> --expose-internals --require $root\product\android-node-compat.cjs <entry> --profile sdk-minimal --patch <product patch> --patch <mcp patch>`。`--patch` 可重复（`dsh\lib\bin-W6I3O0EG.js:26-27`），产品禁用 patch 与独立 MCP patch 分属两个文件，顺序：产品 patch 在前、MCP patch 在后。

## 4. 实测结果（Node v24.24.0，产品兼容层 + 产品 patch + 独立 MCP patch）

| 指标 | 结果 | 与探针自写逻辑（`$root\evidence\nonative-aba`）对比 |
|---|---|---|
| exit | code 0，自然退出（`exitedOnItsOwn: true`） | 一致 |
| stderr | 0 字节 | 一致 |
| 步骤 | initialize ok 5294 ms；query/wait A 50/160 ms；B 7/29 ms；A2 5/10 ms；shutdown ok 3 ms（8 步全 ok） | 一致（全 ok） |
| 通知 | 42 `session.event` + 6 `session.status`（A 25 条 / B 17 条） | 一致（42/6、25/17） |
| tool/call | A `mcp__probe__ping` / `toolu_probe_1`；B `toolu_probe_3` | 一致 |
| tool/result | 均 `[{"type":"text","text":"pong"}]`，isError false | 一致 |
| LLM 请求 | 5 次：1 tool_use(1 msg) → 2 text(3) → 3 tool_use(1) → 4 text(3) → 5 text(5，含 A 历史) | 一致（1/3/1/3/5） |
| 每次请求 tools | 4 个：`list_mcp_resource_templates`、`list_mcp_resources`、`mcp__probe__ping`、`read_mcp_resource` | 一致 |
| MCP RPC | 6 条：`server/discover → initialize → notifications/initialized → GET → tools/list → tools/call(ping) ×2` | 一致 |
| 加载模块 | 83 包 / 330 文件；`nodeFileUrls: []`；非 node_modules 仅产品 compat 文件 | 一致（探针版仅 compat\builtin-shim.cjs） |

## 5. `--version` 是否必须预加载（Node v24.24.0）

| 用例 | 结果 |
|---|---|
| `--expose-internals --require <产品 compat> <entry> --version` | exit 0，`0.3.0-rc.3` |
| `<entry> --version`（无预加载、无 `--expose-internals`） | exit 0，`0.3.0-rc.3` |
| `--require <产品 compat> <entry> --version`（无 `--expose-internals`） | exit 0，`0.3.0-rc.3` |
| `--expose-internals --require <产品 compat> <entry> --profile sdk-minimal --version` | exit 0，`0.3.0-rc.3` |

结论：`--version` 由 commander 在加载 dsh-app-boot 之前输出并退出，**不需要预加载，也不需要 `--expose-internals`**；预加载兼容层仅在实际启动 profile（如 `--profile sdk-minimal` 运行）时必需。

## 6. 限制与未验证项

- 仅在 Windows x64 的 Node v24.24.0 上实证；未在真实 Android / ARM64 设备或内置 Node 上运行，未调用 Flutter 或设备。
- 产品 JS 不导出 `isAllowedInternalId` / `getBindingInfo`、不拦截 `process.dlopen`：当前 dsh 0.3.0-rc.3 只调用 `requireBuiltin` 且未触发 dlopen；若上游版本改为调用这两个导出或运行期需要 native，将失败（需同步产品适配层）。
- 依赖 Node 支持 `--expose-internals` 与 `module.registerHooks`（≥22.15 / ≥23.5）；internal 模块路径为 Node 内部 API，升级可能变化。
- 未做逐包最小集剔除；MCP patch 为本次独立测试补丁（产品 patch 不含 MCP insert），`sessions`/`session-checkpoint-policy` 禁用后会话历史仅存内存。
- 首跑失败（缺 `@deepseek-ai/dsh-sdk-minimal`）的可操作修复：把该包（整包 27 KB，或至少 `package.json` + `cordis.patch.yml`）随安装一起放入 `node_modules\@deepseek-ai\dsh-sdk-minimal`。

## 7. 复现

```powershell
$root = "$env:TEMP\opencode\dsh-probe-20261224-a7f3"
node "$root\probe\extract-product-compat.mjs"   # 从仓库 dart 源重新提取产品 JS 与禁用 patch
node "$root\probe\probe-sdk-nonative.mjs" `
  --entry "$root\nonative\install\node_modules\@deepseek-ai\dsh\lib\bin.js" `
  --out "$root\evidence\product-compat" --home "$root\isolated\dsh-home-product-compat" --cwd "$root\work" `
  --node "$root\node24\node-v24.24.0-win-x64\node.exe" --compat "$root\product\android-node-compat.cjs" `
  --patch-template "$root\product\android-sdk-compat.patch.yml" `
  --patch-template "$root\product\mcp-probe.patch.yml" --sessions A,B,A --timeout 120000
```

关联证据：`$root\evidence\nonative-REPORT.md`（零 native 总体报告）、`$root\evidence\REPORT.md`（原生版 86 包）、`docs/evidence/wave-7/android-node-smoke.md`（Android 内置 Node `--expose-internals` / `--require` 事实）。
