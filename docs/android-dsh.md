# Android 本机伴侣：安装与故障排查指南

> 适用对象：在 Android 手机上使用 legado-cross 的「内嵌 dsh」模式，并自己安装 Termux + proot-distro（Ubuntu 24.04）运行 dsh runtime 的用户。
> 文档核对日期：2026-12-23。命令按 Termux 官方仓库当前 **proot-distro 5.12.0**（官方文档与 issue #666）核对；两个脚本的命令、配对码显示与 `--rotate` 行为按仓库当前 `scripts/dsh/mobile_runtime.py`、`scripts/dsh/mobile_bridge.py` 核对；App 界面（Agent 接入面板、本机伴侣配对对话框、DSH 运行时更新区、模型配置对话框）按 `apps/reader/lib/features/reader/presentation/` 与 `apps/reader/lib/features/reader/application/` 当前代码核对。整条链路**尚未在真机上端到端验证**，请把本文当作操作步骤与排障参考。

## 0. 先看清适用边界（务必读完）

- **不是官方 Android 原生包**：Android 上运行的 dsh runtime 是官方 PyPI 的 Linux（x64 / arm64）wheel，在你自己安装的 proot-distro Ubuntu 容器里运行；DeepSeek 官方没有为 Android 提供原生安装包。本路线只由用户自行安装 Termux、proot-distro 与 Ubuntu 镜像，App 和本仓库**不打包、不分发** PRoot、Ubuntu rootfs、Termux 组件或 dsh runtime（原因见 `docs/evidence/wave-7/distribution-review.md`）。
- **iOS 不支持**本机伴侣。
- **仅同一台手机内可用**：伴侣只监听 `127.0.0.1:17636`（手机本机回环），电脑、平板、其他手机都不能连接。
- **验证状态**：截至 2026-12-23，这条 Android 本机伴侣路线**未在真机上完成端到端验证**，也未在应用商店版 App 上验证；项目已有的 Android 运行证据仅限模拟器上的外接模式与早期 PRoot 探测（见 `docs/platform-matrix.md`、`docs/evidence/wave-7/android-probe/report.md`）。
- **只能在 Termux 前台运行**：Android 随时可能冻结或结束后台进程；伴侣进程需要由你在 Termux 里手动前台保持（见 §5）。默认没有开机自启，App 也不会替你启动或保活它。
- **旧的外接 dsh 模式仍然可用**，不受本指南影响（见 `docs/agent-integration.md` §1–§10）。

## 1. 准备清单

| 项目 | 要求 |
|---|---|
| 手机 | Android，能安装 Termux（建议 Android 8 及以上；本项目未做机型兼容验证） |
| Termux | 只从 **F-Droid** 或 **Termux GitHub Releases** 安装（两者签名不同，二选一，不要混装；Google Play 上的旧版不再维护，不要用） |
| 本项目代码 | 与 App **同一版本**（同一 tag/commit）的 `scripts/dsh/mobile_runtime.py` 与 `scripts/dsh/mobile_bridge.py`，两个文件必须一起复制 |
| 磁盘空间 | 建议至少预留 2 GB 以上可用空间：runtime wheel 约 100 MB（官方 PyPI 上 `0.3.0rc2` 的 Linux x86_64 wheel 为 101623730 字节、aarch64 wheel 为 103499228 字节），另有 Ubuntu 容器、解包后的 runtime、缓存与旧版 runtime |
| 网络 | 安装 Ubuntu 镜像（Docker Hub）、Ubuntu 内 `apt` 装 `python3`/`openssl`/`ca-certificates`、从官方 PyPI 下载 runtime，都需要联网 |
| DeepSeek API Key | 你自己的 key，稍后在 App 的模型配置里填写。**本文不提供任何真实 key，也不要在命令行、聊天或截图里粘贴 key** |

**只信任本项目同一版本的这两个脚本**。不要运行网上的"一键安装脚本""破解/加速脚本"，不要从陌生网盘、群文件获取 `mobile_runtime.py`、`mobile_bridge.py` 或 runtime 压缩包；除 Termux 官方 `pkg` 源、Ubuntu 官方 `apt` 源、Docker Hub 官方 `ubuntu:24.04` 镜像和官方 PyPI 外，不需要其他下载源。

## 2. 第一步：在 Termux 里装好 Termux 与 Ubuntu 24.04

从 F-Droid（<https://f-droid.org/en/packages/com.termux/>）或 Termux GitHub Releases（<https://github.com/termux/termux-app/releases>）安装 Termux，打开后依次执行：

```sh
pkg update
pkg install -y proot-distro
```

`proot-distro` 会自动带上 `proot` 与 `python` 依赖。确认当前版本是 v5.x（本文按 5.12.0 核对）：

```sh
proot-distro --help
```

然后安装 Ubuntu 24.04（官方 Ubuntu 镜像，从 Docker Hub 拉取）：

```sh
proot-distro install ubuntu:24.04
```

要点（v5 命令变化，照着敲即可）：

- 必须写带标签的 **`ubuntu:24.04`**。v5 起 `install` 的参数是 Docker/OCI 镜像引用；只写 `ubuntu` 等于 `ubuntu:latest`，**不会**得到 24.04。对已装好的容器默认名字是 `ubuntu`（镜像名去掉标签），下面的 `login ubuntu` 用的就是这个名字。
- 想自定义名字可以加 `-n 名字`（旧参数 `--override-alias` 已弃用，仅作兼容接受）。
- 命令别名：`proot-distro` 可简写为 `pd`，`login` 可简写为 `sh`，例如 `pd sh ubuntu` 等同 `proot-distro login ubuntu`；`install` 也可写 `i`、`in`、`ins`。
- 安装失败或中断一般不会留下半个容器，可重新执行 `proot-distro install ubuntu:24.04`；如果 Docker Hub 返回 429 限流（共享网络常见），隔一段时间重试即可，不要改用来源不明的镜像脚本。
- 如果 `proot-distro --help` 里没有 `login` / `install` 这类用法，或 `install ubuntu:24.04` 提示参数不识别，说明本机版本较旧：先执行 `pkg update && pkg upgrade` 再重试。v4 → v5 是大改版，变更说明见官方 issue <https://github.com/termux/proot-distro/issues/666>。

