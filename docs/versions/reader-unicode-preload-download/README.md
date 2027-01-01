# reader-unicode-preload-download：正文乱码修复、章节预加载与整本下载

| 字段 | 内容 |
| --- | --- |
| 需求标识 | reader-unicode-preload-download |
| 需求名称 | 正文乱码修复（字面 `\uXXXX` 解码与 HTML 清洗顺序修正）、章节预加载（0–24 可调）与整本下载（Android 前台服务保活） |
| 绑定功能分支 | `dsh-4b163297-f5d5` |
| 目标合并分支 | main |
| 需求状态 | 开发中（正文修复、章节预加载、整本下载 Dart 侧与 UI 已实现，本地 `flutter analyze --no-pub` 0 issue、全量 `flutter test --no-pub --concurrency=4` 4638 通过 / 0 失败 / 14 跳过；Android 前台服务壳 `ReaderDownloadService` / `ReaderDownloadChannel`、manifest 权限与通知图标已实现但**未编译、未实机**；六端构建与真机未做；按 main 上 fcf9b3a 门禁政策（删除 Flutter 测试代码），测试文件改动不随 PR 提交；文档同步完成） |
| 创建日期 | 2027-01-01 |
| 更新日期 | 2027-01-02（本轮扩展由 reader-body-json-residue 承接，见变更记录末行） |

## 背景与目标

阅读链路上有三类影响体验的问题：

- **正文乱码与标签残留**：部分书源接口把正文以 JSON 字符串二次下发（或转义未还原），客户端拿到的正文字面上就是 `\u53ea\u3002`、`\u003cbr\u003e` 这类**字面** `\uXXXX` 序列，阅读时直接显示为乱码；`HtmlFormatter.format` 原本先剥标签再解实体，`&lt;br /&gt;` 这类编码标签即使解码也已经是「剥完标签之后」，会以字面及 `<br />` 文本残留。
- **翻页等待**：阅读时只加载当前章，翻到下一章需等待联网抓取，缺少可控的后台预加载。
- **无整本下载**：用户无法一次把目录全部章节缓存到本地离线阅读；Android 上没有前台服务保活，切后台时下载容易被系统回收。

目标（分支 `dsh-4b163297-f5d5`）：

1. 修复正文乱码：字面 `\uXXXX` / `\u{...}` 转义解码（含代理对合并、有界 2 轮、孤立代理保留），在正文链、图文块、缓存读回、块文本 4 处挂载；`HtmlFormatter` 改为「先解实体再剥标签」，保持 `&amp;lt;` → `&lt;` 的单次解码契约。
2. 章节预加载：读完当前章后后台预加载后续章节，默认 1 章，设置可调 0–24（0 = 关闭）；复用现有章节缓存持久化，按 bookId 串行、in-flight 去重、跳过已缓存，并与整本下载互斥。
3. 整本下载：目录全部章节逐章缓存，已缓存章节自动跳过；支持开始 / 暂停 / 继续 / 取消与进度；每本书状态持久化到 `reader.download.state.v1.<bookId>`；启动恢复时 `running → paused`；Android 走前台服务保活（`legado/reader_download` 通道），其他端为应用内调度。
4. 全平台：Flutter 单工程 `apps/reader`（Android / iOS / Windows / macOS / Linux / HarmonyOS 共用代码）。

## 交付范围

**本分支包含：**

- **正文乱码修复**
  - `apps/reader/lib/core/parser/unicode_escapes.dart`：新增 `decodeUnicodeEscapes(String input, {int maxPasses = 2})`——只解码字面 `\uXXXX`（4 位十六进制，大小写不限）与 `\u{1-6 位十六进制}`；高/低代理对合并为一个码点，孤立代理与超出 Unicode 范围的原样保留；`\\` 成对反斜杠整体不当作转义起点；`\n`、`\t`、`\"` 等其它转义不动；最多迭代 2 轮，某轮无变化即停止，对正常正文是恒等变换、可重复调用（`decodeUnicodeEscapes` 在 `:53`，有界轮次 `:57-61`，代理对 `:212-220`，`\u{...}` `:229`）。本轮（[reader-body-json-residue](../reader-body-json-residue/README.md)）已扩展：新增 `decodeJsonStringEscapes`（`:80`，单趟 8 种 JSON 转义 `\/` `\"` `\\` `\n` `\r` `\t` `\b` `\f`）与 `normalizeEscapedBody`（`:129`，仅当文本含 `\/` 或 `\"` 时先解 JSON 转义再解 `\uXXXX`），边界见新文档。
  - 4 处挂载（本轮已统一收敛为 `normalizeBodyText`，`body_text_normalizer.dart:20`，见 [reader-body-json-residue](../reader-body-json-residue/README.md)）：正文文本链 `SourceParser._formatContentHtml`（`source_parser.dart:4103`，由 `:2206` 调用）、图文/块路径 `SourceParser._finalizeChapterBlocks`（`source_parser.dart:2465`，不再重复解码）、文字块规范化 `content_block_extractor.dart:310`（`_normalizeBlockText`，`:315` 调 `normalizeBodyText`）、缓存读回 `reader_content_repository.dart:457`（`_readStoredChapter` 正文，`:484`）与 `:511`（`_decodeBlockTexts` 块文本，`:520`）。
  - `apps/reader/lib/core/parser/html_formatter.dart`：处理顺序改为「空白/不可见实体预处理 → 单次实体解码（`:85`）→ 剥标签（`:89`）→ 折叠空白」（`_format` `:67`），实体解码出的真实标签（`&lt;br /&gt;` → `<br />`）按标签语义分段或删除；`&amp;lt;` 一次解码只得到 `&lt;`，保持单次解码契约。
