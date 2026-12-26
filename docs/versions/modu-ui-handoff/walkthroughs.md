# modu-ui-handoff：人工走查记录（开发中，待回填）

> 状态（2026-12-26 全量验证）：本文件记录四条走查路线的操作、前提、预期、证据范围与未核项。四条路线的人工走查均未执行，实际结果与人工环境待最终回填，本文不构成任何路线的验收通过。自动化验证结果以 [版本 README](README.md#阶段成果) 的「阶段成果」为单一来源，本文不重复数字。临时渲染与早期阶段记录仅作过程追溯，旧三行图文页头图不是当前版式，非真机非人工；服务/控制器层正式装配的临时补测见 §4，正式平台 `main()` UI 运行与人工验收未做。

## 1. 路线来源与口径

- 版本需求 `README.md` 的验收标准要求「四条录屏路线按 visual-spec.md 人工走查并留下记录」，而目标设计 [visual-spec.md](../../design/modu-ui-handoff/visual-spec.md) 第 209–223 行实际只列出三条路线。本文件以这三条作为路线 1–3，依次为「发现到详情」「搜索与书源管理」「图片阅读」。
- 路线 4 为补充路线，取自设计实测记录 [verification.md](../../design/modu-ui-handoff/verification.md) 第 91–95 行中的独立开关与源复用/示例，其中第 94–95 行是原型第三轮的路线四。该处为原型的历史浏览器记录，只用于确定走查步骤范围，历史结果不作为本分支验收证据。
- 与原型内置示例不符时按 D3/D4 规则适配。D3 为三种互斥空态文案与判定顺序，文案是「还没有书源，请先导入书源。」「所有书源均已停用。请导入可用于搜书的书源。」「已启用的书源缺少搜索地址。请导入可用于搜书的书源。」，读取失败单列为异常场景。D4 为打开添加书源弹窗时按仓库插入顺序选中第一条可搜源，且不改变任何源开关。规则见 [flutter-map.md 第 4 节](../../design/modu-ui-handoff/flutter-map.md)。导入摘要只反映本次真实导入，不显示虚假成功。
- 不引入假内置书源，正式应用不预置任何书源或示例书目（包括 04）。原型内置示例「南窗小集」与内置可搜样本「潮汐档案」不在 Flutter 中预置。走查用外部 JSON 文件或粘贴文本导入离线书源，并记录实际所用数据。`04-tuku-comic.json` 是离线回放数据契约，原型夹具说明的「04、05 不参与导入」不是 Flutter 口径。Flutter 的 `SourceImportService` 可从外部粘贴或文件导入真实 04 JSON 文本，原书的 `extra['offlineSample']` 随仓库保存并驱动离线回放。04 回放不联网，数据来自书源内嵌的离线样本而非 HTTP，`reader_tuku_flow_test.dart` 全程真实 HttpClient 创建数为 0。正式 AppRuntime 使用文件仓库、`DartIoSourceHttpClient` 与正式规则引擎，不内置 04。已运行的 `reader_tuku_flow_test.dart` 使用真实 `ReaderApp` 但注入内存仓库、`ReplayNetworkGuard` 网络客户端与 `ReplayRuleGuard` 规则引擎，只证明注入内存服务下的壳层范围，不能当作正式平台 `main()` UI 实跑证据；正式装配服务/控制器层的临时补测见 §4，同样不等同人工验收。
- 下文引用的 `apps/reader/test/` 测试路径只标明覆盖入口，通过结果以版本 README「阶段成果」中的全量验证记录为准，覆盖映射见 [flow-coverage.md](flow-coverage.md)（60 条 transitions 为 45 条直接覆盖与 15 条 Flutter 适配，12 个 CASE 已映射，不声称原型逐字复现或全部浏览器动态检查）。
- 原型历史验证、截图与录屏不挪用到本分支。过时的截图不作为最终复验依据。临时 Flutter widget 测试渲染截图与自动化测试都不等同人工真机验收。

## 2. 环境与临时证据

- 自动化验证环境为 Windows、Flutter 3.50.1、Dart 3.14.0，本地工作树 `feature/modu-ui-handoff` 基于 `47660e29787e14e79e779deb71dc4bbf7a2c0f74`，全量验证结果以版本 README「阶段成果」为单一来源。人工走查环境、设备、是否真机、时间、记录人与截图或录屏归档位置待回填。早期临时渲染使用 CJK 本机字体与模拟书目，部分临时副本另补系统中文字体，仅作过程追溯。
- 人工走查前提（四条路线通用）：
  - 数据隔离：只在独立测试账号或经核实隔离的运行目录中进行走查，仅使用测试数据。Windows 的 `path_provider_windows` 通过 `SHGetKnownFolderPath` 确定应用数据目录，仅设置 `APPDATA` 不能保证隔离，已有真实应用数据目录不可当作测试场。不填写真实密钥，不使用需要联网的真实书源，也不使用真实用户数据。
  - 共用夹具与导入：夹具原文位于 `docs/design/modu-ui-handoff/fixtures/`，自动化通过测试 support 的 [modu_tuku_fixture.dart](../../../apps/reader/test/support/modu_tuku_fixture.dart) 读取 04。人工走查可将 04 原样粘贴到添加书源弹窗的文本输入框，或另存为本地 JSON 文件后走文件导入，不修改原夹具。01、02、03、05 同样按外部 JSON 导入，每条路线需记录实际所用夹具文件名与导入方式。04 为离线回放数据契约，不内置、不联网，外部粘贴真实 04 JSON 文本是可行入口。
  - 静态外部源限制：01、02、03 的 `bookSourceUrl` 落在 `.invalid` 保留域，正式 AppRuntime 将其按静态外部源处理，可核对导入、预览与静态记录，不作为可搜索数据源，搜索时不发起出站请求并返回仅静态记录提示。单源搜书与聚合人工走查需准备真实域名的离线回放书源（例如 04 的 `offlineSample.search` 用例），未准备时记录未执行。
  - 跨源聚合：至少准备两份不同 `bookSourceUrl` 的外部离线书源，各自返回书名相同（去首尾空白并折叠连续空白后一致）且作者相同的非空书目。作者缺失时 Flutter 保守保留各源条目不合并。现有 01 与 02 为同址更新，03 为混合批次，04 为图库漫画回放，05 为动态发现，仓库夹具未见现成的两份异源同书离线数据。临时双源样本位于项目外 `%TEMP%\modu-aggregate-walk-20261226-1104\aggregate-pair.json`（两源 JSON 数组，离线甲源 `https://offline-a.example/`、离线乙源 `https://offline-b.example/`，书名《离线测试书》作者「走查作者」，含完整 `offlineSample`，不是仓库夹具），供人工走查备查，人工走查仍需按实际执行记录。
- 以下为开发中临时副本的 widget 与真实页面测试渲染，属开发中临时证据，不是人工真机验收，也不表示对应路线已通过。图片未归档为正式证据，未执行完整人工操作链，不得当作最终复验。阶段临时输出位于 `%TEMP%` 下快照目录 `modu-render-shelf-20261226-004642-2602f2`、`modu-render-source-20261226-004120-9970`、`modu-render-reader-20261226-0045`、`modu-render-tuku-flow-20261226-0952` 与 `modu-render-tuku-reader-20261226-1022`，其中早期旧三行图文页头图不是当前版式，只作追溯线索。

| 临时渲染对象 | 视口 | 相关路线 | 已核实事实与位置 |
| --- | --- | --- | --- |
| 书架（带来源与 18% 进度） | 599×844、820×1180、1440×900 | 通用（书架响应式） | 旧溢出消失，`screenshots\overflow-fix` 新 3 图，临时副本 2 处字体模拟 |
| 真实搜书聚合 | 390×844、1440×900 | 路线 2 | 早期测试渲染，未归档 |
| 详情与换源面板 | 390×844 | 路线 1、路线 2 | 早期测试渲染，未归档 |
| 书源管理页 | 390×844 | 路线 2、路线 4 | 早期测试渲染，未归档 |
| 真实 fixture03 预览与书源页入口 | 320×640、390×844 | 路线 2、路线 4 | 无效 1 项完整换行、保存按钮、勾选计数、书源页「去搜书」「去逛逛」真实按钮与回调确认，临时真实页面测试，`render_screens_v2` |
| 真实 ReaderPage 图文离线回放 | 390×844、844×390 | 路线 3 | 进度 6/6，末图 08 可见，2 张 `comic-offline-*.png`，测试副本两处补系统中文字体，`shots`，早期临时证据 |
| 04 离线回放流程临时渲染（7 张） | 390×844 | 路线 1、路线 3 | `modu-render-tuku-flow-20261226-0952\shots`，7 张 PNG 均为 390×844，书单顶部和底部两对截图分别逐字节一致，仅取图时在临时副本补 4 处字族（`discover_page.dart`、`reader_page.dart` 两处、`reader_theme.dart`），旧三行图文页头图非当前版式，测试副本文件不在仓库，非真机非人工 |
| 新版真实 ReaderPage 图文离线回放（4 张） | 390×844、844×390 | 路线 3 | 独立临时副本 `%TEMP%\modu-render-tuku-reader-20261226-1022` 中 `render_tuku_reader_visual_test.dart` 1 项通过，`shots` 4 张，独立临时单测不纳入整库 2550、不相加。临时 FontLoader 与仅在临时副本绑定 `reader_page.dart`、`reader_theme.dart` 字族，仅取图非生产非人工。真实 `ReaderApp` 路由加内存 04：390×844 顶栏 44、阅读区 628、首图 03 与图注；844×390 顶栏 44、阅读区 298、6/6 100%、末图 08 图注完全可见且无底栏遮挡；更多菜单信息与六个选项均在视口内，详情返回、深浅切换与刷新实际执行；试读不可加入，取消后滚动 240→240，放弃回详情书架空，真实 HttpClient、网络与规则均零 |

- 路线 2 与路线 4 补充临时渲染：独立临时副本 `%TEMP%\modu-render-readershell-20261226-1015\apps\reader\render_shell_walk` 中 `test/render_reader_shell_walkthrough_test.dart` 的 3 个 testWidgets 通过，生成 24 张 PNG，覆盖 390×844 与 1440×900，使用真实 `ReaderApp` 加内存服务。路线 2 覆盖单源搜书 → 三源聚合 → 详情 → 换源 → 返回后查询词保留，路线 4 覆盖关闭发现后仍参与搜书、开关状态保留与源复用部分，并含桌面换源对话框。02 的「导出 JSON」拉丁字符与 16 的「全部分类」等局部在 flutter_tester 的 Ahem 字体下显示为方块，实际平台字形仍需人工核验。该临时单测独立于整库 2550，未改产品代码，属开发中临时渲染，非人工真机验收。

- 人工走查环境与记录（待回填）：构建来源与版本、设备或桌面系统、是否真机、时间、记录人、截图或录屏归档位置。

## 3. 走查路线

### 路线 1 发现到详情

- 来源与覆盖：`visual-spec.md` 第 209–215 行，对应 flow-catalog-browse。Flutter 侧筛选与分页按现有实现走查，书单为在架筛选、尾部自动追加与加载更多，原型的内置示例与固定分页按钮不适用。
- 步骤：
  1. 准备外部可导入的离线图库漫画书源与离线书目，不预置内置书源。将 [04-tuku-comic.json](../../design/modu-ui-handoff/fixtures/04-tuku-comic.json) 原文粘贴到添加书源弹窗的文本输入框，或另存为本地 JSON 文件后走外部文件导入，保存后确认书源已入列表。04 是真实域名书源并自带 `offlineSample`，回放不联网，可直接用于发现、筛选、翻页与详情走查。
  2. 从「看分类」进入发现并打开该书源的分类。
  3. 选择「连载中」「日本」「恋爱」组合，翻到第 2 页。
  4. 通过结果卡的「详情链接」进入详情，核对封面、书名以及作者后的状态行。
  5. 返回原书单，核对分类选择、页码与滚动位置是否保留。
- 预期：
  - 结果列出第 2 页内容，封面、书名与作者后状态行和所用离线数据一致。
  - 返回后原分类选择、页码与滚动位置保留，不回到目录首页。
  - 无可用源或筛选无结果时按 D3 与 Flutter 空态文案展示，并可清除筛选或进入书源管理。
- 证据：
  - 测试路径：[discover_page_test.dart](../../../apps/reader/test/features/reader/discover_page_test.dart)、[category_book_list_test.dart](../../../apps/reader/test/features/reader/category_book_list_test.dart)、[book_detail_page_test.dart](../../../apps/reader/test/features/reader/book_detail_page_test.dart)、[book_result_row_test.dart](../../../apps/reader/test/features/reader/book_result_row_test.dart)、[modu_responsive_test.dart](../../../apps/reader/test/features/reader/modu_responsive_test.dart)、[reader_tuku_flow_test.dart](../../../apps/reader/test/features/reader/reader_tuku_flow_test.dart)。
  - 截图范围：发现分类展开态、筛选「连载中/日本/恋爱」后的结果与第 2 页、详情头部（封面、书名、作者与状态行）、返回原书单后的筛选与滚动位置，视口覆盖 390×844 与 1440×900。
  - 当前临时渲染：见 §2 表的 04 离线回放流程 7 张与早期 390×844 详情与换源面板，均未归档，旧三行图文页头图非当前版式。
- 环境：自动化验证环境为 Windows Flutter 3.50.1 / Dart 3.14.0，实际验证结果以版本 README「阶段成果」为单一来源。人工走查环境待回填。
- 实际结果：未执行人工走查。2026-12-26 全量验证中真实壳层导航 7 项全过，包含在架、试读与图文来源从阅读页打开详情并选择章节、同章再次指令、普通返回与重开。`reader_tuku_flow_test.dart` 通过（真实 `ReaderApp` 注入 `InMemoryReaderStorage`、`ReplayNetworkGuard` 与 `ReplayRuleGuard`），流程为空书架 → 导入 04 原文 → 看分类 → 筛选至「连载中」并选「日本」「恋爱」→ 下一页到第 2 页 → 详情作者「青叶遥（演示）」、状态「连载中」、12 章 → 点「放入书架」被拒并留在详情 → 第一话旁白与 03–08 六张离线示意图 → 点返回出现「退出试读？」，说明「此图文试读暂不支持加入书架。」与「退出后不保留本次阅读位置。」，点「再读一会儿」留在本章且滚动位置保持，再点返回选「放弃并返回」回详情 → 详情返回原发现列表仍为第 2 页筛选，页码、筛选与规范绝对 URL 保持，返回前记录的非零滚动偏移与返回后相差不超过 0.5 逻辑像素。全程网络请求、规则引擎调用与真实 HttpClient 创建数均为 0。`reader_shell_responsive_test.dart` 7/7、发现与书单、详情与响应式测试均纳入全量通过，覆盖窄屏追加到 8 本不重复请求、桌面点击区不小于 44、头部状态、独立状态行、阅读与继续阅读状态及离线回放无法加入。以上均为注入内存服务的自动化验证，不等同人工走查或正式平台 `main()` UI 实跑。
- 未核项：人工走查的 04 外部导入与分类组合、正式平台 `main()` UI 下的返回后筛选/页码/滚动恢复（服务/控制器层临时补测见 §4）、封面与状态行在 390×844 与 1440×900 的人工表现、D3 空态在该路径的人工触发。跨页与 12 CASE 已由全量快照与 flow-coverage 映射，不做浏览器动态通过声明。

### 路线 2 搜索与书源管理

- 来源与覆盖：`visual-spec.md` 第 217–219 行，对应 flow-cross-source-search 与 flow-import 相关流程。Flutter 导入是添加书源弹窗，详情选源是换源面板。跨源合并按版本 README 决策一执行，即书名与作者去首尾空白并折叠连续空白后归并，作者缺失时保守保留各源条目、不合并。
- 步骤：
  1. 在书源管理或添加书源弹窗通过外部 JSON 文件或粘贴文本导入离线书源，核对导入摘要中的书源名称、地址、类型与启用状态。01、02、03 为 `.invalid` 静态外部源，仅可核对导入、预览与静态记录，不能作为可搜源，单源搜索准备真实域名的离线回放书源（例如导入 04 原文后使用其离线搜索用例）。
  2. 保存后从「在此搜书」进入单源范围，输入该源离线书目的完整书名查找，核对候选来源。
  3. 从源行的「去搜书」进入对应单源搜索范围，核对范围与结果。
  4. 用另备的两份外部离线书源检查跨源合并（两源需同书名同非空作者）、详情换源与退回搜书结果。原型《潮汐档案》是内置可搜样本，不引入为假内置书源，仓库夹具没有现成的异源同书数据，可用通用前提所列临时双源样本，配套补充用例结果见本路线实际结果。
- 预期：
  - 导入摘要只显示本次真实导入结果，不显示虚假成功，摘要字段与导入数据一致。
  - 打开添加书源弹窗时按 D4 默认选中插入顺序第一条可搜源。无书源或启用源不可用时按 D3 三种空态文案提示。
  - 单源与「去搜书」进入的搜书范围正确，同书按规则合并，换源后保留章节与进度，返回时查询与来源状态保留。
  - 03 混合批次按 Flutter 校验逐项标注无效项并在摘要中提示失败项，不整批拒绝，差异说明见 flow-coverage.md 与 fixtures/README.md。
- 证据：
  - 测试路径：[add_source_dialog_test.dart](../../../apps/reader/test/features/reader/add_source_dialog_test.dart)、[source_import_preview_test.dart](../../../apps/reader/test/features/reader/source_import_preview_test.dart)、[book_search_page_test.dart](../../../apps/reader/test/features/reader/book_search_page_test.dart)、[book_search_scope_test.dart](../../../apps/reader/test/features/reader/book_search_scope_test.dart)、[search_merger_test.dart](../../../apps/reader/test/core/parser/search_merger_test.dart)、[book_detail_page_test.dart](../../../apps/reader/test/features/reader/book_detail_page_test.dart)、[book_sources_page_test.dart](../../../apps/reader/test/features/reader/book_sources_page_test.dart)。
  - 截图范围：导入预览与摘要（含 03 无效项）、单源搜书结果、跨源合并结果、换源面板、退回搜书结果，视口覆盖 390×844 与 1440×900。
  - 当前临时渲染：早期 390×844 与 1440×900 真实搜书聚合，390×844 详情与换源面板与管理页。320×640 与 390×844 真实 fixture03 预览与书源页入口临时真实页面测试，已确认无效 1 项完整换行、保存按钮、勾选计数及书源页「去搜书」「去逛逛」真实按钮与回调。均为未归档的测试渲染，不是人工走查。
- 环境：自动化验证环境为 Windows Flutter 3.50.1 / Dart 3.14.0，实际验证结果以版本 README「阶段成果」为单一来源。人工走查环境待回填。
- 实际结果：未执行人工走查。2026-12-26 全量验证中 `reader_shell_sources_flow_test.dart` 7/7 通过，覆盖真实 `ReaderApp` 下 01 与 02 同址时手动取消保留设置、保存后精确统计、管理页与发现即时更新且仅一份，03 混合批次精确统计，另有静态与普通内存源并存、重复去逛逛、发现到单源范围搜书、关闭已有源发现开关后全量与单源搜索范围等。保留本地设置分支仅测试宿主，不计入正式应用证据。真实壳层导航 7 项中书源相关链路与换源两模式全过，默认分页模式在非首页换源后回书架重开仍停在同一章同一非首页，滚动模式偏移 43 保留。添加书源 D3/D4 与 04 样本入架拦截、03 部分失败保留结果、搜书错误单一语义只播报一次并清除、`reader_shell_responsive_test.dart` 7/7 与真实 fixture03 预览临时测试纳入记录。项目外 `%TEMP%\modu-aggregate-walk-20261226-1104\apps\reader\test\aggregate_pair_flow_test.dart` 单个补充用例通过（`ReaderApp` 加内存服务，`staticExternalSources=true`），空书架外部粘贴保存两份离线源后搜索「离线测试」显示「1 部作品 · 2 个候选来源」，详情链接未入架且未试读时换乙源再换甲源，简介和状态随之变化，返回查询保留；调整范围关闭乙源发现后保持搜书，重新提交仍为 2 源，发现页仅剩甲源且甲源精选可进；网络、规则与 HttpClient 创建均为 0，允许目录缓存，无书架与进度写入。该项目外补充用例不计入整库 2550，不替代人工走查，也不等同于试读或在架换源。以上不等同人工走查或正式平台 `main()` UI 实跑。
- 未核项：外部文件选择后的完整导入与保存人工操作（粘贴导入 04 已由 `reader_tuku_flow_test.dart` 在注入内存服务的壳层覆盖）、单源与去搜书范围切换人工走查、跨源合并与详情换源后的进度保留人工走查（临时双源补充用例已覆盖未入架且未试读的合并、换源、返程与关闭发现，人工仍需另备两份不同 `bookSourceUrl` 且同书名同非空作者数据，仓库夹具没有现成数据）、退回搜书结果状态保留、D3 三空态与 D4 默认选源的 UI 走查触发、390×844 与 1440×900 之外视口人工走查、正式平台 `main()` UI 实跑。

### 路线 3 图片阅读

- 来源与覆盖：`visual-spec.md` 第 221–223 行与 §8 纵向图文流，对应图文阅读与试读回退路径。
- 步骤：
  1. 导入 04 原文准备图库漫画离线书目（真实域名离线回放数据，不联网），使目标书详情与阅读器目录均有 12 话。也可用另备的图文类型离线书源，需记录文件名。
  2. 打开目标书详情与阅读器目录，核对目录 12 话。
  3. 打开第一话，按顺序核对旁白与六张图（03–08 离线示意图）。
  4. 用键盘选择章节，滚动确认工具栏保留在滚动区外。
  5. 切到手机横屏，滚动确认能到达末图。
  6. 退出阅读，核对来处书单是否保留。
  7. 按 §8 检查空章「本章暂无图文内容」与「返回目录」，以及单图失败「图片加载失败」与只重试该图的「重试」。原始 04 的目录由 `OfflineSample.toc` 仅取 `detail.chapters` 的 12 话，`variants` 不在目录中，原样外贴无法从界面直接选到空章与坏图；阅读页空态与 `ReaderImageFlow` 失败/重试已有实现与组件证据，临时派生样本的壳层实测见下方实际结果，原始 04 不改且仍为 12 话，人工复现须使用全新隔离数据目录避免同源覆盖与旧目录缓存。
- 预期：目录 12 话，第一话图文顺序正确，键盘可选章，工具栏不随内容滚出，手机横屏能到末图，退出保留来处且按 §7 恢复原分类和页码或搜索范围。空章与单图失败态符合 visual-spec §8，不出现白屏或整章重载。
- 证据：
  - 测试路径：[image_reader_page_test.dart](../../../apps/reader/test/features/reader/image_reader_page_test.dart)、[reader_widget_test.dart](../../../apps/reader/test/features/reader/reader_widget_test.dart)、[reader_controls_flow_test.dart](../../../apps/reader/test/features/reader/reader_controls_flow_test.dart)、[reader_tuku_flow_test.dart](../../../apps/reader/test/features/reader/reader_tuku_flow_test.dart)、[offline_comic_illustration_test.dart](../../../apps/reader/test/features/reader/offline_comic_illustration_test.dart)、[reader_content_repository_test.dart](../../../apps/reader/test/features/reader/reader_content_repository_test.dart)、[reader_controller_test.dart](../../../apps/reader/test/features/reader/reader_controller_test.dart)、[source_dispatch_test.dart](../../../apps/reader/test/core/parser/source_dispatch_test.dart)。
  - 截图范围：详情目录 12 话、第一话首屏与末块、手机横屏末图、工具栏位置、空章与单图失败态、退出后的原书单，覆盖 390×844 与横屏 844×390。
  - 当前临时渲染：新版真实 ReaderPage 独立临时副本 4 张（390×844 与 844×390，顶栏 44、末图 08 图注完整可见、更多菜单与试读回退流程见 §2 表末行）。早期 2 张真实 ReaderPage 临时副本渲染（`comic-offline-*.png`），视口 390×844 与 844×390，进度 6/6 且末图 08 可见，测试副本两处补系统中文字体。另有早期 04 离线回放流程 7 张 390×844 截图，书单顶部和底部两对截图分别逐字节一致，旧三行图文页头图非当前版式。均为开发中临时渲染，未归档为正式证据，不是人工真机验收。
- 环境：自动化验证环境为 Windows Flutter 3.50.1 / Dart 3.14.0，实际验证结果以版本 README「阶段成果」为单一来源。人工走查环境待回填。
- 实际结果：未执行人工走查。2026-12-26 全量验证中 `image_reader_page_test.dart` 与 `reader_tuku_flow_test.dart` 共 21 项通过，覆盖图文流按序排版与逐行加载、坏图失败重试、工具栏常驻单行与更多菜单、窄屏与低高度横屏布局以及空章与单图失败组件态，阅读器控制流程测试纳入全量通过。离线试读流程由 `reader_tuku_flow_test.dart` 覆盖，见路线 1。文字试读与可入架图文保持「把这本书留在书架？」「再读一会儿」「暂不加入，返回」「加入并返回」原三按钮，不可入架离线图文退出显示「退出试读？」并说明「此图文试读暂不支持加入书架。」「退出后不保留本次阅读位置。」，提供「再读一会儿」「放弃并返回」，取消保留滚动位置，放弃回详情并返回原列表。`reader_content_repository_test.dart` 图文块写侧链路已覆盖缓存写入与离线回读、空章不写缓存与重试写入，55 项数据回归覆盖离线回放样本入架与换源限制及重启防污染。以上为注入内存服务的自动化验证记录，不等同人工走查或正式平台 `main()` UI 运行；正式装配服务/控制器层的临时补测见 §4。新版真实 ReaderPage 临时副本 4 张见 §2 表末行，仅为独立临时单测 1 项、不纳入整库 2550、非真机非人工，早期 390×844 与 844×390 进度 6/6 末图 08 可见为早期临时证据。临时派生样本补充：独立临时目录 `%TEMP%\modu-variants-walk-20261226-1058\04-walk-variants.json` 仅深复制原 04 后在 `offlineSample.detail.chapters` 末尾依次追加 `offlineSample.variants.emptyChapter` 与 `brokenImageChapter` 两个对象，删除追加后与原 04 深相等，原始 04 不改且仍为 12 话；临时 `apps/reader/test/features/reader/reader_tuku_walk_variants_test.dart`（不在仓库）同一测试连跑两次通过，使用 `ReaderApp` 与内存服务默认图片加载，粘贴派生样本 → 筛选第 2 页 → 详情 14 章 → 选第 13 话空章返回目录 → 选第 14 话坏图点重试仍仅该图失败、相邻 04 图正常，网络/规则/HttpClient 创建均为 0。该测试区别于仓库夹具与人工实机，不计入整库 2550；人工复现须使用全新隔离数据目录避免同源覆盖与旧目录缓存。
- 未核项：可导入图文离线数据与 12 话目录、第一话旁白与六图顺序、键盘选章、工具栏固定、横屏末图可达、退出回原书单、空章与单图失败重试的人工走查，原始 04 的 `variants` 不在 `OfflineSample.toc` 目录中，原样外贴无法从界面直接选到空章与坏图；空章与单图失败重试的临时派生样本壳层实测见上方实际结果，不等于仓库夹具、人工实机或人工走查，正式平台 `main()` UI 运行与人工走查待做（服务/控制器层临时补测见 §4），旧 7 张临时图的三行图文页头不是当前版式。真实图库漫画的 JS 后处理属缺口 #15，不在本分支范围。

### 路线 4 独立开关与源复用（补充路线）

- 来源与覆盖：设计历史第三轮 `verification.md` 第 94–95 行的独立开关与复用/示例，对应 flow-independent-switches 与 flow-reuse-existing-source。本路线原型的「南窗小集」内置示例由 Flutter 外部导入与 D3/D4 规则替代，不引入假内置书源。
- 步骤：
  1. 在书源管理页只关闭某源的「开启发现」并保存，保持「参与搜书」开启。进入发现页核对不再列出该源，再进入全量搜书确认该源仍在参与范围且结果仍含其候选，核对两开关状态各自保持。临时双源样本可作该步骤数据，配套补充用例结果见路线 2 实际结果。
  2. 在书源管理页点击源卡的「去搜书」，核对只补齐搜索用途并进入该源单源范围，不改变未涉及的开关。
  3. 打开添加书源弹窗时核对 D4 默认选中第一条可搜书源且不自动改变开关。停用全部可搜源或清空书源后重复打开，核对 D3 三种空态文案。
  4. 通过外部文件导入 01 或 03 等离线夹具，确认摘要显示本次新增或部分失败，核对取消导入后书源列表未变化。01、03 指向 `.invalid` 静态外部源，可核对复用入口但对这类源搜索不会发起出站请求并返回仅静态记录提示。若要实际走查「去搜书」后的单源搜索，改用带离线回放的真实域名书源（如 04）并另记数据。原型「南窗小集」示例不适用，不预置示例源。
- 预期：参与搜书与开启发现互相独立，只关发现不影响全量搜书范围，只关搜书不影响发现。快捷入口只补齐对应用途。D3 三空态与 D4 默认选源符合 flutter-map 第 4 节。外部导入结果真实显示，不显示虚假成功，不出现内置示例源入口。
- 证据：
  - 测试路径：[book_sources_page_test.dart](../../../apps/reader/test/features/reader/book_sources_page_test.dart)、[discover_page_test.dart](../../../apps/reader/test/features/reader/discover_page_test.dart)、[book_search_page_test.dart](../../../apps/reader/test/features/reader/book_search_page_test.dart)、[book_search_scope_test.dart](../../../apps/reader/test/features/reader/book_search_scope_test.dart)、[add_source_dialog_test.dart](../../../apps/reader/test/features/reader/add_source_dialog_test.dart)、[source_import_preview_test.dart](../../../apps/reader/test/features/reader/source_import_preview_test.dart)。
  - 截图范围：书源管理页两开关与能力禁用态、发现页筛源结果、全量搜书范围与结果、源卡去搜书后的单源范围、添加书源弹窗默认选源与三空态、外部导入摘要与「在此搜书」，覆盖 390×844 与 1440×900。
  - 当前临时渲染：早期 390×844 书源管理页。320×640 与 390×844 真实 fixture03 预览与无效项换行、保存按钮、勾选计数，书源页「去搜书」「去逛逛」真实按钮与回调确认（临时真实页面测试，`render_screens_v2`）。均未归档，不是人工走查。
- 环境：自动化验证环境为 Windows Flutter 3.50.1 / Dart 3.14.0，实际验证结果以版本 README「阶段成果」为单一来源。人工走查环境待回填。
- 实际结果：未执行人工走查。2026-12-26 全量验证中 `reader_shell_sources_flow_test.dart` 7/7 通过，覆盖真实 `ReaderApp` 下 01 与 02 同址时手动取消保留设置、保存后精确统计、管理页与发现即时更新且仅一份，03 混合批次精确统计，保留本地设置分支仅测试宿主（不计入正式应用证据）。整体覆盖书源页开关与发现页、搜书页联动、重复去逛逛、发现到单源范围搜书、关闭已有源发现开关后的搜索范围、书架切换隐藏不拦截系统返回并保留查找与读屏语义、真实 fixture03 预览与书源页「去搜书」「去逛逛」真实按钮及回调、添加书源取消不写入与 03 部分失败摘要、D3 三空态与 D4 默认选源、04 样本在导入框与详情的入架拦截等。对应测试 `reader_shell_sources_flow_test.dart`、`book_sources_page_test.dart`、`add_source_dialog_test.dart`、`discover_page_test.dart`、`book_search_page_test.dart`、`source_import_preview_test.dart` 纳入全量验证记录。项目外临时双源补充用例另覆盖关闭乙源发现后搜书仍提交 2 源、发现页仅剩甲源且甲源精选可进，不计入整库 2550，详见路线 2 实际结果。以上不等同人工走查或正式平台 `main()` UI 实跑。
- 未核项：书源页开关到发现页与搜书页的跨页联动人工走查（临时双源补充用例已覆盖关闭发现后的搜书与发现页联动，人工未做）、D3 三空态与 D4 默认选源的 UI 走查、取消导入不写入与快捷入口不误改开关的实际点击、03 部分失败摘要人工走查、外部导入与「在此搜书」复用链路（01、03 静态外部源的可搜索替代数据需另备真实域名离线书源）、正式平台 `main()` UI 实跑。

## 4. 未完成项与回填约定

- 四条路线均未执行人工走查，需求验收中的人工走查一项保持未勾选。实际结果、环境与截图/录屏归档位置待最终回填，未走查路线不标为已通过。
- 自动化验证结果以版本 README「阶段成果」为单一来源，包含 2026-12-26 最终全量记录（`validate_flows.py`、`flutter analyze --no-pub` 与 `flutter test --no-pub` 结果），本文不重复旧数字。动态 70 项待浏览器验证，不声称全部浏览器动态检查。
- 正式平台 `main()` UI 运行与人工验收未见证据，`reader_tuku_flow_test.dart` 注入内存服务的真实壳层测试不能写成正式应用已跑过。独立临时副本 `%TEMP%\modu-runtime-replay-20261226-1055` 下 `apps/reader/test/modu_runtime_replay_restart_test.dart` 两项补测通过（日志 `logs/flutter_test_real_fixed.log`，不计入全量 2550），属正式装配的服务/控制器层验证：运行 `AppRuntime.create(dataDirectory: 临时目录, platformOverride: other)` 与 `FileBookSourceRepository`，外部原样导入 04、试读并放弃、关闭重开后仅 1 个书源，目录 12 话，首话 03–08 六图可重新读取，书架为空，无试读与 `lastReadBook`，无错误。真实装配的 `HttpOverrides` 在创建时两次返回拒绝型替身且请求数为 0，真实装配不能注入规则计数；另一路真实文件仓库加注入守卫的网络、规则与 HttpClient 创建均为 0。该补测不等同正式平台 `main()` UI 运行或四条人工走查。04 不内置、回放不联网，可从外部粘贴真实 04 JSON 文本导入。
- 临时 Flutter 测试渲染包含早期 harness 与阶段快照（书架、fixture03 真实预览、真实 ReaderPage、04 离线回放 7 张等）及新版真实 ReaderPage 4 张，均未归档图片、未执行完整人工操作链，不能替代人工走查，也不作为最终复验。新版 4 张来自独立临时副本 `modu-render-tuku-reader-20261226-1022` 的 `render_tuku_reader_visual_test.dart`（独立临时单测 1 项，不纳入整库 2550），临时 FontLoader 与字族绑定只在副本，不影响仓库代码；`render_tuku_flow_visual_test.dart` 同样不在仓库，4 处字族补丁只存在于临时副本；旧三行图文页头图不是当前版式。
- 回填实际结果时按「已核实」「未核」「阻塞」分别记录。失败项保留实际现象与复现步骤，不截断。
- 人工走查回填位置：
  - 本文件第 2 节的人工走查环境、设备与记录字段。
  - 本文件第 3 节四条路线的实际结果与未核项（人工走查、正式平台 `main()` UI 运行、原始 04 不含 `variants` 的派生样本隔离复现与人工实机走查、跨源聚合临时双源样本与人工走查复现）。
  - 版本 README 验收标准中人工走查第 4 条在走查完成前保持未勾，其余验证数字以 README「阶段成果」为准。
  - `flutter-map.md` 第六节的未核边界与证据状态。
- 缺口 #15（真实图库漫画 JS 后处理）不在本分支范围。
- 需求与覆盖状态见 [README.md](README.md) 与 [flow-coverage.md](flow-coverage.md)。