确认容器已安装：

```sh
proot-distro list
```

### 给 Ubuntu 容器补上 python3、openssl 和 CA 证书

官方 `ubuntu:24.04` 镜像很精简，默认没有 `python3` 与 `openssl`。先进入一次容器并安装：

```sh
proot-distro login ubuntu
```

在容器里执行（提示符变成 root@localhost 之类）：

```sh
apt-get update
apt-get install -y --no-install-recommends python3 openssl ca-certificates
python3 --version
exit
```

`python3 --version` 应为 3.12（脚本要求 Python 3.10+）。`openssl` 供伴侣首次运行时生成 TLS 证书用，`ca-certificates` 用于下载时校验证书。这里不需要 pip、npm 或 Node.js。

## 3. 第二步：把两个脚本放到 Termux 私有目录

在 Termux 主目录的私有目录里建一个固定位置，例如 `~/legado-dsh-mobile/`。Termux 的 `~` 是 `/data/data/com.termux/files/home`，属于 Termux 的应用私有存储，不是 `/sdcard` 共享存储。

**方式 C（推荐：手机端无需 git，用打包脚本生成 zip）**：

在电脑上执行（仓库根目录或任意目录均可）：

```sh
python3 scripts/dsh/package_mobile_companion.py
# 默认输出 build/legado-dsh-mobile.zip（build/ 已被仓库忽略）
```

- 脚本只用 Python 3.10+ 标准库，无新依赖；重复执行可重新打包且结果一致。
- 包内只有单一 `legado-dsh-mobile/` 目录，只含白名单文件：`mobile_runtime.py`、`mobile_bridge.py`、`LICENSE`、`android-dsh.md`（仓库有 `THIRD_PARTY_NOTICES.md` 时一并包含）；不打包其它文件，不递归目录，不跟随符号链接。
- 目标位置已有本工具生成的包会直接替换；若是别的文件会拒绝覆盖（确认要覆盖才加 `--force`）。

把 `build/legado-dsh-mobile.zip` 经你惯用的方式传到手机（例如 Termux 能读到的下载目录），然后在 **Termux 里**操作：

```sh
termux-setup-storage      # 首次需要授予存储权限；已授权可跳过
pkg install -y unzip      # 若已安装可跳过
cd "$HOME"                # 在 Termux 私有主目录操作，不要在下载目录里解包或运行
unzip -l ~/storage/downloads/legado-dsh-mobile.zip   # 先核对列表：只应出现 legado-dsh-mobile/ 下的白名单文件
unzip -o ~/storage/downloads/legado-dsh-mobile.zip -d "$HOME"
chmod 700 "$HOME/legado-dsh-mobile"
ls -l "$HOME/legado-dsh-mobile"
rm ~/storage/downloads/legado-dsh-mobile.zip   # 共享下载目录里别留副本
```

- 解包后目录是 `~/legado-dsh-mobile/`，里面应只有 `mobile_runtime.py`、`mobile_bridge.py`、`LICENSE`、`android-dsh.md`（以及 `THIRD_PARTY_NOTICES.md`）。包内文件权限为 0644，解压后目录收紧为 700，保持只有当前 App 用户可以进入和读取。
- **不要在下载目录（`~/storage/downloads`、`/sdcard` 等）里解包或运行两个脚本**：那是共享存储，其他 App 可读，且 proot-distro 会把它绑定进容器。
- 已有伴侣升级时，同样用 `unzip -o ... -d "$HOME"` 覆盖即可：只替换包内这些文件，不会删除 `~/legado-dsh-mobile/` 里的其它文件，也不会碰容器数据目录 `/root/.legado-dsh-mobile/`（runtime、证书、令牌、工作区、会话都在后者），保留后 App 配对继续有效。若之前给 `install` / `mobile_bridge.py` 传过自定义 `--root 路径`，升级后仍要带同一个 `--root`（`--root` 指定数据目录，不是脚本目录）。
- 覆盖前建议先把旧的两个脚本另存一份（例如 `~/legado-dsh-mobile-old/`）。

**方式 A（在 Termux 里直接取本项目同一版本）**：

```sh
pkg install -y git
git clone <本项目仓库地址> ~/legado-cross-src
cd ~/legado-cross-src
git checkout <与 App 相同的 tag 或 commit>
mkdir -p ~/legado-dsh-mobile
cp scripts/dsh/mobile_runtime.py scripts/dsh/mobile_bridge.py ~/legado-dsh-mobile/
chmod 700 ~/legado-dsh-mobile
```

**方式 B（App 由本地源码构建，或你无法在 Termux 里克隆仓库）**：把你电脑上**同一版本**项目里的 `scripts/dsh/mobile_runtime.py` 与 `scripts/dsh/mobile_bridge.py` 两个文件传到 Termux 主目录：

```sh
mkdir -p ~/legado-dsh-mobile
# 例如文件先经你惯用的方式放到 Termux 能读到的下载目录：
# termux-setup-storage    # 首次需要授予存储权限
# cp ~/storage/downloads/mobile_runtime.py ~/storage/downloads/mobile_bridge.py ~/legado-dsh-mobile/
# rm ~/storage/downloads/mobile_runtime.py ~/storage/downloads/mobile_bridge.py   # 共享目录里别留副本
chmod 700 ~/legado-dsh-mobile
```

