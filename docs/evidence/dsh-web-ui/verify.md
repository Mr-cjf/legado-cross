# 内嵌 dsh 改 WebView 渲染 + AI 助手 tab — 验证证据

> 本文记录开发与集成阶段的验证历史，不代表最终发版结果。

## 1. 环境

- 平台：Linux ARM64 容器
- 日期：前次验证 2026-12-27（UTC；容器本地 2026-12-28），集成探针 2026-12-28（UTC）
- 基线提交：`543db22`
- 工具链：Flutter 3.50.4（framework revision `fd84ba6db8`）/ Dart SDK 3.14.4（stable，`linux_arm64`）
- 命令替代说明：`.project-standards.yml:9` 的 `verify_command` 依赖 `pwsh`，Linux 容器内无法执行，改用等价的 `flutter analyze --no-pub` 与 `flutter test --no-pub`（工程目录 `apps/reader`）

## 2. 前次验证历史（2026-12-27，非最终版）

以下为前次工作树的静态分析与测试结果，本轮未重跑，不作为最终提交或发版结论。

### 2.1 静态分析

```sh
cd apps/reader && flutter analyze --no-pub
```

```text
Analyzing reader...
No issues found! (ran in 1.1s)
```

退出码 0（无 error / warning / info）。

### 2.2 测试

```sh
cd apps/reader && flutter test --no-pub -r compact 2>&1 | tail -20
```

```text
01:40 +2952 ~8: 8 skipped tests.
01:40 +2952 ~8: All other tests passed!
```

退出码 0。汇总：**通过 2952，失败 0，跳过 8**，耗时约 1 分 40 秒；新增的 `test/services/agent_host/dsh_web_host_test.dart` 已包含在本轮测试中并全部通过。

## 3. 真实集成探针（2026-12-28，Linux ARM64）

- 探针：临时脚本直接调用项目实际 `DshWebHost`（位于仓库外，未拷入仓库，不记录临时路径与凭据）
- 运行时：PyPI `deepseek-harness-runtime-bin` 0.3.0rc2 Linux arm64，经 wheel 元数据与 RECORD 校验（AArch64 可执行文件）
- 隔离：临时 DSH_HOME、假 API Key 与假 MCP，不调用模型

实测结果：

- 启动：4 次分别为 **12.98 / 16.61 / 13.72 / 13.72 秒**，监听回环动态端口，输出带临时登录链接的本地 URL
- HTTP：带登录链接请求返回 **303 + Set-Cookie**；携带 Cookie 跟随后返回 **200**，标题 `DeepSeek Harness`，HTML **49543 B**；未认证访问返回 **401**；客户端脚本静态资源返回 **200**
- 停止：`stop` 约 **1.9–2.4 秒**；进程 PID 消失；原端口可重新绑定

结论：Linux ARM64 上项目 `DshWebHost` 对接真实运行时的启动、登录跳转、页面/脚本服务与停止清理链路通过。

## 4. 尚未验证

- **Windows 关窗行为与 WebView2 渲染**：Windows 真机关窗流程、WebView2 实际渲染及 JS 桥接尚未实测
- **Android 内置 Web**：目前不可用
- **真实模型请求**：未发起真实 LLM 请求（探针使用假凭据且不调用模型）
- **构建与发版**：未执行 Windows / Android / macOS 的 release 构建或发版，未验证发布产物、签名与体积；macOS 仅生成插件注册表变更，未在 macOS 构建验证
