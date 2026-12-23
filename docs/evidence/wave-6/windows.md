# Wave 6 Windows 构建与启动证据

- 日期：2026-12-23
- 环境：Windows 11（10.0.26200，x64）、Flutter 3.50.1（`<USER_HOME>\sdk\flutter-3.50.1\bin\flutter.bat`）、Dart 3.14.0、VS Build Tools 18.5.0
- 构建制品源：清华镜像（沿用本机环境变量 `FLUTTER_STORAGE_BASE_URL=https://mirrors.tuna.tsinghua.edu.cn/flutter`，构建日志确认 "Flutter assets will be downloaded from https://mirrors.tuna.tsinghua.edu.cn/flutter"）
- 工作目录：`apps/reader`
- 结论：**部分验证**——Windows 构建（debug / release）、启动、进程存活、主窗口标题已验证；桌面 GUI 操作清单与 Agent 面板交互已由本轮隔离沙箱自动化补测（第 6 节），正常关窗已在自有沙箱 Release 实例上以 `CloseMainWindow()`（WM_CLOSE）脚本验证通过（第 6 节）；但**仍未有用户人工签字**，且外接 dsh 启用（1236/1235 端口）因并发任务占用风险未验证（见第 4 节）。
- 旧记录订正：第 2 节表格中原写作「正常终止」的两条 `Stop-Process` 记录实为**强制结束进程**，只能证明进程可被终止，**不能作为正常退出 / 关窗证据**，本轮已改标注。

## 1. 构建证据

在 `apps/reader` 目录执行：

```powershell
pwsh -NoProfile -File ..\..\scripts\build.ps1 -Platform windows -Mode debug
pwsh -NoProfile -File ..\..\scripts\build.ps1 -Platform windows -Mode release
```

| 模式 | 命令 | 退出码 | 脚本耗时 | 构建产物 | 产物大小 / 时间戳 | 构建日志 |
| --- | --- | --- | --- | --- | --- | --- |
| debug | `pwsh -NoProfile -File ..\..\scripts\build.ps1 -Platform windows -Mode debug` | 0 | 22.1s（flutter 内部输出 `Building Windows application... 18.7s`） | `build/windows/x64/runner/Debug/legado_cross.exe` | 1,162,240 B，2026-12-23 01:25:14（增量构建未重链 exe；同目录 `data` 于 14:33:14 更新、`native_assets.json` 14:30:47、`dartjni.dll` 02:57:53） | `%TEMP%\opencode\w6-debug-build.log` |
| release | `pwsh -NoProfile -File ..\..\scripts\build.ps1 -Platform windows -Mode release` | 0 | 86.1s（flutter 内部输出 `Building Windows application... 82.4s`） | `build/windows/x64/runner/Release/legado_cross.exe` | 90,112 B，2026-12-23 14:34:52 | `%TEMP%\opencode\w6-release-build.log` |