- **章节预加载**
  - `ReaderSettings.preloadChapterCount`（`reader_settings.dart:262`）：默认 `defaultPreloadChapterCount = 1`，范围 `minPreloadChapterCount = 0` / `maxPreloadChapterCount = 24`（`:221-223`），`copyWith` 与 `fromJson` 均按 0–24 夹紧（`:320-321`、`:396-399`），随设置 JSON 持久化（键 `preloadChapterCount`，`:338`）。
  - `ReaderContentRepository.prefetchAfter`（`reader_content_repository.dart:658`）：按 bookId 串行队列（`:688` `_runPrefetchTask`）、待处理章节去重、已缓存章节跳过（`cachedChapterIndexes`）、前台与预取共享在途请求（`_chapterInflight`）；下载运行中跳过（`isDownloadingBook` 钩子，`:109`）；清理缓存推进队列版本，中止旧预取（`clearBookCache`，`:815`）。
  - `ReaderController.prefetchAfter`（`reader_controller.dart:285`）：读取 `preloadChapterCount`（0 = 关闭），跳过下载中的书；阅读页在章节加载成功后以 `unawaited` 触发（`reader_page.dart:618`）。
  - 设置页「外观与阅读」新增「预加载章数」行（-/+ 步进，0 显示「关闭」），见 [视觉规范](../../design/modu-ui-handoff/visual-spec.md) §16.7。
- **整本下载**
  - 新增 `apps/reader/lib/services/reader_download/`：`reader_download_models.dart`（状态 `idle / running / paused / completed / completedWithErrors / cancelled / failed`、进度 `total / done / currentIndex / errorCount`、`normalizedForRestore` 把 `running → paused`）、`reader_download_store.dart`（每本书一个键 `reader.download.state.v1.<bookId>`，损坏容忍）、`reader_download_manager.dart`（`start / pause / resume / cancel / restore`，按书串行逐章，已缓存跳过，单章失败计数继续）、`reader_download_bridge.dart`（`MethodChannel('legado/reader_download')`：`startForeground` / `updateProgress` / `stop`，仅 Android 生效、错误吞掉不影响下载）。
  - UI 与接线：`reader_download_sheet.dart` 下载面板；阅读页顶栏下载按钮（文本模式，`reader_page.dart:2200-2208`）、图文更多菜单「下载」项（`reader_page.dart:2426-2435`）、详情页「下载整本」按钮（`book_detail_page.dart:1213-1219`）；壳层 `_downloadCallback` / `_openDownloadSheet`（`reader_shell.dart:473-481`）把入口接到面板；`main.dart` 创建全应用单例管理器（`:106`），把 `manager.isDownloading` 接到 `controller.downloadRunning` 与 `content.isDownloadingBook`（`:111-112`），首帧后恢复下载状态（`_initDownload`，`:375`）。
  - Android 前台服务保活（`legado/reader_download` 通道）：`android/app/src/main/kotlin/dev/example/legado_cross/ReaderDownloadService.kt`（前台服务 `:25`、通知渠道 `reader_download`、`start` `:185` / `updateProgress` `:194` / `stop` `:203` / `stopAll` `:211`）、`ReaderDownloadChannel.kt`（通道处理 `:36`、Android 13+ 通知权限请求 `:74`）、`MainActivity.kt` 注册通道（`:66-70`）与销毁时 `stopAll`（`:85`）＋ `AndroidManifest.xml` 权限 `FOREGROUND_SERVICE` / `FOREGROUND_SERVICE_DATA_SYNC` / `POST_NOTIFICATIONS` 与服务组件 `.ReaderDownloadService`（`foregroundServiceType="dataSync"`）＋ 通知小图标 `res/drawable/ic_reader_download.xml`。**原生改动已落地但未编译、未实机**（见「依赖与待确认事项」）。
