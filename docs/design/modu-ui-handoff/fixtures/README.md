# modu-ui-handoff 导入夹具

本目录的 5 个 JSON 中，`01`–`03` 是外部导入测试输入，仅供导入与更新预览验收使用，全部是使用 `.invalid` 域名的虚构书源，不能联网，请勿替换为真实地址；`04-tuku-comic.json` 是「图库漫画」离线回放的数据契约，`05-dynamic-explore.json` 是动态发现（`<js>` exploreUrl）的离线回放数据契约，二者都用于原型数据脚本与客户端对照，同样不联网（见文末“04-tuku-comic.json”与“05-dynamic-explore.json”）。2026-12-24 已用隔离 Chrome 对当前原型页面做过实测（见“原型实测”）；Flutter 侧差异来自现有校验/导入/解析代码与兼容规格，本轮没有在 Flutter 运行。

入口口径：内置“南窗小集”属于原型内置示例，随预览器可用；本目录的 `01`–`03` 三份外部文件用于独立的“外部文件导入”场景，需按本目录说明自行准备文件后导入；`04`、`05` 不参与导入，由原型数据脚本直接引用。预览器任务说明与路线四中的素材口径以此为准——先核对开关，再验证已有源快捷搜书、取消与内置南窗小集；外部文件导入另设独立场景。

## 用户可操作步骤

在隔离浏览器配置中通过 `file://` 打开 `docs/design/modu-ui-handoff/prototype/discovery.html`，不要使用日常浏览器配置，也不需要联网。以下按钮均按原型当前文案描述。

1. **01 → 02，默认保留（含预览取消）**
   1. 进入“书源”，点击“导入书源”打开“添加书源”。
   2. 点击“从文件导入 JSON / TXT”，选择 `01-liubai-single.json`。看到“文件已读取，确认后导入。”后点击“识别并预览”。
   3. 在“确认导入书源”中查看 01 的名称、地址、能力行、标签与勾选状态。
   4. 先点“重新选择”返回“添加书源”，检查浏览器存储没有新增留白书局（验证预览取消不写入）。
   5. 再次选择 01 并“识别并预览”，点击“保存所选书源”。成功后点“查看管理列表”，核对卡片能力行、分组、两个开关与“去搜书”/“去逛逛”，必要时在开发者工具查看 `localStorage` 的 `modu-discovery-offline-v1`。
   6. 回到书源页再次“导入书源”，选择 `02-liubai-update.json`，识别并预览。保持“保留本地名称、分组及搜索 / 发现开关”**默认勾选**，直接“保存所选书源”，核对存储中的分组、开关、更新时间与列表卡片。
   7. 切到“发现”，确认因 01 的 `enabledExplore=false`，留白书局不在发现目录中。

2. **01 → 02，取消保留与外部源静态能力**
   1. 用全新隔离配置（或清空该页 `localStorage` 后刷新）重新按 01 步骤导入并保存 01。
   2. 导入 `02-liubai-update.json`，进入预览后**取消勾选**“保留本地名称、分组及搜索 / 发现开关”，再“保存所选书源”。
   3. 在管理列表核对分组与两个开关已变为 02 的值，卡片出现“去搜书”和“去逛逛”。
   4. 点卡片“去逛逛”，观察发现页对已导入外部源的静态能力说明，确认没有产生联网书籍；再切到搜书页（顶部“搜书名、作者”），确认因 02 的 `enabled=false`，留白书局不在搜索范围中。

3. **03 混合批次逐项结果**
   1. 用全新隔离配置进入“书源”→“导入书源”，选择 `03-mixed-batch.json`，识别并预览。
   2. 逐行核对 4 项的名称、地址、能力行、标签和勾选状态（重点是空名称回退、缺规则与仅发现项）。
   3. 保持全部勾选，点“保存所选书源”并“查看管理列表”。
   4. 逐张核对 4 个外部书源卡片：能力行、开关是否可用/开启、是否提供“去搜书”/“去逛逛”。
   5. 对“仅发现测试源”点“去逛逛”，观察发现页外部源注释与“尚未连接”结果区；再到搜书页查看搜索范围选项，只选“仅搜索测试源”搜索一个不存在的书名，观察空结果警示。

4. **整批非法 URL（额外边界检查，不放入 fixtures）**
   1. 在“添加书源”的文本框粘贴两条非法地址的数组，例如：
      `[{"bookSourceName":"整批非法示例甲","bookSourceUrl":"ftp://bad-a.invalid"},{"bookSourceName":"整批非法示例乙","bookSourceUrl":"not-a-url"}]`
   2. 点击“识别并预览”，观察错误提示、是否进入预览、存储与管理列表是否变化。
   3. 也可把第一项改为合法 `https://batch-ok.invalid`、第二项保持非法，确认整批是否仍被拒绝、第一项是否落盘。

