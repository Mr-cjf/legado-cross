<!-- managed-by: project-standards-template -->
# multi-model-profiles-v2：内嵌 dsh 多模型配置档案

| 字段 | 内容 |
| --- | --- |
| 需求标识 | multi-model-profiles-v2 |
| 需求名称 | 内嵌 dsh 多模型配置档案（v2 配置存储、只读 v1 迁移与重启一致性） |
| 绑定功能分支 | feature/multi-model-profiles-v2 |
| 目标合并分支 | main |
| 需求状态 | 开发中 |
| 创建日期 | 2026-12-24 |
| 更新日期 | 2026-12-24 |

## 背景与目标

内嵌 dsh 模式原先只有单套模型配置（`agent_host/config.v1.json`，单 `model` 对象）：用户要在不同 Provider / Model / Base URL / 代理 / 推理强度 / Max Tokens 之间切换时只能反复改写同一配置，且无法保留多个备用模型。本分支在保持既有单模型配置兼容的前提下，引入多模型配置档案（`config.v2.json`），提供模型列表、添加/编辑/设为当前/删除与按档案的 API Key 管理，并保证保存、重启与失败回滚之间的一致性。

分支当前位于 `feature/multi-model-profiles-v2`（提交 `dcb4e03` 功能实现、`ca703e8` 重启一致性与高级设置折叠），**尚未合并、未发布**，不构成已发布能力。

## 交付范围

- 多档案配置模型与存储：`AgentHostConfig`（schemaVersion 2、`modelProfiles` + `activeId`）、`FileAgentHostConfigStore`（只读 v1 迁移、首次保存才写 v2、v2 损坏报错不回退）。
- 模型配置两级对话框：列表页（当前使用摘要、添加模型、设为当前、编辑、删除）与编辑页（Provider/Model、折叠的高级设置、API Key 状态与清除、Android 本机凭据说明与恢复默认凭据）。
- 控制器一致性：只有影响当前使用档案（active）的保存/切换/清除 Key 才重启内嵌宿主；配置或凭据保存失败、重启失败的回滚与报错。
- 对应 Dart 测试（配置契约与存储、控制器、对话框、Android 内嵌约束）。
- 需求文档与 `docs/agent-integration.md`、`docs/architecture.md`、`docs/roadmap.md`、`docs/versions/README.md` 的多模型说明。

明确排除：账号登录、模型列表自动发现/自动拉取、自动导入外部配置（如 CC Switch）；v2→v1 回写；密钥语义的进一步调整（另行安排后同步本文档）；改变现有历史证据与下载入口。

## 功能与行为

### 配置模型（`config.v2.json`，schemaVersion 2）

- 顶层字段：`modelProfiles`（至少一个档案，`id` 唯一）、`activeId`（必须指向已存在档案，默认 `default`）、可直接使用的 `model`（当前 active 档案的投影，启动与读取旧接口均使用它）；未知顶层字段保留。
- 档案 `id` 格式 `^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`；`name` 可选，为空时界面展示名取该档案的 `model` 字符串。
- 每个档案的模型字段：`provider`（默认 `deepseek-official`）、`model`（默认 `deepseek-v4-flash`）、`credentialRef`（默认 `DEEPSEEK_API_KEY`，格式 `^[A-Z][A-Z0-9_]{0,63}$`，决定从凭据库读取哪个 Key / 注入哪个环境变量）、`baseURL` 与 `proxyURL`（可选，须为绝对 http(s) URL，不含 userinfo/query/fragment，`baseURL` 路径为空或 `/`；明文 http 会明文传输 API Key）、`reasoningEffort`（`off` / `low` / `high` / `max`，或留空不设置）、`maxTokens`（`1`–`9007199254740991` 的整数，或留空不设置）。取值不合法按 `invalidConfig` 报错。
- 配置文件本身不含 API Key；API Key 仍单独存于 `model-credentials.v1.json`，按 `credentialRef` 键保存。界面不提供修改 `credentialRef` 的入口，新增档案沿用默认 `DEEPSEEK_API_KEY`，因此多个档案默认共用同一个已保存 Key。

### 入口与操作

