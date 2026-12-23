# Wave 7 — dsh runtime 分发方式与 Android 分发合规初评（Distribution Review）

- 任务：W7.0 / 7B（分发与许可调查，@co-librarian）
- 日期：2026-12-23（在线数据均为该日抓取）
- 关联文档：`docs/evidence/wave-7/runtime-license-inventory.md`
- 说明：0.2.2-rc.5 源码仅作只读参考，**不能替代 0.3.0-rc.3 及官方发布信息**；实际下载与端到端验证由并行 7A 负责。

## 0. 结论摘要（先行）

| 问题 | 结论 | 要点 |
|---|---|---|
| 官方 Windows x64 runtime 是否存在、如何获取？ | **存在，但版本滞后**：官方预构建的 Windows x64 独立 runtime 是 PyPI `deepseek-harness-runtime-bin` 的 `...win_amd64.whl`，**最新 0.3.0rc2**（2026-12-15，87.0 MB，含 sha256）；**0.3.0-rc.3 没有对应的预构建 runtime wheel**（截至 2026-12-23）。0.3.0-rc.3 的获取途径仅有：npm `@deepseek-ai/dsh@0.3.0-rc.3`（需系统 Node `^24.22.3 \|\| >=26.13.1` + 从 npm 装 98 个直接依赖）；或官方 Desktop 安装包（公开下载 URL 未在仓库文档中核实）。GitHub Releases 只有源码包 + attestation，无二进制。 | 见 §2 |
| 闭包含否禁限许可组件？ | **不含 GPL/AGPL/SSPL**。含弱 copyleft：MPL-2.0（`@deepseek-ai/libreoffice-kit*` 6 包）、LGPL-3.0-or-later（`@img/sharp-libvips-*` 10 包 + sharp win/wasm 组合包）。详见许可清单。 | 见 `runtime-license-inventory.md` |
| 首次启动从官方源下载、不随仓库分发二进制，是否可接受？ | **许可层面：可接受（有条件）**。不构成我方再分发时义务最小，但需：只指官方源、固定版本 + 校验摘要（sha256/integrity）、下载后保留上游 LICENSE/NOTICE、应用内提供声明入口、不自行镜像/重打包；遥测默认关或显式披露。若改成"捆绑进安装包"，义务升级（尤其 LGPL 可替换性与 MPL 源码），需先完成合规方案。 | 见 §4 |
| Android PRoot / rootfs 合规 | **当前"打包 PRoot + Ubuntu rootfs + dsh runtime"形态：阻塞**。PRoot（termux/proot）= GPL-2.0；Ubuntu Base 再分发受 Canonical 商标/IPRights 政策约束（不得修改、软件标题不得用 Ubuntu 商标），rootfs 内含大量 GPL 组件触发源码提供义务；Termux 相关组件为 GPLv3/GPL-2.0/MIT 混合；仓库红线禁 GPL/AGPL。**技术可行 ≠ 可分发**。若改为"不打包 PRoot/rootfs/runtime，由用户自行安装"则不构成我方向用户分发这些组件，风险显著下降（但需审查脚本与宣传是否构成变相分发/规避）。 | 见 §5 |

---

## 1. 官方发布渠道与制品总览（2026-12-23 核实）

### 1.1 npm `@deepseek-ai/dsh`（CLI 本体，MIT）

来源：https://registry.npmjs.org/@deepseek-ai%2fdsh

| 字段 | 0.3.0-rc.2 | **0.3.0-rc.3（目标）** | 0.3.0-rc.4（latest） |
|---|---|---|---|
| `license` | MIT | **MIT** | MIT |
| `engines.node` | `^24.22.3 \|\| >=26.13.1` | **`^24.22.3 \|\| >=26.13.1`** | `^24.22.3 \|\| >=26.13.1` |
| `bin` | `dsh: lib/bin.js` | 同左 | 同左 |
| tarball | `https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.2.tgz` | `https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz` | `https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz` |
| `dist.integrity` | `sha512-BJ0uIr5IzKTt3ngON6wwzl1SNTTmU4PMFmPO3lpaxOGgfk7Mrk765Xie+Wptmm7lK9wWVs004+iVaTmuPkAM/A==` | **`sha512-ASBp5S7iLwPiXq4F2ieQm7dxuXJllid2BcKgxkI2kkOUBIZBXbXblhIBP44Oes+Uq/j5189J6/nIPgcXTNPxUA==`** | `sha512-oFCpk2UMNSwwVECCq7HIbOD7zwg7z9CXkaDKXhUd00AdsE7fG6WFd4P32AN+qmO+uwvloK5QqHMReu1823p37Q==` |
| `dist.unpackedSize` | 10,865,071 B | **10,885,572 B** | 10,885,572 B |
| `dist.fileCount` | 837 | **843** | 843 |
| 直接依赖数 | 98 | **98** | 98 |
| 发布时间（UTC） | 2026-12-14T08:54:51Z | **2026-12-16T08:47:19Z** | 2026-12-17T12:17:16Z |
| dist-tags | — | — | `latest` / `next` = 0.3.0-rc.4；`alpha` = 0.3.0-alpha.1 |

