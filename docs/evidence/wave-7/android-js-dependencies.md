# Android DSH 纯 JS 依赖锁（Wave 7）

日期：2026-12-24
范围：`apps/reader/assets/dsh/android-dsh-lock.json`、`scripts/dsh/android_js/**`、本文件。
依据：官方 npm `@deepseek-ai/dsh@0.3.0-rc.3`（兼容校验 `0.3.0-rc.4`）+ nodejs-mobile `24.24.0`；只读 Windows SDK 探针 `%TEMP%\opencode\dsh-probe-20261224-a7f3`（`evidence/REPORT.md`、`evidence/mcp-query/module-packages.json`、`evidence/mcp-query/modules.ndjson`、`probe/sdk-minimal-android.patch.yml`），以及独立 nonative 验证集（`evidence/nonative-REPORT.md`、`nonative/install/node_modules`）。

## 1. 结论与产物

- 真实锁资产已落盘：`apps/reader/assets/dsh/android-dsh-lock.json`（63,991 B）。
- 锁文件 SHA-256：`1dc8f7e5cbdacd814271de91c1c0469d8942959fccd77809d5be820e6236c6dc`。
- 闭包签名（`sha256("path\tname\tversion\turi\tintegrity\n")`，按 path 排序）：`178ac072e6b210ee3d1c91e98afe2fba7e948d57fb5a7a4c468ee58d09c3e270`。
- `packages` 共 **84** 项：nonative 验证集 83 个非根包 + 按真实设备复现证据显式纳入的 `undici@8.12.4`（`dsh-http-proxy` 在代理非空时、compose 之前 `import('undici')`，此前 83 包会在 `initialize` 前 `exit=1`）；`dependencies` 完整保留官方根声明 **98** 项；`optionalDependencies` 为 `{}`。每条 `packages[]` 另含官方声明的 `dependencies` / `optionalDependencies` / `peerDependencies` 三张排序表（无则 `{}`），供 rc.4 升级器核对 `new dependency`。
- 三张每包声明表统计（均覆盖 84/84 项）：
  - `dependencies`：48 项非空，179 条声明，10,315 B，sha256 `7029f494c75f703fd837a3bb79923b94c6a9063a30abdb407f570a8d5511e610`。
  - `optionalDependencies`：0 项非空，0 条声明，3,630 B，sha256 `76d0e8b9fbaa49e985ac13e5738e97629571b82c7e922c384f2e96b84f467136`。
  - `peerDependencies`：60 项非空，239 条声明，13,025 B，sha256 `b68c0dff9212aa6a6ff1295c02956163b01fc0cbd42678c2b14478bf0933f253`。
- 生成工具：`scripts/dsh/android_js/closure.mjs`（白名单/排除元数据）、`generate.mjs`（生成/校验/归档扫描/与 nonative 验证集对照）、`verify.mjs`（只读校验）。
- 仓库内未复制任何 dsh 源码、AGPL/GPL/LGPL 实现、native 文件或归档；只有元数据与原创生成工具。
- 未运行 npm 宿主安装脚本；未修改 `pubspec`、探针目录、官方包或适配器代码。

## 2. 实际 schema

顶层键严格为：`schemaVersion`、`nodeVersion`、`baseline`、`entry`、`dependencies`、`optionalDependencies`、`packages`。`packages[]` 每项为：`path`、`name`、`version`、`uri`、`integrity`、`dependencies`、`optionalDependencies`、`peerDependencies`（后三张表恒存在，保持官方声明值且按包名排序，无声明时为 `{}`）。

```json
{
  "schemaVersion": 1,
  "nodeVersion": "24.24.0",
  "baseline": {
    "version": "0.3.0-rc.3",
    "integrity": "sha512-ASBp5S7iLwPiXq4F2ieQm7dxuXJllid2BcKgxkI2kkOUBIZBXbXblhIBP44Oes+Uq/j5189J6/nIPgcXTNPxUA==",
    "unpackedBytes": 10885572
  },
  "entry": "lib/bin.js",
  "dependencies": { "@deepseek-ai/cordis": "~4.2.1", "...": "98 项，键排序" },
  "optionalDependencies": {},
  "packages": [
    {
      "path": "node_modules/foo",
      "name": "foo",
      "version": "1.2.3",
      "uri": "https://registry.npmjs.org/foo/-/foo-1.2.3.tgz",
      "integrity": "sha512-...",
      "dependencies": { "bar": "^1.0.0" },
      "optionalDependencies": {},
      "peerDependencies": {}
    }
  ]
}
```

实际取值：

