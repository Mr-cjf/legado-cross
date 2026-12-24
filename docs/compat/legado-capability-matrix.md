# Legado 规则能力覆盖矩阵

> 静态代码盘点，基于 2026-12-24 当前工作区（`git HEAD 929891f`，含当时未提交改动：`url_utils.dart`、`source_parser.dart`、`default_rule_engine.dart`、`json_path.dart`、`dart_io_source_http_client.dart`、`js_evaluator.dart`、`default_book_source_validator.dart`、`rules.dart`、`parse_models.dart`、`parser_exception.dart`、`core/contracts/rule_engine.dart`、`core/contracts/source_http_client.dart`，以及新增 `core/engine/source_rate_limiter.dart`）。本文件只记录「规范条目 → 实现状态」，不复制任何第三方项目的兼容矩阵。

## 口径

- **行来源**：`docs/compat/legado-compat-spec.md`（§1 书源规范 :13-30、§2 MCP :32-52、§3 调试 WebSocket :53-59、§4 Web 服务 API :61-65）。每条规范条目按实现状态落一行；同一能力的跨节聚合（如 §7 流水线、§8 协议）会再次出现，统计按表格行计。
- **实现状态**（六选一）：`已实现` / `部分实现` / `仅模型` / `静默忽略` / `未实现` / `明确诊断`。
  - `已实现`：运行时执行且行为符合本仓库兼容规范。
  - `部分实现`：主能力可用，但只覆盖子集、存在已知局限，或语义标注为「语义待验证」。
  - `仅模型`：只做模型存取 / 校验，运行时没有读取或执行。
  - `静默忽略`：运行时读到或落入静默丢弃路径，不报错、无诊断。
  - `未实现`：仓库内没有任何实现入口。
  - `明确诊断`：不支持时有可观察的错误或诊断提示（结构化诊断或明确报错）。
- **验证状态**（独立一列，与实现状态无关）：`已验证` / `部分验证` / `待验证`。**本矩阵全部为 `待验证`**：本轮只做静态盘点，未执行任何构建、测试或运行；「用例或夹具」列只表示仓库中存在相关测试或夹具，不代表已执行或通过。后续实际运行后再更新「验证状态」与「验证证据」。
- **代码路径**：相对仓库根（`apps/reader/...`），行号为本次盘点时工作区文件的行号。
- **用例或夹具**：相对 `apps/reader/test/`。

### 状态统计（按表格行）

| 实现状态 | 行数 |
| --- | ---: |
| 已实现 | 92 |
| 部分实现 | 14 |
| 仅模型 | 19 |
| 静默忽略 | 0 |
| 未实现 | 21 |
| 明确诊断 | 18 |
| **合计** | **164** |

- 口径说明：`静默忽略` 仅统计「运行时读到后静默丢弃、无任何报错或诊断」的条目；工作区当前的未接入能力（JS / WebView / 付费交互 / 图片解密等）多数已改为在结果中给出 `E_CAPABILITY_UNSUPPORTED` 结构化诊断，因此不再计入 `静默忽略`。`java.*` 按功能类别合并（6 行：5 个类别 + `java.webView`）；URL 参数选项按选项逐项列出；`未实现` 中 Web 服务 API 按 3 行计。

## 1. 顶层字段（规范 §1 :13）

