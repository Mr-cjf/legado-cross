# Wave 7 / 单 App 回归验证（最终锁 + 控制器重试逻辑合入后）

## 0. 最终数据（最新正式锁 63991 B，最终快照；执行窗口 01:36:28–01:40:03）

- 锁：`apps/reader/assets/dsh/android-dsh-lock.json` = 63991 B，SHA-256 `1dc8f7e5cbdacd814271de91c1c0469d8942959fccd77809d5be820e6236c6dc`（修改时间 01:31:33，补齐模型代理所需 `undici`）；`verify.mjs --offline` 输出确认 `lockSha256: 1dc8f7e5…c6dc (63991 B)`、`closureSignature: 178ac072…e270`。
- 快照：`apps/reader/{lib,test,assets,test_driver}` 共 240 文件，快照 SHA-256 `c6b81d3826609ff732bb7b15e76ffe18a0e636519f1c30d796bdb40808787730`；全部最终命令执行期间无文件改动（01:34:30 之后无文件落盘，r6 测试前后 `TREE_UNCHANGED_DURING_TEST`）。

| # | 命令 | 时间 | 退出码 | 耗时 | 结果 |
|---|---|---|---:|---:|---|
| 1 | `flutter analyze --no-pub`（`apps/reader`） | 01:36:28–01:36:40 | 0 | 12.5 s | `No issues found! (ran in 8.9s)`，0 issue / 0 警告 |
| 2 | `flutter test --no-pub`（`apps/reader`） | 01:38:59–01:40:03 | 0 | 64.4 s | `+1833 ~8: All tests passed!`（通过 1833、跳过 8、失败 0，总计 1841） |
| 3 | `python -m unittest discover -s scripts/dsh/android_node -p 'test_check_apk.py'`（仓库根） | 01:38:50 | 0 | 0.3 s | `Ran 26 tests in 0.065s` / `OK` |
| 4 | `node scripts/dsh/android_js/verify.mjs --offline`（仓库根） | 01:38:53 | 0 | 3.2 s | 退出码 0；`required extra: undici@8.12.4`；非原生引用匹配 84 包（4285 文件，41815138 B），`lock selected=84 referenced=83, exempt=undici`；`packages with declared-but-unselected deps: 9` |

### 新增单测逐文件计数（单独以 `--reporter expanded` 复跑核对）

| 文件 | 结果 | 耗时 |
|---|---|---:|
| `test/services/agent_host/android_npm_archive_test.dart` | `+38: All tests passed!`（38 通过） | 8.4 s |
| `test/services/agent_host/android_dsh_catalog_test.dart` | `+53 ~2: All tests passed!`（53 通过，2 跳过为既有 `LEGADO_ANDROID_DSH_CATALOG_SMOKE` 门控） | 7.6 s |
| `test/services/agent_host/android_dsh_upgrade_test.dart` | `+39: All tests passed!`（39 通过；01:32:54 最终版 93614 B，SHA-256 `2d6f05341a60a70e7d07796cfa5917600251734904e793c0be191337664f0a77`，较第 2 轮记录的 38 个新增 1 个） | 5.7 s |

### 8 个跳过用例

与第 5.4 节一致，均为既有 opt-in / 平台门控（`LEGADO_ANDROID_NPM_ACCEPTANCE`、`LEGADO_ACCEPTANCE`、`LEGADO_REAL_ACCEPTANCE`、`LEGADO_RUNTIME_UPDATE_ACCEPTANCE`、`LEGADO_MOBILE_INTEROP`、`LEGADO_ANDROID_DSH_CATALOG_SMOKE`×2、`Platform.isWindows`），本轮未传任何 opt-in。

### 中间失败记录（保留，未掩盖；最终 r6 未复现）

