<!-- managed-by: project-standards-template -->
# 版本与功能分支需求文档规范

`docs/versions/` 保存与功能分支绑定的版本或功能需求文档。文档应说明该分支要解决什么问题、交付哪些能力，以及满足什么条件才能完成验收。

本文件是目录规范。各需求目录中的 `README.md` 是相应功能分支的主需求文档，技术设计和具体实施任务通过链接关联。

本规范供所有 Agent 和开发者共用，通过[项目规范索引](../standards/README.md)按任务查阅；根目录和工具专用入口只引用规则，不复制本规范正文。

分支来源、同步方向、提交与 PR 以及 Git 写操作授权见 [Git 工作流规范](../standards/git-workflow.md)。本文件中的建立、切换、重命名或合并要求不构成操作授权，须在已有明确授权范围内执行。

## 目录组织

```text
docs/versions/
  README.md             # 本规范与需求索引
  _template.md          # 需求文档模板
  <需求标识>/
    README.md           # 该功能分支的主需求文档
```

需求标识使用稳定的版本号或简短名称，例如 `example-feature`。目录名不必与分支名相同，绑定关系必须在文档元信息中明确记录。

## 功能分支绑定

1. 每个功能分支必须有一份主需求文档，每份主需求文档绑定一个功能分支。同一分支的多个模块统一纳入该文档的范围；需求拆到多个功能分支时，分别建立文档并关联上级需求。
2. 文档必须记录完整、准确的功能分支名，包括路径和大小写。开展该分支的功能开发前，`绑定功能分支` 必须与 `git branch --show-current` 的实际输出一致。
3. 开始修改业务代码前，先找到当前分支绑定的需求文档，确认本次修改属于其需求范围。缺少文档或绑定不符时，先补齐需求和绑定信息，再开展功能开发。
4. 主干或集成分支（如 `main`）不作为功能分支填写。需求预先在主干整理时，可标记为 `待绑定`；建立功能分支后必须补齐绑定，才能进入功能开发。游离 HEAD 状态下应先切回相应功能分支核对。
5. 功能分支重命名时，同步更新绑定字段并记录原分支名。切换到其他需求分支时，应读取该分支对应的文档。
6. 合并后保留原功能分支名，并记录合并 PR 或提交；即使源分支被删除，也保留该绑定用于追溯。合并后的历史文档无需与当前主干名称一致。后续独立需求另建文档。

核对当前分支：

```bash
git branch --show-current
```

例如，实际分支为 `feature/example-feature` 时，`docs/versions/example-feature/README.md` 的绑定字段应填写该完整名称。示例名称需替换为仓库中的真实分支名。

## 必需元信息

主需求文档开头必须包含以下字段；需求状态与分支绑定状态分别记录。

| 字段 | 填写要求 |
| --- | --- |
| 需求标识 | 与所属目录一致的稳定标识 |
| 需求名称 | 简明描述该分支交付的需求 |
| 绑定功能分支 | 实际完整分支名；预先整理方案时可暂记 `待绑定` |
| 目标合并分支 | 计划合入的实际分支，例如项目声明的目标分支 |
| 需求状态 | 草稿、方案已确认、开发中、待验收、已验收、已合并或已取消 |
| 创建日期 | 首次建立文档的日期 |
| 更新日期 | 最近一次更新需求、绑定或状态的日期 |

有关联的 Issue、技术设计或实施计划时提供链接。已合并或已取消时补充合并记录或取消原因；状态变化须以实际记录为依据。

## 需求正文

正文至少说明以下内容，章节名称可按需求规模调整：

- **背景与目标**：用户是谁、现有问题是什么、该分支完成后带来什么变化。
- **交付范围**：本分支包含的需求、明确排除的内容，以及与其他分支或已有能力的边界。
- **功能与行为**：用户流程、主要能力、关键规则和异常行为，明确已有能力与待开发内容。
- **阶段成果**：较大版本的里程碑、依赖顺序和交付状态；小型需求可直接描述最终成果。
- **验收标准**：可以观察、验证的完成条件；验收后链接实际验证记录。
- **依赖与待确认事项**：外部能力、资源、产品决策及其对交付的影响。
- **关联文档**：技术设计、实施任务和相关需求的链接。

版本需求文档维护目标、范围和验收；技术设计与实施计划由项目约定并声明在项目规范或配置中的目录维护，实施计划需关联所属主需求文档。技术设计和实施计划引用适用规范，并将相关约束落实到设计选择、执行步骤和检查安排中，规则正文仍在对应主题单处维护。

## 维护与合并

