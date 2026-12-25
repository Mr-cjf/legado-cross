# 墨读离线原型样例数据

书名、作者、正文、书源及阅读状态是墨读原型的演示数据。交接包还保留了 Legado 真机录屏的文字记录和墨读原型的历史浏览器验收记录。修改样例时，请按下文的变量与选择器定位数据，并核对静态锚点及走查预期。[交接索引](./README.md) · [取证与实测记录](./verification.md)

本文件使用 `sample-data.md`，因为 `fixtures/README.md` 已用于说明本目录五份 JSON（`01`–`03` 导入夹具、`04` 图库漫画离线夹具与 `05` 动态发现离线夹具）的导入步骤、数据契约与预期结果。[导入样例说明](./fixtures/README.md)

## 一、虚构样例清单

### 书目、作者与初始进度

`books` 包含 1–14 号书籍，初始化时追加 `imagePreviewBook`（15）。用 `books` 的 `id`、书架内的 `[data-detail]` 或 `#discover-results [data-detail]` 定位单书。书名和作者用于搜书合并与详情显示，`genre` 是单书题材。`intro` 的本地原创简介显示于结果行和详情。表内 `chapter` 为从 0 起算的原始下标。初始化循环将 2、3、5 号书的下标分别改为 `1`、`3`、`5`，首次打开时按调整后的值显示。[数据脚本](./prototype/js/01-data.js)

| ID | 书名 | 作者 | 题材 `genre` | `progress` / `chapter` | 封面 |
|---|---|---|---|---|---|
| 1 | 雾港来信 | 林屿 | 治愈悬疑 | 36% / 11 | `art/01.svg` |
| 2 | 长安夜行录 | 陆行舟 | 古风奇谭 | 18% / 5 | `art/02.svg` |
| 3 | 山海之间 | 沈岚 | 山野散文 | 62% / 19 | `art/03.svg` |
| 4 | 远星回响 | 纪川 | 科幻远行 | 0% / 0 | `art/04.svg` |
| 5 | 春日来迟 | 温禾 | 温暖日常 | 100% / 31 | `art/05.svg` |
| 6 | 雪线以北 | 顾远 | 自然纪行 | 0% / 0 | `art/06.svg` |
| 7 | 旧巷书店 | 许知南 | 城市故事 | 0% / 0 | `art/07.svg` |
| 8 | 潮汐档案 | 许青川 | 海港悬疑 | 0% / 0 | `art/08.svg` |
| 9 | 松下问剑 | 谢知微 | 江湖行旅 | 0% / 0 | `art/09.svg` |
| 10 | 失重花园 | 周遥 | 近未来 | 0% / 0 | `art/10.svg` |
| 11 | 槐里茶铺 | 林小满 | 温暖日常 | 0% / 0 | `art/11.svg` |
| 12 | 雨停在岛上 | 陈汀 | 海岛散文 | 0% / 0 | `.type-cover` |
| 13 | 灯下过客 | 孟西 | 古城异闻 | 0% / 0 | `.type-cover` |
| 14 | 给明天的树 | 苏北辰 | 科幻短篇 | 0% / 0 | `.type-cover` |
| 15 | 山野图记 | 空字符串 | 图像短篇 | 0% / 0 | `.type-cover` |

- `defaultState.shelf` 初始为 `[1,2,3,4,5,6,7]`，`lastBook:1`。`#nav-book-count`、`#count-all`、`#count-reading`、`#count-finished` 初始显示 7、7、3、1。`#continue-title`、`#continue-chapter`、`#continue-percent` 依次显示「雾港来信」「林屿 · 第十二章 灯塔来客」「已读 36%」。`bookState(book)` 将实际使用的章节下标限制在对应书目的目录范围内。[原型页面](./prototype/discovery.html) · [数据脚本](./prototype/js/01-data.js) · [书架脚本](./prototype/js/02-nav.js)
- `imagePreviewBook.author`、`latest`、`intro` 均为空字符串，专用于空字段演示。`renderDetails()` 保留 `.detail-info` 的「作者:」「最新:」标签与空值，简介使用「暂无简介」，书籍分组初始为「未分组」。`complete:true` 显式用于 9、11、12、13、15，`false` 用于 8、10、14。[数据脚本](./prototype/js/01-data.js) · [详情脚本](./prototype/js/05-detail.js)
- `renderBookSearch()` 提供 `#search-suggestions [data-query]` 四条建议「潮汐档案」「许青川」「松下问剑」「失重花园」，`#book-search-results .search-ready [data-query="潮汐档案"]` 是起步示例。`search.query` 初始为空，`search.scope` 初始为 `all`。[搜索脚本](./prototype/js/04-search.js)

### 章节、正文与阅读状态

`getChapterTitle(book,index)` 取下表的题名。`#detail-chapters [data-detail-chapter][data-chapter-book]`、`#chapter-list [data-chapter]` 和 `#chapter-heading` 分别定位详情目录、阅读器目录和正文标题。`#prose` 的原创演示段落由 `renderChapter()` 取自 `harborChapters`、`proseByBook`、`shortStoryPassages` 和 `extraStories[].paragraphs`，各本地来源共用同一本书的章节与正文。[数据脚本](./prototype/js/01-data.js) · [文字阅读脚本](./prototype/js/07-reader-text.js)