要点：npm 包**不是**独立可执行文件——需要系统 Node（`^24.22.3 || >=26.13.1`）并联网从 npm registry 解析安装 98 个直接依赖（含大量传递依赖与平台 optional 包）。安装即构成**再分发**吗？我方只是在用户设备上执行 `npm install` 让用户从 npm registry 获取，不属于我方向用户分发二进制；但若我方预装/缓存/镜像 tarball 并随包下发，则成为再分发方。

### 1.2 PyPI `deepseek-harness-sdk`（Python SDK，MIT）

来源：https://pypi.org/pypi/deepseek-harness-sdk/json

- 最新版本：`0.3.0rc2`（2026-12-15T15:50:33Z），**没有 0.3.0rc3**。
- 唯一文件：`deepseek_harness_sdk-0.3.0rc2-py3-none-any.whl`，size **25,985 B**，sha256 `26539a9fdadfe8bd1335c660603f4f87714dac985fb54ae31fe5bff335138310`。
- Wheel METADATA（已解包核对，26 KB 小文件）：
  - `License-Expression: MIT`，`Requires-Python: >=3.10`
  - `Requires-Dist: deepseek-harness-runtime-bin==0.3.0rc2`
  - `Requires-Dist: pydantic<3,>=2.12`
  - 说明：安装 `deepseek-harness-sdk` 会安装**同版本**的 `deepseek-harness-runtime-bin` 平台 wheel；SDK 用 `--profile sdk` 启动内置 `dsh`（支持 `profile="sdk-preset"`，`sdk-minimal` 为精简 profile）；每次启动必须显式传入 `dsh_home` 或非空 `DSH_HOME`，**绝不隐式读取 `~/.dsh`**。
- PyPI JSON 仅提供 per-file `sha256`；未见独立的 `SHA256SUMS` 文件（PEP 740 attestation 未核实）。

### 1.3 PyPI `deepseek-harness-runtime-bin`（打包好的 dsh runtime，MIT）

来源：https://pypi.org/pypi/deepseek-harness-runtime-bin/json 、版本 JSON `https://pypi.org/pypi/deepseek-harness-runtime-bin/0.3.0rc2/json`

- 最新版本：`0.3.0rc2`（该包只发布 wheel，不发布 sdist；**截至 2026-12-23 无 0.3.0rc3 / 0.3.0rc4**）。
- `requires_dist`: 无（独立包）；`Requires-Python: >=3.10`；`License-Expression: MIT`。
- 平台支持（wheel 简介原文）：Published targets are **Linux x64, Linux arm64, macOS arm64, macOS x64, and Windows x64**. No Windows arm64 wheel is published.
- 产物形态：把普通 `dsh` CLI 及其"closed Node dependency tree"打包进原生可执行文件（pkg 风格），**无需系统 Node.js**。安装后提供 `dsh` 控制台命令与 `deepseek_harness_runtime` Python 模块。
  - 可执行文件名：`deepseek-harness-sdk-runtime-<platform>-<arch>`（Windows 带 `.exe`），位于模块 `runtime/` 目录。
  - 附带 sidecar：Linux/macOS 有 `-rg`（ripgrep），Windows 有 `-rg.exe`；macOS 另有 `-spawn-helper`（node-pty）。
  - wheel 内另有 `<platform>-<arch>/downloads.json`；Office skills 打在可执行文件内。
  - `dsh` 包装命令要求非空 `DSH_HOME`，不回退 `~/.dsh`。
  - 可选下载（默认不自动下载）：CPython、authoring libraries、standalone Node、pnpm、完整 Office sidecar；`download_office()` / `download_primary_runtime()` 显式触发；资源下载校验 archive hash；`DSH_RESOURCE_CACHE` 默认 `~/.cache/deepseek-harness/resources`。
  - 文档（`python/sdk-runtime/README.md`）明确：下载遵循 Harness 代理策略、**锁定上游 URL、无 registry/mirror 覆盖**（"locked upstream URLs without a registry or mirror override"）。

`0.3.0rc2` 全部 5 个 wheel（`urls[].url` 由 PyPI JSON 给出；文件名中的 `py3-none-` 平台 tag 如下）：

| 平台 | 文件名 | 大小 (B) | 大小 (MB) | sha256 |
|---|---|---:|---:|---|
| Windows x64 | `deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl` | 91,234,085 | 87.0 | `869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c` |
| Linux x64 | `deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_x86_64.whl` | 101,623,730 | 96.9 | `3f51e90feff92d57b19ddc9a4efbd353c03fef077c4541cc7a6f51ae2c9d44a6` |
| **Linux arm64**（Android PRoot 相关） | `deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_aarch64.whl` | 103,499,228 | 98.7 | `b6225ac93026a9ca7099cf0b16a14334d1204f22bf60c51b7424cf880d118361` |
| macOS arm64 | `deepseek_harness_runtime_bin-0.3.0rc2-py3-none-macosx_14_0_arm64.whl` | 95,847,530 | 91.4 | `cbfe724a8e6a7a1e8b414cd9e92581e6b0810669642677f08cfaf698b8708bbd` |
| macOS x64 | `deepseek_harness_runtime_bin-0.3.0rc2-py3-none-macosx_14_0_x86_64.whl` | 99,242,924 | 94.6 | `2f37eb8bbefbf6a79a3ddbe40eb0304b800b4490125d149f96c8952a8d50bd78` |

