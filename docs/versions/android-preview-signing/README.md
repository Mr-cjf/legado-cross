<!-- managed-by: project-standards-template -->
# android-preview-signing：Android APK 预览签名工作流

| 字段 | 内容 |
| --- | --- |
| 需求标识 | android-preview-signing |
| 需求名称 | 手动触发、仅针对 main 的 Android APK 预览签名试用工作流 |
| 绑定功能分支 | ci/android-preview-signing |
| 目标合并分支 | main |
| 需求状态 | 开发中 |
| 创建日期 | 2026-12-27 |
| 更新日期 | 2026-12-27 |

## 背景与目标

试用版发布需要复用正式发布证书重签测试 APK，但当前流程缺少从已完成的 CI 运行中取回测试附件、校验并重签的独立工作流。本分支新增手动触发的 Android APK 预览签名工作流，把来源运行、测试附件与签名材料按运行 ID 与提交 SHA 绑定校验，避免误签其他运行或分支的产物。

## 交付范围

- 新增 `.github/workflows/android-preview-signing.yml`，仅接受 `Mr-cjf/legado-cross` 的 `main` 分支 `workflow_dispatch` 手动触发。
- 校验来源运行属于当前仓库、来自 `ci.yml`、为 `main` 分支、`head_sha` 与输入的 `source_sha` 一致；校验来源提交可达于当前 `main` 历史。
- 校验来源运行中必需作业成功、失败项仅限生产签名及其汇总作业；按来源版本与 SHA 精确匹配唯一未过期的测试附件。
- 校验测试附件 SHA-256、zipalign 对齐，使用 `android-preview-signing` 环境的发布证书重签，校验正式签名与旧版兼容性后上传签名附件。
- 不包含：Windows 原包处理、生产签名改动、工作流自动触发其他测试。

## 功能与行为

- `workflow_dispatch` 输入 `source_run_id` 与 `source_sha`；`if` 条件限定仓库、`refs/heads/main` 与事件名，脚本内再精确检查 `GITHUB_REF`。
- 通过 `git show "$SOURCE_SHA:apps/reader/pubspec.yaml"` 将原始 YAML 写入 `$RUNNER_TEMP/source-pubspec.yaml`，Python 端由 `check_android_artifact.read_version` 直接读取该 YAML 文件，不再经过 GitHub API JSON 或 base64 解码。
- 签名材料仅通过 `android-preview-signing` 环境 secrets 注入，缺失时直接失败并写入 step summary，不生成附件。
- 签名后执行 `check_android_artifact.py` 与 `compare_android_signers.py` 校验，签名不兼容或不可验证时不上传正式签名附件。

## 阶段成果

当前仅完成工作流文件与分支需求文档，尚未在 GitHub 上触发验证。

## 验收标准

- [ ] 工作流 YAML 可解析，`run` 块 shell 语法检查通过。
- [ ] 来源运行、作业、附件与版本校验逻辑覆盖 `main` 与 `source_sha` 绑定要求。
- [ ] `android-preview-signing` 环境与 secrets 已配置后，手动触发可完成重签与签名校验。
- [ ] 在真实仓库 `main` 分支验证通过后记录运行链接。

## 依赖与待确认事项

- 需在仓库 `android-preview-signing` 环境中配置 `LEGADO_PREVIEW_ANDROID_KEYSTORE_BASE64`、`LEGADO_PREVIEW_ANDROID_STORE_PASSWORD`、`LEGADO_PREVIEW_ANDROID_KEY_ALIAS`、`LEGADO_PREVIEW_ANDROID_KEY_PASSWORD` 四个 secrets。
- 推送该分支需要 GitHub token 具备 `workflow` scope；当前 gh 认证范围仅 `gist`、`read:org`、`repo`，缺少 `workflow` scope，需补充授权后重试推送。

## 关联文档

- 项目规范：[版本与功能分支需求文档规范](README.md)
- Git 工作流：[Git 工作流规范](../../standards/git-workflow.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-27 | 用户授权独立试用 CI 接入 | 新建分支需求文档与预览签名工作流 | `.github/workflows/android-preview-signing.yml`、本目录 | 已建立绑定文档，工作流待仓库验证 |
