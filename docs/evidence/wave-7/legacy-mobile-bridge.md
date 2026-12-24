# 旧版 Android 本机伴侣（Termux + PRoot）运行细节存档

> **这不是生产安装入口。** 本页只保存旧版「本机伴侣」方案（Termux + proot-distro Ubuntu 中运行 `scripts/dsh/mobile_runtime.py` / `scripts/dsh/mobile_bridge.py`，由 App 配对连接）的脚本运行细节与历史核对记录，供排查旧环境与追溯证据使用。
>
> - 该方案**已废弃**，不再作为 Android 上使用内嵌 dsh 的推荐方式；App 的新版本已不再提供本机伴侣配对入口（单 APK 内嵌 dsh 不再需要伴侣与配对）。
> - 现行走法见 [docs/android-dsh.md](../../android-dsh.md)（只安装阅读一个 APK）；运行时更新机制见 [docs/dsh-updates.md](../../dsh-updates.md)。
> - 本方案从未在 Android 真机上完成端到端验收；脚本、协议与测试仍在仓库中保留，相关测试命令见 `docs/dsh-updates.md` 的维护者章节。
> - 核对日期：2026-12-23。以下命令与行为按当时仓库的 `scripts/dsh/mobile_runtime.py`、`scripts/dsh/mobile_bridge.py`、`scripts/dsh/package_mobile_companion.py`、`scripts/dsh/mobile_interop_smoke.py` 与 proot-distro 5.12.0 记录。

## 1. 旧方案概览

- App 不打包、不下载、不执行 runtime 二进制；由用户在 Termux 自装 proot-distro Ubuntu 24.04，在容器里运行仓库提供的两个 Python 脚本；脚本从官方 PyPI 下载 Linux x64/arm64 的 `deepseek-harness-runtime-bin` wheel（基线 `0.3.0rc2`）并启动 runtime。
- 伴侣只监听 `127.0.0.1:17636`，首次运行用系统 `openssl` 生成自签 TLS 证书，App 通过终端显示的 `LD1.` 配对码固定证书指纹并完成配对；之后 App 经本机回环连接伴侣，由伴侣执行下载、校验、激活与回退。
- iOS 不支持；PRoot 不是安全隔离；伴侣与 runtime 配置、API Key 可能明文落盘。

## 2. Termux 与 Ubuntu 24.04 准备

```sh
pkg update
pkg install -y proot-distro          # 当时核对版本 5.12.0，命令别名 pd
proot-distro install ubuntu:24.04    # v5 起参数是 OCI 镜像引用；裸 ubuntu 等于 latest
proot-distro login ubuntu
```

容器内补依赖（官方镜像精简，默认无 python3/openssl）：

```sh
apt-get update
apt-get install -y --no-install-recommends python3 openssl ca-certificates
python3 --version    # 3.12（脚本要求 3.10+）
exit
```

要点：Termux 只从 F-Droid 或 GitHub Releases 安装（签名不同，勿混装；Play 旧版不维护）；`--override-alias` 已弃用，自定义名用 `-n`；Docker Hub 429 时限流重试，勿换第三方镜像；不要嵌套 proot。

## 3. 放置脚本（Termux 私有目录）

- 推荐用电脑端打包：`python3 scripts/dsh/package_mobile_companion.py` 生成 `build/legado-dsh-mobile.zip`（白名单：`mobile_runtime.py`、`mobile_bridge.py`、`LICENSE`、`android-dsh.md`、`THIRD_PARTY_NOTICES.md`；单一 `legado-dsh-mobile/` 目录，不递归、不跟随符号链接）。
- 在 Termux 中：`termux-setup-storage` → `cd "$HOME"` → `unzip -l` 核对列表 → `unzip -o ~/storage/downloads/legado-dsh-mobile.zip -d "$HOME"` → `chmod 700 "$HOME/legado-dsh-mobile"` → 删除下载目录副本。
- 或在 Termux 内 `git clone` 同版本仓库后把 `scripts/dsh/mobile_runtime.py`、`scripts/dsh/mobile_bridge.py` 复制到 `~/legado-dsh-mobile/`（两个文件必须成对同版本）。
- 不要在 `/sdcard`、`/storage/emulated/0`、下载目录中解包或运行（共享存储可被其他 App 读取，且 proot-distro 默认绑定共享路径）。

## 4. 容器内安装官方 runtime

```sh
proot-distro login --bind="$HOME/legado-dsh-mobile:/opt/legado-dsh-mobile" ubuntu
cd /opt/legado-dsh-mobile
python3 mobile_runtime.py install
```

- `--bind SRC[:DST]`（`-b`）把 Termux 私有脚本目录映射进容器；不要加 `--shared-home`；容器内 `~` 是 `/root`。
- `install` 行为：从官方 PyPI 读 `deepseek-harness-runtime-bin==0.3.0rc2` 元数据，按本机架构（x86_64/aarch64）下载 Linux wheel，用脚本内置固定大小与 SHA-256 校验，解包到 `~/.legado-dsh-mobile/runtimes/0.3.0-rc.2/payload/`，原子写 `state.json` 的 `current`/`previous`，成功打印可执行文件路径；不需要 pip。
- `install` 仅在 Linux（容器内）可用；重复执行安全（已是基线只打印路径）；不会自动升级或降级（已激活其他版本时拒绝改动，后续版本由 App 下发伴侣安装）；`--root 路径` 指定数据目录（默认 `~/.legado-dsh-mobile`），`install` 与 `mobile_bridge.py` 必须带同一 `--root`。
- 联网域名：容器需访问 `pypi.org` 与 `files.pythonhosted.org`；App 侧检查更新需访问 `pypi.org`。