上传时间：2026-12-15T14:54:05Z ～ 14:54:30Z。

**Windows x64 结论**：
- ✅ 官方存在的 Windows x64 预构建 runtime：PyPI `deepseek-harness-runtime-bin` `0.3.0rc2` 的 `win_amd64` wheel（87.0 MB）。
- ⚠️ **版本错位**：目标 `0.3.0-rc.3` 没有对应的 runtime wheel（只有 `0.3.0rc2`，对应 dsh `0.3.0-rc.2`）。若要 0.3.0-rc.3 的 runtime，目前只能走 npm + 系统 Node 路线（或官方 Desktop 安装包，下载地址待确认，见下）。
- ✅ 摘要可获得：PyPI JSON 提供每个文件的 `digests.sha256`；npm 提供 `dist.integrity`（sha512）；两者均可用于下载后校验。

### 1.4 GitHub Releases 与官方 Desktop 安装包

- 仓库：https://github.com/deepseek-ai/deepseek-harness
- Releases tag：`dsh-v0.3.0-rc.4`、`dsh-v0.3.0-rc.3`、`dsh-v0.3.0-rc.2`、`dsh-v0.3.0-rc.1`、`dsh-v0.3.0-alpha.1`、`dsh-v0.2.3-alpha.1..4`、`dsh-v0.2.2-rc.5` 等。
- `dsh-v0.3.0-rc.3`（tag 时间 2026-12-16T06:24:43Z）与 `dsh-v0.3.0-rc.4` 的 expanded assets（https://github.com/deepseek-ai/deepseek-harness/releases/expanded_assets/dsh-v0.3.0-rc.3）**仅有**：`Source code (zip)`、`Source code (tar.gz)`、`Release attestation (json)`。**没有任何预编译 runtime / 桌面安装包 / 便携包资产**。
- Desktop：官方 `apps/desktop` 是 Electron 外壳，内置 `dsh` 与生产依赖（`resources/app.asar/dsh`）、桌面端使用 `$DSH_HOME/profiles/desktop`、NSIS Windows 安装器/签名/更新 feed（`.yml`）。但 README（https://github.com/deepseek-ai/deepseek-harness/blob/master/apps/desktop/README.md）没有给出公开下载 URL，只指向 `apps/desktop/publishing/README.md` 说明发布/固定下载链接/更新 feed 的内部流程。
  - **状态：未证实**（无法确认官方 Desktop 安装包是否公开下载、下载 URL、版本、摘要阈值）。需 7A 或产品侧在官网/文档站确认；`websearch` 调用当天失败（"Unable to search the web"）。

### 1.5 官方文档对离线 / 自托管 / 镜像的说明

- 文档站：https://deepseek-harness.github.io/deepseek-harness/ （VitePress，默认 zh-CN；根 HTML 为 SPA 壳，无下载链接）。
- 已核实页面：`docs/user/guide/python-sdk.md`、`network-proxy.md`、`providers.md`、`quickstart.md`、`public-deployments.md`、`plugin-market.md` 等（guide 页面清单来自站点 hash map）。
- **未发现**：
  - 离线安装包/离线镜像/私有 registry 的自托管安装说明；
  - 官方对 npm 包或 runtime wheel 的镜像（mirror）或 registry 覆盖开关；
  - 官方 `SHA256SUMS` 下载页或签名下载页（PyPI JSON 只提供每文件 sha256；npm 提供 integrity；GitHub release 有 attestation JSON，但仅覆盖源码 tag）。
- 已核实的相关说明：
  - `python/sdk-runtime/README.md`：资源下载"locked upstream URLs without a registry or mirror override"；`DSH_RESOURCE_CACHE` 可重定向缓存根目录；下载遵循 Harness 代理策略（`HTTPS_PROXY` 等）。
  - `docs/user/guide/public-deployments.md` 只讲把 `dsh --profile web` 通过反向代理对外发布（`--public-url`、`--trusted-host`、TLS），与"离线/镜像安装"无关。
- **推断**：官方当前不提供离线/自托管分发方案；自建镜像/私有源属于**第三方再分发**，我方须自行履行全部许可义务（见 §4），官方不支持也不背书。
- 公开部署示例链接：`https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/user/guide/public-deployments.md`（页面存在；raw 抓取时显示 404，系文档分支/重定向所致，以站点为准）。

---

## 2. Node 版本、`--profile sdk`、`DSH_HOME`、遥测（已核实，均来自官方文档/元数据）

