# Android 单 APK（内嵌 dsh）release 构建与校验记录

- 时间：2026-12-24 01:12–01:16（本机 Windows，仓库根）
- 范围：使用标准入口 `scripts/build.ps1 -Platform android -Mode release` 构建正式入口 `lib/main.dart` 的 release APK，并完成产物校验、复制保存与证据记录。
- 边界：未执行 `adb`/安装/启动设备，未访问真实用户数据、模型或密钥，未修改源码或其他文档，未 `git commit`，未 `clean`，未删除/改写其他任务产物（`app-debug.apk`、根目录既有 zip 均保持原样）。
- 结论：**构建成功，校验通过**（`check_apk.py` 退出码 0，FAIL=0；6 条 WARN 为 AGP strip 预期行为）；产物为 release 构建、默认 `main.dart` 入口、仅 debug 签名回退，仅用于本机安装测试，不可用于商店上架。

## 1. 前置核对

| 项 | 结果 |
| --- | --- |
| 锁定资产 `apps/reader/assets/dsh/android-dsh-lock.json` | 63613 B，SHA-256 `806d6579bc9f70097a608590719ee9327e8ce9e39513ebd58b341f7837158de1`（与正式锁一致） |
| 入口 | 默认 `lib/main.dart`（构建命令未传 `--target`，未使用 `test_driver`） |
| 环境 | `JAVA_HOME=C:\Program Files\BellSoft\LibericaJDK-17`；`FLUTTER_STORAGE_BASE_URL=https://storage.googleapis.com`（命令进程内覆盖，避开 tuna 镜像 `io.flutter` maven 404）；Flutter 3.50.1；Python 3.12；Android build-tools 36.0.0 |
| 签名材料 | `apps/reader/android/key.properties` 不存在 → `build.gradle.kts` 按既有逻辑回退 `signingConfigs.getByName("debug")` |
| 并发 | 另有任务在跑 Windows release 构建与 `flutter test`；未删 Flutter/Gradle 锁文件、未 `clean`，正常等待启动锁后运行 |

## 2. 构建命令与输出

```powershell
# 在仓库根执行
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.googleapis.com'
$env:JAVA_HOME = 'C:\Program Files\BellSoft\LibericaJDK-17'
pwsh -NoProfile -File scripts/build.ps1 -Platform android -Mode release
```

关键输出（完整日志：`build/android-release-build.log`，已被 `.gitignore` 忽略）：

```text
START 2026-12-24T01:12:26.0393071+08:00 FLUTTER_STORAGE_BASE_URL=https://storage.googleapis.com JAVA_HOME=C:\Program Files\BellSoft\LibericaJDK-17
提示: Android 内嵌 Node CLI 需要 NDK 28.2.13676358；未设置 ANDROID_NDK_HOME 时脚本会按 ANDROID_HOME/ndk 或 local.properties 查找，缺失时由 Gradle 自动安装。
提示: nodejs-mobile 缓存目录: %LOCALAPPDATA%\legado-cross\nodejs-mobile（可用 LEGADO_NODEJS_MOBILE_CACHE 覆盖，可预构建复用）
> flutter build apk --release
Flutter assets will be downloaded from https://storage.googleapis.com. Make sure you trust this source!
Running Gradle task 'assembleRelease'...
Font asset "CupertinoIcons.ttf" was tree-shaken, reducing it from 257628 to 844 bytes (99.7% reduction).
Font asset "MaterialIcons-Regular.otf" was tree-shaken, reducing it from 1645184 to 10388 bytes (99.4% reduction).
Running Gradle task 'assembleRelease'...                          124.9s
√ Built build\app\outputs\flutter-apk\app-release.apk (94.9MB)
输出目录: build/app/outputs/flutter-apk/
EXIT=0 ELAPSED=136.5s END 2026-12-24T01:14:42.5446014+08:00
```

- 退出码 0，耗时 136.5 s（Gradle `assembleRelease` 124.9 s），无编译错误。
- 构建前 `flutter-apk/` 下旧 `app-release.apk`（66391883 B，无锁资产/无内嵌 Node，属旧无效产物）被本次构建覆盖；`app-debug.apk`（194704090 B，2026/12/23 14:36:39）未被触碰。

## 3. 产物与保存

| 项 | 值 |
| --- | --- |
| 构建产物 | `apps/reader/build/app/outputs/flutter-apk/app-release.apk` |
| 交付副本 | `build/legado-cross-android.apk`（仓库根 `build/`，gitignored） |
| 体积 | 99510823 字节（约 94.9 MB）；APK 内未压缩总量 264384215 字节，共 86 个条目 |
| SHA-256 | `0af4fc60debd2567ae088ea2958c3256ec27601773b4b0903a8fc2bcf6fabf2c`（源产物与副本一致） |
| 修改时间 | 2026-12-24 01:14:40（+08:00） |

