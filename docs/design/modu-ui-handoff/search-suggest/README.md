# 墨读 · 搜书框下联想

直接打开 [交互设计稿](index.html)。默认并排显示 Web 搜书和 Flutter 书源搜索的输入中样例。窗口宽度不超过 800 px 时用平台按钮切换。主题按钮保留当前内容，五个状态按钮同时重置两端的输入和搜索范围，随后可分别操作。页面离线可用，无外部依赖。

这是审阅用 HTML 样稿。两端共用本地样例，手机键盘上沿仅作位置示意。书名、作者与书源含演示用补充数据，结果只示范提交后的落点；样稿本身不接入真实书源、持久化、详情或分页。**实现已落地**：Web 原型与 Flutter 客户端均按本稿加入搜书框下联想（历史键、防抖、上限、键盘与读屏语义），落点见下文「实现落点」。

规范入口：[UI 规范](../visual-spec.md)（唯一入口；同步规则见 §14）。

预览截图与已知限制：[previews/README.md](./previews/README.md)（17 张 PNG，含手机 430px 与字体注入对照）。

## 审阅路径

| 状态 | 可试操作 | 预期反馈 |
| --- | --- | --- |
| 初始 | 点「初始」，再聚焦空框 | 未聚焦时显示起始页，Web 保留「搜索发现」胶囊。聚焦后在框下显示最近搜索，清空输入也回到这里 |
| 输入中 | 输入「山」或「许」，再移动鼠标、按方向键或滑动列表 | 书本、人像、时钟配合文字区分书名、作者和历史。暖色标记匹配片段，绿色底与左侧竖线标出当前项。输入框保留原词 |
| 加载中 | 点「加载中」可停留检查，继续输入会恢复正常计时 | 旧建议失效，显示转圈和「正在查找建议」。关闭、提交或再次输入时取消旧计时 |
| 无匹配 | 输入「白鲸」 | 提示仍可搜书，无可选项。回车照常搜索当前范围，结果为空时可换范围 |
| 已提交 | 点选一行，或输入「许」后直接回车 | 选中项回填后提交，无活动项时提交原词。面板收起，显示结果摘要、书名、作者与来源数。可重新聚焦修改 |

切换浅色、深色各检查一次。状态预设中的「输入中」特意展示首行高亮。实际输入更新后不预选，防止回车意外改词。两端的历史各自保存在页面内，刷新恢复样例。

## 位置与尺寸提案

| 部位 | 规格 |
| --- | --- |
| 定位 | 以输入外壳为锚点，左右齐边，顶部距外壳底边 6 px。宽度不含搜索范围。浮层不推挤下方内容，局部层级 10，低于对话框 |
| 面板 | `--surface` 底，`--line` 1 px 描边，圆角 12 px，内边距 5 px。主阴影 `0 12px 32px`，浅色 `#233a291a`，深色 `#0005`。沿用墨绿焦点框与米白纸色，匹配字和标签另加深以便阅读 |
| 列表 | 每行 52 px，桌面可见 5 行共 272 px，手机最多 4 行共 220 px，含内边距和边框。至多 8 条，溢出仅列表滚动，高亮项跟随滚动。整行可点，按钮触控区至少 44 × 44 px，Flutter 用对应逻辑像素 |
| 范围与胶囊 | 宽屏范围控件在右侧，点它先收起建议。窄屏控件换行，展开时暂时隐藏被覆盖的范围控件，点空白或移出后恢复。两种下拉互斥。Web 只在起始页保留「搜索发现」，联想单独使用列表，Flutter 不新增胶囊 |
| 键盘与安全区 | 手机预览底部 76 px 标示键盘上沿。实际高度取设计上限与可用空间的较小值。Web 按 `visualViewport` 可见底边计算，Flutter 取 `SafeArea` 内约束与 `MediaQuery.viewInsets.bottom`，避免重复扣除。键盘上方另留 12 px。若不足一行，先滚动输入框到可视区顶部，仍不足则收起，保留键盘搜索动作。真机避让待验证 |
| 出现与收起 | 淡入并向下移动 3 px，150 ms。关闭立即生效。减少动态效果时取消位移、渐变和旋转，保留加载文字 |

