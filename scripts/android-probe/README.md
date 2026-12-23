# android-probe — Android PRoot 可行性 spike（Wave 7 / 任务 7I）

**仅技术探测，不产品化。** 用一个独立的最小 Flutter App，在 Android 16 (SDK 36) x86_64 模拟器上实测：
PRoot 在 App 沙箱内启动 rootfs 命令、在 PRoot 内运行 dsh runtime（`--profile sdk` NDJSON 握手）、Dart `Process` stdio 洁净度、
loopback / DNS / 外网、生命周期残留、以及 targetSdk 35 / 36 的行为差异。

结论与实测数据见 [`docs/evidence/wave-7/android-probe/report.md`](../../docs/evidence/wave-7/android-probe/report.md)。

> **合规（先读）**：PRoot（Termux 补丁版）为 GPL-2.0，Ubuntu base rootfs 含 GPL 组件与商标要求，dsh runtime 有独立许可。
> **这些执行资源绝不入库**：本目录只放脚本、说明、源码；二进制/rootfs/wheel 一律下载到临时目录
> （WSL 或 `<USER_HOME>\AppData\Local\Temp\legado-wave7\android-probe\`，或设备 `/data/local/tmp`）。
> 产品化分发是否可行属合规问题，见报告「分发合规性」一节（结论：阻塞，需 owner/法务决策）。
> 注：本文 `<USER_HOME>` 表示已脱敏的本机用户目录前缀。

## 目录

```
scripts/android-probe/
  fetch-exec.sh        # 下载 + 校验 + 组装 jniLibs（临时目录；不含二进制）
  run-probe.ps1        # 安装 APK、注入资源、启动、回收报告/日志/截图
  app/                 # Flutter probe 工程（仅源码；build/ 已 gitignore）
    lib/main.dart      # 全部探测步骤（ProbeRunner）
    android/app/build.gradle.kts   # probe 专用开关：-PprobeTargetSdk / -PprobeJniLibs / useLegacyPackaging
    android/app/src/main/AndroidManifest.xml  # +INTERNET, +usesCleartextTraffic
```

## 前置条件

- Windows：Flutter 3.50.1（`<USER_HOME>\sdk\flutter-3.50.1\bin\flutter.bat`）、Android SDK（platform-tools adb、build-tools 36.0.0）。
- WSL Ubuntu-24.04（或任意带 `curl/dpkg-deb/python3` 的 Linux）：跑 `fetch-exec.sh`。
- 一台已启动的 x86_64 模拟器（本 spike 用 `emulator-5554`，Android 16 / API 36，AVD `legado_test`）。
  **ARM64 真机未验证**（无设备）→ 报告中 ARM64 一律「待验证」。

## 步骤

### 1) 抓取执行资源（临时目录，不入库）

```bash
wsl -d Ubuntu-24.04 -- bash scripts/android-probe/fetch-exec.sh
# 默认输出到 Windows 用户临时目录（WSL：/mnt/c/Users/<Windows 用户名>/AppData/Local/Temp/legado-wave7/android-probe；否则 ${TMPDIR:-/tmp}/legado-wave7/android-probe）
# 产物：jniLibs/x86_64/{libproot.so,libprootloader.so,libtalloc.so,libandroid-shmem.so}
#       wheelsrc/.../deepseek-harness-sdk-runtime-linux-x64(+ -rg)
#       ubuntu-base-24.04.5-base-amd64.tar.gz
```

脚本会校验固定版本的 SHA-256；PRoot 来自 Termux 官方仓库 `packages.termux.dev`（`proot 5.1.107.105` + `libtalloc 2.6.0` + `libandroid-shmem 0.7`，x86_64/android 预编译）。
`libproot.so` 对 DT_NEEDED 做了一次等长字节替换 `libtalloc.so.2` → `libtalloc.so`（jniLibs 内文件名必须是 `lib*.so`）。

### 2) 把 rootfs / runtime 推到设备暂存区

```powershell
adb push <OUT>\ubuntu-base-24.04.5-base-amd64.tar.gz /data/local/tmp/probe/rootfs.tar.gz
adb push <OUT>\wheelsrc\deepseek_harness_runtime\runtime\deepseek-harness-sdk-runtime-linux-x64 /data/local/tmp/probe/opt/dsh/
```

### 3) 构建 probe APK（targetSdk 35 / 36 各一份）

```powershell
cd scripts\android-probe\app
$env:ANDROID_HOME = "$env:USERPROFILE\scoop\apps\android-clt\current"
# 注意：若环境里设了 FLUTTER_STORAGE_BASE_URL（国内镜像），需先移除，否则 gradle 可能找不到 flutter_embedding_debug
Remove-Item Env:FLUTTER_STORAGE_BASE_URL -ErrorAction SilentlyContinue
flutter build apk --debug --target-platform android-x64 `
  -PprobeTargetSdk=35 `
  -PprobeJniLibs="$env:LOCALAPPDATA/Temp/legado-wave7/android-probe/jniLibs"