- **测试**
  - 新增：`test/core/parser/unicode_escapes_test.dart`（13 项，本轮扩至 24 项）、`test/core/parser/json_content_extractor_test.dart`（14 项，本轮 reader-body-json-residue 新增）、`test/features/reader/reader_prefetch_trigger_test.dart`（2 项）、`test/features/reader/reader_download_entry_test.dart`（5 项）、`reader_download_sheet_test.dart`（7 项）、`reader_download_wiring_test.dart`（3 项）、`test/services/reader_download/`（`reader_download_bridge_test` 5 项、`reader_download_manager_test` 21 项、`reader_download_models_test` 7 项、`reader_download_store_test` 9 项）。
  - 修改：`test/core/parser/{html_formatter_test,content_test,content_blocks_test,content_source_blocks_test}.dart`、`test/features/reader/{reader_content_repository_test,reader_controller_test,reader_settings_test,settings_preferences_test,settings_route_test}.dart`；本轮（reader-body-json-residue）在此基础上更新 `unicode_escapes_test.dart`、`content_test.dart`、`content_blocks_test.dart`、`content_source_blocks_test.dart`、`reader_content_repository_test.dart`，并新增 `json_content_extractor_test.dart`。
- **文档**：本文件、[版本索引](../README.md) 登记、[视觉规范](../../design/modu-ui-handoff/visual-spec.md) §16.7（下载入口、下载面板、设置「预加载章数」行）、[平台矩阵](../../platform-matrix.md) 验收状态。

**明确排除：**

- **`@js:` 正文后处理截断不在本期修复**，登记为已知限制（不在本分支处理，后续需求单独立项）。
- 本轮（[reader-body-json-residue](../reader-body-json-residue/README.md)）已扩展：新增 JSON 字符串转义解码（`\/`、`\"`、`\\`、`\n`、`\r`、`\t`、`\b`、`\f`，仅当文本含 `\/` 或 `\"` 时触发）与内联 JSON 片段 `content` 字段提取；原「只解字面 `\uXXXX`、不处理其它转义」的限制已被该需求取代，其余排除项不变。
- 不改业务数据模型与既有章节缓存 schema（继续使用 v2 缓存键）。
- 不做原生侧下载：下载调度与缓存写入都在 Dart 侧，Android 前台服务只保活与展示通知；进程被杀即停止，恢复后按已缓存跳过续传。
- 不改 Web 原型（`docs/design/modu-ui-handoff/prototype/` 不新增下载面板与预加载设置项），只回写视觉规范。
- 不涉及版本号、`updates/preview.json`、CI 与发布流程；真机、真实站点联网与 Android 壳构建验收不在本轮完成。

## 功能与行为

### 正文乱码修复

- 书源把正文当 JSON 字符串二次下发时，客户端拿到的字面 `\uXXXX` 在进入正文规范化前先解码；`\u003cbr\u003e` 解码出 `<br>` 后由同一套 HTML 清洗分段，不再残留字面标签文本。
- 解码边界：`\u0041` → `A`；`\uD83D\uDE00` → 😀（代理对合并）；孤立高/低代理原样保留（不替换为 U+FFFD）；`\u{1F600}` → 😀，超出 `0x10FFFF` 或落在代理区的原样保留；`\\u0041` 整体保持原样；`\n`、`\t`、`\"` 等其它转义不动；最多 2 轮（`\u005cu0041` 第一轮得 `\u0041`，第二轮得 `A`），某轮无变化立即停止，重复调用结果不变。本轮（[reader-body-json-residue](../reader-body-json-residue/README.md)）扩展：组合入口 `normalizeEscapedBody` 在文本含 `\/` 或 `\"` 时先解 JSON 字符串转义再解 `\uXXXX`（单次、非幂等；`\\u0041` 在该触发路径下经 JSON 解码为字面 `\u0041` 后再解为 `A`，最多两层）；不含触发特征时 `C:\new`、`D:\temp` 等 Windows 路径原样保留。
- 4 处挂载已统一收敛为 `normalizeBodyText`（`body_text_normalizer.dart:20`：内联 JSON 片段提取 → 转义解码 → HTML 清洗），保证同一章在「解析 → 图文块 → 写缓存 → 读缓存 → 块文本」任一路径拿到的正文都不含字面转义与 JSON 字段残留；新缓存写入时带 `escapesNormalized: true` 标记、读回不再二次解码（`decodeJsonStringEscapes` 非幂等），旧缓存（无标记）一次性提取+解码兜底、缓存文件不改写；详见 [reader-body-json-residue](../reader-body-json-residue/README.md)。
- `HtmlFormatter` 先解实体再剥标签：`&lt;br /&gt;` 解码后的 `<br />` 被删除并分段；`a &lt; b` 解码出的 `<` 不是标签，按纯文本比较符保留；`&amp;lt;` 仍只解一层。
- 旧缓存读回时同样解码：升级前把未还原转义的正文写进 `reader.chapter.v2.<bookId>#<index>` 的缓存，读回后仍可正常显示，无需清缓存。

### 章节预加载