## 键盘、触控与读屏

- 输入框保持焦点，使用 `role="combobox"`、`aria-autocomplete="list"`、`aria-expanded` 和 `aria-controls`。列表使用 `role="listbox"`，每行使用唯一 ID、`role="option"` 和 `aria-selected`。只有活动项存在时才设置 `aria-activedescendant`。加载和空态文字独立于选项。
- ↓ 从首项开始，↑ 从末项开始，到边界停止。悬停与方向键共用一个活动项。Enter 选中或提交，搜索箭头始终提交输入框原词。Esc 保留输入并收起，先于全局快捷键处理。Tab 收起并按自然顺序移出，点击外部或失焦也关闭。
- 输入法组合期间暂停联想，不拦截候选词的方向键和确认键。Web 检查 `compositionstart/end`、`isComposing` 和 `keyCode === 229`，Flutter 检查 `TextEditingValue.composing`。组合结束再计时。
- `aria-live="polite"` 播报加载、建议条数和空态，活动项交给组合框语义。Flutter 使用 `Semantics` 标记选中项、序号与总数，用 `liveRegion` 告知变化。提交后将焦点移至结果摘要，校验失败保留输入焦点。读屏实测留到实现阶段。

## 设计依据与实现落点（已落地）

| 平台 | 现状与建议 |
| --- | --- |
| 视觉 | [tokens-base.css:1–17](../prototype/css/tokens-base.css#L1-L17)（`:root` 第 1–10 行、`[data-theme="dark"]` 第 11–17 行） 与 [昼夜主题设计稿:39–66](../circular-theme-reveal/index.html#L39-L66) 提供色板、字体和标题样式。输入外壳见 [shelf-discover.css:110–115](../prototype/css/shelf-discover.css#L110-L115)，范围与胶囊见 [search-detail.css:43–51](../prototype/css/search-detail.css#L43-L51)，窄屏见 [responsive.css:296–306](../prototype/css/responsive.css#L296-L306) |
| Web 结构 | [discovery.html:108–109](../prototype/discovery.html#L108-L109) 的 `#book-search-form` 内为 `.source-book-search` 增设定位容器，列表与外壳并列。保留 `#search-scope` 和 `#search-suggestions` 原有用途。书架快捷搜索弹窗属于另一入口 |
| Web 事件 | [04-search.js:79–335](../prototype/js/04-search.js#L79-L335) 的 `searchSuggest` 已落地：面板 `#book-search-suggest-panel`，列表 `#book-search-suggest-list`、状态 `#book-search-suggest-status`、读屏区 `#book-search-suggest-live`（[L132–136](../prototype/js/04-search.js#L132-L136)）；历史键 `modu-search-history-v1`、上限 8 条、防抖 200 ms（[L80](../prototype/js/04-search.js#L80)）；输入框 `role="combobox"`、`aria-autocomplete="list"`、`aria-haspopup` / `aria-controls`（[L137](../prototype/js/04-search.js#L137)）与 `aria-expanded`（打开 [L244](../prototype/js/04-search.js#L244)、收起 [L260](../prototype/js/04-search.js#L260)）、`aria-activedescendant`（[L178–179](../prototype/js/04-search.js#L178-L179)）；减少动效规则见 [L102](../prototype/js/04-search.js#L102)。提交经 [L75](../prototype/js/04-search.js#L75) 复用 `submitSearch()` 的去空格、截取前 100 字与分页重置，并回调 `afterSubmit()`（[L295](../prototype/js/04-search.js#L295)）记入历史；[11-app.js:44–63](../prototype/js/11-app.js#L44-L63) 的 `data-action` 分发与 [11-app.js:83](../prototype/js/11-app.js#L83) 的 `#book-search-form` 提交路径保持不变 |
| Flutter 输入 | [book_search_page.dart:183–215](../../../../apps/reader/lib/features/reader/presentation/book_search_page.dart#L183-L215) 集中 `_suggestDebounce=200 ms`、6 px 间距、键盘上方 12 px、220/272 上限；[L405–523](../../../../apps/reader/lib/features/reader/presentation/book_search_page.dart#L405-L523) 为联想的渲染、防抖（`_suggestTimer`，[L495](../../../../apps/reader/lib/features/reader/presentation/book_search_page.dart#L495)）、错位与范围控件协作；`OverlayPortal` + `LayerLink` 跟随外壳，窄屏改用内联贴合上限。纯逻辑在 [book_search_suggestions.dart:49–95](../../../../apps/reader/lib/features/reader/presentation/book_search_suggestions.dart#L49-L95)（`buildSearchSuggestions`：书名前缀至多 2 条→作者→历史→其余，`limit=8`，同文案去重），面板 `SearchSuggestionPanel`（[L99–205](../../../../apps/reader/lib/features/reader/presentation/book_search_suggestions.dart#L99-L205>)，列表 id `book-search-suggestions`，[L7](../../../../apps/reader/lib/features/reader/presentation/book_search_suggestions.dart#L7)）与行 `SearchSuggestionRow`（[L207](../../../../apps/reader/lib/features/reader/presentation/book_search_suggestions.dart#L207)）；历史持久化在 [search_history_store.dart:12](../../../../apps/reader/lib/features/reader/data/search_history_store.dart#L12) `SearchHistoryStore`。提交校验与 60 字上限、搜索范围控件保留原样 |
| Flutter 焦点与结果 | 沿用原有控制器与焦点、摘要焦点恢复与结果行路径；页面销毁时移除浮层、监听与计时器。回归测试见 [book_search_suggest_test.dart](../../../../apps/reader/test/features/reader/book_search_suggest_test.dart)（`buildSearchSuggestions`、`SearchHistoryStore`、`框下联想` 三组）；结果仍走 [book_result_row.dart:85–123](../../../../apps/reader/lib/features/reader/presentation/book_result_row.dart#L85-L123) |

联想的 flow 契约已同步：`t-search-suggest-open` 与 `t-search-suggest-history` 及对应源码锚点登记在 [flows.json](../flows.json)，覆盖与测试证据见 [flow-coverage.md:108–109](../../../versions/modu-ui-handoff/flow-coverage.md#L108-L109)。原提交和胶囊路径保留，按 [validate_flows.py:487](../validate_flows.py#L487) 与 [源码锚点:574](../validate_flows.py#L574) 校验。

## 待确认项（实现已落地，以下为待确认项）

以下四项对应 [UI 规范](../visual-spec.md) §15 的 U-09～U-12。

1. **U-09**：建议仅来自本地书库书名、作者和最近提交词，按同文案去重。示例优先两条书名前缀，再排作者、历史和其他书名。搜索范围仅作用于提交。是否需要按范围过滤建议？
2. **U-10**：建议输入停顿 200 ms 再匹配，可在 150–250 ms 内调整。列表上限暂定 8 条。需要结合书库规模和真机响应确认。
3. **U-11**：空词聚焦显示历史与跨会话存储已按提案落地——Web 使用独立 `localStorage` 键 `modu-search-history-v1`（[04-search.js:78](../prototype/js/04-search.js#L78>)、[L114–124](../prototype/js/04-search.js#L114-L124)），不写入 `state`（[01-data.js](../prototype/js/01-data.js) 的 state 仍无联想与历史字段）；Flutter 使用本机存储的 `SearchHistoryStore`。历史记录关闭入口与清空入口仍待产品确认。
4. **U-12**：Web 与 Flutter 继续沿用各自字数校验，是否统一留待产品确认。
