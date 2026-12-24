# 手机伴侣（Linux x64 / WSL2）官方双版本独立更新验收

- 日期与时间（本地 UTC+8 / UTC）：2026-12-24 00:05:56–00:13:10 / 2026-12-23 16:05:56–16:13:10（旧版 wheel 官方源分块下载约 5 分 35 秒；`MobileRuntime` 双版本驱动运行 00:12:44–00:13:10，`totalMs=26003`）
- 平台：WSL2 Ubuntu 24.04.4 LTS，x86_64，内核 `6.18.58.1-microsoft-standard-WSL2`；系统 Python `3.12.3`
- 被测对象：真实 `scripts/dsh/mobile_runtime.py`（`MobileRuntime`、`_install_baseline`、`_fetch_json`、`_release_from_metadata`、`_baseline_release`）与真实 `scripts/dsh/mobile_bridge.py`（仅 `prepare()`，不监听端口），配合**官方两个 Linux x86_64 wheel**：旧版 `0.2.2rc2`（`0.2.2-rc.2`）、当前基线 `0.3.0rc2`（`0.3.0-rc.2`）
- 性质：**WSL2 内的普通 Linux 本机进程验证，不是 Android 真机、不是 AVD/模拟器、不是 Termux/PRoot，也不是 Flutter 应用运行**。不改变既有 Android 路线结论。
- 结果：**通过**。在自建独占临时根内以旧版 `0.2.2-rc.2` 模拟较低首装 → `stage`/`activate` 官方 `0.3.0-rc.2` → 重新打开（`MobileRuntime` / `MobileBridge.prepare()`）→ `rollback()` → 回退后再次 `stage` 命中复用路径；两个版本 `--version` 前后实测正确；`dsh-home`、`workspace`、配对数据（token / TLS 证书私钥 / 配对记录 / 配对码）在所有切换中逐字节未变；`state.json` 与 `state.json.bak` 按预期迁移。
- 仓库仅新增本文件；未改仓库代码/清单，未提交。

## 1. 范围与边界

本次只验证：

```
独占临时根（0700）
→ 真实 PyPI 版本元数据核对（0.2.2rc2 与 0.3.0rc2，_fetch_json + _release_from_metadata）
→ 旧版官方 wheel：仅官方源 Range 分块下载、逐块校验 206/Content-Range/长度/块 SHA-256、合并后校验官方 size+SHA-256
→ 当前官方 wheel：只读复用既有 android-probe 临时缓存，强制校验 PyPI size+SHA-256
→ 测试进程内仅调整首装基线为旧版 0.2.2rc2（官方 latest = 0.3.0rc2 = 仓库基线，无更高官方新版）
→ 真实 _install_baseline：stage(0.2.2rc2) + activate（含真实 --version 探针）
→ 沙箱内放入 dsh-home/workspace 哨兵数据 + MobileBridge.prepare() 生成配对材料（不监听、不占端口）
→ 恢复生产 BASELINE 后 stage(0.3.0rc2)（完整生产校验，含 BASELINE 文件哈希 pin）
→ 重新打开 MobileRuntime → executable() → 直接 --version → activate(0.3.0rc2)（--version 探针）
→ 再次打开 MobileRuntime 与 MobileBridge.prepare()（配对码保持不变）
→ rollback()（--version 探针）→ 旧版 executable() + 直接 --version
→ 回退后再次 stage(0.3.0rc2)：命中已存在目录复用路径（0 次下载调用）
→ 每个检查点比对沙箱快照与 state.json / state.json.bak
```

- **未**接入 TLS 连接、未监听/占用任何端口（`MobileBridge` 仅调用 `prepare()`，未调用 `serve`/`serve_forever`；未使用 `17636`/`1236`/`1235`/`1234`）。
- **未**发送任何 JSON-RPC、**未**调用模型、**未**配置或读取任何 API Key / 用户配置；不接触其他正在运行的测试。
- 未验证：真实模型会话、TLS 客户端连接、长稳、断线重连、Android 内置路线、Android 真机。既有 fake 双版离线 TLS 测试与单真实版本 Dart↔WSL 验证未重复。
- 驱动进程仅使用 `https_proxy`/`http_proxy` 环境变量访问官方 `pypi.org`（无凭据）；`--version` 子进程环境与生产 `_probe_version` 一致（`PATH=/usr/bin:/bin`、`HOME`/`DSH_HOME` 指向临时探测目录、`DSH_TELEMETRY_DISABLED=1`），不继承代理变量。

