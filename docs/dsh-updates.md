# 内嵌 DSH 运行时更新（维护者指南）

本文说明内嵌 dsh 运行时在 Windows 与 Android 上如何获取、校验、激活与回退。实现以 `apps/reader/lib/app/app_runtime.dart`、`apps/reader/lib/services/agent_host/runtime_locator_impl.dart`、`runtime_release_catalog.dart`、`runtime_version_store.dart`、`runtime_update_backend.dart`、`windows_runtime_update_backend.dart`、Android 内嵌运行时相关模块（`android_node_launcher.dart`、`android_npm_archive.dart`、`android_dsh_catalog.dart`、`android_dsh_tree.dart` 及 Android 内嵌后端与 npm 包管理模块）、`apps/reader/lib/features/reader/application/agent_runtime_update.dart` 为准；Android 用户操作见 [android-dsh.md](android-dsh.md)，已废弃的旧本机伴侣方案存档见 [legacy-mobile-bridge.md](evidence/wave-7/legacy-mobile-bridge.md)。

## 1. 支持范围与事实边界

- **Windows x64**：已实现托管运行时安装、更新、激活、回退与启动验证（`WindowsRuntimeUpdateBackend` / `RuntimeVersionStore`），来源为官方 PyPI。
- **其他桌面平台**：装配 `DefaultAgentRuntimeLocator`，但内置清单只有 `win/x64`，托管已安装版本步骤会被跳过；实际只按 `LEGADO_DSH_PATH` → PATH 定位，且不提供应用内运行时更新。
- **Android（单 APK 内嵌，新集成开发中）**：APK 内置 Node 运行时（nodejs-mobile v24.24.0-0，随应用打包），App 首次联网从官方 npm 按内置锁清单 `assets/dsh/android-dsh-lock.json`（已存在，基线 `0.3.0-rc.3`，主包 + 84 个依赖，含 `sdk-minimal` 与代理路径所需的 `undici@8.12.4`，计主包共 85 个包）下载 `@deepseek-ai/dsh` 纯 JS 包并校验、解包到应用数据目录，由 App 本机启动；dsh JS 独立升级/回退，不需要 Termux、Ubuntu、配对、本机伴侣或电脑，也不新增 Android 权限。App 侧装配 `AndroidEmbeddedRuntimeBackend`（实现 `RuntimeUpdateBackend` 与 `EmbeddedAndroidRuntime`），宿主经 `AndroidNodeLauncher` 启动 `SdkAgentHost`。**该集成仍在开发中**：专用 debug 测试入口已在 Android 16 x86_64 模拟器（`emulator-5556`）通过真实 npm 下载校验、本地模拟模型对话、真实 MCP 调用与 `0.3.0-rc.3 → rc.4 → 回退 rc.3`（见 [android-single-app-smoke.md](evidence/wave-7/android-single-app-smoke.md)）；正常 release APK 在 Android 16 x86_64 全新独立 AVD 中通过正常界面完成首次联网准备、内嵌就绪、检查并下载更新（`rc.3 → rc.4`）、手动回退 `rc.3`、`am force-stop` 重开与阅读，该轮未配置模型密钥、未调用模型（见 [android-release-ui.md](evidence/wave-7/android-release-ui.md)）。ARM 真机、真实 API 模型对话、应用内正常关闭流程与商店发布尚未验证，不构成官方 Android 支持；iOS 不支持，也不承诺 iOS。
- 内嵌运行时本体不随仓库分发；Windows 打包清单 `apps/reader/assets/dsh/runtime-manifest.json` 与 `scripts/dsh/runtime-manifest.json` 须逐字节一致。Android 不加载该清单（`main.dart` 在 Android 上以 `null` 清单装配）。
- 已测范围：运行时目录、版本状态与 Windows 更新后端已有单元/接线测试；Android 侧现有针对 Node 启动、npm 包校验、目录树与版本规则的单元测试，以及旧本机伴侣时期的 WSL2 Linux x64 真实 runtime 握手与假 runtime 互通记录（仅作历史证据，见 [mobile-linux-smoke.md](evidence/wave-7/mobile-linux-smoke.md)）；Windows 更新流程的完整真机端到端未单独宣称已验收。文档不把未实测的界面交互、网络成功路径或上游未来行为写成既有事实。

## 2. 上游来源不同步

不同平台使用不同上游渠道，相互独立，不能互相替代：

| 来源 | 内容 | 与本项目的关系 |
| --- | --- | --- |
| 官方 PyPI `deepseek-harness-runtime-bin` | 预构建 runtime wheel（内含 Node 原生可执行文件，无需系统 Node） | **Windows x64 安装与更新的唯一来源** |
| 官方 npm `@deepseek-ai/dsh` | Node CLI 包，需要 Node 运行时 | **Android 内嵌 dsh 的来源**（由 APK 内置的 Node 运行） |
| GitHub 源码与 Releases | 源码包、Release attestation 等，不提供运行时二进制 | 不用于安装 |

