# reader-immersive：侧边栏抽屉收窄去把手与阅读页沉浸阅读（浮层 / 小进度 / 隐藏状态栏 / 翻页动画）

| 字段 | 内容 |
| --- | --- |
| 需求标识 | reader-immersive |
| 需求名称 | 移动档悬浮抽屉收窄为 `min(64vw, 240px)` 并移除边缘把手；文字阅读沉浸浮层、底部小进度与「隐藏状态栏」；翻页动画选项（默认 `cover`） |
| 绑定功能分支 | dsh-7df910de-671d |
| 目标合并分支 | main |
| 需求状态 | 已完成并已发布（v1.0.29+30 起各版本均含；侧边栏收窄与去把手、沉浸浮层 / 小进度 / `hideStatusBar`、翻页动画设置 `pageTurnAnimation` 与 cover 已落地 Flutter）；cover 跟手拖动改造见 [cover-page-drag](../cover-page-drag/README.md)，已随 v1.0.38（1.0.38+40）发布；真机触控、读屏与隐藏状态栏平台行为未验证 |
| 创建日期 | 2027-01-02 |
| 更新日期 | 2027-01-02 |

## 背景与目标

阅读页在切换菜单时正文会抖动：`_chromeVisible` 在 `Column` 与 `Stack` 两种正文宿主之间切换，正文起点与可用高度不同，分页模式会因此重新分页、滚动模式会丢失偏移（详见 [reader-immersive 设计稿](../../design/modu-ui-handoff/reader-immersive/README.md)「正文为什么会抖动」）。同时移动档悬浮抽屉仍保留 `min(78vw, 288px)` 宽度与边缘把手入口，与用户已确认的改版口径不一致。

本分支要完成三件事：

1. **侧边栏收窄并移除边缘把手**：移动档抽屉 `min(64vw, 240px)`、内侧圆角 18px；呼出入口只留「内容区横滑 + 顶栏菜单」。
2. **文字阅读沉浸浮层**：顶栏 / 底栏成为不参与布局的浮层，菜单显隐正文位移 0 px；隐藏菜单时底部保留 36px 高、12px 字的小进度；「隐藏状态栏」（`hideStatusBar`，默认关闭）开关只在阅读期间隐藏顶部系统状态栏。
3. **翻页动画**：设置项「界面 → 翻页动画」提供 滑淡 / cover / 无动画 三档，用户已确认默认 `cover`。

## 交付范围

包含：

- 侧边栏移动档抽屉宽度 `min(64vw, 240px)`、移除边缘把手与相关拖动 / 展开隐藏逻辑（U-17、U-18、U-33）。
- 文字阅读同一 `Stack` 浮层布局、底部小进度、隐藏状态栏开关与平台限制（U-41、U-42）。
- 翻页动画设置与 cover（U-43）：`ReaderSettings.pageTurnAnimation` 默认 `cover`、`ReaderStylePanel` 分段选择与 `_CoverPageTurn` 整页覆盖已落地；cover 随后改为跟手拖动，见 [cover-page-drag](../cover-page-drag/README.md)。
- 视觉规范、设计稿 README、原型文案与需求文档的口径统一。

明确排除 / 边界：

- 翻页动画只在文字分页模式播放，滚动与图片阅读保留各自手势；`pageTurnAnimation` 已落地（见「功能与行为 · 翻页动画」），不再保留「待落地」措辞。
- Web 原型 `prototype/` 不做阅读页沉浸改版（仅文档与既有侧边栏改版口径）。
- 不修改 `apps/reader` 之外的既有业务逻辑；不改真实分页引擎与主题算法。
- 真机触控、系统返回手势、读屏与隐藏状态栏的平台授权行为不在本轮验证范围。

## 功能与行为

### 侧边栏抽屉（已落地）

