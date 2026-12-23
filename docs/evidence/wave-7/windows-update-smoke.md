# Wave 7 · Windows 独立 runtime 更新验收（真实双版 · 夹具低版本基线）

- 日期：2026-12-23
- 设备/系统：Windows x64（win32）
- 测试文件：`apps/reader/test/integration/runtime_update_acceptance_test.dart`（opt-in：仅 `LEGADO_RUNTIME_UPDATE_ACCEPTANCE=1` 时运行；默认 `flutter test` 下 **skip 且不联网**）
- 独占工作目录：`%TEMP%\legado-wave8\win-real-acceptance`（下分 `cache\`、`work\run-*`、`logs\`；每次运行经 `Directory(workRoot).createTemp('run-')` 唯一新建 `run-*`，不清理、不触碰其它目录）
- 本次通过运行的证据：`%TEMP%\legado-wave8\win-real-acceptance\work\run-7518c825\report.json`（`result: "passed"`，`schema: legado.windows-runtime-update-acceptance/1`）
- **gate：通过** —— 以**真实官方相邻两版 wheel**（0.2.2rc2 → 0.3.0rc2，SHA-256 对齐 PyPI 官方元数据）在测试夹具低版本基线上完成：真实生产逻辑 `check` → `stage` → 损坏保护 → `activate` → 重新定位 → `previous`/`rollback`，并对两个版本（含回退后旧版）实际执行 `--version` 与 `--profile sdk` 的 `initialize`/`shutdown`。

> 边界声明（先读）：仓库基线清单（`assets/dsh/runtime-manifest.json`、`scripts/dsh/runtime-manifest.json`）**逐字节未改**，App 实际发布基线仍为 `0.3.0rc2`，官方 latest 也是 `0.3.0rc2`。所谓“旧版 0.2.2rc2”**只存在于测试进程内构造的夹具清单 + 临时目录夹具布局**；本证据**不**声称 App 已发布更新，也不声称验证了“官方发布了比基线更高的新版”。详见第 6 节。

## 1. 官方 PyPI 双版本定位（仅 pypi.org 官方元数据）

- API：`https://pypi.org/pypi/deepseek-harness-runtime-bin/json`（经生产 `HttpRuntimeReleaseMetadataTransport` 获取，测试内断言名称唯一、yanked=false、size/sha256/url 对齐以下值）
- 官方 `info.version`（latest）= **`0.3.0rc2`** = 仓库基线；`releases` 共 11 个键（含 `0.0.0.dev0` 等空/旧键）。
- “更早的同结构同平台 wheel”：**`0.2.2rc2`**（相邻上一个 rc；`0.2.3a3` 为 alpha，被生产版本模型拒绝为“更新”，不作为相邻版）。

| 角色 | 版本（wheel） | runtime 版本 | 上传时间（UTC） | 大小（字节） | SHA-256（= 官方 `digests.sha256`） |
| --- | --- | --- | --- | --- | --- |
| 旧版（夹具基线） | `0.2.2rc2` | `0.2.2-rc.2` | 2026-11-11T12:55:11Z | 86,959,936 | `a791af95a97be205a73354c6819e95b5fe2ff40a57ef8a78d53c188ee33e9aea` |
| 新版（= 仓库基线） | `0.3.0rc2` | `0.3.0-rc.2` | 2026-12-15T14:54:30Z | 91,234,085 | `869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c` |

- 旧版 URL（仅此官方地址）：
  `https://files.pythonhosted.org/packages/4e/87/cc1080f32f3835637d93d265ff94d2b24a1ec6b96780894a7e7eeb0a0b5a/deepseek_harness_runtime_bin-0.2.2rc2-py3-none-win_amd64.whl`
- 新版 URL：`https://files.pythonhosted.org/packages/08/8b/14c50463b89eb3da57555e471ed0a1051a85d4bb48da967fe6538f5c1082/deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl`
- 元数据断言：`repoManifest.artifact.sha256`/`sizeBytes`/`url` 与官方 `0.3.0rc2` wheel 一致；`0.2.2rc2` 与 `0.3.0rc2` 均非 yanked。

## 2. wheel 获取与完整性（不重复下载大包）