## 2. 官方元数据与 wheel 校验（两个版本）

`_fetch_json(PYPI_JSON_URL_TEMPLATE.format(distribution=...))` + `_release_from_metadata(..., arch="x64")` 实测（驱动内耗时：旧版 `2716 ms`、新版 `2980 ms`）：

| 项目 | 旧版 | 当前基线（新版） |
| --- | --- | --- |
| PyPI JSON | `https://pypi.org/pypi/deepseek-harness-runtime-bin/0.2.2rc2/json` | `https://pypi.org/pypi/deepseek-harness-runtime-bin/0.3.0rc2/json` |
| `info.version` / `yanked` / `license_expression` / `requires_python` | `0.2.2rc2` / `false` / `MIT` / `>=3.10` | `0.3.0rc2` / `false` / `MIT` / `>=3.10` |
| runtimeVersion / distributionVersion | `0.2.2-rc.2` / `0.2.2rc2` | `0.3.0-rc.2` / `0.3.0rc2` |
| wheel 文件名 | `deepseek_harness_runtime_bin-0.2.2rc2-py3-none-manylinux_2_28_x86_64.whl` | `deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_x86_64.whl` |
| 大小（字节） | `97364370` | `101623730` |
| SHA-256 | `3c8f15a7a92b12857032995ec5dbcc105f192c36218e9b6bb2c5b54b4ee7db17` | `3f51e90feff92d57b19ddc9a4efbd353c03fef077c4541cc7a6f51ae2c9d44a6` |
| 下载 URL（元数据核对） | `https://files.pythonhosted.org/packages/95/37/ba779ea8e90daa84f9f1ea9982521e9e1f6d99223857efc6f9cf739b4b85/deepseek_harness_runtime_bin-0.2.2rc2-py3-none-manylinux_2_28_x86_64.whl` | `https://files.pythonhosted.org/packages/d7/8d/034bc821889eb3e968c095313e6328450337c910391fef5f91fcd2e13e57/deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_x86_64.whl` |

### 旧版 `0.2.2rc2` 与生产布局兼容性（先核对再下载）

PyPI 上 `0.2.2rc2` 提供 `manylinux_2_28_x86_64` wheel；用官方地址 Range 读取 zip 中央目录与 `WHEEL` / `METADATA` / `RECORD` 后确认与 `mobile_runtime._expected_files("0.2.2rc2", "x64")` 完全一致（12 个文件、无多余目录/软链接）：

- `deepseek_harness_runtime/{__init__.py,_resources.py,deepseek-harness-runtime.json}`、`runtime/deepseek-harness-sdk-runtime-linux-x64`（`182717632` 字节，`0755`）、`...-linux-x64-rg`（`5728032` 字节，`0755`）、`runtime/linux-x64/downloads.json`（`6612` 字节）；
- `deepseek_harness_runtime_bin-0.2.2rc2.dist-info/{METADATA,WHEEL,entry_points.txt,RECORD,licenses/LICENSE,licenses/THIRD_PARTY_NOTICES.md}`；
- `WHEEL` 含 `Tag: py3-none-manylinux_2_28_x86_64`；`METADATA` 含 `Name: deepseek-harness-runtime-bin`、`Version: 0.2.2rc2`、`License-Expression: MIT`、`License-File: LICENSE`、`License-File: THIRD_PARTY_NOTICES.md`、`Requires-Python: >=3.10`；
- `RECORD` 除自身外 11 项均带 `sha256=`，文件集合与预期一致。

因此旧版无需任何“布局放宽”即可通过生产 `_unpack_wheel` / `_verify_metadata` / `_verify_wheel_file` / `_verify_record` 校验。旧版基线 pin（由官方旧 wheel 字节计算，仅用于测试进程内首装基线）：入口 `1cc41d5a8745a5b9d47c8604e44f23eb8af2d8ca02b2afa0be101d5f71be6ea4`，`-rg` `193906679498de4d939345b937fa24e0e69a03c244bd70c859f5e41232713f21`。

### 旧版 wheel 获取：仅官方源 Range 分块下载