| 条目 | 实现状态 | 验证状态 | 代码路径 | 诊断行为 | 用例或夹具 | 验证证据 |
| --- | --- | --- | --- | --- | --- | --- |
| `bookSourceUrl`（主键） | 已实现 | 待验证 | `apps/reader/lib/core/impl/default_book_source_validator.dart:142,310-329`；`apps/reader/lib/core/models/book_source.dart:53,97` | 非 http/https 或缺少主机时校验报错 | `core/book_source_validator_test.dart`、`core/in_memory_book_source_repository_test.dart`、`core/persistence/book_source_repository_test.dart` | 无运行证据 |
| `bookSourceName` | 已实现 | 待验证 | `apps/reader/lib/core/impl/default_book_source_validator.dart:144-148`；`apps/reader/lib/core/models/book_source.dart:54,98,139` | 空名称校验为 error | `core/book_source_validator_test.dart`、`features/reader/add_source_dialog_test.dart` | 无运行证据 |
| `bookSourceGroup` | 已实现 | 待验证 | `apps/reader/lib/core/models/book_source.dart:55,99,139`；`apps/reader/lib/core/impl/default_book_source_validator.dart:12-30`；`apps/reader/lib/services/mcp/mcp_tools.dart:761-787`（`list_sources` 输出） | 非字符串校验报错；缺失按默认值处理 | `core/book_source_validator_test.dart`、`services/mcp/mcp_tools_test.dart` | 无运行证据 |
| `bookSourceType`（0 文本 / 1 音频 / 2 图片 / 3 文件 / 4 视频） | 部分实现 | 待验证 | `apps/reader/lib/core/models/book_source.dart:51,59-60`；`apps/reader/lib/core/impl/default_book_source_validator.dart:149-161` | 类型不在 0..4 时校验报错；运行时**不按类型分支**（非文本解析与渲染见 §7） | `core/book_source_validator_test.dart` | 无运行证据 |
| `bookUrlPattern` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:16,61,103,160`；`apps/reader/lib/core/impl/default_book_source_validator.dart:17` | 无（仅类型校验与存取） | `core/book_source_validator_test.dart`、`core/book_source_codec_test.dart` | 无运行证据 |
| `customOrder` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:17,62,104,144`；`apps/reader/lib/core/impl/default_book_source_validator.dart:43` | 无（仅整数校验与存取） | `core/book_source_validator_test.dart`、`core/book_source_codec_test.dart` | 无运行证据 |
| `enabled` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:18,63,105,145`；`apps/reader/lib/core/impl/default_book_source_validator.dart:34` | 解析器不读；仅 UI 与 MCP 列表层读取 | `core/book_source_validator_test.dart`、`services/mcp/mcp_tools_test.dart` | 无运行证据 |
| `enabledExplore` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:19,64,106,146`；`apps/reader/lib/core/impl/default_book_source_validator.dart:35` | 解析器不读；仅校验与存取 | `core/book_source_validator_test.dart` | 无运行证据 |
| `jsLib` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:20,65,107,147`；`apps/reader/lib/core/impl/default_book_source_validator.dart:20` | 无独立诊断（JS 能力现状见 §5） | `core/book_source_validator_test.dart` | 无运行证据 |
| `enabledCookieJar` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:21,66,108,148`（默认 true）；`apps/reader/lib/core/engine/in_memory_cookie_store.dart:9` | 运行时无判断，CookieStore 始终启用 | `core/book_source_validator_test.dart` | 无运行证据 |
| `concurrentRate` | 仅模型 | 待验证 | `apps/reader/lib/core/impl/default_book_source_validator.dart:171-185,426-440`（仅格式校验，复用 `ConcurrentRate.hasValidFormat`）；`apps/reader/lib/core/engine/source_rate_limiter.dart:82-171`（限速器本身已备，**未接入请求入口**，见 §4） | 格式非法时校验报错并给出具体原因；运行时请求入口尚未调用限速器 | `core/book_source_validator_test.dart` | 无运行证据 |
| `header` | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:238-281`（`parseSourceHeaders` / `mergeRequestHeaders`）；`apps/reader/lib/core/parser/source_parser.dart:881-884`（请求构造时合并，请求级覆盖书源级） | 非合法 JSON 或非字符串值时抛 `invalidFormat`（`书源 header 不是合法 JSON`） | `core/parser/search_test.dart`（夹具含 header 合并场景时） | 无运行证据 |
| `loginUrl` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:24,69,150`；`apps/reader/lib/core/impl/default_book_source_validator.dart:21` | 无（无登录流程） | `core/book_source_validator_test.dart` | 无运行证据 |
| `loginUi` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:25,70,151`；`apps/reader/lib/core/impl/default_book_source_validator.dart:22` | 无（JSON 登录 UI 与 `{"version":2}` 动态协议均未解析） | `core/book_source_validator_test.dart` | 无运行证据 |
| `loginCheckJs` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:26,71,152`；`apps/reader/lib/core/impl/default_book_source_validator.dart:23` | 无独立诊断（JS 能力现状见 §5） | `core/book_source_validator_test.dart` | 无运行证据 |
| `coverDecodeJs` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:27,72,153`；`apps/reader/lib/core/impl/default_book_source_validator.dart:24` | 无独立诊断（JS 能力现状见 §5） | `core/book_source_validator_test.dart` | 无运行证据 |
| `bookSourceComment` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:28,73,154`；`apps/reader/lib/core/impl/default_book_source_validator.dart:25` | 无 | `core/book_source_validator_test.dart` | 无运行证据 |
| `variableComment` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:29,74,155`；`apps/reader/lib/core/impl/default_book_source_validator.dart:26` | 无 | `core/book_source_validator_test.dart` | 无运行证据 |
| `lastUpdateTime` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:30,75,117,148`；`apps/reader/lib/core/impl/default_book_source_validator.dart:44` | 无（仓库内无更新时间维护逻辑） | `core/book_source_validator_test.dart`、`core/book_source_codec_test.dart` | 无运行证据 |
| `respondTime`（默认 180000） | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:31,49,76,149`；`apps/reader/lib/core/impl/default_book_source_validator.dart:162-169` | 负值校验报错；运行时不读取 | `core/book_source_validator_test.dart` | 无运行证据 |
| `weight` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:32,77,122,150`；`apps/reader/lib/core/impl/default_book_source_validator.dart:46` | 无（仅整数校验与存取） | `core/book_source_validator_test.dart` | 无运行证据 |
| `exploreUrl` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:76-157`（含 `:164-251` 的 `style`/`infoMap` 解释）；`apps/reader/lib/core/parser/parse_models.dart:45-141,143-178` | 非 JSON/非数组/缺 title、url 抛 `invalidFormat`；空数组抛 `emptyResult`；缺字段抛 `ruleMissing`；`style`/`infoMap` 语义待验证（见 §4） | `core/parser/explore_test.dart:17-125` | 无运行证据 |
| `exploreScreen` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:34,79,124,171`；`apps/reader/lib/core/impl/default_book_source_validator.dart:28` | 无（仅存取与类型校验） | `core/book_source_validator_test.dart` | 无运行证据 |
| `ruleExplore` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:254-294,946-1088` | 缺 `bookList` / 结果为空 / 条目缺字段抛 `ruleMissing`/`emptyResult`（含定位信息） | `core/parser/search_test.dart:339-421` | 无运行证据 |
| `searchUrl` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:40-58`；`apps/reader/lib/core/parser/url_utils.dart:28-43,285-297` | 缺配置抛 `ruleMissing`（`书源未配置 searchUrl`）；`{{key}}`/`{{page}}` 展开；URL 选项与模板占位符诊断见 §4 | `core/parser/search_test.dart:50,154`、`core/parser/url_utils_test.dart:5-46` | 无运行证据 |
| `ruleSearch` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:34-69,946-1088` | 缺 `bookList` 抛 `ruleMissing`（`缺少规则字段 ruleSearch.bookList`）；无结果/缺字段抛 `emptyResult` | `core/parser/search_test.dart:50-336` | 无运行证据 |
| `ruleBookInfo` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:295-446` | 缺字段抛 `ruleMissing`；`init` 或字段无结果抛 `emptyResult`；`tocUrl` 空回退详情页 URL | `core/parser/book_info_test.dart:50-190` | 无运行证据 |
| `ruleToc` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:448-585,1089-1123` | 缺 `chapterUrl` 规则 / `tocUrl` 抛 `ruleMissing`；空列表抛 `emptyResult`；`preUpdateJs`/`formatJs` 非空时产出 `capabilityUnsupported` 诊断（不中断，见 §2） | `core/parser/toc_test.dart:43-330` | 无运行证据 |
| `ruleContent` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:593-726,1124-1219` | 缺 `content` 规则/`chapterUrl` 抛 `ruleMissing`；无结果抛 `emptyResult`；非法 replaceRegex 抛 `invalidFormat`；JS/WebView 类字段非空时产出 `capabilityUnsupported` 诊断（见 §2） | `core/parser/content_test.dart:13-270` | 无运行证据 |
| `ruleReview`（段评整块） | 部分实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:756-851`；`apps/reader/lib/core/models/rules.dart:314-380`；`apps/reader/lib/core/impl/default_book_source_validator.dart:135,411`；详见 §2 | `review()` 读取 `enabled`、`reviewUrl`、`contentRule`、`avatarRule`、`postTimeRule`；整块其余语义见 §2 诊断说明 | `core/book_source_validator_test.dart`、`core/book_source_codec_test.dart` | 无运行证据 |
| `mainJs` | 明确诊断 | 待验证 | `apps/reader/lib/core/services/source_checker.dart:200-211`；`apps/reader/lib/services/mcp/mcp_tools.dart:782` | 校验时返回 `纯 JS 书源暂不支持校验`（状态 `unverifiable`）；MCP 仅用于判定 `isJsSource`，不执行 | `core/services/source_checker_test.dart`、`services/mcp/mcp_tools_test.dart` | 无运行证据 |
| `eventListener` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:43,90,133,157`；`apps/reader/lib/core/impl/default_book_source_validator.dart:37` | 无（无事件分发；事件回调见 §6） | `core/book_source_validator_test.dart` | 无运行证据 |
| `customButton` | 仅模型 | 待验证 | `apps/reader/lib/core/models/book_source.dart:44,91,134,158`；`apps/reader/lib/core/impl/default_book_source_validator.dart:38` | 无 | `core/book_source_validator_test.dart` | 无运行证据 |
| 未知额外字段（`extra`） | 已实现 | 待验证 | `apps/reader/lib/core/models/book_source.dart:45,93-94,135,140` | 无（未知字段写入 `extra`，序列化原样写回） | `core/book_source_codec_test.dart` | 无运行证据 |

## 2. 规则对象字段（规范 §1 :16-20）