这两个脚本在本项目中是公开源码，不是凭据；但仍然只放一份在 Termux 私有目录里，不要长期散落在下载目录或共享存储中。不要从其他版本单独拿其中一个文件：`mobile_bridge.py` 依赖同目录的 `mobile_runtime.py`，两者必须成对、同版本。

核对文件存在：

```sh
ls -l ~/legado-dsh-mobile
```

应能看到 `mobile_runtime.py` 和 `mobile_bridge.py`。**不要**把它们、配置或任何 key 放到 `/sdcard`、`/storage/emulated/0`、`Download` 等共享目录：这些目录其他 App 可读，而且 proot-distro 默认会把 `/sdcard` 与 `/storage/emulated/0` 绑定进 Ubuntu 容器。

## 4. 第三步：在 Ubuntu 24.04 里安装官方 runtime

从 Termux 进入 Ubuntu，并把上一步的脚本目录通过 `--bind` 挂进容器：

```sh
proot-distro login --bind="$HOME/legado-dsh-mobile:/opt/legado-dsh-mobile" ubuntu
```

说明：

- `--bind SRC[:DST]`（短写 `-b`）是 proot-distro 官方支持的选项，可重复；`SRC` 是 Termux 里的真实路径，`DST` 必须是容器内的绝对路径。这里把 Termux 的 `~/legado-dsh-mobile` 映射到容器内 `/opt/legado-dsh-mobile`，两个环境用的是同一份脚本文件（注意是读写绑定，容器内对它的改动会直接落到 Termux 私有目录）。
- 不要加 `--shared-home`：那会把整个 Termux 主目录挂到容器的 `/root`，没有必要且更容易混淆。
- 容器内 `~` 指的是 `/root`（在容器的 rootfs 里），和 Termux 的 `~` 是两个不同的目录。

进入容器后执行（Ubuntu 登录后默认在 `/root`，**必须先 `cd /opt/legado-dsh-mobile`**，安装和后面启动伴侣都一样）：

```sh
cd /opt/legado-dsh-mobile
python3 mobile_runtime.py install
```

这一步做的事（均由项目自有脚本完成，不需要 pip）：

- 从**官方 PyPI** 读取 `deepseek-harness-runtime-bin==0.3.0rc2` 的发布元数据，下载与本机架构匹配的 Linux wheel（x86_64 或 aarch64；容器里的 `uname -m` 可查看架构）；
- 用脚本内置的该版本固定大小与 SHA-256 核对下载内容与元数据，不符会拒绝安装；
- 解包到默认数据目录 `~/.legado-dsh-mobile`（即容器内 `/root/.legado-dsh-mobile`）下的 `runtimes/0.3.0-rc.2/`，再原子激活（写入 `state.json` 的 current / previous）；
- 成功时打印已安装 runtime 可执行文件的路径（在 `~/.legado-dsh-mobile/runtimes/0.3.0-rc.2/payload/` 下），退出码为 0。

补充：

- **必须在 Ubuntu 容器内运行**。在 Termux 本机直接跑会报 `错误: install 仅支持 Linux（Termux Ubuntu 环境）`。
- 重复执行 `install` 是安全的：当前激活的就是 0.3.0rc2 时只打印路径，不重复下载。
- 脚本**不自动升级或降级**：如果之后 App 已经把 runtime 更新到别的版本，再跑 `install` 会提示当前已激活某版本而拒绝改动；后续版本由 App 下发给伴侣安装（见 §7）。
- `--root 路径` 指定的是**数据目录**（默认 `~/.legado-dsh-mobile`），不是脚本目录；`install` 与 `mobile_bridge.py` 必须带**同一个** `--root 路径`（例如 `python3 mobile_runtime.py install --root /root/my-data` 和 `python3 mobile_bridge.py --root /root/my-data`），否则会指向默认目录、看起来像数据丢失。不建议改到共享目录。
- 联网要求：容器里的 `install` / 更新下载需要能访问 `pypi.org`（查询发布元数据）和 `files.pythonhosted.org`（下载 wheel）。
- 若出现下载失败、证书错误或 SHA 不匹配，按 §10 排查后重试，**不要**改用第三方来源的 runtime 包或跳过校验。

## 5. 第四步：启动伴侣并在 App 里配对

在容器里启动伴侣（同样先进入 `/opt/legado-dsh-mobile`，不要假设当前仍在脚本目录）：

```sh
cd /opt/legado-dsh-mobile
python3 mobile_bridge.py
# 若安装时用了自定义数据目录，则改为带同一个 --root 参数，例如：
# python3 mobile_bridge.py --root /root/my-data
```

- 伴侣只监听 `127.0.0.1:17636`，默认数据目录是 `~/.legado-dsh-mobile`（容器内 `/root/.legado-dsh-mobile`，下含 `runtimes/`、`state.json`、`tls/`、`token`、`tmp/`、`dsh-home/`、`workspace/`）。首次运行会用系统 `openssl` 生成自签名 TLS 证书，并生成随机配对令牌（权限 0600）。
- 启动后终端会打印 `pairing code: LD1.…`。这是 `LD1.` 开头、共 133 个字符的保密码（格式为 `LD1.` + 64 位十六进制证书指纹 + `.` + 64 位十六进制令牌），**像密码一样保管**，不要截图外发、不要贴进聊天或 issue。
- 配对码只在交互式终端（标准输入与标准输出都是终端）显示；如果你把输出重定向到文件或经管道运行，终端会提示 `pairing code hidden (non-interactive terminal); run in a terminal to display it` 并隐藏配对码。请直接在当前终端前台运行，也不要加 `| tee` 之类。
- 配对码不会被写入任何文件或日志；它只在每次启动（或 `--rotate`）时打印到当前终端。
- **这个终端要保持在前台运行**；不要在它运行期间关闭 Termux、切到别的终端里再套一层 proot，也不要在 Ubuntu 里再运行 `proot-distro`。按 `Ctrl+C` 可正常停止伴侣（会一并结束它启动的 runtime 子进程）。
- 建议同时在 Termux 通知栏点「Acquire wakelock」并允许 Termux 不受电池优化限制（不同厂商设置路径不同），减少锁屏后被系统冻结的概率；这只能降低概率，本项目未在真机上验证后台存活。

