# Android debug APK 构建验证（ASCII 副本法）

- 日期：2027-01-01（最终重建 03:39–03:45；首次构建 03:16–03:24）
- 分支：`feature/background-app-update`（worktree：`.dsh/gitworktree/feature-设计应用图标`，路径含中文，AGP/Gradle 会拒绝）
- 环境：Windows、Flutter 3.50.1（`C:\Users\14023\sdk\flutter-3.50.1`）、Dart 3.14.0、Python 3.12.10、JDK 17（`C:\Program Files\BellSoft\LibericaJDK-17`）、Android SDK `C:\Users\14023\scoop\apps\android-clt\current`（build-tools 36.0.0、ndk 28.2.13676358）、`PUB_HOSTED_URL=https://mirrors.tuna.tsinghua.edu.cn/dart-pub`、`FLUTTER_STORAGE_BASE_URL=https://storage.googleapis.com`（官方制品源，镜像缺 `flutter_embedding_debug 1.0.0-4d35714800b9266b6693a58e1225ecd7e9e45ed7`）
- 结论（**修复后代码的最终重建**）：**成功**。ASCII 副本 `C:\Users\14023\rel-ascii-bg-update` 上 `flutter pub get` exit 0（5.8s），`flutter build apk --debug --no-pub`（清理后完整构建）**exit 0，158.7s**，产物 `app-debug.apk` **177,390,297 B**、sha256 `0ED6320B9E3A784317BC8C052EE165FA9BFBCBBA0E08A3F90D37F681450DB226`；aapt2 校验 package=`dev.example.legado_cross`、versionCode=15、versionName=1.0.14、minSdk=24、targetSdk=36、application-label=映想、icon/roundIcon 已解析为 `@mipmap/ic_launcher` / `@mipmap/ic_launcher_round`；未改动任何 git 跟踪源码（仅本证据文件）。

## 逐条验收表（最终重建）