- r4 `flutter test`（01:30:19–01:31:32，EXIT=1，`+1831 ~8 -1`）：`test/app/agent_session_history_wiring_test.dart:307:64` `RangeError`（列表索引 1 越界，长度 1）。单跑该文件 5/5 通过；根因：该用例 L305–307 仅调用一次 `pumpEventQueue()` 后即断言，与真实异步 probe 存在时序竞态，属 flaky。
- r5 `flutter test`（01:36:47–01:38:03，EXIT=1，`+1832 ~8 -1`）：`test/services/debug_ws/book_source_debug_ws_test.dart:255` `Expected: <2> Actual: <3>`。单跑该文件 13/13 通过；根因：客户端断线瞬间仍有一条在途日志送达，断线与 gate 完成存在竞态，属 flaky。
- 两次失败均与锁/新增单测无关；重跑 r6 全量通过。日志：`%TEMP%\opencode\single-app-regression-test-r4.log`、`-test-r5.log`、`-test-r6.log`、`-analyze-r5.log`、`-debugws-solo.log`、`-wiring-solo.log`、`-py-r5.log`、`-node-r5.log`、`-exp-*.log`。

### 之前结果简述

- 第 1 轮（锁 63613 B `806d6579…58de1`，01:10–01:13）：analyze 0（9.5 s）、test 0（82.7 s，+1826 ~8）、python 23 通过、node verify 0；全树前后一致。
- 第 2 轮（01:14–01:25）：2b 因并发编辑中间态失败（`android_dsh_catalog_test.dart:1805` `HttpHeaders.values` 编译错，非代码缺陷）；稳定后 2d 全绿（+1831 ~8，78.5 s），升级测试 38 用例通过。以下第 1–7 节为两轮原始记录。

- 日期：2026-12-24（CST），执行窗口 01:10:44–01:13:24
- 目的：在最终锁资产落盘、控制器重试逻辑合入后，对 `apps/reader` 重跑标准静态分析与全量测试，并复验 APK 检查脚本与纯 JS 锁校验脚本
- 性质：仅验证；未修改源码、未修改/覆盖任何资产、未提交、未运行 build/adb、未接触设备/凭据/网络/模型
- 环境：Windows，Flutter 3.50.1；cwd 为 `apps/reader`（Dart 命令）与仓库根（Python/Node 命令）；全部命令未传 opt-in 开关、未使用 `no-test-assets`
- 锁：全程遵守 Flutter 正常锁，未删除/绕过锁文件；未遇到锁冲突，故无重试

## 1. 最终锁与关键 Dart 源码哈希确认（运行前后一致）

| 文件 | 大小 (B) | 修改时间 | SHA-256 |
|---|---:|---|---|
| `apps/reader/assets/dsh/android-dsh-lock.json` | 63613 | 01:07:52 | `806d6579bc9f70097a608590719ee9327e8ce9e39513ebd58b341f7837158de1` |
| `apps/reader/lib/features/reader/application/agent_runtime_update.dart` | 61360 | 01:10:03 | `1b38be57f5b2214634d4567fe95e3dd5dc2e2d0b73ec0e27c8e4a2edd1017da2` |
| `apps/reader/lib/features/reader/application/agent_integration_controller.dart` | 50461 | 00:59:59 | `a13b5794c44c433d5bd7caf0b0ef7e90b483fb3807fac7a5ba2ccc544906ed38` |
| `apps/reader/lib/services/agent_host/android_dsh_lock.dart` | 23850 | 00:30:51 | `66d6c947b1e2cdda7b135cead4660090a87b3ab29d65d18bfa1d2c431d9feb2a` |
| `apps/reader/test/services/agent_host/android_dsh_lock_test.dart` | 49718 | 01:07:29 | `70583b276b12b04deb0df01f5ffc3fcaf3df79e1413477530717406bd4fa3b3d` |
| `apps/reader/test/features/reader/agent_runtime_review_test.dart` | 44001 | 01:10:41 | `fe2402b356a5e85bc5578e52f4918ecfcd44260eb5cd170186414c1f0ef518dc` |

