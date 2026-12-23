# Wave 7 — dsh runtime 许可清单（License Inventory）

- 任务：W7.0 / 7B（分发与许可调查，@co-librarian）
- 日期：2026-12-23（所有在线数据为该日抓取）
- 数据口径：`dsh-src-022rc5`（0.2.2-rc.5）的 `pnpm-lock.yaml` + 2026-12-23 的 npm registry / PyPI / GitHub 官方元数据
- 性质：**只读调查，未下载大文件、未改动仓库依赖**。0.2.2-rc.5 的锁文件是 0.3.0-rc.3 的**代理**，不等于 0.3.0-rc.3 的精确闭包；最终以 7A 解包实际下载物核对为准。

## 1. 结论摘要（先行）

1. **禁限许可结论（基于 0.2.2-rc.5 锁文件全量解析）**：从 `python/sdk-runtime` 可达的 runtime 闭包共 **381 个 `name@version` 条目 / 370 个包名**（含所有平台 optional 包），逐个查询 npm 元数据后 **未发现 GPL / AGPL / SSPL 组件**（0 个）。
2. **存在弱 copyleft 组件（非仓库红线 GPL/AGPL，但分发时带义务）**：
   - `MPL-2.0` × 6：`@deepseek-ai/libreoffice-kit` 及平台包（`-wasm`、`-darwin-arm64`、`-darwin-x64`、`-win32-arm64`、`-win32-x64`），版本 `0.2.3`。
   - `LGPL-3.0-or-later` × 10：`@img/sharp-libvips-*` 各平台包（`1.3.4`）。
   - 组合许可：`@img/sharp-win32-*`（win-arm64/ia32/x64）= `Apache-2.0 AND LGPL-3.0-or-later`；`@img/sharp-wasm32` = `Apache-2.0 AND LGPL-3.0-or-later AND MIT`。
   - `type-fest@4.41.0` = `(MIT OR CC0-1.0)`（双许可，可择一）。
3. **不是 npm 闭包里的组件必须单独核对**：内嵌 Node.js 二进制、ripgrep 可执行 sidecar、LibreOffice payload（在 libreoffice-kit 内）、可能有字体/语音模型文件（sherpa-onnx 相关）。这些不在 `pnpm-lock.yaml` 许可字段里，需 7A 解包 wheel 后核对内附 LICENSE/NOTICE。
4. **建议**：首次下载模式（不随仓库分发二进制）下，仓库 `THIRD_PARTY_NOTICES.md` 应新增"运行时（按需下载，不随仓库分发）"分节登记关键组件与义务；应用内必须提供可访问的许可证/第三方声明入口。若未来改为捆绑进安装包，则 LGPL/MPL 的源码可得义务升级为我方直接义务，需先完成合规方案。

## 2. 调查方法与口径

- 闭包解析脚本（Temp，可复现）：`<USER_HOME>\AppData\Local\Temp\opencode\runtime-closure2.cjs` → `runtime-closure.json`；许可抓取：`npm-licenses2.cjs` → `runtime-licenses2.json`。
- 方法：解析 0.2.2-rc.5 `pnpm-lock.yaml`（`importers` 398 / `snapshots` 1762），从 workspace importer `python/sdk-runtime` 做可达性遍历，得到 342 个 workspace importer、381 个 snapshot（missing=0），提取 370 个外部包名（364 个非 `@deepseek-ai` + 6 个 `@deepseek-ai/libreoffice-kit*`）。
- 许可取值：直接请求 `https://registry.npmjs.org/<name>/<version>` 的 `license` 字段（381/381 成功，0 失败）。**注意**：npm abbreviated packument（install-v1+json）不含 `license` 字段，不能用它取许可。
- 局限：
  - 锁文件包含所有平台（win/linux/darwin/arm/x64/wasm）的 optional 包，**单个 Windows x64 runtime 实际只含其中子集**；本清单统计的是"可能进入任一平台 runtime 的闭包"。
  - 0.3.0-rc.3 的版本/依赖可能已变化（例如 npm 上 `node-addon-require-builtin` 已有 0.1.10，而 0.2.2 锁文件是 0.1.9）。
  - 未解包 wheel/二进制，因此未核实内嵌 Node、ripgrep、LibreOffice 版本及其内附许可文本。

## 3. 许可分布总览（381 个版本条目）

