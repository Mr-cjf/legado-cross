# app-update-notes：应用更新页展示更新内容与价值点

| 字段 | 内容 |
| --- | --- |
| 需求标识 | app-update-notes |
| 需求名称 | 应用更新页展示更新内容与价值点（结构化发布说明：亮点 + 本版更新 + 修复） |
| 绑定功能分支 | `feat/app-update-notes`（建议名，分支待创建；创建前按 `待绑定` 处理，创建后以 `git branch --show-current` 实际输出回填并核对） |
| 目标合并分支 | main |
| 需求状态 | 开发中（实现中） |
| 创建日期 | 2027-01-02 |
| 更新日期 | 2027-01-02 |

## 背景与目标

现有应用更新流程（见 [app-self-update](../app-self-update/README.md)、[background-app-update](../background-app-update/README.md)）已经能在发现新版本后提示、下载、校验并安装，但更新对话框/更新页只说明「有新版本、版本号、大小」，**不告诉用户这次更新了什么、有什么价值**：Release 说明（`updates/releases.json` / GitHub Releases API / `updates/preview.json` 回退源的 `body`）里虽已生成了 `## 本版更新` 等章节，但 App 侧没有解析、没有持久化、也没有展示。

用户反馈：更新页不说明更新内容与价值点，用户无法判断是否值得更新。

本分支（`feat/app-update-notes`）完成后：

- 发布说明结构化：`## 本版更新` 下用三级小节区分**亮点**（面向用户的价值点）、**更新内容**与**修复**；空组不输出；旧格式回退为 `updates`。
- App 解析并透传：`AppReleaseNotes{highlights, updates, fixes, changes}` 与 `AppRelease.notes`（默认 `null`），从 Release 说明解析后沿检查 → 管理器 → 持久化 → UI 全链路透传。
- 更新页展示「本次更新」卡片：按**已获用户确认（2027-01-02）的设计稿**展示亮点、更新内容分组与「查看版本说明」入口（版式、层级与交互以设计稿为准）。

## 交付范围

**本分支包含：**

- 需求文档（本文件）与版本索引登记。
- 发布说明结构约定（最终契约，2027-01-02 确认）：`## 本版更新`（兼容 `## 本次改进`）下三级小节 `### 亮点` / `### 更新内容` / `### 修复`，空组不输出；撰写上限 亮点 ≤3、更新内容 ≤3、修复 ≤5；旧格式回退为 `updates`；兼容顶级 `## 亮点`。
- `AppReleaseNotes{highlights, updates, fixes, changes}` 与 `AppRelease.notes`（`AppReleaseNotes?`，默认 `null`）及透传（`apps/reader/lib/services/app_update/app_update_models.dart`、`app_update_catalog.dart`、`app_update_manager.dart`）。
- `AppUpdateStore`（`apps/reader/lib/services/app_update/app_update_store.dart`）状态 `state.json` 持久化 `highlights` / `updates` / `fixes`，旧状态缺字段时向后兼容读为空数组。
- 更新对话框/更新页「本次更新」卡片 UI 实现（按已获用户确认的设计稿，进行中）：亮点区、更新内容 / 修复分组、「查看版本说明」入口、空态与展开级别。
- 本地验证与证据记录（`flutter analyze --no-pub`、Python 离线单元测试、设计稿门禁脚本）。

**明确排除：**

- 不涉及 MCP：不新增或改动任何 MCP 工具、协议、dsh 运行时更新（`docs/dsh-updates.md`）链路；发布说明读取只走既有 `AppUpdateTransport`（https 静态清单 / GitHub API / `preview.json` 回退）。
- 不改动更新检查、下载、校验、安装、重试、断点续传与自动检查等既有行为；不改变「是否有新版本」的判定规则。
- 不新增发布平台或资产；不改动 CI 发版流程的资产与校验逻辑（`scripts/auto_release.py` 是否按新结构生成 `### 亮点` 等小节另见「依赖与已确认事项」）。
- 不修改既有 `docs/design/modu-ui-handoff/app-update-progress/` 设计稿；本需求设计稿已建立于 `docs/design/modu-ui-handoff/app-update-notes/`（`index.html` + `README.md`）并已获用户确认（2027-01-02）。
- 发布说明的完整长文仍在 Release 页面查看（「查看版本说明」外链），不在 App 内做 Markdown 全量渲染。