- 直连单流实测约 `75 KB/s`（1 MiB 用时 `13.97 s`，97 MB 单流会超过 10 分钟预算）；经本机回环代理时出现 `IncompleteRead`。故仅对**官方 `files.pythonhosted.org` 地址**采用 1 MiB Range 分块、8 并发下载。
- 结果：`93` 块（前 92 块各 `1048576` 字节，末块 `895378` 字节），`8` 并发，耗时 `334.99 s`；每块校验 HTTP `206`、`Content-Range: bytes <s>-<e>/97364370`、实际长度并记录块 SHA-256（93 块各不相同）；32 次块级失败（全部为连接中断 `IncompleteRead`）按块重试成功（68 块一次成功、19 块两次、5 块三次、1 块四次）。
- 合并后本地文件 `size=97364370`、`sha256=3c8f15a7a92b12857032995ec5dbcc105f192c36218e9b6bb2c5b54b4ee7db17`，与官方元数据 `sizeMatch=true`、`shaMatch=true`；全部切换结束后再次核对仍一致。
- 该文件仅存放于自建临时根（仓库外），取证后随临时根清理。

### 当前基线 wheel：只读复用既有缓存

- 只读复用 `%TEMP%\legado-wave7\android-probe\runtime-x86_64.whl`（WSL 经 `/mnt/c` 只读访问），运行前核对 `size=101623730`、`sha256=3f51e90f…44a6`，与当前 PyPI 元数据及 `mobile_runtime.BASELINE` 一致；运行后复核 size/SHA-256 未变（`cacheSourceUnchanged=true`）。

## 3. 仅测试进程内的调整（不放松生产校验）

仓库 `scripts/dsh/mobile_runtime.py` 与 `scripts/dsh/mobile_bridge.py` 未改动（运行前后大小与 SHA-256 一致）；仅驱动进程内存中：

1. **首装基线临时改为旧版**（仅包裹 `_install_baseline` 调用）：`BASELINE` 置为 `0.2.2-rc.2` / `0.2.2rc2`（uri/size/sha256 来自官方元数据，entry/ripgrep pin 来自官方旧 wheel 实测哈希），`PYPI_BASELINE_JSON_URL` 指向 `0.2.2rc2` 的 PyPI JSON。调用结束后在 `finally` 中恢复生产 `BASELINE`（`0.3.0rc2`）与原始 URL（`baselineRestoredToProduction=true`）。
2. **`_download_wheel` 替换为 `verified-cache-copy`**：两个版本均只从已通过官方元数据校验的本地官方字节复制到 stage 给定目标路径，并在复制前校验源文件、复制后校验目标文件的 `sizeBytes` 与 `sha256`（不匹配即抛 `MobileRuntimeError`）。实际 HTTPS 下载在 stage 内未执行（旧版字节由官方源分块下载并逐块/合并校验；新版复用既有缓存）。`stage()` 的官方元数据独立核对（`_verify_official_release`）、zip 条目/路径/类型检查、解包、`RECORD`/`METADATA`/`WHEEL` 校验、基线 payload pin 校验、`--version` 探针，以及 `activate()`/`rollback()`/`executable()` 的整树校验全部为生产逻辑。

`stage(0.3.0rc2)` 调用时生产 `BASELINE` 已恢复：新版解包后的入口与 `-rg` 均按生产 `0.3.0rc2` pin 校验通过（未放松任何生产元数据或文件校验条件）。

## 4. 步骤与实测结果

时间均为 UTC（本地为 UTC+8）；耗时来自驱动计时。