- 锁文件哈希与预期最终锁 `806d6579…58de1`（63613 B）一致，analyze/test 前后未变；`verify.mjs --offline` 输出同样确认 `lockSha256: 806d6579…58de1 (63613 B)`。
- 对 `apps/reader/{lib,test,assets}` 全树在测试前后做了长度+SHA-256 快照比对：`TREE_UNCHANGED_DURING_RUN`（本轮无并发改盘，上次首轮失败原因未复现）。

## 2. 命令结果

| # | 命令（cwd） | 退出码 | 耗时 | 结果 |
|---|---|---:|---:|---|
| 1 | `flutter analyze --no-pub`（`apps/reader`） | 0 | 9.5 s（analyze 4.8 s） | `No issues found!` |
| 2 | `flutter test --no-pub`（`apps/reader`） | 0 | 82.7 s | `+1826 ~8: All tests passed!` |
| 3 | `python -m unittest discover -s scripts/dsh/android_node -p 'test_check_apk.py'`（仓库根） | 0 | 0.5 s | `Ran 23 tests in 0.070s` / `OK` |
| 4 | `node scripts/dsh/android_js/verify.mjs --offline`（仓库根） | 0 | 7.5 s | 退出码 0；锁与依赖/可选/对等依赖摘要自洽；83 包；非原生引用匹配 84 包（4285 文件，41815138 B） |

### 用例计数

- `flutter analyze`：0 issue，0 警告。
- `flutter test`：通过 1826，失败 0，跳过 8（总计 1834）。
  - 跳过原因：8 条均为仓库既有、需显式 opt-in 环境变量才启用的集成验收用例（如 `LEGADO_ANDROID_NPM_ACCEPTANCE=1`、`LEGADO_REAL_ACCEPTANCE=1`、`LEGADO_ACCEPTANCE=1` 等门控，默认不运行、不联网），本轮未传任何 opt-in，非人为跳过失败用例。
- Python unittest：23 通过，0 失败，0 跳过。
- Node verify：离线校验通过，0 失败。

## 3. 日志位置（临时目录，未入仓）

- `%TEMP%\opencode\single-app-regression-analyze.log`
- `%TEMP%\opencode\single-app-regression-test.log`
- `%TEMP%\opencode\single-app-regression-py.log`
- `%TEMP%\opencode\single-app-regression-node.log`

## 4. 结论

最终锁（63613 B，`806d6579…58de1`）与关键 Dart 源码哈希在全部命令执行期间保持稳定；四条标准命令全部退出码 0，无失败、无锁冲突、无需重试，未发现遗留问题。

## 5. 第二轮：增量修订核对与补跑（01:14–01:25）

### 5.1 快照核对结论

第 1 轮测试窗口 01:11:15–01:12:38 期间 `apps/reader/{lib,test,assets}` 全树快照一致；另一任务对“Android 重启历史丢失提示”的修订均已早于窗口落盘，已被第 1 轮覆盖：

| 文件 | 大小 (B) | 修改时间 | SHA-256 |
|---|---:|---|---|
| `lib/features/reader/application/agent_runtime_update.dart` | 61360 | 01:10:03 | `1b38be57f5b2214634d4567fe95e3dd5dc2e2d0b73ec0e27c8e4a2edd1017da2` |
| `lib/features/reader/application/agent_chat_controller.dart` | 49701 | 01:10:09 | `50d8326869a56d7651854331e44997b4c95868f5e9c3a596fe6491daf552b694` |
| `test/features/reader/agent_runtime_review_test.dart` | 44001 | 01:10:41 | `fe2402b356a5e85bc5578e52f4918ecfcd44260eb5cd170186414c1f0ef518dc` |
| `test/features/reader/agent_integration_controller_test.dart` | 76896 | 01:10:41 | `1cb355c35020a7e6e29baf3d7da5ab1d5e66b355db0bb33a31cc9ac6210585ac` |
| `test/features/reader/agent_chat_controller_test.dart` | 62018 | 01:10:24 | `d329b22de2a1cb82a1088744f4105fb40ad0e17ec1671c1284fa2d3c9d03a3eb` |