```

- `targetSdk` 由 `-PprobeTargetSdk` 固定（**仅 probe 构建**，与正式 App 的 targetSdk 配置无关）。
- `jniLibs` 从 `-PprobeJniLibs` 指向的临时目录取（`useLegacyPackaging = true` 才会把 `.so` 解压到 `nativeLibraryDir` 并给可执行权限）。
- 构建后可用 `aapt2 dump badging <apk>` 复核 `targetSdkVersion`。

### 4) 运行并回收证据

```powershell
pwsh -File scripts\android-probe\run-probe.ps1 -Sdk 35
pwsh -File scripts\android-probe\run-probe.ps1 -Sdk 36 -Clean   # pm clear 后干净首启
```

脚本做的事：`adb install -r -t` → `am force-stop`（`-Clean` 时 `pm clear`）→ 用 `run-as <pkg> cp` 把暂存区的 rootfs/runtime 放进 app 私有 `files/incoming/`
（app 沙箱读不到 `/data/local/tmp`；`Android/data/<pkg>/files` 在本机 Android 16 上对 app 返回 EACCES）→ `am start` →
轮询 `run-as cat files/probe-report.json` → 落盘 `docs/evidence/wave-7/android-probe/logs/` 与 `screenshots/`。

## probe 步骤（`lib/main.dart` 的 14 个 step）

| step | 验证点 |
|---|---|
| `env.discover` | 从 `/proc/self/maps` 找 `libflutter.so` 目录得 `nativeLibraryDir`；`/proc/self/cmdline` 得包名；读 getprop 设备信息 |
| `prepare.rootfs` | 用 `/system/bin/tar xzf` 把 rootfs 解到 `files/rootfs`（toybox tar 对 2 个 hardlink 报错但 rootfs 可用 → `pass-with-warnings`） |
| `prepare.runtime` | 把 runtime exe `cp` 到 `files/runtime/` 并 `chmod 755` |
| `prepare.misc` | 建 `proot-tmp`、写 `rootfs/etc/resolv.conf`、探测 rootfs 内可用工具（bash/getent/tar/gzip；无 curl/wget/python3） |
| `proot.echo` / `proot.uname` | `libproot.so -0 -r rootfs -w /root -b /dev -b /proc -b /sys -b files/runtime:/opt/dsh /bin/echo`、`/bin/uname -a` |
| `control.exec_from_filesdir` | 对照：app 私有 files 目录内脚本 `exec` 被拒（Android 10+ noexec）→ `exec-blocked` |
| `runtime.version` | PRoot 内 `/opt/dsh/<runtime> --version` |
| `handshake.1..3` | Dart `Process` 起 `proot … runtime --profile sdk`，stdin 写 `initialize`（独立 `DSH_HOME=/root/.dsh`、`DSH_TELEMETRY_MODE=DISABLED`），统计 stdout 合法/非法行、stderr 字节、`msToResponse`；`shutdown` 后退出码 |
| `net.loopback` | App 用 Dart `ServerSocket` 绑 `127.0.0.1:1236`；PRoot 内 `bash /dev/tcp` 连入收发 `PING/PONG` |
| `net.egress_dns` | PRoot 内 `bash /dev/tcp/1.1.1.1/443`、`example.com:443` + `getent hosts example.com` |
| `lifecycle.residual_ps` | 握手全部结束后 `ps -A -o PID,PPID,NAME` 查 proot/runtime 残留 |

## 已知坑 / 注意

- `adb push` 丢执行位：放 `/data/local/tmp` 后需 `chmod 755`（走 `jniLibs`/`run-as cp` 则无此问题，install 后 `nativeLibraryDir` 的 `.so` 天然可执行）。
- App 读不到 `/data/local/tmp`（SELinux `untrusted_app` → `shell_test_data_file` 被拒），需 `run-as` 注入或让 app 自己下载。
- `/storage/emulated/0/Android/data/<pkg>/files` 在本机 Android 16 + targetSdk35/36 下 app 侧 `exists()` 报 EACCES → probe 报告只写 `files/`（日志有 `write external report failed`）。
- 端口 `1236` 会被本机另一个 debug 包（`dev.example.legado_cross`）占用 → 跑 `net.loopback` 前需 `adb shell am force-stop dev.example.legado_cross`。
- `FLUTTER_STORAGE_BASE_URL` 指向镜像时 gradle 可能找不到 `flutter_embedding_debug`（镜像缺该 artifact）→ 构建前移除该环境变量。
- probe 报告 `runAt` 为设备本地时间；耗时以 step 的 `ms` / `msToResponse` 为准。
