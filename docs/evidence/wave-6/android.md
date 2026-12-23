# Wave 6 Android 构建、静态取证与模拟器运行证据

- 日期：2026-12-23
- 构建环境：Windows 11（10.0.26200，x64）、Flutter 3.50.1、Dart 3.14.0、JDK BellSoft Liberica 17.0.21.1、Android SDK `<USER_HOME>\scoop\apps\android-clt\current`（platforms/build-tools 36.0.0，compileSdk 36）
- 运行环境：WSL2 Ubuntu-24.04 内无窗口 Android 模拟器（AVD `legado_test`，Android 16 / API 36 / google_apis / x86_64，1080x2400，KVM 加速，emulator 37.3.10；WSL 内 adb platform-tools 37.0.3；冷启动到 boot 约 66s）
- 工作目录：`apps/reader`
- 结论：**Android 已验证（WSL Android 16 模拟器）**，非真机——构建（debug / release）、安装、启动、主要 UI 流程（空书架 → 加入演示书 → 阅读翻页 → Agent 面板 → 启用监听）、启用态令牌持久化与自动恢复、模拟器上 MCP 握手/工具列表/鉴权负例、调试 WS 子协议握手均已验证；真机、Android 上外部 dsh 书源生成/修复/确认端到端、令牌查看/复制/轮换 UI、release 正式签名未验证（见第 5 节）。

## 1. 构建证据

在 `apps/reader` 目录执行：

```powershell
pwsh -NoProfile -File ..\..\scripts\build.ps1 -Platform android -Mode debug
pwsh -NoProfile -File ..\..\scripts\build.ps1 -Platform android -Mode release
```

| 模式 | 命令 | 退出码 | 脚本耗时（Gradle 耗时） | 构建产物 | 产物大小 / 时间戳 | 构建日志 |
| --- | --- | --- | --- | --- | --- | --- |
| debug | `pwsh -NoProfile -File ..\..\scripts\build.ps1 -Platform android -Mode debug` | 0 | 121.1s（`assembleDebug` 114.2s） | `build/app/outputs/flutter-apk/app-debug.apk` | 194,704,090 B，2026-12-23 14:36:39 | `%TEMP%\legado-wave6\build-debug.log` |
| release | `pwsh -NoProfile -File ..\..\scripts\build.ps1 -Platform android -Mode release` | 0 | 188.3s（`assembleRelease` 182.6s） | `build/app/outputs/flutter-apk/app-release.apk` | 64,062,155 B，2026-12-23 14:40:04（同目录另有 `native-debug-symbols.zip` 约 33.2 MB） | `%TEMP%\legado-wave6\build-release.log` |

> 构建日志位于 `%TEMP%\legado-wave6\`，为临时日志，不随仓库提交。
> 两次构建均出现预期告警：环境变量 `FLUTTER_STORAGE_BASE_URL=https://mirrors.tuna.tsinghua.edu.cn/flutter` 缺少当前 Flutter 版本 engine 制品，`scripts/build.ps1` 自动回退 `https://storage.googleapis.com`（脚本既有行为，非错误）。
> Release 经 R8 资源压缩：MaterialIcons 约 99.6%、CupertinoIcons 约 99.7%。

## 2. 静态取证（APK 清单与签名）

工具：`apkanalyzer manifest print`、`aapt dump badging` / `aapt dump permissions`、`apksigner verify --print-certs`。release 与 debug 清单一致（仅 `debuggable` 差异）；完整合并清单存 `%TEMP%\legado-wave6\manifest-release.xml`（128 行）、`manifest-debug.xml`（129 行）。

| 项目 | release / debug | 结论 |
| --- | --- | --- |
| package | `dev.example.legado_cross` | 占位组织标识（待替换） |
| versionName / versionCode | `1.0.0` / `1` | — |
| minSdk / targetSdk / compileSdk | 24 / 36 / 36 | — |
| label | `legado_cross` | 占位 |
| launchable-activity | `dev.example.legado_cross.MainActivity` | — |
| extractNativeLibs | `false` | — |
| 权限 | `android.permission.INTERNET`；仅另有 AndroidX 自动生成的 `dev.example.legado_cross.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION` | release 与 debug 合并清单均含 `INTERNET` ✅ |
| 明文流量 | `android:usesCleartextTraffic="true"`；无 `networkSecurityConfig` | 本地回环 HTTP/WS 可用 ✅ |
| 签名证书 | `C=US, O=Android, CN=Android Debug`（SHA-256 `b93f6fbe…26d1`，SHA-1 `9d52668e…db9`） | `apksigner verify` 退出码 0；仅 v2 方案（v1/v3/v3.1/v4 = false） |

