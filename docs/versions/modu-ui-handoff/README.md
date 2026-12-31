# modu-ui-handoff：Modu UI 交接稿落地

| 字段 | 内容 |
| --- | --- |
| 需求标识 | modu-ui-handoff |
| 需求名称 | Modu UI 交接稿落地 |
| 绑定功能分支 | feature/modu-ui-handoff |
| 目标合并分支 | main |
| 需求状态 | 开发中 |
| 创建日期 | 2026-12-25 |
| 更新日期 | 2026-12-26 |

## 背景与目标

现有 Flutter 客户端（`apps/reader`）的书架、文字阅读、添加书源弹窗与 Agent 接入已可用，但 Modu UI 交接稿描述的完整墨读界面（八个视图、交互流、视觉规范与响应式规则）尚未在 Flutter 侧落地：发现页、单源书单、跨源搜书、详情、图片阅读器、书源管理与导入确认页多为待新建，只有书架、文字阅读、添加书源弹窗等具备基础实现。用户已批准 Modu UI 落地方案（A. 立即执行），本分支把交接稿从设计稿推进为 Flutter 实现，并在可离线验证范围内补齐测试、走查记录与文档映射。

完成后，读者可在 Flutter 客户端内完成「导入书源 → 发现/搜书 → 详情 → 阅读（文字/图文）→ 退出并恢复来处 → 书架管理」的完整流程，视觉、断点、触控、状态与响应式行为与 `docs/design/modu-ui-handoff/visual-spec.md` 对齐；离线夹具与本地交互可验证，不依赖联网、真实书源、JS 沙箱或真实模型。

## 交付范围

包含：整套 Modu UI 交接稿 `docs/design/modu-ui-handoff/` 的 Flutter 落地：

- 8 个视图：VIEW-SHELF 书架、VIEW-DISCOVER 发现、VIEW-LIST 书单、VIEW-SEARCH 搜书、VIEW-DETAIL 详情、VIEW-READER 阅读器（文本/图文）、VIEW-SOURCES 书源管理、VIEW-IMPORT 导入书源。
- 交互清单 `flows.json` 的 11 条 flow、60 条 transitions 与 12 个 CASE；`validate_flows.py` 静态校验保持通过。
- 视觉规范 `visual-spec.md`：颜色/字体 token、断点与容器查询（壳层三档与紧凑横屏）、触控与焦点/无障碍、加载四态与失败三态、响应式布局、四条录屏路线对应的走查要求。
- `flutter-map.md` 的映射与缺口 #1–#14、#16：图文流阅读器与按序加载/失败重试/空章、来源类型分派、发现两级选择与布局权重/`{{page}}` 翻页、详情独立状态字段、章节本地链接、阅读返程还原、结果卡详情链接、发现 loading/error 态、图片块来源字段与编码、区域状态组件等。
- 对缺口 #15（JS 后处理沙箱 `@js:`）**不在本分支实现**：仅做静态识别与动态规则提示/离线回放，真实 JS 执行另立项。
- 对应 Dart 测试（每视图/流程 widget 测试、数据层解析/导入/阅读状态测试、跨页用例）与需求/映射文档回填。

明确排除：

- JS 规则执行沙箱（缺口 #15）与真实 `@js:` 后处理、真实图库漫画 JS 后处理验收；真实网络请求、Cookie 管理、解密、线路轮换与限速。
- 修改 `docs/design/modu-ui-handoff/prototype/` 原型文件与 `updates/preview.json` 等已发布入口。
- 引入未登记第三方依赖（如确需引入，须先核对许可并登记 `THIRD_PARTY_NOTICES.md`）。
- 推送、发布、真实模型调用与真机验收；`docs/evidence/` 中的既有历史证据不改写。

## 功能与行为

### 视图与交互（对照 `flows.json` / `flutter-map.md`）