- 书架「AI 助手」进入会话页；会话页顶栏「模型配置」打开对话框；未保存 API Key 时的横幅「去配置」打开同一对话框。
- 列表页：当前使用摘要、「添加模型」按钮、每个档案卡片（当前项带「当前使用」徽章且不显示「设为当前」，其他项有「设为当前」，所有项可「编辑」「删除」）、底部提示「API Key 以明文保存在本机应用数据目录，请勿共享该目录。」、「取消」/「完成」。
- 编辑页：Provider、Model；可折叠的高级设置（默认折叠）含 Base URL、代理 URL、推理强度下拉（不设置 / 关闭(off) / 低(low) / 高(high) / 最高(max)）、Max Tokens；API Key 输入框与状态（「已保存（不显示）」或「未填写」），已有 Key 时输入框留空表示不修改，不回显已存 Key；已保存 Key 时显示「清除 API Key」并需二次确认；保存进行中禁止返回与点击遮罩关闭。新增档案自动取首个未使用的 `profile-N` 作为 `id`；编辑保留原 `id` 与 `name`。
- 生效范围：**只有影响当前使用档案（active）的操作才会重启内嵌宿主**——设为当前、编辑 active 的模型参数、为 active 写入新 Key、清除 active 的 Key；新增档案或编辑/清除非 active 档案只保存到磁盘，不重启、不打断会话，关闭对话框后提示「模型配置已保存」。影响 active 且确实触发重启时提示「已保存，正在重启内嵌 Agent…」。

### 存储、只读迁移与 v2 缺失/损坏

- 读取顺序：`config.v2.json`（主文件；损坏时可回退有效 `config.v2.json.bak` 备份）→ 仅当 v2 主文件与备份均不存在时读取 `config.v1.json` → 两者都不存在时使用默认配置（单个 `default` 档案：`deepseek-official` / `deepseek-v4-flash` / `DEEPSEEK_API_KEY`）。
- **只读 v1 迁移展示**：只有 v1 时，读取会把单模型迁移为单个 `default` 档案（`name` 为空，展示名为 model 值），保留 provider、model、credentialRef、baseURL、proxyURL、reasoningEffort、maxTokens 及未知顶层字段；读取不写入、不修改 `config.v1.json`，也不因读取而生成 v2。
- **首次保存才写 v2**：添加、编辑、设为当前、删除等任一配置保存动作才以原子写（临时文件 flush + 原子重命名替换，发布前将有效旧主文件轮转为 `config.v2.json.bak`）落盘 `config.v2.json`；之后优先读 v2，v1 不再被读取也不再更新。
- **v2 损坏/非法报错**：v2 存在但不是可解析对象或结构非法（如 schemaVersion 非 2、缺少或空的 `modelProfiles`、`activeId` 缺失或不存在）→ `invalidConfig` 报错（`agent host config is corrupt/invalid: ...`），**绝不回退读取 v1，也绝不覆盖原文件**；v1 损坏或非法同样报 `invalidConfig` 且不覆盖 v1。表现：启动内嵌时读取失败则不启动宿主，Gate 显示「读取内嵌 Agent 模型配置失败：…」并可点「去配置」；模型配置对话框显示「读取模型配置失败：…」并以默认值展示列表，允许重新填写保存（保存后写入新的 v2）。
- **v2 文件缺失会再次按 v1/default 读取**：`config.v2.json` 与 `config.v2.json.bak` 都不存在（例如仅 v2 文件被删除）时，读取重新回到 v1（存在时）或默认配置（v1 也不存在时）；v1 保持迁移前内容，因此迁移后对多档案或当前模型的改动不会保留。
- **单向迁移/降级语义**：只做 v1→v2 单向迁移，不提供 v2→v1 回写；v2 写入后 `config.v1.json` 保持原样不被更新。不识别 v2 的旧版单模型代码只会读到未更新的 v1 快照；回退到旧版不会得到多档案或迁移后的改动。删除 v2 回到 v1/default 不等同于把 v2 内容降级写回 v1。

### active 与其他档案的区别