| 条目 | 实现状态 | 验证状态 | 代码路径 | 诊断行为 | 用例或夹具 | 验证证据 |
| --- | --- | --- | --- | --- | --- | --- |
| `BookListRule.checkKeyWord`（仅搜索） | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:1065-1081`；`apps/reader/lib/core/models/rules.dart:21` | 不匹配条目被过滤；全部不匹配抛 `emptyResult`（`搜索结果未通过 checkKeyWord 校验: ...`） | `core/parser/search_test.dart:92,113` | 无运行证据 |
| `BookListRule.bookList` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:946-975,52-58` | 规则为空或无结果抛 `emptyResult`（`bookList 未匹配到任何条目` / `缺少规则字段 ruleSearch.bookList`） | `core/parser/search_test.dart:169,240`、`core/parser/search_test.dart:385` | 无运行证据 |
| `BookListRule` 条目字段 `name`/`author`/`intro`/`kind`/`lastChapter`/`updateTime`/`bookUrl`/`coverUrl`/`wordCount` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:976-1088` | 条目缺 `name`/`bookUrl` 抛 `emptyResult`（含条目序号）；缺规则字段抛 `ruleMissing`；相对 `bookUrl` 按重定向后最终 URL 解析 | `core/parser/search_test.dart:50,135,258,277,295` | 无运行证据 |
| `BookInfoRule.init` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:295-446`（`init 规则未匹配到详情容器` :335） | 无结果抛 `emptyResult`（`init 规则未匹配到详情容器`） | `core/parser/book_info_test.dart:51,142` | 无运行证据 |
| `BookInfoRule.name` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:295-446`（缺失文案 `缺少规则字段 ruleBookInfo.name` :310） | 规则缺失抛 `ruleMissing`；无结果抛 `emptyResult` | `core/parser/book_info_test.dart:125,157` | 无运行证据 |
| `BookInfoRule` 其余字段 `author`/`intro`/`kind`/`lastChapter`/`updateTime`/`coverUrl`/`tocUrl`/`wordCount`/`canReName`/`downloadUrls` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:295-446` | 相对 URL 解析；`tocUrl` 未配置回退详情页 URL；`canReName` 为 0 时 false | `core/parser/book_info_test.dart:51,85` | 无运行证据 |
| `TocRule.chapterList` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:448-585,1089-1123` | 无结果抛 `emptyResult`（`chapterList 未匹配到任何章节` :1115）；未配置时整页作为章节容器 | `core/parser/toc_test.dart:44,212` | 无运行证据 |
| `TocRule.chapterName` / `chapterUrl` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:448-585,1089-1123` | 条目缺 `chapterName` 抛 `emptyResult`（定位条目序号）；缺 `chapterUrl` 规则抛 `ruleMissing` | `core/parser/toc_test.dart:227,252` | 无运行证据 |
| `TocRule.isVolume` / `isVip` / `isPay` / `updateTime` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:448-585,1089-1123` | 布尔与文本字段按规则解析，无结果按默认值处理 | `core/parser/toc_test.dart:44` | 无运行证据 |
| `TocRule.nextTocUrl` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:448-585`（`maxPages` 默认 20：`:20-27,549`） | 循环抓取由 visited 去重阻止；超过 `maxPages` 停止翻页；分页请求失败抛 HTTP 错误（含失败页 URL） | `core/parser/toc_test.dart:89,132,279` | 无运行证据 |
| `TocRule.preUpdateJs` | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:459-468,1256-1272`；`apps/reader/lib/core/models/rules.dart:158` | 非空时在 toc 阶段产出 `E_CAPABILITY_UNSUPPORTED` 诊断（capability/ruleField=`ruleToc.preUpdateJs`），文案 `能力未接入：ruleToc.preUpdateJs 需要尚未接入的执行能力，已跳过该字段`；不中断目录解析 | 无 | 无运行证据 |
| `TocRule.formatJs` | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:459-468,1256-1272`；`apps/reader/lib/core/models/rules.dart:165` | 非空时在 toc 阶段产出 `E_CAPABILITY_UNSUPPORTED` 诊断（capability/ruleField=`ruleToc.formatJs`），不中断目录解析 | 无 | 无运行证据 |
| `ContentRule.content` / `subContent` / `title` / `nextContentUrl` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:593-726,1124-1165` | 缺 `content` 规则/`chapterUrl` 抛 `ruleMissing`；无结果抛 `emptyResult`；`title` 只取首页；`nextContentUrl` 分页合并并防循环 | `core/parser/content_test.dart:14,43,176,193` | 无运行证据 |
| `ContentRule.replaceRegex` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:1166-1219`（`_applyReplaceRegex` / `_compileRegex`） | 支持 `##pattern##replacement`、`##pattern##`、`/pattern/flags`；非法正则抛 `invalidFormat`（`replaceRegex 不是合法正则: ...`） | `core/parser/content_test.dart:227-266` | 无运行证据 |
| `ContentRule.contentBatch` / `maxBatchSize` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:593-726,855-863`；`apps/reader/lib/core/models/rules.dart:227,258-259`；`apps/reader/lib/core/impl/default_book_source_validator.dart:186-196` | `content` 为空且配置 `contentBatch` 时回退；`maxBatchSize` 缺省 50、上限 50、收敛到 `[1, 50]`；校验超 50 报错 | `core/parser/content_test.dart:75,107,134`、`core/book_source_validator_test.dart` | 无运行证据 |
| `ContentRule.webJs` | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:612-623,1256-1272`；`apps/reader/lib/core/models/rules.dart:236` | 非空时在 content 阶段产出 `E_CAPABILITY_UNSUPPORTED` 诊断（capability/ruleField=`ruleContent.webJs`），不中断正文解析 | 无 | 无运行证据 |
| `ContentRule.sourceRegex` | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:711-717,1225-1252`（`_extractResources`）；`apps/reader/lib/core/models/rules.dart:240`；`apps/reader/lib/core/parser/parse_models.dart:298`（`ContentResult.resources`） | 语义待验证：正则含捕获组时取首个非空捕获组，否则取整个匹配；结果解析为绝对 URL 并去重保序；非法正则抛 `invalidFormat` | 夹具 `core/fixtures.dart:92`（含 `sourceRegex` 示例） | 无运行证据 |
| `ContentRule.imageStyle` | 部分实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:728-741`（`parseContentImageStyle`）；`apps/reader/lib/core/parser/parse_models.dart:269-277,301`；`apps/reader/lib/core/models/rules.dart:245` | 语义待验证：解析为结构化显示模式（`FULL` / `TEXT` / `NONE`/`HIDDEN`/`OFF` / 未知）；仅解析，**未接入渲染**；未知取值记为 `unknown`，不报错 | 夹具 `core/fixtures.dart:94`（`imageStyle: 'FULL'`） | 无运行证据 |
| `ContentRule.imageDecode` | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:612-623,1256-1272`；`apps/reader/lib/core/models/rules.dart:249` | 非空时在 content 阶段产出 `E_CAPABILITY_UNSUPPORTED` 诊断（capability/ruleField=`ruleContent.imageDecode`），不中断正文解析 | 无 | 无运行证据 |
| `ContentRule.payAction` | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:612-623,1256-1272`；`apps/reader/lib/core/models/rules.dart:253` | 非空时产出 `E_CAPABILITY_UNSUPPORTED` 诊断（capability/ruleField=`ruleContent.payAction`），不中断正文解析 | 无 | 无运行证据 |
| `ContentRule.callBackJs` | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:612-623,1256-1272`；`apps/reader/lib/core/models/rules.dart:257` | 非空时产出 `E_CAPABILITY_UNSUPPORTED` 诊断（capability/ruleField=`ruleContent.callBackJs`），不中断正文解析 | 无 | 无运行证据 |
| `ReviewRule` 整块（`reviewUrl` … `deleteUrl`、`enabled` 及 `summary*`/`reviewDetail*`/`detail*`/`reply*` 系列） | 部分实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:756-851,1277-1305`；`apps/reader/lib/core/models/rules.dart:308-380`；`apps/reader/lib/core/impl/default_book_source_validator.dart:135,411` | 语义待验证：`review()` 读取 `enabled`、`reviewUrl`、`contentRule`、`avatarRule`、`postTimeRule`（评论/头像/时间按出现顺序配对）；`enabled=false` 返回 `skipped: true` 并产出 `noMatch` 诊断 `书源已关闭段评（ruleReview.enabled=false），未抓取段评页`；缺 `reviewUrl` 或 `contentRule` 抛 `ruleMissing`；`contentRule` 无结果抛 `emptyResult`；`rule.extra` 中 JS 类字段（键名以 `js` 结尾）及 `summary*`/`reviewDetail*`/`detail*`/`reply*` 系列字段产出 `E_CAPABILITY_UNSUPPORTED` 诊断（不中断）；写操作 URL（vote/post/quote/delete 等）只保留字段，不发起写请求 | `core/book_source_validator_test.dart`（仅 `enabled` 类型校验） | 无运行证据 |

## 3. 规则语法与选择器（规范 §1 :22）