- npm 与 PyPI 的版本进度可能不同步（例如 npm 已有更高版本而 PyPI 尚无对应 wheel），因此 Windows 与 Android 看到的最新版本可能不同，属于正常现象；不要据一个平台的版本号推断另一个平台有更新。
- 2026-12-23 的核对记录：PyPI `deepseek-harness-runtime-bin` 与 `deepseek-harness-sdk` 均为 `0.3.0rc2`（wheel 上传于 2026-12-15）；npm CLI 已到 `0.3.0-rc.3`/`0.3.0-rc.4`；`0.3.0-rc.3` 在 PyPI 没有对应 runtime wheel。完整核对记录见 `docs/evidence/wave-7/distribution-review.md`。
- 生产 PyPI 查询实测 6 组：`win-x64`、`linux-x64`、`linux-arm64` 的最新版本均为 `0.3.0-rc.2`；实时请求曾出现中断，可重试。当前 `0.3.0rc2` / `0.3.0-rc.2` 仍是发布基线与版本比较下限，这不代表已在用户机器上完成升级；Wave 7 的验收记录（2026-12-23）也是该基线上的历史结果。

### Windows x64 打包基线

内置清单固定为：

- distributionVersion：`0.3.0rc2`；runtimeVersion：`0.3.0-rc.2`；平台：`win/x64`
- 文件名：`deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl`
- 大小：`91,234,085` 字节
- SHA-256：`869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c`

基线只在运行时不处于用户自定义路径、且没有有效已安装版本时作为兜底与版本比较下限。

## 3. 信任来源、版本筛选与限额

- **只信任官方 HTTPS**：Windows 侧元数据只取 `https://pypi.org/pypi/deepseek-harness-runtime-bin/json`；制品只信任 `https://files.pythonhosted.org/` 上的精确文件。拒绝非默认端口、userinfo、query、fragment、反斜杠、编码绕过、非规范路径及任何文件名不匹配的 URL。不自动跟随重定向，逐跳校验目标（最多 3 跳）。Android 侧 dsh 包只取官方 npm registry（`https://registry.npmjs.org/`）的 `@deepseek-ai/dsh` 元数据与对应 tarball，并核对完整性摘要。
- **只读、无凭据**：仅发送 GET 与固定 UA，不携带凭据；App 侧元数据响应上限 4 MiB（超时 20 秒，默认 HTTP 通道在 15 秒内最多重试 2 次）、制品上限 256 MiB（`RuntimeRelease.maxArtifactSizeBytes`）。下载超时默认 10 分钟。Android npm tarball 另有下载与解包上限（下载 128 MiB、解包总量 256 MiB、单文件 64 MiB、条目数 20000，连接 30 秒、总时限 5 分钟）。
- **版本语义**：PyPI 版本形如 `X.Y.Z` 或 `X.Y.ZrcN`，对应 runtime 版本 `X.Y.Z` 或 `X.Y.Z-rc.N`（三段数字均不允许前导零）；npm 版本形如 `X.Y.Z` 或 `X.Y.Z-rc.N`。比较时逐段比较数字；同三段稳定版高于 rc；rc 序号按数值比较。非法版本直接拒绝。
- **rc/stable 筛选**：只接受严格高于当前版本的结果，**绝不降级**。当前是稳定版时只跟随稳定版（跳过预发布）；当前是 rc 时可跟随更高的 rc，也可升级到稳定版。
- **Android 更新频道上限（`dist-tags.latest`）**：Android 检查更新已实现按 npm 上 `dist-tags.latest` 所指的规范 stable/rc 版本作为上限（`android_dsh_catalog.dart` 的 `check()`：高于 `latest` 的候选跳过；`dist-tags` 或 `latest` 缺失、畸形或对应版本未发布时抛错并停止本次检查，不回退扫描其它版本，界面显示「检查运行时更新失败：…」）。因此仅属于 `next`/`alpha` 等频道的更高版本（例如仅 `next` 的 rc）不会作为默认更新推送；`alpha`/`beta` 等非规范预发布永不选择；当前是正式版时不会降到预发布。当前内置基线为 `0.3.0-rc.3`。
- **资产筛选**：Windows 期望 wheel 名由平台/架构唯一决定（`win_amd64`）；候选文件必须精确匹配文件名、未被 yanked、SHA-256 为 64 位小写十六进制、大小为正且不超过上限；每个版本只取首个合法匹配，无合法资产则跳过该版本。Android 侧要求包名 `@deepseek-ai/dsh`、版本对应、未 deprecated、许可 MIT、`engines.node` 满足内置 Node 24.24.0、`dsh-*` 内部依赖为精确固定版本、第三方依赖属于内置闭包、不支持 `peerDependencies`、不声明 `os`/`cpu` 限制、不依赖安装脚本或原生扩展；完整性使用官方元数据的 sha512 SRI 摘要，并校验 tarball 名与固定官方 URL 模板。无可用更新或资产时返回“无更新”，与查询失败（报错）区分。
- **校验不等同签名**：SHA-256 / SRI 来自官方源发布的摘要，用于完整性校验；它不是独立签名，也不能证明项目对所有权的独立背书。PyPI 未提供单独的 `SHA256SUMS` 文件，PEP 740 attestation 未在本项目核实。
- **使用边界**：不镜像、不重打包、不捆绑；仅使用官方源与通过校验的版本，保留包内 `LICENSE`、`THIRD_PARTY_NOTICES.md`。

## 4. 包结构与安装布局