根 `build/` 既有未知文件安全保留、未改动：
- `legado-dsh-mobile.zip`：46962 B，SHA-256 `d33c4829640dbb6647839d0b4443e81b6f40be750fc5022f96e97e6fc44af096`（构建前已存在）
- `legado-cross-windows-x64.zip`：14509135 B（并发 Windows release 任务产物，未触碰）
- 本次新增的校验日志：`android-release-build.log`、`android-release-check.log`、`android-release-apksigner.log`、`android-release-badging.log`、`android-release-inspect.log`

## 4. `check_apk.py` 校验

```powershell
python scripts/dsh/android_node/check_apk.py apps/reader/build/app/outputs/flutter-apk/app-release.apk
```

结果：**退出码 0；`通过，FAIL=0, WARN=6`**（完整日志：`build/android-release-check.log`）。

- 内嵌 Node manifest 字段全部 OK：`release=v24.24.0-0`、`zip=nodejs-mobile-android-24.24.0-0.zip`、`zipSha256=8d563b4b51c3308a5ae97553294c890725b0bd71d7a2d24a2ba77d74115dbbc7`、`libcxx=Android NDK sysroot libc++_shared.so`、`ndkVersion=28.2.13676358`、`abis=["arm64-v8a","x86_64","armeabi-v7a"]`、许可证 3 项齐全；`assets/embedded_node/manifest.json` 1881 B，SHA-256 `3e41e2506718349b042fb3c51c100a775b878131fbffb1d3443cbcd4c9742879`。
- 3 个 ABI 的 `liblegado_node.so` 与 manifest 完全一致（arm64-v8a 5904 B `d9272a6e…ec2c`；x86_64 5520 B `3f0008c1…7499`；armeabi-v7a 5152 B `d74cc6d9…b1be`），均为合法 ELF 且无 `SHT_SYMTAB`。
- `libnode.so` / `libc++_shared.so` 3 个 ABI 均报 WARN：APK 内体积小于 manifest（`libnode.so` arm64 65877112 B、x86_64 68269328 B、armeabi-v7a 58867280 B；`libc++_shared.so` 1253544 / 1229808 / 850380 B），原因是 AGP 打包时 strip 掉了 `SHT_SYMTAB`，脚本判定为 strip 导致、非校验失败。
- 许可证资产 `nodejs-mobile-LICENSE.txt` 与仓库字节一致（158804 B，`abe45692…2f17`）；NDK NOTICE 2 项非空。
- 禁止随包内容检查 OK：扫描 86 个条目，未发现 DSH JS/`node_modules`/`@deepseek-ai`/PRoot/Termux/rootfs/Linux runtime/wheel/伴侣脚本等。
- DSH 锁资产 schema/版本/SRI/官方 npm/产品约束检查 OK（`nodeVersion=24.24.0`、`baseline=0.3.0-rc.3`、`packages=83`）。

## 5. APK 内锁资产哈希核验

| 项 | 值 |
| --- | --- |
| APK 内路径 | `assets/flutter_assets/assets/dsh/android-dsh-lock.json` |
| 大小 | 63613 B |
| SHA-256 | `806d6579bc9f70097a608590719ee9327e8ce9e39513ebd58b341f7837158de1` |
| 与正式锁比对 | 与仓库 `apps/reader/assets/dsh/android-dsh-lock.json` 逐字节一致（`lock_matches_source=True`） |

APK 内 `assets/dsh/` 仅含 `android-dsh-lock.json` 与 `runtime-manifest.json` 两项。

## 6. 签名校验（apksigner）

```powershell
& "$ANDROID_HOME\build-tools\36.0.0\apksigner.bat" verify --verbose --print-certs apps\reader\build\app\outputs\flutter-apk\app-release.apk
```

```text
Verifies
Verified using v1 scheme (JAR signing): false
Verified using v2 scheme (APK Signature Scheme v2): true
Verified using v3 scheme (APK Signature Scheme v3): false
Verified using v3.1 scheme (APK Signature Scheme v3.1): false
Verified using v4 scheme (APK Signature Scheme v4): false
Number of signers: 1
Signer #1 certificate DN: C=US, O=Android, CN=Android Debug
Signer #1 certificate SHA-256 digest: b93f6fbe5181e133e1bc8e0b7fa31be71691c69e0e440096c11b97931fb826d1
Signer #1 certificate SHA-1 digest: 9d52668e8f769f4e834bb6ad4f10630943f96db9
Signer #1 certificate MD5 digest: 96b28b65c9a0c9f84618d5afabc3bb44
Signer #1 key algorithm: RSA
Signer #1 key size (bits): 2048
Signer #1 public key SHA-256 digest: 7b61e99652754813176cd32359d85fb78da7446fbe38a743aa975e3d84d7ece5
APKSIGNER_EXIT=0
```

- 结论：**签名有效，但为 debug 密钥回退签名**（证书 DN `CN=Android Debug`），不是正式发布签名。

## 7. 包信息（aapt2 dump badging / xmltree）

