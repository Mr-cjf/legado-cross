# Wave 6 — 现版 Android 模拟器三态面板验收与取证（android-current）

- 验收日期：2026-12-23 21:59–22:13（+08:00）
- 范围：现版 `apps/reader` 在专用本地 Android 模拟器上的打包、安装、启动、书架/阅读、Agent 接入三态面板（关闭 / 外接 dsh / 内嵌 dsh）、外接模式本地服务启停、重启后模式持久化。
- 结论：**全部实测项通过**（内嵌 dsh 在 Android 按设计提示「当前平台暂无内嵌 Agent 运行时（仅提供 Windows x64）」，不下载、不启用内嵌/PRoot）。详见下方逐项结果与局限。

> 与旧文档的关系：`docs/evidence/wave-6/android.md`（2026-12-23 15:33）记录的是**旧版**面板（「启用本机 Agent 接入」开关）与旧包 `dev.example.legado_cross`。本次验证的是三态面板现版代码，未覆盖旧包、未动旧包数据；旧截图 `docs/evidence/wave-6/screenshots/android/` 原样保留。

## 1. 源码快照与时间口径

- 测试开始前快照时间：**2026-12-23 21:59 +08:00**（主工作区当时 `agent_integration_controller.dart` mtime `2026-12-23 19:54:13`，reader 模块最近改动 `agent_chat_page.dart` 20:01:56）。
- 快照方式：将 `apps/reader` robocopy 到临时目录 `<USER_HOME>\AppData\Local\Temp\legado-wave6-android-current\reader`（排除 `build`、`.dart_tool`、`.idea`、`.gradle`、`ephemeral`），不占用主工作区 build 目录、不打断其他 Windows/Flutter 测试。
- 快照源码树指纹（`lib/`、`android/app/src/`、`assets/`、`pubspec.yaml`、`pubspec.lock`、`android/app/build.gradle.kts` 共 131 文件排序后 SHA-256 汇总）：`594d82e92176aaef66750fe00c56853422368e2bf5bbe07a1070c3f236bb020f`。
- 验收结束时（22:13）复查主工作区同口径指纹为 `7190b9f1717bd332e780f2324ed83952e6ffe6ae51ca8a2af6e4bf12a0842ffc`，差异仅两文件（测试期间由并行的 controller 修改产生，未进入本次快照/安装包）：
  - `lib/features/reader/application/agent_integration_controller.dart`（快照 `584f3b29…` → 现行 `a44fdd6a…`）
  - `lib/features/reader/application/agent_chat_controller.dart`（快照 `f11163fa…` → 现行 `122d6ec7…`）
- **因此：本文所有实测结论只对上述 21:59 快照负责；后续 controller 改动与快照不一致，需上层核对是否影响三态面板行为。** 除这两文件外，其余 129 个文件哈希与快照一致。

### 与原版的唯一差异（仅测试使用）

| 项 | 原版 | 本次测试包 |
| --- | --- | --- |
| `applicationId` / 包名 | `dev.example.legado_cross` | `dev.example.legado_cross.wave6verify` |
| 改动位置 | — | 快照 `android/app/build.gradle.kts` `defaultConfig` 增加 `applicationIdSuffix = ".wave6verify"`（仅临时快照，主工作区未改） |
| Launcher Activity | `dev.example.legado_cross.MainActivity` | 同名类，包名随 suffix 为 `dev.example.legado_cross.wave6verify/dev.example.legado_cross.MainActivity` |
| 版本 | 1.0.0 (1) | 同左 |
| 其余源码/资源/清单 | — | 与快照逐字节一致（manifest 的 `resource` 经 Gradle 合并，未做其它改动） |

该差异用于避免覆盖/清除模拟器上已有的 `dev.example.legado_cross` 旧包与用户数据（旧包与 `dev.legado.probe.legado_probe` 全程未卸载、未清数据、未启动）。

## 2. 测试环境