| 顺序 | 操作 | 耗时 | 结果 |
| --- | --- | --- | --- |
| 0 | 初始状态 `MobileRuntime(root)` | — | `current=null`、`previous=null` |
| 1 | `_install_baseline(root)`（测试进程内旧版基线 `0.2.2rc2`，真实 stage + activate） | `10504 ms` | 成功；`runtimes/0.2.2-rc.2` 落盘并激活，`state.json` 与 `.bak`：`{"current":"0.2.2-rc.2","previous":null}` |
| 2 | 重新打开 `MobileRuntime(root)` | — | `current=0.2.2-rc.2`、`previous=null` |
| 3 | 旧版入口直接 `--version` | `293 ms` | 退出码 `0`，stdout `0.2.2-rc.2`，stderr 空 |
| 4 | `MobileBridge(root, runtime).prepare()`（不监听） | `430 ms` | 生成 `token`（`0600`，64 字节）、`tls/{cert.pem,key.pem}`（均 `0600`）；配对码前缀 `LD1`、长度 `133`（值不记录；摘要前 16 位 `0aa3547c6755fb83`） |
| 5 | 写入沙箱哨兵数据 + 配对记录 `mobile-pairing.v1.json` 并取快照 | — | 快照 8 个文件（见 §5） |
| 6 | `stage(0.3.0rc2)`（生产 BASELINE 已恢复，完整校验） | `5474 ms` | 返回 `0.3.0-rc.2`；状态未变（`current=0.2.2-rc.2`、`previous=null`）；沙箱快照一致 |
| 7 | 重新打开 `MobileRuntime(root)` → `executable("0.3.0-rc.2")` | — | `current=0.2.2-rc.2`；入口 `187043008` 字节、`0755`、整树校验通过 |
| 8 | 新版入口直接 `--version`（activate 前） | `229 ms` | 退出码 `0`，stdout `0.3.0-rc.2`，stderr 空 |
| 9 | `activate("0.3.0-rc.2")`（含真实 `--version` 探针） | `355 ms` | 返回 `0.3.0-rc.2`；`state.json` 与 `.bak`：`{"current":"0.3.0-rc.2","previous":"0.2.2-rc.2"}` |
| 10 | 重新打开 `MobileRuntime(root)` | — | `current=0.3.0-rc.2`、`previous=0.2.2-rc.2` |
| 11 | 新版入口直接 `--version`（activate 后） | `214 ms` | 退出码 `0`，stdout `0.3.0-rc.2`，stderr 空 |
| 12 | 再次打开 `MobileBridge(root, runtime).prepare()`（不轮换） | — | 配对码与步骤 4 相同（`samePairingCode=true`，摘要前 16 位仍为 `0aa3547c6755fb83`）；沙箱快照一致 |
| 13 | `rollback()`（含旧版真实 `--version` 探针） | `300 ms` | 返回 `0.2.2-rc.2`；`state.json` 与 `.bak`：`{"current":"0.2.2-rc.2","previous":null}` |
| 14 | 重新打开 `MobileRuntime(root)` → `executable("0.2.2-rc.2")` → 直接 `--version` | `158 ms` | `current=0.2.2-rc.2`、`previous=null`；stdout `0.2.2-rc.2`，退出码 `0`，stderr 空；沙箱快照一致 |
| 15 | 回退后再次 `stage(0.3.0rc2)` | `122 ms` | 返回 `0.3.0-rc.2`；**复用已存在目录路径**，期间下载调用 `0` 次（未联网、未复制 wheel）；状态仍 `current=0.2.2-rc.2`、`previous=null`；沙箱快照一致 |
| 16 | 复用后 `executable("0.3.0-rc.2")` 与直接 `--version` | `221 ms` | 同一入口路径；stdout `0.3.0-rc.2`，退出码 `0`，stderr 空 |

- 生产 `_probe_version` 在步骤 1（旧版 stage/activate）、步骤 6（新版 stage）、步骤 9（新版 activate）、步骤 13（旧版 rollback）均实际执行官方 Linux 入口 `--version` 并校验输出末行与期望版本严格相等，全部通过。
- 两版本 `--version` 切换前后输出均与 `state.json` 的 `current` 一致；无任何 `initialize`/`session`/模型调用。

### 状态迁移（`state.json` 与 `state.json.bak` 每步内容一致）

| 检查点（驱动相对时间） | `state.json` | `state.json.bak` |
| --- | --- | --- |
| after-install-old（`17672 ms`） | `{"current":"0.2.2-rc.2","previous":null}` | 同左 |
| after-stage-new（`23878 ms`） | `{"current":"0.2.2-rc.2","previous":null}` | 同左 |
| after-activate-new（`24593 ms`） | `{"current":"0.3.0-rc.2","previous":"0.2.2-rc.2"}` | 同左 |
| after-rollback（`25110 ms`） | `{"current":"0.2.2-rc.2","previous":null}` | 同左 |
| after-reuse-stage（`25634 ms`） | `{"current":"0.2.2-rc.2","previous":null}` | 同左 |

两个状态文件均为 `0600`、43 字节；`stage` 不改变状态，`activate`/`rollback` 按设计原子更新主文件与备份。

## 5. 沙箱数据、状态与配对数据保护

在旧版首装完成并 `prepare()` 后记录沙箱快照（路径、大小、SHA-256、权限），共 8 个文件：