| 书 ID | 题名位置 | 章节名（依次） |
|---|---|---|
| 1 | `chapterTitles` | 雾中的来信、旧邮局的钟、海盐与纸张、未寄出的名字、南岸的修船人、雨停以前、第三次潮汐、旧地图上的岛、风从灯塔来、留在窗边的光、一封没有日期的信、灯塔来客、海面之下、错过的航班、沿岸而行、冬日的明信片、听见远方、拾贝的人、昨日的船票、雾散的清晨、最后一班渡轮、一盏灯的距离、潮声作答、等一场晴天、回到那年夏天、邮差的口信、北方的雪、未完成的航线、靠岸、藏在信里的春天、有人为你留灯、所有来信，终会抵达 |
| 2 | `getChapterTitle()` 的 `special[2]` | 暮鼓与夜雨、灯铺来客、无人的坊门、纸上的长街、雨中寻灯、月照朱檐 |
| 3 | `special[3]` | 山路初晴、溪水向北、茶铺无名、一杯春山、风过竹林、听雨的人 |
| 4 | `special[4]` | 来自远星的潮汐、声音档案室、微光的坐标、第八遍回声、最后的观测者、航线之外 |
| 5 | `special[5]` | 迟来的春天、花店开门、一袋点心、檐下听雨、新叶与旧事、晴天以前 |
| 6 | `special[6]` | 第一场雪、山站来信、黎明的风向、炉火与旧钢笔、无线电里的笑声、雪峰初见 |
| 7 | `special[7]` | 旧巷的灯、纸上的句子、蓝色印章、书架尽头、周四的客人、最后一页 |
| 8 | `extraStories[8][index].title` | 多出来的十三分钟、堤岸上的刻痕、仍然亮着的窗 |
| 9 | `extraStories[9][index].title` | 未开刃的剑、茶要趁热送、松声作答 |
| 10 | `extraStories[10][index].title` | 重力停止之后、给根一条路、带走一片树荫 |
| 11 | `extraStories[11][index].title` | 赊账簿上的空白、雨要等一等、把夏天留下来 |
| 12 | `extraStories[12][index].title` | 渡船晚一点、修伞人的屋檐、一小段归途 |
| 13 | `extraStories[13][index].title` | 借灯的人、桥那边的名字、天亮以前 |
| 14 | `extraStories[14][index].title` | 来自树荫的影像、修好一小段时间、把明天浇透 |
| 15 | `getChapterTitle()` 的 `book.imagePage` 分支 | 第1卷 |

- `#chapter-progress-label` 初始为「第 12 / 32 章」，`#reader-status-progress` 初始为 `36%`。从详情直开《潮汐档案》第二章时，`openReader()` 按下标 `1 ÷ 3` 四舍五入为 `33%`，`scrollRatio` 为 `0`。`setChapter()` 的按钮切章和 `storeReaderPosition()` 的滚动分别另有估算口径。[文字阅读脚本](./prototype/js/07-reader-text.js) · [历史复测](./verification.md)
- `imagePreviewBook.chapterUrl` 为 `https://slow.modu.example/volume/1`，仅在 `#image-reader-url` 写入文字。`#image-reader-loading` 显示「加载数据中...」，`#image-reader-progress` 在本地解码前显示 `1/0 0.0%`，解码后显示 `1/~1 0.0%`，`#image-reader-volume` 显示「第1卷」。`#detail-catalogue-count` 由「加载中…」变为「共 1 卷」。这些字样是样例的显示状态。[图片阅读脚本](./prototype/js/08-reader-image.js) · [详情脚本](./prototype/js/05-detail.js)
- 阅读偏好种子在 `defaultState.settings` 与 `#style-dialog`，为字号 `20`、行距 `1.95`、`serif`（书宋）、`white`（纸白）。`#view-assistant [data-prompt]` 提供回顾《雾港来信》、推荐安静的书、整理待读三条演示提示，`sendMessage()` 把本地预写回答或由书架计算的待读列表写入 `#messages`。`defaultState.agentMode` 设为 `embedded`，用于本地界面选择。[数据脚本](./prototype/js/01-data.js) · [助手脚本](./prototype/js/10-assistant.js)

### 本地示例书源、分组与发现分类

前七项来自 `sourceTemplates`，`updatedAt` 均为 `20261201`。南窗小集来自可选导入的 `sampleSource`，`updatedAt` 为 `20261224`。表中「开启」同时表示有该项能力并默认开启，「关闭」表示有该项能力但默认关闭，「无」表示缺少可用入口。各项均为 `local:true`，使用内存中的 `inventory` 书目 ID；`.modu.example` 地址仅供显示及标识。`#source-list [data-source-menu]` 和 `[data-source-search]`、`[data-source-discover]` 以书源 ID 定位。初始书架来源 `original` 由 `sourceLabel()` 显示为「墨读原创书库」，未知 ID 回退为「本地示例书源」。[数据脚本](./prototype/js/01-data.js) · [书源脚本](./prototype/js/06-sources.js)

| ID | 书源名 | 分组 | 地址 | 搜书 / 发现 | `inventory` |
|---|---|---|---|---|---|
| `lamp` | 琅灯书房 | 文学 | `https://lamp.modu.example/` | 开启 / 开启 | `8,1,11,7,5,12,3,6,14` |
| `pine` | 松风文库 | 江湖 | `https://pine.modu.example/` | 开启 / 开启 | `9,2,13` |
| `star` | 星舟档案 | 幻想 | `https://star.modu.example/` | 开启 / 开启 | `10,4,8,14` |
| `paper` | 纸间索引 | 综合 | `https://paper.modu.example/` | 开启 / 无 | `8,9,10,11,13` |
| `slow` | 慢页茶屋 | 日常 | `https://slow.modu.example/` | 无 / 开启 | `11,5,12,14`，由 `imagePreviewSource` 补入 `15` |
| `old` | 旧渡藏书 | 文学 | `https://old.modu.example/` | 关闭 / 关闭 | `8,12,1` |
| `flow` | 流光试验室 | 幻想 | `https://flow.modu.example/` | 开启 / 无 | `10,14`，`dynamicDiscover:true` 用于诊断文案 |
| `south` | 南窗小集 | 日常 | `https://south.modu.example/` | 开启 / 开启 | `8,11,14` |

分类组名位于 `sections[].title`，分类名与书序位于 `sections[].entries`。界面定位为 `#discover-source-list .source-section-label` 与 `#discover-source-list [data-entry-source][data-entry]`。下表括号内依次为入口 ID 和书目 ID。`rank:true` 的三个入口为 `lamp/weekly`、`pine/new`、`star/echo`。[数据脚本](./prototype/js/01-data.js) · [发现脚本](./prototype/js/03-discover.js)

