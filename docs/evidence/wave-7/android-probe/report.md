# Wave 7 / 任务 7I — Android 独立 probe App 下 PRoot 可行性实测报告

- 日期：2026-12-23
- 执行：@co-fixer（Wave 7 / 7I，独立技术探测；**只探测，不产品化**；不阻塞 Windows 轨）
- 可写范围：`scripts/android-probe/**`、`docs/evidence/wave-7/android-probe/**`（未改 `apps/reader/**`、`pubspec*`、产品 gradle；未 git commit）
- 配套数据：[`measurements.md`](./measurements.md)、`logs/`（原始 JSON / logcat / badging / env）、`screenshots/`（probe 运行画面）
- 复现说明：[`scripts/android-probe/README.md`](../../../../scripts/android-probe/README.md)

---

## 1. 结论（先看这里）

| 维度 | 结论 | 依据 |
|---|---|---|
| **技术可行性 — x86_64 模拟器（Android 16 / API 36）** | **Go（证据充分）** | targetSdk **35** 与 **36** 两种 probe 构建均全绿（除 1 个有意保留的 `exec-blocked` 对照与 1 个 toybox-hardlink 警告）；PRoot 在 app 沙箱 + `nativeLibraryDir` 下运行 rootfs 命令、运行 dsh runtime `--profile sdk` 并完成 `initialize` NDJSON 握手（3 次×2 构建）；Dart stdio 无污染；loopback/DNS/外网通；无残留；见 §4 |
| **技术可行性 — ARM64 真机** | **待验证** | 无 ARM64 设备；只能给 x86_64 模拟器证据。aarch64 PRoot/rootfs/runtime 制品存在性另行记录，但**未上真机跑过，不判 ARM64 Go** |
| **分发合规性** | **阻塞（No-Go，需 owner/法务决策）** | PRoot（Termux 补丁版）GPL-2.0；Ubuntu base rootfs 含 GPL 组件 + Ubuntu 商标要求；Termux app GPLv3；把 PRoot + rootfs 打包进 App/仓库与仓库规则冲突（与 7B 结论一致，本 spike 无新反证）。见 §6 |
| **建议** | 技术路线继续走 x86_64 已成立；**产品化不要内置 PRoot/rootfs**。优先「文档引导：用户在自装 Termux / proot-distro 里运行 dsh runtime」；或由 owner/法务在「自研无 PRoot 方案 / 下载器式分发（仍有 GPL 义务与仓库政策问题）/ 不做 Android 内置」中决策。详见 §7 |

> targetSdk 说明：本 probe 的 targetSdk 35 / 36 由 `-PprobeTargetSdk` 固定，**仅探测用，不等于正式 App 的 targetSdk 配置**，也未改动 `apps/reader/android/**`。

---

## 2. 探测边界与合规边界（做了什么 / 没做什么）

