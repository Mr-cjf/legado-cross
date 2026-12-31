# Windows release 构建与启动验证（background-app-update）

- 时间：2027-01-01 03:39–03:46（本地时间）——**修复后代码的最终重建验证**
- worktree：`C:\Users\14023\myproject\legado-cross\.dsh\gitworktree\feature-设计应用图标`
- 分支：`feature/background-app-update`（HEAD `cee1fec111b1871618aa5758dbad40b6e16a033d`，未切分支、未 commit/push、未改 git 跟踪源码）
- 版本源：`apps/reader/pubspec.yaml:19` → `version: 1.0.14+15`
- 工具链：Flutter 3.50.1（stable，revision `ae9b586f34`）/ Dart 3.14.0 / Engine `51379e6df48ea8ee7205623b90fe66491cad8df3`；MSVC BuildTools 18（`MSBuild\Microsoft\VC\v180`）；NuGet 缺失时由 flutter 工具自动下载（日志 `Nuget is not installed. Attempting to download nuget.`）
- 说明：本文档为**最终版**（修复后代码）；上一轮（修复前代码）记录见 §1.2 与 §5 的历史说明

## 1. 构建

### 1.1 最终命令（ASCII 副本执行，exit 0）

工作树路径含中文（`feature-设计应用图标`），按已验证做法复制到纯 ASCII 临时目录执行同一脚本：

```powershell
# 复制（排除 build/.dart_tool/ephemeral；robocopy exit=1 表示成功复制了文件）
robocopy <worktree>\apps\reader %TEMP%\legado-win-build\apps\reader /E /XD build .dart_tool ephemeral
Copy-Item <worktree>\scripts\build.ps1 %TEMP%\legado-win-build\scripts\build.ps1

# 构建
pwsh -NoProfile -File C:\Users\14023\AppData\Local\Temp\legado-win-build\scripts\build.ps1 -Platform windows -Mode release
```

- 展开：`flutter build windows --release --dart-define=APP_VERSION=1.0.14+15`
- 复制：628 个文件（`apps/reader` 下排除 `build`/`.dart_tool`/`ephemeral` 后的全部文件）
- 开始 03:39:11，结束 03:45:15
- 结果：**exit 0**，耗时 **363.9 s**（flutter 自报 `Building Windows application... 356.3s`）
- 输出：`√ Built build\windows\x64\runner\Release\legado_cross.exe`
- 依赖解析：`Resolving dependencies... Got dependencies!`（5 packages have newer versions incompatible with dependency constraints，非致命）
- 警告（非致命，与上一轮一致）：`CMake Warning (dev) ... webview_windows/windows/CMakeLists.txt:34 add_custom_command(TARGET): DEPENDS`（CMP0175）；`warning MSB8029: 中间目录或输出目录无法驻留在临时目录下`（因在 %TEMP% 下构建）
- 构建日志：`%TEMP%\legado-win-release-build-final.log`
- 回拷：`robocopy <copy>\apps\reader\build\windows\x64\runner\Release <worktree>\apps\reader\build\windows\x64\runner\Release /E`（先删除旧目录，再整目录回拷）；后续所有校验与启动均针对回拷后的 worktree 产物
- 临时副本 `%TEMP%\legado-win-build` 在回拷校验后已删除；本文件为回拷后的唯一记录

### 1.2 历史：worktree 中文路径直接构建失败（环境限制，非本次代码引入）

上一轮在 worktree 直接执行 `pwsh -NoProfile -File scripts/build.ps1 -Platform windows -Mode release`：**exit 1**，耗时 **132.7 s**，原始错误：

```
CUSTOMBUILD : error : Unable to read file: C:\Users\14023\myproject\legado-cross\.dsh\gitworktree\feature-锟斤拷锟接︼拷锟酵硷拷锟絓apps\reader\.dart_tool\flutter_build\c47d5d724beb71db1fc69b0bff6723fe\app.dill [C:\...\apps\reader\build\windows\x64\flutter\flutter_assemble.vcxproj]
C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools\MSBuild\Microsoft\VC\v180\Microsoft.CppCommon.targets(254,5): error MSB8066: “...flutter_windows.dll.rule;...flutter_assemble.rule;...\apps\reader\windows\flutter\CMakeLists.txt”的自定义生成已退出，代码为 1。
Invoke-Build: ...\scripts\build.ps1:132 构建失败（退出码 1）
```