| 书源 ID | 分类组名 | 入口与书序 |
|---|---|---|
| `lamp` | 循着题材走 | 海港与悬疑 (`harbor`, `8,1,7,12`)、街巷与日常 (`daily`, `11,5,7,14`)、山海行记 (`journey`, `3,6,12`) |
| `lamp` | 书房每周小选 | 本周常读 (`weekly`, `8,11,7,5,1,12`)、一口气读完 (`finished`, `11,5,12,7`) |
| `pine` | 檐下藏书 | 江湖行旅 (`martial`, `9,13`)、古城异闻 (`ancient`, `2,13,9`) |
| `pine` | 行客书榜 | 新到文库 (`new`, `13,9,2`)、已成全卷 (`whole`, `9,13`) |
| `star` | 观测站 | 轨道与花园 (`orbit`, `10,14,4`)、远航回声榜 (`echo`, `4,10,8`) |
| `slow` | 一盏茶的工夫 | 槐荫下坐坐 (`tea`, `11,5`)、雨天读散文 (`rain`, `12`)、图像短篇 (`image`, `15`，由 `imagePreviewSource` 补入) |
| `slow` | 店主手记 | 留给明天 (`tomorrow`, `14,11`) |
| `old` | 渡口旧藏 | 海的来信 (`sea`, `1,8,12`) |
| `south` | 窗边小选 | 潮声与旧事 (`tide`, `8`)、一壶茶的日常 (`tea`, `11`)、寄往明天 (`tomorrow`, `14`) |
| `paper`、`flow` | 空 | `sections:[]` |

`discovery` 初始为 `source:'lamp'`、`entry:'harbor'`、`expanded:new Set(['lamp'])`、`mode:'catalog'`、`page:1`，默认 4 个发现源与 5 个参与搜书的源。`#discover-group`、`#manage-group` 初始选「全部分组」。`[data-discover-facet]` 分为「全部书籍」「未加入书架」「已在书架」；琅灯书房题材下拉 `#discover-option` 为「全部题材」「叙事作品」「散文行记」，其中散文书目为 `3,6,12`。发现与搜索的样例结果每页 3 本。[数据脚本](./prototype/js/01-data.js) · [发现脚本](./prototype/js/03-discover.js) · [搜索脚本](./prototype/js/04-search.js)

### 外部导入 fixtures

使用 `#source-file` 选择文件或用 `#source-content` 粘贴文本，经 `parseSources()` 和 `parseExplore()` 进入 `[data-import-index]` 预览行。`canonicalURL()` 将仅含协议与域名的地址规范化为带尾斜杠的 URL。`#source-content` 的 `我的书源`、`https://example.com` 是输入占位示例，纯文本 URL 的默认名称为「我的书源 N」。[书源脚本](./prototype/js/06-sources.js) · [导入样例说明](./fixtures/README.md)

| Fixture | 名称与分组 | URL、入口与输入差异 |
|---|---|---|
| `01-liubai-single.json` | 留白书局 / 随笔 | `https://liubai.invalid`。搜书 `https://liubai.invalid/search?q={{key}}`。发现组「编辑推荐」，入口「最新上架」`/explore/latest`。`lastUpdateTime:1700000000000`，`enabled:true`，`enabledExplore:false` |
| `02-liubai-update.json` | 留白书局 / 旧书 | 与 01 同址、同规则。`lastUpdateTime:1735000000000`，`enabled:false`，`enabledExplore:true`，用于同址更新与保留本地设置 |
| `03-mixed-batch.json` | 仅搜索测试源 / 混合批次 | `https://search-only.invalid`。搜书 `https://search-only.invalid/s?q={{key}}`，无发现结构。`lastUpdateTime:1735000001000`，`enabled:true`，`enabledExplore:false` |
| `03-mixed-batch.json` | 仅发现测试源 / 混合批次 | `https://explore-only.invalid`。发现入口「全部」`/all`，无搜书结构。`lastUpdateTime:1735000002000`，`enabled:true`，`enabledExplore:true` |
| `03-mixed-batch.json` | 有地址缺规则测试源 / 混合批次 | `https://missing-rule.invalid`。搜书 `https://missing-rule.invalid/s?q={{key}}`，缺 `ruleSearch.bookList`。`lastUpdateTime:1735000003000`，`enabled:true`，省略 `enabledExplore` |
| `03-mixed-batch.json` | 空名称 / 混合批次 | `https://missing-name.invalid`。搜书 `https://missing-name.invalid/s?q={{key}}`，显示名回退到 `missing-name.invalid`。`lastUpdateTime:1735000004000`，`enabled:true`，省略 `enabledExplore` |

`01`–`03` 三份导入文件里的 `bookSourceType` 均为 `0`（文本）；`04-tuku-comic.json` 为 `2`（图片类），见下一小节。完整的搜书或发现规则以 `class.book-list@tag.li`、`tag.a@text`、`class.author@text`、`tag.a@href` 分别填入 `bookList`、`name`、`author`、`bookUrl`。`parseExplore()` 将无 URL 的「编辑推荐」作为分组标题，有 URL 的条目存为静态入口。保存时写入规范化地址、名称、分组、能力、开关和静态分类等元数据。[导入样例说明](./fixtures/README.md) · [书源脚本](./prototype/js/06-sources.js)

### 图库漫画离线样例（`fixtures/04-tuku-comic.json`）

原型数据脚本里有与 `fixtures/04-tuku-comic.json` 同源的图库漫画离线样例：`tukuComicSource`（`id: 'tuku'`、`name: '图库漫画'`、`group: '漫画'`、`url: 'https://www.tuku.cc/'`、`bookSourceType: 2`）与 `comicSourceTemplates`。离线回放只走本地素材与 `/offline-sample/` 路径，不产生网络请求。`tukuComicSource` 使用工程内部短键（`name` / `group` / `url` / `updatedAt` 对应夹具里的 `bookSourceName` / `bookSourceGroup` / `bookSourceUrl` / `lastUpdateTime`），规则字段名保持 Legado；含 `offlineSample: true`、`sampleMarker`、`replayPathPrefix`、`searchCapable` / `discoverCapable`，`ruleContent.content` 用 `String.raw` 保留真实 `@js:` 文本。