```
dsh-home/profiles/sdk/cordis.patch.yml
dsh-home/storages-workspace.json
workspace/book-source-sentinel.json
workspace/notes/keep.txt
mobile-pairing.v1.json
token
tls/cert.pem
tls/key.pem
```

在 5 个检查点（stage 新版后、activate 新版后、重新 prepare 配对后、rollback 后、回退后复用 stage 后）与基准快照逐一比对，结果均为 `added=[]`、`removed=[]`、`changed=[]`、`identical=true`（`snapshotsAllIdentical=true`）：

- `dsh-home/` 与 `workspace/` 下哨兵文件内容、大小、权限未因任何版本切换变化；`root/dsh-home`、`root/workspace`、`root/tls`、`root/tmp` 权限均为 `0700`，`root/tmp` 为空。
- 配对数据未变：`token`（`0600`，64 字节）、`tls/key.pem`（`0600`，1708 字节）、`tls/cert.pem`（`0600`，1224 字节）、`mobile-pairing.v1.json` 的 SHA-256 与权限在所有检查点一致；重新打开 `MobileBridge.prepare()`（不轮换）得到同一配对码（`samePairingCode=true`）。配对码、token 与证书/私钥内容均未写入本证据或日志。
- `root` 最终顶层条目：`dsh-home`、`mobile-pairing.v1.json`、`runtimes`、`state.json`、`state.json.bak`、`tls`、`tmp`、`token`、`workspace`；无残留 `.stage-*` / `.state-*` 临时条目。

### 已安装目录实测

| 版本目录（`<临时根>/runtimes/`） | 文件数（含 `install.json`） | 入口大小 / 权限 / SHA-256 | `install.json` SHA-256 |
| --- | --- | --- | --- |
| `0.2.2-rc.2` | `13`（12 payload + `install.json`） | `182717632` / `0755` / `1cc41d5a8745a5b9d47c8604e44f23eb8af2d8ca02b2afa0be101d5f71be6ea4` | `4e3dbb55c1e2e326aeb1e3412ac1bca1406ebc2d283ed16bb1b2ca9c87d76a8b` |
| `0.3.0-rc.2` | `13`（12 payload + `install.json`） | `187043008` / `0755` / `1bbf9f4e00f6abe8a5de820f6c8490bc334fff5ab5f923dd77e9670dd7a08afc` | `e953783c996eae66688cdf745b321a7eda291f94a9153c0d361350bbb23a745c` |

- 旧版 `install.json`：`schemaVersion=1`、`runtimeVersion=0.2.2-rc.2`、`distributionVersion=0.2.2rc2`、`platform=linux`、`arch=x64`、`sizeBytes=97364370`、`sha256=3c8f15a7…7db17`、`entry`/`companions`/`licenses` 与生产期望一致、12 个 payload 文件合计 `188508753` 字节、`installedAt=2026-12-23T16:13:01Z`。
- 新版 `install.json`：`schemaVersion=1`、`runtimeVersion=0.3.0-rc.2`、`distributionVersion=0.3.0rc2`、`platform=linux`、`arch=x64`、`sizeBytes=101623730`、`sha256=3f51e90f…d44a6`、12 个 payload 文件合计 `192837821` 字节、`installedAt=2026-12-23T16:13:08Z`；入口哈希与 `mobile_runtime.BASELINE` 固定 pin 一致。

## 6. 仓库、缓存与清理核对

- 运行前后 `scripts/dsh/mobile_runtime.py`：`52657` 字节，SHA-256 `df362e9ebdafc3e6717d226bafd54fc63df89073f7b0e1305e7330ba903f89fb`；`scripts/dsh/mobile_bridge.py`：`42085` 字节，SHA-256 `fd1a21b6e062c93f915e5994cb0386bd1d2248a8e7964bc5323ba11a841743d4`；均未变化（`repoScriptsUnchanged=true`）。
- 既有缓存 `%TEMP%\legado-wave7\android-probe\runtime-x86_64.whl` 运行前后 `size=101623730`、`sha256=3f51e90f…44a6` 未变（`cacheSourceUnchanged=true`）。
- 驱动以 `sys.dont_write_bytecode=True` 与 `PYTHONDONTWRITEBYTECODE=1` 运行，未向仓库 `scripts/dsh` 写入字节码。
- 运行后：`/tmp` 无残留 `legado-runtime-probe-*` 目录；无本次 runtime 进程残留（按入口名扫描进程数为 `0`）；自建临时根（驱动、旧版分块、下载日志、结果 JSON、隔离 root 与探测目录）已在取证后整体删除。
- 仓库仅新增 `docs/evidence/wave-7/mobile-runtime-update-smoke.md`；未修改其他文件、未提交。