- `baseline`：`0.3.0-rc.3`，integrity 与官方 registry `dist.integrity` 一致，`unpackedBytes` 与官方 `dist.unpackedSize` 一致（10,885,572）。
- `entry`：官方 `bin.dsh` 实际值 `lib/bin.js`；官方 `bin` 恰好只有 `{"dsh":"lib/bin.js"}`。
- `dependencies`：官方根 98 项（90 个 `@deepseek-ai/dsh-*` pin `0.3.0-rc.3` + 8 个第三方：`@deepseek-ai/cordis`、`@deepseek-ai/schemastery`、`@deepseek-ai/cordis-plugin-timer`、`@deepseek-ai/cordis-plugin-loader`、`@deepseek-ai/cordis-plugin-include`、`commander`、`node-addon-require-builtin`、`js-yaml`），逐项等于官方 metadata。
- `optionalDependencies`：官方为空 `{}`。
- `packages`：84 项均为 npm 顶层 `node_modules/<name>` 路径（含 scope 路径），无 nested、无 `link`、无 alias、无 install script；URI 严格为 `https://registry.npmjs.org/<name>/-/<unscoped>-<version>.tgz`；integrity 全部为 canonical sha512。主包 `node_modules/@deepseek-ai/dsh` 不在 `packages` 中（由 Dart 独立下载安装）；其 nested 依赖（如有）不在下载闭包内。
- 与 nonative 验证集对照：`nonative/install/node_modules` 顶层 84 个包目录（83 个非根包 + 主包 `@deepseek-ai/dsh`）与锁中 83 个 nonative 选中包 + 主包逐包版本、文件数、解包字节一致，总计 4,285 文件 / 41,815,138 B（主包 843 文件 / 10,885,572 B + nonative 非根 3,442 文件 / 30,929,566 B），与 `evidence/nonative-REPORT.md` 的 41,815,138 B 一致；`undici` 为 `REFERENCE_EXEMPT_PACKAGES` 显式豁免项（nonative 探针无 HTTP 代理路径，不在该对照集），其官方归档 218 文件 / 2,185,656 B 通过 SHA-512 与内容扫描单独校验。锁闭包 + 主包合计 85 包 / 4,503 文件 / 44,000,794 B。
- 每包声明表：从各包官方归档内 `package.json` 提取并与只读 `package-lock.json` 对应条目逐项比对（84/84 一致），无 `optionalDependencies` 声明（官方包均未声明）；`peerDependencies` 为官方声明原样保留（例如 `@deepseek-ai/dsh-sdk-minimal` 声明 `@deepseek-ai/cordis: ~4.2.1`）。升级器约定：对 `@deepseek-ai/dsh-*` 的 exact pin，只有等于 baseline `0.3.0-rc.3` 的值随目标版本替换，其余 pin 与第三方范围原样保留；`peerDependencies` 需与官方目标 manifest 精确一致；`dependencies`/`optionalDependencies` 重叠时，同一包若同时出现在两张表且值一致，升级器允许 `actualOpt`/`actualDep` 同值去重（见 `android_dsh_upgrade.dart:768-821`）。

## 3. 基线与 rc.4 兼容

官方 registry 实测（2026-12-24）：

| 项 | rc.3 | rc.4 |
| --- | --- | --- |
| entry | `lib/bin.js` | `lib/bin.js` |
| dependencies 数量 | 98 | 98 |
| optionalDependencies | 0 | 0 |
| engines.node | `^24.22.3 \|\| >=26.13.1` | 同左 |
| unpackedSize | 10885572 | 10885572 |
| integrity | `sha512-ASBp5S7iLwPiXq4F2ieQm7dxuXJllid2BcKgxkI2kkOUBIZBXbXblhIBP44Oes+Uq/j5189J6/nIPgcXTNPxUA==` | `sha512-oFCpk2UMNSwwVECCq7HIbOD7zwg7z9CXkaDKXhUd00AdsE7fG6WFd4P32AN+qmO+uwvloK5QqHMReu1823p37Q==` |

兼容规则校验结果：入口相同、依赖键集合完全相同（98 项）、optional 相同、engines 相同；90 个 `@deepseek-ai/dsh-*` pin 从 rc.3 精确提升到 rc.4，其余 8 项完全不变。基线 tarball 在只读探针 npm cache 中存在并通过 SHA-512 校验（5,862,828 B）。

## 4. 闭包来源、规模与扫描诊断

- 来源：nonative 验证集（`nonative/install/node_modules`，`evidence/nonative-REPORT.md`）的 83 个非根包（82 个动态加载纯 JS 包 + `@deepseek-ai/dsh-sdk-minimal`，后者 profile/package 元数据由 `dsh-app-boot` 经 `fs` 读取，trace 看不到但缺失无法启动）；另按真实设备复现证据显式加入 `@deepseek-ai/dsh-http-proxy` 官方声明的 `undici@8.12.4`（`REQUIRED_EXTRA_PACKAGES`，自动断言版本/SRI/engines/许可/无生命周期脚本/无声明依赖）。加主包共 85 包。`node-addon-require-builtin`、`node-addon-native-custom-loader`、`node-addon-require-builtin-win32-x64-msvc` 均不进入下载闭包。
- 总量：**84 包 / 3,660 文件 / 解包 33,115,222 B（31.58 MiB）**；对应归档 7,636,759 B（7.28 MiB）。加上独立安装的主包（843 文件 / 10,885,572 B）合计 85 包 / 4,503 文件 / 44,000,794 B。相对 83 包版本：`undici` 增加 1 包 / 218 文件 / 2,185,656 B（归档 547,266 B）。
- 版本统计：共 25 个不同版本；`0.3.0-rc.3` 56 个、`1.2.1`/`2.0.0`/`2.2.0`/`3.1.1` 各 2 个，其余 19 个版本各 1 个（含新增 `8.12.4`）。
- 归档校验：84/84 在只读探针 npm cache（`isolated/npm-cache/_cacache`）命中，逐个计算 SHA-512 与 lock `integrity` 一致；0 缺失、0 不匹配。未下载、未运行任何包代码。
- `undici@8.12.4` 专项检查：官方 URI `https://registry.npmjs.org/undici/-/undici-8.12.4.tgz`，integrity `sha512-8Mx+uNKKER2bA4AdtedkqRbwUCIJFr2nJckXRe5yrDqzePqwLP7VNcctN8/XdmDSbF7mS+jJKIszlL+vbam1VA==`；自身 `dependencies`/`optionalDependencies`/`peerDependencies` 均为空；`engines.node` 为 `>=22.19.0`（nodejs-mobile 24.24.0 满足）；license MIT；无 `preinstall`/`install`/`postinstall` 生命周期脚本（仅仓库开发脚本 47 个，含 `prepare`，npm 安装 registry 归档不会执行；本任务不运行任何 npm 安装脚本）；归档 218 文件 / 2,185,656 B，内存扫描无原生/二进制/可执行文件、无符号链接、无平台限制字段、无 bundledDependencies/gypfile。
- 归档内容扫描（在内存中解压 tar 检查，不落盘执行）：
  - 文件类型仅目录与普通文件；无 symlink/hardlink/设备；
  - 无 `.so*`、`.node`、`.dll`、`.exe`、`.dylib`、`.wasm`、`.a`、`.o`、`.lib` 文件；
  - 无 ELF / PE-MZ / Mach-O / WebAssembly / ar / ZIP 二进制魔数；
  - 无 `preinstall`/`install`/`postinstall` 生命周期脚本，lock 中无 `hasInstallScript`；
  - 无 `bundledDependencies`、`gypfile`；
  - 4 个 JS bin 入口（`@deepseek-ai/cordis:bin.js`、`semver:bin/semver.js`、`which:./bin/node-which`、`yaml:./bin.mjs`），均为带 shebang 的 JS 源文件，不含原生二进制；`undici` 无 bin；
  - 无平台限制字段（`os`/`cpu` 均为空）。