- 读完当前章（正文加载成功）后后台预加载后续章节，默认 1 章（下一章）；用户在「设置 → 外观与阅读 → 预加载章数」里用 -/+ 在 0–24 间调整，0 显示「关闭」；修改立即写回设置并持久化，下次读完当前章后生效。
- 预加载复用现有章节缓存：抓取结果写入 `reader.chapter.v2.<bookId>#<index>` 并在 `reader.cacheindex.v2.<bookId>` 登记，因此预取过的章节下次打开与整本下载都视为「已缓存」。
- 调度规则：按 bookId 串行（同一本书同时只跑一个预取任务，新任务排队）；已排队/进行中的章节去重；已经缓存的章节直接跳过；前台加载与后台预取共享同一在途请求，同一章不会重复抓取；单章失败静默跳过并继续后续章节，不弹错、不抛错。
- 互斥：整本下载运行中（`running`）时跳过该书预加载，后续章节交给下载；暂停/完成/取消/失败后预加载恢复（继续下载时会自动跳过已缓存章节）。
- 清理缓存（`clearBookCache`）推进缓存版本并中止在途预取，清理前发起的抓取不能把旧正文与索引写回缓存。
- 演示书（正文内置）不触发预加载。

### 整本下载

- 入口：文本阅读页顶栏「下载整本」按钮、图文阅读页「更多」菜单「下载」项、详情页「下载整本」按钮；三者都打开底部下载面板（`showReaderDownloadSheet`）。未注入下载管理器（如离线/测试组装）时不显示任何下载入口。
- 面板：显示书名、状态（未开始 / 下载中 / 已暂停 / 下载完成 / 下载完成（有失败章节）/ 已取消 / 下载失败）、百分比、当前章序号、进度条、「已缓存 done/total 章」与「失败章节：N」，并提供开始 / 暂停 / 继续 / 取消（按状态启用）。
- 下载行为：目录加载后以 `toc.length` 为总章数，逐章串行抓取；每章抓取前查 `cachedChapterIndexes`，已缓存章节直接跳过（不抓取、不重复写缓存）；`done` 为目录范围内已缓存章节数；单章抓取失败只递增 `errorCount` 并继续；全部章节跑完且无失败记 `completed`，有失败记 `completedWithErrors`（已缓存章节保留，可再次开始补齐）；目录加载失败等任务级失败记 `failed`。
- 暂停 / 继续 / 取消：暂停与取消只停调度，**在飞请求无法中止**（`SourceHttpClient` 无 cancel）；暂停后可继续，从第一个未缓存章节接着抓；取消把状态置 `cancelled`，已缓存章节保留（不清理缓存）；`start` 在 `paused` 上等价于继续，在终态后等价于重新开始（`errorCount` 清零）。
- 状态持久化：每本书一个键 `reader.download.state.v1.<bookId>`（内容含 `schemaVersion`、`bookId`、`status`、`total`、`done`、`currentIndex`、`errorCount`、`updatedAt`），写入与解析失败均不影响下载；键里的 bookId 与内容不一致视为损坏。
- 启动恢复：存储中的 `running` 恢复为 `paused` 并写回（不自动联网抓取，等用户手动继续）；已有运行中内存状态的书不被磁盘覆盖；`paused` / `failed` 可继续（`resume`），`completed` / `completedWithErrors` / `cancelled` 不再续跑。
- Android 前台服务：下载启动时经 `legado/reader_download` 通道 `startForeground`（入参 `bookId`、`title`、`total`），每章后 `updateProgress`（`done`），暂停 / 取消 / 完成 / 失败时 `stop`。原生未接入、通道不可用或平台报错一律吞掉，只影响通知展示，不影响下载调度。
- 其他端（iOS / Windows / macOS / Linux / HarmonyOS）：同一套 Dart 调度在应用内运行，`ReaderDownloadBridge.isSupported` 仅 Android 为真，其他平台桥调用为空操作。

## 实现落点