| 数据形状 | 字段 |
|---|---|
| 发现条目 | `{title, url, style: {layout_flexBasisPercent, layout_flexGrow}}`（`layout_wrapBefore` 预留） |
| 结果 | `{name, coverUrl, bookUrl}`（`tukuComicBookResult`） |
| 详情 | `{name, author, intro, status, chapters[]}`，`status` 为独立字段（`'连载中'` / `'已完结'`） |
| 章节 | `{title, chapterUrl, blocks[]}` |
| 文字块 | `{type: 'text', text}` |
| 图片块 | `{type: 'image', src, source, referer, selector, sample, ...}`；`source` 取 `dom-html` / `attr-js` / `api-json`，另有一例 `encoding: 'base64-data-url'`；`referer` 均为 `https://www.tuku.cc/` |

- **130 组合**：组合只在 `exploreUrl` 表达（`tukuComicExploreEntries` 共 132 条 = 2 条状态分组入口 + 130 条组合入口）。状态序 `status1`（连载中）→ `status2`（已完结）；每状态内为地区 `region1`–`region5`（港台、日本、韩国、大陆、欧美）× 题材序（热血 1、恋爱 2、百合 4、彩虹 5、冒险 6、后宫 9、治愈 10、悬疑 16、搞笑 18、奇幻 19、历史 24、古风 31、都市 33）。URL 模板 `/comics-region{R}-tag{T}-status{S}-p{{page}}/`，`style` 为 `{layout_flexBasisPercent: 0.25, layout_flexGrow: 1}`；2 条状态分组入口为 `{layout_flexBasisPercent: 1, layout_flexGrow: 1}`。
- **78 本书池**：13 题材 × 6 本，id `tk-g{01..13}-{1..6}`，封面在 `art/03.svg`–`art/11.svg` 间循环。`categoryResults` 130 键每页 3 个 id，页内按 `(regionIdx + statusIdx) % 6` 平移，`page1` 与 `page2` 不重叠；运行时 `tukuComicCategoryResults` 只存 id，`tukuComicResultsFor(key, page)` 还原为结果。
- **目标书**：「和青梅竹马之间不会有恋爱喜剧」（id `tk-g02-1`），落在 `region2-tag2-status1` 的 `page2`，并出现在 3 个搜索用例 `tukuComicSearchCases`（`hit` / `unknown` / `keyword-mismatch`）。
- **章节**：`tukuComicChapters` 共 12 话；A5 验收用的两话为第 1 话 6 张（`art/03.svg`–`art/08.svg`）、第 2 话 3 张（`art/09.svg`–`art/11.svg`）。
- **变体**：`tukuComicChapterVariants` 的 `emptyChapter`（`blocks: []`，第 13 话）与 `brokenImageChapter`（`art/99-missing.svg`，带 `intendedError: true`，第 14 话）。
- **布局权重三情况**（`tukuComicLayoutCases`）：四项各占 25%（`{0.25, 1}`）、有剩余空间按不同权重（`{0.15, 2}`）、无权重自由换行（条目无 `style` 键）。
- **运行时 JS 全局**（`prototype/js/01-data.js` L439–658）：`tukuComicDimensions`、`tukuComicExploreEntries`（132 条）、`tukuComicBooks`（78）、`tukuComicBookById`、`tukuComicBookResult`、`tukuComicCategoryResults`（130 键只存 id）、`tukuComicResultsFor(key, page)`、`tukuComicSearchCases`、`tukuComicTextBlock`、`tukuComicImageBlock`、`tukuComicChapter`、`tukuComicChapters`、`tukuComicDetail`、`tukuComicChapterVariants`、`tukuComicLayoutCases`、`tukuComicBlockSources`、`tukuComicSource`、`comicSourceTemplates`。
- **类型标注**：原有 7 个 `sourceTemplates` 与 `sampleSource` 统一标注 `bookSourceType: 0`（`prototype/js/01-data.js:79-80`）；`sourceListSamples` 原 5 项补 `bookSourceType` 并新增 `tuku`（`type: 2, bookSourceType: 2`），其中 `slow` 也标为 `type: 2, bookSourceType: 2`，仅作书源列表的类型标注样例。`imagePreviewBook.volumes[].pages[]`（卷 + 横向页）与新 `blocks[]`（纵向图文流）是两种不同结构；`imagePreviewBook` 的来源取自 `state.sources`（统一 `bookSourceType: 0`），因此旧图片卷页在详情/阅读入口已降级为文字排版，仍由 `#image-reader-*` 演示旧的横向页结构。

### 能力识别与离线发现（`fixtures/05-dynamic-explore.json`）

能力判定口径集中在 `sourceHasSearchCapability(source)` 与 `sourceHasDiscoverCapability(source)`（`prototype/js/01-data.js`）：搜索能力取 `searchUrl` 非空或 `ruleSearch.bookList` 非空，发现能力取 `exploreUrl` 非空、`ruleExplore.bookList` 非空或 `sections` 至少有一个入口；两者都额外接受本地示例源 `local:true` 且自带 `searchCapable`/`discoverCapable` 的声明。`sourceCapabilityNote(source, kind)` 在能力缺失时返回「未配置搜索」/「未配置发现」，`renderSources()` 把它渲染为开关旁的 `<small class="source-switch-note">`；`discoverSources()`、`searchSources()`，以及 `parseSources()` 写入的 `searchCapable`/`discoverCapable` 初值，都改用这两个判定函数，所以开关 disabled、卡片提示与参与统计不会再互相矛盾。

动态 `<js>` 源：`parseExplore()` 识别 `<js>`、`@js:`、`javascript:` 开头的 `exploreUrl`，不再当成普通静态入口；`type:'button'` 的条目单独归组。渲染时 `dynamic:true` 的入口是 `disabled title="动态地址，离线演示不可用"`，维护按钮用 `data-discovery-entry` 渲染为 `.discover-entry-action`，点击只在 11-app.js 里弹离线 toast（「已清除演示缓存（离线演示）」），不执行任何脚本。

