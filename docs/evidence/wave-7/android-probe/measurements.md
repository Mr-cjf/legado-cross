# Wave 7 / 7I — Android PRoot spike 测量数据

环境：emulator-5554 `sdk_gphone64_x86_64`（emu64xa，x86_64，Android 16 / API 36，`userdebug`，fingerprint `google/sdk_gphone64_x86_64/emu64xa:16/BE2A.250530.026.F3/13894323:userdebug/dev-keys`，安全补丁 2025-07-05，`ro.kernel.qemu=1`），AVD `legado_test`（1080x2400）。
Probe APK：`dev.legado.probe.legado_probe` v1，Flutter 3.50.1 / Dart 3.14.0，debug 构建，`--target-platform android-x64`，`compileSdk 36`，`minSdk 24`，`useLegacyPackaging=true`，jniLibs 含 PRoot 4 个 ELF。
原始数据：`logs/report-targetSdk35-run1.json`、`logs/report-targetSdk35.json`、`logs/report-targetSdk36.json`；`logs/logcat-targetSdk{35,36}.txt`；`logs/apk-badging-targetSdk{35,36}.txt`；`logs/env.txt`。

## 1) 三份 run 的逐步结果

| step | SDK35 run1（冷设备首启） | SDK35 run2 | SDK36（`pm clear` 后首启） |
|---|---|---|---|
| env.discover | pass 1004ms | pass 1207ms | pass 444ms |
| prepare.rootfs（解包） | **fail 1386ms**（tar exit 1，仅 2 个 hardlink 失败，rootfs 实际可用） | pass 4ms（已存在跳过） | pass-with-warnings 858ms（3414 files，tar exit 1） |
| prepare.runtime | pass 3ms（之前已复制） | pass 2ms（跳过） | pass 201ms（187MB `cp`） |
| prepare.misc | pass 83ms | pass 92ms | pass 73ms |
| proot.echo | **pass 62ms** → `hello-from-proot` | pass 64ms | **pass 42ms** → `hello-from-proot` |
| proot.uname | **pass 72ms** → `Linux localhost 6.6.66-android15-8-gd0c43a640eab-ab13812146 … x86_64 GNU/Linux` | pass 98ms | pass 37ms |
| control.exec_from_filesdir | exec-blocked 36ms | exec-blocked 33ms | exec-blocked 12ms |
| runtime.version | pass 637ms → `0.3.0-rc.2` | pass 449ms → `0.3.0-rc.2` | pass 223ms → `0.3.0-rc.2` |
| handshake.1 | pass 5897ms（msToResponse 5426） | pass 4995ms（4676） | pass 1701ms（**1616**） |
| handshake.2 | pass 7340ms（6939） | pass 4327ms（4223） | pass 1676ms（**1604**） |
| handshake.3 | pass 4779ms（4569） | pass 4467ms（4193） | pass 1678ms（**1558**） |
| net.loopback | fail 17ms（端口 1236 被别的包占用，见 §4） | **pass 185ms**（收 `PING`，回 `PONG`） | pass 32ms |
| net.egress_dns | pass 276ms | pass 352ms | pass 110ms |
| lifecycle.residual_ps | pass 84ms | pass 75ms | pass 31ms |

说明：`handshake.*` 的 step `ms` = 起进程到收完 shutdown/退出；`msToResponse` = 写入 `initialize` 到收到响应的字节；三次握手每次都是独立 `Process`（start→initialize→shutdown/SIGKILL→exit）。
SDK35 run1 的 `prepare.rootfs=fail` 与 `net.loopback=fail` 都是**判据/环境问题**（toybox tar 对 hardlink 返回 1；1236 被 `dev.example.legado_cross` 占用），不是 PRoot 失败；run2 已复测通过。

## 2) stdio 洁净度（handshake 每次）