- 许可：MIT 77（含 `undici`）、ISC 5、Apache-2.0 1（`jsbi`）、BSD-3-Clause 1（`rrule`）；无 GPL/AGPL/LGPL/SSPL/EPL/MPL 等强 copyleft；许可文件文本扫描无 GNU GPL 标记。各包原始 LICENSE 文件保留在归档内，安装时原样解包。
- 静态引用扫描：对 84 包 `.js/.mjs/.cjs` 做 `require/import/from/createRequire` 扫描，未在选中集合中的裸引用全部有审计理由（见第 6 节）；无未知裸引用；`undici` 已进入选中集合，不再是外部引用。`node-addon-require-builtin` 在 `@deepseek-ai/cordis-plugin-loader:lib/index.js`、`@deepseek-ai/dsh-app-boot:lib/index.js`、`@deepseek-ai/dsh-app-boot:lib/worker/profile-resolution-bootstrap.js` 中被引用，由 Android 适配层 compat shim 接管。
- 根声明与下载闭包关系：98 项根声明中 20 项在 84 包内（`@deepseek-ai/cordis`、`@deepseek-ai/cordis-plugin-loader`、`@deepseek-ai/cordis-plugin-timer`、`@deepseek-ai/dsh-app-boot`、`@deepseek-ai/dsh-atomic-write`、`@deepseek-ai/dsh-cmdline`、`@deepseek-ai/dsh-compaction-basic`、`@deepseek-ai/dsh-fs-local`、`@deepseek-ai/dsh-home-paths`、`@deepseek-ai/dsh-http-proxy`、`@deepseek-ai/dsh-launch-environment`、`@deepseek-ai/dsh-mcp-client`、`@deepseek-ai/dsh-mcp-resources`、`@deepseek-ai/dsh-official-bundles`、`@deepseek-ai/dsh-sdk-app`、`@deepseek-ai/dsh-sdk-minimal`、`@deepseek-ai/dsh-session-projection`、`@deepseek-ai/dsh-token-meter`、`@deepseek-ai/schemastery`、`commander`）；其余 78 项未下载（见第 5 节），但 `dependencies` 元数据仍完整保留 98 项供 Dart 校验与升级兼容。另有 64 个间接依赖不在根声明中（如 `undici`、`yaml`、`zod`、`@modelcontextprotocol/*`、`chokidar`、`rrule` 等），均在 `packages` 中。

## 5. 被排除的包与影响

### 5.1 原生/平台包（明确排除）

- `node-addon-require-builtin-win32-x64-msvc`：Windows 探针唯一原生包；Android 由适配层替换其 native 实现，不进入下载闭包。
- `node-addon-require-builtin`：完整包（含纯 JS 入口）排除。nonative 探针通过 compat 脚本 `require-builtin-compat.cjs` + `Module.registerHooks` 将其解析重定向到纯 JS `builtin-shim.cjs`（白名单 5 个 internal 模块），不依赖 npm 包。
- `node-addon-native-custom-loader`：排除；nonative 探针在没有该包时可正常启动。
- `node-addon-require-builtin` 的 9 个 optional 平台包全部排除：`darwin-x64`、`darwin-arm64`、`linux-arm64-gnu`、`linux-x64-musl`、`linux-arm64-musl`、`win32-arm64-msvc`、`win32-ia32-msvc`、`linux-x64-gnu`、`win32-x64-msvc`（均 0.1.10）。
- 锁内不含任何 `node-addon-*` 包、平台二进制或原生组件；`node-addon-require-builtin` 的运行时解析完全由 Android 适配层 shim 提供。

### 5.2 选中包声明但未下载的依赖（9 个包涉及）