| 许可表达式 | 条目数 | 备注 |
|---|---:|---|
| MIT | 255 | 主流，含 `@deepseek-ai/dsh` |
| Apache-2.0 | 69 | 含 `sharp`、`sherpa-onnx-node`、大量 `@aws-sdk`/`@smithy`/`@opentelemetry`/`@modelcontextprotocol` 传递依赖 |
| BSD-3-Clause | 15 | 含 `@deepseek-ai/node-addon-system` 及其平台包 |
| ISC | 14 | 宽松 |
| LGPL-3.0-or-later | 10 | 全部为 `@img/sharp-libvips-*@1.3.4` |
| MPL-2.0 | 6 | 全部为 `@deepseek-ai/libreoffice-kit*@0.2.3` |
| BSD-2-Clause | 3 | 宽松 |
| `Apache-2.0 AND LGPL-3.0-or-later` | 3 | `@img/sharp-win32-arm64/ia32/x64@0.35.5` |
| `Apache-2.0 AND LGPL-3.0-or-later AND MIT` | 1 | `@img/sharp-wasm32@0.35.5` |
| Python-2.0 | 1 | 宽松 |
| Unlicense | 1 | 宽松 |
| BlueOak-1.0.0 | 1 | 宽松（`tar` 系） |
| 0BSD | 1 | 宽松 |
| `(MIT OR CC0-1.0)` | 1 | `type-fest@4.41.0` |

**没有任何 `GPL-*`、`AGPL-*`、`SSPL-*` 条目。**

## 4. 关键组件明细（版本取 0.2.2-rc.5 锁文件；许可为 2026-12-23 npm 核实）