## 原型实测

- **环境与方法**：Windows，Chrome `159.0.8154.113`，`--headless=new` + DevTools 协议；每个场景使用新建的临时 `--user-data-dir`，禁用后台网络，并用 CDP 阻断所有 `http://`、`https://` 请求。原型通过 `file://` 本地打开 [交互原稿](../prototype/discovery.html)。文件导入通过真实 `input[type=file]`（`DOM.setFileInputFiles`）设置 fixtures 原文件，再实际点击页面按钮。共 166 项检查，166 项通过，0 项失败。
- **网络**：4 个场景页面只请求本地 `file://` 资源（`discovery.html` 与 `art/*.svg`，每场景 10 个唯一请求）；`http(s)` 请求 0 个、`.invalid` 主机请求 0 个、失败请求 0 个。没有执行脚本或访问站点。
- **存储口径**：页面状态保存在 `localStorage['modu-discovery-offline-v1']`；初始为空。保存前无外部源。原型会把 `bookSourceUrl` 规范化（例如 `https://liubai.invalid` 在预览、卡片、存储中均显示/保存为 `https://liubai.invalid/`），这是实测行为，不是夹具文件内容。

### 01 与 01 → 02 实测

- **01 单独导入**：预览标签“新增”，默认勾选；能力行“有搜索结构 · 1 个发现入口”；不出现保留开关；保存成功对话框为“新增 1 个书源”和“已保存静态识别结果。外部源尚未连接，不会在这份离线预览中产生书籍。”。管理卡片显示分组 `随笔`、能力行“已识别搜索结构 · 已识别发现入口 · 尚未连接”，`参与搜书` 开（可用）、`开启发现` 关（可用），同时有“去搜书”和“去逛逛”。
- **01 存储（实测值）**：`name=留白书局`、`group=随笔`、`url=https://liubai.invalid/`、`local=false`、`searchCapable=true`、`discoverCapable=true`、`searchEnabled=true`、`discoverEnabled=false`、`dynamicDiscover=false`、`updatedAt=1700000000000`、`sections=[{"title":"编辑推荐","entries":[{"id":"entry-1","title":"最新上架"}]}]`。`exploreUrl` 的仅标题项“编辑推荐”成为分组标题，带相对 URL 的“最新上架”只成为 1 个静态入口；不解析、不执行相对 URL。
- **预览取消**：点“重新选择”回到“添加书源”；导入前与取消后 `localStorage` 完全一致（全新配置下均为空，无 `liubai.invalid`、外部源 0 个）。
- **02 默认保留**：预览标签“可更新”、默认勾选；出现“保留本地名称、分组及搜索 / 发现开关”且默认勾选；保存成功为“替换 1 个书源”。保存后仍是同一 `id`，`name=留白书局`、`group=随笔`、`searchEnabled=true`、`discoverEnabled=false`（保留 01 的开关与分组），`searchCapable=true`、`discoverCapable=true`，`updatedAt=1735000000000`（采用 02 较新时间），`sections` 更新为 02 的相同识别结果。后出现“替换 1 个书源”不增加源数量。发现页在默认保留后显示 `4 / 4 个发现书源`，不含“留白书局”（因 `discoverEnabled=false`）。
- **01/02 的较新时间**：两种保存方式下 `updatedAt` 都更新为 `1735000000000`。

### 02 取消保留实测

- 预览中点击“保留本地名称、分组及搜索 / 发现开关”复选框后变为未勾选；保存成功为“替换 1 个书源”。
- 保存后同一 `id`：`name=留白书局`、`group=旧书`、`url=https://liubai.invalid/`、`searchCapable=true`、`discoverCapable=true`、`searchEnabled=false`（采用 02 的 `enabled=false`）、`discoverEnabled=true`（采用 02 的 `enabledExplore=true`）、`updatedAt=1735000000000`、`sections` 同 01/02 的 `编辑推荐 → 最新上架`。
- 管理卡片分组变为 `旧书`；`参与搜书` 关（可用）、`开启发现` 开（可用）；能力行仍为“已识别搜索结构 · 已识别发现入口 · 尚未连接”。
- 点“去逛逛”后：发现目录显示 `5 / 5 个发现书源`，外部源折叠行摘要为 `旧书 · 1 个入口`，注释为“已静态识别 1 个发现入口。离线预览不会执行规则或访问站点。”；结果区面包屑为 `发现 留白书局 旧书`，标题“最新上架”，提示标题“入口已记录，尚未连接书源”，说明为““最新上架”来自你导入的静态配置。这份离线预览不会执行书源规则，因而没有可展示的联网书籍。”，联网书籍卡片 0 个。
- 因 `searchEnabled=false`，搜书页范围选项不含“留白书局”。