- **VIEW-SHELF 书架**：保留现有网格、全部/在读/已读完筛选、桌面侧栏、继续阅读、演示书、添加书源、Agent 与更新入口；对齐交接稿三列网格与响应式列数（容器查询 1320/930/780/600）；补网络书来源展示、在架状态与详情/换源入口。
- **VIEW-DISCOVER 发现**：按 `enabledExplore` 与解析出的 `exploreUrl` 分类筛源；仅含 `title` 的分隔项作分组标题；有可请求 URL 的分类入口每行三项；支持布局权重（`layout_flexBasisPercent` / `layout_flexGrow` / `layout_wrapBefore`）、`{{page}}` 翻页与滚动追加；`C≤760` 单栏切换、`C>760` 目录与书单并排；空态、加载态与失败态（`RegionStatus`）区分。
- **VIEW-LIST 单源书单**：单列横向条目，封面约占 21%，标题/作者/简介（缺值留空或「暂无简介」），点击打开详情；返回入口为「书源目录」或面包屑「发现」。
- **VIEW-SEARCH 跨源搜书**：按书名+作者合并多源结果为一条并按 `SearchBook.origin` 去重，展示来源数、三列网格、当前书源名省略、通用搜索提示；单源搜索沿用 `SourceParser.search` 与 `checkKeyWord`；加架以选定来源与书籍 URL 生成 `BookshelfBook.networkId`。
- **VIEW-DETAIL 详情与选择来源**：封面与书名先行，`ruleBookInfo` 可用时补齐字段，空字段保留标签、值留空；独立状态行（`status`）；来源选择、分组缺省「未分组」；目录独立加载（「目录: 加载中...」）与重试；底部按在架状态显示阅读/加入或移出。
- **VIEW-READER 阅读及试读退出**：文本 `ReaderPage` 保留分页/滚动、目录、样式面板、键盘翻页、章节失败重试；按 `BookSource.bookSourceType` 分派（`2` 走图文流新建 `ImageReaderPage`，其余文字排版）；图文流纵向连续滚动、按序加载、失败重试/返回/空章态、六组工具栏（顶栏/元信息/亮度/四个圆形按钮/章节导航/底栏 Dock）、页脚卷名与进度；试读退出文案分两套。文字试读与可入架图文保持原三按钮，确认框为「把这本书留在书架？」，提供「再读一会儿」「暂不加入，返回」「加入并返回」。不可入架离线图文试读改为「退出试读？」，说明「此图文试读暂不支持加入书架。」「退出后不保留本次阅读位置。」，提供「再读一会儿」「放弃并返回」。退出时还原来处（分类/搜索词/页码）。
- **VIEW-SOURCES 书源管理**：独立书源列表、分组、导出、`enabled` 与 `enabledExplore` 双开关管理；长按/右键/键盘菜单打开同一菜单（编辑、置顶、搜索、刷新、删除）；`BookSourceEditor` 六 Tab（基本/搜索/发现/详情/目录/正文）共用草稿、离线校验与错误 Tab 定位。
- **VIEW-IMPORT 导入与确认**：沿用 `showAddSourceDialog` 两阶段输入与搜索；补导入覆盖确认、按 `bookSourceType` 分类并提示可阅读性、缺 `searchUrl` 与分隔项提示、复用已有书源的显式选择；导入失败三类文案（格式/网络/文件）保留独立说明；沿用「打开弹窗直接复用已有可搜书源」的首个任务规则与 D3/D4 决议（空态三文案、默认选中首个可搜源、摘要不显示虚假成功）。
- **共享能力**：`RegionStatus`（区域圆环与失败重试）、加载四态（首屏整屏/区域圆环/内容内联/图片阅读纯文字）、失败三态、空态；减少动态效果偏好（`MediaQuery.disableAnimationsOf`）下圆环静止；语义状态节点播报。
- **动态规则与离线回放**：`@js:` 仅做静态识别与动态规则提示/离线回放，不执行真实 JS；夹具凭 `offlineSample` / `sampleMarker` / `replayPathPrefix` 启用回放；书源数据形态（HTML/图片属性提取、JSON API 路径、base64、`Referer`）仅读取本地夹具，不发起网络请求。

### 关键规则与边界

- 书源身份 `bookSourceUrl`；书架网络书身份 `networkId(sourceUrl, bookUrl)`；进度与缓存按含来源的 `bookId` 区分，换源须清理/隔离旧源缓存或先匹配章节再迁移进度。
- 现有 `SourceParser`、`SourceImportService`、`FileBookSourceRepository`、`ReaderController`、`ReaderContentRepository` 等既有能力优先复用，不重复实现。
- `BookSource` 双开关沿用 `enabled` / `enabledExplore` 独立语义；启停判断不混用。
- 离线验证方式：内存仓库/本地夹具/本地素材；不写正式应用数据目录、不写真实密钥、不联网。

### 已有能力与落地状态