```text
package: name='dev.example.legado_cross' versionCode='1' versionName='1.0.0' platformBuildVersionName='16' platformBuildVersionCode='36' compileSdkVersion='36' compileSdkVersionCodename='16'
minSdkVersion:'24'
targetSdkVersion:'36'
application-label:'legado_cross'
launchable-activity: name='dev.example.legado_cross.MainActivity'  label='' icon=''
native-code: 'arm64-v8a' 'armeabi-v7a' 'x86_64'
uses-permission: name='android.permission.INTERNET'
uses-permission: name='dev.example.legado_cross.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'
```

- Manifest：`package="dev.example.legado_cross"`、`minSdkVersion=24`、`targetSdkVersion=36`、`extractNativeLibs=true`；**无 `debuggable=true`**（release 包）；启动 Activity 为 `dev.example.legado_cross.MainActivity`。
- ABI 3 个：`arm64-v8a`、`armeabi-v7a`、`x86_64`（每个 ABI 均含 `libapp.so`、`libflutter.so`、`libdartjni.so`、`liblegado_node.so`、`libnode.so`、`libc++_shared.so`）。

## 8. 入口与“不含测试入口”核验

- 构建日志明确执行 `flutter build apk --release`，未带 `--target`，使用默认入口 `lib/main.dart`。
- APK 内 3 个 ABI 的 `libapp.so` 均含 `package:legado_cross/main.dart` 与 `assets/dsh/android-dsh-lock.json` 字符串；均不含 `ANDROID_DSH_SMOKE`、`test_driver`、`android_dsh_smoke`、`integration_test`、`flutter_driver`。
- APK 内条目名（86 个）不含 `test`、`smoke`、`driver`、`integration` 关键字；`classes.dex` 不含 `ANDROID_DSH_SMOKE`、`android_dsh_smoke`、`flutter_driver`、`integration_test`。
- `assets/flutter_assets/` 仅正常运行时资源（11 个条目），无测试入口资源。

## 9. 签名与上架局限

1. **debug 签名回退**：缺少 `key.properties`，release 使用 Android Debug 证书（`CN=Android Debug`），只能本机安装测试，不可对外分发/上架；正式发布需配置发布密钥与 keystore 后重新构建。
2. **签名方案**：仅 APK Signature Scheme v2（v1/v3/v3.1/v4 均 false），取决于 debug 签名与 AGP 默认配置；正式发布建议使用正式签名并复核方案。
3. **占位标识**：`applicationId=dev.example.legado_cross`、label `legado_cross`、`versionCode=1` / `versionName=1.0.0` 仍为占位/开发值，未替换真实组织标识与版本号。
4. **未做设备验证**：本次未安装/启动真机或模拟器，首次下载校验、更新/回退与真实模型对话等端到端行为尚未由本证据覆盖；按 AGENTS.md 不构成官方 Android 支持。
5. **体积**：APK 约 94.9 MB，主要来自 3 个 ABI 的 `libnode.so`（arm64 约 62.8 MB、x86_64 约 65.1 MB、armeabi-v7a 约 56.1 MB 未压缩）；上架分发前可评估 ABI 拆分/裁剪。
6. **targetSdk 36**：compileSdk/targetSdk 均为 36，需按目标商店与设备兼容性要求复核。

## 10. 复现与边界

- 复现：在仓库根用上述环境变量运行 `pwsh -NoProfile -File scripts/build.ps1 -Platform android -Mode release`，随后执行第 4、6 节命令与第 5、8 节核验。
- 本次仅新增本证据文件与上述构建产物/日志；未改源码、未改其它文档、未提交、未清理、未使用 `adb`。
- 后续 UI 测试应只使用 `build/legado-cross-android.apk`（与 `apps/reader/build/app/outputs/flutter-apk/app-release.apk` 同哈希）。

## 11. 第二轮重建（v2：dsh metadata 修正后）

- 时间：2026-12-24 01:24–01:30（本机 Windows，仓库根）。
- 触发：`apps/reader/lib/services/agent_host/android_dsh_catalog.dart` 修正 dsh metadata 获取行为（文件 mtime 2026-12-24 01:18:47），按原标准步骤重建正式 `lib/main.dart` 入口 release APK，替换 `build/legado-cross-android.apk`。第 1–10 节（第一版 `0af4fc60…`）保留为历史记录，本节为当前交付版。
- 边界：未执行 `adb`/安装/启动设备，未访问真实用户数据、模型或密钥，未修改源码或其他文档（仅本文件追加本节），未 `git commit`，未 `clean`，未改动 `app-debug.apk`、根目录其它 zip 与 `build/SHA256SUMS.txt`。

### 11.1 代码现状核对