### 03 混合批次实测

预览中 4 项均为“新增”且默认勾选，无保留开关；点击“保存所选书源”后成功对话框为“新增 4 个书源”。原型**没有按项拒绝任何一项**：空名称项被回退命名后保存，缺规则项也被保存但能力被标为不可用。

| 项 | 预览名称 / 地址（规范化） | 预览能力行 | 存储能力与开关 | 管理卡片与可见操作 |
| --- | --- | --- | --- | --- |
| 1 仅搜索 | 仅搜索测试源 / `https://search-only.invalid/` | 有搜索结构 · 未识别静态发现入口 | `searchCapable=true`、`discoverCapable=false`、`searchEnabled=true`、`discoverEnabled=false`、`sections=[]` | 能力行“已识别搜索结构 · 未识别静态发现入口 · 尚未连接”；搜书开可用、发现关且禁用，仅有“去搜书” |
| 2 仅发现 | 仅发现测试源 / `https://explore-only.invalid/` | 未识别搜索结构 · 1 个发现入口 | `searchCapable=false`、`discoverCapable=true`、`searchEnabled=false`、`discoverEnabled=true`、`sections=[{"title":"发现入口","entries":[{"id":"entry-0","title":"全部"}]}]` | 能力行“未识别搜索结构 · 已识别发现入口 · 尚未连接”；搜书关且禁用、发现开可用，仅有“去逛逛” |
| 3 有地址缺规则 | 有地址缺规则测试源 / `https://missing-rule.invalid/` | 未识别搜索结构 · 未识别静态发现入口 | `searchCapable=false`、`discoverCapable=false`、`searchEnabled=false`、`discoverEnabled=false`、`sections=[]` | 能力行“未识别搜索结构 · 未识别静态发现入口 · 尚未连接”；两个开关均禁用且关，无“去搜书”/“去逛逛” |
| 4 空名称 | `missing-name.invalid` / `https://missing-name.invalid/` | 有搜索结构 · 未识别静态发现入口 | `name=missing-name.invalid`、`group=混合批次`、`searchCapable=true`、`discoverCapable=false`、`searchEnabled=true`、`discoverEnabled=false`、`sections=[]` | 卡片显示名称 `missing-name.invalid` 与地址 `https://missing-name.invalid/`；能力行“已识别搜索结构 · 未识别静态发现入口 · 尚未连接”；搜书开可用、发现关且禁用，仅有“去搜书” |

- 4 项均属 `group=混合批次`、`local=false`、`dynamicDiscover=false`；`updatedAt` 依次为 `1735000001000`、`1735000002000`、`1735000003000`、`1735000004000`。
- **空名称口径**：`bookSourceName` 为空字符串时回退为地址的主机名 `missing-name.invalid`；不报错，也不拒绝。
- **缺规则口径**：有 `searchUrl` 但缺 `ruleSearch.bookList` 时标为“未识别搜索结构”，不补全规则；预览仍可保存（保存成功文案与普通新增一致）。`searchEnabled=false` 且该源不在搜索范围内。
- **仅发现测试源去逛逛**：发现目录折叠摘要 `混合批次 · 1 个入口`，注释同前（1 个发现入口）；结果区面包屑 `发现 仅发现测试源 混合批次`，入口标题“全部”，提示标题“入口已记录，尚未连接书源”，说明为““全部”来自你导入的静态配置。这份离线预览不会执行书源规则，因而没有可展示的联网书籍。”，联网书籍卡片 0 个。
- **搜书范围**：导入 03 后未选具体源时说明为 `7 个源参与搜书 · 2 个外部源仅静态记录`；下拉包含“分组 · 混合批次”、“仅搜索测试源”与 `missing-name.invalid`，不包含“仅发现测试源”与“有地址缺规则测试源”。选中“仅搜索测试源”并搜索不存在的书名时：范围说明 `1 个源参与搜书 · 1 个外部源仅静态记录`，摘要 `“不存在的测试书名” · 找到 0 本作品 同名、同作者已合并`，空结果标题“没有找到匹配的书”，正文“暂时没找到这本书，试试作者名、缩短书名，或换一个范围。外部真实源尚未连接，不会生成模拟搜索结果。”，按钮“搜索全部参与源”，书籍卡片 0 个。

