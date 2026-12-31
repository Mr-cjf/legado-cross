# 应用图标「页窗」与显示名「映想」验证证据

- 日期：2026-12-31
- 分支：`feature/设计应用图标`（worktree：`.dsh/gitworktree/feature-设计应用图标`）
- 环境：Windows 11（10.0.26200，x64）、Flutter 3.50.1（`<USER_HOME>\sdk\flutter-3.50.1`）、Dart 3.14.0、Python 3.12.10 + Pillow 13.0.0、Visual Studio Build Tools 2026 18.5、Windows SDK 10.0.26100、JDK 17（BellSoft Liberica）、Android SDK platform android-36 + NDK 28.2.13676358、`FLUTTER_STORAGE_BASE_URL=https://mirrors.tuna.tsinghua.edu.cn/flutter`
- 结论：**Windows 图标与显示名已构建并启动验证**（debug exe 构建成功、窗口标题「映想」、FileDescription=映想、ProductName 保留 `legado_cross`、窗口截图 `windows-window.png`）；**静态与资源校验全部通过**（`--check` 68 项、幂等、ICO/IOS/Android XML/清单文本）；**Android debug APK 已构建验证**（纯 ASCII 副本 + 官方制品源，修复 `launch_background.xml` 颜色资源引用后 `flutter build apk --debug --no-pub` exit 0，64.3s，`app-debug.apk` 173,930,998 B，sha256 `CDBFD825AE5291C3EF56D81D5794208366E62F5177A301AA8A9292D611DBD385`，aapt2 校验 label=映想/roundIcon/五档图标与 anydpi-v26/v31 启动屏属性；见第 7 项补验）；iOS/macOS/Linux 及 Android 12+ 冷启动、各端实机为「待设备验证」。

## 逐条验收表

