<!-- managed-by: project-standards-template -->
# dsh-web-ui：内嵌 dsh 改为 WebView 渲染官方 Web UI 并新增主导航第 4 个 tab「AI 助手」

| 字段 | 内容 |
| --- | --- |
| 需求标识 | dsh-web-ui |
| 需求名称 | 内嵌 dsh 改为 WebView 渲染 dsh 官方 Web UI，并成为主导航第 4 个 tab「AI 助手」 |
| 绑定功能分支 | dsh-9a9929af-7f74 |
| 目标合并分支 | main |
| 需求状态 | 开发中 |
| 创建日期 | 2026-12-27 |
| 更新日期 | 2026-12-28 |

## 背景与目标

内嵌 dsh（`embedded` 模式）此前在书架点「AI 助手」进入自研 Flutter 会话页，会话/工具卡/审批卡/提问卡与模型配置对话框均由 App 自绘，与 dsh 官方能力演进脱节。用户要求内嵌 dsh 直接以 WebView 渲染 dsh 官方 Web UI，并把入口改为主导航第 4 个 tab「AI 助手」，再按项目流程提交、合并到 `main` 并发布预发布版。

完成后：用户在内嵌模式下从主导航第 4 个 tab 直接使用 dsh 官方 Web UI；自研会话 UI 不再有入口；本次改动以 PR 合并进 `main`，并按实际合并结果产出预发布版（版本号与预发布 tag 以实际发版结果为准，本文不预先固定）。

## 交付范围

包含：

- 新增 `DshWebHost`：启动 `dsh --profile web --patch <legado-mcp patch> --port 0 --no-open`，从 stdout 解析回环地址与 token 供 WebView 加载（`apps/reader/lib/services/agent_host/dsh_web_host.dart`）。
- 新增 AI 助手 tab 与 WebView 渲染层：`apps/reader/lib/features/reader/presentation/ai_assistant/ai_assistant_tab.dart`、`ai_assistant_web_view.dart`。
- 主导航新增第 4 个 tab「AI 助手」（顺序 书架 → 发现 → 书源 → AI 助手），书架页通过 `onOpenAssistant` 接入；旧书架「AI 助手」按钮与 `_onOpenEmbeddedAgent` 删除（`apps/reader/lib/features/reader/presentation/reader_shell.dart:89`、`reader_shell.dart:753`、`reader_shell.dart:805`、`shelf_page.dart`、`agent_integration_controller.dart` 的 `resolveEmbeddedLaunchConfig()`）。
- 依赖与许可登记：`webview_windows` ^0.4.0、`webview_flutter` ^4.14.1（`apps/reader/pubspec.yaml:49`、`pubspec.yaml:51`），`THIRD_PARTY_NOTICES.md`、`docs/licensing.md`。
- 测试与文档同步：`apps/reader/test/services/agent_host/dsh_web_host_test.dart`（11 项）及既有导航/响应式/书架/gate 测试；`docs/agent-integration.md`、`docs/architecture.md`、`docs/platform-matrix.md`、`docs/android-dsh.md` 等说明与验证证据 `docs/evidence/dsh-web-ui/verify.md`。

明确排除（后续工作）：

- 旧自研会话 UI（`agent_chat/**`、`embedded_agent_gate.dart`、`model_config_dialog.dart`）仅停用（无入口），本次不删除清理。
- `embedded` 模式下 `SdkAgentHost`（`--profile sdk`）仍随内嵌启动流程启动，与 `DshWebHost`（`--profile web`）并存为双宿主；收敛为单宿主不在本次范围。
- Android 内置 Web 界面不在本次交付内（见「功能与行为」与「依赖与待确认事项」）。

## 功能与行为

**当前实现（本工作树已落盘、未提交）**

