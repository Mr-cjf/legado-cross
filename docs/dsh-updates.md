# 内嵌 DSH 运行时更新与手机伴侣（维护者指南）

本文说明内嵌 dsh 运行时如何从官方 PyPI 获取、校验、激活与回退，以及 Android 如何通过本机伴侣使用运行时。实现以 `apps/reader/lib/app/app_runtime.dart`、`apps/reader/lib/services/agent_host/runtime_locator_impl.dart`、`runtime_release_catalog.dart`、`runtime_version_store.dart`、`runtime_update_backend.dart`、`windows_runtime_update_backend.dart`、`mobile_runtime_backend.dart`、`apps/reader/lib/features/reader/application/agent_runtime_update.dart` 以及 `scripts/dsh/mobile_runtime.py`、`scripts/dsh/mobile_bridge.py` 为准；Android 本机伴侣的安装细节见 [android-dsh.md](android-dsh.md)。

## 1. 支持范围与事实边界

- **Windows x64**：已实现托管运行时安装、更新、激活、回退与启动验证（`WindowsRuntimeUpdateBackend` / `RuntimeVersionStore`）。
- **其他桌面平台**：装配 `DefaultAgentRuntimeLocator`，但内置清单只有 `win/x64`，托管已安装版本步骤会被跳过；实际只按 `LEGADO_DSH_PATH` → PATH 定位，且不提供应用内运行时更新。
- **Android（实验性，需用户自装）**：App 不打包、不下载、不执行 runtime 二进制，也不新增 Android 权限；必须配对同一台手机上的可信本机伴侣，由伴侣在用户自装的 Termux + proot-distro Ubuntu 24.04 中运行官方 Linux x64/arm64 wheel，并由伴侣下载、校验和更新。界面与真实组合尚未完整验收，真机端到端未验证；**不构成官方 Android 支持，iOS 不支持，也不承诺 iOS。** 官方上游仅提供 Linux/Windows/macOS 等平台包，没有 Android/iOS 原生包。
- 内嵌 runtime 不随仓库或安装包分发；`apps/reader/assets/dsh/runtime-manifest.json` 与 `scripts/dsh/runtime-manifest.json` 须逐字节一致。
- 已测范围：运行时目录、版本状态与 Windows 更新后端已有单元/接线测试；WSL2 Linux x64 普通进程已用真实脚本与官方 `0.3.0-rc.2` runtime 完成 TLS 握手与两轮 `launch → initialize → shutdown`（证据 [mobile-linux-smoke.md](evidence/wave-7/mobile-linux-smoke.md)）；Flutter↔Python 手机互通已用假 runtime 联调验证；Android 真机、Termux/PRoot 与配对 UI 端到端尚未测试，Windows 更新流程的完整真机端到端未单独宣称已验收。文档不把未实测的界面交互、网络成功路径或上游未来行为写成既有事实，联调与证据细节见 §7.1。

## 2. 上游来源不同步

三个上游渠道相互独立，不能互相替代：

| 来源 | 内容 | 与本项目的关系 |
| --- | --- | --- |
| 官方 PyPI `deepseek-harness-runtime-bin` | 预构建 runtime wheel（内含 Node 原生可执行文件，无需系统 Node） | **App 安装与更新的唯一来源** |
| 上游 npm CLI `@deepseek-ai/dsh` | Node CLI 包，需要 Node 运行时 | 版本可能领先；不用于内嵌运行时下载 |
| GitHub 源码与 Releases | 源码包、Release attestation 等，不提供运行时二进制 | 不用于安装 |

2026-12-23 的核对结果：PyPI 最新 `deepseek-harness-runtime-bin` 与 `deepseek-harness-sdk` 均为 `0.3.0rc2`（wheel 上传于 2026-12-15）；npm CLI 已到 `0.3.0-rc.3`/`0.3.0-rc.4`；`0.3.0-rc.3` 在 PyPI 没有对应 runtime wheel。因此出现“npm 有新版但 App 提示已是最新”属于正常现象。完整核对记录见 `docs/evidence/wave-7/distribution-review.md`。