- **Windows wheel**：路径固定为 `deepseek_harness_runtime/` 与 `deepseek_harness_runtime_bin-<dist>.dist-info/`，包含可执行文件 `runtime/deepseek-harness-sdk-runtime-win-x64.exe`、sidecar `...-rg.exe`、`win-x64/downloads.json`、`licenses/LICENSE`、`THIRD_PARTY_NOTICES.md`、`METADATA`、`__init__.py`、`_resources.py` 与 runtime JSON。只在受控 staging 目录按基线白名单路径安全解压，校验解压总量、逐文件哈希与 `METADATA`，再原子落位到 `runtimes/win-x64/<runtimeVersion>/`；目标已存在时拒绝覆盖。失败清理临时文件与 staging。
- **Android 包**：`@deepseek-ai/dsh` 的 npm tarball（`package/` 前缀）解包到应用数据目录的受控 staging，再原子落位到按版本区分的目录；拒绝符号链接、硬链接、路径穿越，拒绝原生扩展（`.so`/`.node`/`.dll`/`.exe`）与安装脚本，校验 `package.json` 的包名与版本、依赖闭包与解包总量；校验通过后由内嵌 Node 运行包入口（`bin.dsh` 指向的脚本）。
- 运行时数据（`DSH_HOME`、工作区、会话等）与应用配置独立于版本目录，更新/回退只切换运行时，不改动用户数据，也不删除任何已安装版本目录。

## 5. 运行时定位、激活与回退

### 定位顺序

**Windows x64（及带内置清单的其他桌面装配）**：`WindowsRuntimeUpdateBackend` 包装 `RuntimeVersionStore` / `DefaultAgentRuntimeLocator`：

1. **环境变量 `LEGADO_DSH_PATH`**：非空时必须指向已存在的文件，以未验证的 `env` 来源使用；变量已设置但无效时报 `runtimeEnvironmentPathInvalid`，**不回退到其它来源**。该来源不参与版本状态，也不允许应用内更新/回退。
2. **应用托管的已安装版本**：仅当内置清单平台/架构与当前平台一致时读取 `runtime-state.v1.json`（与 `runtimes/` 版本目录分开，写入采用临时文件并保留 `.bak`）。优先当前版本，整树校验通过后使用；若提升 App 后打包基线版本高于持久化版本，则使用打包基线（不降级）；否则尝试上一版本。状态文件损坏时回退 `.bak`；状态不变量不成立时丢弃上一版本记录。
3. **PATH 中的 `dsh`**：Windows 查 `dsh.exe`/`dsh.cmd`/`dsh.bat`，Linux 查 `dsh`；跳过相对路径项。结果为未验证的 `pathDev`，同样不参与应用内更新。
4. 以上都没有则视为未安装。

其他桌面平台因清单只有 `win/x64`，第 2 步被跳过。

**Android**：不装配上述定位器，不使用 `LEGADO_DSH_PATH`、托管目录或 PATH。`AndroidEmbeddedRuntimeBackend.ensureInstalled` 读取 `AndroidDshStateStore` 的状态记录：已有校验通过的当前版本（metadata 中 `lockHash`、release 与全树指纹均与当前 APK 锁清单一致）直接复用（离线可用），无记录时以 APK 锁清单的打包基线首装；当前版本校验失败时只按同一版本重新下载安装修复，不降级也不切到基线，旧版升级后即使 dsh 版本相同，只要 APK 内锁清单内容变化导致 `lockHash` 不一致（`android_npm_dsh_packages.dart` 的 `_verifyInstalled` 返回 null），也会走同一版本重装。重装触发联网下载、校验、解包与目录树校验，失败抛出可重试错误（界面提示「下载内嵌 Agent 运行时失败：…」，按钮为「重试安装」），不删除应用数据、不降级。运行时入口经 `AndroidNodeLauncher` 启动，通过 MethodChannel `legado/embedded_node` 取得 `nativeLibraryDir` 中的 Node 入口，子进程环境由该启动器构造：固定 `DSH_HOME`/`HOME`/`TMPDIR`/`PATH`/`LD_LIBRARY_PATH`、`NO_PROXY`（回环直连）与禁遥测开关，仅转发 `DEEPSEEK_API_KEY`、`DEEPSEEK_BASE_URL`、`HTTP_PROXY`、`HTTPS_PROXY`；自定义凭据变量会被拒绝（提示改用默认 `DEEPSEEK_API_KEY`）。找不到内置 Node 时提示重新安装应用。

### 激活与回退