> 构建日志位于 `%TEMP%\opencode\`，为临时日志，不随仓库提交。

### Release 目录关键文件

| 文件 | 大小 | 时间戳 |
| --- | --- | --- |
| `legado_cross.exe` | 90,112 B | 2026-12-23 14:34:52 |
| `flutter_windows.dll` | 21,332,480 B | 2026-11-19 16:07:56 |
| `dartjni.dll` | 57,856 B | 2026-12-23 14:34:46 |
| `data/app.so` | 10,830,808 B | 2026-12-23 14:34:29 |
| `data/icudtl.dat` | 864,880 B | 2026-11-19 16:06:14 |
| `data/flutter_assets/`（含 `AssetManifest.bin`、`FontManifest.json`、`NOTICES.Z` 等） | 目录，14:34:53 更新 | 2026-12-23 14:34:53 |
| **目录合计** | **33,348,885 B（约 31.8 MB）** | — |

## 2. 启动证据

启动方式：直接运行 `build/windows/x64/runner/.../legado_cross.exe`，随后用 PowerShell `Get-Process` 轮询进程状态与窗口信息。

| 项目 | Release | Debug |
| --- | --- | --- |
| 可执行文件 | `apps/reader/build/windows/x64/runner/Release/legado_cross.exe` | `apps/reader/build/windows/x64/runner/Debug/legado_cross.exe` |
| 启动时间 | 14:35:14 | 14:35:51 |
| PID | 62996 | 65896 |
| 存活确认 | 10 秒后仍存活，`HasExited=false` | 5 秒后仍存活，`HasExited=false` |
| 响应状态 | `Responding=True` | `Responding=True` |
| 主窗口标题 | `legado_cross` | `legado_cross` |
| 主窗口句柄 | 8920330（非 0） | 8787782（非 0） |
| 资源占用 | WorkingSet 191.6 MB / Private 178.1 MB / 53 线程 | WorkingSet 357.1 MB / 56 线程 |
| 监听端口 | **无监听端口**（本地服务默认不随启动开启） | `127.0.0.1:60287`（临时高位端口，Flutter debug VM service） |
| 终止方式（**强制结束，非正常关闭**） | `Stop-Process -Id 62996`（强制终止）后 2s 确认进程退出；此记录**不构成正常退出证据** | `Stop-Process -Id 65896`（强制终止）后 2s 确认进程退出；此记录**不构成正常退出证据** |

### 收尾检查

- `Get-Process legado_cross`：无残留进程。
- 近 12 分钟 Application 事件日志：无 `legado_cross` / Application Error / WER 相关事件。
- 未发现崩溃、弹窗或异常退出。
- 首次启动在 `%APPDATA%\dev.example\legado_cross\agent_store\tokens.v1.json` 创建 132 字节文件（仅记录路径与大小，未读取内容）；未开启本地服务。

> Debug 实例的 `127.0.0.1:60287` 为 Flutter debug VM service 的临时高位端口，不是 App 本地服务端口；Release 实例无监听端口，与"本地服务默认关闭、仅回环监听"的设计一致（见 `AGENTS.md` 与 `docs/roadmap.md`）。

## 3. 已验证项汇总

| 项目 | 状态 |
| --- | --- |
| `scripts/build.ps1 -Platform windows -Mode debug` | 通过（退出码 0，22.1s） |
| `scripts/build.ps1 -Platform windows -Mode release` | 通过（退出码 0，86.1s） |
| Release 启动 / 存活 / 主窗口标题与句柄 / 无监听端口 / 强制终止（`Stop-Process`） | 通过（**非正常退出证据**） |
| Debug 启动 / 存活 / 主窗口标题与句柄 / debug VM service / 强制终止（`Stop-Process`） | 通过（**非正常退出证据**） |
| 无残留进程、无崩溃或 WER 事件 | 通过 |
| 隔离沙箱 Release 实例：书架→阅读→滚动→下一章→返回→Agent 面板→重启持久化 | 通过（脚本自动验证，见第 6 节） |
| 隔离沙箱 Release 实例正常关窗（`CloseMainWindow()` → WM_CLOSE，exitCode 0） | 通过（脚本自动验证，见第 6 节） |
| 外接 dsh 启用（MCP 1236 / 调试 WS 1235 运行中） | 未验证（端口并发占用风险，见第 6 节） |
| 用户人工签字 | 未完成 |

## 4. 未验证项与边界

- **用户人工签字的 Windows GUI 清单仍未完成**（本轮仅做到脚本自动验证，见第 6 节；两者不可互相替代）。清单已按当前三态模式（关闭 / **外接 dsh** / 内嵌 dsh）订正为：
  1. 启动 `legado_cross.exe`（Release 产物）；
  2. 「Agent 接入」面板把接入模式切到**「外接 dsh」**（当前 UI 无"总开关"，三态分段按钮代替），确认 MCP `127.0.0.1:1236` 与调试 WS `127.0.0.1:1235` 为「运行中」，令牌保持遮蔽（勿外传）；
  3. 执行 `pwsh scripts/start-dsh-agent.ps1 -Token <token>`；
  4. 让 dsh 修复弱化书源夹具 `apps/reader/test/fixtures/agent_loopback/source_broken.json`（旧文档写作 `scripts/agent-smoke/source_broken.json`，该路径不存在，`scripts/agent-smoke/` 目录下只有 `mcp-smoke.mjs`，此处已订正）；
  5. 回面板确认草案（`书源草案` 区）已生成并确认保存；
  6. 搜索、加入书架、阅读（外接模式下这些步骤需要可用书源，演示书籍为离线路径）；
  7. 关闭并重启 App 复验书源、草案与阅读进度持久化。
  完整清单见 `docs/evidence/wave-5/l2-dsh-web.md:91-99`（该处仍为旧单开关措辞与旧夹具路径，以本节为准）。
- **正常关窗：脚本验证通过，用户人工点击仍未验证**：旧记录中的 `Stop-Process` 属强制结束，不能替代；本轮已在自有沙箱 Release 实例上发送 `CloseMainWindow()`（WM_CLOSE，等价于点击标题栏关闭按钮）并观测到 311ms 内进程退出、exitCode=0、无残留进程与子进程、1234/1235/1236 前后均无监听（详见第 6 节）。仍未做：用户人工点击观察；原始 `apps/reader/build/windows/x64/runner/Release/legado_cross.exe` 直跑的关窗（该 exe 的数据目录无法用环境变量隔离，未纳入本轮）。
- **外接 dsh 启用（MCP 1236 / 调试 WS 1235「运行中」）未验证**：本轮 22:20:15 实测绑定 1236 返回 `errno 10048`（端口已被并发任务占用），为不干扰同事正在进行的模型验收/既有监听，主动跳过该步，仅在面板「关闭」态做了取证（第 6 节步骤 8/9）。面板「外接 dsh」逻辑另有 `test/features/reader/agent_integration_panel_test.dart` 覆盖。
- 未在 Release 产物上做 GUI 操作：Release exe 的数据目录由 `SHGetKnownFolderPath(RoamingAppData)` 决定（`path_provider_windows` 的 `getApplicationSupportPath`），**环境变量 `APPDATA` 不生效**，直接运行会写入真实 `%APPDATA%\dev.example\legado_cross`；本轮因此使用临时目录工程副本 + 注入的数据根目录（详见第 6 节"隔离方式"），**该入口与旧记录的 Release/Debug exe 直跑不是同一入口，数据也不共享**。
- 未测试外接模式下 dsh 真实联动（草案确认、搜索、加书架）：按本轮范围不调用任何模型、不使用用户凭据；面板逻辑目前另有 `test/features/reader/agent_integration_panel_test.dart` 覆盖。
- 未对 release 产物做签名/安装包验证；本文件仅覆盖 `build\windows\x64\runner\Release` 目录形态。

## 5. 已知限制（与 `docs/platform-matrix.md`、`docs/roadmap.md` 一致）

- 应用标识 / 窗口标题为 `legado_cross`，CompanyName 为占位 `dev.example`，默认图标为占位，发布前需替换。
- 本地服务（MCP `1236`、调试 WS `1235`、Web API `1234` 未实现）默认不随启动开启，需在面板中手动启用。
- JS 规则为桩（`JsEvaluator`，`eval_js` 不支持）；`proxy`/`dnsIp` 不支持；MCP 无 SSE / Resources / notifications；本地服务仅回环监听。

> 其他平台（iOS / macOS / Linux / HarmonyOS）本轮未构建，静态配置核对见 `docs/evidence/wave-6/not-built-platforms.md`；截图归档规范见 `docs/evidence/wave-6/screenshots/README.md`。

## 6. 隔离沙箱自动化 GUI 验收（2026-12-23，**脚本自动，非人工签字**）

### 6.1 环境与隔离方式

- 环境：Windows 11（10.0.26200，x64）、Flutter 3.50.1、VS Build Tools 18.5.0。工作目录为**临时沙箱工程副本** `%TEMP%\opencode\w6-win-gui\reader`（从 `apps/reader` robocopy，排除 `build/`、`.dart_tool/`、`*.pdb`；仅副本的 `pubspec.yaml` 追加 `integration_test` 开发依赖）。`apps/reader` 源码、`apps/reader/build/windows/x64/runner/Release/legado_cross.exe` 原产物、README/roadmap/platform-matrix 均未改动。
- 为什么不能直接用原 Release 产物做隔离：`path_provider_windows` 的 `getApplicationSupportPath` 走 `SHGetKnownFolderPath(RoamingAppData)`，**环境变量 `APPDATA` 不生效**；直跑原 exe 会写入真实 `%APPDATA%\dev.example\legado_cross`。
- 隔离做法：沙箱副本内新增测试入口（`integration_test/windows_gui_acceptance_test.dart`、关窗探测入口 `lib/main_sandbox_close.dart`），在调用**未修改的 `app.main()`** 之前把 `PathProviderPlatform.instance` 替换为 `SandboxPathProvider`，使支持目录、临时目录、书库、设置、`agent_store` 全部落在 `%TEMP%\opencode\w6-win-gui\appdata`（或 `appdata-close`）内。
- 隔离核对：运行前后 `%APPDATA%\legado_cross`、`%LOCALAPPDATA%\legado_cross`、`%LOCALAPPDATA%\dev.example` 均不存在（未被创建）；沙箱目录内出现 `reader_store`、`agent_store` 写入（见 `screenshots/windows/gui-evidence-first.json`、`gui-evidence-restart.json` 的 `sandboxFiles`）。全程不调用模型、不启用内嵌 dsh、不使用用户凭据/真实书架、不占用 1234/1235/1236（步骤 8 主动跳过）。

### 6.2 执行方式

```powershell
# 在沙箱副本目录执行；first 用空沙箱启动，restart 复用同一沙箱数据（模拟重启）
flutter test integration_test/windows_gui_acceptance_test.dart -d windows `
  --dart-define=SANDBOX_ROOT=%TEMP%\opencode\w6-win-gui\appdata `
  --dart-define=SHOT_DIR=%TEMP%\opencode\w6-win-gui\shots --dart-define=GUI_PHASE=first