然后在 App 里按顺序操作：

1. 打开 legado-cross App，进入**书架**。
2. 点书架上的 **Agent 接入** 入口（手机上是按钮，桌面/宽屏是侧栏或状态点）打开「Agent 接入」面板。面板最上方的「接入模式」有「关闭 / 外接 dsh / 内嵌 dsh」三档，选 **内嵌 dsh**。Android 上内嵌 dsh 不会自己下载 runtime，需要先完成上面的配对；未配对时面板会让先配对（提示「尚未与手机伴侣配对，请先输入配对码完成配对」）。
3. 面板里「接入模式」下方是 **本机伴侣（实验性）** 卡片：右侧状态显示「未配对」，卡片上按钮是「查看说明并配对」。点它打开同名的「本机伴侣（实验性）」对话框，把终端里 `pairing code: ` 之后整串 `LD1.` 配对码粘贴到「配对码」输入框（占位文字「输入本机伴侣提供的配对码」），点「配对」：
   - 对话框里会再次给出 4 条说明：初始需自行安装 Termux + Ubuntu（PRoot）并准备运行环境、在 Ubuntu 中运行仓库提供的 `scripts/dsh/mobile_bridge.py` 并保持前台、配对后运行时会接收模型 API Key 和本机 MCP 授权、PRoot 不隔离同一用户的数据。
   - 配对码很长，请完整复制，不要带入空格或换行；格式不对时会提示「配对失败：配对码格式无效，请从本机伴侣重新复制完整的配对码」。
   - 输入框是隐藏输入的（下方小字：「输入时隐藏且不回显；不会记录或保存，关闭本窗口后即清除。」）；无论成败，提交后立即清空输入，关闭对话框也会清除，App 不保存配对码本身。
   - 配对成功会提示「手机伴侣配对成功」；卡片状态变为「已配对」、按钮变为「管理与解除绑定」，再打开对话框时只显示绑定状态和「解除绑定」按钮。之后 App 固定该伴侣的 TLS 证书（证书指纹来自配对码），重连不再需要配对码。
   - 如果没看到这张卡片：它只在 Android 版本机伴侣模式下显示；在其他平台或更早的 App 版本里看不到。不要改用其他途径输入配对码，先确认安装的是包含本机伴侣界面的同一版本 App。
4. 切回书架，点 **AI 助手**（只有内嵌 dsh 模式下才出现这个入口）进入对话页。首次进入时若还没配置模型，会有横幅提示「尚未配置模型 API Key，可在「模型配置」中填写后直接对话。」；点横幅上的「去配置」或页面上的「模型配置」打开 **模型配置** 对话框，填写你的 DeepSeek API Key 及相关模型选项后保存。**凭据引用保持默认的 `DEEPSEEK_API_KEY`**：当前手机伴侣只支持默认凭据，改用自定义凭据会提示「当前手机伴侣只支持默认 DEEPSEEK_API_KEY，请改用默认凭据后再启动内嵌 Agent」。已保存的 API Key 不会回显，留空表示不修改。保存后会重启内嵌 Agent，稍候即可在 AI 助手里对话。

补充说明：

- 如果进入 AI 助手后看到「手机伴侣上未找到可用的内嵌 Agent 运行时，请先在伴侣端安装」，说明容器里还没装好 runtime：回到 Ubuntu 终端执行 §4 的 `python3 mobile_runtime.py install`（在另一个终端操作前先 `Ctrl+C` 停掉伴侣也行，装完再启动）。
- 模型配置对话框底部会提示「API Key 以明文保存在本机应用数据目录，请勿共享该目录」；而一旦开始对话，API Key 也会交给本机伴侣（详见 §8）。

## 6. 轮换配对码（`--rotate`）与泄漏处理

配对码被看到、截图、或者你不确定是否泄漏时：

```sh
# 1) 在正在运行 mobile_bridge.py 的 Ubuntu 终端按 Ctrl+C 停止
# 2) 仍在 /opt/legado-dsh-mobile 目录下，带 --rotate 重新启动：
cd /opt/legado-dsh-mobile
python3 mobile_bridge.py --rotate
```

当前实现中 `--rotate` 的行为：

- 只**替换随机配对令牌**（同时旧配对码立即失效）；TLS 证书不重新生成，证书指纹不变。
- 不是"轮换完就退出"的一次性命令：它会先打印新的 `pairing code: LD1.…`，然后直接继续监听 `127.0.0.1:17636`。看到新码后保持这个终端在前台即可，不需要再单独敲一次启动命令。
- App 侧：旧配对已失效。回到 Agent 接入面板的「本机伴侣（实验性）」对话框，点「解除绑定」，在确认框「解除本机伴侣绑定？」点「解除绑定」（确认框提示「解除后本机 dsh 运行时将不可用，需要重新输入新的配对码才能再次绑定。」），再按 §5 用新配对码重新配对。重新配对后 App 会继续固定同一张证书。

- 解除绑定是 App 本地的操作，**不要求伴侣在线**：即使伴侣已停止（或暂时无法连接），也可以先在 App 里解除本地绑定，再按 §5 重新配对；已保存的配对并不代表伴侣当前在线，启动伴侣后才能实际连接。

若怀疑 **API Key** 泄漏：只轮换配对码不能撤回已经交给 runtime 的 key。请到 DeepSeek 平台作废该 key 并新建，在 App 的模型配置中替换。

## 7. App 内 DSH 更新与手机流量