| 声明方 | 未下载依赖 | 原因/影响 |
| --- | --- | --- |
| `@deepseek-ai/dsh-app-boot` | `ajv`、`@eslint-community/regexpp`、`@deepseek-ai/dsh-package-manifest`、`node-addon-require-builtin` | `ajv` 仅在 `await import("ajv/dist/2020.js")` 配置 schema 命令路径；`regexpp` 仅配置 schema pattern 校验；`dsh-package-manifest` 仅声明无运行时引用；`node-addon-require-builtin` 由 Android 适配层 compat shim 接管。正常 boot 不受影响；若 Android 走配置 schema 导出/校验会缺包。 |
| `@deepseek-ai/dsh-fs-local` | `koffi` | 仅 Windows 分支懒加载（`advapi32.dll`/`kernel32.dll`）；native 包，必须排除。Android 不会进入该分支；若后续需要 Android 安全描述符能力，需适配器提供替代。 |
| `@modelcontextprotocol/client` | `jose` | 仅 OAuth 授权流程懒加载；普通 MCP 连接不受影响；若 SDK 使用需 OAuth 的 MCP server 会缺包。 |
| `rrule` | `tslib` | 仅未使用的 ESM 构建引用；探针加载 CJS `dist/es5/rrule.js`，无 `require("tslib")`；若打包器改走 ESM 需补。 |
| `@deepseek-ai/cordis`、`@deepseek-ai/schemastery` | `@standard-schema/spec` | 仅类型依赖，无运行时加载。 |
| `@deepseek-ai/dsh-official-bundles` | `@deepseek-ai/dsh-package-manifest` | 仅声明，无运行时引用。 |
| `@deepseek-ai/dsh-sdk-minimal` | `@deepseek-ai/dsh-attachment-local`、`dsh-jobs-local`、`dsh-plugin-package-inventory-deepseek`、`dsh-sandbox-local`、`dsh-sandbox-policy`、`dsh-session-checkpoint-policy`、`dsh-session-log-deepseek`、`dsh-session-persistence-jsonl`、`dsh-subprocess-local`、`dsh-terminal`、`dsh-terminal-bash`、`dsh-tool-bash-persistent`、`dsh-tool-fs`、`dsh-tool-pwsh-persistent`、`dsh-working-directory-context`（15 项） | Android/Windows 探针 patch 禁用或平台分支未启用；正常 SDK 路径未加载。若真实 SDK 探针启用其中插件，会缺包并导致加载失败，需按探针扩闭包。 |
| `@deepseek-ai/dsh-sdk-app` | `dsh-action-cards`、`dsh-agent-preset`、`dsh-creation-recommendations`、`dsh-office-kit`、`dsh-plugin-recommendations`、`dsh-tool-document`、`dsh-skill-office`、`dsh-tool-workspace-dependencies`、`dsh-client-connection`、`dsh-client-file-upload`、`dsh-workspace`、`dsh-schedule`、`dsh-time-context`、`dsh-tool-schedule`、`dsh-tool-ask-user`、`dsh-tool-present`、`dsh-file-reference`、`dsh-file-reference-local`、`dsh-deliverable-file-references`、`dsh-cordis-host-runner`、`dsh-tool-cordis`、`dsh-mcp-manager`（22 项） | 属于 UI/office/manager/schedule/交互工具等未加载路径；正常 SDK 路径不受影响；若后续启用这些功能会缺包。 |

### 5.3 根声明 98 项中未进入下载闭包的 78 项