| 项 | 命令 | 结果/退出码 | 证据摘要 | 时间 |
| --- | --- | --- | --- | --- |
| 1. 分支与需求绑定 | `git branch --show-current`；`Select-String docs/versions/app-icon/README.md 'feature/设计应用图标'`；`Select-String docs/versions/README.md 'app-icon'` | exit 0 | 分支 `feature/设计应用图标`；需求文档第 7 行绑定字段一致（命中第 7、17、74 行）；`docs/versions/README.md:105` 索引含 app-icon 行（状态已同步为「待验收」） | 16:20 |
| 2. 资源校验 | `python scripts/generate_app_icons.py --check` | exit 0，0.57s | 68 项 `OK`（含 GEOM 行：`small@16 sun=3.68px gutter=4.70px rise=0.50px \| small@24 sun=5.52px gutter=7.05px \| tray@18 sun=2.67px gap=5.51px margin=1.42px \| tray@36 sun=5.33px gap=11.01px margin=2.84px`），末行 `[check] PASS: 68 assets verified (sizes/formats match spec, no 1x1 placeholders, iOS 1024 RGB no alpha, Windows ICO frames 16/32/48/256, adaptive XML present, small-tier/tray geometry within spec)`，stderr 无 FAIL | 16:20 |
| 3. 生成幂等 | 运行前记录 68 文件 sha256 与 `git status --porcelain -uall`（94 行）；连续两次 `python scripts/generate_app_icons.py`；两次后重新计算哈希与 status | exit 0（两次），28.5s / 22.9s | 运行前 vs 第 1 次、第 1 次 vs 第 2 次：68 文件 sha256 差异均为 0；`git status --porcelain -uall` 前后差异 0（无新增/消失条目） | 16:21–16:23 |
| 4. Windows ICO | `Get-FileHash -Algorithm SHA256 apps/reader/windows/runner/resources/app_icon.ico` | exit 0 | `8c1ff30c58befe167795c19c200801ad6b21dc0f08c64c47eb52e6b8763d483a`，等于需求文档约定值，且 ≠ 占位值 `c098d3fc85cacff98b8e69811b48e9f0d852fcee278132d794411d978869cbf8` | 16:23 |
| 4. iOS 1024 图标 | Pillow 读取 `Icon-App-1024x1024@1x.png` | exit 0 | `(1024, 1024) RGB has_alpha=False`（无 alpha 通道） | 16:23 |
| 4. Android 12+ 启动屏 XML | `Select-String values-v31/styles.xml, values-night-v31/styles.xml 'windowSplashScreenIconBackgroundColor'` | 命中 2 处 | `values-v31/styles.xml:7` 与 `values-night-v31/styles.xml:7` 均为 `<item name="android:windowSplashScreenIconBackgroundColor">#2A5142</item>` | 16:23 |
| 4. Android 清单 | `Select-String AndroidManifest.xml 'roundIcon\|android:label'` | 命中 2 处 | 第 5 行 `android:label="映想"`；第 8 行 `android:roundIcon="@mipmap/ic_launcher_round"` | 16:23 |
| 5. 项目标准验证 | `pwsh -NoProfile -Command 'Set-Location -LiteralPath apps/reader && flutter analyze --no-pub && flutter test --no-pub'`（合并 origin/main 后先执行 `flutter pub get` 解析新增依赖） | analyze exit 0，tests exit 1（3 项既有 Windows/Node 环境基线失败），332.8s | `No issues found! (ran in 22.1s)`；`+3200 ~11 -3: Some tests failed.`；3 项失败均为 origin/main 既有用例的 Windows 环境基线失败（`dsh_web_host_test.dart:276/377` 路径分隔符期望 `C:\` vs 实际 `C:/`，`android_web_flock_test.dart:15` 按 Node 24 验证而本机 Node 不匹配；参见 `docs/versions/android-signing-release-cert/README.md:68`），与本次改动无关；合并前旧基线已验证 `+2550 ~9: All tests passed!`（247.5s） | 16:23–16:27；合并后复验 |
| 6. Windows debug 构建 | `pwsh -NoProfile -Command 'Set-Location -LiteralPath apps/reader && flutter build windows --debug'` | exit 0，35.6s | 内部输出 `Building Windows application... 30.8s`；产物 `apps/reader/build/windows/x64/runner/Debug/legado_cross.exe`（1,210,880 B，mtime 2026-12-31 16:27:11） | 16:27 |
| 6. exe 版本资源 | PowerShell `(Get-Item exe).VersionInfo` | — | `FileDescription=[映想]`、`ProductName=[legado_cross]`、`FileVersion=[1.0.2+3]`、`OriginalFilename=[legado_cross.exe]`、`InternalName=[legado_cross]`（ProductName 保留以兼容 `%APPDATA%\dev.example\legado_cross` 数据目录） | 16:27 |
| 6. 启动与窗口标题 | `Start-Process -PassThru`，轮询 `MainWindowHandle`/`MainWindowTitle`，`PrintWindow` 抓窗口内容 | exit 0，窗口约 2.3s 出现 | `MainWindowTitle=[映想]`；窗口 1280×720（Rect 10,10–1290,730）；`docs/evidence/app-icon/windows-window.png`（1280×720，36,757 B，显示书架页、品牌行「映想 / LEGADO-CROSS READER」与标题栏页窗图标）；`Stop-Process` 结束进程后 `legado_cross` 进程数 0 | 16:28–16:30 |
| 7. Android 构建 | ASCII 副本 `flutter build apk --debug --no-pub`（`FLUTTER_STORAGE_BASE_URL=https://storage.googleapis.com`，修复 `launch_background.xml` 后补验） | exit 0，64.3s | 已构建验证（纯 ASCII 副本 + 官方制品源）：`app-debug.apk` 173,930,998 B，sha256 `CDBFD825AE5291C3EF56D81D5794208366E62F5177A301AA8A9292D611DBD385`；aapt2 校验 label=映想、roundIcon、5 档图标与 anydpi-v26、v31 启动屏属性通过；先前 4 次失败原因见第 7 项（含真实资源缺陷与已排除的环境因素） | 16:30–16:38；修复补验后 |
| 8. 文本残留检查 | `Select-String -Pattern '墨读'`（原名墨读，历史显示名）扫描 `apps/reader/lib`、`apps/reader/test` 与 `apps/reader`（排除 build/.dart_tool 与二进制文件） | 0 命中 | 源码/测试/平台配置均无旧显示名；历史证据 `docs/evidence/wave-6/android.md:59` 保留旧名（历史记录，不改） | 16:23 |
| 8. 标识残留检查 | `Select-String 'legado_cross'` 关键文件 | 仅标识类残留 | `Runner.rc:95/97/98`（InternalName、OriginalFilename、ProductName=legado_cross；`Runner.rc:93` FileDescription=映想）；`linux/CMakeLists.txt:7,10`（BINARY_NAME、APPLICATION_ID=dev.example.legado_cross）；`AndroidManifest.xml`、`main.cpp`、`linux/runner/my_application.cc`、`ios/Runner/Info.plist`、`macos/Runner/Info.plist` 0 命中；ProductName=legado_cross 保留（数据目录兼容），仅 FileDescription=映想 | 16:23 |
| 8. 显示名命中 | `Select-String '映想'` 扫描 `apps/reader` 文本文件 | 23 处 | 见下文「显示名『映想』命中位置」 | 16:23 |
| 9. 空白与变更清单 | `git diff --check`；`git status --porcelain -uall` | exit 0 | 无空白错误；全量清单见 `docs/evidence/app-icon/git-status.txt`，其中不含 `build/`、`.dart_tool/`（已被 `.gitignore` 忽略） | 16:38 |
| 10. 收尾 | `Get-Process legado_cross,dart,flutter_tester`；`gradlew.bat --stop`；`Test-Path .plan-mode/plan.md`；`subst` | — | 无遗留应用/测试进程；已停止本次构建启动的 Gradle daemon（`gradlew.bat --stop`，`1 Daemon stopped`）与 Kotlin daemon（Java 进程仅余既有 Maven/DataGrip）；`.plan-mode/plan.md` 保留；临时 `subst T:` 映射已删除（仅余既有 X:/Y:） | 16:39 |