- 移动档（`<1200`）悬浮抽屉宽度 `min(64vw, 240px)`：`kSidebarDrawerWidthFactor=0.64`、`kSidebarDrawerMaxWidth=240`、`kSidebarDrawerRadius=18`（`apps/reader/lib/features/reader/presentation/sidebar_navigation.dart:409–411`，宽度函数 `:425–426`）；桌面 ≥1200 仍为 232px 常驻侧栏。
- 边缘把手已移除：代码无把手控件与展开隐藏逻辑，注释明确「收起后不显示边缘把手」（`sidebar_navigation.dart:407–408`；`:995–1014` 为正文 `inert` 区域）。
- 呼出入口 = 内容区横滑（仅非阅读页，左手向右 / 右手向左）+ 顶栏菜单按钮 44×44；阅读页保留翻页手势。关闭方式：抽屉内「收起」/ 反向横滑 / 选中导航项 / Esc / Flutter 系统返回；点遮罩不关闭。
- 阈值：先过滤 5px 抖动、横移大于纵移 1.5 倍接管，松手 ≥36px 或 ≥0.35px/ms 完成（U-19 参数待确认）。

### 文字阅读沉浸浮层（已落地）

- 文字阅读始终使用同一个 `Stack`：正文只让出固定的一行小进度高度，顶栏、底栏与小进度都是浮层；菜单显隐只改透明度与位移，不改正文约束、分页键、字符锚点与滚动偏移（`apps/reader/lib/features/reader/presentation/reader_page.dart:2013–2037`）。
- 底部小进度：菜单收起时显示，左章节名、右章内页码与全书百分比；不响应点击（`_buildSmallProgress` `:2043–2123`、只读浮层 `_ChromeRegion` `:3889–3933`、`_SmallProgressRow` `:3937–3985`）；高度常量见 `:101`。
- 显隐过渡复用 `ReaderMotion.fast`（180 ms）与 `ReaderMotion.enter`；`MediaQuery.disableAnimationsOf` 为真时即时切换（`reader_page.dart:3907–3932`）。

### 隐藏状态栏（已落地，默认关闭）

- 设置项 `ReaderSettings.hideStatusBar` 默认 `false`（`apps/reader/lib/features/reader/data/reader_settings.dart:202、271–274`，序列化/回退 `:363、380、424`）。
- 入口在阅读页「界面」面板（`reader_style_panel.dart:287–318`，`Switch` 键 `reader-hide-status-bar`）；桌面端禁用并说明仅移动端可用。
- 只在阅读期间隐藏顶部系统状态栏，退出阅读恢复（`reader_page.dart:437、1088`）。Android edge-to-edge / iOS 状态栏可见性的平台授权与恢复行为未在真机验证。

### 翻页动画（已落地，默认 cover）

- 设置项「界面 → 翻页动画」：滑淡（`slideFade`）/ 覆盖（`cover`，**已确认默认**）/ 无动画（`none`）。cover：当前页整页跟手平移、下层目标页静止，接缝阴影约 28 px、分界线与圆形手柄跟手；松手进度 ≥ 35% 或同向速度 ≥ 400 px/s 完成，否则回弹（均 240 ms `easeOutCubic`），点击 / 方向键自动播放 280 ms 用同一叠层视觉（`_CoverPageTurn`，`reader_page.dart:4099–4697`）；滑淡沿用 210 ms 淡变（`switchInCurve: easeOutCubic` 入 / `switchOutCurve: easeInCubic` 出）与 4.5% 短距离滑入（`easeOutCubic`）；无动画、减少动效、换章与重排直切。仅文字分页模式播放，滚动与图片阅读保留各自手势。
- 实现：`ReaderSettings.pageTurnAnimation` 默认 `ReaderPageTurnAnimation.cover`，`toJson` 键 `pageTurnAnimation`，缺字段或非法值回退 `cover`（`reader_settings.dart:145–153、203、276–277、344、364、425–429`）；设置项分段选择在 `reader_style_panel.dart:275–283`；渲染分支 `_buildPagedBody`（`reader_page.dart:3555–3595`）与 `_CoverPageTurn`（`:4099–4697`），覆盖跟手拖动改造见 [cover-page-drag](../cover-page-drag/README.md)。原定向测试 `reader_page_turn_animation_test.dart`（13 条）已按用户要求从仓库删除，不再作为门禁。

