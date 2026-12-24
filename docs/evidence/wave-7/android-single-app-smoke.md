# Android 单应用内嵌 DSH 冒烟验收记录（test_driver）

- 时间：2026-12-24 01:36–01:42（本机 Windows，仓库根）
- 范围：仅 `apps/reader/test_driver/android_dsh_smoke.dart`（专用 debug 测试 APK，不进入产品 main，无 `integration_test` 依赖）；**未修改生产代码**，未提交，未触碰 emulator-5554、真实凭据/模型、用户数据。
- 结论：**PASS**（设备 `emulator-5556`，Android 16，1080x2400）。最终 84 包正式清单（含 `undici@8.12.4`）已打包进 APK 并与仓库资产 sha256 一致；真实 `AppRuntime` → `AndroidEmbeddedRuntimeBackend` + `AndroidNodeLauncher`；npm 实际下载/校验/解包；DSH `initialize`；真实 `mcp__legado__list_sources` 回合；`0.3.0-rc.3 → rc.4` 升级→重启→回退；关闭后无残留；失败路径（首跑断言误判 → 修复后重跑）无残留。

## 1. 构建

```powershell
cd apps\reader
$env:JAVA_HOME='C:\Program Files\BellSoft\LibericaJDK-17'
$env:FLUTTER_STORAGE_BASE_URL='https://storage.googleapis.com'
flutter build apk --debug --target test_driver/android_dsh_smoke.dart
```

- 产物：`build\app\outputs\flutter-apk\app-debug.apk`（198,812,889 B，2026-12-24 01:36:37）。
- 构建日志（临时）：`%TEMP%\opencode\android-dsh-smoke-build{,2,3}.log`（`exit=0`，`assembleDebug` 17.8s 增量）。
- 环境注意：`JAVA_HOME` 必须用自带 `LibericaJDK-17`；用户级 `FLUTTER_STORAGE_BASE_URL` 的 tuna 镜像缺 `io.flutter` maven 工件，须命令级覆盖为 `https://storage.googleapis.com`。

## 2. 最终正式清单校验（84 包）

| 项 | 仓库资产 `apps/reader/assets/dsh/android-dsh-lock.json` | APK 内 `assets/flutter_assets/assets/dsh/android-dsh-lock.json` |
| --- | --- | --- |
| 字节数 | 63,991 | 63,991 |
| SHA-256 | `1dc8f7e5cbdacd814271de91c1c0469d8942959fccd77809d5be820e6236c6dc` | `1dc8f7e5cbdacd814271de91c1c0469d8942959fccd77809d5be820e6236c6dc` |
| packages | 84 | 84（设备端 `lock_asset` 行） |
| baseline | 0.3.0-rc.3 | 0.3.0-rc.3 |
| `@deepseek-ai/dsh-sdk-minimal` | 有 | `sdkMinimal=true` |
| `node-addon-*` | 无 | `nodeAddon=false` |
| `undici` | `8.12.4`（`dsh-http-proxy` 声明 `8.12.4`） | `undici=true(8.12.4) httpProxyUndici=8.12.4` |

- APK 内 asset 由本机脚本直接从 APK zip 解出后计算 SHA-256 核对；测试入口在启动时用 `rootBundle.load` 计算字节 SHA-256 并与常量 `_expectedLockSha256` 比对，同时校验 `AndroidDshLock.load()` 的 `lockHash`、`sdk-minimal`、无 `node-addon-*`、`undici` 版本等于 `dsh-http-proxy` 声明。
- 设备端日志：`lock_asset bytes=63991 sha256Prefix=1dc8f7e5 sha256Match=true parsed=true lockHashMatch=true packages=84 baseline=0.3.0-rc.3 sdkMinimal=true nodeAddon=false httpProxy=true undici=true(8.12.4) httpProxyUndici=8.12.4`。

## 3. 设备运行（emulator-5556，干净安装）

```powershell
adb -s emulator-5556 shell am force-stop dev.example.legado_cross
adb -s emulator-5556 install -r build\app\outputs\flutter-apk\app-debug.apk
adb -s emulator-5556 shell pm clear dev.example.legado_cross   # 清掉上一轮 smoke 临时目录（仅本测试包数据）
adb -s emulator-5556 logcat -c
adb -s emulator-5556 shell am start -n dev.example.legado_cross/.MainActivity
adb -s emulator-5556 logcat -d -s flutter | Select-String 'ANDROID_DSH_SMOKE'
```

完整脱敏日志（58 行）：`%TEMP%\opencode\android-dsh-smoke-run84.log`。关键阶段：