# 结束后同命令改 GUI_PHASE=restart
```

- 窗口：真实 Windows 窗口 1280×720（`windows/runner/main.cpp` 默认），引擎渲染内容区 1264×681 逻辑像素（dpr=1.0），主窗口标题 `legado_cross`。交互由 `WidgetTester.tap/dragFrom` 注入本测试进程的输入管线，只作用于本测试实例窗口，不使用全局键鼠、不抢用户焦点。
- **截图来源（重要）**：`RenderView.debugLayer as OffsetLayer` → `toImage()` → PNG，即 **Flutter 渲染树离屏纹理**，**不是** OS 窗口截图（PrintWindow/BitBlt/桌面截屏）。优点是不会有 GPU 黑屏，逐张校验（尺寸、平均亮度、黑屏像素占比、颜色数）均通过（meanLuma 19.9–237.2、blackRatio 0、distinctColors 119–1314）且人工目视核对内容；局限是它不含原生窗口边框/标题栏，**不能当作"原版真机窗口人工验收截图"**。
- 框架层说明：本机 `testWidgets` 收尾报 `A SemanticsHandle was active at the end of the test.`（最小空测试同样复现，来源为 Windows 引擎在测试中途开启平台语义），已在测试入口预持一个句柄规避；属测试框架/环境层，非产品缺陷。

### 6.3 逐项结果

| # | 步骤 | 结果 | 证据 |
| --- | --- | --- | --- |
| 1 | 首次启动（空沙箱）显示空书架与「加入演示书籍 / 添加书源 / Agent 接入」 | 通过 | `screenshots/windows/01-shelf-empty.png` |
| 2 | 点「加入演示书籍」后出现《灯下拾页》《纸页上的星图》（离线可读） | 通过 | `screenshots/windows/02-shelf.png` |
| 3 | 点《灯下拾页》打开阅读页第一章（第 1/5 章；1280 宽 `auto`→滚动模式） | 通过 | `screenshots/windows/03-reader.png` |
| 4 | 正文滚动（拖动）：偏移 0 → 138.2（`maxScrollExtent` 138.2，滚到底） | 通过 | `screenshots/windows/04-reader-scrolled.png` |
| 5 | 点「下一章」进入第二章（第 2/5 章） | 通过 | `screenshots/windows/05-reader-next-chapter.png` |
| 6 | 点「返回书架」后出现「继续阅读」卡片 | 通过 | `screenshots/windows/06-shelf-continue.png` |
| 7 | 「Agent 接入」面板默认「关闭」态：MCP / 调试 WS 均「已停止」，两枚令牌显示为遮蔽圆点（未点查看/复制/轮换） | 通过 | `screenshots/windows/07-agent-panel.png` |
| 8 | 切到「外接 dsh」并确认 MCP / 调试 WS「运行中」 | 第一轮未验证（1236 被占）→ **已补测通过**（端口 0 临时分配，见 §7） | `screenshots/windows/08-agent-external.png`、`gui-evidence-ephemeral-first.json` |
| 9 | 切回「关闭」并确认服务停止 | 第一轮未验证 → **已补测通过**（见 §7） | `screenshots/windows/09-agent-off.png`、`gui-evidence-ephemeral-first.json` |
| 10 | 面板滚到底部「书源草案」区显示空态提示（未调用模型，无草案） | 通过 | `screenshots/windows/10-agent-drafts.png` |
| 11 | 重启（新进程）：自动恢复上次会话（第 2/5 章）→ 返回书架：两本书与进度保留、「继续阅读」卡片在 | 通过 | `screenshots/windows/11-after-restart.png` |
| 12 | 重启后点「继续阅读」→ 第 2/5 章 | 通过 | `screenshots/windows/12-resume-reader.png` |
| 13 | 接入模式持久化：重启后面板仍为「关闭」 | 通过 | `screenshots/windows/gui-evidence-restart.json` |
| 14 | 正常关窗（自有沙箱 Release 实例，`CloseMainWindow()`） | 通过 | `screenshots/windows/close-window-probe.log` |

> 第一轮序号 08/09 缺号（步骤 8/9 未验证、未取图），已于第二轮补测并归档（见 §7）。逐步机器日志见 `screenshots/windows/gui-evidence-first.json`、`gui-evidence-restart.json` 与 `gui-evidence-ephemeral-first.json`。

### 6.4 关窗流程（沙箱 Release 实例）

- 构建：沙箱副本 `flutter build windows --release -t lib/main_sandbox_close.dart --dart-define=SANDBOX_ROOT=...` → 沙箱 `build/windows/x64/runner/Release/legado_cross.exe`（90,112 B）。
- 启动：`Start-Process` 拉起，约 1.5 s 出现主窗口 `hwnd=24973368`、标题 `legado_cross`；运行中沙箱目录出现 `agent_store\tokens.v1.json`（132 B），关闭后出现 `agent_store\drafts.v1.json`（44 B）；真实用户目录快照运行前后一致。
- **正常关闭请求**：`Process.CloseMainWindow()`（向该窗口发 `WM_CLOSE`，等价于点击标题栏 ×）返回 True → **311 ms 内进程退出，exitCode=0**；关闭前后子进程数均为 0；1234/1235/1236 前后均无监听；沙箱内无 `legado_cross.exe` 残留进程。
- 实现说明（**2026-12-23 22:54 更正**）：第一轮此处写的"WM_CLOSE 路径下 Dart 侧 `AppLifecycleListener.onExitRequested` 不会先收到回调"只是依据 `win32_window.cpp` 无 `WM_CLOSE` 分支的**推断，未经观测，已被第二轮实测推翻**（见 §8）。实际机制线索：`apps/reader/windows/runner/flutter_window.cpp:50-62` 的 `FlutterWindow::MessageHandler` 在转交 `Win32Window::MessageHandler` 之前先调用 `flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam, lparam)`，引擎接管 `WM_CLOSE` 后回调 Dart 的 `onExitRequested`；实测关窗时标记按 `onExitRequested:before-close-runtime` → `closeRuntime:begin` → `closeRuntime:future-returned`（服务已停止）→ `onExitRequested:after-close-runtime` 顺序写入，随后进程退出。未观测到崩溃、弹窗或 WER 事件。
- 局限：Alt+F4 / 系统关机等其它关闭路径未测；用户亲自点击观察未做；原始 `apps/reader` 的 Release 产物直跑未测（不可隔离）。

### 6.5 本轮未验证项与确切障碍

- **步骤 8/9（外接 dsh 启用与切回）**：第一轮（22:20:15）实测绑定 1236 返回 `SocketException ... errno = 10048`（端口已被并发任务占用），同时段同事的真实模型验收正在本机运行，为不影响其验收与既有监听，第一轮跳过该步。**第二轮已用端口 0 临时分配在独立沙箱补测通过（不占用/不探测 1235/1236），见 §7。**
- **内嵌 dsh 模式**：按本轮范围不启用（Wave 7 另有本地 stub 自动化验收）。
- **书源草案确认保存（人工清单第 5 步）**：未调用模型 → 无草案，仅验证空态提示；草案卡片「确认 / 验证 / 取消」流程未验证。
- **分页模式的左右点击翻页与页码标签**：1280 宽桌面窗口 `auto` 解析为滚动模式；本轮覆盖滚动、章节切换与章节标签，未切到分页模式。
- **搜索 / 添加书源 / 导入书源**：需可用书源或联网，未在本轮范围。
- **用户人工签字与"原版真机窗口截图"**：未完成；第 6 节全部为脚本自动证据，不能替代人工验收。

## 7. 第二轮补测：外接 dsh 启停（端口 0 自动分配，2026-12-23 22:47–22:50）

> 本节为追加记录，用于补齐第 6 节步骤 8/9。**仅验证 App 自身服务（MCP / 调试 WS）的启动与停止**，不声称连接了任何外部 dsh 客户端，不调用模型；全程未触碰 1234/1235/1236，未探测任何非自有进程端口。

### 7.1 环境、代码快照与与原 Release / 第一轮的差异

- 新建独立临时沙箱 `%TEMP%\opencode\w6-win-gui-r2\reader`（22:42 从 `apps/reader` robocopy，排除 `build/`、`.dart_tool/`、`*.pdb`）；`apps/reader` 源码、原 Release 产物 `apps/reader/build/windows/x64/runner/Release/legado_cross.exe` 均未改动。
- 主工程源码唯一需要说明的是**临时副本内的三处注入**（均只在 `%TEMP%` 副本中，不进入仓库）：
  1. `lib/app/app_runtime.dart`（构造 `ServiceHost` 处）：从 `--dart-define=SANDBOX_MCP_PORT` / `SANDBOX_WS_PORT` 读取端口，非空且可解析时分别作为 `McpServerConfig(port: ...)` 与 `DebugWsConfig(port: ...)` 传入（本次均传 `0`）；未传 define 时仍为原默认 `1236` / `1235`。构造后仅打印 `SANDBOX_HOST_CONFIG mcpConfigPort=… debugWsConfigPort=…`（无令牌）。用途依据：`lib/services/mcp/mcp_config.dart:4-6` 与 `debug_ws_config.dart:6` 的注释已写明「`0` 表示由系统分配临时端口（测试用）」。
  2. `lib/main.dart`：仅新增关窗标记 `_sandboxMark(event)`（追加写一行本地 ISO 时间 + pid + 事件名到 `SANDBOX_MARKER_FILE`），不改回调结构、业务逻辑或退出返回值（详见 §8）。
  3. `lib/main_sandbox_close.dart`：沙箱测试入口，在调用未修改的 `app.main()` 之前把 `PathProviderPlatform.instance` 换成 `SandboxPathProvider(root)`，root 取自运行环境变量 `SANDBOX_ROOT`。
- 与第一轮（§6）的差异：第一轮 `ServiceHost` 用默认固定端口 1236/1235（未注入）；本轮测试装配显式注入 `port: 0`（为了不在 1236 被并发任务占用时争抢端口）。域逻辑、UI 代码与当前仓库一致，未改。
- 面板端点文本差异（如实标注）：因注入端口为 0，`08`/`09` 截图中的端点为系统分配后的 `http://127.0.0.1:63559/mcp`、`ws://127.0.0.1:63560`；切回关闭后端点退回配置值 `http://127.0.0.1:0/mcp`、`ws://127.0.0.1:0`（原版会显示 `:1236` / `:1235`）。这是测试装配差异，不是产品行为。