## 功能与行为

### 发布说明结构（最终契约，2027-01-02 确认）

Release 正文（Markdown，自动发布由 `scripts/auto_release.py` 的 `render_notes` 生成）约定：

- `## 本版更新`（二级章节）承载本版更新说明，其下用三级小节分组：
  - `### 亮点`（可选）：面向用户的精选价值点，列表项形式，一条一句用户可读的话（不写内部术语、不写 commit 文案）；
  - `### 更新内容`：本版新功能与改进；
  - `### 修复`：本版修复项。
- **空组不输出**：没有条目的分组不写标题与列表；App 侧同样不渲染空组。
- **撰写上限**：亮点 ≤3 条、更新内容 ≤3 条、修复 ≤5 条。
- **旧格式回退**：`## 本版更新` 下没有三级小节的列表条目（旧发行如 `v1.0.42`、`preview-*`）全部归入 `updates`。
- **兼容**：顶级 `## 亮点` 小节归入 `highlights`；顶级 `## 本次改进` 与 `## 本版更新` 等价（其下条目按 `updates` 处理，其下三级小节同样可分组）。
- 其它二级章节（`## 下载资产`、`## 安装提示`、`## 验证说明`、`## 已知限制` 等）不进入解析。

### 解析规则

解析对象为选中发行版（`selectedRelease`）的 Release `body`；解析入口为 `AppReleaseNotes.tryParseBody(body)`（`app_update_models.dart`）。规则如下：

- **P1 章节定位**：按行首 Markdown 标题解析（`#{1,6}` + 空白；标题两侧空白与尾部 `#` 忽略）。二级标题 `## 本版更新` 或 `## 本次改进` 进入更新说明上下文；其下三级标题 `### 亮点` → `highlights`、`### 更新内容` → `updates`、`### 修复` → `fixes`。其它二级标题结束上下文；其它三级标题（或更深级别）忽略，其下条目不提取。**旧格式回退**：进入 `## 本版更新` / `## 本次改进` 上下文后、三级小节出现前的列表条目归入 `updates`。**兼容**：顶级 `## 亮点` 下的列表条目归入 `highlights`（到下一个二级标题为止）。
- **P2 条目提取**：仅提取列表项（`- `、`* `、`+ ` 或数字序号 `1.` / `1)` / `1、` 前缀）；去前缀、去首尾空白；空条目丢弃；非列表说明文字忽略。条目为纯文本，不剥离 Conventional Commits 前缀，也不按提交类型降噪（发布侧按分组撰写）。
- **P3 忽略与去重**：忽略 HTML 注释（`<!-- ... -->`，含跨行注释块）、表格行（`|` 开头）、纯链接行（Markdown 链接 / 图片链接、裸 `http(s)://` 地址）；同一组内完全重复的条目去重（保留首次出现）。
- **P4 长度与条数上限**：单条 ≤120 字（按 Unicode 码点计），超出截断为前 119 码点 + 省略号「…」（含省略号共 120 字）；每组 ≤5 条（`highlights` / `updates` / `fixes` 各自上限），超出部分丢弃。
- **P5 空结果与异常**：空组不产生条目；三组皆空（正文空白、无结构化章节或仅有被忽略行）时返回 `null`；解析异常（正文字段缺失、非字符串或格式异常）返回 `null`（`tryParseBody` 捕获后返回 `null`），**不阻断更新检查**、不改变既有版本识别与错误码语义（`AppUpdateException` 仅在版本 / 资产信息无效时抛出）。
- **P6 展示安全**：条目按纯文本展示（不渲染 HTML、不解析 Markdown 加粗/链接）；不执行任何内联脚本；外链仅允许既有官方发布页地址（`appUpdateReleasePageUrl(tag)`）。

### App 模型、解析、透传与持久化