| 模块 | 文件 | 关键锚点 |
| --- | --- | --- |
| 转义解码 | `apps/reader/lib/core/parser/unicode_escapes.dart` | `decodeUnicodeEscapes` `:53`（代理对 `:212-220`、`\u{...}` `:229`、有界轮次 `:57-61`）；本轮新增 `decodeJsonStringEscapes` `:80`、`normalizeEscapedBody` `:129`（见 [reader-body-json-residue](../reader-body-json-residue/README.md)） |
| 正文文本链 | `apps/reader/lib/core/parser/source_parser.dart` | `_formatContentHtml` `:4103`（规则收敛在 `normalizeBodyText`）；调用点 `:2206`（分页/多段按页规范化后合并） |
| 图文块 | `apps/reader/lib/core/parser/source_parser.dart` | `_finalizeChapterBlocks` `:2465`（块文本已单次规范化，不再重复解码） |
| 块文本 | `apps/reader/lib/core/parser/content_block_extractor.dart` | `_normalizeBlockText` `:310`（`:315` 调 `normalizeBodyText`） |
| 缓存读回 | `apps/reader/lib/features/reader/data/reader_content_repository.dart` | 正文 `_readStoredChapter` `:457`（旧缓存兜底 `:484`）；块文本 `_decodeBlockTexts` `:511`（`:520`）；新缓存写入 `escapesNormalized: true` `:613` |
| HTML 清洗顺序 | `apps/reader/lib/core/parser/html_formatter.dart` | 实体解码 `:85`、剥标签 `:89`（均在 `_format` `:67` 内） |
| 统一规范化入口 | `apps/reader/lib/core/parser/body_text_normalizer.dart`、`json_content_extractor.dart` | `normalizeBodyText` `:20`；`extractJsonContentField` `:38`（本轮 reader-body-json-residue 新增） |
| 预加载设置 | `apps/reader/lib/features/reader/data/reader_settings.dart` | 常量 `:221-223`、字段 `:262`、`copyWith` `:320`、`toJson` `:338`、`fromJson` `:396` |
| 预加载调度 | `apps/reader/lib/features/reader/data/reader_content_repository.dart` | `isDownloadingBook` `:109`、缓存键 `:120-135`、`prefetchAfter` `:658`、`_runPrefetchTask` `:688`、`cachedChapterIndexes` `:753`、`clearBookCache` `:815` |
| 预加载接线 | `apps/reader/lib/features/reader/data/reader_controller.dart` / `reader_page.dart` | `downloadRunning` `:277`、`prefetchAfter` `:285`；阅读页触发 `reader_page.dart:618` |
| 预加载设置行 | `apps/reader/lib/features/reader/presentation/settings_preferences_section.dart` | `_PreloadChaptersRow` `:479`（行内组装 `:224-236`） |
| 下载模型 | `apps/reader/lib/services/reader_download/reader_download_models.dart` | 状态枚举 `:8`、`ReaderDownloadProgress` `:51`、`normalizedForRestore` `:103` |
| 下载存储 | `apps/reader/lib/services/reader_download/reader_download_store.dart` | `keyPrefix` `:20`、`load/save/remove` |
| 下载管理 | `apps/reader/lib/services/reader_download/reader_download_manager.dart` | `isDownloading` `:90`、`start` `:108`、`pause` `:139`、`resume` `:159`、`cancel` `:183`、`restore` `:206` |
| 平台桥 | `apps/reader/lib/services/reader_download/reader_download_bridge.dart` | 通道 `kReaderDownloadChannelName` `:12`、`isSupported` `:36`、`startForeground` `:39` / `updateProgress` `:52` / `stop` `:67` |
| Android 原生保活 | `android/app/src/main/kotlin/dev/example/legado_cross/ReaderDownloadService.kt`、`ReaderDownloadChannel.kt`、`MainActivity.kt`、`AndroidManifest.xml` | 服务类 `:25`、任务表与 `start/updateProgress/stop/stopAll` `:185/:194/:203/:211`；通道处理 `:36`；通道注册 `MainActivity.kt:66-70`；服务声明与三项权限 `AndroidManifest.xml:5-9`、`:47-51` |
| 下载面板 | `apps/reader/lib/features/reader/presentation/reader_download_sheet.dart` | `showReaderDownloadSheet` `:18`、`ReaderDownloadSheet` `:44` |
| 下载入口 | `reader_page.dart` / `book_detail_page.dart` / `reader_shell.dart` | 顶栏按钮 `reader_page.dart:2200-2208`、图文菜单 `:2426-2435`、详情页按钮 `book_detail_page.dart:1213-1219`；壳层回调 `reader_shell.dart:473-481` |
| 启动接线与恢复 | `apps/reader/lib/main.dart` | 管理器创建 `:106`、互斥标记 `:111-112`、首帧恢复 `_initDownload` `:375` |

## 平台矩阵（乱码修复 / 预加载 / 整本下载）

| 端 | 能力 | 验证状态 |
| --- | --- | --- |
| Android | 乱码修复、预加载、整本下载与前台服务保活（`legado/reader_download` 通道） | ⚠️ 部分验证（Dart 侧实现与 widget/单元测试在本机通过；**原生 Kotlin 服务与通道已实现，但未编译、未实机**） |
| iOS | 乱码修复、预加载、整本下载（应用内调度，无前台服务） | ⬜ 待验证（共用 Dart 实现与单测通过；本机无 Xcode/设备，未构建） |
| Windows | 同上 | ⬜ 待验证（共用 Dart 实现与单测通过；未构建、未实机） |
| macOS | 同上 | ⬜ 待验证（共用 Dart 实现与单测通过；本机无 macOS 工具链） |
| Linux | 同上 | ⬜ 待验证（共用 Dart 实现；本机 Linux 容器实跑 `flutter analyze --no-pub` 0 issue、全量 `flutter test --no-pub --concurrency=4` 4638 通过 / 0 失败 / 14 跳过，见「验收记录」；**Linux 桌面端未构建、未实机**） |
| HarmonyOS | 同上 | ❌ 暂不可行（无 DevEco/OpenHarmony 工具链，见 [平台矩阵](../../platform-matrix.md)） |