### 7.2 执行方式

```powershell
# 在沙箱副本目录（%TEMP%\opencode\w6-win-gui-r2\reader）执行
flutter test integration_test/windows_gui_acceptance_test.dart -d windows `
  --dart-define=SANDBOX_ROOT=<沙箱>\appdata-ephemeral --dart-define=SHOT_DIR=<沙箱>\shots-ephemeral `
  --dart-define=GUI_PHASE=first --dart-define=EXTERNAL_MODE=ephemeral `
  --dart-define=SANDBOX_MCP_PORT=0 --dart-define=SANDBOX_WS_PORT=0
```

- 结果：`00:33 +1: All tests passed!`（exit=0）；日志首行 `SANDBOX_HOST_CONFIG mcpConfigPort=0 debugWsConfigPort=0` 确认配置未回退到固定端口。
- 端口观测口径：只查询**本测试进程自身 pid** 的 TCP LISTEN（`Get-NetTCPConnection -State Listen -OwningProcess <ownPid>`，仅取 `127.0.0.1`/`::1`），不探测其它进程或其它端口。

### 7.3 逐项结果（本进程 pid=47152）

| 观察点 | 面板选中 | MCP / 调试 WS 状态 | 本进程回环监听端口 | 结论 |
| --- | --- | --- | --- | --- |
| 点击「外接 dsh」前（关闭态） | 关闭 | 已停止 / 已停止 | `127.0.0.1:63461`（1 个；`flutter test` 下 Dart VM service 自身端口，非应用服务） | 基线 |
| 实点「外接 dsh」后 | 外接 dsh | **运行中 / 运行中** | 基线 + `127.0.0.1:63559`、`127.0.0.1:63560`（**新增 2 个临时回环端口**；不含 1234/1235/1236） | **通过** |
| 实点「关闭」后 | 关闭 | 已停止 / 已停止 | 仅 `127.0.0.1:63461`（新增端口全部消失） | **通过** |

- 证据：`screenshots/windows/08-agent-external.png`（外接 dsh 选中、「运行中」×2、新增端点 :63559/:63560、令牌保持遮蔽圆点）、`screenshots/windows/09-agent-off.png`（关闭选中、「已停止」×2，端点回到配置值 :0，令牌保持遮蔽）、`screenshots/windows/gui-evidence-ephemeral-first.json`（`ports-before-external`、`step8-外接dsh运行中`、`step9-切回关闭` 及全部步骤机器记录）。
- 截图来源同 §6.2（Flutter `RenderView.debugLayer as OffsetLayer` → `toImage()` 离屏渲染纹理，非 OS 窗口截图）；`08` 为 1264×681、meanLuma≈22.4、非黑屏（暗色主题下按采样 darkRatio≈0.5 属正常），`09` 与同一次运行的未启用面板图字节一致（`ADBC47F0…BD746`），已目视核对状态文字。
- 边界说明：本轮验证的是「点外接 dsh → App 在本机回环临时端口启动 MCP 与调试 WS → 点关闭 → 两服务停止并释放端口」；**未**连接任何外部 dsh 客户端、未做带令牌握手/工具调用/模型调用，也未点「内嵌 dsh」。

## 8. 第二轮补测：正常关窗（`CloseMainWindow` → `onExitRequested` 回调）标记实测（2026-12-23 22:53–22:54）

> 目的：§6.4 原「WM_CLOSE 不回调 Dart onExitRequested」是未经观测的推断。本节在**独立沙箱 Release 实例**中用可观测的时间戳标记实测关窗链路。

### 8.1 被测产物与注入点

- 在 `%TEMP%\opencode\w6-win-gui-r2\reader` 执行 `flutter build windows --release -t lib/main_sandbox_close.dart --dart-define=SANDBOX_MCP_PORT=0 --dart-define=SANDBOX_WS_PORT=0`（exit=0，81.1 s）→ 沙箱 `build\windows\x64\runner\Release\legado_cross.exe`（90,112 B，sha256 `CACA77AE0B617D7AB2B8D633CED98D4479F3A28E583AF0F698150A00B317FA39`）。**不是**原 Release 产物。
- 主入口/回调/runner 逻辑未改，仅在 `lib/main.dart` 的现有 `AppLifecycleListener(onExitRequested: _handleExitRequested)` 与 `_closeRuntime()` 路径内插入只写本地时间戳的标记（内容：ISO 时间 + pid + 事件名，不含任何用户可识别信息），写入运行环境变量 `SANDBOX_MARKER_FILE` 指定的临时文件：
  - `startup:exit-listener-registered`（构造 `AppLifecycleListener` 后）
  - `startup:agent-init-done mode=… mcpRunning=… debugWsRunning=… mcpEndpoint=… debugWsEndpoint=…`
  - `onExitRequested:before-close-runtime` / `onExitRequested:after-close-runtime`（回调内，`await _closeRuntime()` 前后）
  - `closeRuntime:begin` / `closeRuntime:future-returned mcpRunning=… debugWsRunning=… mcpPort=… debugWsPort=…`（`await widget.runtime.close()` 前后）
- 沙箱启动：`Start-Process` 拉起沙箱 exe，运行时环境变量 `SANDBOX_ROOT=<临时目录>`、`SANDBOX_MARKER_FILE=<临时目录>\marker.log`；仅操作该自有 pid 窗口。
- 两个变体（`close-window-probe-r2.ps1`）：
  - `probe-off`：空沙箱目录（默认 off）。
  - `probe-external`：预先在临时沙箱写入已保存模式 `support\reader_store\reader.agent.v2_fadd6c415ecd96bd.json`（73 B，内容 `{"k":"reader.agent.v2","v":"{\"schemaVersion\":2,\"mode\":\"external\"}"}`，该文件名由 `FileReaderStorage` 规则算出），使启动时处于外接模式（端口仍由注入的 0 分配为临时端口）。

### 8.2 实测结果

| 变体 | pid | 启动标记 | 关窗前自有监听 | `CloseMainWindow()` 后标记时序 | 进程退出 | 退出后监听 |
| --- | --- | --- | --- | --- | --- | --- |
| off | 68536 | 22:54:11.769 `exit-listener-registered`；22:54:11.782 `agent-init-done mode=off mcpRunning=false debugWsRunning=false` | 无 | `before-close-runtime` 22:54:16.161422 → `closeRuntime:begin` 16.163445 → `future-returned`（mcp=false ws=false mcpPort=0 debugWsPort=null）16.177774 → `after-close-runtime` 16.187557 | 自然退出，231 ms，exitCode=0，`killed=false` | 无 |
| external | 38096 | 22:54:18.500 `exit-listener-registered`；22:54:18.525 `agent-init-done mode=external mcpRunning=true debugWsRunning=true mcpEndpoint=http://127.0.0.1:58669/mcp debugWsEndpoint=ws://127.0.0.1:58670` | `127.0.0.1:58669`、`127.0.0.1:58670`（2 个临时端口，不含 1235/1236） | `before-close-runtime` 22:54:22.209071 → `closeRuntime:begin` 22:54:22.211659 → `future-returned`（mcp=false ws=false mcpPort=0 debugWsPort=null）22:54:22.226824 → `after-close-runtime` 22:54:22.236736 | 自然退出，222 ms，exitCode=0，`killed=false` | 无 |

