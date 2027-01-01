<!-- managed-by: project-standards-template -->
# 参与 `legado-cross` 开发

本文件面向人类贡献者。开始修改前，请先读取仓库根目录的 [AGENTS.md](AGENTS.md)；所有 Agent 与开发者共用同一套规则入口，主题规范的正文只在 [`docs/standards/`](docs/standards/README.md) 维护一份。

## 开始之前

1. 阅读 [AGENTS.md](AGENTS.md) 的任务表，按本次任务加载对应主题文档。
2. 修改任何文件前，先按[工作区与信息保护规范](docs/standards/workspace.md)查看工作区状态，保留已有修改、运行数据和本地配置。
3. 功能开发前，按[版本与功能分支规范](docs/versions/README.md)确认当前分支绑定的需求文档，以及本次改动是否在需求范围内。
4. 查看项目配置 `.project-standards.yml` 中声明的分支角色、保护名单、对比基线、验证命令与预算；没有声明的不要猜测。

## 提交与评审

- 提交信息使用 `<type>: <描述>` 格式，具体类型与 PR 流程见 [Git 工作流规范](docs/standards/git-workflow.md)。
- 需要生成提交信息或执行提交时，按 [Git 提交 skill](.agents/skills/git-commit/SKILL.md) 的只读预检、授权边界和验证记录执行；skill 入口本身不授权 Git 写操作。
- 修改配置、环境变量模板或发布流程前，阅读[配置与发布规范](docs/standards/configuration-release.md)。
- 接入外部服务或第三方系统前，按[外部系统接入规范](docs/standards/external-integrations.md)完成契约核对、沙箱验证与接入记录。

## 验证与交付

- 按[验证与交付规范](docs/standards/verification.md)选择与实际改动相关的检查；项目声明的验证命令为 `pwsh -NoProfile -Command 'Set-Location -LiteralPath apps/reader && flutter analyze --no-pub'`（原 `flutter test --no-pub` 已不适用：Flutter 测试代码已于 2027-01-02 按用户要求删除），执行时遵守授权与预算。
- 交付时说明实际改动、验证结果、未执行项和剩余阻塞；未执行的检查不得写成通过。
- 凭据、`.env`、日志、数据卷和未脱敏业务数据不得提交；示例只使用安全占位符。
- 修改规范或流程时，同步更新受影响的入口、索引与引用，不复制多份正文。

## 需求变化

需求新增、调整或取消时，按 [AGENTS.md](AGENTS.md) 的「需求新增与调整」和[版本与功能分支规范](docs/versions/README.md)处理：同步主需求文档与变更记录，受影响工作按新条件重新验证，已明确的变化不重复请求确认。