生产 PyPI 查询实测 6 组：`win-x64`、`linux-x64`、`linux-arm64` 的最新版本均为 `0.3.0-rc.2`；实时请求曾出现中断，可重试。当前 `0.3.0rc2` / `0.3.0-rc.2` 仍是发布基线与版本比较下限，这不代表已在用户机器上完成升级；Wave 7 的验收记录（2026-12-23）也是该基线上的历史结果。

### Windows x64 打包基线

内置清单固定为：

- distributionVersion：`0.3.0rc2`；runtimeVersion：`0.3.0-rc.2`；平台：`win/x64`
- 文件名：`deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl`
- 大小：`91,234,085` 字节
- SHA-256：`869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c`

基线只在运行时不处于用户自定义路径、且没有有效已安装版本时作为兜底与版本比较下限。

## 3. 信任来源、版本筛选与限额

- **只信任官方 HTTPS**：App 侧元数据只取 `https://pypi.org/pypi/deepseek-harness-runtime-bin/json`；制品只信任 `https://files.pythonhosted.org/` 上的精确文件。拒绝非默认端口、userinfo、query、fragment、反斜杠、编码绕过、非规范路径及任何文件名不匹配的 URL。App 侧不自动跟随重定向，逐跳校验目标（最多 3 跳）。Android 伴侣侧元数据取 `https://pypi.org/pypi/deepseek-harness-runtime-bin/<distribution>/json`，下载与重定向规则见 §7。
- **只读、无凭据**：仅发送 GET 与固定 UA，不携带凭据；App 侧元数据响应上限 4 MiB（超时 20 秒，默认 HTTP 通道在 15 秒内最多重试 2 次）、制品上限 256 MiB（`RuntimeRelease.maxArtifactSizeBytes`）。下载超时默认 10 分钟。
- **版本语义**：PyPI 版本形如 `X.Y.Z` 或 `X.Y.ZrcN`，对应 runtime 版本 `X.Y.Z` 或 `X.Y.Z-rc.N`（三段数字均不允许前导零）。比较时逐段比较数字；同三段稳定版高于 rc；rc 序号按数值比较。非法版本直接拒绝。
- **rc/stable 筛选**：只接受严格高于当前版本的结果，**绝不降级**。当前是稳定版时只跟随稳定版（跳过预发布）；当前是 rc 时可跟随更高的 rc，也可升级到稳定版。
- **文件名与资产筛选**：期望 wheel 名由平台/架构唯一决定（Windows x64 → `win_amd64`；Linux x64 → `manylinux_2_28_x86_64`；Linux arm64 → `manylinux_2_28_aarch64`）。Android App 不把 Linux wheel 当作 Android 原生包执行，而是由同机伴侣把官方 Linux x64/arm64 wheel 运行在 Termux Ubuntu 中；App 侧按 `platform=linux` 且与伴侣架构一致筛选（补充约束见 §7）。候选文件必须精确匹配文件名、未被 yanked、SHA-256 为 64 位小写十六进制、大小为正且不超过上限；每个版本只取首个合法匹配，无合法资产则跳过该版本。无可用更新或资产时返回“无更新”，与查询失败（报错）区分。
- **校验不等同签名**：SHA-256 来自官方 PyPI 发布的摘要，用于完整性校验；它不是独立签名，也不能证明项目对所有权的独立背书。PyPI 未提供单独的 `SHA256SUMS` 文件，PEP 740 attestation 未在本项目核实。
- **使用边界**：不镜像、不重打包、不捆绑；仅使用官方源与通过校验的版本，保留 wheel 内 `LICENSE`、`THIRD_PARTY_NOTICES.md`。

## 4. 包结构与安装布局