- 模拟器：既有专用 WSL AVD `legado_test`，`emulator-5554`，`sdk_gphone64_x86_64`，Android 16 / API 36，userdebug，1080×2400，density 420（复用既有环境，未新建 AVD、未下载系统镜像）。
- 工具：`<USER_HOME>\scoop\apps\android-clt\current\platform-tools\adb.exe`（Windows 侧直连 emulator-5554）、`aapt2` 36.0.0、`<USER_HOME>\sdk\flutter-3.50.1\bin\flutter.bat`。
- 构建环境：清空 `FLUTTER_STORAGE_BASE_URL`（避免清华镜像缺 3.50.1 engine 制品）；`flutter pub get --offline` 仅用本地缓存。未重启/占用公共 gradle daemon 或主工作区 build。
- 初始状态：`topResumedActivity` 为 launcher；`/proc/net/tcp{,6}` 中 1234/1235/1236 无监听；无 `curl`，使用设备自带 `nc` 做免凭据探测。

## 3. 逐项结果

### 3.1 打包与安装 — 通过

| 步骤 | 命令/对象 | 结果 |
| --- | --- | --- |
| 依赖 | `flutter pub get --offline`（临时快照） | exit 0，Got dependencies |
| 构建 | `flutter build apk --debug --no-pub`（临时快照） | exit 0，84.5s（assembleDebug 81.4s），`Built build\app\outputs\flutter-apk\app-debug.apk` |
| 产物 | 快照 `build/app/outputs/flutter-apk/app-debug.apk` | 165,436,214 B；sha256 `98be4021776e2e7a60bbc2399f67291eb05b31e07aeb68c68b62b2a53ba2e280`；2026-12-23 22:01:32 |
| aapt2 badging | `aapt2 dump badging` | `package: name='dev.example.legado_cross.wave6verify'` versionCode 1 / versionName 1.0.0，minSdk 24，targetSdk 36，compileSdk 36，`launchable-activity: dev.example.legado_cross.MainActivity` |
| 安装 | `adb -s emulator-5554 install -r app-debug.apk` | `Success`（2.9s）；随后 `pm list packages` 同时含旧包 `dev.example.legado_cross`、`dev.legado.probe.legado_probe` 与新包 `.wave6verify` |

### 3.2 启动到书架 — 通过

- `am start -W -n dev.example.legado_cross.wave6verify/dev.example.legado_cross.MainActivity` → `Status: ok`，`LaunchState: COLD`，`TotalTime: 3931` ms；`topResumedActivity` 为该 Activity。首屏「我的书架」空态（「你的书架还是空的」）。
- 启动后（未点任何开关前）`/proc/net/tcp{,6}` 中 1234–1236 无监听：默认不监听端口，符合预期。
- 点击「加入演示书籍」→ 书架显示「共 2 本 · 在读 0 本 · 已读完 0 本」，《灯下拾页》（青柯）、《纸页上的星图》（晚舟），snackbar「已加入 2 本演示书籍，断网也能读。」（见 `01-shelf.png`）。

### 3.3 测试书阅读 — 通过

- 点击《灯下拾页》进入阅读页：标题「第一章 旧书摊的黄昏」，页脚「全书 0% · 第 1/5 章」，可见正文（见 `02-reader-first-page.png`）。
- 点击屏幕右侧 27% 触控区翻页（阅读页 `GestureDetector.onTapUp`：左 27% 上一页、右 27% 下一页、中间切换 chrome）：页脚变为「全书 14% · 第 2/2 页 · 第 1/5 章」，第二页正文为第一章末尾段落（见 `03-reader-page-2.png`）。
- 点击「下一章」→ 页眉/正文变为「第二章 书页里的车票」，页脚「全书 0% · 第 2/5 章」；返回书架后显示「在读 1 本」、《灯下拾页》「继续阅读 · 第 2 章 · 全书 20%」。
- 进度已持久化：`files/reader_store/reader.progress.v1_*.json` 记录 `{"bookId":"demo:deng-xia-shi-ye","chapterIndex":1,"chapterLength":390,"chapterCount":5,...}`；重启后仍显示《灯下拾页》「继续阅读 · 第 1 章 · 全书 14%」（第一章第 2 页）。
- 说明：翻页为**点击**翻页，横向/纵向滑动手势不翻页（与 `reader_page.dart` 实现一致）；样式设置、目录等未在本次逐项点击。

### 3.4 Agent 接入三态面板 — 通过

书架「Agent 接入」打开底部面板（compact 宽度下为 sheet，见源码 `formFactor` 分支；1080×2400/420dpi 逻辑宽约 411dp）。未开启时：

