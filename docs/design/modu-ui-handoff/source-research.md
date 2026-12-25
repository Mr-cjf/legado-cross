# 从导入书源到读到正文

这份记录只做调研，材料来自固定版本 [LegadoTeam/legado @ 92c0a27](https://github.com/LegadoTeam/legado/commit/92c0a278fffcdef5d5d977711f85971592380c14) 的官方帮助与上游代码，以及墨读项目源码的静态核对，没有在真机或模拟器上做验收。文中行号对应仓库中的文件。官方帮助的可点链接为 [ruleHelp.md](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/assets/web/help/md/ruleHelp.md)、[jsHelp.md](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/assets/web/help/md/jsHelp.md)、[appHelp.md](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/assets/web/help/md/appHelp.md)。

## 同一书源的三种判断

拿到一份书源 JSON 后，工程会先后回答三个不同的问题。

### 登记成功

登记表示书源规则已解析并通过校验后写入书源库。用网络链接导入时会先把规则文件下载回来，登记本身不代表已经向目标站搜书或取正文。墨读可以下载书源链接、粘贴 JSON，也可以选择 UTF-8 编码的 .json 或 .txt 文件（[apps/reader/lib/features/reader/data/source_import_service.dart:110,242](../../../apps/reader/lib/features/reader/data/source_import_service.dart)）。一批里允许部分成功（[同文件:326-358](../../../apps/reader/lib/features/reader/data/source_import_service.dart)）。例子是一次导入两个条目，其中一个缺少合法的 bookSourceUrl，界面会报告另一条已保存、这一条未通过。

### 按配置能尝试哪些动作

导入完成后的对话框只挑出开关打开且 searchUrl 不为空的书源（[apps/reader/lib/features/reader/presentation/add_source_dialog.dart:74-75](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)）。真去搜索时还要有搜索列表规则（[apps/reader/lib/core/parser/source_parser.dart:34-57](../../../apps/reader/lib/core/parser/source_parser.dart)）。例子是某个源配了 searchUrl 却没写列表规则，它仍会出现在可选列表里，点搜索才在解析阶段失败。发现走另一条配置，exploreUrl 是每个源自己声明的分类 JSON 数组，只写标题不写地址的条目允许存在（[同文件:75-135](../../../apps/reader/lib/core/parser/source_parser.dart)），真正抓取某个分类仍要求它带地址并具备发现列表规则（[同文件:157-180](../../../apps/reader/lib/core/parser/source_parser.dart)）。墨读的解析引擎能读出这些分类并在这类规则齐备时尝试请求分类书单（[同文件:75-180](../../../apps/reader/lib/core/parser/source_parser.dart)），Flutter 工程目前尚无正式的发现浏览入口（当前交接样稿的发现页是离线演示，不等于 Flutter 已实现）。参考应用里站点需要登录时，登录验证在真正发起请求时处理，墨读目前暂无网页登录流程，登记和初筛也都不涉及登录。

### 哪些动作最近实际成功

能尝试只说明配置对上了，最近实际成功要看运行结果。墨读的搜索、发现、详情、目录、正文由解析层执行（[source_parser.dart](../../../apps/reader/lib/core/parser/source_parser.dart)），但界面和存储里没有为每个源保留“最近一次搜索或发现成功”的时间与结果。书源模型上的 lastUpdateTime 等字段来自源文件本身（[apps/reader/lib/core/models/book_source.dart:10-46](../../../apps/reader/lib/core/models/book_source.dart)），不能当作墨读跑通过这份书源的证据。工程里有检查服务会按关键词实际走一次搜索或发现（[apps/reader/lib/core/services/source_checker.dart:200-251](../../../apps/reader/lib/core/services/source_checker.dart)），它给出的是一次性结论，还不是日常书源列表上的成功标记。

还需要分开看「阅读」自己的声明。它的书源可选文本、音频、图片、下载、视频等类型（[apps/reader/lib/core/models/book_source.dart:51-60](../../../apps/reader/lib/core/models/book_source.dart) 也保存了对应字段），这只说明格式能够表达这些类型，不代表墨读已经支持这些媒体。声明式 JSON 规则、JS 单文件入口以及网页和登录相关能力，以官方帮助为准，见 [ruleHelp.md](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/assets/web/help/md/ruleHelp.md)、[jsHelp.md](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/assets/web/help/md/jsHelp.md)、[appHelp.md](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/assets/web/help/md/appHelp.md)。

「阅读」的书源管理还提供一整套维护入口，成功导入只落在这一步，校验可以单独执行，读者也可以直接尝试已配置的可用入口。书源可以由文件、链接或扫码等方式导入，导入前先预览，按源地址和更新日期区分新增、可更新与已有，也可以选择是否保留本地名称、分组、启用和发现设置。列表里能分组排序、批量开关、编辑、按需登录、调试和导出。校验可以指定到搜索或发现、详情、目录、正文等阶段，结果区分待检、通过、失败与无法检验，书源内容变更后需要重新检查。这些依据同版上游的 [ImportBookSourceDialog.kt](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/java/io/legado/app/ui/book/source/manage/ImportBookSourceDialog.kt#L198-L342)、[ImportBookSourceViewModel.kt](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/java/io/legado/app/ui/book/source/manage/ImportBookSourceViewModel.kt#L45-L192) 与 [CheckSourceService.kt](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/java/io/legado/app/service/CheckSourceService.kt#L160-L424) 的静态核对。

## 在「阅读」里找书

这一节只记录「阅读」中能看见的操作，依据官方帮助与该仓库源码的静态核对。发现入口按书源名或分组筛选，只有被允许发现并且配置了发现地址的书源会出现。展开一个源后，项目由源自己决定，可能是分类、排行、输入、切换、选择或操作，内容可能以文本、数组或动态方式生成，源内参数变化会影响结果。点进一个分类后得到的是这个源内可翻页的书籍列表。

常规搜书与发现相互独立。搜索范围可以选全部启用书源、若干分组或单个源，搜索中能够停止，也能缩小或放宽范围再查。同书名同作者的结果来自多个源时会合并成一条，并保留各自的来源。允许发现与启用书源是两个独立开关，关掉其中一个不会直接关掉另一个。发现和搜索指向同一本书时，后面共用同一个详情页。这些现象对应 [ruleHelp.md 的搜索与发现说明](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/assets/web/help/md/ruleHelp.md#L176-L211)、[BookSourceDao.kt](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/java/io/legado/app/data/dao/BookSourceDao.kt#L92-L156)、[SearchScope.kt](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/java/io/legado/app/ui/book/search/SearchScope.kt#L16-L150) 与 [SearchModel.kt](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/java/io/legado/app/model/webBook/SearchModel.kt#L56-L234)，以上均为静态证据，未做实机复现。

## 从详情读到正文

「阅读」对文本类书籍从详情进入阅读，详情里能看到来源、简介、目录等，未加入书架也可以临时阅读，现有依据里没有限时或限章的设定。退出这种临时阅读时通常会询问是否加入书架，加入后保留阅读进度，放弃则清理临时书。阅读中可以在可选来源之间切换，换源会尝试匹配原来所读的章节，两个源的目录存在差异时不保证定位精确。加载失败时可以刷新本章、另选章节或换源再试。图片、音频、视频和下载站有各自的内容形态与处理路径，不能一概套用文本阅读流程。这些依据同版上游的 [BookInfoViewModel.kt](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/java/io/legado/app/ui/book/info/BookInfoViewModel.kt#L231-L284)、[ReadBookActivity.kt](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/java/io/legado/app/ui/book/read/ReadBookActivity.kt#L3219-L3244) 与 [BookHelp.kt](https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/app/src/main/java/io/legado/app/help/book/BookHelp.kt#L828-L872) 的静态核对。

## 墨读已经能走通哪几步

下表比较当前 Flutter 工程、第一版离线旧稿与当前交接样稿。第一版离线旧稿位于仓库 `build/modu-preview/index.html`（不在交接目录内，已过时，仅作历史对比保留）；当前交接目录里的 `index.html` 是三端预览器，打开的是 `prototype/discovery.html`，已包含发现、跨源搜索与换源等离线演示。表中 `lib/...` 指仓库中的 `apps/reader/lib/...`，指向 Flutter 的链接目标为对应文件，链接文本中的行号沿用前面的引用格式；旧稿 `build/modu-preview/index.html` 的行号是历史记录，不是可点击链接。操作复现见 [README.md](./README.md)，离线实测记录见 [verification.md](./verification.md)；样稿演示不代表 Flutter 已实现，Flutter 现状与缺口见下方各行及 [flutter-map.md](./flutter-map.md)。

| 环节 | 当前 Flutter | 第一版离线旧稿（已过时，仅历史对比） | 当前交接样稿（离线演示） | 缺口与边界 |
| --- | --- | --- | --- | --- |
| 书源导入 | 支持书源链接、粘贴 JSON、选择 UTF-8 的 .json 或 .txt，批量可部分成功（[lib/features/reader/data/source_import_service.dart:110,242,326-358](../../../apps/reader/lib/features/reader/data/source_import_service.dart)） | 粘贴内容或选文件，保存名称、地址与开关，单个地址不合法就整批报错（旧稿 `build/modu-preview/index.html:842-864`） | 演示导入对话框、粘贴或选文件，并用三份虚构书源走首次导入、同址更新与混合批次；只做本地静态结构检查，不执行书源规则 | 旧稿不校验书源其余字段，Flutter 的文件 TXT 也按书源 JSON 解析 |
| 可搜书源 | 导入后按 enabled 与 searchUrl 初筛（[lib/features/reader/presentation/add_source_dialog.dart:74-75](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)） | 只有本地开关（旧稿 `build/modu-preview/index.html:866-868,972`） | 书源页分别控制「参与搜书」与「开启发现」，两个开关互不影响 | Flutter 初筛未检查列表规则 |
| 搜索 | 单源关键词搜索，需要 searchUrl 与搜索列表规则（[lib/core/parser/source_parser.dart:34-57](../../../apps/reader/lib/core/parser/source_parser.dart)），结果直接加入书架（[lib/features/reader/presentation/add_source_dialog.dart:246,275-298](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)） | 只在本地七本书中匹配书名、作者与题材（旧稿 `build/modu-preview/index.html:608,828-831`） | 跨源搜索《潮汐档案》，合并同书名同作者结果并选择一个来源进入详情 | 当前墨读没有跨源搜索聚合，搜索只针对所选单源 |
| 发现 | 解析 exploreUrl 的 JSON 数组，配置对应列表规则时可尝试请求分类书单（[lib/core/parser/source_parser.dart:75-180](../../../apps/reader/lib/core/parser/source_parser.dart)），尚无正式发现浏览入口 | 无 | 按书源浏览分类与书单，可筛选书源名或分组，进入详情后返回原书单 | 旧稿没有发现；Flutter 只有引擎能力与请求入口，尚无浏览界面 |
| 书架 | 同一书源地址与书址重复入架时去重（[lib/features/reader/data/reader_controller.dart:285-292](../../../apps/reader/lib/features/reader/data/reader_controller.dart)，[lib/features/reader/data/source_import_service.dart:421](../../../apps/reader/lib/features/reader/data/source_import_service.dart)） | 七本内置书（旧稿 `build/modu-preview/index.html:608,868`） | 临时阅读退出时可放弃并清理临时阅读，或加入书架后续读；重复加架不重复加入 | 上架去重只防重复加入，与搜索结果的跨源合并是两件事，后者在墨读尚未提供 |
| 开书阅读 | 打开后按需请求详情、目录与正文，再写缓存（[lib/features/reader/data/reader_content_repository.dart:116-164,172-209,235 起](../../../apps/reader/lib/features/reader/data/reader_content_repository.dart)） | 章节、进度与书签能交互，内容是本地示例（旧稿 `build/modu-preview/index.html:888-929`） | 详情可选择来源，阅读中切换来源保留当前章节与进度；内容为离线示例 | 旧稿阅读与书源无关 |

补充三处容易影响判断的核对结果。

1. 对话框每次从导入阶段打开（[apps/reader/lib/features/reader/presentation/add_source_dialog.dart:45](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)），底部保留导入和返回入口（[同文件:444-490](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)），要再次成功导入才会切到搜索阶段，没有可搜书源时停在提示（[同文件:592-596](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)）。即使这次没有新增可搜源，也会从已有可搜源里选第一个（[同文件:96-123](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)），因此可能默认选中旧源。同地址再次导入时，仓库按地址整体替换整条记录（[apps/reader/lib/core/persistence/file_book_source_repository.dart:545-546](../../../apps/reader/lib/core/persistence/file_book_source_repository.dart)），界面只有一句“相同地址会更新”（[apps/reader/lib/features/reader/presentation/add_source_dialog.dart:535](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)），导入前没有覆盖预览。新内容缺省的字段按默认值补齐（[apps/reader/lib/core/models/book_source.dart:96 起](../../../apps/reader/lib/core/models/book_source.dart)），可能把原来的开关、分组与排序重置。

2. 已上架的书打开时按记录里的书源地址取源（[apps/reader/lib/features/reader/data/reader_content_repository.dart:350-361](../../../apps/reader/lib/features/reader/data/reader_content_repository.dart)），这一步不看开关，停用书源不会阻止老书继续读。缓存又先于请求（[同文件:76-83,199-209](../../../apps/reader/lib/features/reader/data/reader_content_repository.dart)），书源被移除后，目录和目标章节若都已缓存仍能继续阅读，否则会提示重新添加原书源。更新书源不会自动清掉旧缓存，书架也没有换源迁移入口。

3. 默认规则引擎没有接入 JS 运行时：[apps/reader/lib/core/services/app_services.dart:116](../../../apps/reader/lib/core/services/app_services.dart) 直接构造 `DefaultRuleEngine()`（未注入 `JsEvaluator`），`@js:` / `<js>` 走 [apps/reader/lib/core/engine/default_rule_engine.dart:427-447](../../../apps/reader/lib/core/engine/default_rule_engine.dart) 的 `_evalJs` 并记录「当前未接入 JS 引擎」；JS 求值器只有桩实现（[apps/reader/lib/core/engine/js_evaluator.dart:44-47](../../../apps/reader/lib/core/engine/js_evaluator.dart) 的 `UnsupportedJsEvaluator`，`lib` 其他位置未 grep 到直接引用）。带 JS 的规则可能顺利导入，到执行搜索或正文时才失败，检查服务对纯 JS 书源也只报不可校验（[apps/reader/lib/core/services/source_checker.dart:200-210](../../../apps/reader/lib/core/services/source_checker.dart)），所以一次失败不足以把整个书源判死。当前墨读没有网页登录和媒体阅读，Agent 草案可用于验证链路，还不算日常管理入口。

## 当前交接样稿的四条路径

下面四条对应当前交接样稿的复现与验收路径。样稿已交付，并包含发现页按书源浏览分类书单、跨源搜索合并同书名同作者并选择来源、换源保留章节与进度等离线演示；图库漫画改版后又加入 `bookSourceType: 2` 的离线样例（`fixtures/04-tuku-comic.json` 与 `tukuComicSource`）：发现页 130 个分类组合、`{{page}}` 翻页、独立状态字段、纵向图文流阅读器（文字块 / 图片块、空章与坏图变体、布局权重三情况）。请按 [README.md](./README.md) 复现，以 [verification.md](./verification.md) 的实测记录区分已验证与待验证行为。以下不描述当前 Flutter 工程已有的能力：Flutter 目前尚无独立的发现浏览、跨源搜索聚合与换源入口，仍待开发。样稿不要求分组编辑和编辑书源，六 Tab 编辑器已在本轮删除，参考应用提供这些能力已在前面研究结论中记录。样稿里的 `@js:` 只作为数据形态保留（`ruleContent.content` 的 `String.raw` 文本、`tukuComicBlockSources` 的 `attr-js` 样例），不执行脚本、不发起网络请求。

| 场景 | 验收目标 |
| --- | --- |
| 没有明确书名 | 能按书源浏览分类与书单 |
| 有书名 | 能跨源搜索并在结果中选择来源 |
| 管理已有书源 | 重开能直接浏览或搜已有书源，单独控制是否参与搜书与是否显示在发现，两个开关互不影响 |
| 未入架阅读 | 退出时能选择保留进书架，或放弃并清理临时阅读 |

## 字段体系与交接稿实际覆盖

| 统计口径 | 数值或范围 |
|---|---|
| Legado 书源完整字段 | 35 个顶层字段 + 6 个规则对象 |
| 真实 tuku.cc S0 用到的顶层字段 | 18 个 |
| 改版前稿子实际用到的顶层字段 | 12–13 个；`ruleSearch` / `ruleExplore` 各 4 个子字段 |
| 改版前缺席的规则对象 | `ruleBookInfo` / `ruleToc` / `ruleContent` 及其几十个子字段（Wave 2–4 已补 `ruleContent.content` 与 `ruleBookInfo` 空对象） |
| 稿子曾有而需求未要求的界面能力 | 20 项（书源管理、分组、调试、编辑规则等），其中六 Tab 编辑器已在本轮删除 |

**需求说明的定位**：`docs/versions/multi-model-profiles-v2/` 下用户提供的 81 行文档把目标写成「多站点聚合阅读客户端，站点适配以外部规则文件（书源）形式下发」，首批站点 tuku.cc（漫画）。该文档未在当前工作树中找到（该目录下仅有 `README.md`，为「内嵌 dsh 多模型配置档案」需求，与此无关；全文 grep「多站点聚合 / 图文流模式 / 首批站点」仅命中本节）。界面清单只有搜索结果列表、发现/分类页、详情页、目录页、阅读页（文本模式 / 图文流模式）；功能能力 5 项（搜索 / 发现 / 详情 / 目录 / 正文），规则表达力 6 条（选择器语法、多值拼接、JS 后处理管道、URL 模板变量、请求态控制、容错），验收标准 5 条，并明确区分文本类与图片类书源。需求说明全文未提章节校验、换源、优先级/排序/评分、分类/标签/更新时间/字数/评分/是否完结、App 内编辑规则/实时调试/诊断、删除/更新/备份/分享/导出。

**三态区分**：`@js:` 在 `04-tuku-comic.json` 与 `tukuComicSource.ruleContent.content` 里只是数据形态，原型不执行脚本，仍是离线回放、没有真实网络请求；Flutter 侧默认规则引擎同样没有 JS 运行时：`AppServices` 在 [apps/reader/lib/core/services/app_services.dart:116](../../../apps/reader/lib/core/services/app_services.dart) 构造 `DefaultRuleEngine()` 未注入求值器，`@js:` 在 [apps/reader/lib/core/engine/default_rule_engine.dart:427-447](../../../apps/reader/lib/core/engine/default_rule_engine.dart) 只记「当前未接入 JS 引擎」，求值器接口仅有桩 [apps/reader/lib/core/engine/js_evaluator.dart:44-47](../../../apps/reader/lib/core/engine/js_evaluator.dart) 的 `UnsupportedJsEvaluator`。两侧目前都没有可执行的 JS 沙箱。