- 立项时已有：书架、文字阅读、添加书源弹窗（导入/搜索）、数据模型与仓库、解析器与持久化、Agent 接入面板的基础部分。
- 原待开发内容已在本分支实现并纳入 2026-12-26 全量验证记录：发现页、单源书单、跨源搜书页、详情页、图片阅读器、书源管理页与六 Tab 编辑器、导入确认增强、共享 `RegionStatus`、跨源合并与来源去重、阅读返程还原、响应式与视觉对齐、对应测试与文档映射回填。未完成项与保留边界见「阶段成果」与「验收标准」。

## 阶段成果

按 Wave 顺序推进，前置 Wave 完成后再启动下一 Wave。以下阶段成果中的全量验证记录为 2026-12-26 正式确认结果，是本需求实际验证结果的单一来源，代码或测试变化时更新。四条人工走查、正式平台 `main()` UI 运行未执行，正式装配服务/控制器层另有独立临时补测，不计入全量 2550，状态保持「开发中」。

- **Wave 0（建分支与需求绑定）**：已完成。worktree 功能分支 `feature/modu-ui-handoff`（基线 `47660e29787e14e79e779deb71dc4bbf7a2c0f74`），新增本需求文档与索引行，准备依赖环境（`flutter pub get`）。
- **Wave 1（复用与共享视觉组件）**：已完成。视觉 token 与主题、断点与容器查询壳层、`RegionStatus`、加载/失败/空态共享组件与既有页面视觉对齐纳入全量通过。
- **Wave 2（数据层解析/导入/阅读状态）**：已完成。parser、导入预览与确认写盘、正文图文 blocks 模型与缓存写侧、试读/入架/换源底层均在全量测试中通过，离线静态回放不执行 JS。04 为离线回放数据契约，不内置且回放不联网，可从外部粘贴真实 04 JSON 文本或走文件导入。
- **Wave 3（四组页面并行实现）**：已完成。书架、发现与单源书单、跨源搜书与详情、文字与图文阅读器、书源管理与六 Tab 编辑器、导入确认均已落地并通过全量测试。图文页头为常驻单行工具栏与更多菜单，文字试读与可入架图文保持「把这本书留在书架？」「再读一会儿」「暂不加入，返回」「加入并返回」原三按钮，不可入架离线图文试读退出为「退出试读？」并说明「此图文试读暂不支持加入书架。」「退出后不保留本次阅读位置。」，提供「再读一会儿」「放弃并返回」。
- **Wave 4（壳层接线与跨页用例）**：已完成。`reader_shell.dart` 已接通。真实壳层导航 7 项全过，包含在架、试读与图文来源从阅读页打开详情并选择章节、同章再次指令、普通返回与重开。换源两模式全过，默认分页模式在非首页换源后回书架重开仍停在同一章同一非首页，滚动模式偏移 43 保留。`reader_shell_sources_flow_test.dart` 7/7，覆盖真实 `ReaderApp` 下 01 与 02 同址时手动取消保留设置、保存后精确统计、管理页与发现即时更新且仅一份，03 混合批次精确统计，保留本地设置分支仅测试宿主（不计入正式应用证据）。书架切换隐藏不拦截系统返回并保留查找与读屏语义。离线回放样本入架限制覆盖 controller、导入框与详情，55 项数据回归覆盖重启防污染。`image_reader_page_test.dart` 与 `reader_tuku_flow_test.dart` 共 21 项通过，`reader_tuku_flow_test.dart` 流程见走查记录。正式平台 `main()` UI 运行未做，正式装配服务/控制器层临时补测见下。
- **Wave 5（全量验证与文档回填）**：进行中。自动化全量验证与文档回填已完成，四条人工走查未执行且验收第 4 项保持未勾，正式平台 `main()` UI 运行与人工验收未做（正式装配服务/控制器层临时补测见下，不计入 2550），状态保持「开发中」。

### 全量验证记录（2026-12-26 10:37:46–10:39:39，Windows）

