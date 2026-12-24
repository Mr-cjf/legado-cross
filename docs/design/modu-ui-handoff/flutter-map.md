# 墨读 Flutter 现状交接（flutter-map）

页面 ID 用于查阅交接索引。Flutter 现状以 `apps/reader` 源码为准，录屏实测和原型路线分别见取证记录与设计稿。[取证记录](./verification.md#legado-真机录屏实测) · [原型路线](./visual-spec.md#11-录屏对应的三条路线)

## 一、真实 Shell 与装配

**入口与装配**
- [../../../apps/reader/lib/main.dart](../../../apps/reader/lib/main.dart) 的 `_BootstrapApp` 首帧回调后装配，`AppRuntime.create` 后创建 `FileReaderStorage.createDefault`、`ReaderController`、`SourceImportService`、`AgentIntegrationController`。`_ReaderRoot` 持 runtime 并于退出或 dispose 时关闭。
- [../../../apps/reader/lib/app/app_runtime.dart](../../../apps/reader/lib/app/app_runtime.dart) 的 `AppRuntime.create` 使用数据目录 `<应用支持目录>/agent_store/`，含 `sources.v1.json`、`cookies.v1.json`、`drafts.v1.json`、`tokens.v1.json`、`agent_host/`，书源仓库在 `FileBookSourceRepository.open` 打开（`:204`）。
- [../../../apps/reader/lib/features/reader/presentation/reader_shell.dart](../../../apps/reader/lib/features/reader/presentation/reader_shell.dart) 的 `ReaderApp`（`:17`）与 `ReaderShell`（`:54`）。无命名路由，用 `_readingBookId` 在书架与阅读页切换，含 `_restoreLastSession`（`:83`，自动续读一次）、`_openBook(book, restart)`（restart 重置进度）、`_closeBook` 与 `PopScope` 拦截返回。
- [../../../apps/reader/lib/features/reader/data/reader_controller.dart](../../../apps/reader/lib/features/reader/data/reader_controller.dart) 的 `ReaderController` 继承 `ChangeNotifier`，存储 key 为 `reader.shelf.v1`、`reader.progress.v1`、`reader.settings.v1`、`reader.lastBook.v1`，方法有 `load`、`addDemoBooks`、`reloadShelf`、`addBook`（同 id 返回 false）、`removeBook`、`markActive`、`saveProgress`（250ms 去抖）、`updateSettings`、`offlineChapterCount`。
- [../../../apps/reader/lib/core/services/app_services.dart](../../../apps/reader/lib/core/services/app_services.dart) 的 `AppServices` 聚合 repository、validator、ruleEngine、cookieStore、httpLogStore、httpClient、parser、debugger、checker、draftService。`createDefaultAppServices` 未注入 repository 时用内存仓库 `InMemoryBookSourceRepository`，正式文件仓库由 `AppRuntime` 注入。
- `SourceParser` 提供 `search`、`parseExploreUrl`、`parseExploreCategories`、`exploreBooks`、`bookInfo`、`toc`、`content`。`_parseBookList` 填充 `SearchBook.origin` 与 `originName`。[source_parser.dart](../../../apps/reader/lib/core/parser/source_parser.dart) · [parse_models.dart](../../../apps/reader/lib/core/parser/parse_models.dart)
- [../../../apps/reader/lib/features/reader/data/source_import_service.dart](../../../apps/reader/lib/features/reader/data/source_import_service.dart) 的 `SourceImportService` 提供 `importFromInput`、`importJsonText`、`pickAndImportFile`（文件上限 16 MiB）、`search`、`buildShelfBook`，异常为 `SourceImportException`、`SourceSearchException`。

**模型**
- [../../../apps/reader/lib/core/models/book_source.dart](../../../apps/reader/lib/core/models/book_source.dart) 的 `BookSource` 以 `bookSourceUrl` 为主键，`enabled`（`:63`）与 `enabledExplore`（`:64`）是两个独立布尔，`bookSourceType` 为 0 文本、1 音频、2 图片、3 文件、4 视频，另有 `bookSourceGroup`、`exploreUrl`、`searchUrl`、各规则对象、`loginUrl`、`loginUi` 与 `extra`。
- [../../../apps/reader/lib/features/reader/data/reader_models.dart](../../../apps/reader/lib/features/reader/data/reader_models.dart) 的 `BookshelfBook.networkId(sourceUrl, bookUrl)`（`:71`）生成 `net::$sourceUrl::$bookUrl`，`ReadingProgress` 记录 `chapterIndex`、`charOffset`、`chapterLength`、`chapterCount`，另有 `ChapterInfo`、`ChapterText`、`ShelfFilter`。

**持久化与缓存**
- [../../../apps/reader/lib/core/persistence/file_book_source_repository.dart](../../../apps/reader/lib/core/persistence/file_book_source_repository.dart) 的 `FileBookSourceRepository.open` 使用 envelope `schemaVersion:1`、`revision`、`sources`（`:82`），提供 `getAll/getByUrl/save/deleteByUrl/importJson/exportJson` 与条件写 `saveConditional/commitConditional/deleteByUrlConditional`。`importJson` 中同批次重复 `bookSourceUrl` 的后续项进入 `failures`（`:516`），已存在的同 url 直接覆盖（`:546`），返回 `ImportResult`、`ImportFailure`、`BookSourceValidationException`（见 [../../../apps/reader/lib/core/contracts/book_source_repository.dart](../../../apps/reader/lib/core/contracts/book_source_repository.dart)）。
- [../../../apps/reader/lib/core/impl/default_book_source_validator.dart](../../../apps/reader/lib/core/impl/default_book_source_validator.dart) 的 `DefaultBookSourceValidator` 校验 url 需 http/https、名称非空、类型范围，`searchUrl/exploreUrl/mainJs` 全空时给 warning。[../../../apps/reader/lib/core/codec/book_source_codec.dart](../../../apps/reader/lib/core/codec/book_source_codec.dart) 的 `BookSourceCodec.decodeRawList` 接受单对象或数组，非对象或非法 JSON 抛 `BookSourceFormatException`。
- [../../../apps/reader/lib/features/reader/data/reader_storage.dart](../../../apps/reader/lib/features/reader/data/reader_storage.dart) 含 `ReaderStorage`、`InMemoryReaderStorage`、`FileReaderStorage`（目录 `reader_store/`，有 `isDegraded`）。
- [../../../apps/reader/lib/features/reader/data/reader_content_repository.dart](../../../apps/reader/lib/features/reader/data/reader_content_repository.dart) 的 `ReaderContentRepository` 使用前缀 `reader.toc.v1.`、`reader.chapter.v1.`、`reader.cacheindex.v1.`。目录与缓存索引键按 `bookId` 区分，章节键另含 `#index`（`:35-44`）。提供 `loadToc/loadChapter/cachedChapterIndexes/clearBookCache`。`_requireSource` 按 `book.sourceUrl` 查仓库，书源被删抛 `ReaderLoadException`（`:358`）。

**组件与测试**
- 组件位于 [../../../apps/reader/lib/features/reader/presentation/](../../../apps/reader/lib/features/reader/presentation/) 目录，主要有 [shelf_page.dart](../../../apps/reader/lib/features/reader/presentation/shelf_page.dart) 的 `ShelfPage`，[shelf_components.dart](../../../apps/reader/lib/features/reader/presentation/shelf_components.dart) 的 `ShelfBookCard`、`ShelfContinueCard`、`ShelfFilterBar`、`ShelfSidebar`、`ShelfEmptyState`、`ShelfFilteredEmptyState`、`ShelfSplash`，[reader_page.dart](../../../apps/reader/lib/features/reader/presentation/reader_page.dart) 的 `ReaderPage`，[reader_toc_panel.dart](../../../apps/reader/lib/features/reader/presentation/reader_toc_panel.dart) 的 `ReaderTocPanel`，[reader_style_panel.dart](../../../apps/reader/lib/features/reader/presentation/reader_style_panel.dart)，[add_source_dialog.dart](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart) 的 `showAddSourceDialog`，[agent_integration_panel.dart](../../../apps/reader/lib/features/reader/presentation/agent_integration_panel.dart) 的 `AgentIntegrationPanel` 与 `showAgentIntegrationPanel`，[embedded_agent_gate.dart](../../../apps/reader/lib/features/reader/presentation/embedded_agent_gate.dart)，[draft_review_dialog.dart](../../../apps/reader/lib/features/reader/presentation/draft_review_dialog.dart)，[book_cover.dart](../../../apps/reader/lib/features/reader/presentation/book_cover.dart)。
- 测试位于 `apps/reader/test/`，相关文件有 [reader_widget_test.dart](../../../apps/reader/test/features/reader/reader_widget_test.dart)、[reader_controller_test.dart](../../../apps/reader/test/features/reader/reader_controller_test.dart)、[reader_models_test.dart](../../../apps/reader/test/features/reader/reader_models_test.dart)、[reader_storage_test.dart](../../../apps/reader/test/features/reader/reader_storage_test.dart)、[reader_content_repository_test.dart](../../../apps/reader/test/features/reader/reader_content_repository_test.dart)、[source_import_service_test.dart](../../../apps/reader/test/features/reader/source_import_service_test.dart)、[source_import_file_test.dart](../../../apps/reader/test/features/reader/source_import_file_test.dart)、[add_source_dialog_test.dart](../../../apps/reader/test/features/reader/add_source_dialog_test.dart)，解析测试 [explore_test.dart](../../../apps/reader/test/core/parser/explore_test.dart)、[search_test.dart](../../../apps/reader/test/core/parser/search_test.dart)、[book_info_test.dart](../../../apps/reader/test/core/parser/book_info_test.dart)、[toc_test.dart](../../../apps/reader/test/core/parser/toc_test.dart)，持久化与模型测试 [file_book_source_repository_test.dart](../../../apps/reader/test/core/persistence/file_book_source_repository_test.dart)、[book_source_validator_test.dart](../../../apps/reader/test/core/book_source_validator_test.dart)、[book_source_codec_test.dart](../../../apps/reader/test/core/book_source_codec_test.dart)。

## 二、逐视图现状与缺口

**VIEW-SHELF 书架**
已有网格、全部/在读/已读完筛选、桌面侧栏、继续阅读、演示书、添加书源、Agent 与更新入口，数据来自 `ReaderController`。书架内筛选只针对已收藏书籍，书源分组筛选、网络书来源展示、详情和换源入口待实现。设计的书架网格为三列。现有 `ShelfPage._buildContentSlivers` 按可用宽度计算列数（`shelf_page.dart:651-658`）。[shelf_page.dart](../../../apps/reader/lib/features/reader/presentation/shelf_page.dart)

- **书架移出入口（部分实现）**。现有 `ShelfBookCard` 菜单（`shelf_components.dart:374-386`）经 `ShelfPage._onRemove`（`shelf_page.dart:243`）确认后调用 `ReaderController.removeBook`（`reader_controller.dart:295`），清理进度、上次阅读记录和本地缓存。详情页 `BookDetailPage` 待新建，建议路径 `apps/reader/lib/features/reader/presentation/book_detail_page.dart`。以 `ReaderController.findBook`（`reader_controller.dart:100`）判断当前 `bookId` 是否在架，仅在在架时显示「移出书架」。确认后刷新详情的在架状态，同时撤掉书架列表的移出菜单项。[shelf_components.dart](../../../apps/reader/lib/features/reader/presentation/shelf_components.dart) · [reader_controller.dart](../../../apps/reader/lib/features/reader/data/reader_controller.dart)

**VIEW-DISCOVER 发现筛源**
- **分类入口每行三项（待实现）**。`SourceParser.parseExploreCategories`（`source_parser.dart:84`）解析 `exploreUrl`，已有 `ExploreLayout` 与 `ExploreCategory`（`parse_models.dart:45`、`:143`）。`DiscoverPage` 待新建，建议路径 `apps/reader/lib/features/reader/presentation/discover_page.dart`。按 `enabledExplore` 与有效分类筛源。仅含 `title` 的分隔项可作分组标题。有可请求 URL 的分类入口每行排三个，分组标题独占一行。[source_parser.dart](../../../apps/reader/lib/core/parser/source_parser.dart) · [parse_models.dart](../../../apps/reader/lib/core/parser/parse_models.dart)
- **发现书单滚动追加（待实现）**。`SourceParser.exploreBooks`（`source_parser.dart:258`）返回一页 `List<SearchBook>`，`ExploreCategory.pageUrl`（`parse_models.dart:176`）展开分类 URL 中的页码模板。`CategoryBookList` 待新建，建议路径 `apps/reader/lib/features/reader/presentation/category_book_list.dart`。首批和后续每批各显示三本。尾部标记距可视区约 `160px` 时触发一次追加，尾部提供可键盘操作的「加载更多」按钮，两者共用请求和忙碌状态。追加时保留滚动位置与焦点，播报「已显示 N / M 本」，末批显示「已显示全部 M 本」。现有分页方法未提供总数，`M` 的数据来源见第三节。[发现书单规范](./visual-spec.md#5-内容宽度与网格实测)

**VIEW-LIST 单源书单**
- **单列横向条目（待实现）**。在待新建的 `CategoryBookList` 中按 `SearchBook`（`parse_models.dart:5`）逐本渲染。封面占条目可用宽度约 `21%`，右侧依次显示标题、作者和简介。作者缺值留空，简介缺值显示「暂无简介」。有 `coverUrl` 时显示封面图，缺封面时可复用 `BookCover`（`book_cover.dart:43`）。打开详情时传递条目中的书名、封面、作者、简介、最新章、书籍 URL 与来源。[parse_models.dart](../../../apps/reader/lib/core/parser/parse_models.dart) · [book_cover.dart](../../../apps/reader/lib/features/reader/presentation/book_cover.dart) · [发现到详情](./visual-spec.md#发现到详情)

**VIEW-SEARCH 跨源搜书**
- **同书多源合并（待实现）**。`SourceImportService.search`（`source_import_service.dart:387`）用于导入弹窗的单源搜索。调试 WebSocket 的 `BookSearchSession._startSearch`（`ws_sessions.dart:279`）已按源并发，返回展开的逐源结果。`BookSearchPage` 待新建，建议路径 `apps/reader/lib/features/reader/presentation/book_search_page.dart`。沿用 `SourceParser.search`（`source_parser.dart:40`）执行单源查询，按书名与作者合并为一条，按 `SearchBook.origin` 对候选源去重。结果用三列网格，每条显示来源数，省略当前书源名。书源菜单发起搜索时传入源 ID 并显示通用搜索提示。加架仍以选定来源与书籍 URL 生成 `BookshelfBook.networkId`（`reader_models.dart:71`）。[source_import_service.dart](../../../apps/reader/lib/features/reader/data/source_import_service.dart) · [ws_sessions.dart](../../../apps/reader/lib/services/debug_ws/ws_sessions.dart) · [搜索与书源管理](./visual-spec.md#搜索与书源管理)

**VIEW-DETAIL 详情与选择来源**
- **详情空字段（待实现）**。在待新建的 `BookDetailPage` 使用 `SearchBook`（`parse_models.dart:5`）的封面与书名先行展示。`ruleBookInfo.name` 可用时调用 `SourceParser.bookInfo`（`source_parser.dart:297`）补齐有效字段。`ruleBookInfo` 为空时，封面与书名继续使用列表数据，「作者」「最新」等空字段保留标签，值留空。来源使用 `originName`，分组缺省为「未分组」。目录独立加载，复用 `ReaderContentRepository._fetchToc`（`reader_content_repository.dart:116`）已有的目录 URL 或书籍 URL 回退。底部提供阅读和按在架状态显示的加入或移出操作。[reader_content_repository.dart](../../../apps/reader/lib/features/reader/data/reader_content_repository.dart) · [发现到详情](./visual-spec.md#发现到详情)

**VIEW-READER 阅读及退出**
文本 `ReaderPage` 已有分页与滚动、目录、样式面板、键盘翻页、章节失败重试。`ReaderPage._handleBack`（`reader_page.dart:401`）保存进度后回调 `onBack`。`ReaderShell._openBook`（`reader_shell.dart:94`）沿用书架续读状态。试读退出、换源和媒体渲染待实现。[reader_page.dart](../../../apps/reader/lib/features/reader/presentation/reader_page.dart) · [reader_shell.dart](../../../apps/reader/lib/features/reader/presentation/reader_shell.dart)

- **图片阅读器工具栏六组（待实现）**。`ImageReaderPage` 待新建，建议路径 `apps/reader/lib/features/reader/presentation/image_reader_page.dart`。阅读入口按 `BookSource.bookSourceType`（`book_source.dart:60`，值 `2` 为图片）分流。`SourceParser.toc`（`source_parser.dart:448`）、`SourceParser.content`（`:593`）可供图片章节读取，`ContentResult.imageStyle`（`parse_models.dart:301`）保留图片样式。现有 `ReaderContentRepository._fetchChapter`（`reader_content_repository.dart:235`）产出 `ChapterText`，图片页数据与解码需要独立接入。[book_source.dart](../../../apps/reader/lib/core/models/book_source.dart) · [parse_models.dart](../../../apps/reader/lib/core/parser/parse_models.dart) · [图片阅读](./visual-spec.md#图片阅读)

| 工具组 | 实现要点与可复用位置 |
|---|---|
| 顶栏 | 返回、书名、换源、刷新、下载、更多。更多含「书籍详情」「夜读」「加入书架」，已在架时反映在架状态。返回和书名参考 `ReaderPage._buildTopBar`（`reader_page.dart:683`），加入复用 `ReaderController.addBook`（`reader_controller.dart:286`）。 |
| 元信息 | 显示卷名、章节 URL 与当前书源名称，点源名和顶栏「换源」打开同一入口。卷名与 URL 来自 `ChapterInfo`（`reader_models.dart:266`），源名来自 `BookSource.bookSourceName`（`book_source.dart:56`）。 |
| 亮度 | 左侧竖向滑杆，范围 `40–100%`，默认 `100%`，作用于图面。 |
| 四个圆形按钮 | 「缩小」「放大」「适合窗口」「本卷书签」，适屏还原缩放，以本卷为单位标记书签。 |
| 章节导航 | 「上一章」、卷进度、「下一章」，首尾按卷边界禁用。参考 `ReaderPage._buildBottomBar`（`reader_page.dart:756`）。 |
| 底栏 Dock | 「目录」「朗读」「界面」「设置」，图片书的「朗读」禁用。目录与界面可复用 `ReaderTocPanel`（`reader_toc_panel.dart:10`）与 `ReaderStylePanel`（`reader_style_panel.dart:10`）。 |

- **图片阅读器页脚与图面（待实现）**。在待新建的 `ImageReaderPage` 中纵向连续滚动，适屏时单页宽约为图面可用宽度的 `89%`。页脚显示卷名与本卷页进度，已知总页数时百分比保留一位小数，例如「第1卷」与「1/1 100.0%」。等待时显示「1/0 0.0%」，总页数未知时在分母标 `~`，百分比位置显示「进度未知」。`ReaderPage._buildScrollLayout`（`reader_page.dart:1021`）是文本滚动入口，图片进度按本卷页计算。[图片阅读](./visual-spec.md#图片阅读)

**VIEW-SOURCES 书源管理**

现有 `AgentIntegrationPanel` 有书源草案区域（`agent_integration_panel.dart:475`）。独立书源列表、分组、导出以及 `enabled` 和 `enabledExplore` 两个开关的管理入口待实现。[agent_integration_panel.dart](../../../apps/reader/lib/features/reader/presentation/agent_integration_panel.dart)

- **书源菜单（待实现）**。`BookSourcesPage` 待新建，建议路径 `apps/reader/lib/features/reader/presentation/book_sources_page.dart`。触屏长按、桌面右键与键盘菜单键或 `Shift+F10` 打开同一菜单，关闭时焦点归还当前书源条目。动作依次为「编辑」「置顶」「搜索」「刷新」「删除」。编辑进入六 Tab 表单，置顶可复用 `BookSource.customOrder`（`book_source.dart:62`），搜索传入源 ID，刷新可参考 `SourceChecker.check`（`source_checker.dart:115`），删除与保存分别复用 `FileBookSourceRepository.deleteByUrl`（`file_book_source_repository.dart:461`）和 `save`（`:342`）。[book_source.dart](../../../apps/reader/lib/core/models/book_source.dart) · [source_checker.dart](../../../apps/reader/lib/core/services/source_checker.dart)
- **书源编辑器六 Tab（待实现）**。`BookSourceEditor` 待新建，建议路径 `apps/reader/lib/features/reader/presentation/book_source_editor.dart`。六个 Tab 依次为「基本」「搜索」「发现」「详情」「目录」「正文」，共用一份草稿。规则字段分别为 `searchUrl` / `ruleSearch`、`exploreUrl` / `ruleExplore`、`ruleBookInfo`、`ruleToc`、`ruleContent`，基本 Tab 见下表。复用 `DefaultBookSourceValidator.validateJson`（`default_book_source_validator.dart:215`）检查格式与结构，表达式按文本保存，校验流程保持离线。固定显示「无法在离线预览中校验执行结果，规则将按文本保存」，检查通过后显示「格式与结构已检查」。校验失败时保留草稿，打开首个错误所在的 Tab 并聚焦错误字段。[book_source.dart](../../../apps/reader/lib/core/models/book_source.dart) · [default_book_source_validator.dart](../../../apps/reader/lib/core/impl/default_book_source_validator.dart) · [搜索与书源管理](./visual-spec.md#搜索与书源管理)

| 基本 Tab | `BookSource` 字段 |
|---|---|
| 源 URL、源名称、源分组、源注释 | `bookSourceUrl`、`bookSourceName`、`bookSourceGroup`、`bookSourceComment` |
| 登录 URL、登录 UI、登录检查 JS | `loginUrl`、`loginUi`、`loginCheckJs` |
| 封面解密、书籍 URL 正则、请求头 | `coverDecodeJs`、`bookUrlPattern`、`header` |
| 类型 | `bookSourceType` |
| 启用、发现、CookieJar | `enabled`、`enabledExplore`、`enabledCookieJar` |

**VIEW-IMPORT 导入与确认**
已有 `showAddSourceDialog`（`add_source_dialog.dart:11`）的两阶段输入和搜索流程、URL 下载、JSON 粘贴、文件导入、`SourceImportOutcome.summary` 反馈。`ImportResult` 区分成功和失败项目，可作确认页基础。缺口包括导入覆盖确认、按 `bookSourceType` 分类并提示可阅读性、缺 `searchUrl` 与分隔项的导入提示、复用已有书源的显式选择。导入失败的三类文案见第三节。[add_source_dialog.dart](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)

**Agent 接入（部分实现）**

`AgentIntegrationPanel`（`agent_integration_panel.dart:178`）的 `_buildStatusCard`（`:857`）已有 MCP 和调试 WebSocket 两行及重试。`ServiceHost` 分别暴露两服务的运行与错误（`service_host.dart:89-99`），`AgentIntegrationController.retry`（`agent_integration_controller.dart:494`）负责现有接入重试。六态模型待新建，建议放在 `apps/reader/lib/features/reader/application/agent_integration_controller.dart`。MCP（`127.0.0.1:1236/mcp`）、调试 WebSocket（`127.0.0.1:1235`）、Web 服务（`127.0.0.1:1234`）各自维护「未连接」「连接中」「已连接」「降级」「断线重连」「错误」。Web 服务展示行待新建，建议加在 `AgentIntegrationPanel`。设计示意固定显示「设计示意 · 未实际连接」。现有 Dart 源码有前两项端点默认值（`mcp_config.dart:4-6`、`debug_ws_config.dart:4-5`），Web 服务仍待实现，面板的监听状态不足以判定客户端已连接。[agent_integration_panel.dart](../../../apps/reader/lib/features/reader/presentation/agent_integration_panel.dart) · [agent_integration_controller.dart](../../../apps/reader/lib/features/reader/application/agent_integration_controller.dart) · [service_host.dart](../../../apps/reader/lib/app/service_host.dart)

**AI 流式（待实现）**

`AgentChatView`（`agent_chat_page.dart:52`）的 `_buildConversationArea`（`:591`）用 `buildChatItems`（`agent_chat_controller.dart:275`）渲染助手消息，在 `turnRunning` 时显示等待提示（`agent_chat_page.dart:680`）。现有 `AgentChatController.stopAndRestart`（`agent_chat_controller.dart:1050`）会重启宿主并丢失会话上下文。流式预览和状态区待新建，建议在 `apps/reader/lib/features/reader/presentation/agent_chat/agent_chat_page.dart` 的会话列加入，在 `apps/reader/lib/features/reader/application/agent_chat_controller.dart` 管理当前回合。实时预览置于 `role="log"` 播报范围之外并设 `aria-live="off"`，独立 `role="status"` 仅播报生成、停止、失败与完成等状态变化。Flutter 用独立的 `Semantics(liveRegion: true)` 状态节点，预览供主动浏览。生成时给「停止」，完成或停止时把已有的可读回复定稿一次。停止或失败时给「重试」，复用原提问并更新原回合。同轮取消与重试的宿主能力待实现。[agent_chat_page.dart](../../../apps/reader/lib/features/reader/presentation/agent_chat/agent_chat_page.dart) · [agent_chat_controller.dart](../../../apps/reader/lib/features/reader/application/agent_chat_controller.dart)

## 三、数据身份、错误状态与决策空白

- 书源身份是 `bookSourceUrl`，书架网络书身份是 `networkId(sourceUrl, bookUrl)`。进度与缓存按含来源的 `bookId` 区分，章节缓存键另含章节索引。换源若沿用 `bookId`，须清理或隔离旧源缓存。若生成新 `networkId`，须先匹配章节才可迁移进度。

**加载四态（部分实现）**

- **首屏整屏（已实现）**。`_BootstrapAppState.build`（`main.dart:145`）在启动期间渲染 `ShelfSplash`（`shelf_components.dart:1625`），整屏居中显示「正在打开你的书架…」及圆环。[main.dart](../../../apps/reader/lib/main.dart) · [shelf_components.dart](../../../apps/reader/lib/features/reader/presentation/shelf_components.dart)
- **区域圆环（部分实现）**。`_AddSourceDialogState._buildSearchStage`（`add_source_dialog.dart:727-748` 的等待分支）已有圆环配状态文字。共享组件 `RegionStatus` 待新建，建议路径 `apps/reader/lib/features/reader/presentation/region_status.dart`。按 `16×16px`、`2px` 描边、`--line` 底圈与 `--green` 活动弧、约 `0.8s` 一圈绘制，配 `12px` 状态文字。Web 内容容器设置 `aria-busy`，状态播报位于忙碌容器外，在 `prefers-reduced-motion` 下保持圆环静止。Flutter 可通过 `MediaQuery.disableAnimationsOf` 读取减少动态效果偏好，用语义状态节点播报。[add_source_dialog.dart](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)
- **内容内联加载（部分实现）**。`ReaderPage._buildTopBar`（`reader_page.dart:683-684`）已有原位章节加载提示。待新建的 `BookDetailPage` 独立加载目录，摘要显示「目录: 加载中...」，保留已显示的详情字段。发现追加也在尾部原位更新状态。[reader_page.dart](../../../apps/reader/lib/features/reader/presentation/reader_page.dart)
- **图片阅读纯文字（待实现）**。待新建的 `ImageReaderPage` 以居中文案「加载数据中...」作为唯一加载提示，保留页脚与可用的返回入口。[状态规范](./visual-spec.md#7-状态规范)

**失败三态（部分实现）**

- **区域失败（部分实现）**。`ReaderTocPanel._buildBody`（`reader_toc_panel.dart:153`）已有目录错误及重试，`ReaderContentRepository.loadToc`（`reader_content_repository.dart:58`）与 `loadChapter`（`:172`）已有缓存读取。待新建的 `RegionStatus` 提供原位说明与「重试」，保留输入、选择及可用内容。按实际缓存状态说明使用了哪份缓存或暂无可用缓存，重试同一查询或请求。[reader_toc_panel.dart](../../../apps/reader/lib/features/reader/presentation/reader_toc_panel.dart) · [reader_content_repository.dart](../../../apps/reader/lib/features/reader/data/reader_content_repository.dart)
- **图片阅读失败（待实现）**。待新建的 `ImageReaderPage` 在请求或解码失败时显示「图片加载失败」「重试」「返回」。重试同一卷、同一来源，重新进入纯文字加载态。读取成功且图片列表为空时，单独显示「本卷暂无可读图片」并提供回目录入口。[状态规范](./visual-spec.md#7-状态规范)
- **导入失败（部分实现）**。`SourceImportService.pickAndImportFile`（`source_import_service.dart:117`）、`downloadSourceJson`（`:259`）和 `_importJsonText`（`:294`）已有各入口的错误文案。`_AddSourceDialogState._submitImport`（`add_source_dialog.dart:125`）与 `_pickFile`（`:171`）呈现 `SourceImportException`（`source_import_service.dart:15`）信息。待在现有异常中补充类别并保留独立文案。格式失败说明 JSON 或书源结构问题，网络失败说明下载问题并提供重试，文件失败说明读取、大小或编码问题并可重新选文件。关闭选文件对话框沿用取消分支。[source_import_service.dart](../../../apps/reader/lib/features/reader/data/source_import_service.dart) · [add_source_dialog.dart](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)
- **空态（部分实现）**。`ShelfPage._buildContentSlivers`（`shelf_page.dart:605`）区分空书架与筛选无匹配，导入弹窗的搜书结果已有零结果提示（`add_source_dialog.dart:759-763`）。新页面在成功取得零项时进入空态，在请求、解析或解码失败时进入对应失败态。[shelf_page.dart](../../../apps/reader/lib/features/reader/presentation/shelf_page.dart) · [add_source_dialog.dart](../../../apps/reader/lib/features/reader/presentation/add_source_dialog.dart)

- 主要错误类型有 `BookSourceFormatException`、`BookSourceValidationException`、`SourceImportException`、`SourceSearchException`、`ReaderLoadException`（含 `canRetry`）、`BookSourceConflictException`、`BookSourceRevisionConflictException`、`AtomicStoreCorruptException`、`UnsupportedSchemaVersionException`。后两类定义在 [../../../apps/reader/lib/core/persistence/atomic_json_store.dart](../../../apps/reader/lib/core/persistence/atomic_json_store.dart)。
- 待裁决的实现口径包括发现源分页总数 `M` 的来源、末批判定及总数未知时的提示，同书名同作者的归一化和作者缺值时的合并规则，详情来源排序，书源「刷新」是可用性检查还是重载，换源后的身份和进度迁移，以及图片下载与卷书签的存储。Agent 接入需定义每项服务进入降级、断线重连的信号，AI 需确认宿主支持的同轮停止和重试协议。既有待定项还包括书源分组筛选、试读边界与退出落点、同批次重复项的导入确认。
- 当前无 JS 规则运行时（[../../../apps/reader/lib/core/engine/js_evaluator.dart](../../../apps/reader/lib/core/engine/js_evaluator.dart) 的 `UnsupportedJsEvaluator` 为占位）、无手动登录界面（`loginUrl/loginUi` 仅存在模型字段）、无媒体阅读渲染。静态导入只解析本地 JSON，不请求文件内 URL，真实源是否可用必须实测，不能靠导入成功承诺。

## 四、首个任务与建议改动

首个开发任务取自总 README，当前尚未实现。复用现有书源仓库与单源搜索，让读者关闭弹窗后直接从已有书源再次搜书。补测没有书源、已有可搜书源和全部停用三种情况。保留原导入入口，不将示例数据写入正式应用。`CASE-REUSE-EXISTING-SOURCE`（及 `flow-reuse-existing-source`）仅定位为「原型参考」，其离线示例行为不直接约束实现；Flutter 验收以本节为准，用例映射见下。

- 入口定位。书架页 `ShelfPage._onAddSource`（`shelf_page.dart:198-209`）调用 `showAddSourceDialog`（`add_source_dialog.dart:11`），传入 `controller` 与 `importService`。三处「添加书源」按钮走同一回调，分别是 `shelf_components.dart:977`（`ShelfSidebar`）、`:1471`（`ShelfEmptyState`）与 `shelf_page.dart:550`（单列布局头部操作区，空书架时可见）。无需改函数签名或加路由。
- 现状原因。`_AddSourceDialogState` 初始 `_stage = _Stage.input`（`add_source_dialog.dart:45`），只有导入完成后 `_applyImportOutcome`（`:96-123`）才从 `repository.getAll()` 过滤可搜书源并切到 `_Stage.search`。读者关闭弹窗再次打开时不会读取仓库中已有书源。
- 建议改动集中在 `add_source_dialog.dart`。`initState` 异步调用 `widget.importService.services.repository.getAll()`，沿用 `_isSearchable`（`enabled == true` 且 `searchUrl` 非空，`:74-75`）筛出可搜书源。有可用书源时直接进入 `_Stage.search` 并选中第一项，复用现有下拉与搜索结果流程。无可用书源时保持 `_Stage.input`，按决议 D3 区分三种空态（文案见下）。搜索阶段页脚已有「再导入一个」调用 `_backToInput`（`:478-482`），保留该入口，文件与粘贴导入流程不改。
- 空态文案（决议 D3）。三种互斥文案：仓库没有书源时为「还没有书源，请先导入书源。」；仓库非空且所有书源均停用时为「所有书源均已停用。请导入可用于搜书的书源。」；存在启用源但按 `enabled && searchUrl.trim().isNotEmpty` 过滤后为空（启用源缺少搜索地址）时为「已启用的书源缺少搜索地址。请导入可用于搜书的书源。」。判定顺序为：先判仓库为空，再判是否有 `enabled` 源，最后判启用源是否有搜索地址。读取失败单独列为异常场景（见下），不计入上述空态。真实导入后的新增可搜源优先规则沿用现有实现：由 `_applyImportOutcome`（`:96-123`）选中本次 `SourceImportOutcome` 中新增的可搜书源。
- 默认选中源规则（决议 D4）。弹窗打开时调用 `repository.getAll()`（[../../../apps/reader/lib/core/contracts/book_source_repository.dart](../../../apps/reader/lib/core/contracts/book_source_repository.dart) `:65-66` 约定按插入顺序返回），按插入顺序用 `enabled && searchUrl.trim().isNotEmpty` 过滤，选中第一条可搜源。未来用例的输入构造：把停用源放首位，其后放两条可搜源，断言默认选中第一条合格项（即第二条书源，首条停用被跳过）。
- 摘要不能失真。`_buildSearchStage`（`add_source_dialog.dart:583`）在 `:590` 无条件渲染 `_ImportSummaryBox`。`_ImportSummaryBox`（`:805`）在 `:840` 对空 `outcome` 回退「书源已导入。」。初始复用已有书源时 `_outcome` 为 null，会显示虚假摘要。建议只在 `_outcome != null` 时渲染摘要框，`:840` 的兜底只作防御或移除。`_backToInput`（`:310-323`）清空错误与搜索结果但未清 `_outcome`，回输入阶段时应设 `_outcome = null`。真实导入仍按 `_applyImportOutcome`（`:96-123`）用本次 `SourceImportOutcome` 显示 `summary` 与 `messages`。
- 初始化竞态。异步 `repository.getAll()` 返回后先判断 `mounted`，应用复用结果前确认 `_stage == _Stage.input`、`!_busy`、`_outcome == null`，即用户尚未开始或完成导入。读取失败单独列为异常场景：停在输入阶段，原有输入入口（从文件导入、粘贴 JSON、URL 下载）仍可用，不用复用结果覆盖进行中的导入或错误提示。
- 首个 Flutter 任务用例映射（原型参照，Flutter 验收以本节为准）。原型「按已有单源启动搜索」（`data-search-source=`；`data-source-search=` 是「参与搜书」开关，属于独立开关用例，不作为复用入口锚点）→ Flutter 打开 `showAddSourceDialog` 后读取 `repository.getAll()`，按 `enabled && searchUrl.trim().isNotEmpty` 过滤后进入单源搜索。原型快捷入口自动启用（`navigateSource(id,purpose)`）→ Flutter 验收停用源被过滤，不自动改变 `enabled`。原型示例导入（`data-action="sample-import"` / `confirmSample()`）→ Flutter 用内存仓库预置测试数据（`_pumpHost` 的 `initialJson`），不写入正式应用。未来测试需显式覆盖：关闭弹窗后重开仍能直接进入已有可搜源搜索、初始复用已有书源时不显示导入成功摘要、搜索阶段仍可点「再导入一个」回输入阶段、真实导入（文件或粘贴）仍正常并选中新增可搜源。
- 本任务范围。只恢复弹窗内已有单源搜索入口与空态提示，不实现发现页分类浏览、跨源并发与同书名作者合并。双开关管理页、发现页与跨源搜索留作后续，不作为前置。启停判断仍用 `enabled`，不混用 `enabledExplore`。不在正式应用预置示例数据，测试书源只写入内存仓库。
- 补测位置与三种情况。沿用 [add_source_dialog_test.dart](../../../apps/reader/test/features/reader/add_source_dialog_test.dart) 的 `_pumpHost`（`:55`，`createDefaultAppServices()` 用内存仓库，`initialJson` 经 `importJsonText` 预置，`_oldSourceJson` 在 `:17-20` 未写 `enabled`，`BookSource.fromJson` 默认 true，见 `book_source.dart:105`）。新增三条 widget 测试。没有书源，不传 `initialJson`，打开仍是输入阶段，「从文件导入」与「导入书源」可用。已有可搜书源，预置 `_oldSourceJson`，打开直接是「搜索并加入书架」，搜索书源为旧书源，不出现输入表单，不显示「书源已导入。」等摘要，点「再导入一个」可回输入阶段。全部停用，预置显式 `"enabled":false` 且 `searchUrl` 非空的书源，打开停在输入阶段并给停用提示（「所有书源均已停用。请导入可用于搜书的书源。」），不进空搜索页；另补一条存在启用源但 `searchUrl` 为空或空白字符串的用例，核对第三种空态文案（「已启用的书源缺少搜索地址。请导入可用于搜书的书源。」）。
- 摘要与竞态回归。补一条已有可搜书源直接搜索后再走「从文件导入」或粘贴导入的用例，断言只显示本次的 `SourceImportOutcome.summary` 与消息，不出现「书源已导入。」回退文案，回输入阶段不残留旧摘要（`_outcome` 清理主要靠代码检查）。竞态用例可给 `_pumpHost` 加可选 repository 注入（`createDefaultAppServices(repository: ...)` 已支持），用延迟 `getAll` 的假仓库验证复用结果不覆盖已开始的导入，弹窗销毁后读取完成不抛异常。
- 受影响的现有用例。`add_source_dialog_test.dart` 的 `:239`「文件导入部分成功时展示摘要并选中新增的可搜索书源」与 `:421`「原粘贴入口仍可导入 JSON 并选中新增书源」都预置 `_oldSourceJson` 并从输入阶段开始，可先点「再导入一个」回输入阶段或拆分用例。[reader_widget_test.dart](../../../apps/reader/test/features/reader/reader_widget_test.dart) 的 `:211` 覆盖空输入与非法内容的错误提示。
- 验证方式。在 `apps/reader` 目录运行 `flutter test test/features/reader/add_source_dialog_test.dart` 与 `flutter test test/features/reader/reader_widget_test.dart`，改动后再运行 `flutter analyze`。本文未执行这些命令。