- **激活（Windows 托管）**：候选必须来自官方受信来源，且已通过 stage 与整树校验；版本必须严格高于“已校验当前版本与打包基线中较高者”；平台、架构、入口路径、companion 列表、文件数与基线推导结果必须一致。成功后状态记录 `current` 与 `previous`（更新前较高的运行版本，可能为打包基线）。任何不合法都拒绝且不改变 active。
- **用户可见切换**：应用先用候选运行时真实重启内嵌 host 并验证成功，才调用 `activate` 切换默认版本；启动或激活失败会恢复旧实例与原会话，并把该版本标记为“自动模式不再重试”。手动检查后用户仍可主动重试。
- **回退（Windows 托管）**：只回退到记录中整树校验通过的上一版本，或（当无有效上一版本时）打包基线；回退成功后 `previous` 清空，损坏的当前版本不会成为可回退目标。回退同样先启动验证再切换状态。**没有可回退版本时明确提示**；用户自定义来源（`LEGADO_DSH_PATH`、PATH）不参与回退。
- **Android**：版本状态由 `AndroidDshStateStore`（`android_dsh_state.dart`）持久化在应用数据目录。stage 只下载校验并记住候选，不改当前版本；activate 只接受已 stage 且再次校验通过的候选，要求候选严格高于当前版本且当前版本校验通过，成功后写入 `{current: 候选, previous: 旧 pin}`（更新成功后旧 `current` 成为 `previous`）。回退只回到记录中校验有效的 `previous`；`previous` 可以恰好等于初装时的基线版本（例如 `0.3.0-rc.3 → rc.4 → 回退到 rc.3`），成功后写入 `{current: previousPin}`、`previous` 清空，**一次后清空、不能连续回退**，不回到打包基线，也不会在没有有效 `previous` 时按 APK 基线另行下载兜底。没有 `previous` 记录或 `previous` 校验不通过时，`previous()` 返回 null，界面提示「没有可回退的运行时版本」并保留当前版本；仅回退执行阶段再次校验或启动失败时提示「回退运行时失败：…」，同样不改状态。候选或回退版本不合法时不改变当前版本。是否显示回退按钮由 `previous()` 探测结果决定，只在 `previous` 存在且校验通过时可用。手动回退时会把被回退掉的当前版本记为抑制（`_suppressedAutoVersions[当前版本] = 'manual'`，持久化到 `reader.agent.runtimeUpdate.suppressed`），自动模式不再自动升回该具体版本；手动检查更新后仍可手动重试，成功激活该版本时清除其抑制标记（`_suppressedAutoVersions.remove(candidate.version)`）。
- **冷启动兜底**：托管运行时冷启动握手失败（配置/参数错误等除外）时，若存在不同的上一版本且能启动，会尝试启动并回退到上一版本，同时抑制该失败版本的自动升级。没有有效 `previous` 时不回退。Android 上仅在冷启动遇到协议不兼容或运行时不可用时触发，且上一版本须与当前版本不同。
- **保留旧版与数据**：回退不删除安装目录，不清理用户数据；更新成功后旧的 `current` 成为 `previous`，回退成功后 `previous` 清空，旧版本目录不会自动删除。App 升级不删除已安装运行时版本、`previous`、阅读侧数据与聊天记录；Android 正常重启或升级后优先复用当前已选版本，当前已安装版本校验通过时继续使用，不自动切到新 APK 打包基线；锁清单内容变化导致 `lockHash` 不一致时按同一版本联网重装修复。

## 6. 更新策略与调度（内嵌模式）

策略与上次检查时间独立持久化在 `reader.agent.runtimeUpdate.*`，默认 `notify`：

| 策略 | 行为 |
| --- | --- |
| **每日检查，仅提示（默认，notify）** | 启用内嵌模式且宿主就绪后，每 24 小时期间首次进入内嵌时异步查询一次；有更新只提示，不自动下载。 |
| **手动检查（manual）** | 不自动查询、不自动下载；只有点击“检查更新”才访问官方源。 |
| **自动下载并更新（automatic）** | 后台检查（同样受 24 小时周期约束）发现新版本后自动下载、校验，并在内嵌 dsh 空闲（无回合、审批、提问、会话切换等占用）时切换；启动时若已有可用候选也会重新调度。 |

- 检查仅在**内嵌模式**且当前运行时为受管来源时联网查询；用户 PATH/env 或未验证来源会直接提示“已停用网络更新”，不发请求。Windows 查询 PyPI 元数据；Android 查询 npm 元数据（App 侧网络需能直连 `registry.npmjs.org`；模型配置里的代理作为 `HTTP_PROXY`/`HTTPS_PROXY` 传给内嵌 dsh 进程，回环地址固定直连，是否覆盖 dsh 的全部外部请求以 dsh 自身实现为准，不代理 npm 元数据与包下载）。Android 更新候选另受 `dist-tags.latest` 上限约束（见 §3）。
- **Android 前台/后台限制与可选后台保活**：Android 下载、校验、解压与更新下载都在 App 进程内进行。App 现在提供**可选的**后台保活（需求文档 [versions/background-keep-alive/README.md](versions/background-keep-alive/README.md)）：Android 为前台服务（`KeepAliveService`，`foregroundServiceType=specialUse`），入口是设置页「后台保活」的**手动开关**，并在应用更新下载/校验/安装、内嵌 Agent 运行时安装与内嵌 Node 运行期间按运行期租约自动启停（`main.dart` 已装配租约来源 `app_update` / `agent_install` / `agent_host`）；iOS 只有系统允许的有限后台延长（`limitedBackground`，无前台服务）；桌面端与 Web 不支持、不显示入口。**验证状态：待验证**——代码已实现并完成 `main.dart` 装配，Dart 离线验证通过（`flutter analyze --no-pub` 无 issue、全量 `flutter test --no-pub` 4 分片单实例逐片合计 4198 通过 / 14 跳过 / 0 失败、定向 75 通过（测试代码已于 2027-01-02 按用户要求删除，历史验证记录），证据 [evidence/background-keep-alive/README.md](evidence/background-keep-alive/README.md)），但 APK 未构建、aapt2 合并后权限未核验、无真机证据，Android 前台服务启停、通知权限、电池优化豁免、厂商 ROM 策略与 iOS 有限后台延长均待真机验证。因此本文仍**不宣称后台下载已可用**：切到后台或锁屏时系统仍可能暂停或中断，建议保持 App 在前台、网络畅通，失败后回到 App 重试（界面下载失败提示「下载内嵌 Agent 运行时失败：…」/「下载运行时更新失败：…」）；是否成功取决于具体系统与厂商后台策略，开启后台保活也不保证绕过厂商 ROM 限制。
- **手动检查**：点击后立即查询（不受 24 小时限制）；若发现更新，显示版本与“下载并更新”，由用户主动触发下载和切换。**手动触发（下载并更新）**先由后端下载并校验候选（stage），完成后才尝试切换；若此时内嵌 dsh 不空闲（回合、审批、提问或会话切换进行中），手动模式**不会等待**，会提示“当前对话尚未空闲（回合、审批、提问或会话切换进行中），请空闲后再应用更新”。已暂存的候选会保留，空闲后再点一次“下载并更新”直接激活，不重复下载；不强行打断。**只有自动策略**才等待空闲并重试切换。
- **自动模式空闲等待**：自动更新会等待聊天空闲并持有切换锁；若中途退出内嵌模式、切换策略或释放会话，在途检查/下载/切换失效。失败或被手动回退掉的版本会被记录为抑制状态（`failed` / `manual`），自动模式不再自动升级该具体版本；手动检查后可手动重试，成功更新后清除该版本抑制。
- **进度与操作串行**：下载、校验、解压、激活/回退阶段有文案与进度；操作期间按钮禁用，避免并发更新。
- 后台检查只是查询并更新提示状态，不阻塞启动；具体网络异常会显示脱敏后的错误。未验证的界面细节与实际网络时序以测试/实测为准，不在本文断言。