- wheel 路径固定为 `deepseek_harness_runtime/` 与 `deepseek_harness_runtime_bin-<dist>.dist-info/`。Windows wheel 包含可执行文件 `runtime/deepseek-harness-sdk-runtime-win-x64.exe`、sidecar `...-rg.exe`、`win-x64/downloads.json`、`licenses/LICENSE`、`THIRD_PARTY_NOTICES.md`、`METADATA`、`__init__.py`、`_resources.py` 与 runtime JSON。
- 安装时只在受控的 staging 目录按基线白名单路径安全解压，校验解压总量、逐文件哈希与 `METADATA`，再原子落位到 `runtimes/win-x64/<runtimeVersion>/`；目标已存在时拒绝覆盖。失败清理临时文件与 staging。
- 运行时数据（`DSH_HOME`、工作区、会话等）与应用配置独立于版本目录，更新/回退只切换 runtime，不改动用户数据，也不删除任何已安装版本目录。

## 5. 运行时定位、激活与回退

### 定位顺序（`RuntimeVersionStore.locate` / `DefaultAgentRuntimeLocator`）

**平台适用范围（按 `app_runtime.dart` 实际装配）**：以下三步只用于非 Android 且带内置清单的装配；其中只有 **Windows x64** 完整生效（`WindowsRuntimeUpdateBackend` 包装 `RuntimeVersionStore` / `DefaultAgentRuntimeLocator`）。其他桌面平台因内置清单只有 `win/x64`，第 2 步托管版本被跳过，只按 `LEGADO_DSH_PATH` → PATH 查找，无应用内更新。

1. **环境变量 `LEGADO_DSH_PATH`**：非空时必须指向已存在的文件，以未验证的 `env` 来源使用；变量已设置但无效时报 `runtimeEnvironmentPathInvalid`，**不回退到其它来源**。该来源不参与版本状态，也不允许应用内更新/回退。
2. **应用托管的已安装版本**：仅当内置清单平台/架构与当前平台一致时读取 `runtime-state.v1.json`（与 `runtimes/` 版本目录分开，写入采用临时文件并保留 `.bak`）。优先当前版本，整树校验通过后使用；若提升 App 后打包基线版本高于持久化版本，则使用打包基线（不降级）；否则尝试上一版本。状态文件损坏时回退 `.bak`；状态不变量不成立时丢弃上一版本记录。
3. **PATH 中的 `dsh`**：Windows 查 `dsh.exe`/`dsh.cmd`/`dsh.bat`，Linux 查 `dsh`；跳过相对路径项。结果为未验证的 `pathDev`，同样不参与应用内更新。
4. 以上都没有则视为未安装。

**Android 不装配该定位器**：`AndroidMobileRuntimeBackend.locate()` 不使用 `LEGADO_DSH_PATH`、托管目录或 PATH；它先确认已与同机伴侣配对（未配对提示先配对），再读取伴侣 `status`，以伴侣 `state.json` 的 `current` 作为当前 runtime、`previous` 作为上一版本；伴侣未安装 runtime 时提示先按 §9 安装。

### 激活与回退