- 两次 `CloseMainWindow()` 均返回 `True`；窗口标题 `legado_cross`（出现耗时 0.85 s / 1.03 s）。
- 结论：正常关窗（`WM_CLOSE`）**确实**回调 Dart `onExitRequested` → `_closeRuntime()` → `runtime.close()` 返回（外接模式两服务已停止）→ 返回 `AppExitResponse.exit` → 进程自然退出。**§6.4 原先"不回调"的推断不成立，已更正**；客观机制线索见 `apps/reader/windows/runner/flutter_window.cpp:50-62`（`MessageHandler` 先调用 `flutter_controller_->HandleTopLevelWindowProc`）。本结论来自可观测实测，未修改正式源码或 runner，未做引擎分发文件的反编译核查。
- 证据：`screenshots/windows/close-window-probe-r2.log`（完整输出与标记原文）、`close-window-probe-r2.json`（结构化记录，路径已替换为 `<TEMP>`）、`close-window-probe-r2.ps1`（探测脚本）。
- 局限：只覆盖自有沙箱 Release 实例的 `Process.CloseMainWindow()`（等价点击标题栏 ×）；未测 Alt+F4 / 任务管理器 / 系统关机等其它路径；不构成原版 Release 或用户人工关窗验收。

### 8.3 第二轮清理