完整列表：`@deepseek-ai/cordis-plugin-include`、`@deepseek-ai/dsh-acp-app`、`@deepseek-ai/dsh-agent-instructions`、`@deepseek-ai/dsh-agent-preset`、`@deepseek-ai/dsh-agent-tool-presentation`、`@deepseek-ai/dsh-base`、`@deepseek-ai/dsh-client-ui-agent-preset`、`@deepseek-ai/dsh-client-ui-connectors`、`@deepseek-ai/dsh-client-ui-cordis`、`@deepseek-ai/dsh-client-ui-exec-host`、`@deepseek-ai/dsh-command-compact`、`@deepseek-ai/dsh-command-goal`、`@deepseek-ai/dsh-compaction-tool-result-pruner`、`@deepseek-ai/dsh-cordis-client-runner`、`@deepseek-ai/dsh-cua-mcp`、`@deepseek-ai/dsh-experimental-auto-review`、`@deepseek-ai/dsh-experimental-badge-skill-bundle`、`@deepseek-ai/dsh-experimental-cot-translation-bundle`、`@deepseek-ai/dsh-experimental-forge-bundle`、`@deepseek-ai/dsh-experimental-inspector-profile`、`@deepseek-ai/dsh-experimental-liveshare`、`@deepseek-ai/dsh-experimental-plugin-market-bundle`、`@deepseek-ai/dsh-experimental-ralph-bundle`、`@deepseek-ai/dsh-experimental-session-search`、`@deepseek-ai/dsh-experimental-session-titles-bundle`、`@deepseek-ai/dsh-experimental-terminal-bundle`、`@deepseek-ai/dsh-experimental-tool-worktree`、`@deepseek-ai/dsh-experimental-voice-input-bundle`、`@deepseek-ai/dsh-goal`、`@deepseek-ai/dsh-goal-round-driver`、`@deepseek-ai/dsh-headless`、`@deepseek-ai/dsh-hmr`、`@deepseek-ai/dsh-jobs-local`、`@deepseek-ai/dsh-latest-reminder`、`@deepseek-ai/dsh-office-frame-forwarding-bundle`、`@deepseek-ai/dsh-persona`、`@deepseek-ai/dsh-plan-mode`、`@deepseek-ai/dsh-plugin-manager`、`@deepseek-ai/dsh-pwsh-local`、`@deepseek-ai/dsh-pwsh-sandbox`、`@deepseek-ai/dsh-read-aloud-bundle`、`@deepseek-ai/dsh-schedule`、`@deepseek-ai/dsh-sdk-preset`、`@deepseek-ai/dsh-session-auto-resume`、`@deepseek-ai/dsh-session-persistence-sqlite`、`@deepseek-ai/dsh-session-reference`、`@deepseek-ai/dsh-skill`、`@deepseek-ai/dsh-skill-filesystem`、`@deepseek-ai/dsh-skill-office`、`@deepseek-ai/dsh-terminal`、`@deepseek-ai/dsh-terminal-bash`、`@deepseek-ai/dsh-time-context`、`@deepseek-ai/dsh-timeline`、`@deepseek-ai/dsh-tmux-context`、`@deepseek-ai/dsh-tool-ask-user`、`@deepseek-ai/dsh-tool-bash`、`@deepseek-ai/dsh-tool-bash-persistent`、`@deepseek-ai/dsh-tool-cordis`、`@deepseek-ai/dsh-tool-fs`、`@deepseek-ai/dsh-tool-fs-search`、`@deepseek-ai/dsh-tool-goal`、`@deepseek-ai/dsh-tool-jobs`、`@deepseek-ai/dsh-tool-present`、`@deepseek-ai/dsh-tool-pwsh`、`@deepseek-ai/dsh-tool-pwsh-persistent`、`@deepseek-ai/dsh-tool-schedule`、`@deepseek-ai/dsh-tool-skill`、`@deepseek-ai/dsh-tool-str-replace-editor`、`@deepseek-ai/dsh-tool-subagent`、`@deepseek-ai/dsh-tool-subagent-control`、`@deepseek-ai/dsh-tool-todo`、`@deepseek-ai/dsh-tool-web`、`@deepseek-ai/dsh-tool-workflow`、`@deepseek-ai/dsh-tool-workspace-dependencies`、`@deepseek-ai/dsh-web-app`、`@deepseek-ai/dsh-workflow-ptc`、`js-yaml`、`node-addon-require-builtin`。

影响归类：

- `js-yaml`：主包 `lib` 未发现引用；正常路径使用 `yaml`（已下载）。若某动态路径实际 `require("js-yaml")` 会失败，需探针确认后补入。
- `@deepseek-ai/cordis-plugin-include`：`dsh-app-boot` 的配置 schema 发现路径动态引用，未加载；普通 SDK 路径不需要。
- `@deepseek-ai/dsh-plugin-manager`：CLI 插件管理路径，主包未在正常 SDK 路径加载；插件安装/管理功能不可用。
- 其余为禁用插件、实验 bundle、UI/office/skill/terminal/pwsh/tool 包、`dsh-base`/`dsh-headless`/`dsh-web-app`/`dsh-acp-app` 等非 SDK minimal 入口；未下载则对应功能不可用。真实 SDK 探针若 require 其中任何包，必须扩展闭包（不允许伪造包或绕过 SHA-512 校验）。

## 6. 生成器诊断

- 复现：
  - 生成：`node scripts/dsh/android_js/generate.mjs --offline`（可加 `--report <仓库外路径>` 输出完整审计 JSON）
  - 校验：`node scripts/dsh/android_js/verify.mjs --offline`（只读，比较现有资产字节）
  - 参数：`--lockfile`、`--npm-cache`、`--install-dir`、`--reference-dir`、`--out`、`--check`、`--report`、`--offline`、`--skip-rc4-check`。