根因：`flutter assemble` 传给 MSBuild 自定义生成命令的 `app.dill` 路径按错误代码页解码为乱码，MSBuild 读不到文件。已验证 `subst` 盘符映射无效（Dart 的 `Directory.resolveSymbolicLinksSync()` 会解析回中文真实路径）。属于**构建环境路径编码限制**，与本次代码改动无关。

## 2. 产物清单（回拷后 worktree 目录）

目录：`apps/reader/build/windows/x64/runner/Release/`（共 18 个文件，合计 40625424 字节 ≈ 38.7 MB）

| 相对路径 | 字节 |
| --- | --- |
| `legado_cross.exe` | 123392 |
| `flutter_windows.dll` | 21332480 |
| `webview_windows_plugin.dll` | 477696 |
| `WebView2Loader.dll` | 142264 |
| `dartjni.dll` | 57856 |
| `data/app.so` | 17105880 |
| `data/icudtl.dat` | 864880 |
| `data/flutter_assets/AssetManifest.bin` | 380 |
| `data/flutter_assets/assets/dsh/android-dsh-lock.json` | 334966 |
| `data/flutter_assets/assets/dsh/runtime-manifest.json` | 2630 |
| `data/flutter_assets/FontManifest.json` | 208 |
| `data/flutter_assets/fonts/MaterialIcons-Regular.otf` | 11180 |
| `data/flutter_assets/NativeAssetsManifest.json` | 45 |
| `data/flutter_assets/NOTICES.Z` | 109539 |
| `data/flutter_assets/packages/cupertino_icons/assets/CupertinoIcons.ttf` | 844 |
| `data/flutter_assets/packages/material_ui/shaders/ink_sparkle.frag` | 21784 |
| `data/flutter_assets/shaders/ink_sparkle.frag` | 21784 |
| `data/flutter_assets/shaders/stretch_effect.frag` | 17616 |

- `legado_cross.exe` SHA-256：`9F655BD66C2A86241D13915DDB46F1A32BB05424C34FD8991D9A6F93EB1D1B8A`
- 与上一轮（修复前）产物差异：exe sha256 `30d6d6a0...` → `9F655BD6...`；`data/app.so` 17089496 → 17105880（+16384）；文件数 17 → 18（多出 `dartjni.dll`/`WebView2Loader.dll` 中的一个）；VersionInfo 不变

## 3. exe VersionInfo（`(Get-Item <exe>).VersionInfo`）

| 字段 | 实际值 | 期望 | 结论 |
| --- | --- | --- | --- |
| FileDescription | `映想` | 映想 | ✅ |
| ProductName | `legado_cross` | legado_cross | ✅ |
| FileVersion | `1.0.14+15` | 1.0.14+15（pubspec） | ✅ |
| ProductVersion | `1.0.14+15` | 1.0.14+15（pubspec） | ✅ |
| CompanyName | `dev.example` | — | 记录 |
| InternalName | `legado_cross` | — | 记录 |
| OriginalFilename | `legado_cross.exe` | — | 记录 |
| LegalCopyright | `Copyright (C) 2026 dev.example. All rights reserved.` | — | 记录 |
| 数值版本（FileMajor/Minor/Build/Private） | `1.0.14.15` | 1.0.14+15 → 1.0.14.15 | ✅ |

来源：`apps/reader/windows/runner/Runner.rc:92-99`（FileDescription/ProductName）与 `:75-77`（FILEVERSION/PRODUCTVERSION 取自 `FLUTTER_VERSION*` 宏）。

## 4. 启动验证

脚本：`%TEMP%\launch_verify_final.ps1`（`Start-Process -PassThru` → 等待 9 s → 检查存活/窗口标题 → `PrintWindow` 截图 → `Stop-Process -Force` → 残留进程与事件日志检查）

| 项目 | 实际结果 |
| --- | --- |
| 启动 | pid 45540，03:45:56，工作目录 `...\runner\Release` |
| 9 s 后进程状态 | `HasExited=False`、`Responding=True`、工作集 162.4 MB（**未崩溃**） |
| MainWindowHandle | `79434828`（窗口类 `FLUTTER_RUNNER_WIN32_WINDOW`，visible=True） |
| MainWindowTitle | `映想` ✅ |
| 窗口矩形 | (10,10)-(1290,730)，1280x720（`main.cpp:29` 的 1280x720 初值） |
| 其它顶层窗口 | `MSCTFIME UI`（隐藏）、`Default IME`（隐藏），无错误弹窗 |
| 截图 | `PrintWindow(hwnd, hdc, PW_RENDERFULLCONTENT=2)` 返回 True；文件 `docs/evidence/background-app-update/windows-release.png`（37962 B，1280x720，mtime 03:46:05，sha256 `806b6a8d01f1b1f8c5e30304b70c49fdabea8681807531b74d6706e07152ecea`） |
| 截图内容 | 标题栏「映想」；侧栏「映想 / LEGADO-CROSS READER」、书架/发现/书源/AI 助手；书架页「我的书架 / 你的书架还是空的」；左下角更新入口「检查应用更新 / 发现新版本」已渲染 |
| 结束 | `Stop-Process -Force`；`Get-Process legado_cross` → **无残留进程**（二次确认 residual=none） |
| 崩溃事件 | `Get-WinEvent Application` 最近 2 分钟无 `legado_cross` 相关事件（crashEvents=0） |