- **激活（Windows 托管）**：候选必须来自官方受信来源，且已通过 stage 与整树校验；版本必须严格高于“已校验当前版本与打包基线中较高者”；平台、架构、入口路径、companion 列表、文件数与基线推导结果必须一致。成功后状态记录 `current` 与 `previous`（更新前较高的运行版本，可能为打包基线）。任何不合法都拒绝且不改变 active。
- **用户可见切换**：应用先用候选运行时真实重启内嵌 host 并验证成功，才调用 `activate` 切换默认版本；启动或激活失败会恢复旧实例与原会话，并把该版本标记为“自动模式不再重试”。手动检查后用户仍可主动重试。
- **回退（Windows 托管）**：只回退到记录中整树校验通过的上一版本，或（当无有效上一版本时）打包基线；回退成功后 `previous` 清空，损坏的当前版本不会成为可回退目标。回退同样先启动验证再切换状态。**没有可回退版本时明确提示**；用户自定义来源（`LEGADO_DSH_PATH`、PATH）不参与回退。
- **Android（本机伴侣）**：激活、回退都由伴侣执行并持久化在伴侣 `state.json`；App 只核对返回的 `status` 与暂存结果一致。**回退只回到记录中校验有效（整树校验 + `--version` 探针）的 `previous`**，成功后写入 `current=previous`、`previous=null`，**一次后清空、不能连续回退**，也没有回退打包基线的分支；没有 `previous` 或 `previous` 校验失败时明确提示且不改状态。激活/回退请求结果不确定（响应中断、超时）时，App 只读回查一次 `status`：`current` 已是目标版本才视为成功，否则提示“无法确认 runtime 是否已激活/回退（与本机伴侣的连接可能已中断）；请重新连接本机伴侣并刷新状态”。不要手改 `state.json` 或删 `runtimes/`。
- **冷启动兜底**：托管运行时冷启动握手失败（配置/参数错误等除外）时，若存在不同的上一版本且能启动，会尝试启动并回退到上一版本，同时抑制该失败版本的自动升级。Android 同样经 `backend.previous()`/`rollback()` 执行，因此只退回伴侣提供的有效 `previous`，无 `previous` 时不回退。
- **保留旧版与数据**：回退不删除安装目录，不清理用户数据；旧的 `current` 成为 `previous`，不会自动删除。

## 6. 更新策略与调度（内嵌模式）

策略与上次检查时间独立持久化在 `reader.agent.runtimeUpdate.*`，默认 `notify`：

| 策略 | 行为 |
| --- | --- |
| **每日检查，仅提示（默认，notify）** | 启用内嵌模式且宿主就绪后，每 24 小时期间首次进入内嵌时异步查询一次；有更新只提示，不自动下载。 |
| **手动检查（manual）** | 不自动查询、不自动下载；只有点击“检查更新”才访问 PyPI。 |
| **自动下载并更新（automatic）** | 后台检查（同样受 24 小时周期约束）发现新版本后自动下载、校验，并在内嵌 dsh 空闲（无回合、审批、提问、会话切换等占用）时切换；启动时若已有可用候选也会重新调度。 |

- 检查仅在**内嵌模式**且当前运行时为受管来源时联网查询；用户 PATH/env 或未验证来源会直接提示“已停用网络更新”，不发请求。Windows 由 App 自己向 `pypi.org` 查询；Android 上检查也由 App 自己向 `pypi.org` 查询元数据（手机 App 侧网络需能访问 `pypi.org`）；未配对/配对失效时不会发起检查或更新。
- **手动检查**：点击后立即查询（不受 24 小时限制）；若发现更新，显示版本与“下载并更新”，由用户主动触发下载和切换。**手动触发（下载并更新）**先由后端下载并校验候选（stage；Android 由伴侣执行），完成后才尝试切换；若此时内嵌 dsh 不空闲（回合、审批、提问或会话切换进行中），手动模式**不会等待**，会提示“当前对话尚未空闲（回合、审批、提问或会话切换进行中），请空闲后再应用更新”。已暂存的候选会保留，空闲后再点一次“下载并更新”直接激活，不重复下载；不强行打断。**只有自动策略**才等待空闲并重试切换。
- **自动模式空闲等待**：自动更新会等待聊天空闲并持有切换锁；若中途退出内嵌模式、切换策略或释放会话，在途检查/下载/切换失效。失败或已回退的版本被记录为抑制状态，自动模式不再尝试该版本；手动检查后可手动重试。
- **进度与操作串行**：下载、校验、解压、激活/回退阶段有文案与进度；操作期间按钮禁用，避免并发更新。
- 后台检查只是查询并更新提示状态，不阻塞启动；具体网络异常会显示脱敏后的错误。未验证的界面细节与实际网络时序以测试/实测为准，不在本文断言。