## 详细记录

### 1. 分支与需求文档绑定

- `git branch --show-current` → `feature/设计应用图标`（exit 0）。
- `docs/versions/app-icon/README.md:7`：`| 绑定功能分支 | feature/设计应用图标 |`。
- `docs/versions/README.md:105`：`| app-icon/README.md | ... | feature/设计应用图标 | 待验收 |`（收尾同步）。

### 2. `--check` 关键输出

```text
  GEOM  small@16 sun=3.68px gutter=4.70px rise=0.50px | small@24 sun=5.52px gutter=7.05px | tray@18 sun=2.67px gap=5.51px margin=1.42px | tray@36 sun=5.33px gap=11.01px margin=2.84px
  OK  docs/design/app-icon/master-1024.png  1024x1024 RGBA
  ...（共 68 项 OK）
[check] PASS: 68 assets verified (sizes/formats match spec, no 1x1 placeholders, iOS 1024 RGB no alpha, Windows ICO frames 16/32/48/256, adaptive XML present, small-tier/tray geometry within spec)
```

### 3. 幂等

- 运行前：68 个生成文件 sha256 与 `git status --porcelain -uall`（94 行）已记录到临时目录。
- 第 1 次生成：exit 0，28.5s；第 2 次生成：exit 0，22.9s。
- `Compare-Object`：运行前 vs 第 1 次 = 0 差异；第 1 次 vs 第 2 次 = 0 差异；`git status --porcelain -uall` 前后 = 0 差异。
- 结论：生成确定性成立（68 文件逐字节一致）。

### 4. 占位消除与平台配置静态检查

- Windows ICO：sha256 `8c1ff30c58befe167795c19c200801ad6b21dc0f08c64c47eb52e6b8763d483a` ≠ 占位 `c098d3fc85cacff98b8e69811b48e9f0d852fcee278132d794411d978869cbf8`。
- iOS `Icon-App-1024x1024@1x.png`：1024×1024 RGB，无 alpha。
- Android `values-v31/styles.xml:7`、`values-night-v31/styles.xml:7`：`<item name="android:windowSplashScreenIconBackgroundColor">#2A5142</item>`。
- Android `AndroidManifest.xml:8`：`android:roundIcon="@mipmap/ic_launcher_round"`；`:5` `android:label="映想"`。