| 项 | 事实 | 来源 |
|---|---|---|
| Node 版本要求（npm 路线） | `engines.node = "^24.22.3 \|\| >=26.13.1"`（0.3.0-rc.2/rc.3/rc.4 相同） | npm registry 版本元数据 |
| Node 要求（runtime wheel 路线） | wheel 内嵌 Node（原生可执行文件），**无需系统 Node**；具体内嵌版本需 7A 解包确认 | PyPI runtime-bin 描述；`python/sdk-runtime/README.md` |
| Python 版本 | SDK 与 runtime-bin 均 `Requires-Python >=3.10` | PyPI 元数据 |
| `--profile sdk` 是否受支持 | **支持**。`sdk` 是标准完整 profile（含 subagents/Agent Teams、slash 命令、权限预设 `read-only`/`workspace-write`/`danger-full-access`、默认工具全集）；`sdk-minimal` 是精简 standalone profile（无文本文件工具、无 settings、无 managed credentials、无 OTel 遥测、无 Web 工具、无 subagents）；`sdk-preset` 为按 Web 应用 agent 预设组装。SDK 自身用 `sdk` 或 `sdk-minimal` 启动；本地 0.2.2-rc.5 源码已含 `packages/bundle/sdk-minimal` | PyPI SDK wheel METADATA（0.3.0rc2）；`docs/user/guide/python-sdk.md`；`packages/bundle/sdk-minimal/package.json` |
| `DSH_HOME` 重定向 | **支持**。`DSH_HOME` 指定所有 profile/插件/凭证/会话/设置的根目录；SDK 与 runtime wheel 的 `dsh` 包装命令**要求非空 `DSH_HOME`，绝不回退 `~/.dsh`**；`$DSH_HOME/.env`（默认 `~/.dsh/.env`）可放代理等环境变量。Desktop 的本地设置文件在 `%APPDATA%\@deepseek-ai\dsh-desktop\desktop\settings.json`，**不受** `DSH_HOME` 重定向（卸载规则中明确 Home 不被触碰） | PyPI runtime-bin 描述；`docs/user/guide/python-sdk.md`；`docs/user/guide/network-proxy.md`；`apps/desktop/README.md` |
| 遥测 / 数据上传（默认） | `DSH_TELEMETRY_MODE` 未设置或为空时默认 **`FEEDBACK,PRODUCT`**（会话反馈上传 + 产品分析）；另有 OTel 遥测（`sdk-minimal` 明确不含 OTel 遥测） | `docs/user/guide/network-proxy.md`；`docs/user/guide/python-sdk.md` |
| 关闭方式 | `DSH_TELEMETRY_DISABLED=1` 或 `DSH_TELEMETRY_MODE=DISABLED`（启动前设置，文档原文"to stop both Session uploads and product analytics"）；`DSH_TELEMETRY_MODE=FEEDBACK`（原 `FEEDBACK_ONLY`）或 `PRODUCT` 可分别选择 | `docs/user/guide/network-proxy.md` |
| 会话日志上传（默认开启） | `session-log-deepseek` 默认随 DeepSeek 模型请求上传未被接受的日志事件，每次请求最多 `maxBytes` = 8 MiB；在 profile patch 中设 `session-log-deepseek.enabled: false` 关闭。`sdk-minimal` 也包含该 contributor | `docs/user/guide/python-sdk.md`（0.3.0 master） |
| Desktop 更新检查（附带） | 更新 feed 请求会带 `x-client-device-id`、`x-client-version` 等非秘密 header（属隐私披露项，非许可项） | `apps/desktop/README.md` |

> 对产品的建议（与许可无关但需并行处理）：首次启动前默认设置 `DSH_TELEMETRY_DISABLED=1`（或至少在 UI 中显式征求同意），并在隐私说明中列明"与 DeepSeek 的模型请求本身不可避免会发送提示词/上下文"这一点。

---

## 3. 许可分析：首次下载 vs 捆绑分发

### 3.1 模式 A：首次启动从官方源下载 runtime 到用户设备（不随仓库/Git 分发二进制）

**许可结论：可接受（有条件）**。

理由：MIT/BSD/Apache-2.0/ISC 等宽松许可允许"由用户自行从官方渠道获取"；当**我方不复制、不镜像、不再分发**受版权保护的二进制时，不触发再分发者的义务（不承担 Apache NOTICE 传播、MPL/LGPL 源码提供等**分发**义务）。但我方仍应做到：

1. **只指向官方源**：`pypi.org` / `files.pythonhosted.org`（经 PyPI JSON API 获取 `urls[].url`）或 `registry.npmjs.org`；**不要**自建镜像、不要缓存后转发给其他用户、不要重打包 wheel。
2. **固定版本 + 校验摘要**：
   - 请求 `https://pypi.org/pypi/deepseek-harness-runtime-bin/<version>/json` → 选 `win_amd64` 条目 → HTTPS 下载 `urls[].url` → 校验 `digests.sha256` 与内置/预期的哈希一致（防降级/替换）；
   - 或 npm：校验 `dist.integrity`（sha512，`npm install` 自带）/ 固定 exact version（`0.3.0-rc.3`，无 `^`）。
   - 建议把版本/哈希白名单随应用发布；升级时重新核对并更新文档。