| 项 | 命令 | 结果/退出码 | 证据摘要 | 耗时 |
| --- | --- | --- | --- | --- |
| 1. 同步 worktree → ASCII 副本 | `robocopy <worktree>\apps\reader C:\Users\14023\rel-ascii-bg-update\apps\reader /E /XD build .dart_tool .gradle`；`robocopy <worktree>\scripts\dsh\android_node C:\Users\14023\rel-ascii-bg-update\scripts\dsh\android_node /E`（脚本 `C:\Users\14023\AppData\Local\Temp\ascii_sync_pubget_bg_update.ps1`） | robocopy exit 1（apps/reader，已复制文件，成功码 0–7）/ 0（android_node，无变化） | 增量覆盖复制；同步后逐文件 sha256 对比 `lib`/`test`/`android`/`assets`/`ios`/`linux`/`macos`/`windows`/`test_driver`/`tool` 与 `pubspec.yaml`/`pubspec.lock`：**matched=667、mismatched=0**（含 03:30–03:32 修复的 10 个 `lib`/`test` 文件） | 1.8s |
| 2. `flutter pub get` | `PUB_HOSTED_URL=清华镜像`、`FLUTTER_STORAGE_BASE_URL=https://storage.googleapis.com`、`LEGADO_PYTHON=python`，在 `C:\Users\14023\rel-ascii-bg-update\apps\reader` 执行 `flutter pub get` | exit 0 | `Got dependencies!`；`5 packages have newer versions incompatible with dependency constraints`（非阻塞：`cross_file`、`cupertino_icons`、`file_picker`、`material_color_utilities`、`test_api`）；日志 `C:\Users\14023\rel-ascii-bg-update\pub-get.log` | 5.8s |
| 3. `flutter build apk --debug --no-pub`（增量，弃用） | 同上环境变量直接构建（日志 `build-apk-debug.log`） | exit 0 | `Running Gradle task 'assembleDebug'... 80.1s` → `√ Built build\app\outputs\flutter-apk\app-debug.apk`；但产物 **218,259,121 B**（比首次构建大 40.9 MB，`assets/flutter_assets/kernel_blob.bin` 达 126,361,216 B），判定为复用旧 `build/` 产生的增量膨胀产物，**不作为最终产物**，随后清理重建 | 88.1s |
| 4. 清理后完整重建（最终产物） | 删除 `apps/reader/build` 与 `apps/reader/.dart_tool/flutter_build` 后重新 `flutter build apk --debug --no-pub`（脚本 `C:\Users\14023\AppData\Local\Temp\ascii_build_bg_update.ps1`，日志 `build-apk-debug-clean.log`） | **exit 0** | 清理 3.1s；`Running Gradle task 'assembleDebug'... 151.5s` → `√ Built build\app\outputs\flutter-apk\app-debug.apk`；内嵌 Node 任务 `buildEmbeddedNode` 复用已校验缓存 `C:\Users\14023\AppData\Local\legado-cross\nodejs-mobile\nodejs-mobile-android-24.24.0-0.zip`，ABI=arm64-v8a/armeabi-v7a/x86_64；日志无 warning/error/FAILURE/Exception 行 | 158.7s |
| 5. APK 大小与哈希 | `Get-Item` / `Get-FileHash -Algorithm SHA256` | exit 0 | **177,390,297 B**，mtime 2027-01-01 03:44:41，sha256 `0ED6320B9E3A784317BC8C052EE165FA9BFBCBBA0E08A3F90D37F681450DB226`（与首次构建 177,364,937 B 相差 25,360 B，符合修复后源码变化） | — |
| 6. aapt2 badging | `aapt2 dump badging app-debug.apk`（`C:\Users\14023\scoop\apps\android-clt\current\build-tools\36.0.0\aapt2.exe`） | exit 0 | `package: name='dev.example.legado_cross' versionCode='15' versionName='1.0.14' platformBuildVersionCode='36' compileSdkVersion='36'`；`minSdkVersion:'24'`；`targetSdkVersion:'36'`；`application-label:'映想'`（各语言变体同为「映想」）；`launchable-activity: dev.example.legado_cross.MainActivity`；`native-code: 'arm64-v8a' 'armeabi-v7a' 'x86_64'`；权限 `INTERNET`、`ACCESS_NETWORK_STATE`、`REQUEST_INSTALL_PACKAGES`、`dev.example.legado_cross.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION` | — |
| 7. 清单 icon/roundIcon | `aapt2 dump xmltree --file AndroidManifest.xml app-debug.apk`；`aapt2 dump resources app-debug.apk` | exit 0 | `android:label="映想"`、`android:icon=@0x7f0a0000`、`android:roundIcon=@0x7f0a0004`；资源表 `0x7f0a0000 mipmap/ic_launcher`、`0x7f0a0004 mipmap/ic_launcher_round`（另含 `ic_launcher_background/foreground/monochrome`，单色图标属性 `0x0101062d=@mipmap/ic_launcher_foreground`） | — |
| 8. APK 内容抽查 | `System.IO.Compression.ZipFile` 列条目 | exit 0 | 共 167 条目；`lib/{arm64-v8a,armeabi-v7a,x86_64}/liblegado_node.so`（6720/5964/6256 B）与 `libnode.so`（65,877,112/58,867,280/68,269,328 B），另 `libflutter.so`、`libdartjni.so`、`libc++_shared.so`、`libVkLayer_khronos_validation.so`（arm64，15,684,360 B）；`assets/embedded_node/{manifest.json,nodejs-mobile-LICENSE.txt,ndk-llvm-libcxx-NOTICE.txt,ndk-sysroot-NOTICE.txt}`；`res/mipmap*` 27 个条目（`mipmap-anydpi-v26/ic_launcher{,_round}.xml` + mdpi–xxxhdpi 五档 `ic_launcher{,_round,_foreground,_background,_monochrome}.png`） | — |
| 9. 构建后副本与 worktree 源码一致性 | 逐文件 sha256 对比（同上排除项） | — | **matched=666、mismatched=1**，唯一差异 `android/local.properties`（副本被 flutter build 重写为 `versionName=1.0.14/versionCode=15`，worktree 为旧的 `1.0.2/3`；该文件被 git 忽略，不入库）→ 构建确为当前 worktree 源码 | — |
| 10. 收尾 | `gradlew.bat --stop`；`git status --short` | — | `1 Daemon stopped`；worktree `git status --short` 行数 54（与构建前一致，本任务仅更新本证据文件）；未 commit/push | — |

## 详细记录（最终重建）

### 1. 同步到 ASCII 副本