- App 内的 DSH runtime 是**独立更新**的，跟 App 本身升级分开。在 Android 上，下载、校验、解包、激活与回退都由**已配对的本机伴侣**在你的 Ubuntu 容器里完成（走官方 PyPI 与 SHA 校验）；App 本机不下载、不执行 runtime 二进制。
- 更新区位于 Agent 接入面板的「接入模式」下方，标题是「DSH 运行时」，**接入模式选「内嵌 dsh」时才显示**。它显示「当前 / 基线 / 可更新至」版本标签，以及「检查更新」「下载并更新（约 N MB）」「回退到上一版本」（只在上一个版本存在时出现，二次确认「回退 DSH 运行时？」）等按钮；这些动作是发给已配对伴侣执行的。未配对或配对失效时会提示先完成配对。发现新版本时，Agent 接入面板标题「Agent 接入」旁还会出现「有新版本」小标记（鼠标悬停/长按提示「DSH 运行时发现新版本」）。检查更新由 App 自身向 `pypi.org` 查询版本，因此手机（App 侧）网络需要能访问 `pypi.org`；实际下载由已配对伴侣完成，需要容器能访问 `pypi.org` 与 `files.pythonhosted.org`。
- 更新策略在更新区底部，有三档，**只影响内嵌 dsh 的运行时更新**：
  - **每日检查，仅提示**（默认）：界面说明「默认。每天检查一次新版本；有更新时只在这里提示，不自动下载。」即每 24 小时首次进入内嵌 dsh 时检查一次；
  - **手动检查**：界面说明「不自动检查；只有点击「检查更新」时才查询新版本。」；
  - **自动下载并更新**：界面说明「发现新版本后自动下载并在空闲时切换；每次可能下载约 100 MB，手机流量下请注意。」
- 更新包约 100 MB 量级，会消耗**手机流量**并占用存储空间；建议在 Wi-Fi 下操作，留足空间。
- 更新会**保留旧版**（每个版本在 `runtimes/` 下各有独立目录）。
- **失败时保持旧版**：安装、暂存（stage，下载并解包到新版本目录）或切换激活任一步失败时，当前激活的版本保持不变，不会损坏你正在用的版本；按提示复查原因后重试即可。
- **「回退到上一版本」是你手动发起的操作**，与上面的“失败自动保持旧版”不是一回事：它只在上一个已安装版本存在**且校验有效**时出现，确认后会把上一版设为当前版本；回退一次后“上一版本”记录即清空（一次只能退一版，不能连续回退），旧版本目录仍留在 `runtimes/` 下。若上一个版本已失效或不存在，按钮不会出现，只能按提示重新安装/更新。
- 如果切换、回退的结果不确定（例如中途断线、App 与伴侣失联），**以重新连接后查询到的版本为准**：回到 App 关闭再打开 Agent 接入面板、或重启伴侣并等 App 重新连上，查看「DSH 运行时」里的「当前 / 可更新至」；**不要手工改 `state.json`，也不要删 `runtimes/` 里的目录**。
- 更新不会打断正在进行的回复：手动点「下载并更新」若下载完成时内嵌 dsh 会话正忙（正在回复等），**不会立刻自动切换**，请等会话空闲后再点一次「下载并更新」完成切换；「自动下载并更新」模式也只在空闲时切换。需要立即生效时先等当前回复结束。
- **App 不更新这两个脚本，也不更新 Termux、Ubuntu 容器或 proot-distro**。如果新版 App 提示协议不识别或连接异常，优先检查两个脚本是否与 App 同一版本。

**手动升级两个脚本（由你自己操作）**：

1. 在运行 `mobile_bridge.py` 的 Ubuntu 终端按 `Ctrl+C` 停止伴侣（若已停止可跳过）。
2. 从**与本 App 同一版本**的仓库取出 `scripts/dsh/mobile_runtime.py` 与 `scripts/dsh/mobile_bridge.py`，**成对**复制到 Termux 私有脚本目录 `~/legado-dsh-mobile/` 覆盖旧文件（在 Termux 里操作即可，容器内的 `/opt/legado-dsh-mobile` 通过绑定看到的就是这两个文件）。也可以按 §3 方式 C 在电脑上重新打包后用 `unzip -o` 覆盖解压。只替换这两个脚本，不要动其它东西。
3. 用**同一个容器、同样的 `--bind`** 重新进入并启动：

```sh
proot-distro login --bind="$HOME/legado-dsh-mobile:/opt/legado-dsh-mobile" ubuntu
cd /opt/legado-dsh-mobile
python3 mobile_bridge.py
```

- 升级只替换两个脚本文件，**不要删除 `~/legado-dsh-mobile/` 或容器里的 `/root/.legado-dsh-mobile/`**：数据（runtime、旧版、证书、令牌、工作区、会话）都在 `/root/.legado-dsh-mobile/`，保留它们后 App 的配对继续有效，不需要重新配对；只要没做过 `--rotate`，重启终端里显示的仍是原来的 `LD1.` 配对码。
- 如果你之前给 `install` 或 `mobile_bridge.py` 传过自定义 `--root 路径`，升级后启动 `mobile_bridge.py` 仍要带**同一个 `--root` 路径**，否则会指向默认目录，看起来像“数据没了”（其实还在原来的目录里）。同理，以后重装/升级 runtime 也只针对那个 `--root` 目录。
- 覆盖前建议先把旧的两个脚本另存一份（例如同一私有目录外的 `~/legado-dsh-mobile-old/`），万一新版有问题可以复制回来再重启；不要用“删掉整个数据目录再重装”的方式升级。
- 更新/配对失败或你不想用时，随时可在 App 中把接入模式切回「关闭」或「外接 dsh」；**外接模式仍可用**（按 `docs/agent-integration.md` 在电脑上运行 dsh）。
- 以上界面位置与文案按本指南核对时的 App 代码描述，实际显示以你手上同一版本 App 的界面为准。