| 组件 | 锁文件版本 / 备注 | 许可（已核实） | 来源 / 引用 | 进入 runtime 的路径（本地 grep 0.2.2-rc.5） | 随分发需附带 |
|---|---|---|---|---|---|
| `@deepseek-ai/dsh`（dsh 本体） | npm `0.3.0-rc.3` 为 MIT；0.2.2-rc.5 锁文件为 `0.2.2-rc.5` | MIT | https://registry.npmjs.org/@deepseek-ai%2fdsh | 入口 | LICENSE 全文 + 版权声明 |
| Node.js（内嵌于 pkg 可执行文件；npm 路线要求系统 Node） | 0.3.0-rc.3 npm `engines`: `^24.22.3 \|\| >=26.13.1`；wheel 内嵌版本待 7A 解包 | MIT + 内附第三方许可（V8 BSD、OpenSSL Apache-2.0、libuv MIT、ICU Unicode 等） | https://github.com/nodejs/node/blob/main/LICENSE | wheel 可执行文件 / pkg | 完整 `LICENSE`（Node 含第三方列表） |
| ripgrep 可执行 sidecar（`*-rg` / `-rg.exe`） | 由 `@vscode/ripgrep@1.18.0` 携带 | ripgrep 本体 **MIT OR Unlicense**（双许可）；`@vscode/ripgrep` 包装 MIT | https://github.com/BurntSushi/ripgrep（COPYING: "dual-licensed under the Unlicense and MIT licenses"）；https://registry.npmjs.org/@vscode/ripgrep/1.18.0 | `packages/fs/tool-fs-search`、`packages/util/ripgrep` | 保留 MIT 版权/许可（或 Unlicense），二选一注明 |
| `sharp` | `0.35.5`（npm 最新 0.35.6） | Apache-2.0 | https://registry.npmjs.org/sharp/0.35.5 | `packages/attachment/attachment-local`、`packages/experimental/cua`、`cua-macos`、`packages/spill/spill-policy`、`apps/desktop`、`apps/web` | Apache-2.0 LICENSE + **NOTICE（若包内含）** |
| `@img/sharp-libvips-*`（libvips 原生库） | `1.3.4`（10 个平台包） | **LGPL-3.0-or-later** | https://registry.npmjs.org/@img/sharp-libvips-linux-x64/1.3.4 | 随 sharp 平台包 | LGPL-3.0 文本 + 源码链接 + 可替换/重链接说明 |
| `@img/sharp-win32-x64` / `-ia32` / `-arm64` | `0.35.5`（win-x64 unpacked 19,812,379 B，8 files） | `Apache-2.0 AND LGPL-3.0-or-later` | https://registry.npmjs.org/@img/sharp-win32-x64/0.35.5 | 随 sharp（Windows 实际使用） | Apache-2.0 LICENSE/NOTICE + LGPL 文本/源码链接 |
| `@img/sharp-wasm32` | `0.35.5` | `Apache-2.0 AND LGPL-3.0-or-later AND MIT` | https://registry.npmjs.org/@img/sharp-wasm32/0.35.5 | 随 sharp（可选） | 三者文本 |
| `koffi` | `3.1.1`（npm 最新 3.5.1） | MIT | https://registry.npmjs.org/koffi/3.1.1 | `packages/fs/fs-local`、`host/directory-picker-native`、`sandbox/sandbox-windows-acl`、`session/session-persistence-jsonl`、`subprocess/subprocess-local`、`win32-process`、`apps/desktop`、`apps/desktop-host` | MIT LICENSE |
| `node-pty` | `1.2.0-beta.15`（锁文件带 patch hash `9d300532…`；unpacked 26,877,238 B） | MIT | https://registry.npmjs.org/node-pty/1.2.0-beta.15 | `packages/subprocess/subprocess-local` | MIT LICENSE（本地 patch 需保留原声明；patch 内容待核对） |
| `esbuild` | `0.28.2`（锁文件存在，但**不在** runtime 闭包 370 个包名中，推断仅构建/开发期） | MIT | https://registry.npmjs.org/esbuild/0.28.2 | 仅 `packages/boot/hmr`、`vendor/hmr` 的 dev 侧 | 目前无需随 runtime 分发 |
| `@deepseek-ai/node-addon-system` | `0.1.2`（平台包：`-linux-x64`、`-linux-arm64`、`-darwin-arm64`） | BSD-3-Clause | https://registry.npmjs.org/@deepseek-ai/node-addon-system/0.1.2 | `packages/experimental/webworker-runtime`、`sandbox/sandbox-local`、`session/session-persistence-jsonl`、`shell/bash-sandbox`、`ssh/ssh-helper-runtime`、`apps/desktop`、`native/system` | BSD-3-Clause 文本（禁止用其名义背书） |
| `@deepseek-ai/libreoffice-kit`（+ `-wasm`/`-darwin-*`/`-win32-*`） | `0.2.3`（npm 最新 0.2.5；`-wasm` unpacked 152,367,411 B） | **MPL-2.0** | https://registry.npmjs.org/@deepseek-ai/libreoffice-kit/0.2.3；源码仓 https://github.com/deepseek-ai/dsh-libreoffice-kit | `packages/bundle/web-app`、`packages/document/office-kit` | MPL-2.0 文本 + MPL 覆盖文件源码获取方式（上游已公开源码仓） |
| `sherpa-onnx-node` | `1.13.8` | Apache-2.0 | https://registry.npmjs.org/sherpa-onnx-node/1.13.8 | `packages/experimental/speech-to-text-sensevoice` | Apache-2.0 LICENSE/NOTICE（模型文件许可另行核对） |
| `node-addon-require-builtin` | `0.1.9`（0.3.0-rc.3 期 npm 已有 `0.1.10`） | MIT | https://registry.npmjs.org/node-addon-require-builtin/0.1.9 | `packages/boot/app-boot`、`packages/boot/hmr`、`vendor/loader`、`apps/cli` | MIT LICENSE |
| `node-addon-native-custom-loader` | `0.1.9` | MIT | https://registry.npmjs.org/node-addon-native-custom-loader/0.1.9 | loader 链 | MIT LICENSE |
| `type-fest` | `4.41.0` | `(MIT OR CC0-1.0)` | https://registry.npmjs.org/type-fest/4.41.0 | 传递依赖 | 择一（MIT 或 CC0）附带 |

仓库内官方声明（已核实，master）：
- `THIRD_PARTY_NOTICES.md`（https://github.com/deepseek-ai/deepseek-harness/blob/master/THIRD_PARTY_NOTICES.md）注明：完整 npm 传递闭包见 `pnpm-lock.yaml`；`eslint-plugin-sonarjs`（LGPL-3.0-only）与 `lightningcss`（MPL-2.0）仅开发工具、不随制品分发；`@deepseek-ai/libreoffice-kit*`（MPL-2.0）通过按包身份接受的例外，源码/构建说明在 `dsh-libreoffice-kit` 仓库；`@deepseek-ai/node-addon-system` 为一等 BSD-3-Clause；`@anthropic-ai/claude-agent-sdk` 为 "SEE LICENSE IN README.md"，平台 payload 为 "SEE LICENSE IN LICENSE.md"；`dompurify` 为 `(MPL-2.0 OR Apache-2.0)`；`simple-icons` CC0-1.0；`tar` BlueOak-1.0.0。
- 上游目录 `docs` 的 Python SDK 文档注明：`deepseek-harness-runtime-bin` wheel 含 `dsh` 控制台命令与 `deepseek_harness_runtime` 模块（MIT，PyPI `License-Expression: MIT`）；`dsh plugin` 需要 `pnpm`（仅管理外部包时）；运行 SDK 不需要系统 Node.js。