- 主导航共 4 个 tab（书架 → 发现 → 书源 → AI 助手）：`reader_shell.dart:89`（`_assistantTab = 3`）、窄屏底栏 `reader_shell.dart:753`、宽屏侧栏 `reader_shell.dart:805`；`shelf_page.dart` 新增 `onOpenAssistant`，旧书架「AI 助手」按钮已删除。
- 「AI 助手」tab 在 `AgentMode.embedded` 下经 `AgentIntegrationController.resolveEmbeddedLaunchConfig()` 取启动配置，创建并启动 `DshWebHost`，用返回的带 token 回环 URL 渲染 `AiAssistantWebView`；启动中/启动失败可重试/进程异常退出可重试/未启用内嵌模式/无控制器分别有中文占位（`ai_assistant_tab.dart:136-197`、`ai_assistant_tab.dart:241-284`）。
- `DshWebHost` 启动参数 `--profile web --patch <legado-mcp patch> --port 0 --no-open`（`dsh_web_host.dart:10-11`、`dsh_web_host.dart:191-193`），从 stdout 解析 `http://127.0.0.1:<port>/?token=<token>`（`dsh_web_host.dart:409-424`），仅接受回环 http URL 且 token 非空，日志与错误文案脱敏、不输出 token 原文（`dsh_web_host.dart:581-583`、`ai_assistant_tab.dart:226-238`）。
- WebView 分层（`ai_assistant_web_view.dart:45-50`）：Windows 走 `webview_windows`（WebView2，`ai_assistant_web_view.dart:225-330`）；iOS/macOS 代码层走 `webview_flutter`（`ai_assistant_web_view.dart:332-416`）；其他平台显示中文占位（`ai_assistant_web_view.dart:189-222`）。Android 虽编译 `webview_flutter_android`，但当前在 `ai_assistant_tab.dart:70` 被拦截、不进入该 WebView 层。
- **Android 目前阻止内置 Web**：`ai_assistant_tab.dart:70` 的 `_supportsEmbeddedWebHost => !Platform.isAndroid` 在 Android 直接拦截，`ai_assistant_tab.dart:140` 不创建/不启动 `DshWebHost`，界面显示「当前平台暂不支持内嵌 dsh 界面」占位（`ai_assistant_tab.dart:259-267`）——原因是 Android 内嵌运行时只提供 `sdk-minimal`（无 `--profile web`），且 `DshWebHost` 默认的 `IoAgentProcessLauncher` 无法执行 Android 的 JS 入口。
- 旧自研会话 UI（`agent_chat/**`、`embedded_agent_gate.dart`、`model_config_dialog.dart`）仍在仓中但已无入口（停用），待后续清理；`embedded` 模式下 `SdkAgentHost` 仍会启动，当前为双宿主（已知，待后续收敛）。

**前次离线验证记录（历史结果，非本次提交前重跑）**

依据 `docs/evidence/dsh-web-ui/verify.md`（2026-12-27，Linux 容器，Flutter 3.50.4，基线提交 `543db22`）：

- `flutter analyze --no-pub`：0 issue（`verify.md:23-28`）。
- `flutter test --no-pub`：通过 2952 / 失败 0 / 跳过 8，含新增 `dsh_web_host_test.dart` 11 项（`verify.md:40-47`）。

**尚未验证（不得当作已通过）**

- Windows 真机运行与 WebView2 实际渲染：`webview_windows` 仅在插件注册表层存在，原生加载与 dsh Web 页面渲染未证实（`verify.md:85`）。
- Android 真机、系统 WebView 实际渲染（当前 Android 已在代码层拦截内置 Web 宿主）、iOS/macOS 系统 WebView 实际渲染。
- 真实模型/真实 LLM 请求与端到端会话链路（仅单测/Widget 测试与静态分析覆盖，`verify.md:87`）。
- Windows/Android release 构建与签名（含新插件与资产打包，`verify.md:88`）；macOS 未构建（`verify.md:89`）。

## 阶段成果