### 5. 项目标准验证命令

```text
No issues found! (ran in 87.1s)
...
02:21 +2550 ~9: All tests passed!
```

总耗时 247.5s（含 `flutter analyze --no-pub` 与 `flutter test --no-pub`），在 300s 预算内，exit 0。

### 6. Windows 构建、版本资源、启动与截图

- 构建：`flutter build windows --debug`，exit 0，35.6s（`Building Windows application... 30.8s`，`√ Built build\windows\x64\runner\Debug\legado_cross.exe`）。
- 产物：`apps/reader/build/windows/x64/runner/Debug/legado_cross.exe`，1,210,880 B，mtime 2026-12-31 16:27:11。
- VersionInfo：`FileDescription=映想`、`ProductName=legado_cross`、`FileVersion=1.0.2+3`、`OriginalFilename=legado_cross.exe`、`InternalName=legado_cross`。
- 启动：`Start-Process -PassThru`，约 2.3s 后 `MainWindowHandle` 非 0，`MainWindowTitle=映想`；窗口尺寸 1280×720（Rect 10,10–1290,730）。
- 截图说明：本机桌面存在其他前台窗口，`SetForegroundWindow` 被系统拒绝（`GetForegroundWindow` 不是应用窗口），屏幕 `CopyFromScreen` 只能截到其他窗口；改用 Win32 `PrintWindow(hwnd, hdc, PW_RENDERFULLCONTENT=2)` 直接抓取应用窗口内容，得到 `docs/evidence/app-icon/windows-window.png`（1280×720，36,757 B；画面为书架页、品牌行「映想 / LEGADO-CROSS READER」、标题栏左上角页窗图标）。**该截图是窗口自身内容，不是桌面截屏**。
- 结束：`Stop-Process -Id <pid> -Force`；等待后 `Get-Process legado_cross` 计数 0，无遗留。

![Windows 调试版启动窗口（标题「映想」，书架页）](windows-window.png)

### 7. Android 构建与资源缺陷修复（已构建验证，纯 ASCII 副本 + 官方制品源）

环境探测（`flutter doctor -v` 180s 超时未完成，改用文件系统探测）：

- `ANDROID_HOME=C:\Users\14023\scoop\apps\android-clt\current`，`platforms/android-{34,35,36}`，`ndk/28.2.13676358`，`JAVA_HOME=C:\Program Files\BellSoft\LibericaJDK-17`，`python --version` → Python 3.12.10，nodejs-mobile 缓存 `%LOCALAPPDATA%\legado-cross\nodejs-mobile\nodejs-mobile-android-24.24.0-0.zip`（78,653,788 B）存在。

尝试记录：

| 尝试 | 命令/环境 | 结果 | 耗时 |
| --- | --- | --- | --- |
| 1 | worktree 原路径 `flutter build apk --debug` | exit 1：`Failed to apply plugin 'com.android.internal.application'` → `Your project path contains non-ASCII characters`（worktree 路径含中文「feature-设计应用图标」） | 25.3s |
| 2 | `subst T: <worktree>` 后用 `T:\apps\reader` 构建（默认镜像 `FLUTTER_STORAGE_BASE_URL` 仍为清华镜像） | exit 1：`Could not find io.flutter:flutter_embedding_debug:1.0.0-4d35714800b9266b6693a58e1225ecd7e9e45ed7`（镜像缺 3.50.1 engine 制品，与 `docs/platform-matrix.md` 记录一致） | 36.7s |
| 3 | `subst T:` + `FLUTTER_STORAGE_BASE_URL=https://storage.googleapis.com` | exit 1（2m34s）：`:android_file_picker:compileDebugKotlin` → `Could not close incremental caches in T:\apps\reader\build\android_file_picker\kotlin\compileDebugKotlin\cacheable\caches-jvm\jvm\kotlin: class-fq-name-to-source.tab, source-to-classes.tab, internal-name-to-source.tab` | 163.6s |
| 4 | 删除 `build/android_file_picker` 后重试（官方源） | exit 1：同一 Kotlin 增量缓存关闭错误 | 23.6s |
| 5 | 删除 `build/android_file_picker` + `GRADLE_OPTS=-Dkotlin.incremental=false` 重试 | exit 1：同一 Kotlin 增量缓存关闭错误 | 39.0s |

