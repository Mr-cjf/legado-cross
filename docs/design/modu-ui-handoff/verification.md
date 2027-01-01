# 墨读交接取证与实测记录

本文记录 Legado 真机录屏实测与墨读离线原型的历史验证。此次更新依据随任务提供的录屏视觉分析修订三条路线，修订后的原型、静态锚点和 Flutter 应用均待验证。原型以虚构书源、本地原创文字与插图作离线演示。[交接索引](./README.md) · [Flutter 映射](./flutter-map.md)

## 一、依据与覆盖范围

| 类别 | 位置 | 能证明 | 不能证明 |
|---|---|---|---|
| 用例定义 | [flows.json](./flows.json) · [README.md](./README.md) | 原型入口、预期状态、用例与恢复路径 | 执行结果 |
| 静态检查 | [历史静态检查](#二静态检查) | 当时快照的 JSON 结构、ID、引用、样例文件和锚点 | 当前修订的静态检查与交互行为 |
| 浏览器实测 | [历史浏览器实测](#三浏览器实测) | 当时原型在所列浏览器、视口与操作序列下的断言 | 当前修订的表现、其他设备、Flutter |
| Legado 真机录屏实测 | [录屏覆盖与待验证](#legado-真机录屏实测) | 本次「图库漫画」操作中出现的路径、信息与文案 | 录屏未出现的行为、墨读原型或 Flutter 实现 |

历史浏览器实测的覆盖状态以第三节矩阵为准。AI 助手与「我的」两页仅参与过布局检查。

## Legado 真机录屏实测

样本为 Android 真机浏览「图库漫画」书源，1216×2688 竖屏，时长 33.79 秒。录屏中的指标和界面描述均为这一段操作的实测记录。[三条交接路线](./visual-spec.md#11-录屏对应的三条路线) · [流程索引](./flows.json)

### 录屏覆盖

| 路线 | 实测与配置证据 |
|---|---|
| 发现分类 | 「图库漫画」实测每行三个分类入口，每列约为屏宽的 26–27%。书源配置保留 `style.layout_flexBasisPercent: 0.25`，其 25% 基准宽度语义对应每行四项，与本次排列有差异。 |
| 分类结果 | 单列横向条目，左侧封面约占屏宽 21%，右侧标题字号约为元信息的 1.5 倍。作者可留空，缺简介显示「简介: 暂无简介」。 |
| 书籍详情 | 该源 `ruleBookInfo` 为空，封面与书名由发现条目带入。书籍信息依次为「作者:」「来源:」「最新:」「分组:」「目录:」。作者和最新缺值时保留标签，来源为书源名，书籍分组默认「未分组」，目录异步加载。「来源」「分组」「目录」行分别提供「换源」「设置分组」「查看目录」。底部固定「放入书架」（深灰）与「阅读」（橙红）。 |
| 搜索入口 | 从书源菜单打开搜索页时查询为空，页面未显示当前书源名。 |
| 书源菜单 | 五项依次为「编辑」「置顶」「搜索」「刷新」「删除」，均为文字。 |
| 编辑书源 | Tab 依次为「基本」「搜索」「发现」「详情」「目录」「正文」。基本页列出源 URL、源名称、源分组、源注释、登录 URL、登录 UI、登录检查 JS、封面解密、书籍 URL 正则、请求头，另有类型下拉及启用、发现、CookieJar 三个复选。 |
| 图片加载 | 加载时全屏只显示「加载数据中...」及页脚「1/0 0.0%」。本次画面没有圆环、骨架、占位图或重试按钮。加载约 9 秒属单次观测。 |
| 图片进度 | 页脚左侧为「第1卷」，右侧「1/~1 0.0%」，`~` 表示总页数未知。 |
| 图片工具栏 | 顶栏显示 `←`、书名、换源、刷新、下载、`⋮`。第二行显示卷名、章节 URL 与书源名按钮。还可见左侧竖向亮度条、四个圆形按钮、上一章／进度条／下一章，以及底部「目录」「朗读」「界面」「设置」四个 Tab。 |

### 待验证

- **搜索结果页**。录屏未输入关键词，也未提交搜索。
- **目录页**。录屏覆盖详情中的目录行和入口。
- **发现页滚动与分页**。
- **分类结果列表滚动与分页**。
- **图片阅读器缩放与翻页手势**。
- **图片加载失败态与重试**。
- **书源编辑的其余五个 Tab**。「搜索」「发现」「详情」「目录」「正文」只出现标签。
- **夜间模式切换**。

## 二、静态检查

以下是 2026-12-24 原型快照的历史记录。当前修改未执行静态检查。

- 环境：Python 3.12.10。在仓库根执行 `python docs/design/modu-ui-handoff/validate_flows.py`。
- 复跑结果（2026-12-24）：退出码 0，输出 `views=8 flows=11 transitions=60 cases=12 fixtures=3 anchors=437`。437 是脚本官方口径的锚点检查次数（含 storage 键锚点），全部在原型 HTML 中字面命中；[fixtures/](./fixtures/) 下 3 个样例文件存在且为合法 JSON。
- 负数场景：在临时副本注入 10 类损坏（缺锚点、重复 ID、错误引用、样例缺失、样例无效、原型缺失、绝对路径、未知状态键、重复 JSON 键、损坏 JSON），脚本全部拒绝。该场景集未随仓库保留，需要时在副本上重建。
- 结论只到静态一致：脚本不执行原型脚本、不打开浏览器。

## 三、浏览器实测

本节各轮及其覆盖矩阵均来自本次修订前的原型快照。

共同条件：各轮均在 Windows Chrome 上以 `file:` 打开本地文件，独立临时配置、不读写本机其他站点数据、强制离线（第一、二轮直接打开原型，第三轮打开 [index.html](./index.html)）。界面参考图（只用于对照，不作为断言依据）：[三端发现页](./reference/overview.png)、[手机阅读与退出](./reference/route.png)。

### 第一轮：直接打开原型（headless Chrome）

- 对象：[prototype/discovery.html](./prototype/discovery.html)，测试副本与仓库原稿字节一致（SHA-256 相同）。隔离配置的 headless Chrome 经调试协议设为离线后加载页面；本轮 Chrome 版本号未采集。
- 输入方式：点击由页面内 `element.click()` 触发，仅 2 次经调试协议发送 Escape 键；不经 [index.html](./index.html) 预览器外壳，也不是真实鼠标或触摸命中。
- 记录显示 46/46 项交互断言通过，以下为覆盖摘要。原始逐条断言未随包交付。
  - 默认状态与离线资源：初始进入发现页、书架 7 本、默认书源可见；12 张本地插图离线加载成功。
  - 发现与书单：多个书源折叠可独立展开；按书源名称、按分组筛选发现源；琅灯书房的题材选择改变书单；空结果与清除筛选生效；分页切换书目；从阅读器返回保留发现分页与滚动位置。
  - 详情与临时阅读：未入架详情显示来源、3 章目录与加入按钮；按所选章开读不改原「继续阅读」；试读中换源保留同一章与进度；3 章全部可读；退出先询问是否加入；选「暂不加入」恢复原详情且书架与继续阅读不变；加入后反复加入幂等；在架换源保留进度且不重复。
  - 加入与进度：退出时选加入后书架 7→8，来源为「纸间索引」，断言章节下标 1、进度 33%，「继续阅读」更新一次。
  - 搜索：搜「潮汐档案」合并为 1 本、3 个可选来源；限定仅搜索源 `source:paper` 仍命中；外部导入源不生成搜索候选，也不继承同名示例源的书目。
  - 书源开关与管理：参与搜书与开启发现互相独立——只关发现后该书源只从发现页消失，仍留在搜索书源里；关闭参与搜书的源仍可被发现；改分组改变全局搜索范围；导入内置示例源后直接进入该源的独立书单。
  - 导入与诊断：静态推断保留可用部分且不执行 `@js:` 片段（断言确认原始规则文本与 `searchUrl` 未写入本地存储）；同地址按时间戳识别更新并保留本地名称、不产生重复；同址替换示例源会告警并保持外部源、原本地书目清空（断言书目长度为 0）；TXT 导入去重且不可搜索与发现；损坏 JSON 显示行内错误。
  - 阅读器与界面：夜间纸色与字号 21 生效；点正文中央隐藏工具条、Escape 恢复；目录可选后章；临时书签仅在内存；Escape 关闭退出确认并回到试读；书架内查找不含未入架的《潮汐档案》，空结果切到全局搜书；全页 ID 唯一且按钮有可读名称；直接打开 `#reader` 恢复原继续阅读书籍（第 12 章）。
- 布局检查：12 个尺寸 × 7 个页面/状态 = 84 项，全部无水平溢出、无按钮/输入/下拉越出视口；脚本异常 0、外部请求 0。尺寸为 320×740、360×800、390×844、430×932、600×900、820×1180、1024×768、1180×820、1280×900、1440×900、1920×1080、844×390；页面/状态为 discover、shelf、search、sources、assistant、profile、discover-results（发现结果的嵌套态，无独立 hash）。

### 第二轮：直接打开原型的真实点击复核（Windows Chrome 159）

- 对象：直接打开 [prototype/discovery.html](./prototype/discovery.html)，不经预览器外壳；Windows Chrome 159，视口 1440×900、820×1180、390×844、844×390。对应参考图：[三端发现页](./reference/overview.png)、[手机阅读与退出](./reference/route.png)。
- 输入方式：真实鼠标/键盘点击，共 33 次真实点击（不是 `element.click()`）。
- 已核实的观察：
  - 搜「潮汐档案」命中 1 本、3 个可选来源；详情改选「星舟档案」后返回浏览正常。「当前来源」可列出本次未参与搜索的本地源（如本地源「旧渡藏书」，默认未开启搜书）。
  - 选第二章「堤岸上的刻痕」临时试读，退出时选「加入并返回」，随后到书架核对 7→8：来源「星舟档案」与 33% 进度保留，状态已保存。
  - 33% 的口径：从详情目录直接选《潮汐档案》第二章开头时，当前章索引 1 ÷ 3 章为 33%（第一轮脚本对同一状态断言 `progress===33`）；用「下一章」按钮或章节中途滚动得到的进度估算不同，不要把某个固定百分比当成所有场景的判据。
  - 手机横屏复测（同一截图作者，隔离 Chrome）：844×390 发现首屏可直接点《潮汐档案》标题进详情，简介需滚动；390×844 与 844×390 轻点正文中央可收起并恢复工具栏，工具栏显示时正常滚动也能同时看清章末与下一章；横屏实点「下一章」进入第三章「仍然亮着的窗」，末章「下一章」禁用。
  - 纯键盘复核（另一次独立无头 Chrome，直接以 `file:` 打开 [prototype/discovery.html](./prototype/discovery.html)，不经 iframe 外壳）：全程未用鼠标点击结果、未调用 `.click()`，按键序列为 Ctrl+K → 输入「潮汐档案」→ Enter 提交 → 逐次 Tab 聚焦搜索结果原生按钮 → Enter 打开「书籍详情」，1 轮通过。据此，此前 ZIP 验收中「Enter 未打开详情」属旧验收脚本的焦点/按键投递误差，不是页面键盘阻断；本轮未在 [index.html](./index.html) 的 iframe 外壳内复测键盘路径。

### 第三轮：预览器集成（Windows Chrome 159.0.8154.113）

- 对象：以 `file:` 打开 [index.html](./index.html)，由预览器外壳加载 [prototype/discovery.html](./prototype/discovery.html)；独立临时配置、强制离线。用真实鼠标/键盘事件与 Chrome 触控模拟走完预览器四条说明路线，不是实体机。脚本异常 0、HTTP(S) 请求 0、原型重载 0 次；index.html 为 UTF-8/LF，内联脚本语法有效，无个人绝对路径、无跨 iframe 读写或网络 API。
- 视口与缩放：桌面 1440×900、平板 820×1180、手机 390×844、手机横屏 844×390；五档缩放（适应画布、50%、75%、100%、125%）与四条说明切换均保留原型状态。
- 已核实的路线与检查：
  - 路线一：筛琅灯书房 → 海港与悬疑 →《潮汐档案》，详情来源为琅灯书房，可返回原书单。
  - 路线二：搜「潮汐档案」合并为 1 本、3 个可选来源，改选「星舟档案」；「当前来源」选项含 琅灯书房 / 星舟档案 / 纸间索引 / 旧渡藏书（旧渡藏书是未参与本次搜索的本地源）。详情与来源选择跨桌面、平板、手机及横竖屏保持。
  - 路线三：第二章临时试读，放弃后书架仍 7 本且临时书签清空；再次加架后书架 7→8，从书架续读保留第二章、书签与星舟来源。
  - 路线四（独立开关）：只关琅灯书房「开启发现」，主导航「发现」不再列出琅灯，再从顶栏进入全量搜书（不用源卡片快捷按钮），范围为全部参与源，3 个可选来源仍含琅灯（`lamp,star,paper`）；前后开关保持发现关、搜书开。输入用全选替换，查询为「潮汐档案」，结果 1 本。
  - 路线四（复用与示例）：之后才测源卡片「去搜书」单源复用，以及内置示例「南窗小集」导入并在「在此搜书」复用；导入取消返回不改变列表。该轮未走外部文件导入（见第四轮），不能把内置示例当作外部文件实测。
  - 小屏 390×844 触控：说明抽屉可打开/收起，Tab/Shift+Tab 焦点循环，Esc 关闭并恢复焦点；导航、筛源、分类、详情与横竖屏切换可用；五档缩放不重载。
  - 外壳：真实点击相对链接 [README.md](./README.md)、[flows.json](./flows.json)、[flutter-map.md](./flutter-map.md)、[prototype/discovery.html](./prototype/discovery.html) 均能打开独立页；设备单选支持方向键且只有一个原型 iframe；320×640、390×844、820×1180、844×390、1440×900 外壳无水平溢出，手机外壳控件高度不少于 44px。
- 说明已注明：先用导航与全量搜索核对开关，再体验源卡片快捷操作——「去搜书」会开启参与搜书，「去逛逛」会开启发现；已入架的书再次打开沿用保存的来源。

### 第四轮：外部 JSON 文件导入（headless Chrome 159）

- 对象：经原型页面的文件输入框选取 [fixtures/](./fixtures/) 三份真实样例（规则见 [fixtures/README.md](./fixtures/README.md)）；Windows Chrome 159.0.8154.113 无头浏览器、CDP `file:`、分离配置，166/166 项检查通过，HTTP(S) 请求 0、失败请求 0，外部文件只做静态诊断。覆盖取消不写入、同址更新保留与取消保留、混合批次 4 项与书名为空的域名回退、额外测试批次中任一地址非法则整批不写入。该轮是外部文件导入，不等同于预览器中「南窗小集」内置示例的本地演示。

### 历史复测：用例覆盖矩阵、断点与历史操作（2026-12-24）

本轮为四份只读复测报告的合并记录：复测 A（路线一、路线二：`flow-catalog-browse`、`flow-cross-source-search`，4 个视口 × 13 步）；复测 B（路线三、路线四：`flow-trial-read-discard`、`flow-trial-read-add`、`flow-independent-switches`、`flow-reuse-existing-source`，视口 1584×905）；复测 C（断点 599/600/1199/1200、容器 C=759/761、844×390 紧凑横屏、1440×900→900×1440 旋转、`history.back()`/`history.forward()` 与刷新）；复测 D（外部文件导入：1600×1000 重跑三份 [fixtures/](./fixtures/) 样例）。

- 共同条件：Windows Chrome 159 headless（`file:` 直接打开 [prototype/discovery.html](./prototype/discovery.html)，不用 [index.html](./index.html) 外壳；独立临时配置、强制离线；真实鼠标/键盘事件与 `insertText`，复测 A 的下拉用脚本赋值并派发 `change`；复测 A 的 Chrome 版本未采集，复测 C 未记录 Chrome 版本号）。复测 C 记测量环境：无头 Chrome 为经典（非叠加）滚动条，宽 15px，页面可滚动时内容盒宽 C 比视口宽少侧栏宽与 15px。
- 结果概览：复测 A 4 个视口各 13 步共 52 步检查全部通过，页面异常 0；复测 B 路线三 12 步 113 项 + 路线四 13 步 111 项 = 224/224 项检查通过，页面异常 0；复测 D S1a 19/20 通过（1 条信息）、S1b 15/15、S2 27/27、S3 23/24（1 条信息）、S4 11/11，失败 0、页面异常 0、HTTP(S) 请求 0。四份报告的自动脚本与原始记录同样未随目录交付。
- 覆盖状态口径：**已验证** = 该 CASE 的主要转移在本轮四份复测中实际点击并通过；**部分验证** = 本轮只覆盖部分转移或有明示未覆盖项；**未验证** = 本轮四份报告均未实测（仅第一轮覆盖摘要或完全无记录）。矩阵只写实际观测到的步骤与轮次，不推测。

| CASE | 覆盖状态 | 实测步骤与所属轮次或本轮复测 | 待补项 |
|---|---|---|---|
| CASE-CATALOG-BROWSE | 部分验证 | 第一轮覆盖摘要（折叠可独立展开、名称/分组筛选、题材改书单、空结果清除、分页、返回保留分页与滚动）；第三轮路线一（筛琅灯 → 海港与悬疑 →《潮汐档案》→ 返回原书单）；复测 A 四视口：筛「琅灯」→「1 / 4 个发现书源」（lamp 展开，选「海港与悬疑」4 本 3 行：潮汐档案/雾港来信/旧巷书店，分页「上一页 第 1 / 2 页 下一页」），详情来源 lamp、按钮「返回原书单」、note「示例来源共用同一份正文；切换保留当前章节与进度。」；返回后筛选「琅灯」、计数 1/4、展开与 entry 保留；仅 1000×560 可滚（目录滚到 catalogScroll=100，返回后恢复 100）。复测 B R4-5：筛「星」→ 1/3 →「清除筛选」→ 3/3。复测 C：C=759 与 C=761 的返回入口差异（见下表） | `t-list-filter` 的 facet（全部/未加入/已在书架）与 option（叙事/散文）切换、翻页与排序本轮未逐项点（仅第一轮摘要）；`t-list-filter-empty` 书单 0 结果空态未覆盖；`t-catalog-expand` 点击折叠/再展开未点（琅灯默认展开）；`group:*` 搜书范围未点 |
| CASE-CROSS-SOURCE-SEARCH | 已验证 | 第一轮覆盖摘要（合并 1 本、3 个可选来源、`source:paper` 仍命中、外部源不生成候选）；第二轮（1 本 3 来源，改选星舟）；第三轮路线二/四；复测 A 四视口：`#search-scope` 10 项；`source:lamp` → 1 本候选 lamp、note「1 个源参与搜书」；`all` → 1 本候选 `lamp,star,paper`、note「5 个源参与搜书」、「3 个可选书源」；详情 4 个来源选项；「返回搜书结果」保留 query/scope/结果。复测 B R3-1/R3-8、R4-6（all 候选 lamp,star,paper）、R4-12（6 个源参与，all 候选含 south）。复测 D S2/S3：外部源 `scope=source:<外部 id>`、note「N 个源参与搜书 · M 个外部源仅静态记录」、空态与「搜索全部参与源」重置 | `group:<分组>` 范围选项未点击验证（复测 B 明示）；搜索建议下拉过滤/键盘选择/Esc/遮罩未测；真实键盘 Ctrl/Cmd+K 等未测 |
| CASE-INDEPENDENT-SWITCHES | 已验证 | 第一轮覆盖摘要（两开关独立、关闭参与搜书仍可发现、改分组改变全局范围）；第三轮路线四；复测 B R4-0~R4-6：基线 7/7 书源；能力文案 琅灯「9 本本地原创 · 可离线阅读」、纸间索引「5 本本地原创 · 仅搜索」、慢页茶屋「4 本本地原创 · 仅发现」、流光试验室「2 本本地原创 · 动态发现入口暂不可用」；只关琅灯「开启发现」→ {searchEnabled:true, discoverEnabled:false}、toast「琅灯书房已关闭发现」、发现源 [pine,star,slow]、搜书源仍含 lamp；关「参与搜书」→ {false,false}、搜书源 [pine,star,paper,flow]、发现源不变；恢复后 {true,false}；R4-4 禁用项：纸间索引「开启发现」disabled、慢页茶屋「参与搜书」disabled、流光试验室「开启发现」disabled、旧渡藏书两开关 enabled 但未开；「去搜书」仅 searchCapable 源、「去逛逛」仅 discoverCapable 源；R4-5 lamp 关后发现回退 source=pine/entry=martial、「3 / 3 个发现书源」不含琅灯；R4-6 全量搜书候选仍 3 个含 lamp | 禁用开关只核 disabled/aria 属性，未实际点击确认无副作用；「去搜书」「去逛逛」未逐源遍历；真实键盘事件未测 |
| CASE-REUSE-EXISTING-SOURCE | 已验证 | 第一轮覆盖摘要（导入内置示例后进入该源独立书单）；第三轮路线四（源卡片「去搜书」、南窗小集导入并「在此搜书」、导入取消不改列表）；复测 B R4-7~R4-12：lamp 关搜书后「去搜书」→ 强制 searchEnabled=true、discoverEnabled 仍 false、`scope=source:lamp`、聚焦 `#book-search-input`、1 本候选 lamp、note「1 个源参与搜书」；松风文库关发现后「去逛逛」→ 强制 discoverEnabled=true、searchEnabled 不变、`discovery {source:pine, entry:martial, mode:results}`、结果「江湖行旅」2 行（松下问剑/灯下过客）、有「书源目录」按钮、发现计数仍 3/3；顶栏「导入书源」/「导入示例书源」确认后弹「南窗小集已导入」→ 8 源含 south（发现 4、搜书 6），「在此搜书」→ `scope=source:south`、1 本候选 south；再次导入 →「南窗小集已在书源中」含「去搜书」「去逛逛」；全量候选 `lamp,star,paper,south` | 发现页源内「在这个书源里搜书」（`t-reuse-search-from-discover`）未点；「南窗小集已导入」的「去逛逛」与「南窗小集已在书源中」两按钮的点击行为未点（只核存在与 data 属性）；其余源未逐源遍历 |
| CASE-TRIAL-READ-DISCARD | 已验证 | 第一轮覆盖摘要；第二轮（第二章试读与「加入并返回」）；第三轮路线三（放弃后书架 7、临时书签清空）；复测 B R3-0~R3-7：基线书架 7、《潮汐档案》id 8 未入架；详情 4 个来源、目录折叠 3 章（02 堤岸上的刻痕）；改选星舟后 toast「已换到星舟档案，章节与进度已保留」；直开第二章 → hash `#reader`、reading 态 view=search、inert、`trialSession {id:8, info{progress:33, chapter:1, scrollRatio:0, sourceId:star}}`、`#reader-add` 可见；章首未滚（scrollTop 0、scrollRatio 0、第 2 / 3 章、33%）；临时书签 `bookmarks=[1]` 不落盘；`#exit-reader` →「把这本书留在书架？」预览「潮汐档案 第二章 · 堤岸上的刻痕 已读 33%」三按钮（暂不加入返回/加入并返回/再读一会儿）；选「暂不加入，返回」→ 回 `#search`、重开详情来源仍 star、进度文案回「从第一章开始，或在目录中挑选章节。」、`trialSession=null`、书架 7、stored 无 8；「返回搜书结果」→ `#shelf` 7 张卡、无书签、stored 无 8 | `t-trial-resume`「再读一会儿」未点；阅读器内 `#reader-details` 与 `#reader-add` 未点（复测 B 明示） |
| CASE-TRIAL-READ-ADD | 已验证 | 第一轮覆盖摘要（退出选加入后 7→8、来源纸间索引、章节 1 进度 33%）；第二轮（加入并返回后 7→8、来源星舟、33%）；第三轮路线三；复测 B R3-8~R3-11：重开详情（来源回 lamp）再选星舟 → 直开第二章 33%；临时书签 `[1]`；`#exit-reader` →「加入并返回」→ toast「已放入书架，阅读进度一并保留」、shelf `[1..7,8]`、`bookState[8] {chapter:1, progress:33, sourceId:star, scrollRatio:0}`、`bookmarks[8]=[1]`、`lastBook=8`、详情转「已在书架」+「标为已读完」「继续阅读」+「读到：第二章 · 堤岸上的刻痕 33%」、stored 含 8；「返回搜书结果」→ `#shelf` 8 张卡含《潮汐档案》「已读 33%」、续读保留星舟第二章、在架退出不弹确认、`#reader-add` 隐藏 | `#reader-add`（在架阅读器内的加入按钮）未点；`t-trial-resume` 未点 |
| CASE-SOURCE-SWITCH-PRESERVE | 已验证 | 第一轮覆盖摘要（试读中换源保留同一章与进度、在架换源保留进度且不重复）；第二轮（详情「当前来源」4 项含未参与搜索的旧渡藏书、改选星舟）；第三轮路线二（来源选择跨四端保持）；复测 A：详情 `#detail-source` 4 项（琅灯书房/星舟档案/纸间索引/旧渡藏书），全量 note「本次找到 3 个来处。示例来源共用同一份正文；切换保留当前章节与进度。」（单源无「本次找到 N 个来处。」）；复测 B R3-2/R3-11：改选星舟后 `detailContext.sourceId=star`、toast、不改 `trialSession`、直开第二章仍 33%；入架后 `bookState[8].sourceId=star`；复测 C：阅读器内打开「书籍详情」改选「旧渡藏书」生效（`detailSource` 与 `bookState.sourceId` 变为 old） | 阅读中途（非章首、经 `#reader-details`）换源的进度保留未点；「在架换源不重复」仅第一轮摘要，本轮未单独复测 |
| CASE-DUPLICATE-ADD | 未验证 | 本轮四份复测均未覆盖（复测 A/B/C/D 无「重复加入」「在架换源不重复」步骤）；仅第一轮覆盖摘要含「加入后反复加入幂等」「在架换源保留进度且不重复」，原始逐条断言未随包交付 | 需单独复测：已在架书籍再次打开详情点「加入书架」/「继续阅读」与 `#reader-add` 的幂等（书架数不变）；在架换源后再次加入的进度与不重复 |
| CASE-IMPORT-UPDATE-SAME-URL | 已验证 | 第一轮覆盖摘要（同址按时间戳识别更新、保留本地名称、不产生重复；同址替换示例源告警）；第四轮 166/166（外部文件导入、取消不写入、同址更新保留与取消保留）；复测 D S1a/S1b/S4：01 → 预览「新增」「有搜索结构 · 1 个发现入口」、保存「新增 1 个书源」+「已保存静态识别结果。外部源尚未连接，不会在这份离线预览中产生书籍。」、state（group 随笔、url `https://liubai.invalid/`、local false、searchCapable/discoverCapable true、开关 {searchEnabled:true, discoverEnabled:false}、dynamicDiscover false、updatedAt 1700000000000、sections 编辑推荐/最新上架）；02 → 预览「可更新」默认勾选、`#preserve-import` 默认勾选、保存「替换 1 个书源」同 id、updatedAt 1735000000000、保留「随笔」与开关、1 张卡；再导 01 → 标签「已存在」默认不勾选、未勾选保存提示「请勾选至少一个需要保存的书源。」、勾选后替换 updatedAt 1700000000000；S1b 取消 `#preserve-import` 后仍替换 → 开关变 {searchEnabled:false, discoverEnabled:true}、分组「旧书」、1 张卡（去搜书/去逛逛）；S4 坏 JSON → 读取提示「文件已读取，确认后导入。」后报错「JSON 格式似乎不完整，请检查逗号与括号后重试。」、不预览不保存；修复文件与修正粘贴 → 预览并可保存（pasted：group 未分组、`https://pasted.example/`、local false、无搜索/发现能力、两开关 false、updatedAt 0、inventory []、sections []）；关闭对话框无持久化写入（7→7） | 同批重复 URL 只留首个（复测 D 未构造）；>2MB、读取失败「没有读到文件内容，请重新选择。」、>100 书源上限提示未构造；同址更新在预览中取消不保存；同址替换内置示例源的告警本轮未复测 |
| CASE-IMPORT-MIXED-STATIC | 已验证 | 第一轮覆盖摘要（静态推断保留可用部分、不执行 `@js:`、TXT 导入去重且不可搜索与发现）；第四轮 166/166（三份真实样例、混合批次 4 项、书名为空域名回退、任一地址非法整批不写入）；复测 D S2 27/27：03 预览 4 项（有搜索结构/未识别发现、仅发现结构/未识别搜索、两者皆无、书名为空域名回退）、保存「新增 4 个书源」、4 张外部卡（group 混合批次、无「示例」标签；仅搜索源只开「参与搜书」、仅发现源只开「开启发现」、无能力源两开关禁用且 actions 空、missing-name 仅有「去搜书」）；发现目录 5/5（含仅发现测试源），折叠行「混合批次 · 1 个入口」、入口「全部」；点入口 → 外部结果区 面包屑「发现 仅发现测试源 混合批次」、标题「全部」、「入口已记录，尚未连接书源」+ 说明 + 按钮「试用含本地书籍的示例源」、0 书；仅搜索测试源「去搜书」→ `scope=source:<外部 id>`、note「1 个源参与搜书 · 1 个外部源仅静态记录」、options 13 项不含仅发现/缺规则；空内容 →「请先选择文件，或粘贴书源内容。」；全批非法 →「第 1 个书源：书源地址需要以 http:// 或 https:// 开头。」；混合非法 →「第 2 个书源：…」且合法项不落盘（stateCount 不变）；带用户名密码 →「第 1 个书源：书源地址不能包含用户名或密码。」；非对象 →「第 1 个书源格式不正确。」；修正后预览「恢复测试源」`https://recovered-source.invalid/`；「重新选择」清空回「添加书源」 | 同批重复 URL；>100 上限；TXT 导入与 `@js:` 不执行本轮未复测（仅第一轮摘要） |
| CASE-NO-RESULT-RECOVERY | 部分验证 | 第一轮覆盖摘要（空结果与清除筛选生效、书架内查找空结果切全局搜书）；复测 D S2/S3（S3 23/23 + 1 条信息）：全量搜不存在书名 →「没有找到匹配的书」+「暂时没找到这本书，试试作者名、缩短书名，或换一个范围。 外部真实源尚未连接，不会生成模拟搜索结果。」+「搜索全部参与源」；切 `source:<外部 id>` 空态保留、note「1 个源参与搜书 · 1 个外部源仅静态记录」；按钮重置 all/page 1 重查；关全部 7 个「参与搜书」→「还没有参与搜书的源」+「去管理页开启“参与搜书”，或导入本地示例源。」+「导入示例书源」（打开示例源确认框，取消无写入）；仅发现测试源去逛逛 → 外部状态区 +「试用含本地书籍的示例源」；发现筛选无匹配「没有这个书源zzz」→「0 / 5 个发现书源」、列表「没有匹配的书源。试试更短的名称或其他分组。 清除筛选」→ 清除后 5/5、输入清空；关全部 5 个「开启发现」→「0 / 0 个发现书源」、「还没有可展示的发现书源。去管理页开启发现，或导入含本地书籍的示例源。 导入示例书源」、右侧「选择一个发现书源，再打开感兴趣的入口。」+「管理书源」；确认导入示例源 → 发现「1 / 1 个发现书源」南窗小集、书单 1 本《潮汐档案》 | `t-list-filter-empty`（书单 facet/option 0 结果「这一格，暂时留白」与 `data-action="clear-result-filter"`）未覆盖（复测 D 明示）；`t-discover-no-source` 中「在此搜书/去逛逛」跳转未点；书架内查找空结果切全局搜书本轮未复测 |
| CASE-VIEWPORT-SWITCH | 已验证 | 第一轮布局 84/84（12 尺寸 × 7 页面）；第二轮四视口；第三轮跨端与 5 档缩放；复测 C：断点 W=599/600/1199/1200 与容器 C=759/761（见下表）；C=759→761 不刷新自动切双栏且入口保持；C=761 点面包屑「发现」回 catalog、双栏仍并显；844×390 紧凑横屏（80px 图标侧栏、无底栏、发现单栏、书架 4 列、顶栏 64px、阅读顶栏 54px/底部条 58px）；1440×900→900×1440 旋转不刷新（侧栏 232→80、C 1193→820、书架 6→5 列、`#shelf` 保持）；后退、前进、刷新三操作（见下） | 旋转仅一组尺寸；W=841–855 的 `max-width:840px` 滚顶分支因 H=900 下 maxScroll=0 未能观察（复测 C 列为未覆盖）；多标签、真机叠加滚动条、触控手势、`index.html` 外壳下的历史与响应式未覆盖 |

#### 本轮断点、紧凑横屏与旋转实测（复测 C）

定义：W = `window.innerWidth`；C = `.workspace` 内容盒宽（扣除左右 padding 与边框）。

| 视口 W | 实测 C | 导航形态 | 书架列数 | 发现单/双栏与返回入口 |
|---|---|---|---|---|
| 599 | 584（catalog，无滚动条） | 底部导航（侧栏隐藏，底栏区留 103px 下边距） | 3 | 单栏；结果态 `.results-back` 显示「书源目录」，面包屑「发现」也在 |
| 600 | 505（结果态，含 15px 经典滚动条）/ 520（catalog 无滚动条） | 80px 图标侧栏（文字标签隐藏，项 52×52） | 3 | 单栏；「书源目录」按钮显示，面包屑也在 |
| 1199 | 1104 | 80px 图标侧栏 | 6 | 双栏 300+709；`.results-back` 为 `display:none`，只有面包屑「发现」可回目录 |
| 1200 | 953 | 232px 完整侧栏（项 183×48） | 6 | 双栏 245+592.8；`.results-back` 为 `display:none`，只有面包屑「发现」可回目录 |
| 容器 C=759（W=854） | 759 | 80px 图标侧栏 | 4 | 单栏；`.results-back` 显示「书源目录」，面包屑「发现」也可见 |
| 容器 C=761（W=856） | 761 | 80px 图标侧栏 | 4 | 双栏 245+432；`.results-back` 为 `display:none`，只有面包屑「发现」可回目录 |

- 容器 760 阈值：C=759 单栏（`sources` 隐藏、`.results-back`「书源目录」为 `display:flex`、面包屑「发现」可见、书架 4 列）；C=761 双栏 `245px 432px`（两栏可见、`.results-back` 为 `display:none`、面包屑可见、书架 4 列）。不刷新把容器从 759 增宽到 761 自动切换为双栏且 discovery 状态保持（`source=lamp, entry=harbor, facet=all, option=all, page=1`）；在 761 点面包屑「发现」后 `mode=catalog`，双栏仍并显（`sources` 与 `results` 都可见）。
- 断点定位为 599→584、600→505/520、1199→1104、1200→953。导航按视口切换，`W<600` 为底部导航，600–1199 为图标侧栏，`W≥1200` 为完整侧栏。[原型断点](./visual-spec.md#4-原型断点与实现建议)
- 紧凑横屏 844×390（W≥600 且 H≤560）：发现/书架/阅读三态均为 80px 图标侧栏（项 48×44、上方留白 16px）、无底部导航；发现单栏；书架 4 列；Appbar 64px（标题 25px、副标题隐藏）；`.pageWrap` 左右 30px、宽 749；阅读器顶栏 54px、正文上内边距 82px、下 160px、底部工具条高 58px（bottom 9px、圆角 12px）；阅读态 `state.view=shelf`、hash `#reader`、章标签「第 12 / 32 章」、标题「灯塔来客」、进度 36%。[视觉交接](./visual-spec.md)
- 旋转 1440×900 → 900×1440（只改视口宽高、不刷新页面）：旋转前 C=1193、232px 完整侧栏、Appbar 121px、书架 6 列、shell `232px 1193px`、视图 shelf、hash `#shelf`；旋转后 C=820、80px 图标侧栏、Appbar 112px、书架 5 列、shell `80px 820px`、视图与 hash 保持（`preservedView=true`）。

#### 浏览器后退、前进、刷新（复测 C）

基线（1440×900，hash `#reader`，书架内书籍 book 1《雾港来信》，hash 与视图并存：currentView=shelf、readerHidden=false）：章节 11（「第 12 / 32 章」·「灯塔来客」）、进度 36%、`scrollRatio 0.4198`（`readerScrollTop 563`）、来源 old、书架 7、筛选「在读」（3 本）、发现 `results/lamp/harbor/new`、阅读器内 `main-dialog` 打开（标题「书籍详情」，`detailContextSourceId=old`）。

- **后退**（`history.back()`）：hash `#reader` → `#shelf`；阅读器隐藏（`readerHidden` false→true）；详情对话框关闭（`dialogsOpen` `["main-dialog"]`→`[]`）；阅读器滚动位置归零（`readerScrollTop` 563→0、`scrollRatio` 0.4198→0）；**保留**：章节 11、进度 36%、`bookState`（chapter 11、progress 36、scrollRatio 0.4198、sourceId old）、书架 7、筛选「在读」、发现 facet=new / mode=results / entry=harbor、`detailContextSourceId` old。未弹出退出确认（在架书籍直接退出，见下方文档待修正项）。
- **前进**（`history.forward()`）：hash `#shelf` → `#reader`；阅读器重新显示；滚动按 `scrollRatio` 恢复（`readerScrollTop` 0→563、0.4198）；**保留**：章节 11、进度 36%、来源 old、书架 7、筛选「在读」、发现 results/new/harbor；**不恢复**：阅读器内详情对话框（`dialogsOpen` 仍 `[]`）。
- **刷新**（在前进后的 `#reader` 状态重载页面）：hash 保持 `#reader`、阅读器仍显示；**保留**：章节 11（「第 12 / 32 章」·「灯塔来客」）、进度 36%、`scrollRatio 0.4198`（`readerScrollTop 563`）、来源 old、书架 7、筛选「在读」、发现 source=lamp / entry=harbor；**丢失**：`currentView`「shelf」→「discover」（与 hash `#reader` 并存）、`discovery.facet` new→all、`discovery.mode` results→catalog、阅读器内详情对话框（`detailSource` old→空、`dialogsOpen` 空）。
- `t-viewport-hash-route` 记录 `popstate`/`hashchange` → `routeHash()`。复测 C 的刷新观测见上条。[交互流程](./flows.json)

## 四、墨读历史验证边界与本次修订

- 墨读原型在真机、手机系统浏览器、macOS/Linux 浏览器及其他 Chrome 版本上的表现仍待验证。第一、四轮为 headless Chrome（第一轮版本未采集，第四轮为 159.0.8154.113），第二、三轮分别使用 Windows Chrome 159。
- 未验证 Flutter 应用：原型是设计依据，Flutter 当前只支持导入后选择单个书源搜书与加架阅读，独立发现页、跨源聚合搜索与换源仍待开发（见 [README.md](./README.md)、[flutter-map.md](./flutter-map.md)）。
- 输入均为脚本或模拟：第一轮点击为页面内 `element.click()`，第二、三轮与本轮复测为真实鼠标/键盘事件（第三轮另用 Chrome 触控模拟；复测 C 未记录 Chrome 版本），均不是实体机操作。此前未记录各断点的导航形态与返回入口差异，也未验证浏览器前进/后退/刷新；本轮复测 C 已补记断点 W=599/600/1199/1200 与容器 C=759/761 的导航形态、书架列数与返回入口差异，以及 `history.back()`、`history.forward()` 与刷新后的状态保留/丢失（见上节）。仍未验证多标签、真实设备触控手势、真实字体渲染，以及真机叠加滚动条下的内容盒宽（复测 C 为无头经典滚动条 15px）。
- 第三轮的外壳键盘检查只到小屏说明抽屉的 Tab/Shift+Tab 焦点循环与 Esc 关闭并恢复焦点，属局部验证，不等于全产品无障碍验收；第二轮的纯键盘复核只覆盖直接打开原型时从搜索提交到打开详情的一条路径，未在 iframe 外壳内复测，也未做屏幕阅读器、整页对比度与完整键盘操作审查，布局检查只针对脚本选取的控件与页面横向溢出。
- 第三轮覆盖四条说明路线与上文列出的检查，不代表 12 个用例全部实测；未逐条走完 60 个转移，[flows.json](./flows.json) 中的 `recovery`、`stateWrite` 只作文档说明。AI 助手与「我的」页的交互不在任何一轮断言内。
- 独立接手复核（开发建议，不是执行 Flutter 验收）：一次未接触本对话的另一 AI 仅从根 [README.md](../../../README.md) 与本交接稿查到首个待开发任务是「复用已有书源」（`flow-reuse-existing-source` / `CASE-REUSE-EXISTING-SOURCE`，见 [flows.json](./flows.json) 与 [flutter-map.md](./flutter-map.md) 第四节），核对了 [apps/reader](../../../apps/reader) 的入口与测试，并额外指出一个风险：若弹窗重开时直接进入搜索阶段，未经导入也可能显示「书源已导入。」（[add_source_dialog.dart](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart) 第 840 行的回退文案）。该条未执行 Flutter 测试或运行，也未改动生产代码。
- 示例书共用同一份本地原创正文；多来源时原型文案为「示例来源共用同一份正文；切换保留当前章节与进度。」。这只说明原型演示方式，不代表多源真实正文一致性。
- 四轮与本轮复测的自动脚本与原始记录未随目录交付（本目录只保留参考图）；复测需按下列方式重跑，不要引用不存在的记录文件。

本次已将发现返回入口、详情来源选项及 `W=600` 的两种内容盒宽写入对应交接稿。原型分类入口三列、单栏切换及选分类后滚顶共用容器内容盒宽 `C≤760` 的判断，替换了原先滚顶使用的视口 `W≤840`。三条路线的离线原型和新锚点均待复测。[原型](./prototype/discovery.html) · [交互流程](./flows.json) · [视觉交接](./visual-spec.md#4-原型断点与实现建议)

**历史复测记录的其余待修正项**

| 涉及文件与标识 | 当时文档表述 | 历史实测 | 建议处理 |
|---|---|---|---|
| `flows.json` 的 `t-viewport-hash-route`（退出确认） | 「从阅读器后退触发临时阅读退出确认」「点击 `#exit-reader` 或 hash 回退进入退出确认」 | 在架书籍（来源 old）`history.back()` 直接隐藏阅读器，不弹确认（`dialogsOpen` 为空）；仅临时阅读（`!inShelf(currentBook)`）才弹（复测 C） | 注明仅「临时阅读」触发；在架退出是否有意不确认建议产品确认 |
| `flows.json` 的 `t-viewport-hash-route`（刷新） | 刷新后恢复 hash 与持久化状态 | 刷新后 hash `#reader` 与阅读器保留，持久化状态（章节、进度、scrollRatio、来源、书架、筛选）保留；但 `currentView` 变 `discover`（与 hash 并存）、`discovery.facet` new→all、`mode` results→catalog、阅读器内详情对话框不重开（复测 C） | 明确区分持久化状态与瞬态 UI，并注明刷新后 `currentView` 为 discover |
| `flows.json` 与原型的 `#reader-details` | 未写遮挡与重开语义 | 阅读器内 `#reader-details` 打开的详情为叠加对话框；后退时详情关闭，前进与刷新不重开（复测 C） | 在 flows 注明该对话框为瞬态、不随历史重开 |
| `flows.json` 的 `t-import-parse-single` | `bookSourceUrl` 写 `https://liubai.invalid`（无尾斜杠） | 预览与保存后均为 `https://liubai.invalid/`（`new URL().href` 规范化；fixtures/README.md 第 47 行写带尾斜杠与实测一致）（复测 D） | 更新 flows 中的地址写法 |
| `flows.json` 的 `t-switch-reflect-discover` 与 README 的路线四 | 「必要时先返回目录……点『清除筛选』」 | 关 lamp 后发现回退 `source=pine, entry=martial`，但 `discovery.expanded` 仍只含已关闭的 lamp，三源全折叠且无筛选时清除按钮为 `hidden`（按字面点不到；先输入「星」筛出 1/3 后可点）；清除后 3/3，但 `source` 仍为 star、`expanded` 仍仅 lamp（复测 B） | 建议补充默认展开与清除后的状态说明（可操作性/默认展开体验记录，不违反 flows 字面断言） |
| 原型 `discovery.html` 的 `event.target.matches` | — | 路线四导入相关操作时曾记录页面异常 1 次「Uncaught TypeError: event.target.matches is not a function」，未中止 R4-12；复测 B 最新一次运行 pageErrors 为 0，未复现 | 记录为观察项，需要时在原型侧排查 |

## 五、复测方式

全新状态（依据 [README.md](./README.md)）：新开无痕或隐私窗口，或在开发者工具里只删除该页 `modu-discovery-offline-v1` 一项本地存储，不要清空其他站点或应用数据。手动走查按 README 四条路线。

静态检查：

```
python docs/design/modu-ui-handoff/validate_flows.py
```

退出码 0 表示当前文件通过静态检查，输出计数随流程、用例及锚点更新。437 次锚点检查是第二节的历史记录。脚本接受另一份 `flows.json` 的路径，可在临时副本构造损坏场景。

浏览器复测：

- 集成复核：双击 [index.html](./index.html)，在预览器内依次选桌面 1440×900、平板 820×1180、手机 390×844、手机横屏 844×390，并试五档缩放与四条说明切换，核对原型状态保留、页面不重载；或直接打开 [prototype/discovery.html](./prototype/discovery.html)。
- 走查顺序：先在「书源」只关琅灯书房「开启发现」，从主导航「发现」确认其不再列出，再从顶栏「搜书」用全部参与源全量搜「潮汐档案」，核对 3 个来源仍含琅灯。输入前先全选替换，避免重复成「潮汐档案潮汐档案」得到空结果；核对开关后再试源卡片「去搜书」（会开启参与搜书）与内置示例「南窗小集」导入复用；[fixtures/](./fixtures/) 三份外部文件需另用文件输入框走导入预览，不能用内置示例代替。
- 最低核对点（不是全部用例）：书架 7 本、发现默认 4 个发现源且琅灯书房展开并选中「海港与悬疑」；搜「潮汐档案」为 1 本「3 个可选书源」，详情「当前来源」4 项（含未参与本次搜索的旧渡藏书）并显示「本次找到 3 个来处。」；切到星舟档案后二次试读第二章，放弃时书架仍 7 本，加入后书架 7→8，从书架续读保留第二章、星舟档案与 33% 进度（按目录选章时当前章索引 1÷3 口径）；只关发现开关后该书源只从发现页消失；导入损坏 JSON 显示行内错误且不破坏原状态。
- 外壳检查：真实点击相对链接（README、flows.json、flutter-map.md、原型）可打开独立页；小屏说明抽屉可开关、Tab 焦点循环、Esc 关闭恢复焦点；320px 起各视口外壳无水平溢出。这项键盘检查不等于全产品无障碍验收。
- 若要复用自动脚本：必须在独立临时配置、离线、`file://` 条件下运行并逐项核对断言结果；DOM 点击结果不能代替真实鼠标与键盘输入，触控需用触控模拟或真机。

## 六、记录

- 2026-12-25：走查能力识别 / 动态发现 / 助手回归（headless Chrome + CDP 脚本，7 项全部脚本通过，未改动原型源码）；复跑 `validate_flows.py` 退出码 0（`fixtures=4 anchors=76 失败=0`）。详见「九、2026-12-25 走查记录」。
- 本次交接稿修订补记 Legado 真机录屏的三条路线、发现分类配置与实测的差异、加载耗时单次观测及待验证项目。修订后的原型和文档待复测。[Legado 真机录屏实测](#legado-真机录屏实测)
- 2026-12-24：补充直接打开原型的纯键盘复核（独立无头 Chrome，Ctrl+K → 输入「潮汐档案」→ Enter 提交 → Tab 聚焦搜索结果按钮 → Enter 打开「书籍详情」，1 轮通过，未用鼠标点击结果、未调用 `.click()`）；澄清此前 ZIP 验收中「Enter 未打开详情」为旧验收脚本焦点/按键投递误差，不是页面键盘阻断。
- 2026-12-24：首次写入。依据第一轮 headless 浏览器（46 项交互断言、84 项布局检查）、第二轮直接打开原型的真实点击复核（Windows Chrome 159，四视口，33 次点击）、第三轮预览器集成验收（Windows Chrome 159.0.8154.113，四条说明路线、四视口、五档缩放、触控模拟与外壳链接/焦点/布局检查；错误 0、HTTP(S) 0、重载 0）、第四轮外部 JSON 文件导入（headless Chrome 159，3 份样例，166/166 项通过，HTTP(S) 0）、Python 3.12.10 静态检查（8 视图、11 流程、60 转移、12 用例、3 样例、437 次锚点检查）。
- 2026-12-24：合并四份复测报告（路线一/二、路线三/四、断点与历史操作、外部文件导入）：新增 12 个 CASE 覆盖矩阵（已验证 9、部分验证 2、未验证 1）、本轮断点/紧凑横屏/旋转实测与浏览器后退、前进、刷新三次操作的结果；补充「文档待修正项」（只记录，不改文档）；第一轮描述改为「记录显示 46/46 项交互断言通过，以下为覆盖摘要。原始逐条断言未随包交付。」（保留 46/46 与布局 84/84 的历史口径）。

## 七、本轮静态改造实测矩阵

本轮为原型改造与文档同步：脚本拆分（11 个 JS）、事件委托收敛，以及**新增功能与交互重构**——滚动追加（`IntersectionObserver` + `#discover-load-more` 键盘入路）、分类入口一行 3 个与分类结果改单列横向条目、搜索结果合并去重（`mergeSearchResults`）与空态/来源数文案变更、详情「移出书架」入口与详情空字段不再隐藏及目录内联加载、书源编辑器重构为六 Tab 静态结构（含 `aria-controls` / `aria-labelledby` / `role=tab*`）、文本阅读器接入三态（状态容器改为 `#prose`）、图片工具栏重构为六组（顶栏/元信息/亮度/缩放/导航/底栏 Dock）并新增边界禁用与三态、Agent 接入六态状态机与三服务独立状态、流式输出/停止/同轮重试（重试不再重复追加用户气泡）、删除 `sourceEditorTab` / `saveSource` 两个死委托分支、区域状态七接口与 `syncLocks()` 加 `#source-editor` 判定、`responsive.css` 新增 99 行断点适配。未跑浏览器。

| 检查项 | 结果 | 说明 |
| --- | --- | --- |
| `python validate_flows.py` | 通过，exit 0 | 输出 `views=8 flows=11 transitions=60 cases=12 fixtures=3 anchors=457`。脚本口径是把 `flows.json` 的 `anchors` / `anchor` 与 `discovery.html` + `css/*.css` + `js/*.js` 的合并文本做**子串字面匹配**，只证明结构与锚点一致，**不是 UI / 交互验收**。 |
| `node --check`（11 个 JS） | 全部通过 | 逐一检查退出码 0：`01-data.js`、`02-nav.js`、`03-discover.js`、`04-search.js`、`05-detail.js`、`06-sources.js`、`07-reader-text.js`、`08-reader-image.js`、`09-theme-connect.js`、`10-assistant.js`、`11-app.js`。只检查语法，不执行脚本、不验证行为。 |
| 浏览器 | 未运行 | 原型 CSP `connect-src 'none'`，无网络。**本轮改动涉及交互行为**（滚动追加与 `#discover-load-more`、分类结果单列横向条目、搜索合并去重与空态文案、详情「移出书架」与目录内联加载、书源编辑器六 Tab 与 `role=tab*`、图片工具栏六组重构与边界禁用、Agent 六态状态机、流式输出/停止/同轮重试、区域状态七接口等）。**「三、浏览器实测」一节的四轮实测与 12 个 CASE 覆盖矩阵是改造前（2026-12-24）的记录，对本轮改造后的代码不再成立，需重跑才算数。** |

本轮已改动文件（按文件修改时间核对，共 25 个；`docs/design/modu-ui-handoff/` 在 git 中为未跟踪目录，`git status` 只输出 `?? docs/design/modu-ui-handoff/`，没有逐文件基线，故只能按修改时间给出）：

- 原型 HTML（1）：`prototype/discovery.html`
- 原型 CSS（7）：`prototype/css/tokens-base.css`、`search-detail.css`、`assistant-connect.css`、`reader.css`、`sources.css`、`shelf-discover.css`、`responsive.css`
- 原型 JS（11）：`prototype/js/01-data.js`、`02-nav.js`、`03-discover.js`、`04-search.js`、`05-detail.js`、`06-sources.js`、`07-reader-text.js`、`08-reader-image.js`、`09-theme-connect.js`、`10-assistant.js`、`11-app.js`
- 文档（6）：`flows.json`、`visual-spec.md`、`sample-data.md`、`verification.md`、`flutter-map.md`、`fixtures/README.md`

本次文档同步（最后一批）改动 4 个文件：`flows.json`、`sample-data.md`、`visual-spec.md`、`verification.md`。

## 八、本轮待验证项 / 已知限制

1. Agent 六态无 UI 入口 —— 状态机就位，但界面只停在 `idle`，配色切换需后续接演示触发器。
2. 文本阅读器无可见加载帧 —— 本地同步渲染，加载环静默跳过。
3. 图片工具栏边界禁用无视觉 —— `disabled` 已设但 CSS 无专门样式。
4. 图片空态需构造数据触发 —— 样例三卷均非空。
5. 遮罩点击关闭未做 —— 仅 dialog 的 close 按钮与 Esc 生效。
6. 发现页分类 `city` 在可见源里无对应 entry，实际渲染 5 个（`discoverCategories` 定义 6 项）。
7. `C≤760` 契约不一致 —— 单双栏按容器宽 760 切换，滚顶分支用 `matchMedia('(max-width:840px)')` 按视口宽，两者未统一。
8. `04-search.js` 双来源文案 —— 空结果标题「没有找到匹配的书」、来源数「N 个来源」，文档已同步但需走查确认。

## 九、2026-12-25 走查记录：能力识别 / 动态发现 / 助手回归

- 方式：headless Chrome（`C:/Program Files/Google/Chrome/Application/chrome.exe`，`--headless=new --remote-debugging-port=0`，全新临时 profile，离线 `file://` 打开 `prototype/discovery.html`，桌面视口 1440×900；`focusAssistantPane` 段用 CDP `Emulation.setDeviceMetricsOverride` 切到 390×844 手机视口并启用 `Emulation.setFocusEmulationEnabled`）。通过 CDP `Runtime.evaluate` 调用页面函数、读取 DOM 状态，并以 `element.click()` 触发事件委托。脚本与结果在临时目录（`C:\Users\14023\AppData\Local\Temp\opencode\walkthrough-1225\run.mjs`、`results.json`），未入库；本轮未改动原型源码，未新增仓库脚本。
- 局限：合成 `.click()` 与 `focus()` 不等同真实鼠标 / 键盘 / 触控输入；headless 未做像素与视觉核对；桌面 Chrome 人工点击与移动真机触控仍为「待人工浏览器走查」。首轮脚本出现的 3 处失败均定位为脚本自身问题（reload 后注入变量丢失、恢复只读初值导致重试被拦、前序重试流定时器弹出的模态 `#main-dialog` 阻挡焦点），修正后重跑，非原型缺陷。

| 检查项 | 结果 | 证据 |
| --- | --- | --- |
| 1. 原附件首次导入 | 通过（headless 脚本） | `shareBookSource.json` 经 `parseSources` 得「绅士漫画（动态域名版）」/ `https://www.wn10.shop/`，`searchCapable`/`discoverCapable`/`searchEnabled`/`discoverEnabled` 均为 true，`sections=9`、`exploreEntries=26`、`dynamicDiscover=true`；书源卡片两开关 `disabled=false`、`aria-checked=true`，无「未配置搜索」「未配置发现」，显示「分类」按钮而非「浏览」按钮。代码：`prototype/js/01-data.js:281-297`、`06-sources.js:56`。 |
| 2. 旧记录迁移 | 通过（headless 脚本） | 旧记录 `discoverCapable:false` + url `https://www.wn10.shop/` + `exploreUrl:'<js>return [];</js>'` 调 `migrateSourceCapabilities()`（`11-app.js:155`）后 `discoverCapable=true`；`discoverEnabled:true` 保持 true、`discoverEnabled:false` 保持 false；`local:true` 且 `offlineSample:false` 的模板源保持 `discoverCapable=false`；`searchCapable` 保持 false（该 url 无搜索规则）。 |
| 3. 夹具命中与数据 | 通过（headless 脚本） | `dynamicExploreFixture` 命中 `fixtures/05-dynamic-explore.json`（`sameSource:true`，35 条 `exploreItems`）；`sourceDiscoverCategories` → 9 section（🆕 更新 / 🔥 排行 / 🈶 汉化 / 🇯🇵 日语 / 🇬🇧 英语 / 🇰🇷 韩漫 / 🎨 图集 / 🏷 标签 / 🛠 维护）、26 entry（25 link + 1 button）；`discoverCategoryBooks`：`entry-1` p1=6、p2=4、p3=unrecorded，`entry-2`/`entry-22` p1=6，`entry-11`/`entry-16`/`entry-20` p1=empty(0)，`entry-7` unrecorded；`discoverEntryAction(entry-34)` → `{ok:true,kind:'clear-image-host'}`（title「清图片线路缓存」）。代码：`01-data.js:794/804/835/851`。 |
| 4. 无夹具的动态源 | 通过（headless 脚本；视觉呈现待人工） | 自造 `exploreUrl:'<js>return [];</js>'`、`discoverCapable:true` 的源，`sourceDiscoverCategories` 返回 `[]`；发现页卡片与结果区均显示「已声明 0 组分类（离线演示）」（`03-discover.js:102`），`#view-discover` 可见，无 pageError / consoleError。文案与布局的视觉呈现待人工浏览器走查。 |
| 5. 回归 | 通过（headless 脚本） | 全新状态（`localStorage.clear()` + reload）：`discoverSources()` = lamp / pine / star / slow；模板源 lamp / pine / star 搜索与发现能力均 true；slow `searchCapable=false`、`searchEnabled=false`、`discoverCapable=true`；local 且 `offlineSample:false` 的模板源能力均为 false。`CASE-CATALOG-BROWSE`：lamp 默认展开 → 点 `[data-expand=lamp]` 折叠 → 再点展开 → 点 `harbor` 入口 → 模式 results、标题「海港与悬疑」、3 行（潮汐档案 / 雾港来信 / 旧巷书店）、摘要「4 本 · 琅灯书房原创书籍 · 离线可读」；「已在书架」筛选 = [雾港来信, 旧巷书店]、「未加入书架」= [潮汐档案, 雨停在岛上]；点 `.discovery-book-main` 打开 `#main-dialog`「书籍详情」（含「返回原书单」）；点 `[data-action="discover-catalog"]` 回 catalog，lamp 仍展开。`fixtures/04-tuku-comic.json`：「图库漫画」`offlineSample=true`，四项能力/开关均 true，2 section / 130 entry；`openSourceCategories` 进 catalog；`chooseEntry(entry-1)` → results「热血-港台」、`.comic-picker` 存在、3 本（热血短篇 一 / 二 / 三）、分页「第 1 / 2 页」、`categoryKey=region1-tag1-status1`。搜书开关：lamp `[data-source-search=lamp]` 点击 true→false（`aria-checked=false`），再点恢复 true；slow 开关 `disabled=true`，点击后 `searchEnabled` 仍 false；`openSearch('source:lamp')` 后 `#view-search` 可见。 |
| 6. 助手回归（A8/A9） | 通过（headless 脚本；触控/真机待人工） | `assistantTurnAwaitingKind`（`10-assistant.js:730`）：approval→approval、question→question、空→draft、已批准 approval→draft、question+approval→approval（approval 优先）。`assistantConnectionReadonly`（`:792`）与 `blockAssistantIfReadonly`（`:805`）：只读时 `sendMessage` 不新建会话、toast「当前会话只读，连接后才能发送消息」，重试被拦 toast「当前会话只读，连接后才能重试」；非只读返回 false。`retryAssistantStream`（`:1166`）：尾部 system / agent 消息被移除、保留 user、状态回到 thinking 并重新开始流（items = `message:user`，count 1）。`focusAssistantPane`（`11-app.js:123`，390×844 手机视口、接入模式 external 且已连接、无模态对话框）：pane=chat 时焦点落 `#chat-input`；pane=list 时焦点落活动会话的 `[data-assistant-open]`（「走查会话」）；点 `[data-assistant-open]` 后 pane=chat 且焦点在 `#chat-input`；点 `[data-assistant-back]` 后 pane=list 且焦点回到 `[data-assistant-open]`。`node --check` 8 个文件（01-data、03-discover、06-sources、09-theme-connect、10-assistant、10b-assistant-drafts、10c-assistant-embedded、11-app）全部退出码 0。 |
| 7. 无外部请求 | 通过（headless 脚本） | 全程 CDP `Network.requestWillBeSent` 共 94 条，`nonLocal=[]`（全部 `file://` 资源，无 http / https / ws）；`pageErrors=[]`、`consoleErrors=[]`；本轮未新增 fetch / XHR / WebSocket，CSP 仍 `connect-src 'none'`。 |

命令输出摘要：

- `python docs/design/modu-ui-handoff/validate_flows.py` → 退出码 0：`views=8 flows=11 transitions=60 cases=12 fixtures=4 anchors=76 真实DOM通过=76 失败=0 | 源码定位=355（含改写=4）通过=355 失败=0 | 动态待浏览器验证=70 | 已删除记录=14 | 合计=515`（本轮无源码改动，复跑确认 0 失败）。
- `node --check`（8 个改过的 JS）→ 退出码 0。

待人工浏览器走查：第 4 项「已声明 0 组分类（离线演示）」的视觉呈现与布局；第 6 项 `focusAssistantPane` 的真实触控 / 键盘焦点流与移动端观感；动态发现页在真实鼠标点击下的交互（脚本使用合成 `.click()`）。

## 十、2027-01-01 三份新稿落地与验证状态

本轮落地 [视觉规范](./visual-spec.md) §16.4 的三份新设计稿（[sidebar-overlay](./sidebar-overlay/README.md)、[comic-image-rotate](./comic-image-rotate/README.md)、[settings-module](./settings-module/README.md)），状态由「提案 · 待用户确认」改为「已落地 · 参数待确认」：稿中取值已在 Web 原型与 Flutter 两侧实现，未确认的取值仍保留在 [视觉规范](./visual-spec.md) §15（U-17～U-32），不得写成「已实测」。

| 设计稿 | 实现范围（实现锚点见 [视觉规范](./visual-spec.md) 文首表与 §16.4） | 定向测试（本轮通过，快照） | 未验证项 |
| --- | --- | --- | --- |
| 悬浮导航抽屉（手机 / 平板零占位改版） | Web 原型 `responsive.css`、`02-nav.js`（0 占位抽屉、中间横滑、无边缘把手、`inert`、Esc）；Flutter `sidebar_navigation.dart`（`ModuSidebarFrame` 零占位抽屉，取代原 72px / 80px 图标栏） | `sidebar_overlay_test.dart` 12 条、`reader_shell_responsive_test.dart` 7 条、`modu_responsive_test.dart` 9 条 | 真机触控与系统手势冲突、读屏未验证；抽屉宽度 `min(64vw, 240px)` 与移除边缘把手已确认（U-17、U-18），圆角、阈值与采样、遮罩参数待确认（U-19～U-21） |
| 漫画图片旋转 | 仅 Flutter 图片阅读模式：`image_rotation_state.dart`、`image_rotation_controls.dart`、`image_reader_page.dart`（`RotatedBox` 与宽高互换）、`reader_settings.dart`（`imageQuarterTurns` 0…3）；Web 原型不新增旋转工具 | `image_reader_page_test.dart` 23 条、`image_rotation_controls_test.dart` 12 条、`image_rotation_state_test.dart` 31 条 | 双指旋转未实现（U-23）、真机与读屏未验证；旋转作用域、切章保留与 200 ms 过渡参数待确认（U-22、U-24） |
| 统一设置模块（六组设置页、Agent 安装状态机、应用更新与运行时更新分列） | Flutter `settings_page.dart`、`settings_route.dart`、`settings_preferences_section.dart`、`settings_data_about_section.dart`、`settings_app_update_section.dart`；Web `discovery.html`、`09a-settings-tasks.js`、`09b-settings.js` | `settings_page_test.dart` 11 条、`settings_route_test.dart` 6 条、`settings_preferences_test.dart` 10 条、`settings_data_about_test.dart` 13 条；回归 `agent_integration_controller_test.dart` 64 条、`agent_integration_panel_test.dart` 与 `agent_integration_panel_runtime_test.dart` 等 43 条、`reader_controls_flow_test.dart` 5 条，另有 n1 37 条、n2 46 条回归 | 真实下载与安装未验证（U-29、U-30、U-32 部分落地）；U-25、U-26 的第五项命名与设置入口形态待确认；真机与读屏未验证 |

本轮命令结果（快照，最终以全量验收记录为准）：

- `apps/reader` 下 `flutter analyze --no-pub` 零 issue（待 verify-final 复核）。
- `python3 docs/design/modu-ui-handoff/validate_flows.py` 退出码 0：124 项真实 DOM 锚点与 444 项源码定位锚点全部通过、失败 0。该脚本只证明结构与锚点一致，不判 UI 或交互验收。
- 第五节「复测方式」中的静态检查命令与历史锚点计数（437、76/76）为旧轮记录，本轮数字以上述为准。
- 三份新稿的视觉与交互仍属「已落地 · 参数待确认」，四条录屏路线人工走查与正式平台 `main()` UI 运行尚未执行。