`fixtures/05-dynamic-explore.json` 是内置离线夹具 `DYNAMIC_EXPLORE_FIXTURE` 的数据契约（与 `04-tuku-comic.json` 一样不通过导入入口提供）：`marker` 为 `WN-DYNAMIC-EXPLORE-OFFLINE-v1`；`source` 是一份 `exploreUrl` 以 `<js>` 开头的书源原文；`exploreItems` 是 `G()/B()/W()` 的静态提取结果，共 35 项（index 0–34）= **9 组标题 + 25 个分类入口 + 1 个维护按钮**（「清图片线路缓存」）。运行时 `dynamicExploreFixture(source)` 按站点地址与 `exploreUrl` 是否含 `getBookSourceUrl`/`<js>` 命中夹具，`sourceDiscoverCategories(source)` 把 9 组标题还原为分组、25 个入口还原为分类（空分组被过滤），`discoverEntry(source, entryId)` 取单条，`discoverEntryAction(source, entry)` 只对「清图片线路缓存」返回 `{ok:true}`。动态源没有静态 `sections` 时，`openSourceCategories()`（「看分类」）会用这些分类补齐后再进发现目录。

合成书单与未收录：`sampleResults` 的键是分类标题，同名分类用 `title@index` 区分。夹具收录 `最近更新`（page1 6 本 / page2 4 本）、`日榜`（page1 5 本）、`全部@2`、`全部@22`（page1 各 6 本）与 `短篇@11`/`短篇@16`/`短篇@20`（page1 为空数组，表示空结果）；键缺失表示「未收录」，界面显示「离线演示未收录该分类」，空数组显示「该分类暂无内容」，两者不要混用。书单结果行传 `showDetails:false`，摘要标注「离线演示 · 合成数据」，分页复用 `data-discover-page`。

旧记录迁移：`migrateSourceCapabilities()`（`prototype/js/11-app.js`）在启动读取 localStorage 后，只把「能力标记为 false 但规则实际具备能力」的旧记录补成 true，不擅自打开 `searchEnabled`/`discoverEnabled`，内置模板源（`local:true` 且非离线样例）不参与。

## 二、Legado 录屏证据与对应演示