worktree 路径含中文（`feature-设计应用图标`）会触发 AGP `Your project path contains non-ASCII characters`，故复用纯 ASCII 目录 `C:\Users\14023\rel-ascii-bg-update`（首次构建已建立，本次用 robocopy 增量覆盖）：

```powershell
$src = 'C:\Users\14023\myproject\legado-cross\.dsh\gitworktree\feature-设计应用图标'
$dst = 'C:\Users\14023\rel-ascii-bg-update'
robocopy "$src\apps\reader" "$dst\apps\reader" /E /XD build .dart_tool .gradle /NFL /NDL /NJH /NJS /NP
robocopy "$src\scripts\dsh\android_node" "$dst\scripts\dsh\android_node" /E /NFL /NDL /NJH /NJS /NP
```

- 同步耗时 1.8s；`apps/reader` robocopy exit 1（成功复制文件），`android_node` exit 0（无变化）。
- 同步后哈希比对：**matched=667、mismatched=0**，覆盖 03:30–03:32 修复的 10 个文件：
  `lib/services/app_update/app_update_store.dart`、`lib/services/app_update/app_update_manager.dart`、`lib/services/app_update/app_update_desktop.dart`、`lib/features/reader/presentation/app_update_dialog.dart`、`lib/features/reader/presentation/app_update_progress_button.dart` 及对应测试（`app_update_store_test.dart`、`app_update_dialog_test.dart`、`app_update_progress_button_test.dart`、`app_update_manager_test.dart`、`app_update_desktop_test.dart`）。
- `apps/reader/android/app/build.gradle.kts:16` 以相对路径引用 `../../../scripts/dsh/android_node/build_android_node.py`，故必须一并同步 `scripts/dsh/android_node`。

### 2. pub get

```powershell
$env:PUB_HOSTED_URL = 'https://mirrors.tuna.tsinghua.edu.cn/dart-pub'
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.googleapis.com'
$env:LEGADO_PYTHON = 'python'
Set-Location 'C:\Users\14023\rel-ascii-bg-update\apps\reader'
flutter pub get
```

输出：`Resolving dependencies... Got dependencies!`（5 个包有新版本但不满足约束，非阻塞），**exit 0，5.8s**。

### 3. 构建（含一次弃用的增量构建 + 一次清理后完整重建）

```powershell
flutter build apk --debug --no-pub
```

**第一次（增量，弃用）**：直接复用副本已有 `build/`，exit 0、88.1s（Gradle `assembleDebug` 80.1s），但产物 218,259,121 B（sha256 `9C0177F00B7C542C7EFC1B7ACA896EEBFC746C35EB7FA314649EA49189CAB1A6`），比首次构建大 40.9 MB，`assets/flutter_assets/kernel_blob.bin` 126,361,216 B 异常偏大 —— 判定为旧构建目录残留导致的增量膨胀，不作为最终产物。

**第二次（清理后完整重建，最终产物）**：

```powershell
Remove-Item "$dst\apps\reader\build" -Recurse -Force
Remove-Item "$dst\apps\reader\.dart_tool\flutter_build" -Recurse -Force
flutter build apk --debug --no-pub
```

输出关键行：

```text
[node-dl] 复用已校验缓存: C:\Users\14023\AppData\Local\legado-cross\nodejs-mobile\nodejs-mobile-android-24.24.0-0.zip
[node-build] 编译内嵌 Node ABI: ['arm64-v8a', 'armeabi-v7a', 'x86_64']
[node-build] NDK: C:\Users\14023\scoop\apps\android-clt\current\ndk\28.2.13676358
[node-build] LICENSE -> ...\build\app\generated\embeddedNode\assets\embedded_node: ['nodejs-mobile-LICENSE.txt', 'ndk-llvm-libcxx-NOTICE.txt', 'ndk-sysroot-NOTICE.txt']
Running Gradle task 'assembleDebug'...                            151.5s
√ Built build\app\outputs\flutter-apk\app-debug.apk
```

- **exit 0**，清理 3.1s + 构建 158.7s（Gradle `assembleDebug` 151.5s）。
- 日志 `build-apk-debug-clean.log` 中无 `warning`/`error`/`FAILURE`/`Exception` 行，无代码编译错误。
- 产物大小回到 177,390,297 B（与首次构建 177,364,937 B 同量级，差 25,360 B），说明增量构建的膨胀确为构建目录残留而非代码问题。