但 01:12:38 之后另有实质差异，必须补跑：
- `test/services/agent_host/android_dsh_upgrade_test.dart` 于 01:14:42→01:15:10→01:15:41 被持续修订（最终 86706 B，`d003ad0c74571a1ffbb25e120825cc3ef9db7da689d844387c141963fe71178c`，含新增 4 个正式清单回归用例，该文件共 38 个 `test(`/`testWidgets(`）；第 1 轮运行时该文件为 34 用例版本。
- `test_driver/android_dsh_smoke.dart` 01:14:06 更新（51824 B，`c62bb3e5739a4c75cd43b45baa8d03403e5ff00c799662b11c311651fff44a75`；不属于 `flutter test`，但属于 `flutter analyze` 范围）。

### 5.2 第 2 轮命令与失败保留

| # | 命令（cwd `apps/reader`） | 时间 | 退出码 | 耗时 | 结果 |
|---|---|---|---:|---:|---|
| 2a | `flutter analyze --no-pub` | 01:17:58–01:18:15 | 0 | 17.1 s | `No issues found!`（analyze 13.3 s）；树未变 |
| 2b | `flutter test --no-pub` | 01:18:29–01:19:43 | **1** | 73.6 s | `+1778 ~6 -1: Some tests failed.`；运行中树被改动 |
| 2c | `flutter analyze --no-pub`（重试前） | 01:22:45–01:23:20 | 0 | 35.4 s | `No issues found!`（analyze 30.8 s）；树未变 |
| 2d | `flutter test --no-pub`（重试） | 01:23:26–01:24:45 | 0 | 78.5 s | `+1831 ~8: All tests passed!`；树未变（`TREE_UNCHANGED_DURING_TEST`） |

第 2b 失败事实（保留，未掩盖）：
- 失败项：`test/services/agent_host/android_dsh_catalog_test.dart` — `loading .../android_dsh_catalog_test.dart`，编译失败：
  `test/services/agent_host/android_dsh_catalog_test.dart:1805:30: Error: The getter 'values' isn't defined for the type 'HttpHeaders'.`
  （同文件 1808:30、1810:25 两处相同错误）
- 根因：测试运行期间另一任务并发写入 `lib/services/agent_host/android_dsh_catalog.dart`（01:18:47）与 `test/services/agent_host/android_dsh_catalog_test.dart`（01:19:28→01:20:03，最终 77890 B，`8e0273478cd87aabe05acf77b4bea5da15874df1c6d6fba6247ab632c5feaa3b`）；Flutter 编译读取到测试文件正在编辑中的中间态（`HttpHeaders.values` 不存在），并非产品缺陷或真实回归。日志：`%TEMP%\opencode\single-app-regression-test-r2.log`。
- 重试依据：两文件自 01:20:03 起稳定（等待约 2 分钟确认哈希不变）后执行 2c/2d；重试时 `lib/services/agent_host/android_dsh_catalog.dart` 最终为 47626 B，`6429f2352c8704498a7816029975e427354a7edfb2fd60d1d71ea1deee7eb66f`。最终锁 `806d6579…58de1`（63613 B）及第 5.1 节各文件哈希在 2c/2d 期间未变。

### 5.3 最终覆盖状态

- 第 2d 轮：通过 1831、失败 0、跳过 8（总计 1839）；`android_dsh_upgrade_test.dart` 38 个用例全部通过（第 1 轮 1826 通过 + 新增 4 + 其他增量用例）。
- 第 1 轮 4 条命令记录保持有效（analyze/test/Python unittest/Node verify 均退出码 0）。

### 5.4 8 个被跳过用例说明（均为既有门控，本轮未传任何 opt-in）