### 启动期间产生的数据文件（无独立日志文件）

- `%APPDATA%\dev.example\legado_cross\app_updates\state.json`（442 B，03:45:57 写入）：
  `{"schemaVersion":1,"platform":"windows","version":"1.0.15","build":16,"tag":"preview-cb0aa73","assetName":"legado-cross-windows-x64.zip","assetSize":16813978,"assetSha256":"c900172bb9d34617b84adaa7541c76cb1d5c6166f016b4097dafe5979810de65","receivedBytes":0,"phase":"available","operation":null,"userDownloadAuthorized":false,"retryCount":0,"nextRetryAt":null,"lastCheckedAt":1798745109875,"lastPromptedTag":"preview-cb0aa73","errorCode":null}`
- 同目录 `state.json.bak`（490 B，03:45:57）：上一状态快照（即上一轮启动写入的完整状态，含 `downloadPath`/`partPath` 字段）
- 与上一轮（修复前）对比：本次 `state.json` 为 442 B、无 `downloadPath`/`partPath` 字段（上一轮 490 B 含这两字段）；其余字段一致（`phase: available`、1.0.15/build 16/tag preview-cb0aa73、`receivedBytes: 0`、`retryCount: 0`）
- 说明：release 版启动后确实执行了一次更新检查并落盘状态（`phase: available`），UI 左下角出现「发现新版本」提示，与状态文件一致。

## 5. 结论

- 修复后代码的 Windows release 构建在**纯 ASCII 工程路径**下 exit 0（363.9 s），产物完整（18 文件，40625424 B）。
- exe VersionInfo 与要求完全一致（FileDescription=映想、ProductName=legado_cross、版本 1.0.14+15 / 数值 1.0.14.15）；exe sha256 `9F655BD66C2A86241D13915DDB46F1A32BB05424C34FD8991D9A6F93EB1D1B8A`。
- release exe 可正常启动、进程存活且响应、窗口标题「映想」、UI 正常渲染、无错误弹窗与崩溃事件；结束后无残留进程。
- 启动即完成一次更新检查并写入 `app_updates/state.json`（phase=available，442 B），更新入口 UI 呈现「发现新版本」。
- 上一轮（修复前代码）记录：构建 exit 0（288.7 s，exe sha256 `30d6d6a0...`）；本轮为修复后代码的最终重建，结论一致。

## 6. 未验证项 / 说明

1. **真实自替换与重启链路未验证**：本次只验证到「启动 → 检查到新版本（phase=available）→ UI 提示」。未触发真实下载、解包、替换运行中 exe（Windows 上通常需 pending rename/helper 进程）与重启后版本切换；也没有真实远端资产做端到端下载校验（`assetSize/assetSha256` 仅来自检查接口）。
2. **中文路径构建不可行**：`feature-设计应用图标` 路径下 `flutter build windows` 必失败（见 §1.2）；若 CI/本地要在此类路径构建，需要把工程放到 ASCII 路径或上游修复 flutter assemble 的路径编码。本次成功构建基于源文件逐字节相同的 ASCII 副本，未改动任何跟踪源码。
3. `apps/reader/.dart_tool/flutter_build` 中残留了首次失败构建的中间文件（untracked、被 `.gitignore` 忽略），未清理；不影响回拷后的 Release 产物校验。
4. 启动验证只观察 9 s 窗口，未覆盖长时间运行、内存泄漏、WebView2（AI 助手）首次初始化与 dsh runtime 下载链路。
5. 截图由 `PrintWindow(PW_RENDERFULLCONTENT)` 抓取（当前为活动桌面会话 2560x1440，未使用 CopyFromScreen 回退）；未在无桌面/服务会话下验证。
6. 上一轮日志 `%TEMP%\legado-win-release-build.log`、`%TEMP%\legado-win-release-build-ascii.log` 仍保留；本轮日志为 `%TEMP%\legado-win-release-build-final.log`。