- 标题「Agent 接入」、右上「刷新草案」「关闭」；
- 「接入模式」卡片说明文案：「外接 dsh 使用你自行启动的 dsh；内嵌 dsh 由应用自动安装运行时并在本机对话。启用后仅在本机回环地址监听 MCP 与调试 WS，并校验访问令牌。」
- 三态分段按钮：`关闭` / `外接 dsh` / `内嵌 dsh`，初始选中 `关闭`（`selected=true`）。
- MCP 行 `http://127.0.0.1:1236/mcp` 状态「已停止」；调试 WS 行 `ws://127.0.0.1:1235` 状态「已停止」。
- 访问令牌：`MCP Token` / `调试 WS Token` 默认均为 `••••••••••••`（遮蔽），各带「查看 / 复制 / 轮换」按钮（本次**未点击**，避免接触/入镜凭据）。
- 「书源草案」区：`暂无草案。让 dsh Agent 通过 MCP 创建或调试书源后，在此确认保存。`
- 证据：`04-panel-off.png`（截图仅 App 窗口，无 token 明文、无二维码）。

### 3.5 外接 dsh 模式开/关与本地服务启停 — 通过

| 操作 | UI 状态（UI dump） | 监听端口（`/proc/net/tcp{,6}`，uid 10218 = 本包 `appId`） | 持久化（`files/reader_store/reader.agent.v2_*.json`） |
| --- | --- | --- | --- |
| 初始 `关闭` | MCP 已停止 / 调试 WS 已停止 | 1235/1236 无监听 | —（首次写入前无该文件） |
| 点 `外接 dsh` | MCP **运行中** / 调试 WS **运行中**（`05-panel-external-on.png`） | `0100007F:04D3`(1235) 与 `0100007F:04D4`(1236) 均 `0A` LISTEN，uid 10218，仅回环 127.0.0.1 | `{"schemaVersion":2,"mode":"external"}` |
| 点 `关闭` | MCP 已停止 / 调试 WS 已停止（`06-panel-off-after.png`） | 无 `0A` LISTEN（仅旧连接 TIME_WAIT `06`） | `{"schemaVersion":2,"mode":"off"}` |
| 再点 `外接 dsh` | （面板保持打开） | 1235/1236 重新 LISTEN | `{"schemaVersion":2,"mode":"external"}` |

- 免凭据探测（不读取/使用任何令牌）：`printf 'GET /mcp HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n' | nc 127.0.0.1 1236` → `HTTP/1.0 401 Unauthorized`（MCP 未带令牌被拒）；`nc 127.0.0.1 1235` 普通 HTTP GET → `HTTP/1.0 404 Not Found`（调试 WS 端口未被普通 HTTP 直接访问为 200）。未携带令牌发起 MCP 初始化/工具调用，未联网、未调用模型。
- 关闭由 UI 切换触发，非杀进程；服务停止后端口不再 LISTEN。

### 3.6 重启 app 后模式持久化 — 通过

- 在 `外接 dsh` 运行中执行 `am force-stop dev.example.legado_cross.wave6verify` → 1235/1236 无 LISTEN（进程被杀后服务随进程结束）。
- `am start -W` 冷启动（`TotalTime: 2418` ms）→ 启动完成 6s 后**未打开面板**即已见 1235/1236 由本包 uid 10218 重新 LISTEN：`init()` 读取持久化模式后自动启动本地服务。
- 打开「Agent 接入」面板：`外接 dsh` 段 `selected=true`，MCP / 调试 WS 均「运行中」，令牌仍遮蔽（`07-panel-external-persisted.png`）。
- 结束验证回到书架时，阅读进度仍在（继续阅读《灯下拾页》第 1 章 · 全书 14%）。

### 3.7 内嵌 dsh 三态显示（Android 未产品化） — 通过（按设计报错，不启用）

点 `内嵌 dsh` 后（`08-panel-embedded.png`）：