| # | 文件 | 跳过条件 | 用途 | 已单独验证 / 条件评估 |
|---|---|---|---|---|
| 1 | `test/integration/android_npm_acceptance_test.dart` | `LEGADO_ANDROID_NPM_ACCEPTANCE=1` | Android 内嵌 dsh 走官方 npm 联网安装冒烟 | 已由 `android-npm-install-smoke.md` 单独验证；需联网，本轮无需重跑 |
| 2 | `test/integration/embedded_agent_acceptance_test.dart` | `LEGADO_ACCEPTANCE=1` | 真实 ~87MB runtime + 本地模型 stub 跑内嵌 Agent（MCP/草案/确认/持久化闭环） | 已有 `acceptance-k.md`、`runtime-probe.md` 类实证；需真实 runtime 下载，本轮不重跑 |
| 3 | `test/integration/embedded_agent_real_model_test.dart` | `LEGADO_REAL_ACCEPTANCE=1` | 真实官方 DeepSeek 模型 + 内嵌 Agent | 已由 `acceptance-real-model.md` 验证；需真实凭据与联网，本轮禁止，不重跑 |
| 4 | `test/integration/runtime_update_acceptance_test.dart` | `LEGADO_RUNTIME_UPDATE_ACCEPTANCE=1` | Windows 真双版本 runtime 更新（访问官方 PyPI） | 已由 `windows-update-smoke.md` 验证；需联网，本轮不重跑 |
| 5 | `test/integration/mobile_bridge_interop_test.dart` | `LEGADO_MOBILE_INTEROP=1` | 手机桥互操作（真实配对码/证书，配合 `scripts/dsh/mobile_interop_smoke.py`） | 相关路径由 `mobile-linux-smoke.md` / `mobile-runtime-update-smoke.md` 覆盖；需真实凭据与设备，本轮不重跑 |
| 6 | `test/services/agent_host/android_dsh_catalog_test.dart`（第 1 个） | `LEGADO_ANDROID_DSH_CATALOG_SMOKE=1` | 官方 `@deepseek-ai/dsh` 0.3.0-rc.4 真实 HTTPS 元数据与版本更新 smoke | 元数据已在 `android-npm-metadata.md` 核对；需联网，本轮不重跑 |
| 7 | `test/services/agent_host/android_dsh_catalog_test.dart`（第 2 个） | `LEGADO_ANDROID_DSH_CATALOG_SMOKE=1` | 官方子包 `@deepseek-ai/dsh-headless` 0.3.0-rc.4 真实 HTTPS 元数据 | 同上；需联网，本轮不重跑 |
| 8 | `test/services/agent_host/runtime_locator_test.dart` | `Platform.isWindows` | POSIX 冒号分隔 PATH 查找 dsh（Windows 主机路径含盘符冒号，设计上不适用） | 仅需 POSIX 主机；Windows 上无必要，不重跑 |

## 6. 追加日志位置（临时目录）

- `%TEMP%\opencode\single-app-regression-analyze-r2.log`、`single-app-regression-test-r2.log`（失败保留）
- `%TEMP%\opencode\single-app-regression-analyze-r3.log`、`single-app-regression-test-r3.log`（最终通过）

## 7. 最终结论（截至 01:25）

- 当前 `lib/test/assets/test_driver` 最终状态：analyze 通过、全量 test 通过（1831 通过 / 8 跳过 / 0 失败），锁与关键源码哈希稳定。
- 2b 的失败已定位为并发编辑中间态，非代码缺陷；重试后全绿。
- 未改动任何源码、资产或其它文件；除本文件外未写仓库内容。

## 8. 追加：r4 / r5 两个偶发失败的测试修复与复验（执行窗口 01:46:54–01:51:15）