## 5. 禁止 / 限制许可检查

| 检查项 | 结论 | 依据 |
|---|---|---|
| GPL-2.0 / GPL-3.0 / AGPL-3.0 / SSPL | **未发现**（npm 闭包 381 条中 0 条） | `runtime-licenses2.json`（2026-12-23） |
| LGPL-3.0-or-later | **存在**（10 + 4 个 sharp 组合包）；属弱 copyleft，不是仓库红线明列的 GPL/AGPL，但分发时须履行 LGPL 义务 | 同上 |
| MPL-2.0 | **存在**（6 个 libreoffice-kit 包）；文件级 copyleft | 同上；上游已归档例外决定 `.agents/notes/archived/architecture/2026-09-14-independent-libreoffice-kit.md` |
| 内嵌二进制（Node / ripgrep / LibreOffice / 模型） | **尚未完全核实**；Node=MIT+third-party，ripgrep=MIT/Unlicense，LibreOffice=MPL-2.0（经 kit 获取），sherpa-onnx 模型另有许可 | 需 7A 解包实际 wheel 后核对 LICENSE/NOTICE 与版本 |
| 上游 `pnpm-lock.yaml` 中的 dev-only GPL/LGPL | 仓库上游声明其不随制品分发（`eslint-plugin-sonarjs` 等）；**不得**把它们误登记为 runtime 组件 | 上游 THIRD_PARTY_NOTICES |

> 提醒：仓库规则（`legado-cross/AGENTS.md:39`）为"**禁止引入 GPL/AGPL 代码**；引入任何新依赖前检查许可并登记到 `THIRD_PARTY_NOTICES.md`"。若采用捆绑分发，`@img/sharp-*`（LGPL）与 `libreoffice-kit`（MPL）是否满足项目"禁 GPL/AGPL"的红线文字，建议由项目 owner 明确裁定；从字面看不含 GPL/AGPL，但含弱 copyleft。若需零弱 copyleft，只能裁剪相关插件/组件，或维持"用户直连官方源下载、不随仓库分发"的模式。

## 6. 各类许可的分发附带义务（实际需要做的事）

- **MIT / ISC / BSD-2 / BSD-3 / 0BSD / Unlicense / CC0 / BlueOak-1.0.0**：在分发副本中保留版权声明与许可文本；BSD-3 另不得用作者名背书。聚合形式提供（`THIRD_PARTY_NOTICES` + 可访问的完整 LICENSE 文本）即可。
- **Apache-2.0**（`sharp`、`sherpa-onnx-node`、大量 AWS/OTel 传递依赖）：保留 LICENSE 副本；若包内含 `NOTICE` 文件，必须在分发中保留其内容（可放 NOTICE 汇总文件）；若修改文件需注明变更。需 7A 核对 `sharp` 包内是否带 `NOTICE`。
- **MPL-2.0**（`libreoffice-kit*`）：保留许可证文本并在分发中告知源码位置（上游 `github.com/deepseek-ai/dsh-libreoffice-kit`）；如分发修改版，需公开被修改的 MPL 源文件。上游已承诺独立仓库公开源码/构建说明；采用官方未修改二进制 + 指向该仓库即可。
- **LGPL-3.0-or-later**（`libvips` 动态库在 `@img/sharp-*` 里）：随分发提供 LGPL-3.0 文本与版权声明、告知源码获取方式（libvips 项目官方源码 + sharp-libvips 的构建脚本）；允许用户替换该库（动态链接/可替换形式；sharp 以预编译 `.node` 内嵌 libvips 时需确认能否替换，若不能替换则需提供目标文件/重链接方式——这是捆绑分发时最需要法务确认的一点）。
- **内嵌 Node.js**：完整附带 Node `LICENSE`（其内含第三方组件许可）。
- **ripgrep**：二选一保留 MIT 或 Unlicense 文本（MIT 需保留 BurntSushi 版权与许可；Unlicense 需保留声明）。`@vscode/ripgrep` 包装的 MIT 亦需保留。
- **版权/商标**："DeepSeek"、"DeepSeek Harness" 名称与标识的商标使用不在 MIT 授权范围内（上游文档未见明确商标政策，需谨慎；不要暗示官方背书）。
- **遥测**：不属于许可义务，但属合规/隐私披露；见 `distribution-review.md`。

## 7. `THIRD_PARTY_NOTICES.md` 登记建议