- 环境与基线：同一工作树 Windows、Flutter 3.50.1、Dart 3.14，本地工作树 `feature/modu-ui-handoff`（基于 `47660e2`）。修复格式问题后，`apps/reader/lib` 与 `apps/reader/test` 共 305 个 Dart 文件 SHA-256 在验证前后相同。只读检查新增 53 个 Dart 格式与 `git diff --check` 通过。
- 校验脚本：在仓库根执行 `python -B docs/design/modu-ui-handoff/validate_flows.py`，退出码 0，8 视图、11 flow、60 transitions、12 CASE、4 fixtures，76/76 真实 DOM 锚点、355/355 源码定位，另有动态 70 项待浏览器验证（静态检查不判通过）。
- 静态分析：在 `apps/reader` 执行 `flutter analyze --no-pub`，退出码 0，输出 `No issues found!`。
- 全量测试：在 `apps/reader` 执行 `flutter test --no-pub --reporter expanded`，退出码 0，2550 通过、0 失败、9 跳过。跳过项为 5 个可选联网或真实环境验收、2 个公开 npm 元数据 smoke、2 个当前 Windows 不适用的 POSIX 场景。
- 覆盖口径：60 条 transitions 为 45 条直接覆盖与 15 条 Flutter 适配，12 个 CASE 已映射至测试与走查材料，不声称原型逐字复现或全部浏览器动态检查。映射见 [flow-coverage.md](flow-coverage.md)。
- 服务/控制器层补充补测（不计入全量 2550）：独立临时副本 `%TEMP%\modu-runtime-replay-20261226-1055` 下 `apps/reader/test/modu_runtime_replay_restart_test.dart` 两项通过（日志 `logs/flutter_test_real_fixed.log`）。服务/控制器层运行 `AppRuntime.create(dataDirectory: 临时目录, platformOverride: other)` 与 `FileBookSourceRepository`，外部原样导入 04、试读并放弃、关闭重开后仅 1 个书源，目录 12 话，首话 03–08 六图可重新读取，书架为空，无试读与 `lastReadBook`，无错误。真实装配 `HttpOverrides` 在创建时两次返回拒绝型替身且请求数为 0，真实装配不能注入规则计数；另一路真实文件仓库加注入守卫的网络、规则与 HttpClient 创建均为 0。正式平台 `main()` UI 运行与人工验收未执行。
- 原始 04 的目录由 `OfflineSample.toc` 仅取 `detail.chapters` 的 12 话，`variants` 不在目录中，原样外贴无法从界面直接选到空章与坏图；阅读页空态与 `ReaderImageFlow` 失败/重试已有实现与组件证据，临时派生样本的壳层实测见 [walkthroughs.md](walkthroughs.md) 路线 3，不等同人工实机走查。

## 验收标准

- [x] 八个视图（VIEW-SHELF、VIEW-DISCOVER、VIEW-LIST、VIEW-SEARCH、VIEW-DETAIL、VIEW-READER、VIEW-SOURCES、VIEW-IMPORT）与 `flows.json` 的 11 条 flow / 60 transitions / 12 CASE 均有对应 widget 测试（离线、不联网、不调用模型）。依据：2026-12-26 全量验证记录与 flow 覆盖映射，60 条 transitions 为 45 条直接覆盖与 15 条 Flutter 适配，12 个 CASE 已映射，不声称原型逐字复现或全部浏览器动态检查。
- [x] `apps/reader` 下 `flutter analyze --no-pub` 通过、`flutter test --no-pub` 全量通过（既有测试不回归；失败或跳过项如实记录）。依据：2026-12-26 10:37:46–10:39:39 Windows 最终全量验证，`flutter analyze --no-pub` 退出码 0 且输出 `No issues found!`，`flutter test --no-pub --reporter expanded` 退出码 0，2550 通过、0 失败、9 跳过（5 个可选联网或真实环境验收、2 个 npm 元数据 smoke、2 个 Windows 不适用的 POSIX 场景）。
- [x] 在仓库根运行 `python docs/design/modu-ui-handoff/validate_flows.py` 0 失败（8 视图 / 11 flow / 60 transitions / 12 CASE 结构校验通过）。依据：2026-12-26 验证退出码 0、76/76 DOM 与 355/355 源码定位，动态 70 项待浏览器验证不计入通过。
- [ ] 四条录屏路线按 `visual-spec.md` 人工走查并留下记录（写明实际走查范围与环境；未走查的路线不标为已通过）。未执行，见 [walkthroughs.md](walkthroughs.md)。
- [x] `docs/design/modu-ui-handoff/flutter-map.md` 只回填有测试或走查证据的条目，缺口状态与证据一致（含缺口 #15 明确保留为不在本分支）。第六节按 2026-12-26 全量验证记录回填，未核边界保留。
- [x] 文档与实现一致；不夸大为真机、真实 API 模型、真实网络书源或未执行的验证。正式装配服务/控制器层临时补测不计入全量 2550，未执行的正式平台 `main()` UI 运行与四条人工走查保持未核或未勾。

## 依赖与待确认事项

已定决策点（用户批准方案时确认，实施以此为准）：