- `AppReleaseNotes`（`app_update_models.dart`）：`{highlights, updates, fixes}`（`List<String>`，`const` 构造默认空列表），`changes` 为 `updates` 后接 `fixes` 的派生 getter；`isEmpty` / `isNotEmpty`；不可变、`==` / `hashCode` / `toString` 完整；`tryParseBody(body)` 为唯一解析入口。
- `AppRelease`：新增 `notes`（`AppReleaseNotes?`，默认 `null`）；兼容 getter `highlights` / `changes`（无说明时返回空列表）。`==` / `hashCode` 计入 `notes`；更新判定与提示去重仍以 version / build / tag 与资产为准，发布说明内容变化不触发新的更新提示。
- 构造点透传：`AppUpdateCatalog`（主源 `updates/releases.json` → GitHub Releases API → `updates/preview.json` 回退）选中发行后由 `body` 解析并传入 `_buildRelease` / `_buildExternalRelease`；`AppRelease.externalReleasePage`（iOS 外链型发行）同样携带 `notes`；`AppUpdateManager` 从持久化状态恢复候选发行时还原 `notes`（三组全空时为 `null`）。
- 持久化：`AppUpdateStore` 的 `state.json` 新增 `highlights` / `updates` / `fixes` 字段（`AppUpdatePersistedState` 同名 `List<String>`，默认空数组）；状态切换与进度节流写同时落盘；旧状态缺字段时按空数组处理，**不得**破坏既有「未知 schema 不覆盖」规则。

### UI 行为（按已确认设计稿实现，进行中）

设计稿：`docs/design/modu-ui-handoff/app-update-notes/`（`index.html` + `README.md`），**已获用户确认（2027-01-02）**。实现按已确认设计稿逐项落地，以下为口径摘要（细则以设计稿为准）：

- **「本次更新」卡片**：位于「设置 › 应用更新」分组与更新对话框（复用同一 `AppUpdateStatusBody`），固定位置为 状态行 → 版本信息卡或进度卡 → 本次更新 → 提示文案 → 动作按钮；阶段切换时位置不跳动。标题「本次更新」+ 版本号；标题行右侧「收起 / 展开全部更新内容」按钮（最小高 44，`aria-expanded` + `aria-controls`）。
- **数据映射**：亮点区 ← `highlights`（最多 3 条）；分组区 ← `updates`（「更新内容」）与 `fixes`（「修复」）；空组不渲染。设计稿中的「新功能 / 改进 / 修复」为版式示例，最终分组以解析契约为准（`updates` / `fixes`），不引入额外分组。
- **条数展示**：默认每组最多 3 条；超出显示「展开全部 N 条」；展开后每组最多 8 条，其余提示「其余 M 条见完整说明」；解析上限（每组 5 条、单条 120 字）优先于展示上限。
- **长文本**：折叠态每条最多 2 行；展开后显示全文，不做永久截断。
- **链接**：「查看版本说明」，绿色文字链接 + 外链图标，最小高 44；打开官方发布页（复用既有 `openReleasePage()`，无该能力时降级为系统浏览器打开 `release.url`）。
- **空态**：`notes` 为 `null` 或三组皆空时显示「暂无更新说明。」+「查看版本说明」链接，不留空白卡片、不显示折叠按钮；无结构化字段 / 解析异常均按空态处理（不按行拆原文）。
- **默认展开级别**（已确认）：`available` / `readyToInstall` 完整展开；`downloading` / `verifying` / `failed` / `cancelled` 摘要（仅亮点 + 入口）；`installing` / `permissionRequired` / `installerOpened` 沿用用户上次选择（未操作时等同摘要）；`idle` / `checking` / `upToDate` 不显示卡片。用户手动展开 / 收起后跨阶段保持（`touched`）；「展开全部 N 条」只作用于当前阶段。
- **场景**：S1 亮点 + 更新内容 / S2 仅更新内容 / S3 仅亮点（空组不渲染，链接始终保留）；S4 两者皆空按空态；S5 长内容折叠 / 展开不撑破卡片、不遮挡操作按钮；S6 状态联动（检查中 / 已是最新不显示；发现新版本后随候选版本更新；下载 / 校验 / 安装阶段卡片稳定不闪烁）；S7 无障碍与适配（Tab 顺序：折叠 / 展开 → 展开全部 → 查看版本说明 → 动作按钮；焦点环 2px `--accent` 偏移 4px；折叠内容 `hidden` 移出无障碍树；`role="status"` 播报一次状态变化；`prefers-reduced-motion` / `MediaQuery.disableAnimationsOf` 下即时切换；亮 / 暗主题沿用现有 token，无新色值）。
- 既有下载进度、取消下载、重试、安装引导等行为不变。