## 5. 启动伴侣、配对与轮换

```sh
cd /opt/legado-dsh-mobile
python3 mobile_bridge.py            # 自定义数据目录时带同一 --root
```

- 默认数据目录 `~/.legado-dsh-mobile`（容器内 `/root/.legado-dsh-mobile`），含 `runtimes/`、`state.json`、`tls/`、`token`、`tmp/`、`dsh-home/`、`workspace/`。
- 首启生成自签 TLS 证书与随机配对令牌（0600）；终端打印 `pairing code: LD1.<64位hex证书指纹>.<64位hex令牌>`（共 133 字符），像密码一样保管，不写文件与日志。
- 配对码只在交互式终端显示；重定向/管道运行会显示 `pairing code hidden (non-interactive terminal); run in a terminal to display it`。保持该终端前台；`Ctrl+C` 停止伴侣并结束其 runtime 子进程。
- `--rotate`：只替换配对令牌（旧配对码立即失效），TLS 证书与指纹不变；不是一次性命令，打印新码后继续监听 `127.0.0.1:17636`。之后需在旧版 App 的「本机伴侣（实验性）」对话框解除绑定并用新码重新配对。
- 解除绑定是 App 本地操作，不要求伴侣在线。若怀疑 API Key 泄漏，只轮换配对码不能撤回已交给 runtime 的 key，应到平台作废并新建，在 App 模型配置中替换。
- 旧版 App 操作路径（已移除）：书架 → Agent 接入 → 接入模式选「内嵌 dsh」→「本机伴侣（实验性）」卡片 →「查看说明并配对」→ 粘贴 `LD1.` 配对码 →「配对」（成功提示「手机伴侣配对成功」，卡片变「已配对」）；未配对时面板提示「尚未与手机伴侣配对，请先输入配对码完成配对」。旧版模型配置只支持默认凭据变量 `DEEPSEEK_API_KEY`，自定义时提示「当前手机伴侣只支持默认 DEEPSEEK_API_KEY，请改用默认凭据后再启动内嵌 Agent」。

## 6. 旧方案下的更新与回退

- 更新区「DSH 运行时」仅在内嵌 dsh 模式下显示；检查更新由 App 向 `pypi.org` 查询，下载、校验、解包、激活、回退由已配对伴侣在容器内执行。
- 伴侣下载前独立核对 PyPI 元数据（`info.name`、版本一致、未 yanked、`license_expression == MIT`、`requires_python == ">=3.10"`、唯一匹配架构的 `bdist_wheel`、大小 0 < size ≤ 256 MiB、SHA-256 为 64 位小写、URL 为 `https://files.pythonhosted.org/packages/<2hex>/<2hex>/<60hex>/<wheel 名>`），只从 `files.pythonhosted.org` HTTPS 下载，不跟随重定向，单次超时 30 秒、总时限 1800 秒，核对 `Content-Length` 与累计字节。
- wheel 解包上限：总量 512 MiB、单文件 256 MiB、最多 64 个条目，只接受基线白名单文件，校验 `METADATA`/`RECORD` 与 `--version` 探针（20 秒）。
- 版本规则：仅 `linux` x64/arm64 且与伴侣设备架构一致；只接受严格高于当前版本；当前为稳定版跳过预发布，当前为 rc 可升更高 rc 或稳定版；yanked 拒绝。
- 回退只回到记录中校验有效的 `previous`，成功后 `previous` 清空，一次后不能连续回退，不回退到打包基线；激活/回退结果不确定时 App 只读回查一次 `status`，仍不确定则提示重新连接刷新，不要手改 `state.json` 或删 `runtimes/`。
- 更新只替换 runtime，保留旧版目录，不改 Termux、Ubuntu、脚本、数据目录；更新包约 100 MB。

## 7. 升级脚本（旧方案维护时）

1. 在运行 `mobile_bridge.py` 的终端 `Ctrl+C` 停止伴侣。
2. 从与 App 同版本的仓库成对取出 `mobile_runtime.py` 与 `mobile_bridge.py`，覆盖到 `~/legado-dsh-mobile/`（容器内 `/opt/legado-dsh-mobile` 通过绑定看到同一份文件）；不要删除 `~/legado-dsh-mobile/` 与 `/root/.legado-dsh-mobile/`（runtime、旧版、证书、令牌、工作区、会话都在后者，保留后配对继续有效）。
3. 用同一容器、同一 `--bind` 重新进入并启动 `python3 mobile_bridge.py`；先前用过 `--root` 的仍带同一 `--root`。

## 8. 停用、恢复与清理