本机验证记录见下文「验收记录」；平台级验收状态同步维护在 [平台矩阵](../../platform-matrix.md)。

## 验收记录

- 环境：本机 Flutter 3.50.4 / Dart 3.14.4（Linux 容器，`PATH=/tmp/flutter-run/bin`），工作分支 `dsh-4b163297-f5d5`。
- `flutter analyze --no-pub`（`apps/reader`）：`No issues found!`（exit 0，日志 `/tmp/legado-verify/analyze-r2.log`）。
- 全量测试（`apps/reader`，`flutter test --no-pub --concurrency=4`）：`04:57 +4638 ~14: All tests passed!`（4638 通过、0 失败、14 跳过；日志 `/tmp/legado-verify/full-r6.log`）。
- 定向测试（本分支新增与修改的测试文件）：`flutter test --no-pub test/core/parser/json_content_extractor_test.dart test/core/parser/unicode_escapes_test.dart test/core/parser/html_formatter_test.dart test/core/parser/content_test.dart test/core/parser/content_blocks_test.dart test/core/parser/content_source_blocks_test.dart test/features/reader/reader_content_repository_test.dart test/features/reader/reader_controller_test.dart test/features/reader/reader_settings_test.dart test/features/reader/settings_preferences_test.dart test/features/reader/settings_route_test.dart test/features/reader/reader_prefetch_trigger_test.dart test/features/reader/reader_download_entry_test.dart test/features/reader/reader_download_sheet_test.dart test/features/reader/reader_download_wiring_test.dart test/services/reader_download`：`+265 All tests passed!`；本轮（reader-body-json-residue）8 文件定向 `flutter test --no-pub test/core/parser/json_content_extractor_test.dart test/core/parser/unicode_escapes_test.dart test/core/parser/html_formatter_test.dart test/core/parser/content_test.dart test/core/parser/content_blocks_test.dart test/core/parser/content_source_blocks_test.dart test/features/reader/reader_content_repository_test.dart test/features/reader/reader_controller_test.dart`：`+212 All tests passed!`（见 [reader-body-json-residue](../reader-body-json-residue/README.md)）。以上为合并前本地验证；按 main 上 fcf9b3a 门禁政策（删除 Flutter 测试代码），本 PR 不包含测试文件改动。
- **未验证**：Android / iOS / Windows / macOS / Linux 各端未构建、未真机（Android 环境无 java/gradle/SDK）；**Android 前台服务原生改动（`ReaderDownloadService` / `ReaderDownloadChannel`、manifest 权限、通知图标）已落地但未编译、未实机**；真实书源站点联网验收未做。
- 以上只覆盖离线单测与静态分析，不代表真实书源站点与真机上的效果。

## 验收标准

- [x] `decodeUnicodeEscapes` 覆盖 `\uXXXX`、代理对合并、孤立代理保留、`\u{...}`、`\\` 与其它转义不处理、最多 2 轮、幂等（`test/core/parser/unicode_escapes_test.dart`）；本轮（reader-body-json-residue）在该文件补充 `decodeJsonStringEscapes` / `normalizeEscapedBody` 用例，并新增 `test/core/parser/json_content_extractor_test.dart`（14 项），见 [reader-body-json-residue](../reader-body-json-residue/README.md)。
- [x] 4 处挂载生效：正文文本链（`content_test.dart` 的「正文里的字面 Unicode 转义」组）、图文块（`content_source_blocks_test.dart`，含 `replaceRegex` 作用于解码后文本）、块文本（`content_blocks_test.dart` 的「buildPageContentBlocks 文本块字面 Unicode 转义」组）、缓存读回（`reader_content_repository_test.dart` 的 content 与 blocks 读回用例）。
- [x] `HtmlFormatter` 先解实体再剥标签：`&lt;br /&gt;` 不残留字面标签，`a &lt; b` 保留比较符，`&amp;lt;` 只解一层（`html_formatter_test` 新增用例）。
- [x] 预加载默认 1 章，设置 0–24（0 = 关闭），越界值夹紧，持久化后读回一致（`reader_settings_test`、`settings_preferences_test`、`settings_route_test`）。
- [x] 预加载按 bookId 串行、去重、跳过已缓存、共享在途请求、下载运行中跳过、清理缓存中止（`reader_content_repository_test`、`reader_controller_test`、`reader_prefetch_trigger_test`）。
- [x] 整本下载状态机与进度：开始 / 暂停 / 继续 / 取消、已缓存跳过、单章失败计数、状态持久化键 `reader.download.state.v1.<bookId>`、启动恢复 `running → paused`（`test/services/reader_download/`）。
- [x] 下载入口与面板：阅读页顶栏按钮、图文菜单下载项、详情页「下载整本」、下载面板渲染与操作（`reader_download_entry_test`、`reader_download_sheet_test`、`reader_download_wiring_test`）。
- [ ] Android 前台服务保活（`legado/reader_download` 通道、`ReaderDownloadService`、`ReaderDownloadChannel`、通知渠道与三项权限）：**原生已实现，未编译、未实机**。
- [ ] 其余五端（iOS / Windows / macOS / Linux / HarmonyOS）应用内下载调度：共用 Dart 实现与单测通过，**未构建、未实机**。
- [x] 全量 `flutter test --no-pub --concurrency=4` 通过：`04:57 +4638 ~14: All tests passed!`（4638 通过、0 失败、14 跳过；2027-01-02 合并前本机 Linux 容器实跑，日志 `/tmp/legado-verify/full-r6.log`；按 main 上 fcf9b3a 门禁政策测试代码不纳入仓库）。
- [ ] 六端（Android / iOS / Windows / macOS / Linux）构建与真机验收：**本轮未执行**。
- [ ] `@js:` 正文后处理截断：已知限制，不在本期（未验收，保留为后续需求）。