| 条目 | 实现状态 | 验证状态 | 代码路径 | 诊断行为 | 用例或夹具 | 验证证据 |
| --- | --- | --- | --- | --- | --- | --- |
| `@@` 默认标志（可省略） | 已实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:14-24,352-359` | 无 | `core/engine/rule_engine_test.dart:71` | 无运行证据 |
| `@XPath:` / `@xpath:` | 已实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:306-311,399-413`；`apps/reader/lib/core/engine/html_xpath.dart:43` | 非字符串内容记日志 `[xpath] 内容不是 HTML/XML 字符串` 并返回空；解析失败记日志返回空 | `core/engine/rule_engine_test.dart:106,132,140,148,157` | 无运行证据 |
| `//` / `/` 开头省略 `@XPath:` 自动识别 | 已实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:492-495`；`apps/reader/lib/core/engine/html_xpath.dart:72-86` | 同 XPath：失败记日志返回空 | `core/engine/rule_engine_test.dart:132` | 无运行证据 |
| `@Json:` / `@json:` | 已实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:312-317,415-448`；`apps/reader/lib/core/engine/json_path.dart:3-27` | 非合法 JSON 记日志并返回空；JSONPath 不支持的语法按下一节各行给 `capabilityUnsupported` 诊断 | `core/engine/rule_engine_test.dart:168,185,206,246` | 无运行证据 |
| 默认规则在 JSON 内容上自动走 JSONPath | 已实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:463-490` | 无 | `core/engine/rule_engine_test.dart:221` | 无运行证据 |
| `@css:` / `@CSS:` / `@css` | 已实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:318-341`；`apps/reader/lib/core/engine/css_rule.dart` | 非 HTML 字符串或选择器无结果时记日志返回空 | `core/engine/rule_engine_test.dart:76,94,463` | 无运行证据 |
| CSS 默认规则前缀 `class.` / `id.` / `tag.` / `text.` | 部分实现 | 待验证 | `apps/reader/lib/core/engine/css_rule.dart:56-74` | 只转换开头一段；`children.`、中间索引 `.0`、嵌套 `@` 分段不支持；`.0` 记日志 `[css] Legado 索引写法（如 .0）暂不支持` 且选择器失效；`text.`/`tag.` 只去前缀，无聚合文本/标签名语义 | `core/engine/rule_engine_test.dart:94` | 无运行证据 |
| `:` 正则（dotAll，取第 1 组或 group0） | 已实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:342-349`；`apps/reader/lib/core/engine/regex_rule.dart:26-28` | 无匹配返回空 | `core/engine/rule_engine_test.dart:264` | 无运行证据 |
| `##` 正则替换（`###` 表 replaceAll；`$1..$9`、`${1}`） | 已实现 | 待验证 | `apps/reader/lib/core/parser/rule_parser.dart:9`；`apps/reader/lib/core/engine/regex_rule.dart:41-76` | 无（`$` 引用按替换模板处理） | `core/engine/rule_engine_test.dart:273,293,301` | 无运行证据 |
| `##$##` 独立模板语法（`基础规则##$##模板`） | 部分实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:18-20,575-620,626-661,663-720`（`_evalDollarTemplate`） | 语义待验证：基础结果作为 `value` 注入模板上下文；模板含 `{{}}` 时走 `{{}}` 纯子集（或注入 JS 求值器时走模板）；纯子集无法解析或需要 JS 引擎时产出 `E_CAPABILITY_UNSUPPORTED` 诊断（capability=`js`）并返回空，不静默当字面量 | 无 | 无运行证据 |
| `@js:` | 明确诊断 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:263-268,362-395`；`apps/reader/lib/core/engine/js_evaluator.dart:44-66`；`apps/reader/lib/core/services/app_services.dart:115`（默认引擎未注入 JsEvaluator） | 默认未注入 JS 求值器时返回空结果并记日志 `[js] 当前未接入 JS 引擎，@js / <js> / JS 模板暂不支持`（附规则截断预览）；注入求值器时委托并透传结果 | `core/engine/rule_engine_test.dart:409`（另有注入 JsEvaluator 的委托测试 `:423`） | 无运行证据 |
| `<js>` | 明确诊断 | 待验证 | 同 `@js:` 行（`default_rule_engine.dart:263-268,362-395`、`js_evaluator.dart:44-66`） | 同 `@js:` 日志文案，返回空结果 | `core/engine/rule_engine_test.dart:409` | 无运行证据 |
| `{{}}` 模板（有限子集） | 部分实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:289-303,519-620,626-661` | 支持 `$` JSONPath、引号字面量、`baseUrl`、`sourceKey`、`source.getVariable('x')`、上下文变量（含 `##$##` 的 `value`）、整数、`true`/`false`；不支持的表达式记日志 `[template] 表达式暂不支持: {{expr}}`，并产出 `E_CAPABILITY_UNSUPPORTED` 诊断（capability=`js`，文案 `[template] 表达式需要 JS 引擎: {{expr}}`）且返回空 | `core/engine/rule_engine_test.dart:373,395` | 无运行证据 |
| `@get:` | 已实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:271-286` | 变量不存在记日志 `[@get] 变量不存在: {key}` | `core/engine/rule_engine_test.dart:363` | 无运行证据 |
| `@put:` | 未实现 | 待验证 | `apps/reader/lib/core/contracts/rule_engine.dart:237-273,339-340`（`RuleVariableScope` / `RuleEvaluationSession` 仅为契约预留）；`apps/reader/lib/core/engine/default_rule_engine.dart` 无 `@put:` 解析 | 无（规则中的 `@put:` 不被识别，无诊断） | 无 | 无运行证据 |
| `\|\|` 组合（取首个非空） | 已实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:55-100` | 全部分支为空返回空；不误拆属性选择器/引号内分隔符 | `core/engine/rule_engine_test.dart:311,317,347,470` | 无运行证据 |
| `&&` 组合（拼接 / 按索引合并） | 已实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:55-100,102-...` | 同组合规则 | `core/engine/rule_engine_test.dart:322,327,347` | 无运行证据 |
| `%%` 组合（交叉合并） | 已实现 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:55-100` | 同组合规则 | `core/engine/rule_engine_test.dart:335` | 无运行证据 |
| JSONPath 子集（根/点键/下标/通配/递归/并集/切片/过滤） | 已实现 | 待验证 | `apps/reader/lib/core/engine/json_path.dart:3-27,48-110,141-199` | 非法路径/非法 JSON 记日志返回空；过滤谓词支持 `== != > < >= <=`、存在性、`&&`/`||`、`=~`；不支持的脚本/函数/选择器诊断见下一行 | `core/engine/rule_engine_test.dart:168-252` | 无运行证据 |
| JSONPath 脚本表达式（`(@.length-1)`）、`length()` 函数、`=~` 正则 | 部分实现 | 待验证 | `apps/reader/lib/core/engine/json_path.dart:10-27,141-220` | 支持 `=~ /pattern/flags`（过滤谓词）、`length()` 函数、受限脚本表达式（`@.length` / `@.length()` 与整数加减）；其它脚本表达式/函数/方括号选择器产出 `E_CAPABILITY_UNSUPPORTED` 诊断（capability 分别 `jsonpath.script` / `jsonpath.function` / `jsonpath.selector`）并返回空；语义待验证 | 无 | 无运行证据 |
| 非字符串内容上的行内选择器（`@XPath:` / `@Json:` / `@css`） | 明确诊断 | 待验证 | `apps/reader/lib/core/engine/default_rule_engine.dart:399-448`；`apps/reader/lib/core/engine/html_xpath.dart:43` | 记日志并返回空（`@XPath:` 非字符串、`@Json:` 非合法 JSON、`@css:` 非 HTML 字符串） | `core/engine/rule_engine_test.dart:157,246` | 无运行证据 |

## 4. URL 选项与请求语义（规范 §1 :22）