- 分段按钮 `内嵌 dsh` `selected=true`；「接入模式」卡内显示内嵌状态区：标题「内嵌 dsh」+ 状态药丸「错误」+ 错误文案 **`当前平台暂无内嵌 Agent 运行时（仅提供 Windows x64）`** + 「重试」按钮。
- 持久化：`{"schemaVersion":2,"mode":"embedded"}`。
- 未发生运行时下载/安装：`files/` 仍只有 `agent_store/`、`profileInstalled`、`reader_store/`，无 dsh runtime 目录或缓存文件；`assets/dsh/runtime-manifest.json` 绑定 `platform=win/arch=x64`（`deepseek-harness-runtime-bin` 0.3.0rc2），Android 不支持故直接报错。未启用内嵌 runtime、未启用 PRoot、未联网。
- **观察（如实记录）**：切到 `内嵌 dsh` 后，面板中 MCP / 调试 WS 仍显示「运行中」且 1235/1236 仍 LISTEN（代码路径先启动本地服务再做运行时定位）。Android 上内嵌运行时不可用，此时仅本地 MCP/WS 存活；非产品化路径，是否符合预期留上层判断。
- 之后切回 `关闭`：MCP/调试 WS 恢复「已停止」，1235/1236 无 LISTEN，存储 `mode=off`。

### 3.8 其他观察

- 冷启动后若先点击了「继续阅读」卡片区域会直接进入阅读页（本次误触一次，返回书架后重新打开面板；不影响结论）。
- 应用首次启动即生成 `files/agent_store/tokens.v1.json`（132 B，权限 0600）；本次未读取/展示/复制/轮换令牌内容。

## 4. 证据文件

截图目录：`docs/evidence/wave-6/screenshots/android-current/`（本次新建；仅采集模拟器中测试 App 窗口，**每张已逐一眼检**：无 token 明文、无二维码、无敏感信息；无效截图未归档）。

| 文件 | 内容 | 大小 |
| --- | --- | --- |
| `01-shelf.png` | 加入演示书籍后的书架（2 本、在读 0 本） | 292,445 B |
| `02-reader-first-page.png` | 阅读页第一章第 1 页（全书 0%，第 1/5 章） | 393,240 B |
| `03-reader-page-2.png` | 翻页后第一章第 2 页（全书 14%，第 2/2 页） | 187,729 B |
| `04-panel-off.png` | Agent 接入三态面板：关闭，MCP/WS 已停止，令牌遮蔽 | 188,028 B |
| `05-panel-external-on.png` | 外接 dsh：运行中，令牌遮蔽 | 189,257 B |
| `06-panel-off-after.png` | 切回关闭：已停止，令牌遮蔽 | 188,224 B |
| `07-panel-external-persisted.png` | force-stop 重启后：外接 dsh 选中、运行中 | 188,785 B |
| `08-panel-embedded.png` | 内嵌 dsh：错误「当前平台暂无内嵌 Agent 运行时（仅提供 Windows x64）」+ 重试；MCP/WS 仍运行中 | 205,392 B |

（UI 层级 dump、构建日志、源码哈希清单只保存在本地临时目录，未归档到仓库；关键文本已摘录于本文。）

## 5. 局限与未覆盖

- 仅在既有 WSL Android 16 x86_64 模拟器 `legado_test` 上验证；未验证真机、其它 API 级别或 arm64 设备。
- 未点击令牌「查看 / 复制 / 轮换」按钮（避免接触凭据），也未读取 `tokens.v1.json` 内容；令牌轮换后的持久化、复制到剪贴板不在本次实测范围。
- 未验证带令牌的 MCP 握手/工具调用、调试 WS 实际连接、书源草案刷新与确认保存、Agent 对话页（仅验证面板本身）；未联网、未调用模型。
- 未验证内嵌 dsh 的成功路径（Android 未产品化，按设计报错）；未启用内嵌/PRoot。
- 未验证目录、样式设置、书籍操作菜单等阅读器外围功能；仅验证打开→翻页→下一章→返回书架→进度显示。
- 结论对应 21:59 快照（哈希见 §1）；测试期间并行的 controller 修改未进入本次安装包，后续一致性由上层核对。
- 未跑 `flutter test` / `flutter analyze`（本次范围是模拟器实测；主工作区有并行测试，未去占用）。

## 6. 清理确认

- 已 `am force-stop` 并 `adb uninstall dev.example.legado_cross.wave6verify`（`Success`）；`pm list packages | grep legado` 仅剩 `dev.example.legado_cross` 与 `dev.legado.probe.legado_probe`。
- 原包 `dev.example.legado_cross` `lastUpdateTime=2026-12-23 15:26:09`、probe `lastUpdateTime=2026-12-23 17:23:04`，与测试前一致，未被覆盖/清除；未触碰其数据目录。
- 测试进程结束，模拟器 `topResumedActivity` 回到 launcher，1234–1236 无残留监听；模拟器本身保持原样运行（未重启、未擦除 AVD）。
- 本地临时目录 `<USER_HOME>\AppData\Local\Temp\legado-wave6-android-current` 已删除；未改动主工作区源码、`docs/evidence/wave-6/android.md`、旧截图目录、用户数据；未提交 git。