| 项 | 值 |
| --- | --- |
| 生产 metadata 获取 `_fetch`（`android_dsh_catalog.dart:387-437`） | 第 395 行 `request.persistentConnection = true;`（保持 HTTP/1.1 持久连接，不发送 `Connection: close`）；`followRedirects=false`、`maxRedirects=0`；连接仍由本次请求独占，完整读体或异常后由调用方 `client.close(force: true)` |
| `android_dsh_catalog.dart` | 47626 B，mtime 2026-12-24 01:18:47，SHA-256 `6429f2352c8704498a7816029975e427354a7edfb2fd60d1d71ea1deee7eb66f` |
| `android_npm_archive.dart`（现状，本轮未修改） | 47183 B，mtime 2026-12-24 00:45:46.459，SHA-256 `f6eb48ae6eb81d670c1cadde57f9c22c7262066e241989bcbd3646148211099f`；实现 npm tarball 下载/校验/解包：默认上限下载 128 MiB、解包 256 MiB、20000 文件、单文件 64 MiB，仅官方 `registry.npmjs.org`，SHA-512 SRI 校验，重试仅针对主包 `@deepseek-ai/dsh` |
| 入口 | 默认 `lib/main.dart`（未传 `--target`，未使用 `test_driver`），SHA-256 `c7b59949bef5c4907f3dfbe0bde83befa58c8bac1193f90020b7df5e9e787e9e` |
| 正式锁 | `apps/reader/assets/dsh/android-dsh-lock.json` 63613 B，SHA-256 `806d6579bc9f70097a608590719ee9327e8ce9e39513ebd58b341f7837158de1`（未变） |
| 环境 | `JAVA_HOME=C:\Program Files\BellSoft\LibericaJDK-17`；`FLUTTER_STORAGE_BASE_URL=https://storage.googleapis.com`；未使用 tuna 镜像 |

### 11.2 构建前后源码快照

- 范围：`apps/reader/lib`、`apps/reader/assets`、`apps/reader/android/app/src/main` 递归全部文件，加 `apps/reader/pubspec.yaml`、`apps/reader/pubspec.lock`，共 144 个文件；逐文件记录 `路径|大小|SHA-256`（`build/android-release-snapshot-before.txt`、`build/android-release-snapshot-after.txt`，均 gitignored）。
- 整树摘要（按排序清单 `path|size|sha256` 以 `\n` 连接后 SHA-256）：构建前 `b041174e83f0bb67aba5c22546127c95448931d68120add35fbe37fd86cabca2`，构建后 `b041174e83f0bb67aba5c22546127c95448931d68120add35fbe37fd86cabca2`；`Compare-Object` 无差异（**SNAPSHOT_IDENTICAL=YES**），构建期间无并发源码变化，无需增量重跑，本轮 APK 对应上述最终源码。
- 其它关键哈希：`AndroidManifest.xml` `4f7eee95ddaf8ae5528e8bec1fc34cbc6d395edddbf68aece7774ae7fee5fd39`；`pubspec.yaml` `236f11542dfc9bb6d391252ce5c2a42025cebecd6dcba9355af68e454fc6a3b4`；`pubspec.lock` `1ab52931249cb39e8bfbd734383dc6c9df4068b5489aa0bc50473a5a223233cb`。
- 并发：构建前存在 `flutter test`（PID 54220，00:42:37 启动）与另一任务的 debug 构建（PID 41536，`build apk --debug`，01:24:09 启动）。未删锁、未干预，正常等待 Flutter 启动锁；debug 构建于 01:25:02 更新 `app-debug.apk`（167131858 B，属其他任务，未触碰），随后其进程结束。

### 11.3 构建命令与输出（v2）

```powershell
# 在仓库根执行
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.googleapis.com'
$env:JAVA_HOME = 'C:\Program Files\BellSoft\LibericaJDK-17'
pwsh -NoProfile -File scripts/build.ps1 -Platform android -Mode release *> build\android-release-build-v2.log
```

关键输出（完整日志：`build/android-release-build-v2.log`，gitignored）：

```text
> flutter build apk --release
Flutter assets will be downloaded from https://storage.googleapis.com. Make sure you trust this source!
Running Gradle task 'assembleRelease'...
Font asset "CupertinoIcons.ttf" was tree-shaken, reducing it from 257628 to 844 bytes (99.7% reduction).
Font asset "MaterialIcons-Regular.otf" was tree-shaken, reducing it from 1645184 to 10388 bytes (99.4% reduction).
Running Gradle task 'assembleRelease'...                          103.3s
√ Built build\app\outputs\flutter-apk\app-release.apk (94.9MB)
BUILD_EXIT=0 elapsed=110s finished=2026-12-24 01:27:08
```

- 退出码 0，耗时 110 s（Gradle `assembleRelease` 103.3 s），无编译错误、无锁占用失败。

### 11.4 产物与原子替换

| 项 | 第一版（历史） | 第二版（当前交付） |
| --- | --- | --- |
| 构建产物 | `apps/reader/build/app/outputs/flutter-apk/app-release.apk` | 同左（已重建） |
| 体积 | 99510823 B | **99510739 B**（约 94.9 MB；APK 内未压缩 264384215 B，86 条目） |
| SHA-256 | `0af4fc60debd2567ae088ea2958c3256ec27601773b4b0903a8fc2bcf6fabf2c` | **`0d6a635aa9eea7f7eaf3052169a1a49f9bba49982b02ceb4bfb4b28aa0f7e75e`** |
| 修改时间 | 2026-12-24 01:14:40 | 2026-12-24 01:26:53 |
| 交付副本 `build/legado-cross-android.apk` | 第一版 | 已替换为第二版（源产物与副本同哈希） |