## 阶段成果

- **阶段 0（需求文档与索引，完成）**：需求文档与版本索引登记；2027-01-02 设计稿获用户确认，需求状态更新为「开发中（实现中）」。
- **阶段 1（设计稿，完成，已获用户确认）**：`docs/design/modu-ui-handoff/app-update-notes/`（`index.html` + `README.md`）已建立并纳入本分支，覆盖 S1–S7 场景；设计稿自述脚本语法检查与标签配对静态检查通过；无头浏览器逐档实测未做。
- **阶段 2（实现，进行中）**：发布说明解析器（`AppReleaseNotes`）、`AppRelease.notes` 透传、状态持久化（`highlights` / `updates` / `fixes`）与旧状态兼容已落地；更新页「本次更新」卡片 UI 实现中（按已确认设计稿）。
- **阶段 3（验证，待开始）**：本地 `flutter analyze --no-pub`、相关离线单元测试、设计稿门禁脚本与证据记录；真机 / 桌面实机展示待补。

## 验收标准

- [ ] **解析规则（P1–P6）**：`## 本版更新` / `## 本次改进` 下 `### 亮点` / `### 更新内容` / `### 修复` 映射到 `highlights` / `updates` / `fixes`；旧格式（无三级小节）条目归入 `updates`；顶级 `## 亮点` 兼容；仅提取列表项、忽略注释 / 表格 / 纯链接行、组内去重；单条 ≤120 字（超出截断加「…」）、每组 ≤5 条；空组不产生条目、三组皆空或解析异常返回 `null` 且不阻断更新检查。（离线单元测试或解析样例证据覆盖每条规则，含空 / 异常 / 超长输入。）
- [ ] **App 模型与透传**：`AppReleaseNotes{highlights, updates, fixes, changes}`；`AppRelease.notes`（默认 `null`）；`AppUpdateCatalog` 三个元数据来源（`updates/releases.json`、GitHub Releases API、`updates/preview.json`）选中的发行都携带解析结果；`externalReleasePage` 构造点同步；`AppUpdateManager` 从状态恢复候选时还原 `notes`；更新判定与提示去重行为不变。
- [ ] **持久化兼容**：`state.json` 写入并可读回 `highlights` / `updates` / `fixes`；旧状态缺少字段时读为空数组；未知 schema 不覆盖。
- [ ] **UI 场景 S1–S7**：按已确认设计稿实现「本次更新」卡片（亮点 / 更新内容 / 修复分组 / 查看版本说明）；空组不渲染；三组皆空按空态；长内容折叠 / 展开且不遮挡操作按钮；查看版本说明打开官方 Release 页面；无障碍、减少动效、深色主题、大字号满足要求。（截图或运行证据链入本文档或证据目录。）
- [ ] **测试与验证命令**（本地手动运行，Flutter 测试代码已按仓库政策删除，见 [AGENTS.md](../../../AGENTS.md)）：
  - `pwsh -NoProfile -Command 'Set-Location -LiteralPath apps/reader && flutter analyze --no-pub'` → 0 issue；
  - `python -m unittest discover -s scripts -p "test_*.py"`（Windows；类 Unix 为 `python3`），覆盖发布说明渲染 / 解析相关 Python 测试全通过；
  - `python docs/design/modu-ui-handoff/validate_flows.py` → 退出码 0、0 失败（设计稿与 flows 登记通过校验）；
  - `git diff --check` → 无告警。
- [x] **设计稿门禁**：`docs/design/modu-ui-handoff/app-update-notes/`（`index.html` + `README.md`）已建立并**经用户确认（2027-01-02）**；UI 实现与已确认设计稿逐项核验（S1–S7 对照），实现相关验收项待 UI 落地后勾选。
- [ ] **不涉及 MCP**：本次改动不新增 / 修改 MCP 工具与协议，不触碰 dsh 运行时更新链路；`git diff` 范围可证明。

## 依赖与已确认事项