## 7. 补测：controller 修订后的三态面板与服务一致性（2026-12-23 22:17–22:27）

> 本节为追加记录；§1–§6 为 21:59 快照的原始实测记录，原样保留，8 张截图未动（`screenshots/android-current/` 仍为 8 张，本次未新增归档截图）。

### 7.1 触发原因与源码指纹（执行前后各一次）

- 触发：并行修订了 `agent_integration_controller.dart`（新增 `_modeExplicitlySet`、模式串行队列 `_modeQueue` 等）与 `agent_chat_controller.dart`，相对 21:59 快照已不一致，故做针对性 Android 补测。
- 指纹口径（本节起统一为“clean 口径”，123 文件）：`lib/` 递归 + `android/app/src/` 递归 + `assets/` 递归 + `pubspec.yaml`、`pubspec.lock`、`android/app/build.gradle.kts`，按路径排序后 SHA-256 汇总，**不含** `ephemeral`。
- 补测前（2026-12-23 22:16:53 计算，快照落盘 22:17）：**clean-tree-sha256 = `6566588b4c6dfb54c0b1e9bef44384cf1ee26b7f42265d49d8cbae2998f68fce`**，123 文件。
  - `lib/features/reader/application/agent_integration_controller.dart` = `0333a7ccf9fa9711baea6cffbce18095f57a5ed130087ad6b90775fec4eb9567`（mtime 2026-12-23 22:15:39；21:59 为 `584f3b29…`，22:13 为 `a44fdd6a…`）
  - `lib/features/reader/application/agent_chat_controller.dart` = `122d6ec7e91fba4ee831af2df8a652765a62c6eb8e68f608235892d916072ff9`（mtime 22:09:38；21:59 为 `f11163fa…`）
- 补测后（2026-12-23 22:27:05 计算）：**clean-tree-sha256 仍为 `6566588b…f68fce`**（123 文件），补测窗口内 `lib/` 无文件 mtime > 22:17，**运行时源码稳定**。
- 与 21:59 的关系：§1 记录的 `594d82e9…bb020f` 是旧口径（131 条，混入了 8 条 `ephemeral/.plugin_symlinks` 下的 pubspec 符号链接），不能与 123 条 clean 口径直接比数值；改用文件级对比：21:59→22:13 仅两 controller 不同，22:13→22:17 仅 `agent_integration_controller.dart` 变化（`a44fdd6a`→`0333a7cc`），`agent_chat_controller.dart` 保持 `122d6ec7`。因此**补测快照相对 21:59 仅差这两个 controller 文件**，其余 121 文件一致。补测结论对应 clean 指纹 `6566588b…`（与当前主工作区一致，截至 22:27）。

### 7.2 补测包与隔离

- 临时快照：`<USER_HOME>\AppData\Local\Temp\legado-wave6-android-current-retest\reader`（robocopy 排除 `build/.dart_tool/.idea/.gradle/ephemeral`），未占用主工作区 build 目录，未重启公共 gradle daemon。
- 唯一差异同 §1：快照 `android/app/build.gradle.kts` 加 `applicationIdSuffix = ".wave6verify"` → 包名 `dev.example.legado_cross.wave6verify`（launchable `dev.example.legado_cross.MainActivity`，versionName 1.0.0/1）。
- `flutter pub get --offline` exit 0；`flutter build apk --debug --no-pub`（清空 `FLUTTER_STORAGE_BASE_URL`）exit 0，50.1s（assembleDebug 46.9s）；APK 165,439,246 B，2026-12-23 22:19:22，sha256 `3ff493f4d0e39a182d041de4f883f88cfc64ae7cda9ef1d8b2caf29ece96aa80`。
- `adb -s emulator-5554 install -r` → `Success`；同一 AVD `legado_test`（emulator-5554，Android 16/API 36）。全新安装（新数据目录、空书架），未升级覆盖。
- 未点「内嵌 dsh」，未下载任何 runtime，未查看/读取/复制/轮换令牌，未发起任何网络探测（连 `nc`/`curl` 均未调用），未调用模型，未读取真实用户数据；仅查询本包自身 `files/reader_store/reader.agent.v2_*.json`（只读 mode 字段）。