- 探测进程均已自然退出（`killed=false`），无残留 `legado_cross.exe`；临时目录 `%TEMP%\opencode\w6-win-gui-r2` 在取证归档后删除（截图为归档副本）。未改动任何用户数据、未提交 git。

## 9. 第三种补测：内嵌（embedded）模式真实 UI 初始化后正常关窗（`CloseMainWindow`）实测（2026-12-23 23:21）

> 目的：补齐 §8 未覆盖的「内嵌 dsh 实际运行中的 GUI 关窗」。独立临时沙箱 Release 实例，预置 `embedded` 模式，加载只读离线官方 runtime，不调用模型、不访问外网。

### 9.1 环境与沙箱（均为临时副本，非仓库源码/产物）

- 代码：`%TEMP%\opencode\w6-win-embedded-probe\reader`（`apps/reader` 的 robocopy 副本）；`flutter build windows --release -t lib/main_sandbox_close.dart --dart-define=SANDBOX_MCP_PORT=0 --dart-define=SANDBOX_WS_PORT=0`（exit=0，113.7 s）→ 沙箱 `build\windows\x64\runner\Release\legado_cross.exe`（90,112 B，sha256 `3AAEA505FFE897E171750BCC3B83FECFA53626ECD3B0FF62AB6F4B19137EADA3`）。**不是**仓库 Release 产物。
- 副本内差异（正式源码未改）：① `lib/app/app_runtime.dart` 读取 `SANDBOX_MCP_PORT`/`SANDBOX_WS_PORT`（本次均为 0，OS 分配临时回环端口；未设时仍为 1236/1235）；② 新增 `lib/main_sandbox_close.dart`（`PathProviderPlatform` 覆写把 support/tmp 等重定向到 `SANDBOX_ROOT`）；③ `lib/main.dart` 仅在既有 `AppLifecycleListener(onExitRequested)`/`_closeRuntime()` 路径与 `controller.init()` 后追加匿名本地时间戳/状态标记（写入 `SANDBOX_MARKER_FILE`）；④ `runtime_installer_impl.dart` 增加仅在 `SANDBOX_VERIFY_DEBUG` 设置时生效的诊断输出（最终运行未设置、未触发）。
- runtime：仅从 `%TEMP%\legado-wave7\k\data\agent_store\agent_host\runtimes\win-x64\0.3.0-rc.2` 复制 runtime 子树到沙箱 `…\agent_host\runtimes\win-x64\0.3.0-rc.2\`；对照 `assets/dsh/runtime-manifest.json` 复核 11/11 条目 size+sha256 通过（9 个文件，157,808,364 B）；ACL 仅授 `SYSTEM/Administrators/Users` RX（写入被拒，运行后复核仍只读）。最终运行未产生 `downloads` 目录。
- 沙箱数据：`SANDBOX_ROOT=<%TEMP%>\opencode\w6-win-embedded-probe\data`（support = `<root>\support`）。预置 `reader_store\reader.agent.v2_fadd6c415ecd96bd.json`（`mode=embedded`）、`agent_host\config.v1.json`（`baseURL=http://127.0.0.1:60009`、`provider=deepseek-official`、`model=deepseek-v4-flash`、`credentialRef=DEEPSEEK_API_KEY`）、`agent_host\model-credentials.v1.json`（假 key `sk-sandbox-placeholder-…`，非真实凭据）。`127.0.0.1:60009` 为自建空占位 HTTP 服务（返回 503，无模型）。
- 启动环境：白名单 `SystemRoot/windir/SystemDrive/ComSpec/OS/PROCESSOR_ARCHITECTURE/ProgramData/ProgramFiles/ProgramFiles(x86)/PATHEXT/TEMP/TMP/PATH(=C:\Windows\System32;C:\Windows)/SANDBOX_ROOT/SANDBOX_MARKER_FILE`；不含 `APPDATA`/`USERPROFILE`、代理变量、`DEEPSEEK_*`、`LEGADO_DSH_PATH`（禁用 PATH 回退）。