替换过程：
1. 校验旧 `build/legado-cross-android.apk` = `0af4fc60…`（99510823 B）后复制备份到 `%TEMP%\opencode\legado-cross-apk-backup\legado-cross-android-0af4fc60debd.apk`，备份哈希复核一致。
2. 将新 `app-release.apk` 复制到同卷临时文件 `build/.legado-cross-android.apk.new`，校验临时文件哈希 = `0d6a635a…`。
3. `[System.IO.File]::Move(tmp, build/legado-cross-android.apk, overwrite: true)` 原子替换；复核目标哈希 `0d6a635a…`、大小 99510739 B。
4. 未改动：`build/legado-dsh-mobile.zip`、`build/legado-cross-windows-x64.zip`、`build/SHA256SUMS.txt`、`app-debug.apk`。注意 `build/SHA256SUMS.txt` 仍记录第一版哈希 `0af4fc60…`（本轮按约束未改，需由维护该文件的任务更新）。

### 11.5 校验结果（v2，与第一轮相同项）

- `python scripts/dsh/android_node/check_apk.py apps/reader/build/app/outputs/flutter-apk/app-release.apk`：**退出码 0；通过，FAIL=0，WARN=6**（`build/android-release-check-v2.log`）；对根副本 `build/legado-cross-android.apk` 复跑亦为退出码 0、FAIL=0、WARN=6。6 条 WARN 与第一版相同（3 ABI 的 `libnode.so`/`libc++_shared.so` 被 AGP strip）。
- APK 内锁资产 `assets/flutter_assets/assets/dsh/android-dsh-lock.json`：63613 B，SHA-256 `806d6579bc9f70097a608590719ee9327e8ce9e39513ebd58b341f7837158de1`，与仓库正式锁完全一致；`assets/embedded_node/manifest.json` 1881 B `3e41e2506718349b042fb3c51c100a775b878131fbffb1d3443cbcd4c9742879`（同第一版）。
- `apksigner verify --verbose --print-certs`（build-tools 36.0.0）：`Verifies`，v1 false、**v2 true**、v3/v3.1/v4 false，1 signer，DN `C=US, O=Android, CN=Android Debug`，cert SHA-256 `b93f6fbe5181e133e1bc8e0b7fa31be71691c69e0e440096c11b97931fb826d1`，RSA 2048，退出码 0（`build/android-release-apksigner-v2.log`）→ 仍为 debug 签名回退，仅限本机安装测试。
- `aapt2 dump badging/xmltree`（`build/android-release-badging-v2.log`）：`package dev.example.legado_cross`、versionCode 1、versionName 1.0.0、compileSdk 36、minSdk 24、targetSdk 36、label `legado_cross`、launchable-activity `dev.example.legado_cross.MainActivity`、native-code `arm64-v8a armeabi-v7a x86_64`、`extractNativeLibs=true`、无 `debuggable`、权限仅 INTERNET 与 DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION。
- 入口与不含测试入口（`build/android-release-inspect-v2.log`，脚本 `build/android-release-inspect-v2.py`）：3 个 ABI 的 `libapp.so` 均含 `package:legado_cross/main.dart`、`assets/dsh/android-dsh-lock.json` 与 `persistentConnection` 字符串，均不含 `ANDROID_DSH_SMOKE`/`test_driver`/`android_dsh_smoke`/`integration_test`/`flutter_driver`；`classes.dex` 无上述禁止串；86 个条目名无 `test`/`smoke`/`driver`/`integration` 关键字；`assets/flutter_assets/` 11 个条目为正常运行时资源。
- 新 `libapp.so` 哈希（三 ABI 均与第一版不同，证代码已重建）：arm64-v8a 10814424 B `24a0815f75843d985018c99de74806acbe610a55a3d25bf76dbccad953023dbd`；armeabi-v7a 11878984 B `4356b5d6f0ffaf27df19d760bf08fded03f20bc374bda7e59b6516688d24327f`；x86_64 11076568 B `90a34a9cd3b10b4272a6e0f92ba8ef33660191e216f4ff27bd53b465a6e38d7b`。
- 签名/上架局限同第 9 节（debug 签名回退、仅 v2 签名、占位 applicationId/版本号、未做设备验证、体积约 94.9 MB、targetSdk 36），本版无变化。

### 11.6 静态兼容性核对（zipalign -P 16 与 ARM64 `.so` PT_LOAD p_align）

对象：已交付副本 `build/legado-cross-android.apk`（SHA-256 `0d6a635aa9eea7f7eaf3052169a1a49f9bba49982b02ceb4bfb4b28aa0f7e75e`，99510739 B，未重新构建）。仅做静态核对，不含真机/模拟器运行假设。