3. **保留上游许可文件**：下载后不要删除 wheel 内的 `*.dist-info/licenses/LICENSE`（SDK 已核实 wheel 内含 `LICENSE`，1065 B）；解压出的 runtime 若带 LICENSE/NOTICE 应一并保留在缓存中。
4. **向用户提供许可声明入口**：应用"关于"页/首次运行时展示 `THIRD_PARTY_NOTICES`（含 dsh 的 MIT 文本、Node LICENSE、第三方清单）和远程源码/许可链接；满足"用户何时获得许可声明"——建议在**首次下载前或下载后首次启动时**以可访问方式给出，而非仅存在于仓库。
5. **不下载/不捆绑 GPL 组件**：本模式不涉及 PRoot 等（见 §5）。
6. **披露弱 copyleft 组件**：即使不是我方再分发，也应在声明中列出 libvips（LGPL-3.0-or-later）与 libreoffice-kit（MPL-2.0）及其源码链接，避免用户侧合规疑问。
7. **遥测**：默认关闭或显式告知（见 §2）。
8. **版本策略**：截至 2026-12-23，若坚持 0.3.0-rc.3，官方**没有**同版本 runtime wheel；要么降到 `deepseek-harness-runtime-bin==0.3.0rc2`（对应 dsh 0.3.0-rc.2）并记录版本，要么走 npm 路线（需用户环境有 Node `^24.22.3 || >=26.13.1` 并允许 98+ 依赖的 registry 安装——对外分发体验与合规面更重），或等官方发布 0.3.0rc3/rc4 的 runtime wheel。

### 3.2 模式 B：把 runtime 捆绑进安装包 / 提交进仓库

**许可结论：可行（有条件），但义务显著加重，现阶段不推荐**。

差异对比：

| 维度 | A：首次从官方源下载 | B：捆绑进安装包 |
|---|---|---|
| 再分发者身份 | 否（用户自己从官方获取） | **是**（我方/安装包发布方） |
| MIT/BSD/ISC 义务 | 建议披露 | 必须随分发附带版权与许可全文 |
| Apache-2.0 NOTICE | 不适用（建议披露） | 必须传播包内 NOTICE；修改文件需标注 |
| MPL-2.0（libreoffice-kit） | 不适用 | 必须提供 MPL 文本 + 源码可得（上游仓库公开即可，但仍需明确指引） |
| LGPL-3.0-or-later（libvips） | 不适用 | 必须提供 LGPL 文本、源码链接，并保证用户可替换/重链接（若 libvips 被静态嵌入 `.node`，需提供目标文件/重链接方式，法务风险高） |
| 内嵌 Node LICENSE / ripgrep 许可 | 建议披露 | 必须附带 |
| 体积/分发 | 应用包小；首次需网络（~87 MB） | 安装包 +87 MB 起，且需处理各平台 |
| 更新与审计 | 官方源升级；我方只需更新哈希白名单 | 每次升级都需重新做依赖审计、重新打包、重新核对许可 |
| 仓库规则（禁 GPL/AGPL） | 不引入仓库 | 仍无 GPL/AGPL，但含 LGPL/MPL，需 owner 对"弱 copyleft 是否允许进入安装包"裁定 |
| 离线可用性 | 需要一次联网 | 开箱即用 |

**若选模式 B 的前提条件**：补齐 `THIRD_PARTY_NOTICES` + 所有 LICENSE/NOTICE 文本 + LGPL 可替换性方案与法务确认 + MPL 源码提供方式 + 升级重审计流程 + 安全更新通道；建议作为离线需求出现后再评估，并有限采用（例如只捆绑 runtime 而仍不捆绑 GPL 组件）。

### 3.3 下载器本身的许可与合规注意

- 自研下载器代码属我方自有；不要在下载器里内嵌任何第三方二进制或源码（否则触发再分发）。
- 指向官方 URL 时**不要**绕过 PyPI 的文件哈希校验；若通过第三方 CDN/代理下载（企业环境常见），需说明代理可能替换文件的风险，且 sha256 必须仍然校验通过——校验通过则内容等同于官方文件。
- 不要抓取/解析 npm registry 上非官方的 `@deepseek-ai/*` 仿冒包；包名与来源写死，禁止用户可控的 registry 替换（除非明确标注自担风险）。
- 用户协议/隐私政策中说明下载内容来自第三方（DeepSeek Harness 项目）、适用其 MIT 许可与第三方许可，以及数据会发送给模型提供方。
- 下载失败/哈希不匹配时应拒绝运行并提示，禁止降级到未校验制品。

---

## 4. Android PRoot / rootfs 分发合规初评

> 前提假设：方案是"App 内自带（或首次下载后解压到私有目录）Ubuntu 24.04 rootfs + PRoot 执行 `dsh`（Linux arm64）"。以下为初评，**非正式法律意见**。

### 4.1 各组件许可与义务（已核实）