## 7. Android：通过可信本机伴侣使用运行时

- 手机 App 的内嵌 dsh 运行时目标平台为 Linux x64/arm64，**真正的下载、校验、激活与回退都由同一台手机上已配对的本机伴侣（Termux + proot-distro Ubuntu 中的 `mobile_runtime.py` / `mobile_bridge.py`）执行**；App 不打包、不下载、不执行该 Linux runtime 二进制，也不新增 Android 权限。**检查更新由 App 自己向 `pypi.org` 查询元数据**；App 通过 `127.0.0.1:17636` 获取伴侣状态并转发 stage/activate/rollback 请求，同时核对返回的版本与状态，协议不合法即拒绝。
- 用户需要自行准备：Termux（只从 F-Droid 或 GitHub Releases 安装，避免混装/Play 旧版）+ proot-distro Ubuntu 24.04、Python 3.10+、openssl、ca-certificates，并按 [android-dsh.md](android-dsh.md) 安装 `mobile_runtime.py` 与 `deepseek-harness-runtime-bin==0.3.0rc2` 的对应 Linux wheel。项目不打包、不分发 Termux/PRoot/Ubuntu rootfs/runtime。
- 在 App 内输入伴侣交互终端显示的 `LD1.` 配对码完成配对；配对保存的是固定证书与受信关系，配对码不写入普通设置、不回显。配对后 App 才会在伴侣已安装 runtime 的前提下启动内嵌 dsh。
- **下载与独立核对**：点击“下载并更新”后，伴侣独立再次访问 `https://pypi.org/pypi/deepseek-harness-runtime-bin/<distribution>/json` 核对元数据：`info.name == deepseek-harness-runtime-bin`、`info.version` 与请求发行版一致、该版本与匹配文件均未 yanked、`license_expression == MIT`、`requires_python == ">=3.10"`、存在唯一匹配本机架构的 `bdist_wheel` 且其 `requires_python >= 3.10`、大小 0 < size ≤ 256 MiB、SHA-256 为 64 位小写、URL 为 `https://files.pythonhosted.org/packages/<2位hex>/<2位hex>/<60位hex>/<精确 wheel 名>`；与官方 PyPI 元数据不一致即拒绝。随后仅从 `files.pythonhosted.org` 下载对应 wheel（只 HTTPS、不跟随重定向、单次超时 30 秒、总时限 1800 秒、核对 `Content-Length` 与累计字节）。因此**更新时 App 侧需能访问 `pypi.org`，运行伴侣的容器需能访问 `pypi.org` 与 `files.pythonhosted.org`**（`install` 基线同样需要容器访问这两个域名）。
- **支持的版本与元数据约束**：平台仅 `linux`，架构仅 `x64`/`arm64` 且必须与伴侣设备架构一致；当前基线与版本比较下限仍是 `0.3.0-rc.2`（发行版 `0.3.0rc2`）。runtime 版本须为 `X.Y.Z` 或 `X.Y.Z-rc.N`（三段各为无前导零、至多 9 位数字），发行版版本与之对应（`X.Y.Z` 或 `X.Y.ZrcN`）；只接受严格高于当前版本的结果，当前为稳定版时跳过预发布，当前为 rc 时既可升更高 rc 也可升稳定版；被 yanked 的版本或文件拒绝。App 侧校验字段格式与安全边界（`runtimeVersion`/`distributionVersion` 格式、sha256、大小上限、`uri` 为 https 且无 userinfo），并在 stage 前要求 `platform=linux`、`arch` 与伴侣一致、精确官方 wheel 文件名/URL 与摘要合法；伴侣侧则独立向 PyPI 重新核对并要求与官方元数据完全一致。wheel 解包上限：总量 512 MiB、单文件 256 MiB、最多 64 个条目，只接受与基线一致的白名单文件，并通过 `METADATA`/`RECORD`、`--version` 探针（20 秒；基线版本还核对 entry/ripgrep 基线哈希）。更新只替换 runtime，不改动 Termux、Ubuntu、脚本与 proot-distro，且保留旧版目录。更新包约 100 MB，会产生手机流量或局域网传输。
- **回退**：只回退到记录中校验有效的 `previous`（见 §5），回退一次后清空、不能连续回退，也不回退到打包基线；结果不确定时按 §9 重新连接并刷新状态。
- 取消配对时会先停止内嵌宿主并取消在途更新，随后解除配对；配对码失效、疑似泄漏或需要重新绑定环境时按 [android-dsh.md](android-dsh.md) 重新配对/轮换。
- 风险与限制：PRoot 不是安全隔离，伴侣配置可能明文保存；不要让他人接触伴侣终端；遇到安装/更新失败按 [android-dsh.md](android-dsh.md) 的故障排查表处理。该路线未经 Android 真机端到端验收，属于需要用户自装的实验性使用方式，不构成官方 Android 支持或 iOS 支持。