**(1) zipalign 16 KiB 页对齐校验**

```powershell
& "$env:USERPROFILE\scoop\apps\android-clt\current\build-tools\36.0.0\zipalign.exe" -c -P 16 -v 4 build\legado-cross-android.apk
```

- 退出码 **0**，末行 `Verification successful`（完整日志 `build/android-release-zipalign.log`，88 行）。
- 全部 86 个条目对齐检查通过；`lib/arm64-v8a/*.so` 均显示 `(OK - compressed)`：
  - `libapp.so` @249345、`libc++_shared.so` @4911164、`libdartjni.so` @5308724、`libflutter.so` @5334865、`liblegado_node.so` @10739934、`libnode.so` @10742011（均为压缩存储条目）。
- 说明：本 APK 为 `extractNativeLibs=true` 且 `.so` 以 deflate 压缩存储，安装时由系统解压，`-P 16` 对未压缩 `.so` 的 16 KiB 偏移对齐要求不触发；zipalign 对压缩条目仅校验条目偏移 4 字节对齐，结果全部 OK。

**(2) ARM64 `.so` 的 PT_LOAD `p_align`（NDK 28.2.13676358 llvm-readelf）**

工具：`%USERPROFILE%\scoop\apps\android-clt\current\ndk\28.2.13676358\toolchains\llvm\prebuilt\windows-x86_64\bin\llvm-readelf.exe -lW <so>`；`.so` 从 APK 的 `lib/arm64-v8a/` 解压到临时目录（`%TEMP%\opencode\legado-cross-apk-arm64`），命令与完整 LOAD 行见 `build/android-release-readelf-arm64.log`（提取脚本 `build/android-release-extract-arm64.py`）。

| APK 内 `.so`（arm64-v8a） | 大小 | PT_LOAD 段数 | 各 PT_LOAD `p_align` | 是否 ≥ 16 KiB |
| --- | --- | --- | --- | --- |
| `libapp.so` | 10814424 B | 3 | `0x10000`（64 KiB） | 是 |
| `libflutter.so` | 11346352 B | 3 | `0x10000`（64 KiB） | 是 |
| `libnode.so` | 65877112 B | 4 | `0x4000`（16 KiB） | 是 |
| `libc++_shared.so` | 1253544 B | 4 | `0x4000`（16 KiB） | 是 |
| `libdartjni.so` | 131944 B | 3 | `0x4000`（16 KiB） | 是 |
| `liblegado_node.so` | 5904 B | 4 | `0x4000`（16 KiB） | 是 |

- 静态结论：ARM64 下全部 6 个 `.so` 的每个 PT_LOAD 段 `p_align` 均 ≥ `0x4000`（16 KiB，其中 `libapp.so`/`libflutter.so` 为 `0x10000`），不存在低于 16 KiB 页对齐的 LOAD 段；`zipalign -c -P 16 -v 4` 校验通过。两项静态检查均未发现 16 KiB 页大小兼容性障碍。
- 局限：以上仅为 ELF/APK 静态属性核对，不构成对任意真机/模拟器（含 16 KiB 页设备、不同 Android 版本与厂商 ROM）运行行为的保证；真机安装、启动与运行仍需设备侧验收。`extractNativeLibs=true`、debug 签名回退等既有属性未变（见第 7、9 节）。

## 12. 最终版重建（v3：正式资产补入 undici 8.12.4 后）

- 时间：2026-12-24 01:33–01:36（本机 Windows，仓库根）。第 1–10 节（v1）、第 11 节（v2）保留为历史记录，本节为**当前最终交付版**。
- 触发：正式资产补入按需代理必备依赖 `undici 8.12.4`，锁更新为 63991 B / SHA-256 `1dc8f7e5cbdacd814271de91c1c0469d8942959fccd77809d5be820e6236c6dc`（锁 mtime 2026-12-24 01:31:33）；`scripts/dsh/android_node/check_apk.py` 同步更新为 43282 B（mtime 01:30:42，SHA-256 `40c534fb10316dfeb8d15e17f931e3ff933bc259521ee2048276646c91a62bd1`）。按标准命令重建正式 `lib/main.dart` 入口 release APK。
- 边界：未执行 `adb`/安装/启动设备，未访问真实用户数据、模型或密钥，未修改源码或其他文档（仅本文件追加本节），未 `git commit`，未 `clean`，未改动 `app-debug.apk`、其它 zip、`build/SHA256SUMS.txt`。

### 12.1 资产与代码现状