| 条目 | 实现状态 | 验证状态 | 代码路径 | 诊断行为 | 用例或夹具 | 验证证据 |
| --- | --- | --- | --- | --- | --- | --- |
| URL 模板 `{{key}}` | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:28-43`；`apps/reader/lib/core/parser/source_parser.dart:58` | URL 编码；未提供的占位符保持原样；`encodeKey=false` 时原样替换 | `core/parser/url_utils_test.dart:6,18,25,36` | 无运行证据 |
| URL 模板 `{{page}}` | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:28-43`；`apps/reader/lib/core/parser/parse_models.dart:176` | 无（分类 `pageUrl(page)` 展开） | `core/parser/url_utils_test.dart:6,95`、`core/parser/explore_test.dart:17` | 无运行证据 |
| URL 模板占位符非 `key`/`page`（如 `{{baseUrl}}` / `{{Url()}}`） | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:285-297`；`apps/reader/lib/core/parser/source_parser.dart:875` | 抛 `ParserException`（`invalidFormat`）：`URL 模板占位符 {{expr}} 暂未接入，当前版本不支持` | 无 | 无运行证据 |
| URL 选项 `js` | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:25,165-169` | 出现即抛 `invalidFormat`：`URL 选项 js 暂未接入，当前版本不支持该能力` | 无 | 无运行证据 |
| URL 选项 `bodyJs` | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:25,159-169` | 出现即抛 `invalidFormat`（`URL 选项 bodyJs 暂未接入...`）；与 `body` 同时出现先报互斥 | 无 | 无运行证据 |
| URL 选项 `dnsIp` | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:13-22,221-223`；`apps/reader/lib/core/parser/source_parser.dart:869-897`；`apps/reader/lib/core/contracts/source_http_client.dart:55-56`；`apps/reader/lib/core/engine/dart_io_source_http_client.dart:74-82,345-360` | 非 IP 时抛 `ArgumentError`（`dnsIp 需要合法的 IP 地址`）；与 `proxy` 同时出现抛 `invalidFormat` 互斥 | 无 | 无运行证据 |
| URL 选项 `proxy` | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:13-22,218-220`；`apps/reader/lib/core/parser/source_parser.dart:869-897`；`apps/reader/lib/core/contracts/source_http_client.dart:52-53`；`apps/reader/lib/core/engine/dart_io_source_http_client.dart:65-75,305-340` | 无法解析代理地址 / 认证格式错误抛 `ArgumentError`；`socks*://`、`https://` 代理不受 `dart:io HttpClient` 支持（`:24-27` 注释）；与 `dnsIp` 同时出现抛 `invalidFormat` 互斥 | 无 | 无运行证据 |
| URL 选项 `timeout` | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:13-22,202-209`；`apps/reader/lib/core/parser/source_parser.dart:869-897`；`apps/reader/lib/core/engine/dart_io_source_http_client.dart:91-99` | 非正整数毫秒抛 `invalidFormat`（`URL 选项 timeout 必须是正整数毫秒`）；请求超时抛 `TimeoutException` 并包装为 `http` 失败（`请求超时（Nms）: ...`） | 无 | 无运行证据 |
| URL 选项 `followRedirects` | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:13-22,210-217`；`apps/reader/lib/core/parser/source_parser.dart:869-897`；`apps/reader/lib/core/engine/dart_io_source_http_client.dart:116-215` | 非布尔值抛 `invalidFormat`；重定向次数超过 5 次抛 `RedirectException` | 无 | 无运行证据 |
| URL 选项 `method` | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:13-22,178-180`；`apps/reader/lib/core/parser/source_parser.dart:869-897`；`apps/reader/lib/core/engine/dart_io_source_http_client.dart:123-166,377-380` | 空串或非字符串抛 `invalidFormat`；方法统一转大写；仅允许带请求体的方法写入 body | 无 | 无运行证据 |
| URL 选项 `body` | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:13-22,181-188`；`apps/reader/lib/core/parser/source_parser.dart:869-897`；`apps/reader/lib/core/engine/dart_io_source_http_client.dart:157-172,382-...` | 非字符串抛 `invalidFormat`（`URL 选项 body 必须是字符串`）；body 按 `charset` 编码（缺省 UTF-8） | 无 | 无运行证据 |
| URL 选项 `headers` | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:13-22,189-198,260-281`；`apps/reader/lib/core/parser/source_parser.dart:881-884` | 非 JSON 对象或值非字符串抛 `invalidFormat`；与书源 `header` 大小写不敏感合并，请求级覆盖书源级 | 无 | 无运行证据 |
| URL 选项 `charset` | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:13-22,199-201`；`apps/reader/lib/core/parser/source_parser.dart:869-897`；`apps/reader/lib/core/engine/dart_io_source_http_client.dart:246-262` | 空串或非字符串抛 `invalidFormat`；响应按指定字符集解码（`charset_decoder.dart`），缺省按响应头/内容自动检测 | 无 | 无运行证据 |
| URL 选项 `webView` | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:25,165-169` | 出现即抛 `invalidFormat`：`URL 选项 webView 暂未接入，当前版本不支持该能力` | 无 | 无运行证据 |
| URL 选项未知键 / 值类型非法 | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:170-176,178-223` | 未知键抛 `invalidFormat`：`URL 选项含未知键 "<key>"（支持: method / body / headers / charset / timeout / followRedirects / proxy / dnsIp）`；值类型不符抛对应 `invalidFormat` | 无 | 无运行证据 |
| URL 选项互斥（`body` 与 `bodyJs`、`proxy` 与 `dnsIp`） | 明确诊断 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:159-164` | 同时出现抛 `invalidFormat`：`URL 选项 body 与 bodyJs 互斥，不能同时设置` / `URL 选项 proxy 与 dnsIp 互斥，不能同时设置` | 无 | 无运行证据 |
| 请求头合并（书源 `header` + URL 选项 `headers`） | 已实现 | 待验证 | `apps/reader/lib/core/parser/url_utils.dart:238-281`；`apps/reader/lib/core/parser/source_parser.dart:881-884`；`apps/reader/lib/core/contracts/source_http_client.dart:34-36` | 书源 `header` 非合法 JSON 抛 `invalidFormat`；合并结果大小写不敏感，被覆盖旧键名不保留 | 无 | 无运行证据 |
| HTTP 客户端请求构造（method / headers / body / bodyBytes / charset / timeout / followRedirects） | 已实现 | 待验证 | `apps/reader/lib/core/engine/dart_io_source_http_client.dart:11-34,57-266`；`apps/reader/lib/core/contracts/source_http_client.dart:6-57` | 按 `charset` 编解码；`bodyBytes` 优先于 `body`；保留请求头大小写；超时/重定向/网络错误包装为 `ParserException`（`http`） | `core/engine/dart_io_source_http_client_test.dart` | 无运行证据 |
| 发现 JSON `style` / `infoMap` | 部分实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:136-145,164-237,241-251`；`apps/reader/lib/core/parser/parse_models.dart:45-141,143-178` | 语义待验证：`style` 按已知 Flexbox 参数键名解析为 `ExploreLayout`（未识别键入 `extra`）；`infoMap` 解析为标量 `infoFields`（嵌套值丢弃）；只有解析，**未接入渲染** | `core/parser/explore_test.dart:17` | 无运行证据 |
| HTTP 代理（`proxy`）传输 | 已实现 | 待验证 | `apps/reader/lib/core/engine/dart_io_source_http_client.dart:65-75,305-340` | 代理地址不可解析 / 认证格式错误抛 `ArgumentError`；`socks*://` / `https://` 代理不支持；首次请求时按需构造临时 `HttpClient` 并设置 `findProxy` | 无 | 无运行证据 |
| HTTP `dnsIp` 解析 | 已实现 | 待验证 | `apps/reader/lib/core/engine/dart_io_source_http_client.dart:74-82,345-360` | 非 IP 抛 `ArgumentError`；通过 `connectionFactory` + `Socket.startConnect` 直连指定 IP（平台说明见文件头 `:30-33`）；与 `proxy` 互斥 | 无 | 无运行证据 |
| HTTP 重定向中间 `Set-Cookie` | 已实现 | 待验证 | `apps/reader/lib/core/engine/dart_io_source_http_client.dart:16-17,43,116-215,172-178,241-244` | 手动逐跳跟随重定向（最多 5 次），逐跳收集 `Set-Cookie` 并写入 CookieStore；最终响应的 `setCookieHeaders` 包含链路各跳；超过 5 次抛 `RedirectException` | `core/engine/dart_io_source_http_client_test.dart` | 无运行证据 |
| 并发限速（`concurrentRate` 执行） | 部分实现 | 待验证 | `apps/reader/lib/core/engine/source_rate_limiter.dart:15-57`（`ConcurrentRate` 解析）、`:82-171`（预约制限速器）、`:174-228`（预约状态）；`apps/reader/lib/core/impl/default_book_source_validator.dart:171-185` | 语义待验证：限速器本身已实现（单值间距 / `次数/窗口` 两种假设），但**尚未接入 `SourceParser` 请求入口**（`source_rate_limiter.dart:81` 注释；全库无调用方）；等待超时抛 `TimeoutException`、取消抛 `SourceRateCancelledException` | 无 | 无运行证据 |
| 登录 UI JSON 数组 / `{"version":2}` 动态协议（`loginUi(state)` / `loginAction(action, state, form)`） | 未实现 | 待验证 | `apps/reader/lib/core/models/book_source.dart:25,70`（仅模型字段，无登录流程） | 无 | 无 | 无运行证据 |

## 5. JS 全局与 `java.*` 成员（规范 §1 :24-28）