| 组件 | 许可（核实结果） | 来源 | 打包分发时的义务 |
|---|---|---|---|
| **PRoot**（`termux/proot`） | **GPL-2.0**（`COPYING` 为 "GNU GENERAL PUBLIC LICENSE Version 2, June 1991"，版权方 STMicroelectronics；README 注明为 proot-me/PRoot 的 Termux 补丁版本） | https://github.com/termux/proot/blob/master/COPYING 、`README.md` | 分发 PRoot 二进制/补丁版 → 必须提供**对应源码（含修改、补丁、构建脚本）** + GPL-2.0 文本 + 版权声明；不得附加额外限制。GPL-2.0 无 GPLv3 式"安装信息"条款，但若与 App 同一进程/链接（而非独立可执行文件）则可能被认定为衍生作品，闭源 App 与 GPL-2.0 不兼容。即便是独立进程、仅在 APK 中"聚合"，也需法务确认；**而且仓库红线直接禁止引入 GPL 代码**（`legado-cross/AGENTS.md:39`）。 |
| **Ubuntu Base 24.04 rootfs**（arm64） | Ubuntu 是聚合作品，各包各自许可（含 GPL-2.0/3.0、LGPL、MIT 等）；Canonical IPRights Policy（2015-07-15，CC-BY-SA 3.0 UK）对再分发/修改/商标作规定 | https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/ ；https://canonical.com/legal/intellectual-property-policy | ① **未修改**的 Ubuntu 可再分发（"You can redistribute Ubuntu, but only where there has been no modification to it."）；② 修改版若关联商标需 Canonical 批准/认证，否则**移除并替换商标、重编译源码**；③ rootfs 内含大量 GPL 程序（bash、coreutils、dpkg、apt、tar 等），随 rootfs 分发即需履行各 GPL 组件的**源码提供义务**（随附源码或有效书面要约，且须是对应版本；实际通常靠指向 Ubuntu/Launchpad 的对应版本源码包，但"随附 vs 链接"是否充分需法务确认）；④ 商标：不得在软件标题/图标/宣传中使用 "Ubuntu" 商标暗示关联或背书（"You cannot use the Trademarks in software titles."）；⑤ 仅作兼容性说明（"runs Ubuntu 24.04"）一般不构成商标使用，但需避免暗示官方背书。 |
| **Ubuntu Base 具体制品** | 24.04.5 (Noble Numbat) arm64：`ubuntu-base-24.04.5-base-arm64.tar.gz`，size ≈ 29 MB（2026-09-08），sha256 `a91d5a93010193712d346d761372b7c9db6dfcf093893161c64ca107f05914f2`（与 `SHA256SUMS` 一致；同目录有 `SHA256SUMS.gpg`） | 同上 | 若首次下载：固定版本 + 校验 sha256；不修改 rootfs 可降低 IPRights 风险；若预置软件包/改配置则成为修改版，需移除商标/重编译相关部分（不现实），建议永远用未修改的官方 rootfs 并在其上叠加用户态内容。 |
| **Termux 组件** | `termux-app` GPLv3-only（`terminal-view`/`terminal-emulator` 例外 Apache-2.0；`termux-shared` 库 MIT，但 `com/termux/shared/termux/*` 为 GPLv3-only，`file/filesystem/*` 部分 GPLv2-only with Classpath exception，`StreamGobbler.java` Apache-2.0）；`termux/proot-distro` = GPL-3.0-only；`termux-packages` 构建基础设施 Apache-2.0，但各包补丁随包许可 | https://github.com/termux/termux-app/blob/master/LICENSE.md 、`termux-shared/LICENSE.md` ；https://github.com/termux/proot-distro ；https://github.com/termux/termux-packages/blob/master/LICENSE.md | **不要复用/打包 Termux app 代码**（GPLv3 传染且与仓库红线冲突）。若仅从 `termux/proot-distro` 抄脚本/配置也会触发 GPL-3.0。若自己写 PRoot 调用壳而不复制其代码，仍受 PRoot GPL-2.0 约束。 |
| **dsh runtime（Linux arm64）** | 官方存在 `deepseek-harness-runtime-bin` `0.3.0rc2` `manylinux_2_28_aarch64` wheel（98.7 MB，sha256 `b6225ac93026a9ca7099cf0b16a14334d1204f22bf60c51b7424cf880d118361`）；MIT + 内嵌 Node + LGPL（libvips）/MPL（libreoffice-kit）等 | §1.3；runtime-license-inventory | ① **首次下载**：在 PRoot 的 Ubuntu 内由用户/应用从 PyPI 获取官方 wheel（pip 或直接下载 + 校验 sha256），我方不复制分发 → 义务最小；② **App 内打包**：我方成为再分发者，需履行全部义务（含 LGPL/MPL），且仓库红线/安装包合规再评估；③ 官方平台列表只列 "Linux arm64"，**不代表支持 Android/PRoot**（需 7A 实测 glibc≥2.28 = Ubuntu 24.04 的 glibc 2.39 满足、arm64 匹配，但 pkg 二进制依赖的 syscalls/seccomp/io_uring/namespace 等在 PRoot 下可能失败）。 |
| **社区对照 dsh-Go** | 核心 **AGPL-3.0**（`sdk/`、`examples/` MIT；`THIRD_PARTY_NOTICES.md`；品牌素材不在 AGPL 内，`ASSETS.md`）。Android 端在 Ubuntu 环境内打包 DSH 0.3.0-rc.2（arm64 APK）；`runtime/build-runtime.sh arm64-v8a` | https://github.com/ccch1mneyyy/dsh-go | **只可作架构/文档参考，绝不能复制其代码**（AGPL 与仓库红线冲突；复制代码会使我方承担 AGPL 源码义务）。其做法说明：社区项目选择 AGPL 来"接住"移动端分发的 copyleft 摩擦（整包源码公开）；若我方用闭源许可发布同类产品，风险不可照搬。 |