| 项 | 值 |
| --- | --- |
| 正式锁 `apps/reader/assets/dsh/android-dsh-lock.json` | **63991 B**，SHA-256 **`1dc8f7e5cbdacd814271de91c1c0469d8942959fccd77809d5be820e6236c6dc`**；`schemaVersion=1`、`nodeVersion=24.24.0`、`baseline=0.3.0-rc.3`、`packages` 84 项（主包 + 84 个依赖）；新增 `node_modules/undici` `undici@8.12.4`（`https://registry.npmjs.org/undici/-/undici-8.12.4.tgz`，integrity `sha512-8Mx+uNKKER2bA4AdtedkqRbwUCIJFr2nJckXRe5yrDqzePqwLP7VNcctN8/XdmDSbF7mS+jJKIszlL+vbam1VA==`） |
| `android_dsh_catalog.dart` | 未变：47626 B，`6429f2352c8704498a7816029975e427354a7edfb2fd60d1d71ea1deee7eb66f`，生产 `_fetch` 第 395 行 `request.persistentConnection = true;` |
| `android_npm_archive.dart` | 未变：47183 B，mtime 2026-12-24 00:45:46.459，`f6eb48ae6eb81d670c1cadde57f9c22c7262066e241989bcbd3646148211099f` |
| `lib/main.dart` | 未变：9564 B，`c7b59949bef5c4907f3dfbe0bde83befa58c8bac1193f90020b7df5e9e787e9e` |
| Dart 编译产物 | 3 个 ABI 的 `libapp.so` 哈希与 v2 完全相同（Dart 代码未变，本版差异仅来自锁资产）：arm64-v8a `24a0815f…023dbd`、armeabi-v7a `4356b5d6…24327f`、x86_64 `90a34a9c…38d7b` |

### 12.2 构建前后源码快照

- 范围：`apps/reader/lib`、`apps/reader/assets`、`apps/reader/android/app/src/main` 递归全部文件 + `pubspec.yaml`、`pubspec.lock`、`android/app/build.gradle.kts`、`android/build.gradle.kts`、`android/settings.gradle.kts`，共 147 个文件（`build/android-release-snapshot-before-v3.txt`、`-after-v3.txt`，gitignored）。
- 整树摘要（`path|size|sha256` 排序清单以 `\n` 连接后 SHA-256）：构建前 `1649bb1c9321f7a9529a43fd081a78cdf591520ef96795e156ae134b00231e66`（01:34:07），构建后 `1649bb1c9321f7a9529a43fd081a78cdf591520ef96795e156ae134b00231e66`（01:34:42）；`Compare-Object` 无差异（**SNAPSHOT_IDENTICAL=YES**），无并发源码变化，无需增量重跑。
- 关键哈希：`AndroidManifest.xml` `4f7eee95…5fd39`；`app/build.gradle.kts` `2fa91f9e…4fafc`；`pubspec.yaml` `236f1154…6a3b4`；`pubspec.lock` `1ab52931…233cb`；锁 `1dc8f7e5…c6dc`。

### 12.3 构建命令与输出（v3）

```powershell
# 在仓库根执行
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.googleapis.com'
$env:JAVA_HOME = 'C:\Program Files\BellSoft\LibericaJDK-17'
pwsh -NoProfile -File scripts/build.ps1 -Platform android -Mode release *> build\android-release-build-v3.log
```

```text
> flutter build apk --release
Flutter assets will be downloaded from https://storage.googleapis.com. Make sure you trust this source!
Running Gradle task 'assembleRelease'...
Font asset "CupertinoIcons.ttf" was tree-shaken, reducing it from 257628 to 844 bytes (99.7% reduction).
Font asset "MaterialIcons-Regular.otf" was tree-shaken, reducing it from 1645184 to 10388 bytes (99.4% reduction).
Running Gradle task 'assembleRelease'...                           20.1s
√ Built build\app\outputs\flutter-apk\app-release.apk (94.9MB)
BUILD_EXIT=0 elapsed=27s finished=2026-12-24 01:34:34
```

- 退出码 0，耗时 27 s（Gradle `assembleRelease` 20.1 s，增量构建），无编译错误、无锁占用失败；完整日志 `build/android-release-build-v3.log`。

### 12.4 产物、替换与时间

| 项 | v2（历史） | **v3（最终交付）** |
| --- | --- | --- |
| 体积 | 99510739 B | **99510839 B**（约 94.9 MB；APK 内未压缩 264384593 B，较 v2 +378 B = 锁增量 63991−63613；86 条目） |
| SHA-256 | `0d6a635aa9eea7f7eaf3052169a1a49f9bba49982b02ceb4bfb4b28aa0f7e75e` | **`d5fffff1289b715d3e07d69e46c3f417eb254073fd837889921b9e06a231e1c7`** |
| 修改时间 | 2026-12-24 01:26:53 | **2026-12-24 01:34:31** |
| 备份 | — | 旧 `build/legado-cross-android.apk`（`0d6a635a…`）校验后备份至 `%TEMP%\opencode\legado-cross-apk-backup\legado-cross-android-0d6a635aa9ee.apk`（备份哈希复核一致） |
| 交付副本 | — | 新 `app-release.apk` → 同卷临时文件 `build/.legado-cross-android.apk.new` → 校验后 `[System.IO.File]::Move(..., overwrite: true)` 原子替换 `build/legado-cross-android.apk`；复核哈希 `d5fffff1…`、大小 99510839 B；与 `apps/reader/build/app/outputs/flutter-apk/app-release.apk` 同哈希 |