### 7.1 已测范围与联调命令

- **WSL2 Linux x64 真实 runtime 握手（已测）**：2026-12-23 单次实测在 WSL2 Ubuntu 24.04 x86_64 普通进程中，以真实 `scripts/dsh/mobile_bridge.py`、`scripts/dsh/mobile_runtime.py` 与官方 Linux x64 `0.3.0-rc.2` wheel 完成两轮 `launch → initialize → shutdown`，TLS 证书指纹校验、私有 patch 清理与子进程退出均正常；全程未发送 prompt、未调用模型、未配置或读取任何 API Key。该次 wheel 通过已校验缓存复制复用既有缓存（未重新下载约 100 MB），未验证配对 UI、升级/回滚、真实模型会话、真实 MCP 工具、Termux/PRoot 或 Android，也不代表 Linux 桌面 GUI/Flutter 构建已验证。证据：[mobile-linux-smoke.md](evidence/wave-7/mobile-linux-smoke.md)。
- **Flutter↔Python 互通（已测，假 runtime）**：`apps/reader/test/integration/mobile_bridge_interop_test.dart` 使用真实 `mobile_bridge.py`（TLS/配对/状态）与测试假 runtime，覆盖 Dart 手机端客户端/后端 + `SdkAgentHost` 的配对、定位、启动、关闭清理与 stage/activate/rollback 跨进程互通；默认 skip，不联网、不调用模型、不读取用户数据或真实密钥。该结果不等于官方 runtime 在 Android 真机通过。
- **Android 真机（未测）**：Termux/proot-distro、配对 UI、真实设备与官方 Linux runtime 的组合尚未做端到端验收。

以下命令均在仓库根执行（需 `python3`，桥测试需 `openssl`；默认不联网、不调用模型、不读取用户数据或真实密钥）：

| 目的 | 命令 |
| --- | --- |
| 离线 Python 手机脚本测试（默认） | `python3 -m unittest discover -s scripts/dsh -p 'test_mobile*.py' -v` |
| 显式联网核对官方 PyPI（默认跳过） | `LEGADO_TEST_PYPI=1 python3 -m unittest scripts/dsh/test_mobile_runtime.py -v` |
| 假 runtime 联调（TLS/status 预检） | `python3 scripts/dsh/mobile_interop_smoke.py --preflight` |
| 假 runtime 的 Flutter↔Python 互通 | `python3 scripts/dsh/mobile_interop_smoke.py --run-dart` |
| 官方 bridge 只读握手（显式 opt-in） | `python3 scripts/dsh/mobile_interop_smoke.py --official-handshake` |
| 清理临时沙箱 | `python3 scripts/dsh/mobile_interop_smoke.py --cleanup <sandbox_root>` |