## 依赖与待确认事项

- **Android 前台服务（已实现，未实跑）**：`apps/reader/android/app/src/main/kotlin/dev/example/legado_cross/ReaderDownloadService.kt`（服务类 `:25`，companion 的 `start` `:185` / `updateProgress` `:194` / `stop` `:203` / `stopAll` `:211`——注意原生是服务类 `ReaderDownloadService` + 通道类 `ReaderDownloadChannel`，不是 `BookDownloadService`）、`ReaderDownloadChannel.kt`（`:36` 分发 `startForeground` / `updateProgress` / `stop`，`:74` 请求 `POST_NOTIFICATIONS`）、`MainActivity.kt:66-70` 注册通道、`MainActivity.kt:85` 销毁时 `ReaderDownloadService.stopAll()`、`AndroidManifest.xml:5-9` 声明 `FOREGROUND_SERVICE` / `FOREGROUND_SERVICE_DATA_SYNC` / `POST_NOTIFICATIONS`、`AndroidManifest.xml:47-51` 声明 `.ReaderDownloadService`（`foregroundServiceType="dataSync"`，`exported="false"`）、通知图标 `res/drawable/ic_reader_download.xml`。Dart 侧桥按「原生不可用 / 报错静默容错」实现，因此缺原生侧也不影响下载功能本身，只缺保活与通知。**该壳改动未编译、未实机（无 Android 构建与设备运行证据），「Android 前台服务保活」验收项保持未勾选**；同时也未验证前台服务类型 `dataSync` 在 Android 14+ 的运行时限制与通知权限拒绝场景。
- **在飞请求不可中止**：`SourceHttpClient` 无 cancel/abort，暂停 / 取消只能停在下一章之前；已缓存章节保留，续传按已缓存跳过。
- **并发写缓存**：预加载按 bookId 串行并在途共享，`FileReaderStorage` 按 key 串行写；缓存清理会推进版本号避免旧结果回写。
- **已知限制**：`@js:` 正文后处理截断不在本期修复。
- **待确认**：预加载章数上限 24、设置行用 -/+ 步进而非滑块的交互口径（见视觉规范 §16.7），是否需要真机确认触控与读屏体验；真实书源站点上的乱码修复覆盖率（仅离线样本验证）。
- **真机与联网**：六端真机、Android 壳构建、真实站点联网验收均未做，需在具备设备/工具链的环境补齐并回写本文档与平台矩阵。

## 关联文档