1. **同书归并规则**：按去首尾空白并折叠连续空白后的书名 + 作者归并；作者缺失时保守保留各源条目，不跨缺失作者合并。
2. **视觉口径**：以 `visual-spec.md` 当前的横向结果卡、断点与图文工具栏设计为准，不沿用历史原型截图或旧截图布局。
3. **JS 后处理边界**：真实图库漫画 JS 后处理不在本分支验收，随缺口 #15 另立项；本分支只做静态识别与动态规则提示/离线回放。

约束与待确认/依赖：

- 不引入未登记第三方依赖；确需引入时先核对许可并登记 `THIRD_PARTY_NOTICES.md`。
- 不修改 `docs/design/modu-ui-handoff/prototype/` 与 `updates/preview.json`。
- 不推送、不发布（Push 与发布需另行明确授权）。
- 需要网络或真实书源的能力（真实发现源、跨源真实搜索、书源刷新可用性、登录/Cookie）不在本分支验收；相关入口仅保证离线态、提示与降级展示。
- 待后续裁决的实现口径（来自 `flutter-map.md` 第三节，影响本分支视图时需在对应 Wave 确认后再实现）：发现源分页总数 `M` 的来源与末批提示、详情来源排序、书源「刷新」语义、换源身份与进度迁移、图片下载与卷书签存储。

## 关联文档