### 4.2 结论

1. **"技术可行 ≠ 可分发"**：PRoot 在 Android 上能跑起来（Termux 生态已证明）不等于我方可以把 PRoot + Ubuntu rootfs 打进 APK 或被许可分发。
2. **当前"打包 PRoot + rootfs + runtime"形态：阻塞（Blocked）**。
   - 阻塞项 1：PRoot 是 GPL-2.0；仓库红线禁止 GPL/AGPL 代码，且闭源 App 打包 GPL 存在衍生作品风险；即便走"聚合"也需提供完整对应源码并做法律评估。
   - 阻塞项 2：Ubuntu rootfs 未修改再分发可以，但一旦我们定制（预装 dsh/Node/工具、裁剪包）即属修改版 → 触发 Canonical 商标/重编译要求；且 rootfs 内的 GPL 程序要求源码提供。
   - 阻塞项 3：Termux 相关代码（termux-app GPLv3、proot-distro GPL-3.0）不可复用。
   - 阻塞项 4：dsh runtime 平台声明为 Linux arm64，不含 Android 官方支持；且 LGPL/MPL 组件在打包模式下义务加重。
3. **可接受（有条件）的替代形态**：
   - 形态 A1：**不打包** PRoot/rootfs/dsh；只提供"引导文档/脚本"，由用户在 Termux（用户自行从 F-Droid/GitHub 安装）+ `proot-distro`（用户自行安装）里自行搭建 Ubuntu 并 `pip install deepseek-harness-sdk`（用户自行获取官方 wheel）。我方不分发 P/rootfs/Termux 组件 → 许可风险显著降低，但需避免脚本自动下载并重打包 PRoot/rootfs 而变相成为分发者；同时产品体验/支持成本上升。
   - 形态 A2：若必须开箱即用，需法务先行，逐项解决 §4.3 清单，并接受核心移动端分发形态（PRoot + rootfs）可能只能以 GPL/开源方式（或独立进程聚合 + 完整 PRoot 源码提供）发布——与当前闭源路线冲突，需产品决策。
4. 另需注意：Android 应用商店/Google Play 等对下载可执行代码（dsh runtime 可执行文件）有动态代码加载政策（非许可问题，但属发布合规）；`dsh` 的 `danger-full-access` 默认权限与 PRoot 环境需要在产品设计上限制（安全/商店审核）。

### 4.3 若产品化，必须先解决的问题清单

1. **法务意见**：PRoot GPL-2.0 与闭源 APK 打包的兼容性（独立进程聚合 vs 衍生作品）；Ubuntu 修改版认定与商标；GPL 源码提供方式（链接是否足够）。
2. **PRoot 来源与源码**：使用哪个 fork/版本（termux/proot 或 proot-me）；固定 commit；保存补丁；随 APK 附 GPL-2.0 文本 + 版权声明 + 完整对应源码获取方式（或随附源码）；不做未公开的修改。
3. **rootfs 来源与不可修改策略**：
   - 固定官方 Ubuntu Base 版本（如 24.04.5 arm64）与 sha256、留档 `SHA256SUMS`/签名验证结果；
   - App 内**不修改** rootfs（不预装/不裁剪，所有安装动作在用户目录/运行期由用户触发），避免成为"modified version"；
   - 不在 App 名称/图标/宣传中使用 Ubuntu 商标或暗示 Canonical 背书；应用内文案仅作兼容性描述；
   - 列出 rootfs 内 GPL 组件清单与对应源码获取指引（Ubuntu source packages / Launchpad / 官方 source tarball），并让法务确认"指向官方源码"是否满足 GPL 源码提供义务；若不够，需提供 written offer。
4. **Termux 代码隔离**：不复用 termux-app/termux-shared/proot-distro 的任何 GPL 代码；若使用其构建产物，评估其许可与再分发条件；第三方声明登记。
5. **dsh runtime**：
   - 版本策略：目前 Android 需用的 arm64 wheel 只有 `0.3.0rc2`（对应 dsh 0.3.0-rc.2），与 `0.3.0-rc.3` 不一致，需产品确认接受或等待官方升级；
   - 获取方式：首次从 PyPI 下载 + sha256 校验（更合规、体积小） vs 打包（须完成全部再分发义务）；
   - 验证 PRoot 下可运行性（7A 实测：`dsh --version`、`--profile sdk`、`--profile sdk-minimal`、`DSH_HOME`、`DSH_TELEMETRY_DISABLED`、Node 内嵌版本、插件/pnpm 行为）；
   - LGPL（libvips）/MPL（libreoffice-kit）义务：若打包必须给出源码/可替换性方案；若首次下载需在声明中告知。
6. **许可证与声明交付**：APK 内"关于/开源许可"页、`THIRD_PARTY_NOTICES`（含所有 GPL/LGPL/MPL 组件）、README/产品页说明第三方组件与品牌归属；首次启动展示用户协议与第三方声明。
7. **安全与商店合规**：PRoot 环境隔离、`danger-full-access` 限制、下载可执行文件的商店政策、遥测默认关闭、隐私披露（数据发送给模型提供方）。
8. **更新机制**：rootfs/PRoot/runtime 三者的版本固定、哈希校验与升级审计流程。