- [版本与功能分支规范](../README.md)
- [视觉规范 §16.7 整本下载与章节预加载](../../design/modu-ui-handoff/visual-spec.md)
- [六端平台矩阵](../../platform-matrix.md)
- [source-compat-fix 需求文档](../source-compat-fix/README.md)（同属正文解析兼容修复，`replaceRegex` / `@js:` 能力边界参考）
- [background-app-update 需求文档](../background-app-update/README.md)（同为后台任务与状态持久化，可对照其恢复与重试口径）

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | 新需求立项：正文乱码修复 + 全平台章节预加载 + 整本后台下载 | 新增字面 `\uXXXX` 解码与 4 处挂载、`HtmlFormatter` 处理顺序修正、章节预加载（默认 1 章，0–24 可调，复用章节缓存）、整本下载（状态机、进度、持久化、Android 前台服务保活）；原「仅加载当前章、无整本下载、无预加载设置」的现状被取代 | 解析层（`unicode_escapes.dart`、`source_parser.dart`、`content_block_extractor.dart`、`html_formatter.dart`）、数据层（`reader_content_repository.dart`、`settings.dart`、`controller.dart`）、服务层（`services/reader_download/`）、UI（`reader_page.dart`、`book_detail_page.dart`、`reader_shell.dart`、`settings_preferences_section.dart`、`reader_download_sheet.dart`、`main.dart`）、Android 原生（`ReaderDownloadService.kt`、`ReaderDownloadChannel.kt`、`MainActivity.kt`、`AndroidManifest.xml`、`ic_reader_download.xml`）、本文件与版本索引、视觉规范、平台矩阵 | 建立本需求文档并登记索引；S1/S2/S3a/S3b 实现与本地验证完成；S3c Android 壳（`ReaderDownloadService` / `ReaderDownloadChannel`、manifest 三项权限与服务组件、通知图标）已落地但未编译、未实机，相关验收项保持未勾选；`@js:` 正文后处理截断登记为已知限制 |
| 2027-01-01 | S4a 文档同步补齐 | 上一轮文档同步超时；本轮核实三份文档并补完，同时更正 Android 原生侧状态与类名（`ReaderDownloadService` / `ReaderDownloadChannel`，原写「未见原生改动」与 `BookDownloadService` 已过期/有误） | 本文件、[版本索引](../README.md)、[视觉规范 §16.7](../../design/modu-ui-handoff/visual-spec.md)、[平台矩阵](../../platform-matrix.md) | 修正命名与实现锚点行号（`_PreloadChaptersRow` `:483`、预加载行组装 `:223-229`、`ReaderDownloadProgress` `:51`），并在平台矩阵新增本节验收状态 |
| 2027-01-01 | 全量验证结果回填 | 上一轮只有 `flutter analyze --no-pub` 与定向测试（`+265`），全量测试标注为未跑；本轮补跑 `flutter test --no-pub --concurrency=4` 并回填 | 本文件「需求状态」「平台矩阵」「验收记录」「验收标准」「变更记录」、[平台矩阵](../../platform-matrix.md) 本节、[版本索引](../README.md) 索引行 | 验收记录补记全量实跑结果（`10:31 +4244 ~14: All tests passed!`，4244 通过 / 0 失败 / 14 跳过）与 `flutter analyze --no-pub` exit 0；验收标准拆为「全量测试（已勾选）」与「六端构建/真机（未勾选）」；Android 壳未编译未实机与其余五端未构建未实机的如实标注保持不变 |
| 2027-01-01 | 第二轮实跑验证结果回填 | 上一轮全量记录为 `10:31 +4244 ~14: All tests passed!`（`full-r1.log`）；本轮重跑 `flutter analyze --no-pub` 与全量 `flutter test --no-pub --concurrency=4`，数字更新为 `05:58 +4252 ~14: All tests passed!`（`full-r2.log`） | 本文件「需求状态」「平台矩阵」「验收记录」「验收标准」「变更记录」、[平台矩阵](../../platform-matrix.md) 本节、[版本索引](../README.md) 索引行 | 需求状态、平台矩阵 Linux 行、验收记录与验收标准统一改为 4252 通过 / 0 失败 / 14 跳过；日志路径改为 `/tmp/legado-verify/analyze-r2.log` 与 `/tmp/legado-verify/full-r2.log`；定向测试 `+265`、Android 壳未编译未实机、其余五端未构建未实机的如实标注保持不变；上一轮 4244 记录保留在上方变更记录历史行 |
| 2027-01-02 | 用户反馈 `\uXXXX` 修复后正文出现字面 `<br\/>` 与开头 JSON 字段残留（`cle_id":6646,"chapter_id":5259137,"content":"“`）；由 [reader-body-json-residue](../reader-body-json-residue/README.md) 承接 | 原「只解 `\uXXXX`、不做 JSON 转义与内联 JSON 提取、4 处挂载各自解码」被扩展：新增 `decodeJsonStringEscapes` / `normalizeEscapedBody` / `extractJsonContentField` 与统一入口 `normalizeBodyText`；分页按页规范化合并；缓存 payload 增 `escapesNormalized` 标记与旧缓存兜底 | 解析层（`unicode_escapes.dart`、`json_content_extractor.dart`、`body_text_normalizer.dart`、`source_parser.dart`、`content_block_extractor.dart`）、数据层（`reader_content_repository.dart`）、测试（新增 `json_content_extractor_test.dart`，更新 5 个既有测试文件）、本文件行号与描述、[版本索引](../README.md)、[平台矩阵](../../platform-matrix.md) | 本轮实现与本地验证完成（`flutter analyze --no-pub` 0 issue、定向 8 文件 212 通过、全量 `04:57 +4638 ~14: All tests passed!`（4638 通过 / 0 失败 / 14 跳过））；版本号升至 1.0.33+34；按 main 上 fcf9b3a 门禁政策测试代码不纳入仓库；旧排除项与行号表已按当前代码更新，详见新文档 |