### 整批非法 URL 实测

- 全部非法批次（第 1 项 `ftp://bad-a.invalid`，第 2 项 `not-a-url`）：停留在“添加书源”对话框，不进入预览；错误文案为 `第 1 个书源：书源地址需要以 http:// 或 https:// 开头。`；`localStorage` 与导入前一致（仍为空），无外部源写入。
- 混合批次（第 1 项合法 `https://batch-ok.invalid`，第 2 项 `ftp://bad-b.invalid`）：整批被拒绝，错误文案为 `第 2 个书源：书源地址需要以 http:// 或 https:// 开头。`；不进入预览，**第 1 项合法书源也不会落盘**（存储不含 `batch-ok.invalid`）；关闭对话框后管理列表也无该源。
- 口径：原型解析到任一非法 URL 即整批失败，只显示首个错误对应的项号；这不是“部分成功”。

## Flutter 差异（静态核对，非本轮实测）

以下来自现有 Flutter 模型/校验/导入/解析代码与 `docs/compat/legado-compat-spec.md` 的对照，**本轮没有运行 Flutter 界面或导入流程**；原型实测结果不应直接当作 Flutter 行为。

- **01 → 02 更新**：Flutter 导入同 URL 书源时直接覆盖，不保留旧分组与旧开关。因此 02 覆盖后分组应为 `旧书`，开关采用 02 的 `enabled=false`（搜书关）与 `enabledExplore=true`（发现开），更新时间取较新的 `1735000000000`。原型只有勾选“保留…”（默认）时才保留 `随笔`/搜书开/发现关；取消勾选才得到与 Flutter 相同的覆盖结果。
- **03 缺必填项**：Flutter `DefaultBookSourceValidator` 把空的 `bookSourceName` 视为 error，该项导入失败并计入校验失败汇总（`SourceImportService` 的批量提示形如 `成功导入 N 个书源，另有 M 个未通过校验。`），不会回退为 hostname。原型则 4 项全部保存成功，第 4 项显示 `missing-name.invalid`。因此“混合批次部分成功并给出明确警示”目前只由 Flutter 侧校验体现，原型未实现该拒绝/警示。
- **03 缺规则**：Flutter `DefaultBookSourceValidator` 不检查规则字段是否缺失，导入阶段不会仅因缺 `ruleSearch.bookList` 拦截；但书源检查（`source_checker`）对“有 `searchUrl` 但缺 `ruleSearch.bookList`”返回失败 `searchUrl 已配置但缺少 ruleSearch.bookList`，搜索解析（`SourceParser`）也会因缺少 `ruleSearch.bookList` 报 `ruleMissing`（`缺少规则字段 ruleSearch.bookList`）。原型没有检查/执行流程，只在能力行标为“未识别搜索结构”、禁用搜索开关并不让该源参与搜索。
- **03 仅发现**：Flutter 搜索解析要求 `searchUrl` 与 `ruleSearch.bookList`，否则不当作可搜索源；发现分类解析要求 `exploreUrl` 为 JSON 数组，并会用 `resolveUrl` 解析相对 URL；原型同样不把仅发现源当作可搜索源，但只保留入口 `title/id` 与入口数，不解析、不执行相对 URL。
- **整批非法 URL**：Flutter 导入按项校验/处理，失败项进入 failures 不影响同批合法项（不会整批拒绝；具体 URL 判定与错误文案以 Flutter 校验代码为准）；原型则整批拒绝、显示 `第 N 个书源：…`，合法项也不落盘。
- **存储内容**：原型 localStorage 只保存识别摘要（名称、分组、地址、能力、开关、更新时间、静态 `sections` 等），不保存原始规则文本、不执行规则；Flutter 保存完整书源模型，校验与规则执行在 Flutter 侧进行。

## 与原型内置可搜样本的区别

这些文件是需通过导入入口提供的外部 JSON 输入，不会被预置；站点均为 `.invalid`，导入后只显示静态识别结果，不会产生真实联网结果。原型内置可搜样本（如“潮汐档案”等）由原型自带、可直接搜索，二者不要混用；本目录文件不替代内置可搜样本。

## 04-tuku-comic.json（图库漫画离线夹具）

`04-tuku-comic.json`（2576 行，92,618 字节）不是外部导入夹具，而是原型「图库漫画」离线回放的数据契约。它以真实 S0「图库漫画」书源（`https://www.tuku.cc/`、`bookSourceType: 2`）的全部 18 个真实字段为基础，补齐真实 S0 无此键的 `ruleBookInfo`（按需求补 `{}`）、`bookSourceComment`、`offlineSample`；`exploreUrl` 原样保留真实 132 条（2 条状态分组入口 + 130 条组合入口）。