在 `legado-cross/THIRD_PARTY_NOTICES.md` 末尾新增（保持现有"只列实际引入"的原则，注明是运行时按需下载）：

```markdown
## dsh 运行时组件（Wave 7，首次启动按需下载；不随本仓库分发二进制）

> 下列组件仅由应用在用户设备上从官方源（PyPI `deepseek-harness-runtime-bin` / npm `@deepseek-ai/dsh`）
> 按需下载，不进入本仓库/安装包；首个版本以下载物内附 LICENSE/NOTICE 为准。
> 应用内「关于 → 第三方声明」亦展示本节内容。

| 名称 | 解析版本 | 用途 | 许可 | 来源 | 分发附带义务 |
|---|---|---|---|---|---|
| DeepSeek Harness (dsh) | 0.3.0-rc.3（PyPI runtime wheel 0.3.0rc2） | 本地 Agent 运行时 | MIT | github.com/deepseek-ai/deepseek-harness | MIT LICENSE 全文、版权声明 |
| Node.js（内嵌于 runtime 可执行文件） | 待 7A 解包确认 | dsh 的 JS 运行时 | MIT + 第三方（V8/OpenSSL/libuv/ICU 等） | nodejs.org | Node LICENSE |
| ripgrep | 随 @vscode/ripgrep 1.18.0 | 全文搜索 | MIT OR Unlicense | github.com/BurntSushi/ripgrep | 保留所选许可声明 |
| sharp | 0.35.5（0.3.0 可能更新） | 图片处理 | Apache-2.0 | github.com/lovell/sharp | LICENSE + NOTICE |
| libvips（@img/sharp-libvips-* / @img/sharp-win32-x64） | 1.3.4 / 0.35.5 | sharp 原生图像库 | LGPL-3.0-or-later（win 包为 Apache-2.0 AND LGPL-3.0-or-later） | github.com/libvips/libvips | LGPL-3.0 文本、源码链接、可替换说明 |
| koffi | 3.1.1 | FFI | MIT | github.com/Koromix/koffi | MIT LICENSE |
| node-pty | 1.2.0-beta.15 | 伪终端 | MIT | github.com/microsoft/node-pty | MIT LICENSE |
| @deepseek-ai/node-addon-system | 0.1.2（Linux/macOS 平台包） | 系统 primitives | BSD-3-Clause | github.com/deepseek-harness/deepseek-harness | BSD-3 文本 |
| @deepseek-ai/libreoffice-kit（含平台包） | 0.2.3 | Office 文档处理 | MPL-2.0 | github.com/deepseek-ai/dsh-libreoffice-kit | MPL 文本 + 源码位置 |
| sherpa-onnx-node | 1.13.8 | 语音（若启用） | Apache-2.0 | github.com/csukuangfj/sherpa-onnx | LICENSE + NOTICE（模型另核） |
| 其他 npm 传递依赖 | 见 0.2.2-rc.5 锁文件解析（381 条） | — | MIT / Apache-2.0 / BSD / ISC 等（无 GPL/AGPL） | registry.npmjs.org | 保留各自 LICENSE/NOTICE |

说明：0.3.0-rc.3 的最终版本清单以 7A 实际下载的制品及解包许可文件为准，更新本表时以「版本 → 许可」实测为准。
```

## 8. 需 7A 实测 / 待核实

- [ ] 解包 `deepseek-harness-runtime-bin-0.3.0rc2-py3-none-win_amd64.whl`（87.0 MB）：列出 wheel 内所有 LICENSE/NOTICE，确认 `dsh` 版本是否为 0.3.0-rc.2、内嵌 Node 版本、ripgrep 版本、是否存在 `libreoffice-kit` 平台包与 libvips 实际文件。
- [ ] 确认 0.2.2-rc.5 锁文件与 0.3.0-rc.3 的实际差异（`node-addon-require-builtin` 0.1.9→0.1.10、sharp 0.35.5→0.35.6、koffi、node-pty 等）；若能拿到 0.3.0-rc.3/rc.4 的锁文件或解包后的依赖清单，重跑闭包解析。
- [ ] 确认 `@img/sharp-*` 预编译 `.node` 中 libvips 是否可被用户替换（决定 LGPL 义务是否满足）。
- [ ] 确认 `sharp`、`sherpa-onnx-node` 包内是否带 Apache `NOTICE` 文件。
- [ ] 确认 `node-pty` 的锁文件 patch（`9d300532…`）内容及是否修改源文件。
- [ ] 确认 `libreoffice-kit` 的 LibreOffice payload 许可以及是否附带源码提供说明。