- **做了**：独立最小 Flutter probe 工程（`scripts/android-probe/app`，包名 `dev.legado.probe.legado_probe`，debug 构建，仅 x86_64）；用 `jniLibs` + `useLegacyPackaging=true` 把 Termux 预编译 PRoot（x86_64）及其 loader/依赖以 `lib*.so` 形式放进 `nativeLibraryDir`（模拟 dsh-Go 的做法）；真实 Dart `dart:io Process` 起 PRoot → rootfs → dsh runtime `--profile sdk` NDJSON 握手。
- **没做**：没有把任何 PRoot 二进制 / rootfs / wheel / runtime 放进仓库（只放脚本、源码、报告、日志、截图）；没触碰 `~/.dsh`；证据中无密钥；没改产品 `apps/reader/lib/**`、`pubspec*`、正式 gradle、正式 targetSdk；没 git commit；没产品化 UI/常驻服务。
- **资源落点**（全部临时）：`<USER_HOME>\AppData\Local\Temp\legado-wave7\android-probe\`（WSL `/mnt/c/...` 同路径）与模拟器 `/data/local/tmp/probe/`、app 私有 `files/`（`adb install -r` 后可随时清）。

## 3. 环境与产物

### 环境
- Windows：Flutter **3.50.1**（Dart 3.14.0，engine `4d35714800`），Android SDK `<USER_HOME>\scoop\apps\android-clt\current`（platform-tools adb 1.0.41，build-tools 36.0.0，platform 36），JDK 17。
- 设备：`emulator-5554`，`sdk_gphone64_x86_64`（emu64xa / x86_64），**Android 16 (API 36)**，`userdebug`，`ro.kernel.qemu=1`，fingerprint `google/sdk_gphone64_x86_64/emu64xa:16/BE2A.250530.026.F3/13894323:userdebug/dev-keys`，安全补丁 2025-07-05，内核 `6.6.66-android15`；AVD `legado_test`（1080x2400）。详见 `logs/env.txt`。
- 资源来源：Termux 官方仓库 `packages.termux.dev`（`proot 5.1.107.105`、`libtalloc 2.6.0`、`libandroid-shmem 0.7`，x86_64）；`cdimage.ubuntu.com` 的 `ubuntu-base-24.04.5-base-amd64.tar.gz`；PyPI `deepseek-harness-runtime-bin==0.3.0rc2` 的 `manylinux_2_28_x86_64` wheel（**PyPI 存在 linux x86_64 wheel**；aarch64 wheel 同版存在，sha256 `b6225ac9…8361`，未用于运行）。

### 关键产物（临时路径；sha256 见 `measurements.md` §5）
| 产物 | 大小 | sha256 |
|---|---:|---|
| `ubuntu-base-24.04.5-base-amd64.tar.gz` | 30,028,293 B | `e77b6f10…0c86` |
| `deepseek-harness-sdk-runtime-linux-x64`（wheel 内 exe） | 187,043,008 B | `1bbf9f4e…8afc` |
| `runtime-x86_64.whl` | 101,623,730 B | `3f51e90f…44a6` |
| `libproot.so`（Termux proot，DT_NEEDED `libtalloc.so.2`→等长改为 `libtalloc.so`） | 313,816 B | `0c08f426…0d26` |
| `libprootloader.so`（Termux loader） | 18,368 B | `a836b056…8341` |
| `libtalloc.so` / `libandroid-shmem.so` | 33,056 B / 14,368 B | `55a7bca6…ff42` / `09292606…465f` |
| probe APK（debug，x86_64） | **54,491,042 B** | 见 `apk-badging-*.txt`（`targetSdkVersion` 35 / 36 各一份，`native-code: x86_64`） |

PRoot 机制要点（从 ELF 与 strings 确认）：Termux 的 `proot` 是带自定义 `loader`（`PROOT_LOADER`）的版本——`proot` 以动态 ELF 形式运行在 Android linker 上，实际 exec 自身 loader 来加载 rootfs 内 glibc 程序，因此 **rootfs 内文件无需可执行位**；这正好绕开 Android 10+ 的 app 私有目录 noexec（已在 probe 中作为对照验证，见 §4 `control.exec_from_filesdir`）。依赖：`libtalloc`、`libandroid-shmem`（`android-shmem` 用于 `shm` 模拟）。

---

## 4. 判据 × 实测结果

> 「Go 证据」= 通过实测拿到可复核数据；「部分验证」= 只验证了一部分；「待验证」= 未测。原始数据 `logs/report-targetSdk35.json`、`logs/report-targetSdk36.json`（另 `report-targetSdk35-run1.json` 为冷设备首启对照）。

| # | 判据 | 实测 | 判定 |
|---|---|---|---|
| a1 | **targetSdk 35** 下 PRoot 启动并运行 rootfs 命令（`/bin/echo`、`/bin/uname -a`） | `proot.echo` pass 64ms → `hello-from-proot`；`proot.uname` pass 98ms → `Linux localhost 6.6.66-android15-8-… x86_64 GNU/Linux`；验证点：`-0 -r rootfs -w /root -b /dev -b /proc -b /sys -b files/runtime:/opt/dsh`，可执行文件在 `nativeLibraryDir`（`/data/app/~~…/lib/x86_64/libproot.so`） | **Go 证据** |
| a2 | **targetSdk 36** 对照 | `proot.echo` pass 42ms、`proot.uname` pass 37ms（同一 probe 源码，`-PprobeTargetSdk=36` 重构建，`pm clear` 后干净首启） | **Go 证据** |
| a3 | 失败记录（seccomp/exec 限制） | 无 PRoot 失败；观察到 2 条环境限制：① app 私有 files 目录内脚本 `exec` 被拒（`control.exec_from_filesdir` 三次 `exec-blocked`）→ 证实必须走 `nativeLibraryDir`；② 首轮 `proot.echo fail`/`proot.uname fail` 的唯一原因是 rootfs 未解包（prepare.rootfs 路径名不匹配，修正后通过），非 seccomp | **Go 证据**（限制已澄清） |
| b1 | PRoot 内运行 runtime：`--version` | pass 637ms（SDK35 run1）/449ms（SDK35 run2）/223ms（SDK36）→ `0.3.0-rc.2`；**无系统 Node 依赖**（rootfs 内无 node；runtime 为单文件 exe） | **Go 证据** |
| b2 | `--profile sdk` NDJSON `initialize` 握手（独立 `DSH_HOME=/root/.dsh`，`DSH_TELEMETRY_MODE=DISABLED`） | 3 次×3 轮全部 pass；响应 `{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"deepseek-harness-sdk-runtime","version":"0.0.1"}}}`；`shutdown` 后 exit 0 | **Go 证据** |
| c | **Dart stdio 洁净度**（`Process` 起 `proot … runtime --profile sdk`） | 每次 `stdoutValidJsonLines=2`、**`stdoutInvalidLines=0`**、`stderrBytes=0`、exit 0；即 stdout 仅有 2 条合法 JSON-RPC（initialize 响应 + shutdown 响应），**PRoot/loader 未污染 stdout**；见 `measurements.md` §2 | **Go 证据** |
| d1 | 网络：PRoot 内访问 App 的 `127.0.0.1:1236` | pass 185ms（SDK35）/32ms（SDK36）：App 用 Dart `ServerSocket` 绑 1236，PRoot 内 `bash /dev/tcp/127.0.0.1/1236` 收 `PONG`，服务端收 `PING`；**前置：先 `am force-stop dev.example.legado_cross`**（它占着 1236，见 §5） | **Go 证据**（含规避） |
| d2 | PRoot 内 DNS + 外部 HTTPS | pass：`getent hosts example.com` → `198.18.1.81`（模拟器 DNS 重定向）；`/dev/tcp/1.1.1.1/443` `IP_TCP_OK` 126ms；`/dev/tcp/example.com/443` `DNS_TCP_OK` 146ms。rootfs 无 curl/wget/python3，用 bash `/dev/tcp` 测；**未做「不写 resolv.conf」对照，是否需改 resolv.conf 未严格验证** | **部分验证**（连通性 Go；resolv.conf 必要性待验证） |
| e | 生命周期：3 次 start→initialize→kill/exit；退出后无残留；冷启动计时 | handshake.1–3 各自独立 `Process`（shutdown + 8s SIGKILL 兜底），exit 0；`lifecycle.residual_ps` 三次 pass（无 proot/runtime 残留）；`am force-stop` 后 `ps -A | grep -E 'proot|deepseek'` → `NO_RESIDUAL`；冷启动：Activity `Displayed +3s200ms`（SDK36 clean），到首次响应 1.6s（热）/ 4.2–6.9s（冷设备），见 `measurements.md` §5 | **Go 证据** |
| f | 成本测量 | 见 `measurements.md` §5：rootfs tar 30.0MB→解包 81.2MB；runtime exe 187.0MB（wheel 101.6MB）；PRoot 依赖 379.6KB；probe APK 54.5MB（debug，非产品体积）；安装 3.3s；稳态 app 数据 ≈268MB（rootfs+runtime）+ 暂存 | **Go 证据** |
| g | ARM64 真机 | 无设备、未运行；仅记录 aarch64 制品存在（PRoot/rootfs/runtime wheel 均有 aarch64 版本） | **待验证** |
| h | 许可/分发 | 见 §6 | **合规阻塞（No-Go）** |

---

## 5. 新发现与坑（对后续实现有直接约束）

1. **app 私有目录 noexec 已实测确认**：`files/exec-ctl.sh` 直接 exec 被 OS 拒绝（`exec-blocked`）。→ PRoot/loader 只能经 `nativeLibraryDir`（`jniLibs` + `useLegacyPackaging=true`）启动；这与 dsh-Go 现状一致，且**不需要** `filesDir` 可执行。
2. **jniLibs 打包细节**：Termux `proot` 的 `DT_NEEDED` 是 `libtalloc.so.2`，而 jniLibs 内文件名必须是 `lib*.so`；解决方式是对 `libproot.so` 做**等长字节替换** `libtalloc.so.2\0` → `libtalloc.so\0\0\0`（1 处，不改变 ELF 结构），`RUNPATH`（`/data/data/com.termux/files/usr/lib`）由 `LD_LIBRARY_PATH=nativeLibDir` 覆盖。`libprootloader.so` 为 loader（无 INTERP 的 ELF，18KB），`PROOT_LOADER` 显式指定。
3. **App 读不到 `/data/local/tmp`**：SELinux `untrusted_app` → `shell_test_data_file` 被拒（logcat 有 `avc: denied { search } for name="tests"`）。资源不能放 `/data/local/tmp` 让 app 直接读；本 probe 用 `run-as <pkg> cp`（debug）注入，产品形态需 app 自己下载或 release/分发层解决。
4. **`/storage/emulated/0/Android/data/<pkg>/files` 在 Android 16 + targetSdk 35/36 上对 app 返回 EACCES**（`exists()` 即 `PathAccessException errno=13`；`run-as` 也 `ls` 被拒）；本机 AVD 上外部 files 目录不可用 → probe 报告只能写 app 私有 `files/`。正式 App 若要落外部目录需改用 `getExternalFilesDir()` 并复核（这次未验证该 API 是否可用）。
5. **端口 1236 被别的 debug 包占用**：`dev.example.legado_cross`（uid 10216）监听 `127.0.0.1:1236`（`/proc/net/tcp` → `0100007F:04D4` LISTEN），probe 首次 `net.loopback` 报 `Address already in use`；`am force-stop` 后释放。→ 产品/probe 同时在线时必须错开端口或先停对方。
6. **Ubuntu base rootfs 用 toybox `tar xzf` 解包**：退出码 1（仅 `usr/bin/perl5.38.2→perl`、`usr/bin/uncompress→gunzip` 两个 hardlink 失败，f2fs/toybox 限制），rootfs 可用（3414 文件）；`etc/os-release` 是相对 symlink。→ 解包判据应为「关键文件存在」而非只看 exit code。
7. **rootfs 无 curl/wget/python3**（只有 bash/getent/tar/gzip）→ 网络探测改用 bash `/dev/tcp` + `getent`；若产品内需要 HTTP 工具需另装/自带 busybox。
8. **构建环境坑**：`FLUTTER_STORAGE_BASE_URL` 指向国内镜像时 gradle 找不到 `io.flutter:flutter_embedding_debug`（镜像缺该 artifact），构建前需移除该 env；`adb push` 到 `/data/local/tmp` 丢执行位需 `chmod 755`。
9. **PRoot 不虚拟 `uname`**：rootfs 内 `uname -a` 显示宿主 Android 内核（`6.6.66-android15 … x86_64`），不是 Ubuntu 内核版本——与 7A/WSL 认知一致。

---

## 6. 分发合规性（与「技术可行性」分开写）

**结论：阻塞（No-Go）**——把 PRoot + Ubuntu rootfs 打包进 App 并随仓库分发，与仓库规则冲突。

- **PRoot（Termux 补丁版）**：**GPL-2.0**。作为链接进 App 的二进制/与 App 一起分发时，触发 GPL 的源码提供等义务（且 Termux 补丁版的对应源码需可获取）。
- **Ubuntu base rootfs**：含 **GPL 组件**（bash、coreutils、tar 等），并受 **Ubuntu 商标/发行版条款**约束；把它作为 App 载荷再分发需要逐项合规审查。
- **Termux app 本身**：**GPLv3**（若以任何形式捆绑/修改分发，同样触发）。
- **dsh runtime**：独立许可（`deepseek-harness-runtime-bin` 的 METADATA / THIRD_PARTY_NOTICES），本次未做法律级审计（7B 已记录）。
- 仓库规则：**不得提交/打包** PRoot 二进制、rootfs、dsh runtime、wheel（GPL / 体积 / 合规）——本任务已遵守（全部只在临时目录），也意味着「内置 PRoot」路线不能按现有规则把载荷放进仓库。

**若要做产品化，需要 owner/法务在以下路径中决策**（本报告不替其拍板）：
1. **引导路线（推荐）**：App 不内置 PRoot/rootfs；文档引导用户在**自装 Termux / proot-distro** 中运行 dsh runtime（或自行提供 rootfs），App 只做客户端/桥接。GPL 义务留在用户自装环节，仓库与安装包不含 GPL 载荷。
2. **运行时下载路线**：首次启动由用户确认后从上游下载 PRoot/rootfs（仓库不含载荷）；仍涉及 GPL 分发义务（下载源与许可声明）、Ubuntu 商标、体积/网络/失败率，需法务确认，且与 7B 的合规边界可能仍冲突。
3. **无 PRoot 方案**：不依赖 PRoot，改用其他进程/运行时交付形态（如 7A/7B 的 Windows 轨模式、或自研无 GPL 约束的 rootfs 方案）——需另行评估技术可行性。
4. **不做 Android 内置**：Android 端只做 UI/桥接，运行时不在端上跑。

---

## 7. 未验证项清单（后续若要推进需补测）

- **全部 ARM64 真机**：aarch64 PRoot/rootfs/runtime 组合、W^X / SELinux 真机策略、厂商 ROM（小米/华为/OPPO 等）差异、Android 14/15 及以下版本（本机仅 Android 16）。
- **release 构建**（R8/签名/无 debug 可执行行为差异；本次为 debug APK；`run-as` 注入只在 debug 可用，release 需 app 自备资源获取通道）。
- **「不写 resolv.conf」对照**（DNS 是否需要 rootfs 内 resolv.conf 未严格验证）；rootfs 内 HTTPS 实际 TLS 握手（只测了 TCP 443 连通 + `getent`，未用 TLS 客户端，因 rootfs 无 curl）。
- **runtime 的真实回合**（除 `--version` 与 `initialize`/`shutdown` 外未跑任何 LLM 请求/长会话/多轮/并发）。
- **常驻与后台生命周期**（前台服务、进程被杀、Doze/省电、退到后台、锁屏、旋转、多次冷启动内存/热）；本次只做「3 次一次性握手 + 无残留」。
- **App 外部目录 API**：`getExternalFilesDir()` 实际是否可用（本 probe 手算路径被 EACCES）。
- **模拟器 `userdebug` 宽松性**：AVD 为 userdebug/dev-keys，真机 SELinux/进程限制可能更严。
- **runtime 依赖的伴随文件 `-rg`（ripgrep）** 未推送/未使用；runtime 是否需要它未验证。

---

## 8. 建议（技术 + 合规分开）

- **技术（x86_64 模拟器）**：Go。PRoot + Termux loader + Ubuntu base rootfs + dsh runtime `--profile sdk` 在 Android 16 的 app 沙箱内可行；必要条件已验证：① 可执行文件必须经 `nativeLibraryDir`（jniLibs + `useLegacyPackaging=true`），不能放 app 私有 files；② 资源获取不能用 `/data/local/tmp` 或外部 `Android/data`（至少本机不可用），需 app 自取（下载）或 debug 期 `run-as`；③ PRoot 需 `LD_LIBRARY_PATH`/`PROOT_LOADER`/`PROOT_TMP_DIR` 环境与 4 个 `lib*.so`；④ 握手 stdout 洁净，可用换行 JSON-RPC 直连。
- **技术（ARM64 真机）**：待验证。建议下一步在真机用同一 probe（换 aarch64 jniLibs + arm64 rootfs + aarch64 runtime wheel）复测，再决定是否给 Android 技术 Go。
- **合规**：**阻塞**。不做「内置 PRoot/rootfs」的产品化。推荐先走「Termux/proot-distro 引导文档」路线（成本低、不触发 GPL 载荷分发），其余形态交 owner/法务决策。
- **对调度**：本 spike 不阻塞 Windows 轨；`apps/reader` 未改；7A/7B 的 runtime 协议与 Windows 证据可直接复用（NDJSON `--profile sdk` 行为一致）。

---

## 9. 证据索引

| 文件 | 内容 |
|---|---|
| `logs/report-targetSdk35.json` | SDK35 最终一次 probe 报告（13 pass + 1 exec-blocked） |
| `logs/report-targetSdk35-run1.json` | SDK35 冷设备首启报告（含首次 rootfs 解包、loopback 端口冲突现场） |
| `logs/report-targetSdk36.json` | SDK36 `pm clear` 后首启报告（12 pass + 1 pass-with-warnings + 1 exec-blocked） |
| `logs/logcat-targetSdk35.txt` / `logs/logcat-targetSdk36.txt` | 完整 logcat（含 `PROBE|` 行与 avc/ActivityTaskManager 记录） |
| `logs/apk-badging-targetSdk35.txt` / `...36.txt` | `aapt2 dump badging`（证明 `targetSdkVersion` 35 / 36、`native-code: x86_64`） |
| `logs/env.txt` | 日期、adb、设备 getprop、Flutter 版本 |
| `screenshots/probe-targetSdk35.png` / `...36.png` | probe 运行画面（结果 JSON 展示页） |
| `measurements.md` | 三份 run 的完整逐步计时、stdio 洁净度、网络、成本/体积、现场发现 |

## 10. 改动清单（都在允许范围内；无二进制/rootfs/runtime 入库；未 commit）

- 新增 `scripts/android-probe/`：`README.md`、`fetch-exec.sh`、`run-probe.ps1`、`app/`（Flutter probe 工程：`lib/main.dart`、`android/app/build.gradle.kts`（`-PprobeTargetSdk`/`-PprobeJniLibs`/`useLegacyPackaging`）、`AndroidManifest.xml`（INTERNET、cleartext）、其余 `flutter create` 模板文件）。
- 新增 `docs/evidence/wave-7/android-probe/`：`report.md`、`measurements.md`、`logs/*`、`screenshots/*`。
- **未触碰**：`apps/reader/**`、`pubspec*`、产品 gradle、`~/.dsh`。
- 临时资源（不入库、可清理）：`<USER_HOME>\AppData\Local\Temp\legado-wave7\android-probe\`、模拟器 `/data/local/tmp/probe/` 与 app 私有 `files/`。