## 8. 安全与隐私边界（必须了解）

- **仅本机**：伴侣只监听 `127.0.0.1:17636`，只能在同一台手机上由 App 访问；配对后连接使用 TLS 1.2+，App 只信任配对码里携带的证书指纹（证书固定），不依赖系统根证书。不要试图把它转发到局域网或公网，也不要使用来源不明的中转/代理脚本。
- **交给伴侣的数据**：在 App 里完成模型配置后，**API Key 会交给伴侣**（进而交给它启动的 dsh runtime 使用）；本机 MCP 的访问授权也会授予伴侣，让助手能调用 App 的书架/阅读等工具。请只在你自己掌控的手机上配对。
- **PRoot 和同 UID 不是安全隔离**：proot-distro / PRoot 只是路径翻译，不是内核级沙箱；Ubuntu 容器里的 root 只是"假 root"，不等于手机 root，但容器文件仍位于 Termux 应用私有目录内。**同一 Android 用户（同一 UID）下的进程、Termux 里的其他程序、你安装的不可信 App 或脚本（若具备访问条件），并不能被 PRoot 挡住**。不要用这条路线运行来路不明的程序。
- **配置文件可能是明文**：容器内 `/root/.legado-dsh-mobile` 及 App 本机应用数据目录里保存的运行配置、证书私钥、API Key 等可能以明文落盘（App 模型配置对话框也提示"API Key 以明文保存在本机应用数据目录"），项目未提供额外的静态加密。手机被盗、被 root、装了不可信应用或把目录备份到云/共享盘，都可能导致泄漏。不要把数据目录改到 `/sdcard` 等共享目录，也不要在其中存放与阅读无关的敏感文件。
- **日志与终端输出不要外发**：伴侣终端会把配对码打印到屏幕；伴侣、runtime 与 App 的日志可能包含书名、会话内容、本机地址、配置片段甚至凭据。排查问题时只把必要片段（先自行删去 key、token、配对码）发给可信的人，不要整段发到公开群组、issue 或网盘。
- **保留工作区**：`/root/.legado-dsh-mobile` 里除了 runtime 还有你的 `workspace/`、`dsh-home/` 等会话/工作区数据。不要随手删这个目录；重装容器前先备份（见 §9 的清理说明）。
- **日志与 patch 残留也可能是敏感内容**：`dsh-home/`、`workspace/`、`tmp/` 以及会话输出、终端输出里可能留下对话日志、工具输出、文件改动与 patch 残留，其中可能含书名、会话正文、路径、配置片段甚至凭据片段。它们不会自动清理。确实需要清理时，**先确认服务和会话都已结束**（伴侣已 `Ctrl+C` 停止，必要时用 `proot-distro ps` 确认没有残留会话并用 `proot-distro kill` 结束），再只处理你已确认具体路径的文件；不要边运行边删，也不要把整个数据目录删掉来“清干净”（会丢 runtime、证书/令牌与工作区，需重新安装并重新配对）。

## 9. 停用、恢复与清理

**临时停用**：

1. 在运行 `mobile_bridge.py` 的终端按 `Ctrl+C`（会停止伴侣及其启动的 runtime 子进程）；如果终端已经关掉，可新开 Termux 执行 `proot-distro ps` 查看残留会话，并用 `proot-distro kill`（参数见 `proot-distro kill --help`）结束；也可以在 Android 设置里"强制停止"Termux（会一并结束容器内所有进程）。
2. 在 App 里把 Agent 接入切回「关闭」或「外接 dsh」。

**恢复使用**（数据、runtime、配对都还在；没有做过 `--rotate`、没有在 App 里解除绑定的话，不需要重新配对）：

```sh
proot-distro login --bind="$HOME/legado-dsh-mobile:/opt/legado-dsh-mobile" ubuntu
cd /opt/legado-dsh-mobile
python3 mobile_bridge.py
```

若期间做过 `--rotate` 或在 App 里解除过绑定，需要按 §5 重新配对。手机重启后 Termux 不会自动运行，需要你重新执行以上命令。

**清理（不可逆，先停服务、先确认不需要保留数据，再逐项处理）**：

- 清理前提：先在运行伴侣的终端按 `Ctrl+C` 停止服务和会话（或按上面「临时停用」确认无残留会话），在 App 里把接入模式切回「关闭」或「外接 dsh」。
- 只清 Ubuntu 容器（会删掉容器内的 `/root/.legado-dsh-mobile`：runtime、旧版、证书/令牌、工作区）：先确认不需要保留任何会话/工作区数据，再在 Termux 执行 `proot-distro remove ubuntu`。
- 只清脚本（不要用递归删除整个目录）：先备份可能还要用的文件，再在 Termux 里只删这两个已知文件 `rm ~/legado-dsh-mobile/mobile_runtime.py ~/legado-dsh-mobile/mobile_bridge.py`；确认 `ls -A ~/legado-dsh-mobile` 已为空后，再用 `rmdir ~/legado-dsh-mobile`（目录非空时 `rmdir` 会拒绝，不会误删其它文件）。
- 想保留数据请先拷贝出来：在容器里把 `/root/.legado-dsh-mobile` 中需要的文件拷出并妥善保管（注意其中可能含明文凭据、证书私钥、日志与 patch），再决定是否清理原位置。
- App 侧：在 Agent 接入面板的「本机伴侣（实验性）」对话框里点「解除绑定」（确认「解除本机伴侣绑定？」），必要时把接入模式改回「关闭」或「外接 dsh」。
- 容器与缓存占空间时，可执行 `proot-distro clear-cache` 清理下载缓存（不影响已装容器，但下次安装需重新下载）。

## 10. 故障排查