- `0.2.2rc2`：直连单流极慢（~75 KB/s）且易断，改用**仅官方地址**的 1 MiB Range 分块下载（83 块、6 并发；逐块校验 `206` 与 `Content-Range: bytes s-e/86959936`，块级重试，日志 `logs/download-old.log`），合并后 `size=86959936`、`sha256=a791af95…e9aea` 与官方元数据一致（`match=True`）。
- `0.3.0rc2`：从 `%TEMP%\legado-wave7` **复制**到 `win-real-acceptance\cache\`，核对 `size=91234085`、`sha256=869fa678…884c` 与官方一致。
- 验收测试从 `LEGADO_RUNTIME_UPDATE_CACHE=win-real-acceptance\cache` 复用两个已校验 wheel：报告 `steps.wheels` 均为 `reusedFromCache: true`；`cacheReuseEvents` 3 次均为 `cacheHit: true`（旧版安装 1 次、新版 `backend.stage` 1 次、损坏后重新 stage 1 次），**大包未再次联网下载**；SHA-256 由生产安装器/校验器对 release 元数据完整校验。
- 测试对缓存目录的约束：`cache` 中已有同名文件但 size/SHA 不符 → **直接 fail，不覆盖、不删除**；下载临时 `.part` 只写在本次独占 `run-*/wheel-download/` 内，校验通过后 rename 进 cache。

## 3. 测试命令与结果

在 `apps/reader` 下（PowerShell；**显式联网**验收，`--no-pub` 不代表不联网）：

```powershell
$base = "$env:TEMP\legado-wave8\win-real-acceptance"
$env:LEGADO_RUNTIME_UPDATE_ACCEPTANCE = '1'
$env:LEGADO_RUNTIME_UPDATE_WORK  = "$base\work"
$env:LEGADO_RUNTIME_UPDATE_CACHE = "$base\cache"
cd <PROJECT_ROOT>\apps\reader
flutter test test/integration/runtime_update_acceptance_test.dart --no-pub -r expanded
```

- 结果：`02:18 +1: All tests passed!`（退出码 0；报告 `startedAtUtc=2026-12-23T15:56:35Z`，`finishedAtUtc=2026-12-23T15:58:54Z`）。
- `flutter analyze test/integration/runtime_update_acceptance_test.dart`：`No issues found!`
- 默认（不设 `LEGADO_RUNTIME_UPDATE_ACCEPTANCE`）：`All tests skipped`（`Skip: 默认跳过：仅当 LEGADO_RUNTIME_UPDATE_ACCEPTANCE=1 时运行（会联网访问官方 PyPI 并真实运行 runtime）`），默认套件不联网。
- 仓库基线清单复核：`assets/dsh/runtime-manifest.json` 运行前后 SHA-256 均为 `3105df0baecb01ddff94de92344c00c4a7da0db0bc0b0909e80efe6a1744ea51`；`scripts/dsh/runtime-manifest.json` 与之逐字节一致。

### 测试覆盖的生产 API / 步骤（单测入口）

1. 读取仓库基线清单（只读，`AgentRuntimeManifest.parse`+`validate`）→ 官方元数据断言（见第 1 节）。
2. 缓存复用/校验（见第 2 节）→ `_CachedWheelDownloader`（缓存命中时复制到生产安装器给定目标路径，否则委托生产 `HttpAgentRuntimeDownloader`，重定向仅允许官方 `files.pythonhosted.org`）。
3. 临时夹具清单：用 `zip_extract` 解包真实 0.2.2rc2 wheel，按仓库基线 payload 路径做 dist-info 版本替换（`-0.3.0rc2.dist-info` → `-0.2.2rc2.dist-info`）后逐个计算 size/sha256，写 `run-*/fixture-baseline-manifest.json`；文件集合必须与基线 payload 替换后的 9 个路径完全一致（旧 wheel 的 `dist-info/{RECORD,WHEEL,entry_points.txt}` 与仓库基线一样不进入 payload 列表），否则抛错。
4. `DefaultAgentRuntimeInstaller(layout: AgentHostLayout(<run>/agent_host), manifest: fixtureManifest).install()` 安装旧版夹具 → `findInstalled` 整树校验 → 旧版 runtime 实跑探测。
5. `WindowsRuntimeUpdateBackend(layout:, baseline: fixtureManifest, installer: oldInstaller, fallback: DefaultAgentRuntimeLocator(manifest: fixtureManifest, …), catalog: PyPiRuntimeReleaseCatalog(), downloader: cachingDownloader, environment: const {})`：
   - `locate()` → 夹具旧版；`check(current)` → 官方 `0.3.0rc2` release（`matchesRepoManifestArtifact: true`）；
   - `stage(release)` → 候选 `0.3.0-rc.2` 落位 `<run>/agent_host/runtimes/win-x64/0.3.0-rc.2/…exe`，`locate()` 仍返回旧版（stage 不切换 active）；
   - 损坏保护：篡改候选 `…-win-x64-rg.exe` 末字节后 `activate(candidate)` 抛 `AgentRuntimeException(code: runtimeVerificationFailed, message: "staged runtime 0.3.0-rc.2 failed re-verification")`，`locate()` 仍为旧版；
   - 重新 `stage`（缓存复用）恢复原文件；`activate(candidate2)` → `locate()==candidate2`，`check(activeNew)==null`；
   - `previous()` → 旧版且 `locate()` 仍为新版（不切换）；`rollback()` → 旧版，`locate()` 为旧版，`previous()==null`；回退后旧版 runtime 再次实跑探测。

### 关键事实（来自 `run-7518c825\report.json`）

| 项 | 值 |
| --- | --- |
| `officialMetadata.officialLatest` / `containsNewerThanPinned` | `0.3.0rc2` / `false` |
| 旧版夹具安装 `fixtureInstallOld` | 6,557 ms；phases `downloading → verifyingArtifact → extracting → verifyingPayload → completed`；locate 结果 `0.2.2-rc.2 / 0.2.2rc2 / downloaded / verified` |
| `check(old)` | 3,844 ms；release `0.3.0-rc.2 / 0.3.0rc2 / win / x64 / 91,234,085 B / 869fa678…884c`；与仓库基线 artifact 完全一致 |
| `stage(release)` | 16,814 ms；phases 同上；candidate `<run>/agent_host/runtimes/win-x64/0.3.0-rc.2/deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-win-x64.exe`；`activeAfterStage: 0.2.2-rc.2` |
| 损坏保护 | 篡改 `…-win-x64-rg.exe`：`f9dde634…42cb` → `46fdfb18…e753`；`AgentRuntimeException.runtimeVerificationFailed`；`activeAfterFailedActivate: 0.2.2-rc.2` |
| `activate` 后 | active `0.3.0-rc.2 / 0.3.0rc2 / downloaded / verified`；`checkAfterActivateIsNull: true` |
| `previous()` | `0.2.2-rc.2`，`activeUnchanged: 0.3.0-rc.2` |
| `rollback()` | 返回并重新定位到 `0.2.2-rc.2`；`previousAfterRollbackIsNull: true` |

## 4. 两个版本真实运行实测（空白环境、独立 DSH_HOME、禁遥测、无模型）

探测方式：`Process.start` 直接运行候选目录内 exe，`includeParentEnvironment: false`，子进程环境仅：`SystemRoot`、`windir`、`TEMP`、`TMP`（均指向 `run-*/probe-*/tmp`）、`PATH=<SystemRoot>\System32`、`DSH_HOME=<run>/probe-*/dsh_home`（每次探测独立新建）、`DSH_TELEMETRY_MODE=DISABLED`、`DSH_TELEMETRY_DISABLED=1`。不传任何 API Key/用户配置。只发 `initialize`（参数 `cwd`、`provider: deepseek-official`、`model: deepseek-v4-flash`、`approvalRequests: true`、`capabilities.userQuestions: true`）与 `shutdown`，**不发 session/query，不触发任何模型调用**。

| 探测 | `--version` stdout / 退出码 | `initialize` 耗时 / serverInfo | `shutdown` | 进程退出码 | stderr | 独立 DSH_HOME 条目数 |
| --- | --- | --- | --- | --- | --- | --- |
| 夹具旧版（安装后） | `0.2.2-rc.2` / 0 | 3,972 ms / `deepseek-harness-sdk-runtime 0.0.1`，无 error | 无 error、无超时 | 0 | 空 | 9 |
| 新版（activate 后） | `0.3.0-rc.2` / 0 | 2,525 ms / `deepseek-harness-sdk-runtime 0.0.1`，无 error | 无 error、无超时 | 0 | 空 | 8 |
| 回退后旧版 | `0.2.2-rc.2` / 0 | 2,113 ms / `deepseek-harness-sdk-runtime 0.0.1`，无 error | 无 error、无超时 | 0 | 空 | 9 |

- 三次探测均 `usedIsolatedDshHome: true`（条目写在本次临时 `dsh_home`，未触碰 `~/.dsh`）。
- 旧版 `--version` 首次 1,581 ms、回退后 989 ms；新版 1,640 ms。

## 5. 证据脱敏与产物位置

- `report.json` 只写事实与汇总：路径字段统一脱敏为 `<run>/...`（无盘符/用户名/`AppData`/仓库绝对路径），不写原始 stderr/stdout 文本（只保留 `stderrEmpty`/`stderrLength`/`stdoutLine` 等事实字段）；写入前测试内断言报告字符串不含 run 目录、cache 目录、`Directory.current`、`%USERPROFILE%`、`%TEMP%` 片段。
- 报告只写本次独占 `run-*/report.json`，写入前断言文件不存在（不覆盖既有报告）。
- 本次产物：`%TEMP%\legado-wave8\win-real-acceptance\work\run-7518c825\report.json`；下载/测试日志在 `%TEMP%\legado-wave8\win-real-acceptance\logs\`（不放入仓库）；`docs/evidence/wave-7/` 仅新增本文件。

## 6. 真实与模拟的边界（重要）

**真实**：
- 两个 wheel 均为官方 PyPI 发布字节：0.2.2rc2 由官方地址 Range 分块下载、0.3.0rc2 来自 wave-7 已下载缓存复制；二者 size/SHA-256 均与官方元数据一致，并由生产代码在安装/落位时再次校验。
- 以下全部为**生产代码**：`PyPiRuntimeReleaseCatalog`（经 `HttpRuntimeReleaseMetadataTransport`）、`WindowsRuntimeUpdateBackend.check/stage/activate/locate/previous/rollback`、`RuntimeReleaseInstaller.stage`、`DefaultAgentRuntimeInstaller.install/findInstalled`、`DefaultAgentRuntimeLocator`、`AgentRuntimeManifest`/`RuntimeVersionStore` 校验与 active 管理。
- 三个 runtime 进程（旧版、新版、回退后旧版）均为真实官方 exe 的真实 `--version` 与 SDK `initialize`/`shutdown` 握手。

**模拟 / 夹具（局限）**：
- “旧版基线”不是 App 既有状态，也不是官方“可更新到的更高版本”：因官方 latest = `0.3.0rc2` = 仓库基线，无法从官方取得比基线更高的版本。本测试在**临时目录**构造旧版夹具清单（由真实 0.2.2rc2 wheel 解包计算 payload 大小/哈希；仅替换 dist-info 版本、`artifact` 元数据与 `source.uploadedAt`，schema 与仓库基线同结构，共 9 个 payload 文件）与夹具布局，仅替换测试进程内的 `baseline`/`fallback`/`locator`；`check(old)` 返回 `0.3.0rc2` 只在该夹具旧版语境下成立，**不表示 App 已发布更新**。
- 测试注入 `_CachedWheelDownloader` 以复用缓存 wheel（命中时仅做文件复制，SHA 校验交给生产校验逻辑），所以 `ensureCachedWheel` 中真实网络下载 `0.3.0rc2` 的分支本次未执行；生产 `stage` 实际调用的是同一个注入下载器（`cacheHit: true`），未重复下载大包。生产 `HttpAgentRuntimeDownloader` 仅被实例化作为缓存未命中时的委托。
- 官方元数据获取为真实网络（3.8 s）；若离线或官方元数据不可达，`check`/元数据断言会失败（本测试是显式联网验收）。
- 仓库基线清单、产品代码、`App` 运行时均未改动；未运行任何模型；未读取任何用户配置/凭据；未触碰 `~/.dsh`。未提交（`git status` 显示测试文件为已修改的未提交状态）。

## 7. 后续执行命令（复跑 / 复核）

需先准备好两个已通过官方元数据校验的 wheel 放到独占 cache 目录（本次 `win-real-acceptance\cache` 已有，可直接复用）；再执行第 3 节命令。若换新 cache 目录，测试会尝试用生产 `HttpAgentRuntimeDownloader` 从官方 URL 下载（网络慢时可先按官方地址用 Range 分块抓取并校验 size+sha256 后放入 cache）。离线只做“默认 skip 校验”：

```powershell
cd <PROJECT_ROOT>\apps\reader
flutter test test/integration/runtime_update_acceptance_test.dart --no-pub -r expanded   # 不设标志 → All tests skipped
```