- `mobile_interop_smoke.py` 新建沙箱默认在命令结束后清理，需保留时加 `--keep`；`--prepare` 仅创建沙箱并输出路径/缺失项；`--sandbox <路径>` 复用已有沙箱。
- Dart 互通测试默认 skip；`--run-dart` 会准备沙箱、设置 `LEGADO_MOBILE_INTEROP=1` 与 `LEGADO_MOBILE_INTEROP_SANDBOX`，并在 `apps/reader` 下运行该测试。
- `--official-handshake` 仅启动真实 `mobile_bridge.py --root <sandbox>/official-root`，在默认端口 `17636` 被占用时跳过；只做 TLS pin 握手与一次 `status` 查询，不 stage/launch、不联网下载、不调用模型。
- 默认离线 Python 测试使用假 wheel，网络与版本探测由 mock 注入；在线 PyPI 检查仅在显式设置 `LEGADO_TEST_PYPI=1` 时运行。

## 8. 维护者注意

- 上游若改变 wheel 布局（目录/文件名、可执行文件、companion、`METADATA`）、发行版命名、版本规则、下载地址/重定向策略，或 runtime 的启动参数/API/协议，**必须同步更新 App 的清单、目录解析、校验白名单与宿主适配代码**；当前实现只接受与基线结构一致的新版本，布局变更会被拒绝而非猜测安装。
- 打包基线升级时，同时更新 `apps/reader/assets/dsh/runtime-manifest.json` 与 `scripts/dsh/runtime-manifest.json` 并保持逐字节一致；更新版本、大小、SHA-256 与平台资产。
- 新增平台支持（含真正的 Android 原生或 iOS）需先有上游官方包与独立验证证据，不能仅凭 Linux wheel 推断可用。不得把 GPL/AGPL 组件（如 PRoot、Termux 等）打包进应用。
- 发布前复核 `docs/evidence/wave-7/distribution-review.md` 中列出的未核实项（Desktop 下载渠道、官方镜像说明、PEP 740 attestation、法务意见），不要把“未核实”写成承诺。
- PyPI 实时查询可能中断：应保留失败提示与重试入口，不能把网络失败当作“无更新”；也不要据 npm 或 GitHub Releases 的版本号推断 PyPI runtime 已有新版。

## 9. 用户处理步骤

### Windows（内嵌 dsh）

1. **首次安装**：在设置中启用内嵌 Agent 并配置模型/API Key。首次启动若未找到运行时，应用会从官方 PyPI 下载基线 wheel，校验后安装到应用运行时目录；等待进度完成后即可使用。无需另装 Node。
2. **检查更新**：设置中保持默认“每日检查，仅提示”，或点击“检查更新”。提示“已是最新版本”时，若 npm 有新版本但 PyPI 没有对应 wheel，属于上游不同步，无需手动替换。
3. **安装更新**：出现可用版本后点击“下载并更新”（约 100 MB）。应用下载并校验完成后会尝试切换；若此时内嵌 dsh 不空闲（正在回复、等待审批/提问或切换会话），手动模式不会自动切换，会提示“请空闲后再应用更新”——等空闲后**再点一次“下载并更新”**即可完成切换（复用已下载候选，不重复下载）。只有自动模式（automatic）才会等待空闲并自动切换。下载或校验失败不会影响当前版本，可稍后重试。
4. **回退**：更新后若新版异常，在“回退到上一版本”确认对话框中确认；应用会先验证旧版可启动再切换。Windows 优先回退到校验有效的上一版本，无有效上一版本时回退到打包基线；回退一次后上一版本记录清空。升级前版本、旧版目录与用户数据均保留，回退不删除安装目录或工作区。
5. **使用自备运行时**：可设置 `LEGADO_DSH_PATH` 指向自备文件，或把 `dsh` 放入 PATH。此时应用使用该运行时（标记为未验证），不参与应用内更新与回退；`LEGADO_DSH_PATH` 指向无效路径会报错且不会回退到其他来源。该方式仅在桌面装配生效，Android 不读取 `LEGADO_DSH_PATH`、托管目录或 PATH（见 §5）。
6. **常见提示**：
   - “当前使用的是用户自定义或未验证的运行时，已停用网络更新/回退”：改用托管运行时后再操作。
   - “当前对话尚未空闲（回合、审批、提问或会话切换进行中），请空闲后再应用更新”：手动模式不会自动等待；等回复结束后再点一次“下载并更新”即可（无需重新下载）。
   - “没有可回退的运行时版本”：当前没有有效上一版本（例如首次安装或上一版已损坏），无法回退。
   - 自动模式下某版本失败/回退后不再自动升级；可在手动模式下检查并主动重试。