| 现象 | 可能原因与处理 |
|---|---|
| Termux 里提示 `proot-distro: command not found` | 没装成功：确认 Termux 来自 F-Droid/GitHub，重新 `pkg update && pkg install -y proot-distro` |
| `proot-distro install` 参数报错或不认识 `ubuntu:24.04` | proot-distro 版本过旧（v4）：`pkg update && pkg upgrade` 后 `pkg install proot-distro` 更新到 v5.x 再试 |
| 装出来的不是 24.04 | 写成了 `install ubuntu`（等价 `latest`）。删除错的容器 `proot-distro remove ubuntu`，改用 `proot-distro install ubuntu:24.04` |
| 安装 Ubuntu 报网络错误 / HTTP 429 | Docker Hub 拉取被限流或网络不稳：等一会重试；不要改用第三方镜像或"一键脚本" |
| 容器里 `python3: command not found` | 忘了装：`proot-distro login ubuntu` 后执行 `apt-get update && apt-get install -y --no-install-recommends python3 openssl ca-certificates` |
| `openssl: command not found` / 启动伴侣提示 `setup failed: openssl CLI not found in PATH` | 容器内缺 `openssl`：按 §2 安装后用 `which openssl` 检查 |
| 直接运行 `mobile_runtime.py install` 报「install 仅支持 Linux（Termux Ubuntu 环境）」 | 在 Termux 本机跑了：先按 §4 用 `--bind` 进入 Ubuntu 容器，在容器内的 `/opt/legado-dsh-mobile` 下运行 |
| `mobile_runtime.py install` 下载报证书错误 | 容器内缺 CA 证书或系统时间不对：安装 `ca-certificates`，确认手机时间自动同步，再重试；**不要**关闭校验或换第三方包 |
| `mobile_runtime.py install` 提示 SHA/大小与固定基线不符或严格校验失败 | 先确认脚本是否为当前版本、下载是否完整（可重试）；若官方 wheel 将来改变了打包结构或文件清单，严格校验会拒绝并按预期保持原状（不安装、不切换），这是有意设计：此时先检查是否有兼容的新版脚本（与本 App 同版本仓库）再试。**不要绕过校验，不要手工解压覆盖 `runtimes/`**；原版本仍可继续使用 |
| 手动升级脚本后提示版本/协议不匹配、连接异常或 App 提示重新配对 | 确认：两个脚本成对来自同一版本并已覆盖；伴侣已用同一容器、同一 `--bind` 重启；先前用了自定义 `--root` 的仍带同一 `--root`；App 与本机脚本版本对应。仍不行就切回「关闭」或「外接 dsh」，并把旧脚本复制回来重启 |
| `mobile_runtime.py` 报语法/版本错误 | 容器内 Python 低于 3.10：`python3 --version` 确认（Ubuntu 24.04 应为 3.12） |
| 提示「不支持的 CPU 架构」或架构不匹配/无法执行 runtime | 容器内 `uname -m` 应为 `x86_64` 或 `aarch64`（也接受 `arm64`）；本项目只支持 Linux x64/arm64。不要用 `--architecture` 强行装别的架构 |
| 再次运行 `install` 报「当前已激活 …，首装脚本不自动升级/降级」 | 正常：首装脚本只装固定基线。要换版本请在 App 的 DSH 更新区操作（含「回退到上一版本」），不要手工替换 `runtimes/` 里的文件 |
| `cd /opt/legado-dsh-mobile` 不存在 | 登录时漏了 `--bind="$HOME/legado-dsh-mobile:/opt/legado-dsh-mobile"`；确认 Termux 里 `~/legado-dsh-mobile` 两个脚本存在再重新登录 |
| 启动伴侣提示 `cannot listen on 127.0.0.1:17636` | 已有旧的 `mobile_bridge.py` 在跑：回到对应终端 `Ctrl+C`，或 `proot-distro ps` 查会话后 `proot-distro kill`，再启动 |
| 终端显示 `pairing code hidden (non-interactive terminal)`，看不到配对码 | 伴侣只在交互式终端显示配对码。不要用管道、重定向或后台方式运行；直接在 Termux → Ubuntu 的终端里前台执行 `python3 mobile_bridge.py` |
| 提示「配对码格式无效，请从本机伴侣重新复制完整的配对码」 | 复制不完整、带入了多余空格/换行或少了 `LD1.` 前缀。整段复制 `pairing code: ` 之后的 `LD1.` 到结尾 |
| 提示「配对失败，请确认本机伴侣已在前台运行后重试」/「配对失败：无法连接本机伴侣，请确认已在本机 Termux + Ubuntu 中启动并保持前台」/「配对失败：本机伴侣未接受配对，请确认配对码仍然有效后重试」 | 确认：伴侣终端在前台运行并显示 `LD1.` 配对码；用同一台手机；接入模式是「内嵌 dsh」；做过 `--rotate` 就用新码 |
| 提示「本机伴侣身份校验失败，请重新配对」/「无法安全连接本机伴侣」 | 证书指纹与 App 里保存的不一致（例如换过数据目录或清过数据）。确认连的是自己的伴侣终端后，在 App 的「本机伴侣（实验性）」对话框里解除绑定，并用当前配对码重新配对 |
| App 提示「尚未与手机伴侣配对，请先输入配对码完成配对」 | 还没配对，或已在 App 里解除绑定：按 §5 重新配对 |
| App 提示「手机伴侣上未找到可用的内嵌 Agent 运行时，请先在伴侣端安装」或「请先运行 mobile_runtime.py install」 | 容器里还没装 runtime：按 §4 在 Ubuntu 里运行 `python3 mobile_runtime.py install`，再在 App 里重试 |
| App 提示「当前手机伴侣只支持默认 DEEPSEEK_API_KEY，请改用默认凭据后再启动内嵌 Agent」 | 模型配置里的凭据引用被改成了自定义值：改回默认 `DEEPSEEK_API_KEY` 并重新填写保存 |
| Agent 接入面板里找不到「本机伴侣（实验性）」卡片或「DSH 运行时」更新区 | 卡片只在 Android 版本机伴侣模式下显示；更新区只在接入模式选「内嵌 dsh」后显示。仍看不到说明是平台或 App 版本问题，不是操作错误；不要用其他方式输入配对码，换用包含该界面的同版本 App |
| 配对成功后过一会断开 | Termux/伴侣被后台限制了：回到 Termux 保持 Ubuntu 终端前台，Termux 通知栏获取 wakelock，系统电池设置里允许 Termux 后台活动；真机后台保活尚未验证 |
| `--rotate` 后 App 连不上或提示配对失效 | 旧配对已失效：确认带 `--rotate` 的伴侣仍在终端前台运行；在 App 的「本机伴侣（实验性）」对话框里先解除绑定，再按 §6 用新显示的 `LD1.` 码重新配对 |
| 锁屏、切到其他 App 或重启手机后不可用 | 伴侣不是常驻服务，需手动重新进入 Ubuntu 启动；本项目默认不做开机自启 |
| 更新 runtime 后异常 | 在 DSH 更新区点「回退到上一版本」切回旧版；若仍异常，查看更新区提示，必要时切回「外接 dsh」或「关闭」，不要手工替换成第三方 runtime。回退结果不确定时，以重新连接后更新区显示的「当前」版本为准，不要手工改 `state.json` 或删 `runtimes/` |
| 更新/回退过程中断、不确定当前用的是哪个版本 | 重新连接后查询：关闭再打开 Agent 接入面板，或重启伴侣等 App 重新连上，查看更新区「当前 / 可更新至」；不要手工改 `state.json`、不要删 `runtimes/` 目录；无法确认时先切回「关闭」或「外接 dsh」再排查 |
| 想清掉旧日志、会话输出或 patch 残留 | 先停止伴侣并确认没有残留会话，再只删除确认过具体路径的文件；不要边运行边删，不要用递归命令删除整个数据目录或脚本目录 |
| 提示 `proot` 嵌套 / 不能再运行 proot | 不要在 Termux 里已处于另一个 proot 的环境中再跑 `proot-distro`，也不要在 Ubuntu 里再运行 proot-distro |
| 空间不足 | 查看剩余空间；`proot-distro clear-cache` 清缓存；确认不用的旧容器已删除；不要删除 `/root/.legado-dsh-mobile` 里不认识的文件（含工作区与旧版 runtime） |