- [Modu UI 交接索引](../../design/modu-ui-handoff/README.md)
- **UI 稿快速预览**：[三端预览器](../../design/modu-ui-handoff/index.html) · [离线交互原型](../../design/modu-ui-handoff/prototype/discovery.html) · [圆形主题揭示](../../design/modu-ui-handoff/circular-theme-reveal/index.html) · [左右手侧边栏](../../design/modu-ui-handoff/sidebar-navigation/index.html) · [搜索框下联想](../../design/modu-ui-handoff/search-suggest/index.html)
- [Flutter 现状映射与缺口](../../design/modu-ui-handoff/flutter-map.md)
- [视觉规范](../../design/modu-ui-handoff/visual-spec.md)
- [交互清单](../../design/modu-ui-handoff/flows.json) · [校验脚本](../../design/modu-ui-handoff/validate_flows.py)
- [实测记录](../../design/modu-ui-handoff/verification.md) · [书源调研](../../design/modu-ui-handoff/source-research.md) · [样稿数据说明](../../design/modu-ui-handoff/sample-data.md) · [夹具说明](../../design/modu-ui-handoff/fixtures/README.md)
- [路线图](../../roadmap.md)
- [Legado 能力覆盖矩阵](../../compat/legado-capability-matrix.md)
- [人工走查记录](walkthroughs.md)
- [flows 覆盖映射](flow-coverage.md)
- [需求索引](../README.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-25 | 用户已批准 Modu UI 落地方案（A. 立即执行），要求先建功能分支与需求绑定再改动业务代码 | 原无 `modu-ui-handoff` 需求文档与索引行 → 新增需求文档、索引与 worktree 功能分支 `feature/modu-ui-handoff` | 文档（本文件、`docs/versions/README.md` 索引行）与 worktree/依赖环境（`.dart_tool`，不提交） | 新增本文件并在索引表追加一行；未改业务代码、`prototype/`、`updates/preview.json`，未 commit、未 push |
| 2026-12-26 | Wave 5 可并行的首轮进度回填（按已回传的分组测试结果与已核实文件回填） | 需求状态由「方案已确认」改为「开发中」，阶段成果由待开始改为按首轮快照更新，原需求范围、验收标准、待裁决项与 #15 排除范围不变 | 文档（本文件、`docs/versions/README.md` 索引行、`docs/design/modu-ui-handoff/flutter-map.md` 第六节） | 更新需求状态与阶段成果并列明快照不可相加，在 `flutter-map.md` 追加 Flutter 落地证据映射，未改业务代码、原型与历史 `verification.md`，未执行全量测试、人工走查、commit 或 push |
| 2026-12-26 | 阶段回填（按当前代码与已确证的定向测试快照、临时渲染事实回填） | 阶段成果由首轮分组快照更新为当前定向测试与联测状态，原需求范围、验收标准、待裁决项与 #15 排除范围不变 | 文档（本文件、`docs/versions/modu-ui-handoff/walkthroughs.md`、`docs/design/modu-ui-handoff/flutter-map.md` 第六节） | 同步四条路线的阶段事实与临时渲染表，列明最后待回填位置，旧全量整合快照不作最终依据。未改原型、历史 `verification.md`、`flow-coverage.md`、业务代码或依赖，未执行全量测试、人工走查、commit 或 push |
| 2026-12-26 | 核实正式 AppRuntime 配置、`reader_tuku_flow_test.dart` 与导入及书源服务后的阶段修正 | 纠正 04「不参与外部导入」的口径，明确 04 不内置、不联网、可外部粘贴真实 04 JSON 文本导入，区分正式 AppRuntime 与注入内存服务的测试范围，补充四条路线人工走查前提与已核实的真实 ReaderApp 流程及临时渲染事实，原需求范围、验收标准、待裁决项与 #15 排除范围不变 | 文档（本文件、`docs/versions/modu-ui-handoff/walkthroughs.md`、`docs/design/modu-ui-handoff/flutter-map.md` 第六节） | 更新阶段成果、走查前提、路线与证据映射，四条人工走查与最终全量仍未完成，未改原型、历史 `verification.md`、`flow-coverage.md`、业务代码或依赖，未执行全量测试、人工走查、commit 或 push |
| 2026-12-26 | 用户要求纠正两处事实并纳入最新已通过证据 | 数据隔离表述改为独立测试账号或经核实隔离的运行目录且仅使用测试数据，不触碰已有真实应用数据目录，临时 7 图核对表述改为书单顶部和底部两对截图分别逐字节一致 | 文档（本文件、`docs/versions/modu-ui-handoff/walkthroughs.md`、`docs/design/modu-ui-handoff/flutter-map.md` 第六节） | 更新走查前提与临时渲染表述，纳入 `reader_shell_sources_flow_test.dart` 6/6、`reader_shell_responsive_test.dart` 7/7、`reader_controls_flow_test.dart` 5/5 快照，四条人工走查与最终全量仍未完成，未联网、未改其他文件、未提交 |
| 2026-12-26 | 全量验证记录整合与文档精简（按 2026-12-26 10:22–10:25 前后 Windows 快照） | 分散的阶段快照与在途结论合并为统一全量验证快照，按已验证证据勾选除人工走查外的验收条件，保留四条人工走查、正式平台运行与正式 AppRuntime 实跑等未核边界，版本状态保持「开发中」 | 文档（本文件、`docs/versions/modu-ui-handoff/walkthroughs.md`、`docs/design/modu-ui-handoff/flutter-map.md` 第六节） | 记录 305 个 Dart 文件 SHA256 一致、`validate_flows.py` 退出 0、`flutter analyze --no-pub` 退出 0、`flutter test --no-pub` 2549 通过/0 失败/9 跳过与日志位置，精简重复阶段数字和已解决待证项，未更新索引、原型、其他文档、代码或依赖，未联网、未提交 |
| 2026-12-26 | 补充壳层书源流 7/7 与 10:31 整库测试快照（两轮分开记录） | 补充 `reader_shell_sources_flow_test.dart` 7/7 及 01/02/03 场景证据，明确 10:22–10:25 2549 早期快照与 10:31 2550 整库测试且 analyze 有 21 条 `curly_braces` info 不可混作一次，最终验收数字待通知，其余口径不变 | 文档（本文件、`docs/versions/modu-ui-handoff/walkthroughs.md`、`docs/design/modu-ui-handoff/flutter-map.md` 第六节） | 更新阶段成果、快照与未核边界并保留 `README.md#阶段成果` 锚点，未改其他文件、原型、业务代码或依赖，未运行新命令、未联网、未提交 |
| 2026-12-26 | 正式全量验证收尾确认（2026-12-26 10:37:46–10:39:39，Windows，修完 21 条花括号后） | 以最终全量验证结果替换两轮旧数值与待通知描述，确定 README「阶段成果」为实际验证结果单一来源，验收标准第 2 项勾选，仅人工走查第 4 项保持未勾，版本状态保持「开发中」 | 文档（本文件、`docs/versions/modu-ui-handoff/walkthroughs.md`、`docs/design/modu-ui-handoff/flutter-map.md` 第六节） | 记录 305 个 Dart 文件 SHA-256 前后相同、`validate_flows.py` 退出 0、`flutter analyze --no-pub` 退出 0（`No issues found!`）、`flutter test --no-pub --reporter expanded` 退出 0（2550 通过、0 失败、9 跳过），明确两套试读文案、书源壳层 7 项与真实单行页头，保留未核边界与 `README.md#阶段成果` 锚点，未更新索引、原型或其他文件，未联网、未提交 |