`offlineSample` 子结构：

| 键 | 内容 |
|---|---|
| `marker` | 离线回放标记（与原型 `TUKU_OFFLINE_MARKER` 对应） |
| `siteUrl` | `https://www.tuku.cc/` |
| `replayPathPrefix` | `/offline-sample/` |
| `reservedStyleKeys` | 预留 `layout_wrapBefore` |
| `dimensions` | 2 状态 × 5 地区 × 13 题材 = 130 组 |
| `books` | 78 本书池 |
| `categoryResults` | 130 键，每键 `page1` / `page2` 书目 id 数组 |
| `search` | 3 个搜索用例（hit / unknown / keyword-mismatch） |
| `detail` | 目标书名、作者、简介、章节与独立 `status` |
| `variants` | `emptyChapter`（`blocks: []`）、`brokenImageChapter`（`art/99-missing.svg`，带 `intendedError: true`） |
| `layoutWeightCases` | 3 种布局权重情况（各占 25% / 剩余空间按权重 / 无权重自由换行） |
| `blockSources` | 图片块的 `source` 形态样例（`dom-html` / `attr-js` / `api-json`，另有一例 `encoding: 'base64-data-url'`） |

- 回放路径：章节 URL 形如 `/offline-sample/comic/tk-g02-1/chapter-N/`，详情 `bookUrl` 形如 `/offline-sample/comic/<id>/`，全部为离线回放路径，不产生网络请求。
- 素材：`art/03.svg`–`art/11.svg` 全部存在，仅 `art/99-missing.svg` 刻意缺失，用于 `brokenImageChapter` 的坏图变体。
- 数据契约的字段形状、130 组合、书池与运行时 JS 全局见 [sample-data.md](../sample-data.md) 的「图库漫画离线样例」；`@js:` 在夹具里只是数据形态，原型不执行脚本。

## 05-dynamic-explore.json（动态发现离线夹具）

`05-dynamic-explore.json` 不是外部导入夹具，而是动态发现（`exploreUrl` 以 `<js>` 开头）离线回放的数据契约，对应原型数据脚本里的 `DYNAMIC_EXPLORE_FIXTURE`。它只由 `dynamicExploreFixture(source)` 按站点地址与 `exploreUrl` 特征命中，不走 `#source-file` / `#source-content` 导入，也不计入外部源统计。

| 键 | 内容 |
|---|---|
| `marker` | `WN-DYNAMIC-EXPLORE-OFFLINE-v1`（离线回放标记） |
| `source` | 一份真实 Legado 书源原文（`bookSourceType: 2`、`exploreUrl` 为 `<js>`、含 `searchUrl`），逐字保留 |
| `exploreItems` | 35 项静态提取结果（index 0–34）：**9 项 `type:'title'` 分组标题 + 25 项 `type:'link'` 分类入口 + 1 项 `type:'button'` 维护按钮**（「清图片线路缓存」） |
| `sampleResults` | 合成书单（离线演示 · 合成数据），键为分类 `title`，同名分类用 `title@index` |

- 提取口径：`exploreItems` 是 `source.exploreUrl` 里 `G()/B()/W()` 调用的静态提取结果，不是执行 JS 的产物；原型不执行脚本、不访问站点。`title` 项 `style` 为 `{layout_flexBasisPercent:1, layout_wrapBefore:true, layout_justifySelf:'flex_start'}`，`link` / `button` 项为 `{layout_flexBasisPercent:0.23}`；`button` 项的 `action` 来自 `W(t,a)` 的拼接结果，只做离线演示。
- 已收录的合成书单：`最近更新`（`page1` 6 本 / `page2` 4 本）、`日榜`（`page1` 5 本）、`全部@2`、`全部@22`（各 `page1` 6 本）、`短篇@11` / `短篇@16` / `短篇@20`（`page1` 为空数组，表示空结果）。`年榜`（index 7）等未出现在 `sampleResults` 中的分类表示「未收录」，界面显示「离线演示未收录该分类」，与空数组的「该分类暂无内容」区分；缺少 `page2` 键表示该分类未收录第 2 页。
- 书籍字段为 `id` / `title` / `author` / `cover` / `url` / `intro` / `kind`，封面使用 `art/` 现有占位 SVG，`url` 带 `/offline-sample/` 前缀，不产生网络请求。
- 字段形状、9 组 / 25 分类 / 1 维护按钮与合成书单口径见 [sample-data.md](../sample-data.md) 的「能力识别与离线发现」。