- 建立功能分支时创建或补齐对应文档，功能开发开始前完成分支核对。
- 需求范围、行为或验收条件发生变化时，按下节处理并同步文档；实现和文档应保持一致。
- 每次提交前，核对实际功能分支（含 Git worktree 中检出的分支）对应的主需求文档是否需要更新；需要时直接同步并纳入本次提交，无需逐次询问，文档已准确时保留原样。操作步骤与候选范围保护见 [Git 提交 skill](../../.agents/skills/git-commit/SKILL.md)。
- 提交 PR 时引用主需求文档，说明本次交付覆盖的需求及验证结果。
- 验收与合并时更新状态和实际记录，保留历史绑定及未完成事项。方案确认、代码提交、验收通过和已上线分别按事实描述。
- 新增、重命名或结束需求时同步维护下方索引。

## 需求变更记录

变更的识别、影响评估、任务调整与恢复执行按 [AGENTS.md](../../AGENTS.md) 的“需求新增与调整”处理。本节规定需求、设计和计划如何记录，不另设审批流程。

- **确认归属**：同一需求的补充或修订更新其主需求文档；尚未合并的同一分支新增模块时，可纳入其主需求范围。明确作为独立需求或安排到后续版本的内容另建或关联相应文档。是否拆分功能分支仍遵守既有绑定与 Git 规范，不自动创建、切换分支或搬移改动。
- **同步当前执行方案**：主需求正文和验收标准反映最新有效要求，更新日期随实质变更维护；正在执行的技术设计同步受影响的接口、数据及实现约束，实施计划正文和实际任务清单同步执行步骤、依赖、批次、分工及验证安排。相关内容须在恢复受影响工作前更新一致，变更说明用于追溯，当前方案正文作为执行依据。各类信息在所属文档维护，通过链接关联，不复制多份正文。
- **保留变更依据**：涉及范围、接口、数据、依赖或验收的变更，在主需求文档追加记录，至少包含日期、来源或原因、原要求与新要求的差异、受影响范围及处理结果，并链接相关设计、任务和验收记录。记录变化后的依赖与验收条件，未变部分可注明沿用；用户未说明原因时记录其变更要求，不补造原因。
- **如实维护状态**：曾经完成或验收的记录保留，但受变化影响的部分重新列入实施和验收；当前整体状态按实际情况更新，不能沿用旧的“已验收”表示新范围已完成。已合并的历史需求保留原合并与验收事实，后续变化建立关联需求；已取消或被替代项说明原因和承接去向。
- **按影响记录**：简单文案更正或不改变行为、范围和验收的澄清，可直接修订正文并简要说明，无需创建独立变更单。需要用户决定的事项标为待确认，已明确的变化不重复请求确认。

## 文档模板

复制[需求文档模板](_template.md)后填写实际信息，删除占位内容；绑定字段须按当前功能分支核对。填写要求见上文“必需元信息”和“需求正文”。

## 需求索引

新增、重命名或结束需求时同步维护下表，至少记录文档位置、需求摘要、绑定功能分支和需求状态。需求状态按实际进度填写，未完成事项和阻塞写明依据。