- `activeId` 指向的档案是运行时实际使用的模型：启动/重启宿主时按 active 的 provider、model、baseURL、proxyURL、reasoningEffort、maxTokens 生成启动参数，并读取其 `credentialRef` 对应的 API Key（默认注入 `DEEPSEEK_API_KEY` 与可选 `DEEPSEEK_BASE_URL`、`HTTP(S)_PROXY`）。
- 非 active 档案只是保存的备用项：可增删改、可清除其 `credentialRef` 的 Key（不重启），但不影响当前宿主行为；设为当前后即按 active 生效规则处理。
- 多档案共用同一 `credentialRef` 时共享一个已保存 Key：清除 Key 会作用于该 `credentialRef` 下的所有档案；删除档案不影响该 Key。

### 重启、历史与失败处理

- 影响 active 且需要重启时，重启内嵌宿主会中断当前回合并丢失会话上下文；本地历史记录仍可查看，需新建会话继续（界面提示「内嵌 Agent 已重启，会话上下文已丢失，本地历史仍可查看，请新建会话继续」；回合进行中被中断时提示「已中断当前回合，会话上下文已丢失，本地历史仍可查看，请新建会话继续」）。重启后重新打开历史会话会尝试 `session/resume`，失败按新会话打开并提示上下文丢失。
- 宿主已重启但原会话未能恢复时，新配置已生效且不回滚；界面保留切换锁、旧会话视图禁止发送，直到重新打开或新建会话。
- **配置与凭据保存失败**：配置写入失败 → 报错「保存模型配置失败：…」，不写 Key、不重启；配置已写入但 Key 保存失败 → 尽力回滚到先前配置并报错，不重启；清除 Key 失败 → 报错「清除 API Key 失败：…」，Key 保留。失败均以错误信息返回并在对话框/会话错误区展示，对话框保持打开（不显示成功提示）。
- **重启失败**：修改 active 配置/切 active/写入 Key 后重启失败 → 回滚到先前配置（写入不生效）并显示「已保存配置，但重启内嵌 Agent 失败…」，列表恢复原当前模型；仅清除 active Key 后重启失败 → 配置未变不回滚（Key 已被清除），显示「已清除 API Key，但重启内嵌 Agent 失败…」；回滚本身失败仅记录调试日志。重启失败可能留下切换锁，下一次模型配置保存可接管重试。

### 删除模型与清除 Key

- 删除任意档案需确认：「删除模型配置？」/「将删除「<展示名>」；不会删除已保存的 API Key。」删除只移除配置项，不清理 `model-credentials.v1.json` 中已保存的 Key。
- 删除非当前档案：只保存，不重启，当前模型不变。
- 删除当前档案：顺位选择剩余档案中的第一个作为新的 active 并触发重启；仅剩一个档案时拒绝删除并提示「至少保留一个模型配置」。
- 清除 API Key 需确认：「清除已保存的 API Key？」/「清除后需要重新填写并保存 API Key，内嵌 Agent 才能调用模型。」清除只删除所选档案 `credentialRef` 对应的已保存 Key；清除后该凭据下所有档案均无可用 Key，需重新填写并保存。

### Android 约束

- Android 本机内嵌只支持默认凭据变量 `DEEPSEEK_API_KEY`：若 active 档案的 `credentialRef` 不是 `DEEPSEEK_API_KEY` 且该凭据下已存有 Key，启动内嵌被拒并提示「当前安卓内嵌运行时只支持默认 DEEPSEEK_API_KEY，请改用默认凭据后再启动内嵌 Agent」（未存 Key 时不报此错）。
- Android 对话框显示本机说明（仅支持默认凭据、仍需联网调用模型、API Key 与模型配置保留在 App 内），active 使用非默认凭据时额外显示恢复横幅，点击「恢复默认凭据」仅把 active 档案的 `credentialRef` 改回默认：不迁移、不删除旧 Key、不显示旧键名/Key 明文，也不自动保存，恢复后仍需确认/填写 API Key 并保存（默认凭据下已有 Key 时显示「已保存（不显示）」，留空保存不覆盖）。
- Android 下以下操作被拒且不落盘：把使用非默认凭据的档案「设为当前」；保存仍为非默认凭据的 active 档案；删除 active 后被顺位选中的档案为非默认凭据。非 active 档案的编辑不触发该限制；非 Android 模式不显示恢复入口，并沿用原 `credentialRef` 保存。
- 现有 Android 证据沿用（`docs/evidence/wave-7/android-single-app-smoke.md`、`docs/evidence/wave-7/android-release-ui.md`；模拟器、debug 证书、仅本地验收，无真人模型/密钥）；真实 API 模型与 ARM 真机未在 Android 验证，不构成官方 Android 支持。