未改动：`app-debug.apk`（198811783 B，01:30:14，属其他任务）、`build/legado-cross-windows-x64.zip`、`build/legado-dsh-mobile.zip`（`d33c4829…af096`）、`build/SHA256SUMS.txt`（仍记录第一版 `0af4fc60…`，本轮按约束未改，需由维护该文件的任务更新）、v1/v2 备份。

### 12.5 全面校验（v3，新版 `check_apk.py`）

- `python scripts/dsh/android_node/check_apk.py apps/reader/build/app/outputs/flutter-apk/app-release.apk`：**退出码 0；FAIL=0，WARN=6，OK=26**（`build/android-release-check-v3.log`）；对根副本 `build/legado-cross-android.apk` 复跑同样退出码 0、FAIL=0、WARN=6（`build/android-release-check-root-v3.log`）。6 条 WARN 同前（3 ABI 的 `libnode.so`/`libc++_shared.so` 被 AGP strip，非无条件失败）；新版脚本的 DSH 锁检查通过并报告 63991 B / `1dc8f7e5…c6dc`。
- 锁资产逐字节：APK 内 `assets/flutter_assets/assets/dsh/android-dsh-lock.json` 63991 B / `1dc8f7e5…c6dc`，与仓库正式锁逐字节一致（`LOCK_MATCHES_SOURCE=True`），含 `undici` `8.12.4`；`assets/embedded_node/manifest.json` 1881 B `3e41e250…42879`（同前）。
- `apksigner verify --verbose --print-certs`：`Verifies`，v1 false、**v2 true**、v3/v3.1/v4 false，1 signer，DN `C=US, O=Android, CN=Android Debug`（debug 签名回退），cert SHA-256 `b93f6fbe5181e133e1bc8e0b7fa31be71691c69e0e440096c11b97931fb826d1`，RSA 2048，退出码 0（`build/android-release-apksigner-v3.log`）。
- `aapt2 dump badging`：`dev.example.legado_cross`，versionCode 1 / versionName 1.0.0，compileSdk 36，minSdk 24，targetSdk 36，label `legado_cross`，launchable-activity `dev.example.legado_cross.MainActivity`，native-code `arm64-v8a armeabi-v7a x86_64`，`extractNativeLibs=true`，无 `debuggable`，权限仅 INTERNET 与 DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION（`build/android-release-badging-v3.log`）。
- 入口与不含测试入口（`build/android-release-inspect-v3.log`）：3 个 ABI 的 `libapp.so` 均含 `package:legado_cross/main.dart`、`assets/dsh/android-dsh-lock.json`、`persistentConnection` 字符串，均不含 `ANDROID_DSH_SMOKE`/`test_driver`/`android_dsh_smoke`/`integration_test`/`flutter_driver`；`classes.dex` 无禁止串；86 条目名无 `test`/`smoke`/`driver`/`integration`；`assets/flutter_assets/` 11 条目（`assets/dsh/` 仅锁与 `runtime-manifest.json`）。
- 16 KiB 静态兼容（`build/android-release-zipalign-v3.log`、`build/android-release-readelf-arm64-v3.log`）：`zipalign -c -P 16 -v 4` 退出码 0，`Verification successful`，ARM64 `.so` 均 `(OK - compressed)`；`llvm-readelf -lW`（NDK 28.2.13676358）显示 ARM64 各 `.so` 的 PT_LOAD `p_align` 与 11.6 完全相同（`libapp.so`/`libflutter.so` 为 `0x10000`，`libnode.so`/`libc++_shared.so`/`libdartjni.so`/`liblegado_node.so` 为 `0x4000`），无低于 16 KiB 的段。仅为静态核对，不对真机行为作假设。
- 签名与上架局限同第 9 节（debug 签名回退、仅 v2 签名、占位 applicationId/版本号、未做设备验证、体积约 94.9 MB、targetSdk 36）。

### 12.6 UI 交接

- UI 设备验收只使用 `build/legado-cross-android.apk`：SHA-256 `d5fffff1289b715d3e07d69e46c3f417eb254073fd837889921b9e06a231e1c7`，99510839 B，mtime 2026-12-24 01:34:31；与 `apps/reader/build/app/outputs/flutter-apk/app-release.apk` 同哈希。
- 为 release 构建、正式 `lib/main.dart` 入口、不含 `test_driver`/smoke 测试入口、锁资产与正式锁（含 `undici 8.12.4`）逐字节一致；仅 debug 签名回退，限本机安装测试，不可上架。
- 如需回退上一版：`%TEMP%\opencode\legado-cross-apk-backup\legado-cross-android-0d6a635aa9ee.apk`（v2，`0d6a635a…`）；v1 备份为同目录 `legado-cross-android-0af4fc60debd.apk`。
- 注意 `build/SHA256SUMS.txt` 仍为第一版哈希 `0af4fc60…`，与当前交付副本不一致；本轮未修改，交接时以本节 SHA-256 为准。