| 字段 | SDK35 run1 | SDK35 run2 | SDK36 |
|---|---|---|---|
| stdoutValidJsonLines | 2（initialize 响应 + shutdown 响应） | 2 | 2 |
| stdoutInvalidLines | **0** | **0** | **0** |
| stderrBytes | 0 | 0 | 0 |
| exit | 0 | 0 | 0 |
| initResult | `{"serverInfo":{"name":"deepseek-harness-sdk-runtime","version":"0.0.1"}}` | 同 | 同 |

- Dart `Process` 直接起 `libproot.so … /opt/dsh/<runtime> --profile sdk`，**stdout 没有被 PRoot/loader 的日志污染**（0 条非 JSON 行，stderr 0 字节）。
- 正常握手时未见 PRoot 向 stdout 打印；如需彻底隔离，可在外层把 `PROOT_NO_SECCOMP=1`、`PROOT_TMP_DIR` 等设为 env（本 probe 已设 `PROOT_TMP_DIR`），或在 PRoot 前后加简单 forwarder（未实测，非必需）。

## 3) 网络

| 项 | SDK35 run2 | SDK36 | 细节 |
|---|---|---|---|
| loopback（App `ServerSocket 127.0.0.1:1236` ↔ PRoot 内 `bash /dev/tcp`） | pass 185ms | pass 32ms | 服务端收到 `PING\n`，PRoot 内 stdout 收到 `PONG\n`；同一网络命名空间、宿主 kernel 网络栈 |
| 外网 IP TCP | pass | pass | `bash /dev/tcp/1.1.1.1/443` → `IP_TCP_OK`（126ms） |
| DNS + 外网 TCP | pass | pass | `getent hosts example.com` → `198.18.1.81 example.com`（本模拟器 DNS 被代理/重定向到 198.18.x）；`/dev/tcp/example.com/443` → `DNS_TCP_OK` |
| resolv.conf | 已写 `rootfs/etc/resolv.conf`（8.8.8.8 / 1.1.1.1） | 同 | 未做「不写 resolv.conf」的对照，故**「是否需要改 resolv.conf」未严格验证**（rootfs 自带 resolv.conf 是否存在未查） |

rootfs 内无 curl/wget/python3（`prepare.misc` 输出：`/usr/bin/bash`、`/usr/bin/getent`、`/usr/bin/tar`、`/usr/bin/gzip`，`no-curl no-wget no-python3`），所以网络探测用 bash `/dev/tcp` + `getent`。

## 4) 现场发现（环境层面）

- **app 私有目录 noexec**：`control.exec_from_filesdir` 三次均 `exec-blocked`（`files/exec-ctl.sh` 直接 `exec` 被 OS 拒绝）。→ PRoot 必须放 `nativeLibraryDir`（jniLibs + `useLegacyPackaging=true`），与 dsh-Go 现有做法一致。
- **App 读不到 `/data/local/tmp`**：SELinux `untrusted_app` → `shell_test_data_file` 被拒（logcat `avc: denied { search } for name="tests" … scontext=u:r:untrusted_app … tcontext=u:object_r:shell_test_data_file`）。资源注入只能走 `run-as`（debug）或 app 自下载。
- **`/storage/emulated/0/Android/data/<pkg>/files` 对 app 返回 EACCES**（`PathAccessException … errno = 13`，`exists()` 即失败），targetSdk 35 与 36 均如此；`run-as` 也 `ls` 被拒。→ probe 报告改写到 app 私有 `files/`。
- **端口 1236 被 `dev.example.legado_cross`（uid 10216）占用**（`/proc/net/tcp` 显示 `0100007F:04D4` 处于 LISTEN，属另一个 debug 包）；`am force-stop` 后释放，probe 才能 bind 1236。→ loopback 判据成立，但产品/probe 并行时必须错开端口或先停对方。
- rootfs 解包（toybox `tar xzf`，30MB tar、3414 files）约 0.86–1.4s，`usr/bin/perl5.38.2→perl`、`usr/bin/uncompress→gunzip` 两个 hardlink 失败（Permission denied，f2fs/toybox 限制），rootfs 可用（`bin/echo`、`etc/os-release` 就位；os-release 是相对 symlink → `../usr/lib/os-release`）。
- 模拟器 AVD 为 **userdebug** 且 `ro.kernel.qemu=1`，SELinux 为 enforcing（avc denied 证明）；真机策略/厂商差异**待验证**。