## 阶段成果

- **阶段一（文档口径统一）**：已落地。修正 [视觉规范](../../design/modu-ui-handoff/visual-spec.md) 与交接文档中已过期的「待同步 / 待落地」双口径（侧边栏 0.64 / 240、去把手、沉浸浮层与小进度、`hideStatusBar`），清理旧「边缘把手」文案；`pageTurnAnimation` 随后在阶段三落地并统一为「已落地」。
- **阶段二（已落地能力核实）**：已落地。仅通过源码阅读核实上述锚点，本轮修复器未运行 `flutter test` / `flutter analyze`（不属本文档任务范围）。
- **阶段三（翻页动画实现）**：已落地。`pageTurnAnimation` 的存储、设置项与 cover 已实现（当时定向测试 `reader_page_turn_animation_test.dart` 13 条，该测试已按用户要求从仓库删除；`flutter analyze` 零 issue）。cover 随后改为跟手拖动，见 [cover-page-drag](../cover-page-drag/README.md)。
- **静态校验**：`python3 docs/design/modu-ui-handoff/validate_flows.py` 退出码 0（views=8 flows=11 transitions=68 cases=12 fixtures=4；真实 DOM 锚点 115/115、源码定位 444/444、失败 0；动态 91 条待浏览器验证；合计 673）。该脚本只证明结构与锚点一致，不判 UI 或交互验收。
- **未验证**：真机触控与系统返回手势冲突、读屏（VoiceOver / TalkBack）、隐藏状态栏的平台授权与恢复、跨断点与紧凑横屏实机表现。

## 验收标准

- [x] 移动档抽屉宽度 `min(64vw, 240px)`、圆角 18，边缘把手在 Web 原型与 Flutter 均已移除。依据：Web 原型 `responsive.css` / `02-nav.js` 与 `sidebar_navigation.dart:407–411`。
- [x] 文字阅读菜单显隐不改变正文约束、分页键与滚动偏移（同一 `Stack`），底部小进度 36px 高。依据：`reader_page.dart:2013–2037、3889–3933`（源码核实，未跑 Flutter 测试）。
- [x] 「隐藏状态栏」开关默认关闭、桌面禁用并说明仅移动端。依据：`reader_settings.dart:202、271–274`、`reader_style_panel.dart:287–318`、`reader_page.dart:437、1088`。
- [x] 翻页动画 `pageTurnAnimation` 设置与 cover 实现。依据：`reader_settings.dart:145–153、203、276–277、344、364、425–429`、`reader_style_panel.dart:275–283`、`reader_page.dart:3555–3595、4099–4697`（cover 现为跟手拖动，见 [cover-page-drag](../cover-page-drag/README.md)）；原定向测试 `reader_page_turn_animation_test.dart` 已按用户要求删除，不再作为门禁。
- [ ] 真机触控、系统返回手势冲突、读屏与隐藏状态栏平台行为验证。本轮未验证。
- [x] `validate_flows.py` 退出码 0（见阶段成果，静态检查不判 UI 验收）。
- [x] 视觉规范、设计稿 README、原型文案与本文档口径一致（`pageTurnAnimation` 统一为「已落地」）。

## 依赖与待确认事项

