# Wave 7 · Windows 构建与冒烟证据（历史日志整理）

> **当前离线回归见第 7 节（2026-12-23 23:09–23:11，analyze + 1130×2 全量）；当前 Windows 构建产物证据仍见第 6 节（22:50–22:53 重建，其后生产源码未变）；第 5 节为 22:44–22:49 的 1091×2 测试与首次构建快照；第 1–4 节为历史整理。**

- 整理日期：2026-12-23
- 性质：对当时 `%TEMP%\legado-wave7\` 下实存日志的核对与转述，属于**历史证据整理，不是当下复测**。原始日志位于临时目录、不随仓库提交，且含本机路径与临时调试地址等用户环境信息，**本文不复制原始日志**，只记录可复核的结果字段。
- 时点基线：日志记录的 2026-12-23 19:24–20:28 期间，工作区源码最新修改时间为 20:01:56（`apps/reader/lib/features/reader/presentation/agent_chat/agent_chat_page.dart`），此前 `embedded_agent_gate.dart` 19:57:03、`agent_integration_controller.dart` 19:54:13、`sdk_agent_host.dart` 19:45:33。**整理后工作区仍可能有并行改动，当前代码是否仍保持同样结果未经验证**；本文件不冒充当下验证。
- 关联：[acceptance-k.md](acceptance-k.md)（同日晚 21:05–21:17 的 Dart 集成测试内嵌验收，非打包 exe/GUI）、[windows.md](../wave-6/windows.md)（Wave 6 时点构建/启动记录）、[l2-dsh-web.md](../wave-5/l2-dsh-web.md)（第 5 节 GUI 人工清单）。

## 1. 构建与静态检查

| 日志文件（mtime） | 命令 / 内容 | 输出摘要 | 可支持的结论 |
| --- | --- | --- | --- |
| `build-debug.log`（19:31:32） | `flutter build windows --debug` | `Building Windows application... 29.3s`；`Built build\windows\x64\runner\Debug\legado_cross.exe` | debug 构建成功 |
| `build-release.log`（19:32:50） | `flutter build windows --release` | `Building Windows application... 57.7s`；`Built build\windows\x64\runner\Release\legado_cross.exe` | release 构建成功 |
| `analyze.log`（20:17:18） | Flutter analyze 输出（日志仅含输出） | `Analyzing reader...`；`No issues found! (ran in 3.2s)` | 该时点静态检查无问题 |
| `build-win-debug.log`（20:21:10） | `flutter build windows --debug` | `Building Windows application... 17.7s`；Built debug exe | 再次 debug 构建成功 |
| `build-win-release.log`（20:22:17） | `flutter build windows --release` | `Building Windows application... 56.3s`；Built release exe | 再次 release 构建成功 |

整理时对产物的文件系统核对（`apps/reader/build/windows/x64/runner/`）：

- Debug：`legado_cross.exe` 1,162,240 B，mtime 2026-12-23 01:25:14；`Debug/data/flutter_assets/` 于 20:21:08–20:21:09 刷新。
- Release：`legado_cross.exe` 90,112 B，mtime 14:34:52；`Release/data/app.so` 11,469,784 B，mtime 20:22:15；`Release/data/flutter_assets/` 于 20:22:15–20:22:16 刷新。
- 即 20:21–20:22 的构建更新了 `data/`（含 `app.so`）而 exe 本身未重链、时间戳保持旧值（与 [windows.md](../wave-6/windows.md) 第 1 节记录的增量构建现象一致）。判断构建是否刷新应以 `data/app.so`、`flutter_assets` 时间与日志为准，不能只看 exe 时间。

## 2. 启动与冒烟（进程级，历史）

启动日志（仅证明进程启动，不是 GUI 操作或正常关闭证据）：

- `run-release.out.log` / `run-release.err.log`（19:33:54）：stdout 为空；stderr 记录使用 Impeller 渲染后端（OpenGLESSDF）。
- `run-debug.out.log` / `run-debug.err.log`（19:35:12）：stdout 记录 Flutter debug VM service 临时地址（原文含本机调试信息，不抄录）；stderr 同上为 Impeller 渲染后端。

Release 进程级冒烟 `smoke-release.log`（2026-12-23 20:28:39.5826193 +08:00 → 20:28:50.4838232 +08:00，约 11 秒）记录字段：

| 字段 | 值 | 含义 |
| --- | --- | --- |
| `STARTED_PID` | 63688 | 冒烟启动的进程 |
| `ALIVE` / `RESPONDING` | `True` / `True` | 进程存活、主窗口响应 |
| `TITLE` | `[legado_cross]` | 主窗口标题 |
| `WS_MB` | 160.9 | 工作集约 160.9 MB |
| `CHILD_COUNT` | 0 | 无子进程 |
| `NETSTAT_1234_1236_MATCHES` | 0 | 本地服务端口段（1234–1236）无监听匹配（默认关闭，未启用 Agent 接入） |
| `AGENT_HOST_DIR_EXISTS` | `False` | 默认数据目录下未创建内嵌 Agent 宿主目录（未进入内嵌模式） |
| `REMAIN_COUNT` | 0 | 收尾后无残留进程 |
| `APP_ERROR_EVENTS` | 0 | 未见应用错误事件 |

**口径限制（重要，不得扩大解释）**：

- 该冒烟所用脚本未入库、临时目录中也未保留；从日志只能复核上述字段，无法复核完整操作序列与终止调用。结合当时取证方式，进程收尾采用强制结束（`Stop-Process` 一类），**强制结束不代表正常关闭窗口**。
- 强制结束不经过应用 `AppLifecycleListener(onExitRequested)` → `runtime.close()` → `embeddedAgentHost.close()` 的优雅退出路径。因此 `REMAIN_COUNT=0`、`APP_ERROR_EVENTS=0` 只能说明**强杀后**无残留与无应用错误事件，**不能证明**正常关窗时会停止 MCP/调试 WS、停止内嵌 runtime 子进程并释放 1235/1236 端口。
- 冒烟未做任何 GUI 点击：未切换三态「接入模式」、未复制/轮换令牌、未确认草案、未进入内嵌会话；窗口存活/响应/标题不等于 GUI 验收。Windows 优雅退出与 GUI 人工清单仍为未验证项（清单见 [l2-dsh-web.md](../wave-5/l2-dsh-web.md) 第 5 节，截图规范见 [screenshots/README.md](../wave-6/screenshots/README.md)）。

## 3. 测试日志（历史辅助）

| 日志文件（mtime） | 结果摘要 |
| --- | --- |
| `panel-test.log`（19:26:19） | `test/features/reader/agent_integration_panel_test.dart` 单文件 28 项全部通过（含未初始化时模式选择禁用等用例） |
| `test-default-run1.log`（20:18:14） | 全量 `flutter test`：`+1067 ~1: All tests passed!`（1 项为默认跳过） |
| `test-default-run2.log`（20:18:59） | 全量复跑：`+1067 ~1: All tests passed!` |
| `test-serial-run1.log`（20:20:41） | 全量：`+1067 ~1: All tests passed!` |
| `k-fulltest.log`（21:18:57） | 全量（含 acceptance 相关 skip 计数变化）：`+1067 ~2: All tests passed!` |

- 早期 `test.log`（19:24:25）与 `test2.log`（19:27:30）保留了 panel 测试失败的记录，不作为通过依据；失败原因未在本次整理中进一步判定。
- 测试通过仅是自动化测试层面的记录，不能替代打包产物与 GUI 实测；内嵌真实 runtime + stub 的验证详见 [acceptance-k.md](acceptance-k.md) 与 `logs/k/acceptance-report.json`。

## 4. 结论与未验证边界

该历史时点可支持的结论：

- Windows x64 上 debug/release 构建成功（4 份构建日志）；静态检查无问题（`analyze.log`）。
- Release 打包产物进程级启动后存活、响应、窗口标题正常，无子进程，默认未监听本地服务端口段、未创建内嵌宿主目录，强制结束后无残留、无应用错误事件（`smoke-release.log`）。
- 面板单文件 28 项与全量 1067 项测试通过（测试日志）。

未验证（本文件不得被用来推断这些已满足）：

- 正常关闭窗口的优雅退出清理（停 MCP/WS、停内嵌 runtime 子进程、释放端口、无残留）与 GUI 级退出；
- 三态「Agent 接入」面板与内嵌模式的 GUI 操作（进入内嵌、模型配置、会话、审批/提问、草案确认）；
- 外接 dsh 闭环与真实 dsh GUI 会话（清单见 [l2-dsh-web.md](../wave-5/l2-dsh-web.md) 第 5 节）；
- 真实模型、真实 API Key；
- 正式签名 / MSIX；
- 本整理时点之后的当前代码重跑结果，以及 Android / iOS / macOS / Linux / HarmonyOS 任何结论。

## 5. 22:44–22:49 快照（静态检查 + 1091×2 全量测试 + 首次构建）

- 性质：**该时点快照**，不是 22:49:19 界面调整后的当前构建（第 1–4 节为历史整理，当前构建见第 6 节）。临时日志仅存于独立 `%TEMP%\legado-wave7-current\`，不随仓库提交；本文只记录可复核字段。
- 环境：Flutter 3.50.1（`<USER_HOME>\sdk\flutter-3.50.1\bin\flutter.bat`，Dart 3.14.0）；在 `apps/reader` 运行 analyze/test，在项目根运行 `scripts\build.ps1`（脚本默认 `flutter` 解析到 PATH 首项 3.50.1）。进程内清除 `LEGADO*` 环境变量（开始时未设置）；默认离线测试，未启用 `LEGADO_ACCEPTANCE` / `LEGADO_REAL_ACCEPTANCE`，未使用真实模型、真实数据或 GUI。

| 步骤 | 命令 | 结果 |
| --- | --- | --- |
| 静态检查 | `flutter analyze` | exit 0；`No issues found! (ran in 2.7s)` |
| 全量测试第 1 轮 | `flutter test --reporter expanded` | exit 0；`+1091 ~3: All tests passed!`（34.3s） |
| 全量测试第 2 轮 | `flutter test --reporter expanded` | exit 0；`+1091 ~3: All tests passed!`（33.4s） |
| Windows debug | `pwsh scripts/build.ps1 -Platform windows -Mode debug` | exit 0；`Building Windows application... 18.5s`，Built `build\windows\x64\runner\Debug\legado_cross.exe`（21.7s） |
| Windows release | `pwsh scripts/build.ps1 -Platform windows -Mode release` | exit 0；`Building Windows application... 56.1s`，Built `build\windows\x64\runner\Release\legado_cross.exe`（59.0s） |

- 跳过原因（两轮一致，共 3 项）：`embedded_agent_acceptance_test.dart`（需 `LEGADO_ACCEPTANCE=1`，真实 runtime + 本地 stub）；`embedded_agent_real_model_test.dart`（需 `LEGADO_REAL_ACCEPTANCE=1`，真实模型，默认不联网）；`runtime_locator_test.dart` 的 dsh POSIX PATH 用例（Windows 临时目录盘符冒号与 POSIX PATH 分隔符冲突）。
- `app_exit_test.dart` 两个用例在连续两轮全量中均通过（`真实退出请求回调关闭运行时…`、`dispose 后关闭运行时并取消退出订阅…`），未观察到间歇失败，无需定向重试。
- 产物（`apps/reader/build/windows/x64/runner/`）：
  - `Debug/legado_cross.exe` 1,162,240 B（SHA-256 `C30507731DB69674299671F13FC061C0C3B93A439B0E3A18693935C6812BC32B`，mtime 2026-12-23 01:25:14，增量未重链）；`Debug/data/flutter_assets/` 11 个文件于 22:47:26 刷新，含 `kernel_blob.bin` 96,285,328 B。
  - `Release/legado_cross.exe` 90,112 B（SHA-256 `B0AEDF923F7549C94D3B48DFA679FAD7A86B7A8CDB7377F70812517459F42C78`，mtime 14:34:52）；`Release/data/app.so` 11,469,784 B（SHA-256 `BDAC0219F4BE56B200E8F7BDC5F88598D042A6B97A9F0AADDDD6DB23E46D8F66`，mtime 22:48:38）；`Release/data/flutter_assets/` 10 个文件于 22:48:40 刷新。
- `runtime-manifest.json` 核对（4 份关键位置全部逐字节一致：2630 B，SHA-256 `3105DF0BAECB01DDFF94DE92344C00C4A7DA0DB0BC0B0909E80EFE6A1744EA51`）：`apps/reader/assets/dsh/`、`scripts/dsh/`、`Debug/data/flutter_assets/assets/dsh/`、`Release/data/flutter_assets/assets/dsh/`（另有 `build/flutter_assets`、`build/unit_test_assets` 中间副本亦一致）。
- 源码/测试前后变化：对仓库 764 个 `*.dart,*.json,*.ps1,*.sh,*.md,*.yaml,*.yml`（排除 `build/`、`.dart_tool/`）前后 SHA-256 全量比对，changed=0 / added=0 / removed=0；之后仅追加本节到 `docs/evidence/wave-7/windows-build.md`。
- 与历史 GUI 证据的区别：该快照**未启动 exe、未做进程级冒烟、未做任何 GUI 操作**（按任务要求不启动 GUI），因此不提供新的窗口/进程/优雅退出证据；第 2 节的 `smoke-release.log` 仍只是历史时点的进程级冒烟（且为强制结束，不证明正常关窗清理）。该快照可支持的仅是：当时源码下 analyze 无问题、1091 项自动化测试两轮通过、两次构建成功及产物/manifest 核对；GUI 级退出与人工清单仍未验证。

## 6. 界面调整后重建（当前构建证据，2026-12-23 22:50–22:53 +08:00）

- 性质：**当前构建证据**。背景：上次 22:47–22:48 构建之后，正式 lib 仅更新了 `apps/reader/lib/features/reader/presentation/agent_chat/model_config_dialog.dart` 与 `agent_chat_cards.dart` 两处（明文存储与草案确认提示，文件 mtime 均为 2026-12-23 22:49:19）；界面定向测试已另行通过，本轮不重复运行 analyze/测试/全量验收（完整测试待剩余测试增强结束后另行执行），只重跑构建并核对产物。
- 环境同第 5 节：Flutter 3.50.1；项目根执行 `pwsh scripts/build.ps1 -Platform windows -Mode debug` 与 `-Mode release`；进程内清除 `LEGADO*` 变量，未联网、未运行 GUI/验收/模型。
- 生产源码前后指纹：构建前后对 `apps/reader/lib` 全部 105 个 `*.dart` 计算 SHA-256，changed=0 / added=0 / removed=0（其中 `model_config_dialog.dart` 为 `B4437FC8C9E3A603CC89B358511059A17FAEBF3657D6F112E9D02838E8EB3414`、`agent_chat_cards.dart` 为 `9D6B2BB366975E21DA2E2A22BD63F5E63C95D34AB91EE1E69714C4A40D83C594`，与构建前一致）。

| 步骤 | 命令 | 结果 |
| --- | --- | --- |
| Windows debug（重建） | `pwsh scripts/build.ps1 -Platform windows -Mode debug` | exit 0；`Building Windows application... 19.1s`，Built `Debug\legado_cross.exe`（22.1s） |
| Windows release（重建） | `pwsh scripts/build.ps1 -Platform windows -Mode release` | exit 0；`Building Windows application... 55.8s`，Built `Release\legado_cross.exe`（59.0s） |

- 新改动确已进入产物（与第 5 节快照同路径对比，均非猜测）：
  - `Debug/data/flutter_assets/kernel_blob.bin`：96,285,328 B / SHA-256 `A740576645AA5EC240475B53835F4E42EE14611DFC03673D09C275C2E796E071`（22:47:24）→ 96,282,376 B / SHA-256 `EC77C36A63235A827B43654A02C3F5049FBF1ABFB826754C92454D27230CA556`（22:51:50），大小与哈希均变化。
  - `Release/data/app.so`：11,469,784 B / SHA-256 `BDAC0219F4BE56B200E8F7BDC5F88598D042A6B97A9F0AADDDD6DB23E46D8F66`（22:48:38）→ 11,469,784 B / SHA-256 `F031E65291C4D01613E19EB4737BD02628E1968DD26AF6A6497F783099653EAB`（22:53:09），哈希不同。
  - 哈希变化发生在源文件 22:49:19 修改之后、构建日志 22:51:50/22:53:09 刷新之时，且构建前后 lib 指纹未变，故新产物包含该两处改动。
- 产物路径与大小（`apps/reader/build/windows/x64/runner/`）：
  - `Debug/legado_cross.exe` 1,162,240 B，SHA-256 `C30507731DB69674299671F13FC061C0C3B93A439B0E3A18693935C6812BC32B`（mtime 01:25:14，增量构建未重链 exe，同历史现象）；`Debug/data/flutter_assets/` 于 22:51:50–22:51:52 刷新。
  - `Release/legado_cross.exe` 90,112 B，SHA-256 `B0AEDF923F7549C94D3B48DFA679FAD7A86B7A8CDB7377F70812517459F42C78`（mtime 14:34:52，未重链）；`Release/data/app.so` 11,469,784 B，SHA-256 `F031E65291C4D01613E19EB4737BD02628E1968DD26AF6A6497F783099653EAB`（22:53:09）；`Release/data/flutter_assets/` 于 22:53:10–22:53:11 刷新。
- `runtime-manifest.json`：源 `apps/reader/assets/dsh/`、`scripts/dsh/` 与 `Debug/data/flutter_assets/assets/dsh/`、`Release/data/flutter_assets/assets/dsh/` 四份均 2630 B、SHA-256 `3105DF0BAECB01DDFF94DE92344C00C4A7DA0DB0BC0B0909E80EFE6A1744EA51`，与第 5 节一致未变（`build/flutter_assets` 中间副本亦一致）。
- 边界说明：本轮仅完成构建与产物核对，**不代表实际窗口/GUI 验收**；未启动软件窗口、未做人工操作或优雅退出验证。已有的隔离 GUI/启动证据见 [../wave-6/windows.md](../wave-6/windows.md)，本文件第 2 节历史进程冒烟仍不证明正常关窗清理。

## 7. 最新快照离线回归（当前，2026-12-23 23:09–23:11 +08:00）

- 性质：**当前离线静态分析与全量测试记录**；不重建 Windows 产物（最新构建仍为第 6 节 22:50–22:53 的 Debug/Release）。背景：真实模型验收 harness、`real_acceptance_checks_test.dart` 的 37 项、stub 关闭判定、UI、退出测试均已落地。
- 环境与隔离：`apps/reader` + Flutter 3.50.1；进程内移除所有 `LEGADO*` / `ACCEPTANCE*`、凭据令牌（`GITHUB_TOKEN`、`GITHUB_PERSONAL_ACCESS_TOKEN` 等）、API Key / 模型及代理变量（`BILLION_CONTEXT_PROXY`、`NO_PROXY` 等；仅保留 Flutter 镜像地址变量）；未联网下载、未运行真实模型/验收、未触碰用户私有数据、未启动 GUI。

| 步骤 | 命令 | 结果 |
| --- | --- | --- |
| 离线静态分析 | `flutter analyze --no-pub` | exit 0；`No issues found! (ran in 3.0s)`（外层 5.9s） |
| 全量测试第 1 轮 | `flutter test --no-pub --reporter expanded` | exit 0；`+1130 ~3: All tests passed!`（46.1s） |
| 全量测试第 2 轮 | `flutter test --no-pub --reporter expanded` | exit 0；`+1130 ~3: All tests passed!`（43.8s） |

- 跳过项（两轮一致，共 3 项）：`embedded_agent_acceptance_test.dart`（需 `LEGADO_ACCEPTANCE=1`，真实 runtime + 本地 stub）；`embedded_agent_real_model_test.dart`（需 `LEGADO_REAL_ACCEPTANCE=1`，真实模型，默认不联网）；`runtime_locator_test.dart` 的 dsh POSIX PATH 用例（Windows 临时目录盘符冒号与 POSIX PATH 分隔符冲突）。
- 实际执行核对：`app_exit_test.dart` 两项（真实退出请求回调关闭运行时、dispose 后取消退出订阅）两轮均通过；`real_acceptance_checks_test.dart` 声明 37 项且无 skip，默认全量发现执行——通过总数由第 5 节 1091 增至 1130（+39，含该 37 项与新增 UI/stub 判定用例），两轮一致。无间歇失败，无需定向重试。
- 源码/测试快照：本轮测试前后对仓库 770 个 `*.dart,*.json,*.ps1,*.sh,*.md,*.yaml,*.yml`（排除 `build/`、`.dart_tool/`、`.git/`）做 SHA-256 比对，源码与测试文件无变化；测试期间并行任务更新了 `docs/evidence/wave-7/acceptance-real-model.md`、`docs/agent-integration.md`、`README.md` 三份文档（非本轮修改），本文件为唯一由本轮追加的文档。
- 与上次构建生产代码一致性：当前 `apps/reader/lib` 全部 105 个 `*.dart` 的 SHA-256 与第 6 节构建快照逐一相同（changed/added/removed=0），即第 6 节 Debug/Release 产物仍对应当前生产源码；本轮新增/变更为测试与文档，不改变构建产物对应关系。