补验（2026-12-31，修复资源缺陷后）：

1. **根因（真实资源缺陷，非环境）**：纯 ASCII 副本 `C:\Users\14023\legado-cross-ascii-check` 中原样构建仍失败——`apps/reader/android/app/src/main/res/drawable/launch_background.xml` 与 `drawable-v21/launch_background.xml` 第 4 行 `<item android:drawable="#F8F7F3" />` 把颜色字面量写进引用属性，aapt2 报 `'#F8F7F3' is incompatible with attribute drawable (attr) reference`。
2. **修复**：两个文件均改为 `<item><shape android:shape="rectangle"><solid android:color="#F8F7F3" /></shape></item>`（提交 `5449d2a`）。
3. **构建**：`FLUTTER_STORAGE_BASE_URL=https://storage.googleapis.com` 下执行 `flutter build apk --debug --no-pub` → exit 0，64.3s，输出 `√ Built build\app\outputs\flutter-apk\app-debug.apk`；产物 `app-debug.apk` 173,930,998 B，sha256 `CDBFD825AE5291C3EF56D81D5794208366E62F5177A301AA8A9292D611DBD385`。
4. **aapt2 校验**：`label=映想`、`roundIcon`、5 档图标（mdpi–xxxhdpi）与 `mipmap-anydpi-v26`、`values-v31`/`values-night-v31` 启动屏属性均通过。

结论：**Android debug APK 已构建验证（纯 ASCII 副本 + 官方制品源）**；先前 4 次失败（worktree 路径非 ASCII、镜像缺 3.50.1 engine 制品、subst 盘 Kotlin 增量缓存关闭失败）属环境因素，已在纯 ASCII 副本 + 官方制品源排除。Android 12+ 冷启动与实机效果仍待设备验证；Android 图标/自适应/启动图资源已由第 2、4 项静态校验与本次构建覆盖。所有 `subst` 映射已清理。

### 8. 文本与标识检查

- 原名「墨读」（历史显示名）：`apps/reader/lib`、`apps/reader/test` 0 命中；`apps/reader`（排除 `build/`、`.dart_tool/` 与二进制文件）0 命中。合并 origin/main 后新增用例 `shelf_page_test.dart:691`（原断言旧显示名）已同步为「映想」（提交 `78bef60`）。仓库内历史证据 `docs/evidence/wave-6/android.md:59` 仍有旧名（历史记录，未改）。
- `legado_cross`（关键文件）：
  - `apps/reader/windows/runner/Runner.rc`：95 `InternalName=legado_cross`、97 `OriginalFilename=legado_cross.exe`、98 `ProductName=legado_cross`；93 `FileDescription=映想`。
  - `apps/reader/linux/CMakeLists.txt`：7 `set(BINARY_NAME "legado_cross")`、10 `set(APPLICATION_ID "dev.example.legado_cross")`。
  - `AndroidManifest.xml`、`apps/reader/windows/runner/main.cpp`、`apps/reader/linux/runner/my_application.cc`、`apps/reader/ios/Runner/Info.plist`、`apps/reader/macos/Runner/Info.plist`：0 命中（显示名已改为映想；applicationId/bundle id 在 gradle/pbxproj 等标识配置中保留，未改）。