| 阶段 | 证据（日志原行摘要） |
| --- | --- |
| boot / temp_dir | `platform=android`，`temp_dir private=true`（`cache/android_dsh_smoke`，应用私有目录） |
| lock_asset | 见上表 |
| runtime | `embeddedAgentHost=true locatorIsEmbeddedAndroid=true` |
| stub | `loopback=true port=34869 armed=false`（本机回环 Anthropic Messages SSE stub，虚拟凭据 `sk-local-stub-android-0001`） |
| backend | `embeddedAndroid=true updatesSupported=true mode=off` |
| model_guard | `baseUrlLoopback=true virtualCredential=true stubArmed=true proxyEnv=false`（stub 服务前先确认持久化配置仅回环 + 虚拟凭据） |
| host_start | `mode=embedded` → `install=downloading` → `extracting` → `verifyingPayload` → `completed`，`elapsedMs=58734`（约 59s） |
| dsh_initialize | `serverVersion=0.0.1 runtimeVersion=0.3.0-rc.3 initializeMs=2024 mcpPortReady=true debugWsPortReady=true` |
| host_evidence(initial) | `starts=1 lastPid=7113 runtimeVersion=0.3.0-rc.3 exits=0` |
| turn1 | `sessionCreated=true send=true`；`tools count=18 names=[...]` 含 `mcp__legado__list_sources`；`tools_host resourceHelpers=[list_mcp_resource_templates,list_mcp_resources,read_mcp_resource]`；`turn1_ok tool=list_sources resultOk=true assistantTextOk=true stubRequests=2 violations=0` |
| mcp_direct | `listSources=true`（生产 `runtime.host.mcpPort` + 私有 token 直连复核返回预置书源 `AndroidSmokeSource`） |
| update_check | `baseline=0.3.0-rc.3`，`elapsedMs=2004`，发现兼容更新 `0.3.0-rc.4` |
| update_apply | `from=0.3.0-rc.3 to=0.3.0-rc.4`；`downloading → verifyingArtifact → extracting → verifyingPayload → completed`，`elapsedMs=118713` |
| update_activated | `version=0.3.0-rc.4 rollbackAvailable=true pidBefore=7113 pidAfter=7753`；`host_evidence at=after_apply starts=2 lastPid=7753 runtimeVersion=0.3.0-rc.4 exits=1 lastExitCode=0 lastExitExpected=true` |
| update_reopen | `newSession=true textTurn=true mcpListSources=true`（宿主重启后内嵌会话不跨进程持久化，按本地记录新建会话再跑文本回合 + MCP 复核） |
| update_rollback | `to=0.3.0-rc.3`，`elapsedMs=2504`；`update_rollback_ok version=0.3.0-rc.3 pidAfter=7768 newSession=true textTurn=true mcpListSources=true`；`host_evidence at=after_rollback starts=3 lastPid=7768 exits=2 lastExitCode=0 lastExitExpected=true` |
| close | `host_evidence at=closed starts=3 lastPid=7768 exits=3 lastExitCode=0 lastExitExpected=true`；`close_ok hostState=closed pidGone=true mcpPortFree=true debugWsPortFree=true stubViolations=0`；`temp_cleanup removed=true` |
| 终态 | `ANDROID_DSH_SMOKE [RESULT] PASS` |

- 模型请求无对外连接：stub 记录 `violations=0`，回合期间 `_LoopbackOnlyHttpOverrides` 拦截计数 0；stub 只收到 2 次请求（首次返回 `tool_use`，带 `tool_result` 的第二次返回最终文本），未连接真实 DeepSeek。
- 日志脱敏：`***` 替换长 token（含被脱敏的 legado 长工具名）、`sk-***`、密钥、路径；未输出原始密钥/token/路径。

## 4. 现有失败路径与恢复

1. **83 包旧清单轮（01:27 左右）**：主流程到达 `turn1` 后 FAIL，原因 `模型请求 tools 含非预期工具：list_mcp_resource_templates,list_mcp_resources,read_mcp_resource`——是测试断言过严（把 sdk-minimal 宿主自带只读 MCP 资源助手误判为非预期工具，非产品缺陷）。随后 `am force-stop` 结束残留的测试进程（`pidof` 仍有 5135，无 node 子进程），`pm clear` 清数据后以 84 包清单重装重跑通过；说明 FAIL 后无端口/子进程残留，可干净重跑。
2. **更新检查异常按 skip**：`update_check` 包在 try/catch 中，检查失败（如更新源不可达）记录 `update_skip reason=check-error:<脱敏原因>` 而不推翻主冒烟结论；本轮更新源可达，未触发。
3. **顶层超时**：`_runSmoke` 以 `_totalTimeout=30min` 包裹，超时输出 `[RESULT] FAIL total timeout after 30min` 并走 `_fallbackClose`；本轮未触发。

## 5. 设备交接（emulator-5556）

- 已 `am force-stop dev.example.legado_cross`；`pidof` 无进程，`ps -A | grep -iE 'node|legado'` 无输出。
- 设备已安装本轮 debug 测试 APK（`dev.example.legado_cross`，versionName 1.0.0，`lastUpdateTime=2026-12-24 01:36:58`）；正常入口 release 构建安装会直接覆盖，无需手工卸载。
- 本轮 `pm clear` 只清过本测试包的 smoke 临时数据（应用私有 `cache/android_dsh_smoke`）；未删除任何未知数据，未触碰 emulator-5554。
- 5556 空闲可交接给 UI 验收。