## 7. 真实与模拟边界（重要）

**真实**：
- 两个 wheel 均为官方 PyPI 发布字节：`0.2.2rc2`（linux x86_64）仅从官方 `files.pythonhosted.org` 地址 Range 分块下载并逐块/合并校验；`0.3.0rc2`（linux x86_64）只读复用既有缓存并复核。二者 size/SHA-256 均与官方元数据一致。
- 以下全部为生产代码：`_fetch_json`、`_release_from_metadata`、`_baseline_release`、`_verify_official_release`、`_validate_release`、`MobileRuntime.stage`（含 `_unpack_wheel`/`_verify_metadata`/`_verify_wheel_file`/`_verify_record`/`_verify_baseline_payload`/`_probe_version`）、`activate`、`rollback`、`executable`、`current`/`previous` 及状态原子写入/备份；`MobileBridge.prepare`（token/TLS 生成与配对码复用）。
- 旧版与新版入口的 `--version` 均为真实官方 Linux 二进制执行（含生产 `_probe_version` 探针与驱动直接执行共 7 次成功运行）。

**模拟 / 夹具（局限）**：
- **“较低首装”仅在测试进程内模拟**：官方 latest = `0.3.0rc2` = 仓库基线，无法从官方取得比基线更高的新版；因此仅将测试进程内首装 `BASELINE`/`PYPI_BASELINE_JSON_URL` 临时指向官方旧版 `0.2.2rc2`（调用后恢复生产基线），不代表 App 已发布更新或仓库基线变更。
- `_download_wheel` 在测试进程内替换为 `verified-cache-copy`：stage 内未执行真实 HTTPS 下载流（生产 `_download_wheel` 的 `Content-Length` 校验分支本次未覆盖）；旧版 wheel 的官方源网络获取由驱动外部分块脚本完成并逐块/合并校验，新版复用缓存。替换函数自身在复制前后都强制校验 `sizeBytes` 与 `sha256`。
- 未验证 TLS 连接、桥接请求处理、`launch`/`initialize`/`shutdown`、模型调用、Android 平台壳或真机；本证据只证明 **WSL2 Linux x64 普通进程**下真实 `MobileRuntime` 对两个官方 Linux x64 版本的独立更新、切换、回退、复用与沙箱/配对数据保护主路径。

## 8. 可复制命令（复跑 / 复核）

以下命令在 WSL2 Ubuntu 24.04 x86_64 中执行；路径占位符按本机替换。需要公网访问官方 `pypi.org` / `files.pythonhosted.org`（如本机需回环代理，仅在驱动进程设置 `https_proxy`/`http_proxy`，`--version` 子进程不继承）。临时根请使用自建独占目录，结束后删除。

### 8.1 核对官方元数据与旧版布局（只读，不下载整包）

```bash
python3 - <<'PY'
import json, struct, urllib.request
def get(url, headers=None):
    req = urllib.request.Request(url, headers={"User-Agent": "probe/1", **(headers or {})})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.status, dict(r.headers), r.read()
meta = json.loads(get("https://pypi.org/pypi/deepseek-harness-runtime-bin/0.2.2rc2/json")[2])
item = [u for u in meta["urls"] if u["filename"].endswith("manylinux_2_28_x86_64.whl")][0]
print(item["filename"], item["size"], item["digests"]["sha256"])
size = item["size"]; start = size - 200000
_, _, tail = get(item["url"], {"Range": f"bytes={start}-{size-1}"})
idx = tail.rfind(b"PK\x05\x06")
n = struct.unpack("<4sHHHHIIH", tail[idx:idx+22])[4]
print("zip entries:", n)  # 12，与 mobile_runtime._expected_files 一致
PY
```

### 8.2 旧版 wheel 官方源分块下载与校验（约 5–6 分钟）