- 输入复用：默认使用只读探针 `%TEMP%\opencode\dsh-probe-20261224-a7f3\install\package-lock.json`（v3）与隔离缓存 `isolated/npm-cache/_cacache`；未修改探针。生成时默认读取只读 nonative 对照目录 `nonative/install/node_modules`（可用 `--reference-dir` 显式指定，显式路径不存在会报错；默认目录不存在则跳过并记录）。无可用探针时，生成器会在独立临时目录创建 `package.json`，使用隔离的 `HOME`/`USERPROFILE`/`APPDATA`/`LOCALAPPDATA`/`XDG_*`/npm config/cache，执行 `npm install --ignore-scripts --package-lock-only --no-audit --no-fund --registry https://registry.npmjs.org/`，不访问用户配置或密钥。该临时回退路径本次未触发（探针锁可用），首次无探针环境需实测。
- 校验链：官方 metadata 校验（name/version/bin/entry/license/engines/dist.integrity/unpackedSize/tarball/98 deps/optional）；rc.4 兼容校验；lock 主包条目与官方 integrity/deps 比对；选中包 lock 条目校验（版本/URI/integrity/license/无 link/dev/inBundle/hasInstallScript/alias/bundled）；tarball SHA-512 校验；tar 内存扫描；`SELECTED_PACKAGES` 数量断言（84）与 `REQUIRED_EXTRA_PACKAGES` 断言（`undici@8.12.4` 版本/SRI/MIT/engines `>=22.19.0` 满足 Node 24.24.0/无生命周期脚本/三表为空）；静态引用审计；nonative 对照（nonative 包集合 = 83 选中 + 主包、逐包版本/文件数/字节一致、主包字节等于 baseline `unpackedBytes`、总量 4,285 文件 / 41,815,138 B；锁中 `undici` 属 `REFERENCE_EXEMPT_PACKAGES`，单独校验）；输出 schema 断言。
- 审计到的外部裸引用（均已记录理由，不进入下载）：`node-addon-require-builtin`（由 Android compat shim 接管）、`ajv`/`ajv/dist/2020.js`、`ajv/dist/runtime/validation_error`、`ajv-formats/dist/formats`（MCP client 未加载的 ajvProvider chunk）、`@eslint-community/regexpp`、`koffi`、`jose`、`tslib`、`@modelcontextprotocol/server`（仅注释/字符串）、`AppKit`（平台分支字符串）、`isexe` 测试夹具的 `tap`/`mkdirp`/`rimraf`。无未知引用；`undici` 已从外部引用移除并纳入闭包。
- peerDependencies 缺省（12 个包声明了未选中 peer）：`@deepseek-ai/cordis-plugin-loader`（`node-addon-require-builtin`，由 shim 提供）、`@deepseek-ai/cordis-plugin-include`、`@deepseek-ai/dsh-workspace`、`@deepseek-ai/dsh-compaction-tool-result-pruner`、`@deepseek-ai/dsh-deepseek-account`、`@deepseek-ai/dsh-sandbox`、`@deepseek-ai/dsh-authorization`、`@deepseek-ai/dsh-host-webserver`、`@deepseek-ai/dsh-goal`、`@deepseek-ai/dsh-permission-presets`、`@deepseek-ai/dsh-schedule`、`@deepseek-ai/dsh-subagent`、`@deepseek-ai/dsh-user-approval`、`@deepseek-ai/dsh-mcp-manager`、`@deepseek-ai/dsh-agent-preset-registry`、`@deepseek-ai/dsh-session-projection-cache`。这些 peer 不被 Dart 校验强制；正常探针路径未加载，若后续路径 require 会失败。
- 已执行验证（加入 `undici` 后）：
  - `node scripts/dsh/android_js/verify.mjs --offline --lockfile <只读探针 package-lock.json> --npm-cache <只读探针 _cacache> --reference-dir <只读探针 nonative/install/node_modules>`：通过（字节一致；84 包；nonative 对照 matched 84 含主包、lock selected=84/referenced=83/exempt=undici）。
  - 锁内每包三张表结构复核：84/84 存在、非对象 0、未排序 0、声明总数 418；无 `node-addon-*`、无主包、无 nested。
  - `flutter test test/services/agent_host/android_dsh_lock_test.dart test/services/agent_host/android_dsh_upgrade_test.dart`：69 项全部通过（含真实资产离线回归与 rc.4 `dsh-http-proxy` 保留官方 `undici` 依赖用例；加入 `undici` 前为 31 + 34 = 65 项）。
- 仓库外备份：
  - 加入 `undici` 前（含三张表，63,613 B）：`%TEMP%\opencode\dsh-android-js-lock-backup-20261224.json`（SHA-256 `806d6579bc9f70097a608590719ee9327e8ce9e39513ebd58b341f7837158de1`，可原样恢复）。
  - 更早旧版（5 字段，35,127 B）：`%TEMP%\opencode\dsh-android-js-lock-backup-5fields-20261224.json`（SHA-256 `47e344cbf8818d8b700cd88fec946c9c75252f14b0778682606f339696ac34fb`）。
  - 审计报告：`%TEMP%\opencode\dsh-android-js-report.json`（含 `requiredExtraPackages`、`dependencyTables` 与完整每包报告）。

## 7. 已知问题与剩余未知

1. **Android 真实 SDK 探针待验证**：本锁与独立 nonative 验证集（84 包含主包，`evidence/nonative-REPORT.md`）精确对照；真实 Android SDK 探针由另一负责人执行，需确认 Android 运行时与该集合一致。若真实探针 require 了 5.2/5.3 中任何未下载包（尤其是 `@deepseek-ai/dsh-sdk-minimal` 的 15 个声明包或 `sdk-app` 的 22 个包），SDK 会加载失败；需根据探针结果扩展 `SELECTED_PACKAGES` 并重新生成锁，不能伪造包或绕过校验。
2. **可选功能缺口**：MCP OAuth（`jose`）、配置 schema 导出/校验（`ajv`/`@eslint-community/regexpp`）、CLI 插件管理（`dsh-plugin-manager`）、office/skill/terminal/pwsh/UI 等排除功能不可用或按需失败；影响范围需由 Android SDK 探针确认。HTTP 代理依赖 `undici@8.12.4` 已纳入闭包；实际代理连接与下载/打包安装路径仍需后续设备测试确认。
3. **native 适配层**：`node-addon-require-builtin`、`node-addon-native-custom-loader` 与平台包均不在锁内；nonative 探针依赖 compat 脚本（`--expose-internals --require require-builtin-compat.cjs`，通过 `Module.registerHooks` 重定向到 `builtin-shim.cjs` 并拦截 `process.dlopen`）。若 Android 适配层未提供等价 shim/启动参数，加载会失败；适配器代码不在本任务范围。
4. **`js-yaml` 未下载**：主包未发现引用；若存在未扫描到的动态引用会失败，需探针确认。
5. **临时 lock 回退路径未实测**：本次复用可用探针锁；生成器已实现隔离环境 `npm install --ignore-scripts --package-lock-only` 回退，但无探针环境下的实际运行需后续验证。
6. **rc.4 升级**：rc.3/rc.4 入口与依赖兼容；`packages` 内 `@deepseek-ai/dsh-*` 仍为 rc.3 版本，但每条已写入官方 rc.3 三张声明表，Dart 升级器对官方 rc.4 候选 manifest 可逐包核对 `new dependency` / 内部 pin 提升 / optional 重叠 / peer 一致性。若正式升级到 rc.4，仍需将 `BASELINE_VERSION` 改为 rc.4 并重新生成/审核闭包（Dart 侧 `validatePackageJson` 支持 90 个内部 pin 提升）。
7. **许可合规**：闭包仅 MIT/ISC/Apache-2.0/BSD-3-Clause；Apache-2.0（`jsbi`）与 BSD-3-Clause（`rrule`）的归属/声明文件随归档保留，最终发行合规需与 `docs/evidence/wave-7/distribution-review.md` 等统一确认。