| 条目 | 实现状态 | 验证状态 | 代码路径 | 诊断行为 | 用例或夹具 | 验证证据 |
| --- | --- | --- | --- | --- | --- | --- |
| JS 引擎接入（`JsEvaluator` 实现与注入） | 明确诊断 | 待验证 | `apps/reader/lib/core/engine/js_evaluator.dart:8-19,44-66`；`apps/reader/lib/core/services/app_services.dart:115`（`DefaultRuleEngine()` 未注入） | `UnsupportedJsEvaluator` 返回空结果并记日志 `[js] 当前未接入 JS 引擎，@js / <js> / JS 模板暂不支持`，并携带 `E_CAPABILITY_UNSUPPORTED` 诊断（capability=`js`）；MCP `eval_js` 返回 `当前未接入 JS 引擎，eval_js 暂不支持` | `core/engine/rule_engine_test.dart:409,423` | 无运行证据 |
| JS 全局变量 `java`/`result`/`src`/`book`/`chapter`/`source`/`cookie`/`cache`/`title`/`nextChapterUrl`/`isFromBookInfo`（`baseUrl`、`source.getVariable('x')` 仅 `{{}}` 模板子集，见 §3） | 未实现 | 待验证 | 仓库内无 JS 全局作用域实现（`apps/reader/lib/core/engine/js_evaluator.dart:8-19` 为接口，无引擎） | 无（无 JS 执行环境） | 无 | 无运行证据 |
| `java.*` 网络请求：`ajax`/`ajaxAll`/`connect`/`get`/`post`/`head` | 未实现 | 待验证 | 仓库内无实现 | 无 | 无 | 无运行证据 |
| `java.*` 编码 / 摘要 / 加解密：`base64Encode`/`base64Decode`/`md5Encode`/`md5Encode16`/`createSymmetricCrypto`/`createAsymmetricCrypto`/`createSign`/`HMacBase64`/`HMacHex`/`digestHex`/`digestBase64Str`/`encodeURI`/`htmlFormat` | 未实现 | 待验证 | 仓库内无实现 | 无 | 无 | 无运行证据 |
| `java.*` 文本 / 时间 / 随机 / 并发 / 字符串：`s2t`/`t2s`/`timeFormat`/`timeFormatUTC`/`randomUUID`/`getWebViewUA`/`lock`/`singleFlight`/`getString`/`getStringList` | 未实现 | 待验证 | 仓库内无实现 | 无 | 无 | 无运行证据 |
| `java.*` 日志 / UI / 外部动作：`log`/`toast`/`longToast`/`startBrowser`/`startBrowserAwait`/`openUrl`/`searchBook`/`addBook`/`open`/`showPhoto`/`upLoginData` | 未实现 | 待验证 | 仓库内无实现 | 无 | 无 | 无运行证据 |
| `java.*` 文件与压缩：`unzipFile`/`unrarFile`/`un7zFile`/`unArchiveFile`/`cacheFile`/`deleteFile`/`readTxtFile` | 未实现 | 待验证 | 仓库内无实现 | 无 | 无 | 无运行证据 |
| `java.webView`：`webView`/`webViewGetSource`/`webViewGetOverrideUrl` | 未实现 | 待验证 | 仓库内无实现 | 无（无 WebView 引擎；能力未接入类错误码已预留：`apps/reader/lib/core/contracts/rule_engine.dart:10-21`） | 无 | 无运行证据 |
| `source.*`：`get`/`put`、`getVariable`/`putVariable`、`getHeaderMap`、`getLoginHeader`/`putLoginHeader`/`removeLoginHeader`、`getLoginInfo`/`putLoginInfo`/`removeLoginInfo`、`refreshExplore`/`refreshJSLib`、`getKey` | 未实现 | 待验证 | 仓库内无实现（`source.getVariable('x')` 仅在 `{{}}` 模板子集，`apps/reader/lib/core/engine/default_rule_engine.dart:597-602`） | 无 | `core/engine/rule_engine_test.dart:363,373`（仅模板子集） | 无运行证据 |
| `book.*`：`name`/`bookUrl`/`tocUrl`/`getVariable`/`putVariable` | 未实现 | 待验证 | 仓库内无实现 | 无 | 无 | 无运行证据 |
| `chapter.*`：`title`/`url`/`index`/`tag`/`getVariable`/`putVariable`/`putImgUrl`/`putLyric`/`update` | 未实现 | 待验证 | 仓库内无实现 | 无 | 无 | 无运行证据 |
| `cookie.*`：`getCookie`/`setCookie`/`removeCookie`/`replaceCookie`/`setWebCookie` | 未实现 | 待验证 | 仓库内无实现（底层 Cookie 存储自身启用：`apps/reader/lib/core/engine/in_memory_cookie_store.dart:9`） | 无（JS 桥接方法不存在） | 无 | 无运行证据 |
| `cache.*`：`get`/`put`/`delete`/`getFile`/`putFile`/`getFromMemory`/`putMemory`/`deleteMemory` | 未实现 | 待验证 | 仓库内无实现 | 无 | 无 | 无运行证据 |

## 6. 事件回调与 `mainJs` 契约（规范 §1 :29-30）