### Android（本机伴侣）

1. **准备伴侣**：按 [android-dsh.md](android-dsh.md) 在手机安装 Termux（F-Droid/GitHub Releases）与 proot-distro Ubuntu 24.04；放置同版本 `scripts/dsh/mobile_runtime.py` 与 `mobile_bridge.py` 到 `~/legado-dsh-mobile`（权限 700），按该文档把目录绑定到容器 `/opt/legado-dsh-mobile` 后，**在容器内先 `cd /opt/legado-dsh-mobile`** 再执行 `python3 mobile_runtime.py install`（使用自定义 `--root` 时，install 与 `mobile_bridge.py` 须带同一 `--root`）。install 固定从官方 PyPI 下载并校验 `deepseek-harness-runtime-bin==0.3.0rc2` 基线（容器需能访问 `pypi.org` 与 `files.pythonhosted.org`）；若伴侣已激活其他版本，install 不会自动升级或降级。
2. **启动伴侣并配对**：前台运行 `python3 mobile_bridge.py`，在手机 App 内输入终端显示的 `LD1.` 配对码完成配对；如需更换配对码，使用 `--rotate` 并重新输入新码。
3. **启用内嵌 dsh 并查看状态**：配对后在 App 中启用内嵌 dsh。App 向同机伴侣查询 `current`（当前版本）与 `previous`（上一版本）；Android 不使用 `LEGADO_DSH_PATH`、托管目录或 PATH。
4. **检查更新**：点击“检查更新”时由 App 自己访问 `pypi.org` 查询元数据（手机侧网络需能访问 `pypi.org`）；有更新才显示“下载并更新（约 X MB）”。
5. **下载并更新**：点击后由伴侣独立向 `pypi.org` 核对元数据、仅从 `files.pythonhosted.org` 下载对应官方 Linux wheel（容器需能访问这两个域名），校验并暂存后再尝试激活。**若下载校验完成时会话正忙**（回合、审批、提问或会话切换中），手动模式不会自动切换，会提示等空闲后再应用更新：等空闲后**再点一次“下载并更新”**即可完成切换（复用已暂存候选，不重复下载）；只有自动策略才等待空闲并自动切换。更新只替换 runtime，保留旧版；Termux、Ubuntu、脚本、数据与旧版目录不变。
6. **回退**：仅当伴侣记录了校验有效的 `previous` 时可用；回退成功后 `previous` 清空，**一次后不能连续回退**，也不会回退到打包基线（与 Windows 不同）。回退同样先重启验证再切换；失败或校验不通过时不改变当前版本。
7. **不确定或断线时**：激活/回退过程中若连接中断、超时或结果未知，不要手改 `state.json`、不要删除 `runtimes/`；App 会尝试重新连接并可能提示“无法确认 runtime 是否已激活/回退（与本机伴侣的连接可能已中断）；请重新连接本机伴侣并刷新状态”。此时**重新连接本机伴侣并刷新状态**，以重新查询到的 `current`/`previous` 为准，再决定重试或回退。
8. 遇到配对、TLS、目录权限、更新失败等问题，按 [android-dsh.md](android-dsh.md) 的故障排查表处理；配对码或 API Key 疑似泄漏时，按该文档轮换/撤销并检查伴侣终端与配置权限。