## 8. 84 包清单（path 均为 `node_modules/<name>`）

| 包 | 版本 | 许可 | 文件数 | 解包字节 |
| --- | --- | --- | ---: | ---: |
| `@deepseek-ai/cordis` | 4.2.1 | MIT | 32 | 266585 |
| `@deepseek-ai/cordis-plugin-group` | 1.2.1 | MIT | 7 | 2980 |
| `@deepseek-ai/cordis-plugin-loader` | 1.2.1 | MIT | 31 | 143478 |
| `@deepseek-ai/cordis-plugin-timer` | 1.3.1 | MIT | 9 | 16428 |
| `@deepseek-ai/cosmokit` | 1.10.1 | MIT | 25 | 65943 |
| `@deepseek-ai/dsh-agent` | 0.3.0-rc.3 | MIT | 54 | 316640 |
| `@deepseek-ai/dsh-agent-loop` | 0.3.0-rc.3 | MIT | 38 | 282871 |
| `@deepseek-ai/dsh-anonymous-user-id` | 0.3.0-rc.3 | MIT | 10 | 32771 |
| `@deepseek-ai/dsh-app-boot` | 0.3.0-rc.3 | MIT | 103 | 954185 |
| `@deepseek-ai/dsh-atomic-write` | 0.3.0-rc.3 | MIT | 10 | 58360 |
| `@deepseek-ai/dsh-attachment` | 0.3.0-rc.3 | MIT | 36 | 129779 |
| `@deepseek-ai/dsh-brand` | 0.3.0-rc.3 | MIT | 10 | 17512 |
| `@deepseek-ai/dsh-cmdline` | 0.3.0-rc.3 | MIT | 10 | 49068 |
| `@deepseek-ai/dsh-commands` | 0.3.0-rc.3 | MIT | 39 | 232526 |
| `@deepseek-ai/dsh-compaction` | 0.3.0-rc.3 | MIT | 31 | 100032 |
| `@deepseek-ai/dsh-compaction-basic` | 0.3.0-rc.3 | MIT | 38 | 251952 |
| `@deepseek-ai/dsh-compaction-image-offload` | 0.3.0-rc.3 | MIT | 34 | 55427 |
| `@deepseek-ai/dsh-credentials` | 0.3.0-rc.3 | MIT | 21 | 100410 |
| `@deepseek-ai/dsh-deepseek-auth` | 0.3.0-rc.3 | MIT | 24 | 91443 |
| `@deepseek-ai/dsh-deepseek-llm-api-extensions` | 0.3.0-rc.3 | MIT | 24 | 58990 |
| `@deepseek-ai/dsh-error` | 0.3.0-rc.3 | MIT | 10 | 18095 |
| `@deepseek-ai/dsh-fs` | 0.3.0-rc.3 | MIT | 18 | 100300 |
| `@deepseek-ai/dsh-fs-local` | 0.3.0-rc.3 | MIT | 26 | 94651 |
| `@deepseek-ai/dsh-fs-patch` | 0.3.0-rc.3 | MIT | 22 | 72071 |
| `@deepseek-ai/dsh-home-paths` | 0.3.0-rc.3 | MIT | 10 | 54113 |
| `@deepseek-ai/dsh-http-proxy` | 0.3.0-rc.3 | MIT | 18 | 117244 |
| `@deepseek-ai/dsh-launch-environment` | 0.3.0-rc.3 | MIT | 10 | 31523 |
| `@deepseek-ai/dsh-llm` | 0.3.0-rc.3 | MIT | 84 | 763150 |
| `@deepseek-ai/dsh-llm-deepseek` | 0.3.0-rc.3 | MIT | 122 | 632088 |
| `@deepseek-ai/dsh-llm-deepseek-api-key` | 0.3.0-rc.3 | MIT | 22 | 54532 |
| `@deepseek-ai/dsh-llm-retry` | 0.3.0-rc.3 | MIT | 29 | 65718 |
| `@deepseek-ai/dsh-mcp-client` | 0.3.0-rc.3 | MIT | 109 | 716562 |
| `@deepseek-ai/dsh-mcp-resources` | 0.3.0-rc.3 | MIT | 26 | 50042 |
| `@deepseek-ai/dsh-native-command` | 0.3.0-rc.3 | MIT | 51 | 196714 |
| `@deepseek-ai/dsh-official-bundles` | 0.3.0-rc.3 | MIT | 22 | 125328 |
| `@deepseek-ai/dsh-output-retention` | 0.3.0-rc.3 | MIT | 10 | 72736 |
| `@deepseek-ai/dsh-scope` | 0.3.0-rc.3 | MIT | 14 | 66459 |
| `@deepseek-ai/dsh-sdk-app` | 0.3.0-rc.3 | MIT | 19 | 45343 |
| `@deepseek-ai/dsh-sdk-jsonrpc-server` | 0.3.0-rc.3 | MIT | 42 | 249439 |
| `@deepseek-ai/dsh-sdk-minimal` | 0.3.0-rc.3 | MIT | 11 | 27339 |
| `@deepseek-ai/dsh-sdk-protocol` | 0.3.0-rc.3 | MIT | 18 | 94908 |
| `@deepseek-ai/dsh-session` | 0.3.0-rc.3 | MIT | 61 | 392419 |
| `@deepseek-ai/dsh-session-data` | 0.3.0-rc.3 | MIT | 30 | 194292 |
| `@deepseek-ai/dsh-session-data-persisted` | 0.3.0-rc.3 | MIT | 22 | 65932 |
| `@deepseek-ai/dsh-session-persistence` | 0.3.0-rc.3 | MIT | 26 | 117911 |
| `@deepseek-ai/dsh-session-projection` | 0.3.0-rc.3 | MIT | 24 | 171461 |
| `@deepseek-ai/dsh-session-store` | 0.3.0-rc.3 | MIT | 38 | 266746 |
| `@deepseek-ai/dsh-session-title` | 0.3.0-rc.3 | MIT | 34 | 182682 |
| `@deepseek-ai/dsh-subprocess` | 0.3.0-rc.3 | MIT | 23 | 101103 |
| `@deepseek-ai/dsh-system-prompt` | 0.3.0-rc.3 | MIT | 26 | 183981 |
| `@deepseek-ai/dsh-timeout` | 0.3.0-rc.3 | MIT | 10 | 44586 |
| `@deepseek-ai/dsh-token-meter` | 0.3.0-rc.3 | MIT | 74 | 293241 |
| `@deepseek-ai/dsh-tool-registry-native` | 0.3.0-rc.3 | MIT | 18 | 19954 |
| `@deepseek-ai/dsh-tools` | 0.3.0-rc.3 | MIT | 72 | 623123 |
| `@deepseek-ai/dsh-typert-protocol` | 0.3.0-rc.3 | MIT | 46 | 265215 |
| `@deepseek-ai/dsh-user-questions` | 0.3.0-rc.3 | MIT | 44 | 320021 |
| `@deepseek-ai/dsh-util-crypto` | 0.3.0-rc.3 | MIT | 10 | 16811 |
| `@deepseek-ai/dsh-util-file-operations` | 0.3.0-rc.3 | MIT | 10 | 169284 |
| `@deepseek-ai/dsh-util-time` | 0.3.0-rc.3 | MIT | 30 | 233967 |
| `@deepseek-ai/dsh-util-values` | 0.3.0-rc.3 | MIT | 18 | 146923 |
| `@deepseek-ai/dsh-working-directory` | 0.3.0-rc.3 | MIT | 29 | 77260 |
| `@deepseek-ai/schemastery` | 3.20.1 | MIT | 8 | 118477 |
| `@js-temporal/polyfill` | 0.5.1 | ISC | 38 | 2981675 |
| `@modelcontextprotocol/client` | 2.2.0 | MIT | 85 | 6845034 |
| `@modelcontextprotocol/core` | 2.2.0 | MIT | 21 | 1316861 |
| `chokidar` | 5.0.0 | MIT | 7 | 82062 |
| `commander` | 15.1.0 | MIT | 12 | 207052 |
| `cross-spawn` | 7.1.2 | MIT | 9 | 23410 |
| `eventsource` | 3.0.7 | MIT | 13 | 147304 |
| `eventsource-parser` | 3.1.1 | MIT | 21 | 123553 |
| `isexe` | 2.0.0 | ISC | 8 | 10956 |
| `jsbi` | 4.3.2 | Apache-2.0 | 10 | 583518 |
| `path-key` | 3.1.1 | MIT | 5 | 4553 |
| `pkce-challenge` | 5.0.2 | MIT | 9 | 15068 |
| `readdirp` | 5.1.1 | MIT | 5 | 26832 |
| `resolve.exports` | 2.0.4 | MIT | 6 | 24062 |
| `rrule` | 2.8.1 | BSD-3-Clause | 119 | 687245 |
| `semver` | 7.8.6 | ISC | 54 | 118657 |
| `shebang-command` | 2.0.0 | MIT | 4 | 2556 |
| `shebang-regex` | 3.0.0 | MIT | 5 | 2828 |
| `undici` | 8.12.4 | MIT | 218 | 2185656 |
| `which` | 2.0.2 | ISC | 6 | 9975 |
| `yaml` | 2.9.1 | ISC | 233 | 686297 |
| `zod` | 4.6.6 | MIT | 840 | 6148944 |

合计：**84 包 / 3,660 文件 / 33,115,222 B**（与锁生成报告一致；其中 83 个 nonative 包与对照集一致，`undici` 单独校验）。每项的完整 `uri` 与 `integrity` 以 `apps/reader/assets/dsh/android-dsh-lock.json` 为准（全部为 canonical sha512，已逐项验证归档哈希）。