```bash
SMOKE=$(mktemp -d /tmp/legado-mobile-update-smoke.XXXXXX)
chmod 700 "$SMOKE"
cat > "$SMOKE/download_old.py" <<'PY'
import concurrent.futures, hashlib, json, os, sys, time, urllib.request
URL = "https://files.pythonhosted.org/packages/95/37/ba779ea8e90daa84f9f1ea9982521e9e1f6d99223857efc6f9cf739b4b85/deepseek_harness_runtime_bin-0.2.2rc2-py3-none-manylinux_2_28_x86_64.whl"
SIZE, SHA, CHUNK = 97364370, "3c8f15a7a92b12857032995ec5dbcc105f192c36218e9b6bb2c5b54b4ee7db17", 1024 * 1024
BASE = os.path.dirname(os.path.abspath(__file__)); OUT = os.path.join(BASE, "old-0.2.2rc2.whl"); PARTS = os.path.join(BASE, "old-parts")
def fetch(i):
    s = i * CHUNK; e = min(SIZE - 1, s + CHUNK - 1); path = os.path.join(PARTS, f"{i:04d}.bin")
    for attempt in range(1, 9):
        try:
            req = urllib.request.Request(URL, headers={"User-Agent": "legado-mobile-runtime-smoke/1", "Range": f"bytes={s}-{e}"})
            with urllib.request.urlopen(req, timeout=60) as r:
                status, cr, data = r.status, r.headers.get("Content-Range"), r.read()
            if status != 206 or cr != f"bytes {s}-{e}/{SIZE}" or len(data) != e - s + 1:
                raise ValueError("bad chunk response")
            with open(path + ".tmp", "wb") as fh: fh.write(data)
            os.replace(path + ".tmp", path); return i
        except Exception:
            time.sleep(min(2 * attempt, 8))
    raise RuntimeError(f"chunk {i} failed")
os.makedirs(PARTS, exist_ok=True)
with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
    list(ex.map(fetch, range((SIZE + CHUNK - 1) // CHUNK)))
h = hashlib.sha256(); n = 0
with open(OUT, "wb") as out:
    for i in range((SIZE + CHUNK - 1) // CHUNK):
        d = open(os.path.join(PARTS, f"{i:04d}.bin"), "rb").read(); h.update(d); out.write(d); n += len(d)
print(json.dumps({"size": n, "sizeMatch": n == SIZE, "shaMatch": h.hexdigest() == SHA}))
assert n == SIZE and h.hexdigest() == SHA
PY
python3 "$SMOKE/download_old.py"
```

### 8.3 复用当前缓存 + 真实 `MobileRuntime` 双版本驱动