### 明确不承诺

- 不支持账号登录、模型列表自动发现/拉取；Provider 与 Model 由用户手动填写。
- 不自动导入 CC Switch 或其他外置工具配置；不把 App 内模型设置或 API Key 发给外接 dsh。
- 不属于已发布版本内容；分支未合并前不在任何发布说明或下载入口中宣称可用。

## 阶段成果

- `dcb4e03`：多模型配置档案（WIP 隔离）——配置模型 v2、存储只读迁移、两级对话框、控制器与测试。
- `ca703e8`：多模型配置重启一致性与高级设置折叠、`lastHostConfigRestarted` 保存提示条件。
- 分支改动 19 个文件（10 个源码、9 个测试），当前 HEAD 后在本地分支；尚未合并到 `main`。
- 本轮仅补文档，未新增或改动测试/源码，未执行 Flutter 验证。

## 验收标准

- [ ] 配置契约与存储（`apps/reader/test/services/agent_host/contract_test.dart`、`file_agent_host_config_store_test.dart`）：v2 编解码与校验、v1 只读迁移为单 default 档案、读取不写 v2、首次保存才写 v2 且不改 v1、v2 损坏/非法报 `invalidConfig` 不回退 v1 不覆盖、v2 缺失回退 v1/默认、单向语义。
- [ ] 控制器（`apps/reader/test/features/reader/agent_chat_controller_test.dart`）：active 判定与是否重启、保存 Key 失败回滚、重启失败回滚/不清 Key、清除 active 与非 active Key 差异、登录/锁状态处理。
- [ ] 对话框与界面（`agent_chat_dialog_test.dart`）：两级页面、当前使用徽章与按钮、高级设置折叠、添加/编辑/设为当前/删除、删除不清理 Key、仅剩一个拒绝删除、错误内联展示、窄屏大字号不溢出。
- [ ] Android 约束（`android_embedded_agent_test.dart`）：本机说明、恢复默认凭据入口与不删旧 Key/不泄露旧键名、非默认凭据 active 的启动/保存/设为当前/删除顺位拒绝。
- [ ] `apps/reader` 下 `flutter analyze --no-pub` 与 `flutter test --no-pub` 统一验证通过并记录结果（本轮仅文档，验证记录待统一执行后回填）。
- [ ] 文档同步：`docs/agent-integration.md`、`docs/architecture.md`、`docs/roadmap.md`、`docs/versions/README.md` 与本文档一致；合入 `main` 前复核需求状态与绑定。

## 依赖与待确认事项

- 后续密钥语义变更（另行安排）将影响本文档与 `agent-integration.md` 的 Key 存储/共用/清除描述，届时同步更新。
- 合并、发布与推送未获本轮授权；分支验证与验收状态由主代理按统一验证结果更新。
- Android 真机与真实模型验证仍属既有 Android 单 APK 路线待办，不在本分支范围。

## 关联文档

- [Agent 接入与内嵌 dsh](../../agent-integration.md) §11（多模型配置档案见 §11.8）
- [架构设计](../../architecture.md) §2.5
- [路线图](../../roadmap.md) 进行中的功能分支
- [需求索引](../README.md)
- [android-dsh.md](../../android-dsh.md)、[dsh-updates.md](../../dsh-updates.md)
- 源码：`apps/reader/lib/services/agent_host/agent_model_config.dart`、`file_agent_host_config_store.dart`、`agent_host_layout.dart`、`apps/reader/lib/features/reader/application/agent_chat_controller.dart`、`agent_settings_gateway_impl.dart`、`apps/reader/lib/features/reader/presentation/agent_chat/model_config_dialog.dart`、`agent_chat_page.dart`、`embedded_agent_gate.dart`

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-24 | 功能分支 `feature/multi-model-profiles-v2` 要求按项目模板补齐分支绑定与多模型配置说明 | 原无绑定需求文档、无多模型说明 → 新增需求文档与相关文档补充 | 文档 | 新增本文件、需求索引行，并更新 `docs/agent-integration.md`、`docs/architecture.md`、`docs/roadmap.md`；未改代码、测试、历史证据与下载入口 |