- U-17（抽屉宽度 `min(64vw, 240px)`）、U-18（移除边缘把手）、U-33（呼出 / 关闭方式与中间横滑适用范围）已确认并落地。
- U-41（浮层显隐 ~200 ms、顶栏距上 14px / 底栏距下 18px、小进度样式、点按区域 27%–73%）按「已落地 · 参数待确认」登记；实现复用 `ReaderMotion.fast` 180 ms。
- U-42（隐藏状态栏平台限制与系统授权）按「已落地 · 参数待确认」登记，真机行为待验证。
- U-43（翻页动画选项与默认值）已确认默认 `cover`，已落地；cover 现为跟手拖动（阈值 / 240 ms 收尾 / 阴影与手柄参数按「已落地 · 参数待确认」登记，见 [cover-page-drag](../cover-page-drag/README.md)）。
- 其余待确认（U-19～U-21 圆角 / 阈值 / 遮罩参数）沿用 [视觉规范](../../design/modu-ui-handoff/visual-spec.md) §15。

## 关联文档

- [视觉规范](../../design/modu-ui-handoff/visual-spec.md)：§4「响应式与导航统一口径」、§6「触控与交互尺寸」、§8「小说沉浸阅读」、§12.1 动效 token、§13 无障碍、§15 待确认项（U-17～U-21、U-33、U-41～U-43）、§16.6「小说沉浸阅读」
- [小说沉浸阅读设计稿](../../design/modu-ui-handoff/reader-immersive/README.md) · [交互稿](../../design/modu-ui-handoff/reader-immersive/index.html)
- [悬浮导航抽屉设计稿](../../design/modu-ui-handoff/sidebar-overlay/README.md) · [交互稿](../../design/modu-ui-handoff/sidebar-overlay/index.html)
- [Flutter 接入位置](../../design/modu-ui-handoff/flutter-map.md) · [历史实测](../../design/modu-ui-handoff/verification.md) · [交互清单 flows.json](../../design/modu-ui-handoff/flows.json)
- [版本需求索引](../README.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-02 | 本分支立项（v1.0.28 阅读页三项需求） | 新增需求：侧边栏收窄去把手、文字阅读沉浸浮层 / 小进度 / `hideStatusBar`、翻页动画默认 `cover` | `apps/reader`、`docs/design/modu-ui-handoff`、`docs/versions` | 建立主需求文档并登记索引；侧边栏与沉浸浮层 / 隐藏状态栏已落地，翻页动画在同日阶段三落地；文档口径已统一，`validate_flows.py` 通过 |
| 2027-01-02 | 项目规范审查（文档双口径与旧「边缘把手」文案） | 已落地能力不再写「待同步 / 待落地」；边缘把手旧文案统一为「内容区横滑 + 顶栏菜单」入口 | 视觉规范、交接 README、sidebar-overlay / settings-module README、flutter-map、verification、原型与设置稿文案 | 已修正；`pageTurnAnimation` 实现已于同日落地，文档口径随后统一为「已落地」（见下行） |
| 2027-01-02 | 翻页动画 cover 实现落地 | 翻页动画设置 `pageTurnAnimation` 与 cover 过渡已实现并通过定向测试，文档措辞由「待落地」改为「已落地」并补全实际参数 | 视觉规范、交接 README、reader-immersive 设计稿与需求文档、版本索引 | 已同步：cover 280 ms / `easeOutCubic`，滑淡 210 ms / 4.5% / `easeOutCubic` 入 + `easeInCubic` 出；`validate_flows.py` 退出码 0 |
| 2027-01-02 | 提交与合并 `origin/main` 阶段（v1.0.29+30） | 需求状态由「开发中」改为「已完成，待发布 v1.0.29+30」，补充实际验证结果 | 本文档需求状态与变更记录、`docs/versions/README.md` 索引行 | 已同步；本阶段只做本地提交与合并 `origin/main`，不 push、不发版、不升版本号 |
| 2027-01-02 | v1.0.38 发布后的文档回填 | cover 跟手拖动状态由「待发布 1.0.36+37」改为「已随 v1.0.38（1.0.38+40）发布」 | 本文档需求状态与变更记录、`docs/versions/README.md` 索引行 | 已同步；真机触控、读屏与隐藏状态栏平台行为仍未验证 |