## 11. 官方链接与依据

- Termux 官网：<https://termux.dev>；F-Droid 安装页：<https://f-droid.org/en/packages/com.termux/>；GitHub Releases：<https://github.com/termux/termux-app/releases>；安装说明（含来源签名、Google Play 说明）：<https://github.com/termux/termux-app#installation>
- proot-distro 官方仓库与命令文档：<https://github.com/termux/proot-distro>；v5 变更说明：<https://github.com/termux/proot-distro/issues/666>；PyPI：<https://pypi.org/project/proot-distro/>
- Termux 官方包版本依据（`proot-distro` 5.12.0）：<https://github.com/termux/termux-packages/blob/master/packages/proot-distro/build.sh>
- 官方 runtime 包：<https://pypi.org/project/deepseek-harness-runtime-bin/0.3.0rc2/>（Linux x86_64 wheel 101623730 字节 / aarch64 wheel 103499228 字节；`requires_python >= 3.10`）
- 本仓库相关文档：`docs/agent-integration.md`（内嵌 dsh 模式、运行与安全边界）、`docs/platform-matrix.md`（Android 验证状态）、`docs/evidence/wave-7/android-probe/report.md` 与 `docs/evidence/wave-7/distribution-review.md`（PRoot 路线探测与合规边界）、`THIRD_PARTY_NOTICES.md`（仓库不含 PRoot/rootfs/Termux 组件）

**本文核对到的 proot-distro 5.12.0 事实**（2026-12-23）：`install` 接受 OCI 镜像引用（`ubuntu:24.04`；裸 `ubuntu` 视为 `latest`）；默认容器名为镜像名去掉标签（`ubuntu`）；`-n/--name` 自定义名，`--override-alias` 已弃用；命令别名 `pd` 与子命令别名 `sh`（`login`）、`i/in/ins`（`install`）；`login` 支持 `-b/--bind SRC[:DST]`、`--shared-home`、`--isolated`、`--minimal`、`--work-dir` 等；`ps`/`kill` 管理会话；容器 rootfs 位于 Termux 私有目录 `$PREFIX/var/lib/proot-distro/containers/<name>/rootfs/`；不支持嵌套 proot；默认会绑定 `/sdcard`、`/storage/emulated/0` 等共享路径；Termux 仓库当前 `proot-distro` 为 5.12.0（依赖 `proot`、`python`、`python-pip`）。

**截至 2026-12-23 仍未验证、需要你自行留意的边界**：

1. 整条 Android 本机伴侣链路（Termux + proot-distro Ubuntu + 伴侣 + App 内嵌 dsh）**未在真机上端到端验证**；Termux 后台存活、锁屏/切后台、Android 13+ 通知权限、厂商电池策略、应用商店版行为均未验证。
2. App 界面已按本指南核对时的代码核对（Agent 接入面板已含本机伴侣卡片、配对/解除绑定对话框与 DSH 运行时更新区），但未在真机或应用商店版 App 上实际点验；界面位置、文案与可用性以你手上同一版本 App 为准。
3. `proot-distro install ubuntu:24.04` 在真实手机网络下是否会被 Docker Hub 限流、耗时多久，未实测记录。
4. 官方 runtime 后续新版本的下载/校验/激活/回退在真机上的表现，以及更新过程中伴侣与配对状态的实际交互，未实测；本文只核对过首装基线 0.3.0rc2 的元数据与固定校验值。