| 文档 | 需求 | 绑定功能分支 | 需求状态 |
| --- | --- | --- | --- |
| `android-single-app-dsh/README.md` | Android 单 APK 内嵌 dsh 宿主、两端独立升级/回退与对话保护 | 待绑定 | 待验收 |
| `source-file-import/README.md` | 书架「添加书源」支持从本地 JSON / TXT 文件导入书源 | 待绑定（用户明确授权直接使用 `main`） | 开发中 |
| [book-source-large-import/README.md](book-source-large-import/README.md) | 支持导入 36 MB / 9,467 条大书源：文件导入上限 16 MiB → 64 MiB、体积判定统一 UTF-8 字节、地址下载 64 MiB / 300 秒、导入与仓库读写性能优化、书源管理页与选源交互优化、新增规模测试；2027-01-01 判重/校验口径对齐 Legado 全量导入（原始 URL + 名称判重、URL 为空/格式非法与空名称改 warning） | `dsh-20ac0cd4-6015` | 已发布（v1.0.21 / 1.0.21+22，PR #44 合并 `a0239cd`，2027-01-01；`flutter analyze --no-pub` 0 issue、全量 `flutter test --no-pub` +3890 通过 / ~14 跳过；真实 36 MB 附件端到端测试通过；Android 真机实测完成：预览 8589 ms、确认 1833 ms，新增 8597 / 已存在 41 / 冲突 745 / 无效 84；Windows 真机大书源导入实测未做）；2027-01-01 判重/校验口径变更待验收（版本号 `1.0.24+25`；真实 36 MB / 9,467 条附件空库测试：add=9467 / conflict=0 / invalid=0、落盘 9,467、重开读回 9,467、再次导入全部 existing（不新增、revision 不变）；全量检查计数与 PR/合并、真机验收待实际结果） |
| `app-self-update/README.md` | 书架手动「检查应用更新」，Android 应用内下载校验后调起系统安装，Windows x64 引导下载新版 ZIP（检查时机、自动重试、后台下载与 Windows 应用内更新已由 [background-app-update](background-app-update/README.md) 扩展，见该需求变更记录） | 待绑定（用户明确授权直接使用 `main`） | 开发中 |
| `multi-model-profiles-v2/README.md` | 内嵌 dsh 多模型配置档案（v2 配置存储、只读 v1 迁移、按档案隔离的本地 API Key 与重启一致性） | `feature/multi-model-profiles-v2` | 已发布试用版（`1.0.3+4` / `preview-f6e9a5c`；原 `1.0.2+3` 候选随本次发布；修复 `c5eb3c0`、`6ff7256` 已合入；真机/真实 API 模型未验证） |
| `modu-ui-handoff/README.md` | Modu UI 交接稿落地，覆盖八个视图、十二个用例与响应式规范 | `feature/modu-ui-handoff` | 已落地并随 `1.0.17+18` 发布 `preview-4f6cc58`（Release id `505855316`；CI run `53039303607` success；三项界面更新：圆形主题揭示、左右手侧边栏、搜书框下联想；提交 `a9e31d6`；离线设计稿与 Flutter 实现已落地，视觉细节待用户确认） |
| `reader-same-url-sources/README.md` | 同址异名书源同时保留（既有基线）；2026-12-26 扩展动态来源地址、搜索/发现字段规则、可搜能力判定与安全错误反馈；2027-01-01 判重/校验口径对齐 Legado 全量导入（原始 URL + 名称判重、URL 为空/格式非法与空名称改 warning；变更说明见 book-source-large-import） | `fix/reader-same-url-sources` | 已发布试用版（`1.0.3+4` / `preview-f6e9a5c`；离线验证通过；真实网站取书等待验证，整体仍为开发中；2027-01-01 判重/校验口径变更为工作区未提交改动，详见 [reader-same-url-sources/README.md](reader-same-url-sources/README.md) 与 [book-source-large-import/README.md](book-source-large-import/README.md)） |
| [discovery-source-selection/README.md](discovery-source-selection/README.md) | 换源分类、目录和图片内容兼容、更新网络中断修复；`main` 按改动选择 Android APK、Windows x64 ZIP，支持手动选择 | `fix/discovery-source-selection` | 已合并并随 `1.0.8+9` 发布 `preview-3362b4f`（CI run `52738316796` success；含自动 await 注入修复：`java.connect(...).getBody()` 与 `java.startBrowserAwait` 同步写法自动注入 await，解决动态发现源解析失败；Android APK 与 Windows x64 ZIP 资产 sha256 核对一致）；`1.0.7+8` / `preview-903a8de` run `52728924989` success（含 JS 运行时扩展：动态 `exploreUrl` 执行、`org.jsoup.Jsoup` 最小子集、`java.connect(url).getBody()`、`java.toast`/`longToast`、`java.startBrowserAwait`、`ruleExplore` 为空时整条回退 `ruleSearch`）；`1.0.6+7` / `preview-6f1b942` run `52686976157` success，Android APK 与 Windows x64 ZIP 资产 sha256 核对一致；`1.0.4+5` PR run `52016474822` 已通过全量 Flutter 检查与五端调试构建；2026-12-30 外部 runner 096 的 discover 与 search 流程均完成六项闭环与切章复验，证据在仓库外 handoff 目录；真机验收待用户完成；第三个漫画源动态分类与其他待验项保留 |
| [android-dsh-web-single-host/README.md](android-dsh-web-single-host/README.md) | Android 内置官方 dsh Web UI，以 Web 为唯一常驻宿主，保留原有 MCP、更新与回退 | `feat/android-dsh-web-single-host` | 草稿（文档已建立；Android WebView 宿主与官方 Web UI 渲染待实现、待实测，MCP/更新/回退沿用既有能力待回归） |
| `dsh-web-ui/README.md` | 内嵌 dsh 改为 WebView 渲染 dsh 官方 Web UI，并新增主导航第 4 个 tab「AI 助手」（旧自研会话 UI 停用待清理；双宿主待收敛） | `dsh-9a9929af-7f74` | 开发中（本地实现与前次离线验证完成；Android 目前阻止内置 Web、Windows 真机 WebView2 与 Android 真机未验证；提交/PR/合并/预发布待实际结果） |
| `android-webview-release-105/README.md` | 修复 1.0.5+6 发布构建的 Android release lint 异常，保留完整检查 | `fix/android-webview-release-105` | 开发中（PR #3 五端调试通过；main run `52212717495` Android release lint 异常；`1.0.5+6` 未发布；已改用 AGP 9.3.2 官方上游补丁修复，CI 待验） |
| `android-signing-release-cert/README.md` | Android APK 正式发布签名与首次迁移（修复 reusable workflow 未传 secrets、公开指纹改为 environment variable、以 `LEGADO_ANDROID_MIGRATION_FROM` 限定 `preview-db15d36` 一次性迁移例外） | `fix/android-signing-release-cert` | 已合并并随 `1.0.6+7` 发布 `preview-6f1b942`，`1.0.7+8` / `preview-903a8de` 同证书发布（PR #6 合并 `46596df7`，MERGED 2026-12-29T08:18:44Z；真实签名 run `52480352742` success，迁移告警触发并上传 signed 附件；`1.0.6+7` / `preview-6f1b942` run `52686976157` success 并同步 `updates/preview.json` 与 README；`LEGADO_ANDROID_MIGRATION_FROM` 撤下仍待 workflow 权限（未撤，不声称已撤）；本地回归与 flutter analyze 完成，flutter test 3 项既有 Windows/Node 环境基线失败已记录；Android 真机迁移安装验收无记录待补；main 分支保护未开启） |
| [icu-live-acceptance/README.md](icu-live-acceptance/README.md) | Icu 书源真实联网六阶段验收（发现分类 57 / 书单 3 / 搜索 37 / 详情 / 目录 128 章 / 正文 25 图片块），并修复验收暴露的 6 项解析与 JS 宿主能力缺口（列表容器 `&&` 合并、前置语句 + 同步 IIFE 自动 await、`checkKeyWord` 仅搜索生效、`ruleBookInfo` 的 `book` 上下文与 `coverUrl`、文字源 `imageStyle=FULL` 图文块、JS 传输失败归 `E_HTTP`） | `dsh-52f927f3-cd6e` | 已合并（PR #8 合并 `03bfb8c`）并随 `1.0.9+10` 发布 `preview-394d901`（Release id `504265132`；CI run `52793976920` success；三资产 sha256 与 `SHA256SUMS.txt` 核对一致；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步；`flutter test` +3079 ~8 全通过、`flutter analyze` 无 issue；真实联网六阶段通过，TLS reset 在重试内成功；证据见 [docs/evidence/icu-live-acceptance/README.md](../evidence/icu-live-acceptance/README.md)；真机验收待做）；`1.0.10+11` 已发布 `preview-14d0a2d`（Release id `504791307`；CI run `52881793405` success；三资产 sha256 与 `SHA256SUMS.txt` 核对一致；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步；`flutter test` +3171 ~9 全通过、`flutter analyze` 无 issue）；`1.0.11+12` 已发布 `preview-614359c`（Release id `504949615`；CI run `52904338593` success；三资产 sha256 与 `SHA256SUMS.txt` 核对一致；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步；`flutter test` +3192 ~9 全通过、`flutter analyze` 无 issue）；`1.0.12+13` 已发布 `preview-8204dcb`（Release id `505013103`；CI run `52916314224` success；三资产 sha256 与 `SHA256SUMS.txt` 核对一致；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步；`flutter test` +3205 ~9 全通过、`flutter analyze` 无 issue）；`1.0.14+15` 已发布 `preview-c6af740`（Release id `505462488`；CI run `52978797981` success；三资产 sha256 与 `SHA256SUMS.txt` 核对一致；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步；`flutter test` 3259 通过 / 9 跳过 / 0 失败、`flutter analyze` 无 issue）；`1.0.15+16` 已发布 `preview-cb0aa73`（Release id `505685044`；CI run `53011760048` success；三资产 sha256 与 `SHA256SUMS.txt` 核对一致；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步；`flutter test` 3348 通过 / 9 跳过 / 0 失败、`flutter analyze` 无 issue）；`1.0.16+17` 已发布 `preview-3356371`（Release id `505821074`；CI run `53034363454` success；五资产 sha256 与 `SHA256SUMS.txt` 核对一致；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步；`flutter test` 3660 通过 / 14 跳过 / 0 失败、`flutter analyze` 无 issue）；`1.0.16+17` 再次发布 `preview-d0b1b26`（Release id `505825344`；CI run `53034589886` success；三资产 sha256 与 `SHA256SUMS.txt` 核对一致；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步；`flutter test` 3399 通过 / 9 跳过 / 0 失败、`flutter analyze` 无 issue）；`1.0.18+19` 已发布 `preview-d21be94`（Release id `505968996`；CI run `53060153620` success；三资产 sha256 与 `SHA256SUMS.txt` 核对一致；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步；`flutter test` 3856 通过 / 14 跳过 / 0 失败、`flutter analyze` 无 issue）；`1.0.19` 正式版已发布 `v1.0.19`（Release id `506085881`；CI run `53080525990` success；四资产 sha256 与 `SHA256SUMS.txt` 核对一致，并附带版本号副本（`legado-cross-android-1.0.19.apk`、`legado-cross-windows-x64-1.0.19.zip`、`legado-cross-linux-x64-1.0.19.tar.gz`、`SHA256SUMS-1.0.19.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/icu-live-acceptance/README.md` 已同步，`updates/preview.json` 不因正式版而改；`flutter test` 3862 通过 / 14 跳过 / 0 失败、`flutter analyze` 无 issue）；`1.0.20` 正式版已发布 `v1.0.20`（Release id `506167309`；CI run `53094088095` success；四资产 sha256 与 `SHA256SUMS.txt` 核对一致，并附带版本号副本（`legado-cross-android-1.0.20.apk`、`legado-cross-windows-x64-1.0.20.zip`、`legado-cross-linux-x64-1.0.20.tar.gz`、`SHA256SUMS-1.0.20.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/icu-live-acceptance/README.md` 已同步，`updates/preview.json` 不因正式版而改；`flutter test` 3862 通过 / 14 跳过 / 0 失败、`flutter analyze` 无 issue）；`1.0.21` 正式版已发布 `v1.0.21`（Release id `506237318`；CI run `53105013390` success；八资产 sha256 核对一致——四资产与带版本号副本（`legado-cross-android-1.0.21.apk`、`legado-cross-windows-x64-1.0.21.zip`、`legado-cross-linux-x64-1.0.21.tar.gz`、`SHA256SUMS-1.0.21.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/preview.json` 不因正式版而改；`flutter test` 3898 通过 / 14 跳过 / 0 失败、`flutter analyze` 无 issue）；`1.0.22` 正式版已发布 `v1.0.22`（Release id `506273759`；CI run `53111062068` success；八资产 sha256 核对一致——四资产与带版本号副本（`legado-cross-android-1.0.22.apk`、`legado-cross-windows-x64-1.0.22.zip`、`legado-cross-linux-x64-1.0.22.tar.gz`、`SHA256SUMS-1.0.22.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/preview.json` 不因正式版而改；`flutter test` 3965 通过 / 14 跳过 / 0 失败、`flutter analyze` 无 issue）；1.0.23 正式版已发布 `v1.0.23`（Release id `506320541`；CI run `53113259258` success；八资产 sha256 核对一致——四资产与带版本号副本（`legado-cross-android-1.0.23.apk`、`legado-cross-windows-x64-1.0.23.zip`、`legado-cross-linux-x64-1.0.23.tar.gz`、`SHA256SUMS-1.0.23.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/preview.json` 不因正式版而改）；1.0.24 正式版已发布 `v1.0.24`（Release id `506363461`；CI run `53124558788` success；八资产 sha256 核对一致——四资产与带版本号副本（`legado-cross-android-1.0.24.apk`、`legado-cross-windows-x64-1.0.24.zip`、`legado-cross-linux-x64-1.0.24.tar.gz`、`SHA256SUMS-1.0.24.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/preview.json` 不因正式版而改）；1.0.25 正式版已发布 `v1.0.25`（Release id `506371570`；CI run `53126681760` success；八资产 sha256 核对一致——四资产与带版本号副本（`legado-cross-android-1.0.25.apk`、`legado-cross-windows-x64-1.0.25.zip`、`legado-cross-linux-x64-1.0.25.tar.gz`、`SHA256SUMS-1.0.25.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/preview.json` 不因正式版而改）；1.0.26 正式版已发布 `v1.0.26`（Release id `506426340`；CI run `53133055654` success；八资产 sha256 核对一致——四资产与带版本号副本（`legado-cross-android-1.0.26.apk`、`legado-cross-windows-x64-1.0.26.zip`、`legado-cross-linux-x64-1.0.26.tar.gz`、`SHA256SUMS-1.0.26.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/releases.json` 与 `updates/preview.json` 同步为最新正式版条目）；1.0.27 正式版已发布 `v1.0.27`（Release id `506479327`；CI run `53140750291` success；十二资产 sha256 核对一致——六资产与带版本号副本（`legado-cross-android-1.0.27.apk`、`legado-cross-windows-x64-1.0.27.zip`、`legado-cross-linux-x64-1.0.27.tar.gz`、`legado-cross-macos-universal-1.0.27.zip`、`legado-cross-ios-1.0.27.ipa`、`SHA256SUMS-1.0.27.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/releases.json` 与 `updates/preview.json` 同步为最新正式版条目）；1.0.28 正式版已发布 `v1.0.28`（Release id `506527823`；CI run `53146718686` success；十二资产 sha256 核对一致——六资产与带版本号副本（`legado-cross-android-1.0.28.apk`、`legado-cross-windows-x64-1.0.28.zip`、`legado-cross-linux-x64-1.0.28.tar.gz`、`legado-cross-macos-universal-1.0.28.zip`、`legado-cross-ios-1.0.28.ipa`、`SHA256SUMS-1.0.28.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/releases.json` 与 `updates/preview.json` 同步为最新正式版条目）；1.0.31 正式版已发布 `v1.0.31`（Release id `506710486`；CI run `53171244145` success；十二资产 sha256 核对一致——六资产与带版本号副本（`legado-cross-android-1.0.31.apk`、`legado-cross-windows-x64-1.0.31.zip`、`legado-cross-linux-x64-1.0.31.tar.gz`、`legado-cross-macos-universal-1.0.31.zip`、`legado-cross-ios-1.0.31.ipa`、`SHA256SUMS-1.0.31.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/releases.json` 与 `updates/preview.json` 同步为最新正式版条目）；1.0.32 正式版已发布 `v1.0.32`（Release id `506786881`；CI run `53181990315` success；十二资产 sha256 核对一致——六资产与带版本号副本（`legado-cross-android-1.0.32.apk`、`legado-cross-windows-x64-1.0.32.zip`、`legado-cross-linux-x64-1.0.32.tar.gz`、`legado-cross-macos-universal-1.0.32.zip`、`legado-cross-ios-1.0.32.ipa`、`SHA256SUMS-1.0.32.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/releases.json` 与 `updates/preview.json` 同步为最新正式版条目）；1.0.33 正式版已发布 `v1.0.33`（Release id `506847895`；CI run `53189321433` success；十二资产 sha256 核对一致——六资产与带版本号副本（`legado-cross-android-1.0.33.apk`、`legado-cross-windows-x64-1.0.33.zip`、`legado-cross-linux-x64-1.0.33.tar.gz`、`legado-cross-macos-universal-1.0.33.zip`、`legado-cross-ios-1.0.33.ipa`、`SHA256SUMS-1.0.33.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/releases.json` 与 `updates/preview.json` 同步为最新正式版条目）；1.0.34 正式版已发布 `v1.0.34`（Release id `506922892`；CI run `53199703599` success；十二资产 sha256 核对一致——六资产与带版本号副本（`legado-cross-android-1.0.34.apk`、`legado-cross-windows-x64-1.0.34.zip`、`legado-cross-linux-x64-1.0.34.tar.gz`、`legado-cross-macos-universal-1.0.34.zip`、`legado-cross-ios-1.0.34.ipa`、`SHA256SUMS-1.0.34.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/releases.json` 与 `updates/preview.json` 同步为最新正式版条目）；1.0.35 正式版已发布 `v1.0.35`（Release id `506951514`；CI run `53203631059` success；十二资产 sha256 核对一致——六资产与带版本号副本（`legado-cross-android-1.0.35.apk`、`legado-cross-windows-x64-1.0.35.zip`、`legado-cross-linux-x64-1.0.35.tar.gz`、`legado-cross-macos-universal-1.0.35.zip`、`legado-cross-ios-1.0.35.ipa`、`SHA256SUMS-1.0.35.txt`，旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md` 已同步，`updates/releases.json` 与 `updates/preview.json` 同步为最新正式版条目） |
| `app-icon/README.md` | 「页窗」应用图标与「映想」显示名：六端图标/启动图/托盘资源、确定性生成脚本与设计规范 | `feature/设计应用图标` | 已合并（PR #20 合并 `e231a17`）并随 `1.0.13+14` 发布 `preview-e231a17`（Release id `505259286`；CI run `52948161474` success；三资产 sha256 与 `SHA256SUMS.txt` 核对一致；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步；`flutter test` +3200 ~11 -3 为既有 Windows/Node 环境基线失败、`flutter analyze` 无 issue；五端实机验收待设备验证） |
| [source-risk-control/README.md](source-risk-control/README.md) | 书源风控首期（S1–S6）与二期（P1–P2）：403/429 不重试、退避抖动封顶、默认 UA、`E_RISK_CONTROL` 诊断码、草案字段级 diff、`verifyCandidate` 限速与关键词随机化、能力矩阵修正；二期新增 `detectChallenge` 挑战页识别（`challenge` 原因码）、引擎侧「验证弹窗 → Cookie 回写 → 同一请求只重发一次」闭环，以及 `java.startBrowserAwait` 统一 Dart 验证宿主（Android / Windows / macOS / iOS，Linux 降级） | `dsh-b77b8a6f-da1f` | 已合并（PR #29 合并 `4f6cc58`）并随 `1.0.17+18` 发布 `preview-4f6cc58`（Release id `505855316`；CI run `53039303607` success；4 资产 sha256 与 `SHA256SUMS.txt` 核对一致；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步）；已验收（首期 + 二期本地实现完成：首期 `flutter analyze` 0 issue、`flutter test` +3388 ~9 全通过；二期 `flutter analyze` 0 issue、分批串行定向测试 277 通过 0 失败，**全量 `flutter test` 未在本容器跑**、交由 GitHub CI；真实站点风控效果仅 1 条 403 挑战页命中，真机验证弹窗未实测） |
| [background-app-update/README.md](background-app-update/README.md) | 应用内后台下载与断点续传、自动检查（仅提示，不自动下载/静默安装）、所有失败自动重试 3 次与倒计时、重启恢复（自动续传不重置预算）、四端更新链路与发行/CI 扩展、进度填充下载按钮 | `feature/background-app-update` | 待验收（实现完成；本地 `flutter analyze` 无问题、目标测试集全通过，Android debug APK 与 Windows release 构建/启动验证通过，证据见 `docs/evidence/background-app-update/`；已发布试用版 1.0.16+17 `preview-d0b1b26`（Release id `505825344`；PR #28 合并 `d0b1b26`；CI run `53034589886` success；3 资产 sha256 与 `SHA256SUMS.txt` 核对一致）；前序 `preview-3356371`（Release id `505821074`；PR #27 合并 `3356371`；CI run `53034363454` success；5 资产含 macOS/Linux）、`preview-b306b7d`（Release id `505814072`；PR #26 合并 `b306b7d`；CI run `53031899616` success；4 资产，macOS unsigned 未上传；发布证据见 `docs/evidence/background-app-update/release.md`）；各端真机实测与签名公证待验证，验收项未勾选部分保持未勾选） |
| [source-compat-fix/README.md](source-compat-fix/README.md) | 得奇小说书源兼容修复（`@textNodes`、`replaceRegex @js:` + `source_parser` 接线、`jsLib` 全局注入、`java.ajax` 选项串与请求头转发）并恢复分类列表简介与字数 | `dsh-8817dc6e-04b9` | 待验收（修复、测试与文档已完成并本地提交，版本号 `1.0.22+23`；本地 `flutter analyze --no-pub` 0 issue、全量 `flutter test --no-pub` 3924 通过 / 14 条件跳过 / 0 失败；合并 `origin/main` 后由 PR CI 复验；真机与真实站点联网验收未做） |
| [ci-build-speedup/README.md](ci-build-speedup/README.md) | 自动化构建加速优化：PR/push 的 debug 收敛、`flutter test` 4 分片并行、正式签名由 `test-shards` 门控（上述 PR 调试构建与测试分片两项已被后续变更替代）、Python 3.12 预装版、Gradle/NDK/CMake/SPM 缓存、Windows `/MP` 与 CMake 并行、NDK 版本统一、concurrency 与 job 超时 | `dsh-808f8e13-b08b` | 开发中（`ci.yml`、契约测试与 `AGENTS.md` 改动完成，本地全量测试通过，PR 与合并后 main 实测待跑）；后续变更已调整范围：测试（`flutter analyze`/`flutter test`/Python 离线测试）移出 CI 改为本地手动运行、PR 调试构建与 `pr-targets` 已删除、macOS 签名/公证迁至 `release-auto.yml` 的 `notarize-macos`（`ci.yml` 只产出 unsigned 包），详见需求文档「后续变更」 |
| [ci-agile-release/README.md](ci-agile-release/README.md) | 五端自动发版（Android/Windows/Linux/macOS/iOS）与 iOS 未签名 IPA、macOS 安装包及 PR/macOS 构建排队优化 | `ci/auto-release-macos-ios` | 已合并 |
| [ci-platform-selective-release/README.md](ci-platform-selective-release/README.md) | 按平台路径选端构建与单平台正式版发布：只有共有代码改动才五端全选，单平台原生目录与专属脚本只构建对应平台，单平台正式版 Release 只含该平台资产并注明平台 | `ci/platform-selective-release` | 开发中（`ci.yml` 选端与汇总、契约测试、`AGENTS.md` 与需求文档已在工作区改动；PR 与合并后 main 实测待跑） |
| [reader-unicode-preload-download/README.md](reader-unicode-preload-download/README.md) | 正文乱码修复（字面 `\uXXXX` / `\u{...}` 解码、代理对与 2 轮有界、正文链/图文块/缓存读回/块文本 4 处挂载、`HtmlFormatter` 先解实体再剥标签）、章节预加载（默认 1 章，设置 0–24 可调、复用章节缓存、按 bookId 串行+去重+跳过已缓存、与整本下载互斥）、整本下载（目录全部章节、已缓存自动跳过、开始/暂停/继续/取消/进度、`reader.download.state.v1.<bookId>` 持久化与 `running → paused` 恢复、Android 前台服务保活 `legado/reader_download` 通道） | `dsh-4b163297-f5d5` | 开发中（正文修复、预加载、整本下载 Dart 侧与 UI 已实现；本地 `flutter analyze --no-pub` 0 issue、全量 `flutter test --no-pub --concurrency=4` `+4252 ~14: All tests passed!`（4252 通过 / 0 失败 / 14 跳过）、定向测试 265 通过；Android 前台服务壳（`ReaderDownloadService` / `ReaderDownloadChannel`、manifest 三项权限与服务组件、通知图标）已实现、未编译实跑；六端构建/真机未做；`@js:` 正文后处理截断为已知限制） |
| [reader-immersive/README.md](reader-immersive/README.md) | 阅读页三项需求：移动档悬浮抽屉收窄为 `min(64vw, 240px)` 并移除边缘把手；文字阅读沉浸浮层、底部小进度与隐藏状态栏（`hideStatusBar`）；翻页动画默认 `cover`（`pageTurnAnimation` 已落地：`slideFade` / `cover` / `none`，cover 280 ms `easeOutCubic`，滑淡 210 ms / 4.5%） | `dsh-7df910de-671d` | 已完成，待发布 v1.0.29+30（侧边栏收窄去把手、沉浸浮层 / 小进度 / `hideStatusBar`、翻页动画 `pageTurnAnimation` 已落地 Flutter；`flutter analyze --no-pub` 零 issue、`flutter test --no-pub test/features/reader` 1211 通过 / 1 设计内 skip、`validate_flows.py` 退出码 0；本地提交并合并 `origin/main`，PR 与 CI 待跑；真机与读屏未验证） |
| [platform-capability-p0/README.md](platform-capability-p0/README.md) | 全平台统一适配层与桌面系统代理：集中式平台能力矩阵（PlatformCapabilities）与各平台门禁改读、Windows/macOS/Linux 系统代理读取、鸿蒙（手机 + 2in1）前置准备（目标合并分支 main） | feat/platform-capability-p0 | 待验收（工作区已实现并提交，PR #88 已开；全量 analyze/test 结果见 PR #88 验证记录；Windows/macOS 运行待验证；鸿蒙未构建；2027-01-01 更新） |
| [ip-dialer-budget-flaky/README.md](ip-dialer-budget-flaky/README.md) | 修复 IP 拨号预算用例时间敏感失败：`IpConnectionDialer` 注入可控时间源，消除「截止时间耗尽后不再继续拨号」用例对 1ms 真实墙钟的依赖 | `fix/ip-dialer-budget-flaky` | 待验收（本地修复完成；`flutter analyze --no-pub` 0 issue、定向测试重复运行全通过；PR 与 CI 待跑） |
| [background-keep-alive/README.md](background-keep-alive/README.md) | 后台保活（Android 前台服务常驻、iOS 有限后台任务；Dart 模型/服务层/控制器/租约绑定封装 `legado/keep_alive` 通道、设置页入口、`main.dart` 装配与原生通道，桌面与 Web 不支持） | `dsh-e8a92c28-408d` | 待验收（实现完成：Dart 模型/服务层/controller/bindings、设置页 UI、路由、`main.dart` 装配与运行期租约来源 `app_update`/`agent_install`/`agent_host`、原生 Android·iOS 代码与设计稿；离线验证 `flutter analyze --no-pub` 无 issue、全量 `flutter test --no-pub` 4 分片单实例逐片合计 4198 通过 / 14 跳过 / 0 失败、定向 75 通过、设计稿 `validate_flows.py` 0 失败（测试代码已于 2027-01-02 按用户要求删除，历史验证记录），证据见 [docs/evidence/background-keep-alive/README.md](../evidence/background-keep-alive/README.md)；**APK 未构建、aapt2 合并后权限未核验、无真机/模拟器证据**，Android 前台服务与厂商 ROM 电池/自启动白名单、iOS 有限后台任务待验证，整体仍标「待验证」） |
| [reader-body-json-residue/README.md](reader-body-json-residue/README.md) | 正文 JSON 残留修复：字面 `<br\/>`（`\/` 未还原）与内联 JSON 字段残留（`cle_id":6646,"chapter_id":5259137,"content":"“`）清洗；新增 `decodeJsonStringEscapes` / `normalizeEscapedBody` / `extractJsonContentField` 与统一入口 `normalizeBodyText`；分页按页规范化合并；缓存 payload 增 `escapesNormalized` 标记与旧缓存兜底 | `fix/reader-json-escape` | 已发布（v1.0.33 / 1.0.33+34；PR #102 合并 `4b172da`；2027-01-01 发布 `v1.0.33`（Release id `506847895`，publishedAt 2027-01-01T19:58:05Z；自动构建 run `53189321433` success、自动发布 run `53190179914` success；十二资产 sha256 与 `SHA256SUMS.txt` / `SHA256SUMS-1.0.33.txt` 核对一致）；原验证记录：`flutter analyze --no-pub` 0 issue、定向 8 文件 212 通过、全量 `flutter test --no-pub --concurrency=4` `04:57 +4638 ~14: All tests passed!`（4638 通过 / 0 失败 / 14 跳过）；按 main 上 fcf9b3a 门禁政策测试代码不纳入仓库；真机与真实站点未验证） |
