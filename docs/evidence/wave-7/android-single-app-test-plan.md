# Android 单应用真机冒烟测试计划（test_driver）

## 目标

在**单个 Android 应用进程内**验证 wave-7 生产装配：真实 `AndroidEmbeddedRuntimeBackend` + 真实 `AndroidNodeLauncher`（即将成为 `app_runtime.dart` 默认装配），下载/校验 npm 包、安装 DSH runtime 并完成 `initialize`，至少一回合经真实回环阅读 MCP 调用 `mcp__legado__list_sources` 并核实真实返回，关闭后无残留。可选覆盖 `check → stage → activate → 重开 → rollback`（前提：存在兼容更新）。

- 仅使用生产代码路径（`AppRuntime.create` 生产装配、`AgentIntegrationController`、`AgentChatController`），不注入自定义 launcher/参数/能力。
- 仅使用非真实数据：临时应用私有目录、虚拟凭据、内置回环 HTTP 模型 stub（本机 `127.0.0.1`），**不连接真实 DeepSeek、不使用任何用户数据**。
- 不进入产品 `main`，不依赖 `integration_test`，不作为产品依赖（`test_driver/` 不被 `lib/` 或 `pubspec.yaml` 引用）。

## 入口与构建（不在此处执行）

- 入口：`apps/reader/test_driver/android_dsh_smoke.dart`（`main` 由 `flutter build apk --target` 直接使用）。
- 构建命令（由负责 AVD/构建的一方执行，本任务不运行）：

  ```powershell
  flutter build apk --debug --target test_driver/android_dsh_smoke.dart
  ```

- 安装并运行后通过 `adb logcat` 过滤日志前缀 `ANDROID_DSH_SMOKE` 自动化判定。

## 日志协议（脱敏）

- 进度：`ANDROID_DSH_SMOKE [STAGE] <name> <detail>`（或单行 `[STAGE] <name>`，以实际实现为准）。
- 终态（保留 `[RESULT] PASS` / `[RESULT] FAIL` 兼容前缀，同一行补充升级覆验结论）：
  - 升级+回退全部完成：`ANDROID_DSH_SMOKE [RESULT] PASS smoke=ok update=verified`
  - 升级覆验跳过（非严格模式，默认）：`ANDROID_DSH_SMOKE [RESULT] PASS smoke=ok update=skipped reason=<固定代码>`
  - 升级覆验跳过且开启严格模式：`ANDROID_DSH_SMOKE [RESULT] FAIL smoke=ok update=skipped reason=<固定代码> requireUpdate=true`（仅在宿主关闭、残留检查与临时目录清理正常完成后输出，不会先输出 PASS）
  - 真实失败/超时：`ANDROID_DSH_SMOKE [RESULT] FAIL <脱敏原因>`
- 固定跳过原因代码：`no-baseline-version`（宿主未给出基线版本）、`check-error`（升级检查失败）、`no-compatible-update`（无兼容更新或可用版本等于基线）、`not-run`（未进入升级覆验）。原因代码由 `test_driver/android_dsh_smoke_result.dart` 白名单归一，原始错误文本只进 `update_skip` 阶段行的脱敏细节，不进入终态行。
- `update=verified` 只在 `check → stage → activate → 重开 → rollback` 全部完成（`update_rollback_ok` 之后）才标记；任一环节抛错走真实 `FAIL`。
- 严格升级验收开关（默认关）：构建时加 `--dart-define=ANDROID_DSH_SMOKE_REQUIRE_UPDATE=1`（也接受 `true`），跳过升级覆验即无法通过验收；不定义或设为其他值时保持原默认行为。
- 顶层超时 30 分钟，超时输出 `[RESULT] FAIL total timeout after 30min`。
- 所有输出经脱敏：虚拟密钥/令牌替换为占位符，绝对路径替换为 `<path>`，长 token 截断，单行上限 1500 字符；不输出请求原文、真实密钥、token 或设备路径。
- 历史原始日志（如 `android-single-app-smoke.md` 引用的 run 日志）中的 `ANDROID_DSH_SMOKE [RESULT] PASS` 按原始文本保留，不回改；其判定要求（存在 `[RESULT] PASS` 且无 `[RESULT] FAIL`）继续兼容新结果行。

## 阶段与断言

1. `boot` / `temp_dir`：Flutter bindings 初始化；在应用私有目录下创建独立临时目录（不触碰用户数据）。
2. `stub`：启动本机回环 HTTP 模型 stub（仅 `127.0.0.1`，虚拟凭据 `sk-local-stub-android-0001`），响应格式复用 Windows 最新兼容的 Anthropic/OpenAI 本地响应；stub 启动后才允许触发模型请求。
3. `host_start`：经 `AppRuntime.create` 生产装配启动内嵌宿主（`AndroidNodeLauncher` + `SdkAgentHost`），由生产代码决定 `--profile`（`AndroidNodeLauncher` 负责 `sdk` → `sdk-minimal`），测试不伪造参数/能力。
4. `turn1`：通过 `AgentChatController` 新建会话并发送一回合提示，等待回合 `completed`。
5. `tools`：从 stub 实际收到的 `tools` 提炼工具名集合，输出 `count=N names=[...]`（脱敏）；断言：
   - 含 `mcp__legado__list_sources`；
   - 不含任何非 `mcp__legado__*` 工具，尤其是终端/bash、读写文件、工作目录类工具；
   - 非预期工具记录为真实 `FAIL`，不吞掉。
6. `mcp_direct`：用真实回环 MCP 客户端（真实 HTTP + 真实 token 鉴权）独立复核 `list_sources` 返回。
7. 可选 `update_*`：若存在兼容更新，覆验 `check → stage → activate → 重开 → rollback`，全程限于临时目录。
8. `close`：关闭宿主与控制器，检查宿主状态、子进程、端口与临时目录无残留，然后输出终态。

## 依赖与现状说明

- `AndroidNodeLauncher` 真实路径已存在；`--profile sdk` → `sdk-minimal` 替换与 `app_runtime.dart` 默认装配由其他人负责，本入口只消费生产装配，不修改它们。
- 本次仅做源码、`dart format` 与 `dart analyze`（对单文件通过），未运行设备、Gradle 或全量构建。
- 结果行判据集中在纯 Dart 的 `test_driver/android_dsh_smoke_result.dart`（无 Flutter/IO/网络依赖），离线自检：`dart run test_driver/android_dsh_smoke_result_offline_test.dart`（覆盖跳过、严格失败、验证成功与真实失败格式；不连设备与网络）。