```bash
export LEGADO_REPO=/path/to/legado-cross
export SMOKE=/tmp/legado-mobile-update-smoke.XXXXXX            # 8.2 的临时根
export NEW_WHEEL=/mnt/c/Users/<user>/AppData/Local/Temp/legado-wave7/android-probe/runtime-x86_64.whl
export OLD_WHEEL="$SMOKE/old-0.2.2rc2.whl"
# 如本机需回环代理访问 PyPI：export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890
PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
import hashlib, json, os, shutil, subprocess, sys, tempfile, time, zipfile
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.environ["LEGADO_REPO"], "scripts", "dsh"))
import mobile_runtime as mr, mobile_bridge as mb
SMOKE = os.environ["SMOKE"]; ROOT = os.path.join(SMOKE, "root")
OLD_CACHE = os.environ["OLD_WHEEL"]; NEW_CACHE = os.environ["NEW_WHEEL"]
OLD_RV, OLD_DV, NEW_RV, NEW_DV = "0.2.2-rc.2", "0.2.2rc2", "0.3.0-rc.2", "0.3.0rc2"
sha = lambda p: hashlib.sha256(open(p, "rb").read()).hexdigest()

def official(rv, dv):
    meta = mr._fetch_json(mr.PYPI_JSON_URL_TEMPLATE.format(distribution=dv), mr.MAX_JSON_BYTES)
    return mr._release_from_metadata(meta, rv, "x64")

old_rel, new_rel = official(OLD_RV, OLD_DV), official(NEW_RV, NEW_DV)
assert os.path.getsize(OLD_CACHE) == old_rel["sizeBytes"] and sha(OLD_CACHE) == old_rel["sha256"]
assert os.path.getsize(NEW_CACHE) == new_rel["sizeBytes"] and sha(NEW_CACHE) == new_rel["sha256"]
_, entry_rel, rg_rel, _ = mr._expected_files(OLD_DV, "x64")
with zipfile.ZipFile(OLD_CACHE) as zf:
    pins = {"entry": {"path": entry_rel, "sha256": hashlib.sha256(zf.read(entry_rel)).hexdigest()},
            "ripgrep": {"path": rg_rel, "sha256": hashlib.sha256(zf.read(rg_rel)).hexdigest()}}

def verified_copy(release, destination):
    src = OLD_CACHE if release["runtimeVersion"] == OLD_RV else NEW_CACHE
    if os.path.getsize(src) != release["sizeBytes"] or sha(src) != release["sha256"]:
        raise mr.MobileRuntimeError("cache mismatch")
    shutil.copyfile(src, destination)
    if os.path.getsize(destination) != release["sizeBytes"] or sha(destination) != release["sha256"]:
        raise mr.MobileRuntimeError("copy mismatch")
mr._download_wheel = verified_copy

os.makedirs(ROOT, mode=0o700, exist_ok=True)
runtime = mr.MobileRuntime(ROOT)
orig_baseline, orig_url = mr.BASELINE, mr.PYPI_BASELINE_JSON_URL
mr.BASELINE = {"runtimeVersion": OLD_RV, "distributionVersion": OLD_DV, "archs": {"x64": {
    "wheel": mr._expected_wheel_filename(OLD_DV, "x64"), "uri": old_rel["uri"], "sizeBytes": old_rel["sizeBytes"],
    "sha256": old_rel["sha256"], **pins}}}
mr.PYPI_BASELINE_JSON_URL = mr.PYPI_JSON_URL_TEMPLATE.format(distribution=OLD_DV)
try:
    mr._install_baseline(mr.Path(ROOT))            # 旧版较低首装（真实 stage + activate + --version）
finally:
    mr.BASELINE, mr.PYPI_BASELINE_JSON_URL = orig_baseline, orig_url   # 恢复生产基线后再 stage 新版

bridge = mb.MobileBridge(mr.Path(ROOT), runtime)   # 仅 prepare，不监听端口
pair = bridge.prepare()
for rel, text in {"dsh-home/profiles/sdk/cordis.patch.yml": "sentinel\n", "workspace/notes/keep.txt": "sentinel\n"}.items():
    p = os.path.join(ROOT, rel); os.makedirs(os.path.dirname(p), exist_ok=True); open(p, "w").write(text)
snap = lambda: {os.path.relpath(os.path.join(d, f), ROOT): sha(os.path.join(d, f))
                for d, _, fs in os.walk(ROOT) for f in fs if "/runtimes/" not in d.replace(os.sep, "/") + "/"
                and not f.startswith("state.json")}
base = snap()
assert runtime.stage(new_rel) == NEW_RV and snap() == base and runtime.current() == OLD_RV
assert runtime.executable(NEW_RV) and runtime.activate(NEW_RV) == NEW_RV
assert runtime.current() == NEW_RV and runtime.previous() == OLD_RV and snap() == base
assert mb.MobileBridge(mr.Path(ROOT), mr.MobileRuntime(ROOT)).prepare() == pair
assert runtime.rollback() == OLD_RV and runtime.current() == OLD_RV and runtime.previous() is None and snap() == base
assert runtime.stage(new_rel) == NEW_RV and snap() == base and runtime.current() == OLD_RV  # 复用已存在目录
for ver in (OLD_RV, NEW_RV):
    exe = runtime.executable(ver)
    probe = tempfile.mkdtemp(dir=SMOKE)
    env = {"PATH": "/usr/bin:/bin", "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8", "HOME": probe,
           "DSH_HOME": os.path.join(probe, "dsh-home"), "DSH_TELEMETRY_DISABLED": "1"}
    out = subprocess.run([str(exe), "--version"], cwd=probe, env=env, capture_output=True, timeout=60, check=True).stdout.decode().strip()
    assert out == ver, (ver, out)
    shutil.rmtree(probe)
print("PASS", json.dumps({"old": old_rel["sha256"], "new": new_rel["sha256"], "finalState": json.load(open(os.path.join(ROOT, "state.json")))}))
PY
rm -rf "$SMOKE"
```

> 说明：8.3 的 `snap()` 仅用于示意“排除 `runtimes/` 与 `state*.json` 后逐字节一致”的比对；本次实际驱动还额外比对了 `dsh-home`/`workspace`/`tls`/`token`/`mobile-pairing.v1.json` 的文件权限、每个检查点的快照、`state.json` 与 `.bak`、安装目录文件数与入口哈希、`--version` 输出与耗时、下载调用次数、仓库脚本与缓存前后哈希等，结果见上文各节。