真机记录来自 Android 上「图库漫画」书源的一次操作，竖屏 1216×2688、录屏 33.79 秒。左列为取证记录中的单次观测，右列为墨读为界面走查准备的实现和假数据。真机数值仅用于描述这次观测。[录屏覆盖](./verification.md#legado-真机录屏实测) · [流程证据 `recordedRoutes`](./flows.json) · [视觉交接](./visual-spec.md)

| 已有文字记录的 Legado 观测 | 墨读离线演示 |
|---|---|
| 发现分类每行 3 项，每列约屏宽 26–27%。该源配置 `style.layout_flexBasisPercent:0.25` 的宽度语义为每行 4 项。 | `.source-entry-list` 在容器内容盒宽 `C≤760` 时用 `repeat(3,minmax(0,1fr))` 排 3 列，用上一节的虚构分类填充。 |
| 分类结果为单列横向条目，封面约占屏宽 21%，标题字号约为元信息的 1.5 倍。作者可空，缺简介时显示「简介: 暂无简介」。 | `#discover-results` 由 `renderDiscovery()` 立即用 `resultRow()` 渲染本地结果，主路线为「琅灯书房 → 海港与悬疑 → 潮汐档案」。 |
| 详情的 `ruleBookInfo` 为空时，书名和封面由发现条目带入。作者及最新保留标签、值为空，分组显示「未分组」，目录异步加载。 | 「慢页茶屋 → 图像短篇 → 山野图记」刻意把作者、最新和简介设为空，详情仍保留标签。目录用 `#detail-catalogue-count` 从「加载中…」过渡为「共 1 卷」。 |
| 图片阅读加载时显示「加载数据中...」及页脚 `1/0 0.0%`。约 9 秒是该次加载的单次观测。 | `renderImageChapter()` 在解码本地 `art/03.svg` 的过程中显示同样的加载文案及数值，随后等两次动画帧。固定 9 秒延迟未在原型中找到。 |
| 图片载入后页脚左「第1卷」，右 `1/~1 0.0%`，其中 `~` 表示总页数未知。 | `#image-reader-volume` 和 `#image-reader-progress` 用同样的字面值演示一张本地图与未知总页数。这个样例的书名、卷 URL 和来源取自 `imagePreviewBook` 与 `slow`。 |

任务交接说明中的另三项也是单次录屏现象。下表记录文字留档能核对的范围及对应的离线状态。

| 交接中提到的录屏观察 | 留档证据与原型定位 |
|---|---|
| 列表页橙色 spinner 约 1.5 秒 | 当前交接文字记录未提供这一颜色和时长。橙色 spinner 及 1.5 秒列表延迟未在原型中找到，`#discover-results` 直接渲染样例书单。 |
| 详情页「目录: 加载中...」 | 文字记录确认「目录:」标签与异步加载。完整的加载字面串未在录屏文字记录找到。原型把「目录:」「查看目录」和 `#detail-catalogue-count` 中的「加载中…」分别渲染。 |
| 阅读器约 9 秒空白 | 文字记录确认约 9 秒加载，并记有加载文字与进度页脚。正文区空白的起止时间未在记录中找到。原型用 `#image-reader-loading` 和 `#image-reader-footer` 展示加载。 |

交接目录中未找到原始录屏。`reference/` 中的图片是墨读原型的历史对照图。上述记录缺口需要对应录屏帧才能进一步核对。[取证与实测记录](./verification.md)

## 三、修改样例时要保留的校验依据

### `flows.json` 字面断言

当前 `flows.json` 共有 515 条锚点记录：76 条 DOM `anchors`、355 条 `sourceAnchors`（含 4 条 `rewrittenAnchors`）、70 条 `runtime` 动态断言与 14 条 `removedAnchors`。`validate_flows.py` 按 `discovery.html` 的引用顺序合并 HTML 与本地 CSS、JS 文本，再检查字面匹配。改动下列值、文案或其所在表达式时需同步核对断言。其余结构锚点见 `stateKeys`、`VIEW-*`、转移 `t-*` 和 `CASE-*`。[流程定义](./flows.json) · [静态校验脚本](./validate_flows.py)

| 保留的字面值或表达式 | 锚点来源与原型落点 |
|---|---|
| `settings:{size:20,line:1.95,font:'serif',paper:'white'}` 和 `let currentView='shelf', currentBook=books[0], currentChapter=11, catalogueTab='chapters'` | `stateKeys.persistent.settings`、`stateKeys.ephemeral.catalogueTab`，见 `defaultState` 与阅读器初始状态。 |
| `const discovery={name:'',group:'all',expanded:new Set(['lamp']),source:'lamp',entry:'harbor',mode:'catalog',facet:'all',option:'all',page:1,catalogScroll:0};` | `stateKeys.ephemeral.discovery`，见 `discovery`。 |
| `const search={query:'',scope:'all',page:1,submitted:false};`、`const manager={name:'',group:'all'};` | `stateKeys.ephemeral.search`、`stateKeys.ephemeral.manager`，见 `search`、`manager`。 |
| `detailContext={id:book.id,sourceId:sourceId\|\|'original'`、`'原书单'`、`'搜书结果'` | `stateKeys.ephemeral.detailContext`，见 `openDetails()` 与 `renderDetails()`。 |
| `data-query="潮汐档案"`、「单个书源」、「同名、同作者已合并」、`${sources.length} 个可选书源`、`本次找到 ${detailContext.candidates.length} 个来处。` | `VIEW-SEARCH`、`CASE-CROSS-SOURCE-SEARCH` 及 `t-search-*`，见 `#book-search-results`、`#search-scope` 与 `.source-change-note`。 |
| 「南窗小集已导入」「南窗小集已在书源中」、「尚未连接」、`.source-switch-note` 的「未配置搜索」「未配置发现」、`toast(searchFlag?'未配置搜索':'未配置发现')` | `t-reuse-sample-import`、`t-switch-capability-disabled` 等，见 `confirmSample()`、`sourceCapabilityNote(source, kind)`、`renderSources()` 与 `#source-list`；旧的 `· 仅搜索`、`· 仅发现`、「动态发现入口暂不可用」已删除，改用开关 disabled 加 `.source-switch-note`。 |
| 「加载数据中...」、`1/0 0.0%`、`1/~1 0.0%` | `VIEW-READER`，见 `#image-reader-loading`、`#image-reader-progress` 与 `renderImageChapter()`。 |
| `作者: ${author}`、`简介: ${intro}`、「查看目录」、「示例来源共用同一份正文；切换保留当前章节与进度。」、`已换到${sourceLabel(id)}，章节与进度已保留` | `VIEW-LIST`、`VIEW-DETAIL`、`CASE-SOURCE-SWITCH-PRESERVE`，见 `resultRow()`、`renderDetails()`、`changeBookSource()` 与 `#detail-source`。 |
| 「把这本书留在书架？」「已放入书架，阅读进度一并保留」「已在书架」「这本书已经在书架上了」 | `t-trial-exit-request`、`t-trial-add`、`t-dup-add-guard` 等，见 `exitReader()` 与 `addBook()`。 |
| 「入口已记录，尚未连接书源」「离线预览不会执行规则或访问站点。」「这份离线预览不会执行书源规则，因而没有可展示的联网书籍。」「个外部源仅静态记录」「外部真实源尚未连接，不会生成模拟搜索结果。」「已保存静态识别结果。外部源尚未连接，不会在这份离线预览中产生书籍。」 | `t-mixed-*`、`t-discover-external-empty`、`CASE-IMPORT-MIXED-STATIC` 等，见 `renderDiscovery()`、`renderBookSearch()`、`applyImport()`。 |
| 「没有找到匹配的书」「还没有参与搜书的源」「导入示例书源」「没有匹配的书源。试试更短的名称或其他分组。」「还没有可展示的发现书源。去管理页开启发现，或导入含本地书籍的示例源。」「这一格，暂时留白」「当前入口中没有符合筛选的书籍。」 | `CASE-NO-RESULT-RECOVERY`，见 `#book-search-results`、`#discover-source-list` 和 `#discover-results`。 |
| `source.updatedAt>Number(existing.updatedAt\|\|0)?'update':'existing'`、`source.bookSourceName\|\|source.name\|\|new URL(url).hostname`、`local:false,searchCapable,discoverCapable`、`inventory:[]`、「未识别搜索结构」「未识别静态发现入口」「保留本地名称、分组及搜索 / 发现开关」「缺失的能力不会补成可用规则；同地址替换也不会继承示例书籍。」 | `CASE-IMPORT-UPDATE-SAME-URL`、`CASE-IMPORT-MIXED-STATIC` 及 `t-import-*`、`t-mixed-preview`，见 `parseSources()`、`showImportReview()`、`applyImport()` 与 `#preserve-import`。 |
| 存储键 `modu-discovery-offline-v1`、三列 `grid-template-columns:repeat(3,minmax(0,1fr))` | `stateKeys.storage.anchor` 和 `VIEW-DISCOVER`，见 `storageKey` 与 `.source-entry-list`。 |

`01`–`03` 三份 fixtures 的相对路径由 `boundary.fixtures`、`bindings.fixtures` 和用例引用固定，脚本检查文件存在且为有效 JSON；`04-tuku-comic.json` 不参与这些流程，由原型数据脚本直接引用；`05-dynamic-explore.json` 在 `boundary.fixtures` 与 `bindings.fixtures` 声明（脚本校验其存在且为有效 JSON），但不被任何导入用例引用，同样不参与导入。书源名、时间戳和能力组合由导入走查核对。其余书名、作者、章名、书单顺序、阅读进度、图片卷名「第1卷」等演示值要核对下表的流程预期。`flows.json` 中的 `expect`、`stateWrite` 与 `recordedRoutes` 分别记录流程预期、状态和取证。[流程定义](./flows.json) · [导入走查](./fixtures/README.md)

此前静态核对记录的缺口已消除：`flow-source-switch` 的 `t-source-switch-open-detail` 已改用 `sourceAnchors` 定位 `renderDetails()` 的 `canSwitch=sourceIds.length>1` 与按钮条件渲染（`#detail-source`），`validate_flows.py` 静态检查当前实测通过（2026-12-25）。[流程定义](./flows.json) · [详情脚本](./prototype/js/05-detail.js)

### `VIEW-*` 的元素标识与历史走查值

`VIEW-*` 是 `flows.json` 中的视图键，`verification.md` 通过对应路线、`CASE-*` 和元素 ID 记录历史操作与复测预期。改动下列数据或元素名会影响这些走查，需同步更新相关预期。[视图定义](./flows.json) · [历史覆盖矩阵和最低核对点](./verification.md)

| 视图 | 元素或事件标识 | 要保留的走查数据与关联 |
|---|---|---|
| `VIEW-SHELF` | `#view-shelf`、`#book-grid`、`#continue-reading`、`#search-dialog` | 初始 7 本（ID `1–7`），《潮汐档案》ID `8` 未入架；放弃仍是 7 本，加入变 8 本。默认续读《雾港来信》第 12 / 32 章「灯塔来客」、36%。 |
| `VIEW-DISCOVER`、`VIEW-LIST` | `#view-discover`、`#discovery-layout[data-mode]`、`#discover-source-name`、`#discover-group`、`#discover-source-list`、`[data-expand]`、`[data-entry-source][data-entry]`、`#discover-results`、`#discover-option`、`[data-discover-facet]`、`[data-discover-page]` | 默认 4 个发现源，`lamp` 展开。筛「琅灯」得到 `1 / 4`。入口 `harbor` 共 4 本 2 页，第一页依次为潮汐档案、雾港来信、旧巷书店。仅关 `lamp` 发现后剩 `pine,star,slow`，回退为 `pine/martial`，该入口有松下问剑、灯下过客。`slow/image` → 山野图记覆盖空字段。 |
| `VIEW-SEARCH` | `#view-search`、`#book-search-form`、`#book-search-input`、`#search-scope`、`#book-search-results`、`[data-query="潮汐档案"]` | 初始 5 个源参与搜书，范围下拉有 10 项。搜「潮汐档案」合并为 1 本，候选 `lamp,star,paper`，单源 `source:paper` 仍命中。导入 `south` 后 6 个源参与，候选增加 `south`。单独导入混合批次后，范围下拉有 13 项，外部源只贡献可选范围。 |
| `VIEW-DETAIL` | `#main-dialog`、`#dialog-title`、`#detail-source`、`#detail-info-title`、`#detail-chapters`、`[data-detail-chapter][data-chapter-book]` | 《潮汐档案》可见 4 个来源，含未参与本次搜书的 `old`，note 显示「本次找到 3 个来处。」。换至 `star` 显示星舟档案并保留进度。目录为 3 章，可直开第二章「堤岸上的刻痕」或读到末章「仍然亮着的窗」。 |
| `VIEW-READER` | `#reader`、`#chapter-heading`、`#chapter-progress`、`#chapter-progress-label`、`#reader-status-progress`、`#reader-details`、`#reader-add`、`#exit-reader`、`#image-reader`、`#image-reader-controls`、`#image-reader-footer` | 直开《潮汐档案》第二章时 `trialSession.id=8`、`chapter:1`、`progress:33`、`scrollRatio:0`，历史换源后为 `sourceId:star`，试读书签为 `[1]`。放弃清除临时状态，加入将来源、进度、书签写入书架状态。图片路线用《山野图记》的一卷及第二节列出的页脚文案。 |
| `VIEW-SOURCES` | `#view-sources`、`#source-list`、`#manage-source-name`、`#manage-group`、`[data-source-menu]`、`[data-source-search]`、`[data-source-discover]`、`[data-search-source]`、`[data-browse-source]`、`[data-category-source]`、`.source-switch-note` | 管理初始 7 源。`paper` 仅搜索（发现开关 disabled 并标「未配置发现」），`slow` 仅发现（搜书开关 disabled 并标「未配置搜索」），`flow` 无发现结构，`old` 两项能力均有且开关默认关闭。单独切换 `lamp` 开关与复用 `south` 的搜书、书单是走查输入。历史复测 B 的 `slow` 本地书数为 4，当前初始化补入《山野图记》后为 5。 |
| `VIEW-IMPORT` | `#source-content`、`#source-file`、`#preserve-import`、`#import-error`、`[data-import-index]`、`[data-action="apply-import"]` | 留白书局 01 和 02 同址、不同时间戳，存为 `https://liubai.invalid/`。预览依次覆盖新增、可更新、重导较旧版时已存在。保留本地设置时沿用「随笔」及原开关。取消保留时改用「旧书」及 02 的开关。03 的 4 种静态结构、域名回退、外部发现 0 本和坏 JSON 行内错误均有历史走查。 |

另有几组由走查输入产生的历史值。发现目录回退检查使用 `catalogScroll=100`。阅读器后退、前进及刷新检查使用在架《雾港来信》第十二章「灯塔来客」、36%、`sourceId:old`、`scrollRatio:0.4198`（`readerScrollTop:563`）及书架「在读」筛选下的 3 本。导入错误恢复记录使用 `https://pasted.example/`、恢复测试源 `https://recovered-source.invalid/`，并以「没有这个书源zzz」与 `0 / 5` 核对发现筛选空态。这些值保存在历史观测中，原型定义以第一节的初始数据为准。[历史覆盖矩阵与后退、前进、刷新记录](./verification.md)

`verification.md` 的 437 是早期快照的锚点计数。历史浏览器结果以其中记录的版本与路线为准，逐条自动断言与原始运行记录未随交接目录交付。[静态检查与浏览器历史](./verification.md)

## 四、封面素材与离线路径

`prototype/art/` 有 12 张 SVG。`01.svg` 至 `11.svg` 为第一节逐本列出的 11 张书封，尺寸均为 300×430，由 `coverHTML()` 写到 `.cover img`。`fog-harbor.svg` 为 960×360 的书架主图，由 `img.hero-art` 加载。`art/03.svg` 同时作为《山野图记》的单张阅读插图，通过 `imagePreviewBook.imagePage` 和 `#image-reader-art` 加载。12 个文件均经 `<img>` 引用。12–15 号书用 `.type-cover` 生成字封，封面配色来自各书的 `coverBg` 和 `coverInk`。[原型页面](./prototype/discovery.html) · [数据脚本](./prototype/js/01-data.js) · [视觉交接](./visual-spec.md)

保持 `prototype/discovery.html` 与同级 `art/` 的相对位置。以 `file:` 打开时，浏览器按承载图片元素的 HTML 文档 URL 解析 `art/...`，即使 `src` 由 `js/01-data.js` 中的数据生成，也仍相对于 `discovery.html`。通过外层预览器打开时，文档 URL 仍是 iframe 内的 `discovery.html`。本地引用满足页面的 `img-src 'self' file: data:` 约束。[原型页面](./prototype/discovery.html) · [交接索引](./README.md)

## 五、静态外部源的用途

三份外部导入样例是演示用的静态外部源。导入成功表示原型已保存静态元数据。外部源的 `local:false`、`inventory:[]`，其发现页 `#discover-results .external-state` 显示「入口已记录，尚未连接书源」，全局搜书将其计为「外部源仅静态记录」。页面的 CSP 使用 `connect-src 'none'`。`04-tuku-comic.json` 不通过导入入口提供，也不进入全局搜书的外部源统计，它是内置离线样例 `tukuComicSource` 的数据契约。真实可用的书源样本在仓库其他位置。[导入样例说明](./fixtures/README.md) · [原型页面](./prototype/discovery.html) · [书源脚本](./prototype/js/06-sources.js)

内置书源及通过 `confirmSample()` 加入的「南窗小集」使用预置本地书目和原创正文，支持走查发现、搜书、阅读与换源。[交接索引](./README.md) · [研究记录](./source-research.md)

## 六、与真实书源运行能力的差距

样例覆盖两种书源类型：`01`–`03` 是文本类（`bookSourceType: 0`）、免登录、静态成功路径的导入样例；`04-tuku-comic.json` 与 `tukuComicSource` 是图片类（`bookSourceType: 2`）的真实 S0 结构，但内容全部走 `/offline-sample/` 与本地素材离线回放，仍是离线样例，不是联网运行。`@js:` 在夹具里以数据形态保留（`ruleContent.content` 的 `String.raw` 文本与 `tukuComicBlockSources` 的 `attr-js` 样例），原型不执行脚本、不解析 JavaScript、不发起请求。源编辑页（六 Tab 编辑器）已在本轮删除，原 `#edit-source-type` 不再存在。[导入样例说明](./fixtures/README.md) · [书源脚本](./prototype/js/06-sources.js) · [图片阅读脚本](./prototype/js/08-reader-image.js) · [Flutter 映射](./flutter-map.md)

以下是真实书源运行可能用到、演示数据与离线原型均未覆盖的能力。表中同时列出界面上容易被当成运行能力的占位。[Legado 兼容规范](../../compat/legado-compat-spec.md) · [能力矩阵](../../compat/legado-capability-matrix.md)

| 真实书源能力 | 原型中的对应位置或状态 |
|---|---|
| 登录与会话校验 `loginUrl`、`loginUi`、`loginCheckJs` | 书源编辑界面已删除，登录字段只存在于书源 JSON 数据中；真实 S0 夹具保留 `header` 等字段。登录执行未在原型中找到。 |
| 书源 JS 引擎、`java.getString`、`java.ajax`、`java.startBrowserAwait` 与 `Packages.java.*` JVM 类直调 | `@js:` 仅在 `ruleContent.content`（`tukuComicSource`）与 `blockSources`（`attr-js`）中作为数据形态出现；`parseSources()`、`parseExplore()` 只读取可静态识别的结构，不执行脚本。JS 沙箱、规则执行和 JVM 桥接未在原型中找到。 |
| Cookie 管理，例如 `enabledCookieJar` 和会话 Cookie | 书源编辑界面已删除，`enabledCookieJar` 等只在书源 JSON 中保留字段；书源 Cookie 管理未在原型中找到。 |
| 响应或图片内容解密，包括 `ruleContent.imageDecode` | 图片块 `src` 使用本地 SVG 素材（`art/03.svg`–`art/11.svg`），`brokenImageChapter` 用缺失的 `art/99-missing.svg` 演示失败；`encoding: 'base64-data-url'` 只是块数据形态，没有真实解码。书源响应解密未在原型中找到。 |
| 多线路轮换 | `#detail-source` 在虚构来源之间切换，候选共用本地正文。请求线路轮换和故障回退未在原型中找到。 |
| 并发限速 `concurrentRate` | 搜索走 `searchReplayFor` 的本地回放用例，发现走 `tukuComicResultsFor`；书源请求调度与限速未在原型中找到。 |
| 动态 `exploreUrl`（例如 `@js:`） | `tukuComicSource.exploreUrl` 是真实 S0 的静态 132 条 JSON；`@js:` 只出现在 `ruleContent.content` 的数据形态中。`05-dynamic-explore.json` / `DYNAMIC_EXPLORE_FIXTURE` 的 `<js>` 分类与合成书单是静态提取结果（`sourceDiscoverCategories` / `discoverCategoryBooks`），`type:'button'` 的维护动作只弹离线 toast；真正的 JS 执行与动态分类求值仍未在原型中找到。 |

这是交接原型的已知边界，交接范围是离线呈现交互与状态：原型支持的是 `exploreUrl` 静态入口、`{{page}}` 翻页与 `checkKeyWord` 的本地回放语义，不是可执行的书源运行时。[研究记录](./source-research.md) · [Flutter 映射](./flutter-map.md)