### 9.2 实测结果（app pid 13868，窗口标题 `legado_cross`）

| 阶段 | 观测 |
| --- | --- |
| 启动 → 内嵌就绪 | 23:21:26.949 `startup:main-enter`；27.555 `exit-listener-registered`；**34.151 `agent-init-done mode=embedded embeddedReady=true hostState=ready embeddedError=null installingRuntime=false mcpRunning=true debugWsRunning=true mcpEndpoint=http://127.0.0.1:49787/mcp debugWsEndpoint=ws://127.0.0.1:49788`** |
| 子进程 | `deepseek-harness-sdk-runtime-win-x64.exe` pid **22164**（父 13868）+ `conhost.exe` pid 62588（父 22164）；子进程自身无监听端口 |
| 本 App 监听 | `127.0.0.1:49787`、`127.0.0.1:49788`（owner=13868，均临时端口，不含 1234/1235/1236）；运行中对这两端口独立重绑均失败（端口占用） |
| `CloseMainWindow()`（23:21:44.288793，返回 True） | 44.490114 `onExitRequested:before-close-runtime` → 44.491166 `closeRuntime:begin embeddedHostState=ready` → 44.509835 `agent-state … hostState=closed embeddedReady=false`（阻塞期间 mcp/ws 仍报 true）→ 44.719543 `closeRuntime:future-returned elapsedMs=209 embeddedHostState=closed mcpRunning=false debugWsRunning=false closeError=null` → 44.730623 `onExitRequested:after-close-runtime elapsedMs=239` |
| 退出 | 自然退出，**exitCode=0**，关窗请求到退出 **656 ms**（`killed=false`，未强杀） |
| 退出后 | app pid 13868 不存在；runtime pid 22164 不存在；49787/49788 无监听；两端口独立重绑均 **bound-ok**；1234/1235/1236 无监听；`dsh_home` 在沙箱内创建（`profiles\sdk`、`storages\workspace.json`）；占位模型端点请求数 **0**；真实 `%APPDATA%\legado_cross`、`%LOCALAPPDATA%\legado_cross`、`%LOCALAPPDATA%\dev.example` 运行前后均不存在 |