> **签名说明**：release 与 debug 为同一 debug 证书——`key.properties` 不存在，release 走 debug 签名回退。该产物**仅供本地验收，不可发布**；正式发布需提供四字段 `key.properties` + keystore，并替换 `applicationId` / label 占位。

## 3. 运行取证（Android 16 模拟器，release 包）

### 3.1 安装与启动

| 项目 | 结果 |
| --- | --- |
| `adb -s emulator-5554 install -r app-release.apk` | Success，2197ms |
| `am start -W -n dev.example.legado_cross/.MainActivity` | COLD，TotalTime 3557ms，pid 4995 |
| topResumedActivity | `dev.example.legado_cross/.MainActivity` |

### 3.2 主要 UI 流程

| 步骤 | 观察到的界面事实 | 截图 / 转储 |
| --- | --- | --- |
| 首次启动 | 空书架：品牌「墨读」「LEGADO-CROSS READER」「我的书架」；空态提示「书架还空着，先加入一本演示书籍，离线也能读。」；按钮「加入演示书籍」「添加书源」「Agent 接入」；筛选「全部 0 / 在读 0 / 已读完 0」；说明卡含「离线可读…」「书源兼容…」 | `screenshots/android/01-shelf.png`、`ui-01-shelf.xml` |
| 点「加入演示书籍」 | 书架出现 2 本：《灯下拾页》（青柯）、《纸页上的星图》（晚舟）；提示「已加入 2 本演示书籍，断网也能读。」；计数「共 2 本 · 在读 0 本 · 已读完 0 本」 | `screenshots/android/01b-shelf-book.png` |
| 打开《灯下拾页》 | 阅读页「灯下拾页 / 第一章 旧书摊的黄昏 / 全书 0% / 第 1/5 章」；正文首段「城南的旧书摊摆在邮局左边的梧桐树下…」（共 6 段）；按钮「返回书架 / 目录 / 样式设置 / 上一章(disabled) / 下一章」 | `screenshots/android/02-reader.png`、`ui-02-reader.xml` |
| `input swipe` 翻页 | 实测状态「第 2/2 页 · 全书 14% · 第 1/5 章」 | — |
| 返回书架 → 点「Agent 接入」 | 面板：标题「Agent 接入」+「刷新草案」「关闭」；Switch「启用本机 Agent 接入」（未启用），说明「开启后仅在本机回环地址监听 MCP 与调试 WS，并校验访问令牌。」；状态「MCP 已停止 / 调试 WS 已停止」；地址 `http://127.0.0.1:1236/mcp`、`ws://127.0.0.1:1235`；「MCP Token ••••••••••••」「调试 WS Token ••••••••••••」（默认遮蔽）与查看/复制/轮换；草案区「书源草案：暂无草案。让 dsh Agent 通过 MCP 创建或调试书源后，在此确认保存。」 | `screenshots/android/03-agent-panel.png`、`ui-03-panel.xml` |
| 点开 Switch 启用 | 状态变为「MCP 运行中 / 调试 WS 运行中」，令牌仍为遮蔽圆点 | `screenshots/android/04-agent-enabled.png`、`ui-04-enabled.xml` |

启用后在模拟器内检查 `/proc/net/tcp`：`127.0.0.1:1235`、`127.0.0.1:1236` 均处于 `0A`（LISTEN）。logcat 无应用崩溃 / FATAL（仅系统噪声与 uiautomator 自身日志）。

> 截图均已确认令牌为遮蔽态，无明文令牌或个人信息；采集于模拟器环境。

## 4. 运行取证（debug 包，可 `run-as` 调试）

| 项目 | 结果 |
| --- | --- |
| `adb install -r app-debug.apk` | Success，5197ms |
| COLD 启动 `am start -W` | TotalTime 8347ms，pid 4009 |
| 数据目录（`run-as dev.example.legado_cross ls files`） | `agent_store`、`profileInstalled`（24 B）、`reader_store` |
| 令牌文件 | `files/agent_store/tokens.v1.json` 132 B（schemaVersion 1，mcpToken / wsToken 各 43 字符；本报告只记掩码，不记录令牌值） |
| 启用态持久化 | 重启后自动监听 1236 / 1235，并自动恢复阅读页（《灯下拾页》第 2/2 页，全书 14%） |
| logcat / 进程 / 内存 | debug logcat 无应用 FATAL / 崩溃；进程存活；`dumpsys meminfo` TOTAL PSS 362,771 KB / TOTAL RSS 493,152 KB |

### 4.1 设备上 MCP 与调试 WS 探测

前置：`adb forward tcp:1236 tcp:1236`、`adb forward tcp:1235 tcp:1235`，随后在 WSL 内 `curl` 访问 `http://127.0.0.1:1236/mcp`（请求头 `Content-Type: application/json`、`Accept: application/json, text/event-stream`、`X-Legado-Token`）。