---

## 5. 待 7A 实测 / 待核实事项

- [ ] **7A 实测（Windows x64）**：从 PyPI 下载 `deepseek-harness-runtime-bin-0.3.0rc2-py3-none-win_amd64.whl`，核对 sha256 与 §1.3 一致；解包列出 LICENSE/NOTICE 文件；运行 `dsh --version`、`--profile sdk --dump-default-config`、`--profile sdk-minimal`、`DSH_HOME` 重定向、`DSH_TELEMETRY_DISABLED=1` 生效；确认内嵌 Node 版本与 `-rg.exe` 版本。
- [ ] **7A 实测（版本可得性）**：确认 `@deepseek-ai/dsh@0.3.0-rc.3` 安装与运行（Node `^24.22.3 || >=26.13.1` 环境），记录实际依赖树与许可（验证与 0.2.2 锁文件闭包的差异）。
- [ ] **7A 实测（Android/PRoot）**：在 Ubuntu 24.04 arm64 PRoot 中安装 `deepseek-harness-runtime-bin` `0.3.0rc2` arm64 wheel（或 `pip install deepseek-harness-sdk==0.3.0rc2`），验证能否启动与运行。
- [ ] **待核实（官方 Desktop）**：官方 Desktop Windows 安装包是否公开下载、下载 URL、版本、sha256/签名；是否内置 0.3.0-rc.3/rc.4 runtime。
- [ ] **待核实（官方站点）**：是否存在官方下载页/离线包/镜像说明（本次 `websearch` 失败，文档站未见）。
- [ ] **待核实（PyPI 元数据）**：是否存在 PEP 740 attestation / 签名；`deepseek-harness-runtime-bin` 未发布 0.3.0rc3 的原因与时间表（可关注其 release 历史）。
- [ ] **待核实（法务）**：GPL-2.0 PRoot 聚合、Ubuntu rootfs GPL 源码提供方式、Canonical IPRights 政策适用、LGPL libvips 替换性。

## 6. 引用链接汇总

- npm `@deepseek-ai/dsh`：https://registry.npmjs.org/@deepseek-ai%2fdsh ；tarball `https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.3.tgz`
- PyPI SDK：https://pypi.org/pypi/deepseek-harness-sdk/json
- PyPI runtime：https://pypi.org/pypi/deepseek-harness-runtime-bin/json ；版本 `.../0.3.0rc2/json`
- GitHub Releases：https://github.com/deepseek-ai/deepseek-harness/releases/tag/dsh-v0.3.0-rc.3 ；assets：`.../releases/expanded_assets/dsh-v0.3.0-rc.3`
- 官方文档（master）：
  - https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/user/guide/python-sdk.md
  - https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/user/guide/network-proxy.md
  - https://github.com/deepseek-ai/deepseek-harness/blob/master/python/sdk-runtime/README.md
  - https://github.com/deepseek-ai/deepseek-harness/blob/master/THIRD_PARTY_NOTICES.md
  - https://github.com/deepseek-ai/deepseek-harness/blob/master/apps/desktop/README.md
  - 文档站：https://deepseek-harness.github.io/deepseek-harness/
- 许可：
  - dsh 仓库根 `LICENSE`（MIT）；`@deepseek-ai/libreoffice-kit` 源码 https://github.com/deepseek-ai/dsh-libreoffice-kit （MPL-2.0）
  - Node.js LICENSE：https://github.com/nodejs/node/blob/main/LICENSE
  - ripgrep：https://github.com/BurntSushi/ripgrep （MIT OR Unlicense）
  - sharp：https://registry.npmjs.org/sharp/0.35.5 ；libvips：https://registry.npmjs.org/@img/sharp-libvips-linux-x64/1.3.4
  - koffi：https://registry.npmjs.org/koffi/3.1.1 ；node-pty：https://registry.npmjs.org/node-pty/1.2.0-beta.15 ；@vscode/ripgrep：https://registry.npmjs.org/@vscode/ripgrep/1.18.0 ；sherpa-onnx-node：https://registry.npmjs.org/sherpa-onnx-node/1.13.8 ；@deepseek-ai/node-addon-system：https://registry.npmjs.org/@deepseek-ai/node-addon-system/0.1.2
- Android 侧：
  - termux/proot `COPYING`（GPL-2.0）：https://github.com/termux/proot/blob/master/COPYING
  - termux-app `LICENSE.md`：https://github.com/termux/termux-app/blob/master/LICENSE.md ；termux-shared `LICENSE.md`：https://github.com/termux/termux-app/blob/master/termux-shared/LICENSE.md
  - termux/proot-distro：https://github.com/termux/proot-distro （GPL-3.0-only）
  - termux-packages `LICENSE.md`：https://github.com/termux/termux-packages/blob/master/LICENSE.md
  - Ubuntu Base 24.04：https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/ （`SHA256SUMS`）
  - Canonical IPRights Policy：https://canonical.com/legal/intellectual-property-policy
  - 社区对照 dsh-Go（AGPL-3.0，仅参考）：https://github.com/ccch1mneyyy/dsh-go