| 条目 | 实现状态 | 验证状态 | 代码路径 | 诊断行为 | 用例或夹具 | 验证证据 |
| --- | --- | --- | --- | --- | --- | --- |
| `eventListener` 与 20 个事件回调（`clickBookName`、`longClickBookName`、`clickAuthor`、`longClickAuthor`、`clickCustomButton`、`longClickCustomButton`、`clickShareBook`、`clickClearCache`、`clickCopyBookUrl`、`clickCopyTocUrl`、`clickCopyPlayUrl`、`clickBookLabel`、`longClickBookLabel`、`addBookShelf`、`delBookShelf`、`saveRead`、`startRead`、`endRead`、`startShelfRefresh`、`endShelfRefresh`） | 未实现 | 待验证 | `apps/reader/lib/core/models/book_source.dart:43,90`（`eventListener` 仅存取）；无事件分发与回调执行 | 无（事件不派发，无日志） | 无 | 无运行证据 |
| `mainJs` 单文件书源契约（`config`/`source`/`sourceApi` 与 `search`/`explore`/`getBookInfo`/`getChapters`/`getContent`/`getContentBatch`/登录） | 未实现 | 待验证 | 无执行入口（`apps/reader/lib/core/services/source_checker.dart:200-211` 仅在校验时报不支持；`apps/reader/lib/services/mcp/mcp_tools.dart:782` 仅判定 `isJsSource`） | 校验时 `纯 JS 书源暂不支持校验` | `core/services/source_checker_test.dart` | 无运行证据 |
| 纯 JS 书源识别（`isJsSource`） | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:782`；`apps/reader/lib/core/services/source_checker.dart:200-211` | 仅识别与提示，不执行 | `services/mcp/mcp_tools_test.dart`、`core/services/source_checker_test.dart` | 无运行证据 |

## 7. 流水线特性（跨字段聚合视图）

| 条目 | 实现状态 | 验证状态 | 代码路径 | 诊断行为 | 用例或夹具 | 验证证据 |
| --- | --- | --- | --- | --- | --- | --- |
| 搜索流水线（`searchUrl` → `ruleSearch` → `checkKeyWord` → 相对 `bookUrl`） | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:34-69,946-1088` | 缺配置/无结果/缺字段抛 `ruleMissing`/`emptyResult`；HTTP 失败抛 HTTP 错误（含状态码与 URL）；规则求值异常包装为 `ruleEvaluation` | `core/parser/search_test.dart:50-336` | 无运行证据 |
| 发现流水线（`exploreUrl` JSON → 分类 `pageUrl` → `ruleExplore`） | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:76-294` | 同搜索；分类 URL 为空抛 `ruleMissing` | `core/parser/search_test.dart:339-421`、`core/parser/explore_test.dart` | 无运行证据 |
| 详情流水线（`ruleBookInfo.init` → 字段 → `tocUrl` 回退） | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:295-446` | 缺 `bookUrl` 抛 `ruleMissing`；字段无结果抛 `emptyResult`；HTTP 失败抛 HTTP 错误 | `core/parser/book_info_test.dart:50-190` | 无运行证据 |
| 目录分页（`nextTocUrl`，最多 `maxPages` 默认 20，防循环） | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:448-585`（`maxPages` 默认 `:20-27`） | 分页第 2 页 HTTP 失败抛 HTTP 错误（含失败页 URL）；无章节抛 `emptyResult` | `core/parser/toc_test.dart:89,132,279` | 无运行证据 |
| 正文分页（`nextContentUrl` 合并，`title` 只取首页，防循环） | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:593-726` | 缺配置/无结果抛 `ruleMissing`/`emptyResult`；HTTP 失败抛 HTTP 错误 | `core/parser/content_test.dart:43,207` | 无运行证据 |
| 正文批量回退（`contentBatch`，`maxBatchSize` 上限 50） | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:593-726,855-863` | 无结果且无 `contentBatch` 抛 `emptyResult`；越界 `maxBatchSize` 收敛到 `[1, 50]` | `core/parser/content_test.dart:75,107,134,154` | 无运行证据 |
| 正文替换（`replaceRegex`：`##`、`###`、`/pattern/flags`） | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:1166-1219`；`apps/reader/lib/core/parser/rule_parser.dart:9` | 非法正则抛 `invalidFormat`（含规则原文） | `core/parser/content_test.dart:227-266`、`core/engine/rule_engine_test.dart:273-301` | 无运行证据 |
| 资源 URL 提取（`ruleContent.sourceRegex` → `ContentResult.resources`） | 已实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:711-717,1225-1252`；`apps/reader/lib/core/parser/parse_models.dart:298` | 语义待验证：取首个非空捕获组或整匹配，解析为绝对 URL 并去重保序；非法正则抛 `invalidFormat` | 夹具 `core/fixtures.dart:92` | 无运行证据 |
| 图片显示模式（`ruleContent.imageStyle` → `ContentResult.imageStyle`） | 部分实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:728-741`；`apps/reader/lib/core/parser/parse_models.dart:269-277,301` | 语义待验证：仅解析为 `ContentImageStyle` / `ContentImageMode`，未接入渲染；未知取值记为 `unknown` | 夹具 `core/fixtures.dart:94` | 无运行证据 |
| 发现排版与信息映射（`exploreUrl.style` / `infoMap`） | 部分实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:136-145,164-251`；`apps/reader/lib/core/parser/parse_models.dart:45-141,143-178` | 语义待验证：`style` 解析为 `ExploreLayout`（未知键入 `extra`），`infoMap` 解析为标量 `infoFields`；未接入渲染 | `core/parser/explore_test.dart:17` | 无运行证据 |
| 段评读取流水线（`reviewUrl` → `ruleReview` → `ReviewResult`） | 部分实现 | 待验证 | `apps/reader/lib/core/parser/source_parser.dart:756-851,1277-1305`；`apps/reader/lib/core/parser/parse_models.dart:308-341` | 语义待验证：整页作为评论容器，`contentRule`/`avatarRule`/`postTimeRule` 以 `all` 模式提取并逐条配对；`enabled=false` → `skipped: true` + `noMatch` 诊断；缺 `reviewUrl`/`contentRule` 抛 `ruleMissing`；无结果抛 `emptyResult`；JS 类与未展开系列字段产出 `E_CAPABILITY_UNSUPPORTED` 诊断；写操作 URL 不发起 | 无 | 无运行证据 |
| 结构化诊断与五态判别（`RuleDiagnosticCode` / `RuleOutcome` / `JsDiagnostic`） | 已实现 | 待验证 | `apps/reader/lib/core/contracts/rule_engine.dart:5-103,109-230,344-366`；`apps/reader/lib/core/parser/parser_exception.dart:33-55,74-110`；`apps/reader/lib/core/engine/json_path.dart:223-238` | 诊断码分类：能力未接入 / 执行失败 / 超时与取消 / 缺规则 / 无匹配；`RuleOutcome` 优先级 超时 > 能力缺失 > 执行错误 > 缺规则 > 有值 > 无匹配；`ParserException.fromDiagnostic` 保留原诊断并可映射 `outcome` | 无 | 无运行证据 |
| 书源调试会话（`SourceDebugger`：key 形态、互斥、超时、日志、终态） | 已实现 | 待验证 | `apps/reader/lib/core/services/source_debugger.dart:9,57-94,239-248,272-369` | 通道占用抛 `DebugChannelBusyException`（`调试通道占用中，请稍后重试`）；超时记 `[调试超时 Ns，以上为已收到的部分日志]` 并终态 -1；错误日志带阶段/字段/规则/URL/状态码 | `core/services/source_debugger_test.dart`、`services/debug_ws/book_source_debug_ws_test.dart` | 无运行证据 |
| 候选书源验证链（search → explore 回落 → bookInfo → toc → content） | 已实现 | 待验证 | `apps/reader/lib/core/services/source_debugger.dart:380-662` | 每阶段失败记录 `ok=false` 并继续/跳过；错误文案经 `HttpLogSanitizer.redactBody` 脱敏 | `core/services/source_debugger_test.dart`、`services/mcp/mcp_tools_test.dart` | 无运行证据 |
| 书源检查（四状态、50 URL 上限、超时/取消、纯 JS 诊断） | 已实现 | 待验证 | `apps/reader/lib/core/services/source_checker.dart:8-20,61-80,114-167,175-252` | 失败/通过/无法校验/未完成四段汇总；超过 50 个 URL 报上限；纯 JS 报 `纯 JS 书源暂不支持校验`；缺 `bookList` 报 `searchUrl 已配置但缺少 ruleSearch.bookList` | `core/services/source_checker_test.dart` | 无运行证据 |
| 非文本书源（`bookSourceType` 1–4）媒体内容解析与渲染 | 未实现 | 待验证 | `apps/reader/lib/core/models/book_source.dart:51,59-60`（仅有类型取值与校验，无运行时分支） | 无 | 无 | 无运行证据 |

## 8. MCP / 调试 WebSocket / Web 服务 API（规范 §2-§4）

### 8.1 MCP Server（规范 §2）

| 条目 | 实现状态 | 验证状态 | 代码路径 | 诊断行为 | 用例或夹具 | 验证证据 |
| --- | --- | --- | --- | --- | --- | --- |
| MCP 端点与安全（`127.0.0.1:1236/mcp`、`X-Legado-Token`、Host/Origin 白名单、无 CORS 预检、`serverInfo.name = "legado"`、4 MiB 请求体上限） | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_config.dart:1-33`；`apps/reader/lib/services/mcp/mcp_access.dart:7,39`；`apps/reader/lib/services/mcp/mcp_server.dart:55-57,129,344-378` | 令牌不符拒绝；Host/Origin 不符拒绝；请求体超限拒绝 | `services/mcp/mcp_server_test.dart` | 无运行证据 |
| JSON-RPC 方法（`initialize`、`notifications/initialized`、`notifications/cancelled`、`ping`、`tools/list`、`tools/call`、`DELETE` 会话终止） | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_server.dart:349-445,218-246` | 未知方法/未知工具返回 JSON-RPC 错误（-32601 / `未知工具`）；`server/discover` 明确回 -32601 | `services/mcp/mcp_server_test.dart:283,440,517,643` | 无运行证据 |
| MCP `resources` / `prompts` | 未实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_server.dart:344-441`（未注册 `resources/*`、`prompts/*`） | 未知方法返回 -32601 `Method not found` | `services/mcp/mcp_server_test.dart:517` | 无运行证据 |
| 工具结果文本与截断（`TRUNCATE_LIMIT = 100000`） | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_format.dart:3` | 结果超限截断 | `services/mcp/mcp_tools_test.dart` | 无运行证据 |
| 工具 `save_source` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:267-287,529-604` | 只生成草案，不直接写正式库；需本机 App 确认 | `services/mcp/mcp_tools_test.dart` | 无运行证据 |
| 工具 `debug_source` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:289-327,606-680` | 支持草案验证 / 候选书源验证 / 已保存书源 url+key 调试；多源数组报文返回通用文案 | `services/mcp/mcp_tools_test.dart:1073` | 无运行证据 |
| 工具 `list_sources` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:329-341,761-787` | 无（返回 `共 N 条` 与数组；含 `isJsSource`） | `services/mcp/mcp_tools_test.dart` | 无运行证据 |
| 工具 `get_source` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:340-350,789-797` | 书源不存在返回错误 | `services/mcp/mcp_tools_test.dart` | 无运行证据 |
| 工具 `delete_sources` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:352-368,798-866` | 未找到可删除书源时返回相应文案 | `services/mcp/mcp_tools_test.dart` | 无运行证据 |
| 工具 `get_http_logs` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:370-384,915-933` | 无 | `services/mcp/mcp_tools_test.dart:589` | 无运行证据 |
| 工具 `get_http_log` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:386-396,935-943` | 日志不存在返回错误 | `services/mcp/mcp_tools_test.dart:589` | 无运行证据 |
| 工具 `set_http_log_recording` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:398-408,945-957` | 无 | `services/mcp/mcp_tools_test.dart:589` | 无运行证据 |
| 工具 `get_cookies` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:410-420,959-964` | 无 | `services/mcp/mcp_tools_test.dart:654` | 无运行证据 |
| 工具 `set_cookie` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:422-436,966-983` | 参数校验失败返回错误 | `services/mcp/mcp_tools_test.dart:654` | 无运行证据 |
| 工具 `clear_cookies` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:438-448,985-1008` | 无 | `services/mcp/mcp_tools_test.dart:654` | 无运行证据 |
| 工具 `eval_js` | 明确诊断 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:451,1010-1024` | 返回 `当前未接入 JS 引擎，eval_js 暂不支持` | `services/mcp/mcp_server_test.dart:440`、`services/mcp/mcp_tools_test.dart` | 无运行证据 |
| 工具 `check_source` | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:470-485,1027` | 复用 `SourceChecker` 四状态与失败汇总 | `services/mcp/mcp_tools_test.dart`、`core/services/source_checker_test.dart` | 无运行证据 |
| 工具 `list_drafts`（本项目新增） | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:487-493,868-894` | 无 | `services/mcp/mcp_tools_test.dart:48` | 无运行证据 |
| 工具 `get_draft`（本项目新增） | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:495-505,896-913` | 草案不存在返回错误 | `services/mcp/mcp_tools_test.dart:48` | 无运行证据 |
| 工具集合语义（上游 13 工具 + 本项目新增 `list_drafts`/`get_draft` = 15；不提供 confirm/cancel） | 已实现 | 待验证 | `apps/reader/lib/services/mcp/mcp_tools.dart:264-505`；`apps/reader/lib/services/mcp/mcp_server.dart:385-435` | 未知工具报 `未知工具`；本机 App 确认是唯一提交入口 | `services/mcp/mcp_tools_test.dart:17-65`、`services/mcp/mcp_server_test.dart:283` | 无运行证据 |
| 调试通道互斥与占用文案（`debugMutex`） | 已实现 | 待验证 | `apps/reader/lib/core/services/source_debugger.dart:9,277-279`；`apps/reader/lib/services/mcp/mcp_tools.dart:606-680` | `调试通道占用中，请稍后重试` | `core/services/source_debugger_test.dart`、`services/mcp/mcp_tools_test.dart` | 无运行证据 |

