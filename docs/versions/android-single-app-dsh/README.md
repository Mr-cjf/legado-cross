# android-single-app-dsh：Android 单 APK 内嵌 dsh 与两端独立升级/回退

| 字段 | 内容 |
| --- | --- |
| 需求标识 | android-single-app-dsh |
| 需求名称 | Android 单 APK 内嵌 dsh 宿主、两端独立升级/回退与对话保护 |
| 绑定功能分支 | 待绑定 |
| 目标合并分支 | main |
| 需求状态 | 待验收 |
| 创建日期 | 2026-12-24 |
| 更新日期 | 2026-12-24 |

## 背景与目标

阅读客户端需要在 Android 上不额外安装 Termux/Ubuntu/伴侣即可运行内嵌 dsh Agent；Windows x64 与 Android 两端需能独立检查更新与回退运行时，并在更新/回退过程中保护进行中的对话。本次改动将上述能力、对应测试与构建脚本、许可说明及验收证据整理提交。

## 交付范围

- Android 单 APK 内嵌 dsh：随包 digidem/nodejs-mobile Node v24.24.0 运行器（`scripts/dsh/android_node/build_android_node.py`）与官方 npm 纯 JS `@deepseek-ai/dsh`（`sdk-minimal`），锁清单 `apps/reader/assets/dsh/android-dsh-lock.json`（基线 `0.3.0-rc.3`，依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`）。
- Windows x64 与 Android 两端独立检查更新/回退、对话保护与相关界面调整。
- 对应 Dart/Python/JS 测试与构建脚本（`scripts/dsh/android_js/`、`scripts/dsh/android_node/`、`apps/reader/test/`、`apps/reader/test_driver/`）。
- 许可与说明文档、wave-7 验收证据及本需求记录。

明确排除：Android 内置 PRoot 路线；旧 Termux + 伴侣与 PRoot 探针不作为验收依据；HarmonyOS 应用内嵌不在本次范围。

## 功能与行为

- 用户只需安装阅读一个 APK，不另装 Termux/Ubuntu/伴侣、无配对；模型在应用内配置（可恢复默认 `DEEPSEEK_API_KEY` 凭据，不迁移/不删旧 Key）。
- 进程内可切换会话；重启后本地记录可看但上下文不可恢复、需新建会话；SDK 仅接阅读 MCP。
- 运行时独立升级/回退：Android 侧 rc.3→rc.4→回退 rc.3；Windows x64 侧受管运行时应用内独立更新/回退（仓库基线仍 `0.3.0rc2`）。
- 更新/回退与对话保护相关实现见 `apps/reader/lib/features/reader/application/agent_chat_controller.dart`、`agent_runtime_update.dart` 及对应测试。

## 阶段成果

- Android 16 x86_64 模拟器（emulator-5556）专用 debug 入口通过真实 AppRuntime、内置 Node、官方 npm 干净安装、真实 MCP `list_sources`（本地模拟模型）、rc.3→rc.4→回退 rc.3 与退出释放 PID/端口（`docs/evidence/wave-7/android-single-app-smoke.md`）。
- 正式入口 release APK 在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、仅本地验收、不可商店发布）。
- Windows x64 受管更新独立测试通过（`docs/evidence/wave-7/windows-update-smoke.md`，旧基线夹具 `0.2.2rc2`→官方 `0.3.0rc2`）。

## 验收标准

- [x] `flutter analyze --no-pub` 无问题；`flutter test --no-pub` 1833 通过、约 8 跳过（本轮验证记录）。
- [x] Python 脚本测试 26 项、JS 离线闭包 84 项、Dart 离线测试 29 项通过（本轮验证记录）。
- [x] 工作流 `actionlint` 校验通过；文档个人前缀已清理。
- [ ] Android ARM64 真机与真实 API 模型验收（未验证；现有证据为模拟器与本地模拟模型）。
- [ ] 正式签名发布（当前 release APK 为 debug 签名，不可商店发布）。
- [ ] Windows 净机验收与 GitHub Actions 实际运行结果（见 `docs/platform-matrix.md`）。

## 依赖与待确认事项

- Android 真机（ARM64）与真实模型 API 验收待安排；正式签名与发布流程待确认。
- GitHub Actions 六端构建未在远程实际运行验证，按实际运行结果更新平台矩阵。

## 关联文档

- [Android 单 APK 内嵌 dsh](../../android-dsh.md)
- [dsh 更新](../../dsh-updates.md)
- [平台矩阵](../../platform-matrix.md)
- [Android 依赖表](../../evidence/wave-7/android-js-dependencies.md)
- 证据目录 `docs/evidence/wave-7/`

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-24 | 用户明确授权直接推送 main | 原仅推送中文化 CI 通知分支；现同次直推包含 Android 单 APK 内嵌 dsh、两端独立升级/回退与对话保护 | 仓库主干代码、测试、脚本、文档与验收证据 | 按用户指示提交并快进推送至 main，未创建 PR |