- 结论：内嵌模式在**真实 runtime 子进程存活、`embeddedReady=true`** 的状态下，正常关窗经 `onExitRequested` → `AppRuntime.close()`（内含 `EmbeddedAgentHost.close()` 终止 dsh 子进程 + 停止 MCP/WS）等待完成后返回 `AppExitResponse.exit`，进程自然退出且两个自有端口释放。
- 证据：`screenshots/windows/close-embedded.json`（脱敏机器记录：白名单键、子进程、监听端口、重绑结果、8 条标记原文）。
- 局限：自有临时副本 Release 实例，非仓库 Release 产物/原版人工关窗；未测 Alt+F4、任务管理器、系统关机、托盘退出、会话/对话进行中关窗；无人工签字；未向 runtime 或占位端点发送 prompt/模型请求。
- 过程说明：沙箱准备阶段只读 ACL 首配仅含 SYSTEM/Administrators，当前非提权进程无法读取 runtime，前两次启动中 `locate()` 未命中而触发产品自动下载尝试（仅产生未完成 `.part`，已连同 `downloads` 目录删除；随后为 `Users` 补授 RX 并复核可读/只读）；修正后的最终运行无下载目录、占位端点 0 请求，runtime 缓存原件未改动。

### 9.3 清理

- 最终探测进程均已自然退出（未强杀），无残留 `legado_cross`/`deepseek-harness-sdk-runtime-win-x64` 进程；占位服务为本次自启（pid 37600）已停止；临时目录 `%TEMP%\opencode\w6-win-embedded-probe` 在取证归档后删除；未改动正式源码、用户数据、未提交 git。