- 临时停用：伴侣终端 `Ctrl+C`；终端已关时在 Termux 执行 `proot-distro ps` 查残留会话、`proot-distro kill` 结束；或在系统设置中强制停止 Termux。手机重启后 Termux 不会自动运行，需手动重新进入容器启动。
- 清理（不可逆，先停服务）：只清容器用 `proot-distro remove ubuntu`（会删除容器内 runtime、旧版、证书/令牌、工作区）；只清脚本时只删 `~/legado-dsh-mobile/mobile_runtime.py` 与 `mobile_bridge.py` 两个已知文件，确认目录为空后 `rmdir`；不要递归删除整个数据目录；`proot-distro clear-cache` 只清下载缓存。
- 数据目录中的 `dsh-home/`、`workspace/`、`tmp/` 可能留下对话日志、工具输出与 patch 残留，不会自动清理；清理前先确认服务与会话已结束，只处理确认路径的文件。

## 9. 旧故障排查摘录

| 现象 | 原因与处理 |
|---|---|
| `proot-distro: command not found` / `install` 不认识 `ubuntu:24.04` | Termux 来源不对或 proot-distro 过旧：确认来自 F-Droid/GitHub，`pkg update && pkg upgrade` 后重装 |
| 装出来不是 24.04 | 写成了 `install ubuntu`（等价 latest）；`proot-distro remove ubuntu` 后改用 `ubuntu:24.04` |
| 容器内缺 `python3` / `openssl`（`setup failed: openssl CLI not found in PATH`） | 按 §2 在容器内 `apt-get install python3 openssl ca-certificates` |
| `install` 报「install 仅支持 Linux（Termux Ubuntu 环境）」 | 在 Termux 本机直接跑了，需在 `--bind` 后的容器内运行 |
| `install` 下载证书错误 | 缺 CA 证书或系统时间不对：装 `ca-certificates`、确认时间自动同步；不要关闭校验或换第三方包 |
| SHA/大小不符或严格校验失败 | 确认脚本版本与下载完整性；官方包结构变化时校验会拒绝并保持原状，不要绕过校验或手工覆盖 `runtimes/` |
| `cd /opt/legado-dsh-mobile` 不存在 | 登录时漏了 `--bind` |
| `cannot listen on 127.0.0.1:17636` | 已有旧 `mobile_bridge.py` 在跑：先停掉或 `proot-distro kill` |
| 看不到配对码 / 配对失败 | 需在交互式终端前台运行；整段复制 `LD1.` 到结尾；确认同机、接入模式为内嵌 dsh、`--rotate` 后用新码 |
| 提示「本机伴侣身份校验失败，请重新配对」 | 证书指纹不一致（换过数据目录或清过数据）：解除绑定后用当前配对码重配 |
| 提示「手机伴侣上未找到可用的内嵌 Agent 运行时」 | 容器内未安装：先 `python3 mobile_runtime.py install` |
| 配对后过一会断开 | Termux 被后台限制：保持前台、通知栏 wakelock、允许后台活动；真机后台存活从未验证 |
| 更新/回退结果不确定 | 重新连接后以更新区显示的「当前」版本为准；不要手改 `state.json` 或删 `runtimes/` |
| 嵌套 proot 报错 | 不要在 Termux 已处于 proot 环境时再跑 `proot-distro`，也不要在 Ubuntu 里再运行 proot-distro |

## 10. 旧方案核对到的外部事实与未验证边界

- proot-distro 5.12.0（2026-12-23 核对）：`install` 接受 OCI 镜像引用；默认容器名为镜像名去标签；`-n/--name` 自定义名，`--override-alias` 已弃用；别名 `pd`、`sh`（login）、`i/in/ins`（install）；`login` 支持 `-b/--bind SRC[:DST]`、`--shared-home`、`--isolated`、`--minimal`、`--work-dir` 等；`ps`/`kill` 管理会话；rootfs 位于 `$PREFIX/var/lib/proot-distro/containers/<name>/rootfs/`；不支持嵌套 proot；默认绑定 `/sdcard`、`/storage/emulated/0` 等。
- 官方 runtime 包：<https://pypi.org/project/deepseek-harness-runtime-bin/0.3.0rc2/>（Linux x86_64 wheel 101623730 字节 / aarch64 wheel 103499228 字节；`requires_python >= 3.10`）。
- 外部参考：<https://termux.dev>、<https://f-droid.org/en/packages/com.termux/>、<https://github.com/termux/termux-app/releases>、<https://github.com/termux/proot-distro>、<https://github.com/termux/proot-distro/issues/666>。
- 未验证边界：整条链路从未在 Android 真机端到端验证；Termux 后台存活、锁屏/切后台、Android 13+ 通知权限、厂商电池策略、应用商店版行为均未验证；`proot-distro install ubuntu:24.04` 在真实手机网络下的限流与耗时未实测；官方 runtime 后续版本在真机上的下载/校验/激活/回退未实测。旧方案仅有 WSL2 Linux x64 真实 runtime 握手（[mobile-linux-smoke.md](mobile-linux-smoke.md)）与假 runtime 的 Flutter↔Python 互通联调记录。