| 阶段 | 状态 |
| --- | --- |
| 本地实现（Web 宿主、AI 助手 tab、WebView 分层、旧入口移除、文档与测试） | 已落盘于工作树 `dsh-9a9929af-7f74`（未提交） |
| 前次离线验证（analyze / 全量 test） | 已记录（`docs/evidence/dsh-web-ui/verify.md`），提交前需以实际重跑结果为准 |
| 提交、推送、PR、CI | 待执行 |
| 合并到 `main` | 待实际合并结果 |
| 预发布版（资产与发布说明）与下载入口同步 | 待实际发版结果（版本号与 `preview-*` tag 由实际合并提交确定，不在此写死） |
| Windows 真机/WebView2、Android 真机与真实模型验收 | 未验证，待对应环境补测 |

## 验收标准

- [x] 主导航第 4 个 tab「AI 助手」已接入，书架旧入口删除（代码已落盘，见 `reader_shell.dart:89`、`shelf_page.dart`）。
- [x] `DshWebHost` 启动 `--profile web --port 0 --no-open` 并从 stdout 解析回环 URL，异常文案脱敏（含 11 项单测，`dsh_web_host_test.dart`）。
- [x] Android 在代码层阻止启动内置 Web 宿主并给出中文占位（`ai_assistant_tab.dart:70`、`:140`、`:259-267`）。
- [x] 前次离线验证记录：`flutter analyze --no-pub` 0 issue、全量测试 2952 通过 / 0 失败 / 8 跳过（`docs/evidence/dsh-web-ui/verify.md`）；提交前以实际重跑结果为准。
- [ ] 提交并推送本分支、开 PR，CI 全绿后合并到 `main`（待实际结果）。
- [ ] 按实际合并结果创建预发布版并上传资产，同步下载入口（待实际结果）。
- [ ] Windows 真机运行与 WebView2 实际渲染验证（未验证）。
- [ ] Android 真机、iOS/macOS 系统 WebView 与真实模型端到端验证（未验证）。

## 依赖与待确认事项

- 合并与发布依赖 GitHub PR、CI 与仓库网络可达性；发布资产（Android APK、Windows x64 ZIP、校验文件）与签名状态以 CI 实际产物为准，若为 debug 签名须如实标注。
- Windows 真机 WebView2 渲染、Android 真机与真实 API 模型验收需要对应设备/环境，当前均未验证，不能以单元测试或静态分析代替。
- Android 内置 Web 界面（`--profile web` 在 Android 的可行性）为已知阻塞：当前 Android 内嵌运行时只提供 `sdk-minimal`，且进程启动器无法执行 Android 的 JS 入口；是否及如何支持待后续决策。
- 双宿主（`SdkAgentHost` + `DshWebHost`）与旧自研会话 UI 清理为已知技术债，待后续需求收敛。

## 关联文档

- 验证证据：[docs/evidence/dsh-web-ui/verify.md](../../evidence/dsh-web-ui/verify.md)
- 需求规范与索引：[docs/versions/README.md](../README.md)
- 接入与架构说明：[docs/agent-integration.md](../../agent-integration.md) §11、[docs/architecture.md](../../architecture.md) §2.5
- 平台状态：[docs/platform-matrix.md](../../platform-matrix.md)
- 许可登记：[docs/licensing.md](../../licensing.md)、[THIRD_PARTY_NOTICES.md](../../../THIRD_PARTY_NOTICES.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-27 | 用户要求内嵌 dsh 改为 WebView 渲染 dsh 官方 Web UI 并成为主导航第 4 个 tab | 原自研会话页入口（书架「AI 助手」按钮）→ 主导航第 4 个 tab + WebView 官方 Web UI | 内嵌宿主、主导航、书架入口、依赖/许可、文档与测试 | 本地实现完成，离线验证记录见 `docs/evidence/dsh-web-ui/verify.md` |
| 2026-12-28 | 用户要求按项目流程提交、合并到 `main` 并发布预发布版 | 新增提交/PR/CI/合并/预发布交付项 | 需求状态、验收标准、版本与发布记录 | 已补建需求文档与分支绑定；提交、合并与发布待实际结果 |