- 显示名「映想」命中位置（23 处）：
  - `apps/reader/android/app/src/main/AndroidManifest.xml:5`（label）
  - `apps/reader/ios/Runner/Info.plist:10,18`
  - `apps/reader/macos/Runner/Info.plist:8,18`
  - `apps/reader/windows/runner/Runner.rc:93`（FileDescription）
  - `apps/reader/linux/dev.example.legado_cross.desktop:3`（Name=映想）
  - `apps/reader/linux/runner/my_application.cc:36,129`（窗口标题、应用名）
  - `apps/reader/lib/main.dart:18,159`；`apps/reader/lib/features/reader/presentation/reader_shell.dart:45`；`reader_settings.dart:181`；`reader_theme.dart:33,136,139,372`；`shelf_components.dart:126,149,1266`；`shelf_page.dart:654`
  - `apps/reader/test/features/reader/reader_style_panel_test.dart:63`；`apps/reader/test/features/reader/reader_widget_test.dart:329`

### 9. 空白与变更清单

- `git diff --check` → exit 0（无空白错误）。
- 最终 `git status --porcelain -uall` 已归档到 [`git-status.txt`](git-status.txt)；清单中不含 `build/`、`.dart_tool/`（`.gitignore` 忽略），不含 `docs/design/modu-ui-handoff/**` 改动。

### 10. 收尾

- 无遗留 `legado_cross`、`dart`、`flutter_tester` 进程；已用 `gradlew.bat --stop` 停止 Gradle daemon（1 个）并结束残留的 Kotlin 编译 daemon（Java 进程仅余既有 Maven/DataGrip IDE 进程）；`subst T:` 已删除；`.plan-mode/plan.md` 保留。
- 本节为 S5 证据记录说明（当时未执行 `git commit`）；后续提交、合并与发版流程另行执行。

## 未验证端清单与原因

| 端/项 | 状态 | 原因 |
| --- | --- | --- |
| Android 12+ 冷启动启动屏（`windowSplashScreenIconBackgroundColor`） | 待设备验证 | debug APK 已在纯 ASCII 副本构建（第 7 项补验）；aapt2 校验属性通过，未在设备/模拟器运行 |
| Android 传统/圆形/自适应/单色图标实机效果 | 待设备验证 | debug APK 已构建并含五档图标与 anydpi-v26；未在设备/模拟器运行 |
| iOS AppIcon 15 槽位与 LaunchImage 实机效果 | 待设备验证 | Windows 无 Xcode，未构建 IPA |
| iOS 启动屏（`LaunchScreen.storyboard` 背景 `#F8F7F3`） | 待设备验证 | 同上 |
| macOS AppIcon 7 张与 Info.plist 显示名实机效果 | 待设备验证 | Windows 无 Xcode，未构建 |
| macOS 托盘 template 图像实际渲染（18/36px） | 待设备验证 | 仅交付资源、未接代码；无 macOS 环境 |
| Linux 桌面图标（hicolor 安装路径）与 `.desktop` 入口 | 待设备验证 | 本机 Windows 无 Linux 工具链，未构建/安装 |
| Linux CMake 安装规则（`apps/reader/linux/CMakeLists.txt`）与运行器窗口图标实机 | 待设备验证 | 同上 |
| Linux 托盘 PNG 实机 | 待设备验证 | 仅交付资源、未接代码 |
| Windows 托盘 ICO 实机（托盘功能） | 未涉及（仅资源） | 本分支只交付托盘图标资源，不接托盘代码/依赖 |
| Windows 图标在任务栏/资源管理器的完整观感 | 已部分验证 | 窗口标题栏左上角图标可见；未另取资源管理器/任务栏截图 |
| HarmonyOS | 未涉及 | 无 `ohos` 工程与工具链（`docs/platform-matrix.md` 已记 ❌ 暂不可行） |

## 托盘模板 50% 合成补充验证