## 7. Android：单 APK 内嵌 dsh（新集成开发中）

- **入口与组成**：APK 通过 Gradle 任务 `buildEmbeddedNode` 调用 `scripts/dsh/android_node/build_android_node.py` 生成内置 Node（nodejs-mobile v24.24.0-0，按 ABI 提取 `libnode.so`、`libc++_shared.so` 与 LICENSE，用 NDK 编译 PIE 入口 `liblegado_node.so`）并随 APK 打包；dsh 包本体不随 APK 分发，首次使用时从官方 npm 下载并校验后落位到应用数据目录。
- **首次准备**：进入内嵌 dsh 且未安装时，`AndroidEmbeddedRuntimeBackend.ensureInstalled` 按内置锁清单下载 `@deepseek-ai/dsh` 元数据与 tarball，校验完整性、包结构、版本与兼容约束，解包并做目录树校验后返回运行时；界面横幅先显示「准备下载内嵌 Agent 运行时…」再显示下载/校验/解压/安装完成进度，失败提示「下载内嵌 Agent 运行时失败：…」并给出「重试安装」。旧版测试用户即使 dsh 版本相同，APK 内锁清单内容变化（例如新增代理路径所需的 `undici`）导致 `lockHash` 不一致时，升级后首次启用也会按同一版本重新下载安装，需联网并保持 App 在前台，失败点「重试安装」，不要建议删除应用数据。下载走 App 自身的 HTTP 客户端直连官方 npm，**不经模型代理**；建议用户保持 App 在前台与网络畅通，切后台可能被系统中断。
- **检查更新**：由 App 自己访问官方 npm registry 查询元数据，按 §3 的版本与兼容规则筛选（已实现以 `dist-tags.latest` 为上限，不追 `next`/`alpha`，正式版不降到预发布，`dist-tags`/`latest` 缺失或畸形时报错停止检查、不回退扫描）；只有严格更高且兼容的版本才会作为候选。无可用更新时显示「已是最新兼容版本（版本号）」，与查询失败区分。
- **下载并更新**：下载、校验、解包到新版本目录并整树校验后，在空闲时真实重启内嵌 host 验证，再切换当前版本；保留旧版目录与 `previous`。失败提示「下载运行时更新失败：…」并给出「重试更新」；手动模式忙时不等待，提示空闲后再点一次。
- **回退**：只回到校验有效的 `previous`，上一版本可以恰好是初装版本（如 `0.3.0-rc.3 → rc.4 → rc.3`）；成功后清空 `previous`，一次后不能连续回退，不回到打包基线，没有有效 `previous` 时保留当前版本并提示「没有可回退的运行时版本」，不会按 APK 基线下载兜底；失败或校验不通过时不改变当前版本。手动回退掉的版本不会被自动模式自动升回，可手动检查后重试。
- **数据与升级**：运行时版本目录、`DSH_HOME`、工作区、会话与阅读侧数据相互独立；升级 App 保留已安装运行时、`previous`、阅读侧数据与聊天记录，当前已安装版本校验通过时继续使用，不自动切到新 APK 打包基线，校验失败时只按同一版本重新下载安装修复（含旧版升级后锁清单内容变化导致 `lockHash` 不一致的同版本重装，需联网并保持前台，失败点「重试安装」，不删除应用数据）。升级前保存的接入模式沿用，旧版「已启用/未启用」开关迁移为「外接 dsh」/「关闭」，已保存「内嵌 dsh」的继续按单 APK 路线启动，不再需要旧伴侣配对。聊天记录保存在本机、阅读 App 本地记录可查看；**同一进程内**切换会话可切回并继续上下文；但 Android 当前版本 SDK **无法跨宿主进程恢复对话上下文**，进程重启、停止并重启或切换运行时后旧上下文无法延续，界面提示“会话上下文已丢失，请新建会话继续”。聊天记录保留不等于上下文保留。
- **限制**：仅 Android（minSdk 24，ABI `arm64-v8a`/`x86_64`/`armeabi-v7a`）；只支持默认凭据变量 `DEEPSEEK_API_KEY`（旧配置的自定义凭据引用在模型配置点「恢复默认凭据」后手动保存，不迁移、不删旧 Key）；不兼容的 dsh 新版本（Node 版本不满足、依赖未精确固定、含原生扩展或安装脚本、许可不符）会被拒绝；默认更新跟随 npm `dist-tags.latest` 的兼容版本（当前基线 `0.3.0-rc.3`），不追 `next`/`alpha`，正式版不降到预发布；只支持单 APK 内嵌，不支持 `LEGADO_DSH_PATH` 或 PATH；代理路径依赖锁清单内的 `undici@8.12.4`（`@deepseek-ai/dsh-http-proxy` 在启用代理时动态加载），代理 URL 仅传给内嵌 dsh 进程，本机回环固定直连，是否覆盖 dsh 的全部外部请求以 dsh 自身实现为准，npm 下载与更新不走代理。
- **验收状态**：该集成仍在开发中，ARM 真机尚未验收；专用 debug 测试入口已在 Android 16 x86_64 模拟器（`emulator-5556`）通过真实 npm 下载校验、本地模拟模型对话、真实 MCP 调用与 `0.3.0-rc.3 → rc.4 → 回退 rc.3`（见 [android-single-app-smoke.md](evidence/wave-7/android-single-app-smoke.md)，模拟模型）；正常 release APK 已在 Android 16 x86_64 全新独立 AVD 中通过正常界面完成首次联网准备、内嵌就绪、检查并下载更新（`rc.3 → rc.4`）、手动回退 `rc.3`、`am force-stop` 重开与阅读，该轮未配置模型密钥、未调用模型（见 [android-release-ui.md](evidence/wave-7/android-release-ui.md)），不构成官方 Android 支持；ARM 真机、真实 API 模型对话、应用内正常关闭流程与商店发布尚未验证。旧的本机伴侣（Termux + PRoot）方案已废弃，App 不再提供配对入口，其脚本运行细节存档于 [legacy-mobile-bridge.md](evidence/wave-7/legacy-mobile-bridge.md)。