- **已确认（设计稿门禁，2027-01-02）**：`docs/design/modu-ui-handoff/app-update-notes/` 已获用户确认，作为 UI 实现依据；卡片位置、默认展开级别、条数展示上限、长文本折叠、「查看版本说明」入口与空态按稿执行。
- **已确认（发布说明结构）**：`## 本版更新` 下三级小节 `### 亮点` / `### 更新内容` / `### 修复`；空组不输出；撰写上限 亮点 ≤3、更新内容 ≤3、修复 ≤5；旧格式回退 `updates`；兼容顶级 `## 亮点` 与 `## 本次改进`。发布说明由发布人员 / 自动发布脚本按此撰写，App 侧只解析。
- **已确认（解析上限）**：单条 ≤120 字、每组 ≤5 条（`appReleaseNotesMaxItemLength` / `appReleaseNotesMaxItemsPerGroup`）；不剥离 Conventional Commits 前缀、不按提交类型降噪（初版 R3 / R4 作废）。
- **已确认（持久化）**：`state.json` 持久化 `highlights` / `updates` / `fixes`，重启后下载中 / 待安装仍可显示；缺失按空数组。
- **仍待验证**：各端真机 / 桌面实机展示、读屏、浏览器逐档实测（设计稿未做无头浏览器实测）；UI 实现进度与验证证据见「阶段成果」与证据目录。
- **依赖**：既有 [app-self-update](../app-self-update/README.md) 与 [background-app-update](../background-app-update/README.md) 的版本发现、`AppUpdateCatalog` 元数据来源、`AppUpdateStore` 持久化与更新对话框；本需求在其上扩展，不改其既有行为。

## 关联文档

- [版本与功能分支规范](../README.md)
- [app-self-update 需求文档](../app-self-update/README.md)（更新入口、版本识别与发布约定）
- [background-app-update 需求文档](../background-app-update/README.md)（更新对话框、进度按钮与后台更新链路）
- [app-update-notes 设计稿](../../design/modu-ui-handoff/app-update-notes/README.md)（`index.html` + `README.md`；已获用户确认，2027-01-02）
- [AGENTS.md](../../../AGENTS.md)（验证命令与测试代码政策）
- 实现入口：`apps/reader/lib/services/app_update/app_update_models.dart`（`AppReleaseNotes` / `AppRelease`）、`app_update_catalog.dart`、`app_update_store.dart`、`app_update_manager.dart`；发布说明生成：`scripts/auto_release.py`。

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-02 | 用户反馈更新页不说明更新内容与价值点；需求立项 | 新增需求：发布说明结构化（亮点 + 本版更新）、`AppRelease` 新增字段并透传 / 持久化、更新页「本次更新」卡片（待设计稿确认） | 新增需求文档与版本索引行；后续涉及 `app_update_models.dart`、`app_update_catalog.dart`、`app_update_store.dart`、`app_update_manager.dart` 与更新对话框 UI；设计稿目录待建 | 需求文档建立，索引登记（状态：进行中）；设计稿与实现待用户确认后开展 |
| 2027-01-02 | 设计稿获用户确认（2027-01-02）；最终契约定稿 | 发布说明结构由「`## 亮点` + `## 本版更新` → `highlights` / `changes`」改为「`## 本版更新` 下 `### 亮点` / `### 更新内容` / `### 修复` → `highlights` / `updates` / `fixes`」；空组不输出；撰写上限 亮点 ≤3 / 更新内容 ≤3 / 修复 ≤5；旧格式回退 `updates`；兼容顶级 `## 亮点` / `## 本次改进`；`AppRelease` 由 `highlights` / `changes` 字段改为 `notes`（`AppReleaseNotes?`，默认 `null`），`AppReleaseNotes{highlights, updates, fixes, changes}`；持久化键改为 `highlights` / `updates` / `fixes`；解析规则改为单条 ≤120 字、每组 ≤5、忽略注释 / 表格 / 链接行、异常返回 `null`、不剥离 commit 前缀 / 不按提交类型降噪；设计稿已获用户确认并纳入 worktree | 需求文档（本文件）、版本索引 `docs/versions/README.md`、设计稿目录 `docs/design/modu-ui-handoff/app-update-notes/`；实现侧 `app_update_models.dart`、`app_update_catalog.dart`、`app_update_store.dart`、`app_update_manager.dart` 与更新页 UI | 需求状态改为「开发中（实现中）」；需求文档与索引同步最终契约；设计稿目录纳入 worktree（`index.html` + `README.md`）并标注已获用户确认 |