| 探测 | 结果 |
| --- | --- |
| `initialize` | HTTP 200，`content-type: application/json; charset=utf-8`；返回 `mcp-session-id`（22 字符，不记录值）；body 含 `protocolVersion: "2025-06-18"`、`capabilities.tools.listChanged=false`、`serverInfo {name:"legado", version:"1.0.0"}`，`instructions` 列出 15 个工具 |
| `notifications/initialized`（带 session 头） | HTTP 202，空响应体 |
| `tools/list` | HTTP 200，**15 个工具**：save_source、debug_source、list_sources、get_source、delete_sources、get_http_logs、get_http_log、set_http_log_recording、get_cookies、set_cookie、clear_cookies、eval_js、check_source、list_drafts、get_draft |
| `tools/call list_sources` | HTTP 200，正文 `共 0 条\n[]` |
| `tools/call list_drafts` | HTTP 200，正文 `{"drafts": []}` |
| 负例：无 token `initialize` | HTTP 401，正文「Web 书源访问令牌未配置或不正确」 |
| 负例：错误 token `initialize` | HTTP 401，同文案 |
| 调试 WS 升级探测：`GET 1235 /bookSourceDebug`，`Sec-WebSocket-Protocol: legado, legado.token.<base64url(令牌)>` | `HTTP/1.1 101 Switching Protocols`，`sec-websocket-protocol: legado` |

> 探测原始输出位于 `%TEMP%\legado-wave6\`（`ui-*.xml`、`logcat-release.txt`、`logcat-debug.txt`、`mcp-android-probe.txt` 等），为临时材料不随仓库提交；截图已归档到 `screenshots/android/`。

## 5. 已验证 / 未验证项

### 已验证项汇总

| 项目 | 状态 |
| --- | --- |
| `scripts/build.ps1 -Platform android -Mode debug` / `-Mode release` | 通过（退出码 0，121.1s / 188.3s） |
| 安装、冷启动（release / debug） | 通过（Success；COLD TotalTime 3557ms / 8347ms） |
| 主要 UI 流程：空书架 → 加入演示书 → 打开 → 翻页 → Agent 面板 → 启用并监听 1235/1236 | 通过 |
| 启用态令牌持久化与自动恢复（重启后自动监听、恢复阅读进度） | 通过（debug；`tokens.v1.json` 132 B） |
| 设备上 MCP 握手（200 / 202）、15 工具列表、`list_sources` / `list_drafts` | 通过 |
| MCP 鉴权负例（无 token / 错误 token → 401） | 通过 |
| 调试 WS 子协议握手（`legado` + `legado.token.<…>` → 101） | 通过 |

### 未验证项与边界

- **真机未验证**：全部运行取证基于 WSL2 内无窗口 Android 16（API 36）x86_64 模拟器；ARM 真机上的构建、安装、性能表现未实测。
- **Android 上外部 dsh 闭环未验证**：本轮仅在模拟器上完成 MCP/WS 协议级探测与 UI 流程，未在 Android 设备上通过外部 dsh 完成"生成/修复书源 → 调试 → 面板确认"端到端流程（该闭环的自动化证据仍为 Wave 5 L2，见 `docs/evidence/wave-5/l2-dsh-web.md`）。
- **令牌查看 / 复制 / 轮换 UI 未逐项验证**：面板仅在默认遮蔽态下验证；查看（揭示明文）、复制到剪贴板、轮换按钮的实际交互未在本次运行取证中执行。
- **release 正式签名未验证**：当前 release 走 debug 签名回退，仅本地验收。

## 6. 已知限制（与 `docs/platform-matrix.md`、`docs/roadmap.md` 一致）

- 取证中途模拟器一次意外退出，经 `ensure_emulator.sh` 重启后数据保留、流程继续，未复现；失败原因未定位。
- 首次安装后书架为空，需手动点击「加入演示书籍」才有演示内容（设计如此，离线演示数据）。
- `applicationId` 为占位 `dev.example.legado_cross`，label 为 `legado_cross`，发布前须替换。
- 截图在模拟器环境（1080x2400）采集，与真机渲染/状态栏可能略有差异。
- 与 Windows 侧一致的功能限制：本地服务默认不随启动开启（需面板手动启用），启用后仅回环监听且强制令牌保护；MCP 无 SSE / Resources / notifications；JS 规则为桩、`proxy`/`dnsIp` 不支持；Web API 1234 未实现；`/rssSourceDebug` 占位。

> 其他平台（iOS / macOS / Linux / HarmonyOS）本轮未构建，静态配置核对见 `docs/evidence/wave-6/not-built-platforms.md`；Windows 见 `docs/evidence/wave-6/windows.md`；截图归档规范见 `docs/evidence/wave-6/screenshots/README.md`。