### 7.1 已测范围与测试命令

- **Windows 更新后端**：`apps/reader` 下的单元/接线测试覆盖运行时目录、版本状态与 stage/activate/rollback；双版本验收 `apps/reader/test/integration/runtime_update_acceptance_test.dart` 仅在 `LEGADO_RUNTIME_UPDATE_ACCEPTANCE=1` 时运行（在 `apps/reader` 下执行 `flutter test test/integration/runtime_update_acceptance_test.dart`；Flutter 测试代码已于 2027-01-02 按用户要求删除，该命令不再可用，属历史记录），用临时旧版夹具与真实官方新版 wheel 覆盖 stage/activate/回退，会访问官方 PyPI 并真实启动 runtime（只做 `--version` 与 `initialize`→`shutdown`，不发送 session/query、不调用模型）；可用 `LEGADO_RUNTIME_UPDATE_WORK`、`LEGADO_RUNTIME_UPDATE_CACHE`、`LEGADO_RUNTIME_UPDATE_EVIDENCE_DIR` 指定独占工作目录、已验证 wheel 缓存与报告目录。
- **Android 内嵌**：单元测试覆盖 Node 启动参数与凭据限制、npm 元数据/版本筛选、tarball 校验与目录树、运行时定位与更新状态；不联网、不调用模型。锁清单 `assets/dsh/android-dsh-lock.json` 已存在（schemaVersion 1，基线 `0.3.0-rc.3`，主包 + 84 个依赖，含 `sdk-minimal` 与代理路径所需的 `undici@8.12.4`，计主包共 85 个包），有对应锁测试。Android 16 x86_64 模拟器（`emulator-5556`）已通过专用 debug 测试入口的真实 npm 下载校验、本地模拟模型对话、真实 MCP 调用与升级/回退（见 [android-single-app-smoke.md](evidence/wave-7/android-single-app-smoke.md)）；正常 release APK 已在 Android 16 x86_64 全新独立 AVD 中通过正常界面完成首次联网准备、内嵌就绪、`rc.3 → rc.4` 更新、手动回退 `rc.3`、`am force-stop` 重开与阅读，未配置模型密钥、未调用模型（见 [android-release-ui.md](evidence/wave-7/android-release-ui.md)）；ARM 真机、真实 API 模型对话、应用内正常关闭与商店发布端到端未做。
- **旧本机伴侣（历史证据，路线已废弃）**：WSL2 Linux x64 真实 runtime 握手（[mobile-linux-smoke.md](evidence/wave-7/mobile-linux-smoke.md)）与假 runtime 的 Flutter↔Python 互通联调；对应脚本与测试仍保留在仓库。以下命令在仓库根执行（需 `python3`，桥测试需 `openssl`；默认不联网、不调用模型、不读取用户数据或真实密钥）：