- 仅改两个测试文件（不改产品/资产/其它文件），修复 r4、r5 的偶然时序；r4/r5 原始记录见第 0 节，保留未动。
- 根因（均为测试时序，非生产缺陷）：
  - `test/app/agent_session_history_wiring_test.dart:307`：`openSession` 内部经 `AppRuntime._sessionHasHistory` 做真实磁盘 I/O（`findSession` → `File.exists` → `File.length`），单次 `pumpEventQueue()` 不等待真实 I/O，`session/resume` 尚未写出即取 `[1]` 越界。
  - `test/services/debug_ws/book_source_debug_ws_test.dart:255`：`firstLogCount` 在 `messages.isNotEmpty` 时即快照，早于断线前已发出的启动日志（书源 / 调试 key / 开始搜索 三条）全部到达；多出的 1 条是在途旧日志，非断线后新发（生产侧 `SourceDebugger.log` 在 `finished` 后直接返回、`WsSessions._handleDebugEvent` 在 `isClosed` 后不再 `sendText`）。
- 修复前后对照：

| 项 | 修复前 | 修复后 |
|---|---|---|
| wiring 测试等待方式 | `pumpEventQueue()` 一次后按 `.single` / `[1]` / `[2]` 取 RPC；`_startHost` 两个 `while` 无界轮询 | 新增 `_waitForRpc(process, method, {sessionId, occurrence})`，以 RPC 实际写出为信号、5 s 超时 `fail`；`_startHost` 启动轮询加 5 s 时限；idle 回合改为等待 `host.events` 的 `SessionStatusChanged(idle)`（5 s 超时） |
| debug_ws 测试等待方式 | `messages.isNotEmpty` 后即取 `firstLogCount`；放行后 `Future.delayed(100ms)` 断言计数 | 先等 `开始搜索: abc` 启动日志到达，再断线并在 `waitClosed()` 后取 `firstLogCount`；放行后等 `gated.inner.requests.isNotEmpty` 并核对其为 `https://example.test/search?q=abc&page=1`，`pumpEventQueue()` 后断言计数不变 |
| 断言强度 | — | 未删除/放宽任何断言，新增启动日志与放行请求 URL 核对，超时均显式 `fail` |
| 两文件哈希（修复后） | wiring 19232 B `cb8194aa461d54067637f8c4e2187c33059a5de476ecbe709e2e5898354a55b7`；debug_ws 13499 B `03948056d90ea88ab50b93784e7e4316c576e4151707b3741b64167bbc41c40c`（01:46:54，`dart format` 后） | — |

- 修复后实测（正常 Flutter 锁，无锁冲突；未传 opt-in，未用 `no-test-assets`）：

| # | 命令（cwd=`apps/reader`） | 时间 | 退出码 | 耗时 | 结果 |
|---|---|---|---:|---:|---|
| 8.1 | 两目标文件组合 `flutter test --no-pub test/app/agent_session_history_wiring_test.dart test/services/debug_ws/book_source_debug_ws_test.dart` ×5 | 01:47:14–01:48:02 | 0×5 | 14.0 / 9.5 / 8.6 / 9.0 / 10.6 s | 5/5 均为 `+18: All tests passed!` |
| 8.2 | `flutter analyze --no-pub` | 01:48:11–01:48:38 | 0 | 26.6 s | `No issues found! (ran in 22.6s)` |
| 8.3 | `flutter test --no-pub`（全量第 1 次） | 01:48:49–01:50:10 | 0 | 81.4 s | `+1833 ~8: All tests passed!`（总 1841，与第 0 节一致） |
| 8.4 | `flutter test --no-pub`（全量第 2 次） | 01:50:21–01:51:15 | 0 | 53.7 s | `+1833 ~8: All tests passed!` |

- 日志：`%TEMP%\opencode\fixer-flaky-verify\run1..5.txt`、`analyze1.txt`、`test1.txt`、`test2.txt`。
- 结论：两处偶发失败已通过测试侧确定性等待消除；全量 analyze 0 issue，全量 test 连续两次稳定通过。