### 7.3 逐项观察（面板选中值 / MCP·WS 状态 / 端口监听 / 存储 mode）

| # | 操作（时间） | 面板选中（UI `selected`） | MCP / 调试 WS 药丸 | `/proc/net/tcp{,6}` 127.0.0.1 监听 | 存储 `reader.agent.v2` |
| --- | --- | --- | --- | --- | --- |
| 1 | 冷启动（COLD，TotalTime 3545ms）→ 打开「Agent 接入」（22:20–22:21） | `关闭`=true，其余 false | 已停止 / 已停止 | 无 | 无存储文件（新装默认 off） |
| 2 | 点 `外接 dsh`（22:22） | `外接 dsh`=true | **运行中 / 运行中** | 1235、1236 均 LISTEN | `mode=external` |
| 3 | 点 `关闭`（22:22） | `关闭`=true | 已停止 / 已停止 | 无 | `mode=off` |
| 4 | 再点 `外接 dsh`（22:23） | `外接 dsh`=true | 运行中 / 运行中 | 1235、1236 LISTEN | `mode=external` |
| 5 | force-stop → 冷启动（TotalTime 2632ms，22:24） | 启动 6s 内未开面板 | （打开后面板）运行中 / 运行中 | force-stop 后无 LISTEN；重启后未开面板即 1235、1236 LISTEN | `mode=external` |
| 6 | 重开面板核对（22:24） | `外接 dsh`=true | 运行中 / 运行中 | 1235、1236 LISTEN | `mode=external` |
| 7 | 点 `关闭`（22:25） | `关闭`=true | 已停止 / 已停止 | 无 | `mode=off` |
| 8 | force-stop → 冷启动（TotalTime 3676ms，22:26） | 启动 6s 内未开面板 | （打开后面板）已停止 / 已停止 | 无 LISTEN | `mode=off` |
| 9 | 重开面板核对（22:26） | `关闭`=true | 已停止 / 已停止 | 无 | `mode=off` |

- 一致性结论：9 个观察点中面板选中段、MCP/服务状态药丸、实际端口监听、持久化 `mode` 四者**全部一致**，未再出现选中值与服务状态错位；点击切换后约 2–3s 内 UI 与端口达到稳定一致状态。重启恢复（#5/#6）与关闭后的重启保持关闭（#8/#9）均符合预期（`init()` 仅在非 off 时自动启服）。

### 7.4 补测限制

- 仅复测 controller 相关子集：初始关闭 → 外接 → 关闭 → 再次外接 → 重启恢复 → 切回关闭 → 重启仍关闭；未点「内嵌 dsh」（按要求），未重测书架加入演示书籍/阅读/翻页/进度（仅确认冷启动为空书架与默认关闭）。
- 补测为同后缀 `.wave6verify` 的**全新安装**临时包（前次包已卸载，数据目录全新），非升级安装路径；未验证从旧版本本地存储迁移（`reader.agent.v1`→v2）在真实旧用户数据上的表现。
- 未做任何网络探测/鉴权请求/令牌操作；界面仅核对令牌仍为遮蔽态（未归档新截图，`r-*.png` 只在本地临时目录用于核对后已随目录删除）。
- 结论只对 clean 指纹 `6566588b…` 负责；补测期间（22:17–22:27）主工作区 `lib/` 无变化，若之后 controller 再变需上层判断是否重测。

### 7.5 补测清理确认

- `am force-stop` 后已 `adb uninstall dev.example.legado_cross.wave6verify`（`Success`）；`pm list packages | grep legado` 仅剩原 `dev.example.legado_cross`（`lastUpdateTime=2026-12-23 15:26:09`，未变）与 `dev.legado.probe.legado_probe`（`17:23:04`，未变）。
- 模拟器 `topResumedActivity` 回到 launcher，1234/1235/1236 无监听；未擦除 AVD、未动原包及 probe 数据。
- 临时目录 `<USER_HOME>\AppData\Local\Temp\legado-wave6-android-current-retest` 已删除；仅修改本文档，未改主工作区源码、旧记录、旧截图及其他文件，未提交 git。