| 目的 | 命令 |
| --- | --- |
| 离线 Python 手机脚本测试（默认） | `python3 -m unittest discover -s scripts/dsh -p 'test_mobile*.py' -v` |
| 显式联网核对官方 PyPI（默认跳过） | `LEGADO_TEST_PYPI=1 python3 -m unittest scripts/dsh/test_mobile_runtime.py -v` |
| 假 runtime 联调（TLS/status 预检） | `python3 scripts/dsh/mobile_interop_smoke.py --preflight` |
| 假 runtime 的 Flutter↔Python 互通 | `python3 scripts/dsh/mobile_interop_smoke.py --run-dart` |
| 官方 bridge 只读握手（显式 opt-in） | `python3 scripts/dsh/mobile_interop_smoke.py --official-handshake` |
| 清理临时沙箱 | `python3 scripts/dsh/mobile_interop_smoke.py --cleanup <sandbox_root>` |

- `mobile_interop_smoke.py` 新建沙箱默认在命令结束后清理，需保留时加 `--keep`；`--prepare` 仅创建沙箱并输出路径/缺失项；`--sandbox <路径>` 复用已有沙箱；`--run-dart` 会准备沙箱、设置 `LEGADO_MOBILE_INTEROP=1` 与 `LEGADO_MOBILE_INTEROP_SANDBOX`，并在 `apps/reader` 下运行 `apps/reader/test/integration/mobile_bridge_interop_test.dart`（默认 skip）；`--official-handshake` 仅做 TLS pin 握手与一次 `status` 查询，不 stage/launch、不联网下载、不调用模型。
- `apps/reader/test/integration/embedded_agent_acceptance_test.dart`（`LEGADO_ACCEPTANCE=1`）与 `embedded_agent_real_model_test.dart`（显式 `LEGADO_REAL_ACCEPTANCE=1` 且由进程环境注入 `LEGADO_REAL_API_KEY`）为 Windows 侧可选验收，详见 `AGENTS.md`。

## 8. 维护者注意

- 上游若改变 wheel 布局（目录/文件名、可执行文件、companion、`METADATA`）、npm 包布局（`bin`、入口文件、依赖结构）、发行版命名、版本规则、下载地址/重定向策略，或 runtime 的启动参数/API/协议，**必须同步更新 App 的清单、目录解析、校验白名单与宿主适配代码**；当前实现只接受与基线结构一致的新版本，布局变更会被拒绝而非猜测安装。
- Windows 打包基线升级时，同时更新 `apps/reader/assets/dsh/runtime-manifest.json` 与 `scripts/dsh/runtime-manifest.json` 并保持逐字节一致；更新版本、大小、SHA-256 与平台资产。Android 不读取该清单。
- Android 内置 Node 版本由 `scripts/dsh/android_node/build_android_node.py` 固定（当前 v24.24.0-0，含固定 zip 大小与 SHA-256）；升级 Node 版本时须同步核对 dsh 包的 `engines.node` 兼容约束与构建脚本基线。
- 新增平台支持（含真正的 iOS）需先有上游官方包与独立验证证据，不能仅凭 Linux wheel 或 npm 包推断可用。不得把 GPL/AGPL 组件（如 PRoot、Termux 等）打包进应用。
- 发布前复核 `docs/evidence/wave-7/distribution-review.md` 中列出的未核实项（Desktop 下载渠道、官方镜像说明、PEP 740 attestation、法务意见），不要把“未核实”写成承诺。
- 实时查询可能中断：应保留失败提示与重试入口，不能把网络失败当作“无更新”；也不要据 npm 或 GitHub Releases 的版本号推断 PyPI runtime 已有新版（反之亦然）。

## 9. 用户处理步骤

### Windows（内嵌 dsh）

1. **首次安装**：在 **书架 → Agent 接入 → 接入模式** 选「内嵌 dsh」，并在模型配置中填写 Provider/Model/API Key。首次启动若未找到运行时，应用会从官方 PyPI 下载基线 wheel，校验后安装到应用运行时目录；等待进度完成后即可使用。无需另装 Node。
2. **检查更新**：在「DSH 运行时」更新区保持默认“每日检查，仅提示”，或点击“检查更新”。提示“已是最新版本”时，若 npm 有新版本但 PyPI 没有对应 wheel，属于上游不同步，无需手动替换。
3. **安装更新**：出现可用版本后点击“下载并更新”（约 100 MB）。应用下载并校验完成后会尝试切换；若此时内嵌 dsh 不空闲（正在回复、等待审批/提问或切换会话），手动模式不会自动切换，会提示“请空闲后再应用更新”——等空闲后**再点一次“下载并更新”**即可完成切换（复用已下载候选，不重复下载）。只有自动模式（automatic）才会等待空闲并自动切换。下载或校验失败不会影响当前版本，可稍后重试。
4. **回退**：更新后若新版异常，在“回退到上一版本”确认对话框中确认；应用会先验证旧版可启动再切换。Windows 优先回退到校验有效的上一版本，无有效上一版本时回退到打包基线；回退一次后上一版本记录清空。升级前版本、旧版目录与用户数据均保留，回退不删除安装目录或工作区。
5. **使用自备运行时**：可设置 `LEGADO_DSH_PATH` 指向自备文件，或把 `dsh` 放入 PATH。此时应用使用该运行时（标记为未验证），不参与应用内更新与回退；`LEGADO_DSH_PATH` 指向无效路径会报错且不会回退到其他来源。该方式仅在桌面装配生效，Android 不读取 `LEGADO_DSH_PATH`、托管目录或 PATH（见 §5）。
6. **常见提示**：
   - “当前使用的是用户自定义或未验证的运行时，已停用网络更新/回退”：改用托管运行时后再操作。
   - “当前对话尚未空闲（回合、审批、提问或会话切换进行中），请空闲后再应用更新”：手动模式不会自动等待；等回复结束后再点一次“下载并更新”即可（无需重新下载）。
   - “没有可回退的运行时版本”：当前没有有效上一版本（例如首次安装或上一版已损坏），无法回退。
   - 自动模式下某版本失败/回退后不再自动升级；可在手动模式下检查并主动重试。