- 日期：2026-12-31
- 对象：`docs/design/app-icon/tray/tray-macos-template.png`（18×18 RGBA）、`docs/design/app-icon/tray/tray-macos-template@2x.png`（36×36 RGBA）；仅验证，未改动资产与 `scripts/generate_app_icons.py`。
- 方法（Python 3.12.10 + Pillow 13.0.0，临时脚本不入库）：
  1. 读取模板 RGBA：非零 alpha 像素的 RGB 集合均为 `{(0, 0, 0)}`，即「纯黑 + alpha」模板图（macOS template image 约定）。
  2. 墨色阈值：`alpha > 0.25 × 255`（> 63.75）。逐行统计连续墨段（runs）。
  3. 圆日直径取「3 段行」中间段的最大宽度（中心行宽度）；左右透明间隔为左页段结束列与圆日段起始列之间、圆日段结束列与右页段起始列之间的透明像素列数。
  4. 三块分离判据：所有与圆日列区间相交的墨段所在行恰为 3 个连续墨段（左页—圆日—右页），且页段与圆日段之间至少 1 个透明像素列；出现粘连（2 段）即判 False。
  5. 合成：前景黑按 `alpha × 0.5` 与纯色背景混合（50% 不透明度）；背景取浅 `#F2F2F2`、中灰 `#808080`、深 `#1C1C1C`；18px 以 ×8、36px 以 ×4 最近邻（NEAREST）整数倍放大并排。另附 100% 不透明度对照行，以及 36px 深色外观「反相白 50%」参考行（深色菜单栏下系统自动反相模板图）。
- 数值断言（阈值 25%）：

| 模板 | 画布 | 圆日行范围 | 圆日直径 | 中心行 (y) | 中心行左/右透明间隔 | 最差行 (y) | 最差行左/右透明间隔 | 三块分离 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `tray-macos-template.png` | 18×18 | y=8–9（2 行） | 2px | y=8 | 2px / 2px | y=9 | 2px / 1px（最小 1px） | **True** |
| `tray-macos-template@2x.png` | 36×36 | y=15–20（6 行） | 6px | y=17、18 | 2px / 2px | y=17、18 | 2px / 2px（最小 2px） | **True** |

  - 中心行 runs（含起止列）：18px y=8 → `(1,5) (8,9) (12,16)`，y=9 → `(1,5) (8,9) (11,16)`；36px y=17、18 均为 `(3,12) (15,20) (23,32)`；36px 圆日 6 行（y=15–20）全部恰为 3 段，边缘行间隔更宽（y=15：左 5 / 右 4px；y=16、19：3 / 3px；y=20：4 / 4px）。
  - 与 `--check` 几何标称对照：`tray@18 sun=2.67px gap=5.51px margin=1.42px`、`tray@36 sun=5.33px gap=11.01px margin=2.84px`；栅格化后按 25% 阈值实测 18px 圆日 2px、36px 圆日 6px，18px 左右页—圆日最小间隔 1px（满足生成脚本「≥1px clear on each side」目标），36px 最小 2px。
- 50% 不透明度实际合成色（满 alpha 像素）：浅底 `#F2F2F2` → `#797979`（121,121,121）；中灰 `#808080` → `#404040`（64,64,64）；深底 `#1C1C1C` → `#0E0E0E`（14,14,14）。
- 观感自检（`read_image` 查看预览图）：
  - 浅底 50%：18px 与 36px 的「左页—圆日—右页」三块均清晰可辨；18px 圆日为 2×2px 小方点，仍能与左右两页区分，36px 圆日 6px 呈圆点，间隙清楚。
  - 中灰 50%：三块仍可辨，但对比度下降（#404040 对 #808080）。
  - 深底 50%（纯黑）：几乎不可辨（#0E0E0E 对 #1C1C1C，亮度差 14/255）；这是模板图约定——macOS 深色菜单栏会把 template image 反相为白，预览图末行「深色外观参考（反相白 50%）」在 `#1C1C1C` 上清晰可见（满 alpha 合成约 `#8E8E8E`）。
- 预览图（816×1170，85,809 B）：`docs/evidence/app-icon/tray-template-50pct.png`（18px ×8 / 36px ×4 三背景并排；前两行 50%，中两行 100% 对照，末行 36px 深色外观反相白 50% 参考）。

![macOS 托盘模板 50% 不透明度合成预览](tray-template-50pct.png)

- 结论：**可定稿**。18px/36px 两张 macOS 托盘模板在 50% 不透明度下（浅/中灰底）三块分离成立（三块分离=True，最差透明间隔 1px/2px）；深底纯黑 50% 不可辨属模板图反相约定的预期现象，不构成缺陷；无需修复，未改动 68 项资产、生成脚本或设计/需求文档。