### 8.2 调试 WebSocket（规范 §3）

| 条目 | 实现状态 | 验证状态 | 代码路径 | 诊断行为 | 用例或夹具 | 验证证据 |
| --- | --- | --- | --- | --- | --- | --- |
| 路由 `/bookSourceDebug`、`/rssSourceDebug`、`/searchBook`；其余 404 `WebSocket route not found` | 已实现 | 待验证 | `apps/reader/lib/services/debug_ws/ws_protocol.dart:7-19,29`；`apps/reader/lib/services/debug_ws/debug_ws_server.dart:107-120,203-217` | 未知路径 404 `WebSocket route not found`；非 upgrade 400；Host/Origin 失败 403 `Forbidden` | `services/debug_ws/debug_ws_handshake_test.dart`、`services/debug_ws/ws_protocol_test.dart` | 无运行证据 |
| 握手令牌子协议（`legado` 第一项；`legado, legado.token.<base64url 无填充>`；403 `Web 书源访问令牌未配置或不正确`；关闭保护时只需 `legado`） | 已实现 | 待验证 | `apps/reader/lib/services/debug_ws/ws_protocol.dart:23-26,61-92`；`apps/reader/lib/services/debug_ws/debug_ws_server.dart:145-163` | 校验失败 403 `Web 书源访问令牌未配置或不正确` | `services/debug_ws/ws_protocol_test.dart`、`services/debug_ws/debug_ws_handshake_test.dart` | 无运行证据 |
| 首条消息认证（`{key, tag}`；10s 超时 close 1008 `认证超时`；非 JSON 1008 `认证数据格式错误`；缺 key/tag 提示；书源不存在；通道占用） | 已实现 | 待验证 | `apps/reader/lib/services/debug_ws/ws_protocol.dart:41-58,111-128`；`apps/reader/lib/services/debug_ws/ws_sessions.dart:22-109`；`apps/reader/lib/services/debug_ws/debug_ws_config.dart:8`；`apps/reader/lib/core/services/source_debugger.dart:9,57-94,277-279` | close 1008 `认证超时` / `认证数据格式错误`；缺内容提示 `The input content cannot be empty`；书源不存在；通道占用文案 | `services/debug_ws/book_source_debug_ws_test.dart`、`services/debug_ws/ws_protocol_test.dart` | 无运行证据 |
| `key` 形态（关键词、`名称::发现URL`、详情页 URL、`++目录URL`、`--正文URL`） | 已实现 | 待验证 | `apps/reader/lib/core/services/source_debugger.dart:20-35,57-94,680-693` | 空 key / 缺 URL 抛 `FormatException`（`调试 key 不能为空` / `目录调试 key 缺少 URL` 等） | `core/services/source_debugger_test.dart` | 无运行证据 |
| 服务端输出（纯文本逐行日志带耗时前缀；state 10/20/30/40 不发送；1000/-1 后 close 1000 `调试结束`；每 30s ping） | 已实现 | 待验证 | `apps/reader/lib/core/services/source_debugger.dart:239-248,295,299-314`；`apps/reader/lib/services/debug_ws/ws_sessions.dart:192-217`；`apps/reader/lib/services/debug_ws/debug_ws_config.dart:9` | 日志前缀 `[+Nms] `；超时日志 + 终态 -1；终态后 close 1000 `调试结束` / 1008 `调试失败` | `services/debug_ws/book_source_debug_ws_test.dart` | 无运行证据 |
| `/searchBook`（`{key}` → `SearchBook` 数组 JSON → close 1000 `Search finish`；并发与单源超时） | 已实现 | 待验证 | `apps/reader/lib/services/debug_ws/ws_sessions.dart:260-326`；`apps/reader/lib/services/debug_ws/debug_ws_config.dart:13-14,47-51` | 单源超时跳过；失败 close 1008 `搜索失败`；正常 close 1000 `Search finish` | `services/debug_ws/book_search_ws_test.dart` | 无运行证据 |
| `/rssSourceDebug`（订阅源调试） | 部分实现 | 待验证 | `apps/reader/lib/services/debug_ws/ws_sessions.dart:239-252`；`apps/reader/lib/services/debug_ws/debug_ws_server.dart:209-210` | 路由与认证已实现；核心层无订阅源仓库，连通认证后统一发送 `订阅源不存在` 并关闭 | `services/debug_ws/book_source_debug_ws_test.dart`、`services/debug_ws/debug_ws_handshake_test.dart` | 无运行证据 |
| 连接保护与关闭语义（403 `Forbidden`、503 `连接数已达上限`、close 1009 `消息过大`、close 1001 `服务停止`） | 已实现 | 待验证 | `apps/reader/lib/services/debug_ws/debug_ws_server.dart:121-175,190-200,228-234`；`apps/reader/lib/services/debug_ws/ws_sessions.dart:62-109`；`apps/reader/lib/services/debug_ws/ws_protocol.dart:35-49` | 对应 403/503 响应与 1009/1001 关闭原因 | `services/debug_ws/debug_ws_handshake_test.dart` | 无运行证据 |

### 8.3 Web 服务 API（规范 §4 :61-65）

| 条目 | 实现状态 | 验证状态 | 代码路径 | 诊断行为 | 用例或夹具 | 验证证据 |
| --- | --- | --- | --- | --- | --- | --- |
| Web 服务 API（端口 1234，GET `/getBookSource`、`/getBookSources` 等与 POST `/saveBookSource`、`/saveJsSource`、`/startBookSourceCheck` 等全部路由） | 未实现 | 待验证 | 仓库内无实现（`apps/reader/lib/` 仅两处 `HttpServer.bind`：`apps/reader/lib/services/mcp/mcp_server.dart:129`、`apps/reader/lib/services/debug_ws/debug_ws_server.dart:77`） | 无（无 1234 端口服务） | 无 | 无运行证据 |
| Web API 令牌保护（`X-Legado-Token`、强制令牌写路由名单、读接口令牌、CORS `Access-Control-Allow-Headers`） | 未实现 | 待验证 | 仓库内无实现（MCP 的 `X-Legado-Token` 属 §8.1，非 Web API） | 无 | 无 | 无运行证据 |
| Web API 书源覆盖保留语义（保留启用状态、发现开关、排序、权重、响应时间与未声明的原分组；无实质变化不改 `lastUpdateTime`） | 未实现 | 待验证 | 仓库内无实现；Flutter 导入同 URL 书源直接覆盖，不保留旧分组与旧开关（见 `docs/design/modu-ui-handoff/fixtures/README.md:88`） | 无 | `features/reader/source_import_service_test.dart` | 无运行证据 |
