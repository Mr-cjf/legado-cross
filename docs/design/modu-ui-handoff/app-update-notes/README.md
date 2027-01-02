# 墨读 · 应用更新：更新内容与价值点

**已获用户确认（2027-01-02）· 实现中**　[打开离线交互稿](./index.html)。本目录为本需求设计稿（纳入 `feat/app-update-notes` 分支）；版本号、体积、更新说明与进度均为示例。

用户在「设置 › 应用更新」只看到「正在下载并校验更新… 38%　40.2 MB / 105.1 MB」，不知道这次更新了什么、对自己有什么用。本稿在现有状态内容中新增一张**「本次更新」卡片**：亮点（价值点）、按「新功能 / 改进 / 修复」分组的更新内容，以及「查看版本说明」入口；下载中保留摘要，不干扰进度条、取消下载与提示文案。

## 1. 设计依据

| 依据 | 取用内容 |
| --- | --- |
| [AGENTS.md:24–33](../../../../AGENTS.md#L24-L33) | UI 交互变更必须设计稿先行、用户确认后才实现；本阶段只写设计稿目录 |
| [visual-spec §14](../visual-spec.md#L468-L522) | 设计稿目录 = `index.html`（可交互稿）+ `README.md`（设计依据、多端自适应、亮/暗主题、无障碍、待确认项） |
| [visual-spec §3](../visual-spec.md#L51-L86) | 离线稿取色逐项取自现有 token，无新色值 |
| [visual-spec §6](../visual-spec.md#L190-L200) | 触控目标 ≥44px、按钮圆角 6–8px、卡片圆角 12–16px、既有微交互 `.15s–.25s` |
| [visual-spec §12](../visual-spec.md#L349-L409) | 进度变化 180 ms；减少动效时即时切换 |
| [visual-spec §13](../visual-spec.md#L410-L466) | 焦点环 2px `--accent` 偏移 4px、装饰图标对读屏隐藏、控件重建后保留焦点 |
| [visual-spec §17](../visual-spec.md#L720-L837) | 三档断点、文本缩放、输入方式、动态变化与验收清单 |
| [app-update-progress 稿](../app-update-progress/README.md) | 进度卡、取消下载与通知的口径；本稿不改其取值 |
| [settings-module 稿](../settings-module/README.md#L45) 与 [index.html:327](../settings-module/index.html#L327) | 「应用更新」分组已有「当前版本 → 查看版本说明」入口，卡片内链接沿用同一文案 |
| [settings_app_update_section.dart:318–710](../../../../apps/reader/lib/features/reader/presentation/settings_app_update_section.dart#L318-L710) | 现有阶段文案、版本信息卡、进度卡与动作按钮；卡片插入其间的固定位置 |
| [reader_theme.dart:552–574](../../../../apps/reader/lib/features/reader/presentation/reader_theme.dart#L552-L574) | Flutter 侧色板 `ShelfPalette` |

## 2. 卡片结构与取值

下表尺寸为 CSS px，对应 Flutter 逻辑像素。

| 部位 | 设计规格 |
| --- | --- |
| 卡片容器 | 1px `--line` 描边、圆角 14、`--paper` 底、内边距 14、上距 12；与现有版本信息卡、进度卡同层同宽（[settings_app_update_section.dart:1296–1317](../../../../apps/reader/lib/features/reader/presentation/settings_app_update_section.dart#L1296-L1317)） |
| 标题行 | 「本次更新」13.5px/700 + 版本号（Georgia 斜体 13px）+ 右侧文字按钮「收起 / 展开全部更新内容」（最小高 44，`aria-expanded` + `aria-controls`） |
| 亮点 | 2–3 条，13.5px/1.55，赭石圆点项目符号；用用户语言写「对你有什么用」，不写内部术语或提交信息 |
| 更新内容 | 分组「新功能 / 改进 / 修复」，组标题 12px `--muted`；条目 13px/1.55，短横线项目符号 |
| 条数上限 | 默认每组最多 3 条；超出显示「展开全部 N 条」；展开后每组最多 8 条，其余显示「其余 M 条见完整说明」 |
| 长文本 | 折叠态每条最多 2 行；展开后显示全文，不做永久截断（§17.4「截断必须保留语义」） |
| 链接 | 「查看版本说明」，绿色文字链接 + 外链图标，最小高 44；打开官方发布页 |
| 空态 | 「暂无更新说明。」+「查看版本说明」链接；不留空白卡片、不显示折叠按钮 |
| 位置 | 固定为：状态行 → 版本信息卡或进度卡 → **本次更新** → 提示文案 → 动作按钮；阶段切换时位置不跳动 |

**桌面档**（内容宽 ≥700）三个分组并排；手机与平板单列堆叠。分组并排只影响阅读顺序的紧凑度，不改变条目顺序与语义。

## 3. 场景与默认展开级别（推荐）

| 阶段（`AppUpdateManagerPhase`） | 默认级别 | 理由 |
| --- | --- | --- |
| `available`（发现新版本） | **完整展开** | 决策点：用户要判断「值不值得更新」，亮点与分组默认可见 |
| `downloading` / `verifying` | **摘要**（仅亮点 + 入口） | 主任务是进度与取消；完整说明会挤占进度条、取消下载与提示文案。摘要仍回答「更新了什么」，不必离页去查 |
| `readyToInstall`（待安装） | **完整展开** | 第二个决策点（是否现在安装），安装前再确认一次内容 |
| `installing` / `permissionRequired` / `installerOpened` | **沿用用户上次选择**，未操作时等同摘要 | 用户可能离开去系统设置再返回，避免返回后内容跳动 |
| `failed` / `cancelled` | **摘要** | 用户只关心原因与重试 / 重新下载，说明不与错误信息争抢注意力 |
| `idle` / `checking` / `upToDate` | **不显示卡片** | 没有新版本，无「本次更新」可展示 |

**推荐说明**：下载中默认**摘要而非全折叠**。用户反馈是「未说明更新了什么、价值点在哪」，全折叠等于回到原点；摘要只占三行亮点 + 一个入口，既不打断进度，又保证离开后回来仍知道在更新什么。完整说明随时可展开。

**用户操作优先**：一旦用户手动展开或收起，跨阶段保持该选择（稿中 `touched` 状态），不再按上表默认值重置；「展开全部 N 条」只作用于当前阶段，切换阶段后回到默认条数。

## 4. 交互流程

1. 检查到新版本 → `available`：卡片完整展开，位于版本信息卡与动作按钮之间。
2. 点「下载更新」→ `downloading`：卡片切到摘要（亮点 + 「展开全部更新内容」+「查看版本说明」），进度卡与「取消下载」位置不变。
3. 校验 → `readyToInstall`：卡片回到完整展开，提示安装前再确认。
4. 安装中 / 需授权：卡片保持用户上次状态；授权返回后不重排、不跳动。
5. 失败 / 取消：卡片回到摘要，错误信息与「重试」优先。
6. 任意阶段点「查看版本说明」→ 打开官方发布页（沿用 [app_update_manager.dart:943–951](../../../../apps/reader/lib/services/app_update/app_update_manager.dart#L943-L951) 的 `openReleasePage()`）。

展开 / 收起后焦点留在同一按钮；折叠内容用 `hidden` 移出无障碍树；状态变化通过 `role="status"` 播报一次（「已展开全部更新内容。」）。

## 5. 状态与文案

| 情形 | 展示 |
| --- | --- |
| 结构化说明（亮点 + 分组） | 「亮点」2–3 条 + 分组（版式示例「新功能 / 改进 / 修复」；最终分组以解析契约为准：`updates`「更新内容」/ `fixes`「修复」）+ 「查看版本说明」 |
| 超长说明 | 每组 3 条 + 「展开全部 N 条」；展开后每组最多 8 条，其余「其余 M 条见完整说明」；折叠态长条目 2 行 |
| 无结构化字段 / 解析异常 | `notes` 为 `null`，按空态处理：「暂无更新说明。」+「查看版本说明」；不按行拆原文（最终契约） |
| 说明为空或缺失 | 「暂无更新说明。」+「查看版本说明」；无折叠按钮 |
| 卡片标题 | 「本次更新」+ 版本号；链接文案统一为「查看版本说明」 |

文案口径：亮点写用户收益（「书架打开更快」），不写「优化 XXX 模块」这类内部说法；分组标题与解析契约一致（`updates`「更新内容」/ `fixes`「修复」；设计稿示例中的「新功能 / 改进」归入更新内容组），见需求文档最终契约。

## 6. 与实现接口的对应关系（确认后）

现状核对（只读，未改动）：

- `AppRelease` **没有更新说明字段**（[app_update_models.dart:211–267](../../../../apps/reader/lib/services/app_update/app_update_models.dart#L211-L267)），只有 `version / tag / url / sizeBytes / sha256`。
- 目录层**已解析** GitHub release 的 `body`（[app_update_catalog.dart:114–148](../../../../apps/reader/lib/services/app_update/app_update_catalog.dart#L114-L148)），但只用于版本标记与外链校验（[:197–221](../../../../apps/reader/lib/services/app_update/app_update_catalog.dart#L197-L221)、[:468–481](../../../../apps/reader/lib/services/app_update/app_update_catalog.dart#L468-L481)），构造 `AppRelease` 时未传入（[:457–463](../../../../apps/reader/lib/services/app_update/app_update_catalog.dart#L457-L463)）。
- 持久化状态同样没有说明字段（[app_update_store.dart:60–127](../../../../apps/reader/lib/services/app_update/app_update_store.dart#L60-L127)、[app_update_manager.dart:575–601](../../../../apps/reader/lib/services/app_update/app_update_manager.dart#L575-L601)），进程重启后恢复的下载中 / 待安装任务拿不到说明。

因此实现阶段需要（**本稿不改代码**）：

| 落点 | 需要的改动 |
| --- | --- |
| `AppRelease` | 新增 `notes`（`AppReleaseNotes?`，默认 `null`）：`AppReleaseNotes{highlights, updates, fixes, changes}`（`changes` = `updates` + `fixes`）；`==` / `hashCode` 计入 `notes`，保持既有构造兼容 |
| `app_update_catalog.dart` | `_buildRelease` 与 `_buildExternalRelease` 用 `AppReleaseNotes.tryParseBody(body)` 解析并传入 `AppRelease.notes`；解析失败（`null`）时按空态处理，不阻断更新流程 |
| `AppUpdatePersistedState` + `_releaseFromPersisted` | 持久化 `highlights` / `updates` / `fixes` 字段，保证重启后下载中 / 待安装仍能显示；缺失时按空态处理 |
| `AppUpdateStatusBody` | 在 [available / cancelled](../../../../apps/reader/lib/features/reader/presentation/settings_app_update_section.dart#L381-L434)、[downloading / verifying](../../../../apps/reader/lib/features/reader/presentation/settings_app_update_section.dart#L436-L441)、[readyToInstall](../../../../apps/reader/lib/features/reader/presentation/settings_app_update_section.dart#L442-L474)、installing、permissionRequired、failed 各分支插入同一张卡片组件；idle / checking / upToDate 不插入 |
| `app_update_dialog.dart` | 对话框复用同一 `AppUpdateStatusBody`（[:130](../../../../apps/reader/lib/features/reader/presentation/app_update_dialog.dart#L130)），自动获得同一卡片 |
| 链接 | 复用 `openReleasePage()`；无该能力时降级为系统浏览器打开 `release.url` |
| 卡片状态 | 展开级别与「用户已手动操作」建议存于组件本地状态；若需跨重开保持，再评估持久化 |

## 7. 多端自适应（§14 强制三张清单）

- **受影响端**：本离线稿；Flutter 客户端「设置 › 应用更新」分组与更新对话框；Web 原型 `prototype/` 本轮不改（该处无应用更新下载入口）。
- **受影响断点**：手机 `≤599`（左右 20，`<360` 为 16）、平板 `600–1199`（左右 30）、桌面 `≥1200`（设置详情不超过 850）、紧凑横屏 `W≥600 && H≤560`、窄手机 `<360`。
- **受影响输入方式**：触控、鼠标、键盘、混合设备。

要点：

- 手机 / 平板单列堆叠；桌面（内容宽 ≥700）分组并排。跨档时保持当前展开状态、焦点与滚动位置，不重置。
- 文本缩放：卡片内全部为流式文本，无固定高度；Web 100% / 125% / 150% 与 Flutter textScale 1.0 / 1.3 / 2.0 下换行、不溢出，热区不缩小。
- 触控：折叠按钮、展开按钮、链接最小高 44；不新增触控例外。
- 键盘：Tab 顺序为 折叠 / 展开 → 展开全部 → 查看版本说明 → 动作按钮；Enter / 空格执行；焦点环 2px `--accent`、偏移 4px。
- 动态变化：阶段切换不重排卡片位置；窗口跨档、旋转后保持展开状态与焦点。

## 8. 亮 / 暗主题

离线稿沿用现有 token，无新色值：卡片底 `--paper`、描边 `--line`、标题 `--ink`、正文 `--text`、辅助 `--muted`、亮点圆点与版本号 `--accent`、链接 `--green`。Flutter 侧对应 `ShelfPalette`：`surfaceHigh`（外层卡片）/ `bgDeep` 55%（内层卡）/ `line` / `text` / `muted` / `accent` / `celadon`（链接与通过态）/ `danger`（失败）。

## 9. 无障碍

- 卡片为 `<section aria-labelledby>`，标题「本次更新」可被读屏定位；分组用 `h5`，条目用 `ul/li`。
- 折叠按钮带 `aria-expanded` 与 `aria-controls`；折叠内容用 `hidden`，不进无障碍树。
- 装饰图标（圆点、短横线、箭头、外链图标）对读屏隐藏，语义由文字承担。
- 「查看版本说明」可访问名称补充「（打开官方发布页）」。
- 展开 / 收起后焦点留在同一按钮节点；不抢焦点、不自动播报长内容，仅用 `role="status"` 播报一次状态变化。
- 减少动效时取消过渡与旋转，状态文字保持可读。

## 10. 动效

折叠箭头旋转与展开过渡沿用既有微交互 `.18s`；进度条沿用 180 ms；`prefers-reduced-motion` 下全部即时切换。

## 11. 已确认结论（2027-01-02，原待确认项）

以下 9 项在 2027-01-02 用户确认设计稿时按推荐结论定稿；最终契约（发布说明结构 `## 本版更新` 下 `### 亮点` / `### 更新内容` / `### 修复`、`AppReleaseNotes{highlights, updates, fixes, changes}`、`AppRelease.notes`、持久化键 `highlights` / `updates` / `fixes`、解析规则）以 [需求文档](../../../versions/app-update-notes/README.md) 为准。

1. **说明字段的来源与结构**：是否在发布说明中约定结构化标记（如固定小节「新功能 / 改进 / 修复」与「亮点」），还是由客户端解析 markdown 标题与列表；未约定时的解析规则需定稿。
2. **亮点由谁撰写**：发布流程人工撰写，还是客户端从分组中取前 2–3 条。人工撰写更能保证「用户语言」。
3. **是否持久化说明**：重启后下载中 / 待安装是否仍显示卡片（涉及 `AppUpdatePersistedState` 新增字段）。
4. **默认展开级别**：发现新版本与待安装默认展开、下载中与校验中默认摘要，是否认可。
5. **条数上限**：每组默认 3 条、展开后 8 条、亮点 3 条，是否调整。
6. **「查看版本说明」的打开方式**：系统浏览器打开官方发布页（现状 `openReleasePage()`），还是应用内展示。
7. **iOS 外链型发行**（无应用内资产，[app_update_catalog.dart:468–481](../../../../apps/reader/lib/services/app_update/app_update_catalog.dart#L468-L481)）是否同样显示卡片；建议显示，仅省略安装包大小。
8. **更新对话框**是否与设置分组显示同一张卡片（复用同一 `AppUpdateStatusBody` 时默认一致）。
9. **通知栏**是否附带一句亮点（超出本稿范围，列为可选）。

## 12. 验证状态

- **已做**：脚本语法检查（`node --check`）与标签配对静态检查通过。
- **未验证**：无头浏览器逐档实测（320/360/599/600/1199/1200/1440/1600 与 800×400 横屏）、亮暗主题截图、触控热区实测、读屏实测、浏览器 125% / 150% 缩放。离线稿与实现均未在真机或浏览器中验证，按 §17.8 记为「未验证」，不得写成已通过。