## 5) 成本 / 体积

| 项 | 字节 | 说明 / sha256 |
|---|---:|---|
| Ubuntu base rootfs tar.gz | 30,028,293 | `e77b6f10c2590cef872b33ee9f635a0e3fd1f57fb074c0e52b5c7f56147a0c86`；解包后 `files/rootfs` = **81,240,515 B**（3414 文件） |
| dsh runtime wheel（linux x86_64） | 101,623,730 | `3f51e90feff92d57b19ddc9a4efbd353c03fef077c4541cc7a6f51ae2c9d44a6` |
| runtime exe（wheel 内） | 187,043,008 | `1bbf9f4e00f6abe8a5de820f6c8490bc334fff5ab5f923dd77e9670dd7a08afc` |
| runtime ripgrep 伴随（wheel 内） | 5,728,032 | `193906679498de4d939345b937fa24e0e69a03c244bd70c859f5e41232713f21`（未推送/未使用） |
| PRoot deb (proot 5.1.107.105) | 128,880 | `34ffe5451db21351365202c4932b0713d668628c34aad4a04046fe2dacc9e388` |
| libtalloc deb (2.6.0) | 34,944 | `55769ac31bb6ff4ac4ef3df9e12d4d78a48ac788047d3b45581bdcf577c93fff` |
| libandroid-shmem deb (0.7) | 7,388 | `ffa9e4c87467b158b148d0ff92dda796aa038276c2075af3269cdcdb06f25797` |
| jniLibs 合计（libproot 313,816 + libprootloader 18,368 + libtalloc 33,056 + libandroid-shmem 14,368） | 379,608 | 打包进 APK |
| **probe APK（debug，x86_64）** | **54,491,042** | 其中 `libflutter.so` 38,893,888、`classes.dex` 7,329,416、我们的 4 个 so 379,608；**不是产品体积**（debug 引擎 + 未裁剪） |
| app 运行期占用（files/incoming 暂存可删 + rootfs + runtime） | ~217 MB（incoming 217,075,397）+ 81.2 MB + 187.0 MB（rootfs/runtime 是副本；实际稳态 = 81.2 MB + 187.0 MB ≈ 268 MB，另加 rootfs 使用写膨胀） | 见 §1 的 `du -sb` |
| `adb install -r` 耗时 | 3,322 ms（54 MB APK，已安装过的重装） | 首次安装约 3–5s（未单独计时） |
| App 冷启动（Activity `Displayed`） | `+3s200ms`（SDK36 clean run） | logcat `ActivityTaskManager: Displayed … +3s200ms` |
| 冷启动到 prepare 完成 | SDK36：am start 一次 → PROBE start 17:20:47.390 → 首次握手收到响应 1.6s（热缓存） | SDK35 首启（冷设备）msToResponse 5.4–6.9s；SDK35 run2 4.2–4.7s |
| 握手耗时（msToResponse） | SDK35 run1: 5426 / 6939 / 4569；SDK35 run2: 4676 / 4223 / 4193；SDK36: 1616 / 1604 / 1558 | 单次 initialize 响应；含进程启动 + PRoot 加载 + runtime 启动。**差异主要来自设备/缓存冷热，不是 targetSdk 差异**（SDK35 run2 与 SDK36 都已是热缓存；SDK35 run2 在 SDK36 之前，无法排除时间顺序影响） |
| App 进程退出后残留 | 无（`lifecycle.residual_ps` 三次 pass；`am force-stop` 后 `ps -A | grep -E 'proot|deepseek'` → `NO_RESIDUAL`） | `ps -A -o PID,PPID,NAME` 仅见 app 自身与 `ps` |