### Android（只安装阅读一个 APK）

1. **安装并启用**：安装阅读 APK → 书架 → **Agent 接入** → 接入模式选 **内嵌 dsh**。不需要 Termux、Ubuntu、配对码或任何本机伴侣。只想阅读、不想启用任何本机服务时选「关闭」；选「外接 dsh」会停止内嵌 dsh，但仍启动本机 MCP 与调试服务。
2. **首次准备**：首次启用时 App 联网从官方 npm 按锁清单（主包 + 84 个依赖，含 `sdk-minimal` 与代理路径所需的 `undici@8.12.4`，计主包共 85 个包）下载 `@deepseek-ai/dsh` 并校验、解压到应用数据目录（约数十 MB，建议 Wi-Fi，保持 App 在前台且网络畅通；切后台可能被系统中断，模型代理不代理 npm）；失败回到 App 点“重试安装”。旧版测试用户即使 dsh 版本相同，APK 锁清单内容变化时也会按同一版本重新下载安装，同样需要联网并保持前台，失败点“重试安装”即可，不要删除应用数据。下载完成后主导航第 4 个 tab「AI 助手」提供内嵌入口（旧版书架「AI 助手」按钮已删除；现行以 WebView 渲染 dsh 官方 Web UI，Android 走内置 Node 的 `--profile web` + 兼容补丁与系统 WebView，宿主由接入控制器统一串行启停；实测证据仅 Linux 兼容树，Android 真机与系统 WebView 实际渲染未验证）。
3. **配置模型与 API Key**：进入 AI 助手 → 点“去配置”或“模型配置”，填写 Provider/Model/API Key 等并保存；App 不内置模型；只支持默认凭据变量 `DEEPSEEK_API_KEY`；旧配置的自定义凭据引用在模型配置点「恢复默认凭据」后手动保存（不迁移、不删旧 Key）；API Key 以明文保存在本机应用数据目录，可在模型配置点「清除 API Key」二次确认后清除。
4. **检查更新**：在“DSH 运行时”更新区点击“检查更新”，或保持默认“每日检查，仅提示”；有更新时只提示，不自动下载。Android 已实现以 npm `dist-tags.latest` 为上限，只跟随兼容版本（当前基线 `0.3.0-rc.3`），不追 `next`/`alpha`，正式版不降到预发布；无可用更新时显示“已是最新兼容版本”，查询失败或 `dist-tags` 缺失时显示“检查运行时更新失败”。
5. **下载并更新**：点击“下载并更新”（大小已知时显示“约 X MB”），下载校验并暂存后尝试切换；建议保持 App 在前台、网络畅通（下载不走模型代理，切后台可能被系统中断，失败提示“下载运行时更新失败”并可点“重试更新”）。若此时正忙，手动模式不会打断，等空闲后**再点一次**完成切换（不重复下载）；只有自动策略会等待空闲并自动切换。更新只替换运行时版本，保留旧版与数据。
6. **回退**：仅当记录中存在校验有效的上一版本时按钮才出现，首次安装或已回退一次后不可用；上一版本可以恰好是初装版本（例如 `0.3.0-rc.3 → rc.4 → 回退到 rc.3`）。回退一次后不能连续回退，不回到打包基线；没有有效上一版本时保留当前版本并提示“没有可回退的运行时版本”，不会按 APK 基线另行下载兜底；失败提示“回退运行时失败”且不改变当前版本。手动回退后，自动模式不会自动升回刚回退掉的具体版本；可手动点“检查更新”后再点“下载并更新”重试，成功后不再抑制该版本。
7. **升级 App**：升级保留阅读侧数据、聊天记录与已安装运行时；正常重启或升级后优先复用当前已选版本，当前已安装版本校验通过时继续使用，不自动切到新 APK 打包基线；若 APK 锁清单内容变化，同版本也会重新下载安装，需联网并保持前台，失败点“重试安装”，不要删数据；同进程内切换会话可切回继续；聊天记录保留不等于对话上下文保留，Android 当前版本 SDK 无法跨宿主进程恢复对话上下文，进程重启或切换运行时后旧上下文无法延续，界面会提示“会话上下文已丢失，请新建会话继续”，历史记录仍可在 App 本地查看。
8. **详细说明与故障排查**：见 [android-dsh.md](android-dsh.md)。该功能是新集成，验收范围见本文 [§7 验收状态](#7-android单-apk-内嵌-dsh新集成开发中) 与 [§7.1 已测范围](#71-已测范围与测试命令)；旧的本机伴侣方案已废弃（存档见 [legacy-mobile-bridge.md](evidence/wave-7/legacy-mobile-bridge.md)）。