### 4. APK 校验

```powershell
$aapt2 = 'C:\Users\14023\scoop\apps\android-clt\current\build-tools\36.0.0\aapt2.exe'
$aapt2 dump badging   '...\app-debug.apk'
$aapt2 dump xmltree   --file AndroidManifest.xml '...\app-debug.apk'
$aapt2 dump resources '...\app-debug.apk'
```

- `package: name='dev.example.legado_cross' versionCode='15' versionName='1.0.14' platformBuildVersionCode='36' compileSdkVersion='36'`，`minSdkVersion:'24'`，`targetSdkVersion:'36'`。
- `application-label:'映想'`（所有语言变体一致）；`launchable-activity: name='dev.example.legado_cross.MainActivity'`；`native-code: 'arm64-v8a' 'armeabi-v7a' 'x86_64'`。
- 清单：`android:label="映想"`、`android:icon=@0x7f0a0000`、`android:roundIcon=@0x7f0a0004`；资源表映射 `0x7f0a0000 → mipmap/ic_launcher`、`0x7f0a0004 → mipmap/ic_launcher_round`，另含 `mipmap/ic_launcher_background/foreground/monochrome` 与单色图标属性 `0x0101062d=@mipmap/ic_launcher_foreground`。
- APK 内含 `res/mipmap-anydpi-v26/ic_launcher.xml` 与 `ic_launcher_round.xml`，以及 mdpi–xxxhdpi 五档图标 PNG（`res/mipmap*` 共 27 个条目）；内嵌 Node 原生库与许可证资产齐全（共 167 条目）。
- 最终产物：`C:\Users\14023\rel-ascii-bg-update\apps\reader\build\app\outputs\flutter-apk\app-debug.apk`，**177,390,297 B**，sha256 `0ED6320B9E3A784317BC8C052EE165FA9BFBCBBA0E08A3F90D37F681450DB226`。

### 5. 临时目录保留说明

- ASCII 副本 `C:\Users\14023\rel-ascii-bg-update` **保留**（含 `build/`、`.dart_tool/`、`pub-get.log`、`build-apk-debug.log`（增量）、`build-apk-debug-clean.log`（最终）、`timing.txt` 与已构建的 `app-debug.apk`），便于复验与 aapt2 检查；如需清理可整体删除该目录，不影响仓库。
- 构建脚本保留在系统临时目录：`C:\Users\14023\AppData\Local\Temp\ascii_sync_pubget_bg_update.ps1`、`ascii_build_bg_update.ps1`（以及首次构建的 `ascii_copy_bg_update.ps1`、`ascii_pubget_bg_update.ps1`）。
- 本次未使用 `subst` 映射，无需清理盘符；已执行 `gradlew.bat --stop`（`1 Daemon stopped`）。

## 首次构建记录（修复前代码，03:16–03:24，供对比）

| 项 | 结果 |
| --- | --- |
| 复制 | robocopy 全量复制 `apps/reader` + `scripts/dsh/android_node`，21.6s，副本 422,514,207 B |
| pub get | exit 0，9.3s；`pubspec.lock` 与 worktree 逐字节一致 |
| build | exit 0，280s（Gradle `assembleDebug` 273.3s），无 warning/error |
| APK | 177,364,937 B，mtime 03:21:50，sha256 `18FEBBC547AE75D1D2F76689FFAE8344B57E77ECC55C8BF8D4B23BB819FB7AA2` |
| aapt2 | package `dev.example.legado_cross`、versionCode 15、versionName 1.0.14、minSdk 24、targetSdk 36、label 映想、icon/roundIcon 解析正常 |

## 未解决项 / 限制

- 仅验证 debug APK 构建与静态清单/资源；**未在 Android 设备/模拟器安装运行**（无设备连接），后台更新、安装授权、前台服务等运行时行为不在本次证据范围。
- 本次仅构建 `--debug`；release 构建需签名密钥（`key.properties` 缺失时回退 debug 签名，产物不可发布），未验证 release。
- 未执行 `flutter analyze` / `flutter test`（本次任务范围仅 Android 构建验证；另见同目录 `analyze-test.md`）。
- 增量构建（复用旧 `build/`）会产出 218 MB 的膨胀 APK，复现构建时建议先删除 `apps/reader/build` 与 `.dart_tool/flutter_build`。
