# Legado 兼容协议清单

> **锁定版本**：`LegadoTeam/legado` @ commit `92c0a278fffcdef5d5d977711f85971592380c14`（2026-12-23 调研），最近 tag `3.26122300`。
> 本文档为兼容协议实现的基准，全部内容以该 commit 为准。

## 0. 锁定参考版本
- 仓库：`LegadoTeam/legado`，默认分支 `master`，HEAD = **`92c0a278fffcdef5d5d977711f85971592380c14`**（提交时间 2026-12-22T17:21:56Z，提交 `ci: 限制蓝奏上传的重试时长并记录每次上传结果 (#1470)`），调研日期 2026-12-23。
- 最近发版 tag：`3.26122300` = `d5a495c68bae09ff97b1965abd4e2b858a74a458`；`beta` = `e8c1069a717af39295b0ec2f0df2def9b77b8fe9`。
- 以下全部以 `92c0a27` 为准。来源前缀省略：`app/src/main/java/io/legado/app/`。

## 1. 书源规范（`data/entities/BookSource.kt`、`data/entities/rule/*.kt`、`assets/web/help/md/ruleHelp.md`、`model/analyzeRule/AnalyzeRule.kt`）

**顶层字段**：`bookSourceUrl`（主键）、`bookSourceName`、`bookSourceGroup`、`bookSourceType`（0 文本 / 1 音频 / 2 图片 / 3 文件 / 4 视频）、`bookUrlPattern`、`customOrder`、`enabled`、`enabledExplore`、`jsLib`、`enabledCookieJar`、`concurrentRate`、`header`、`loginUrl`、`loginUi`、`loginCheckJs`、`coverDecodeJs`、`bookSourceComment`、`variableComment`、`lastUpdateTime`、`respondTime`（默认 180000）、`weight`、`exploreUrl`、`exploreScreen`、`ruleExplore`、`searchUrl`、`ruleSearch`、`ruleBookInfo`、`ruleToc`、`ruleContent`、`ruleReview`、`mainJs`（纯 JS 单文件书源）、`eventListener`、`customButton`。

> 本机唯一性/校验说明（2026-12-26 初版 `fix/reader-same-url-sources` 为历史口径；2027-01-01 判重/校验口径变更后以下段为准；非上游协议字段）：本机导入判重/更新身份为「导入原始 URL（trim）+ 书源名称（trim）」，不再以 `canonicalSourceUrl` 判重；同批同身份重复按同站变体新增（取消不可选的「冲突」状态，`conflictCount` 恒为 0），已在库同身份按 `lastUpdateTime` 走 update/existing。`BookSource` 新增内部字段 `rawBookSourceUrl`（存储键 `_rawBookSourceUrl`，`toInternalJson` 保留、导出外部 JSON 不带、旧数据 null）；同址异名仍以内部 `sourceKey` 区分并可同时保留，旧数据与真实 URL 不变。校验放宽：`bookSourceUrl` 为空/格式非法、`bookSourceName` 为空为 warning（不阻断导入）；其它字段类型/范围校验保持 error；`canonicalSourceUrl` 对非法 URL 回退 trim 原文（不抛异常）；空/控制字符 canonical 的 `sourceKey` 使用摘要生成键。2026-12-26 原口径（「规范 URL」与「去除两端空格后的名称」都相同才判重、有效 http(s) 地址校验不放宽）作为历史记录保留，已被本次对齐 Legado 全量导入的变更替代（Legado 以书源 URL 为主键、不做 URL 格式校验；真实 36 MB / 9,467 条附件空库 add=9467 / conflict=0 / invalid=0，详见 [book-source-large-import](../versions/book-source-large-import/README.md)）。

**规则对象字段**：
- `SearchRule`/`ExploreRule`（`BookListRule`）：`checkKeyWord`（仅搜索）、`bookList`、`name`、`author`、`intro`、`kind`、`lastChapter`、`updateTime`、`bookUrl`、`coverUrl`、`wordCount`
- `BookInfoRule`：`init`、`name`、`author`、`intro`、`kind`、`lastChapter`、`updateTime`、`coverUrl`、`tocUrl`、`wordCount`、`canReName`、`downloadUrls`
- `TocRule`：`preUpdateJs`、`chapterList`、`chapterName`、`chapterUrl`、`formatJs`、`isVolume`、`isVip`、`isPay`、`updateTime`、`nextTocUrl`
- `ContentRule`：`content`、`subContent`、`title`、`nextContentUrl`、`webJs`、`sourceRegex`、`replaceRegex`、`imageStyle`、`imageDecode`、`payAction`、`callBackJs`、`contentBatch`、`maxBatchSize`（上限 `MAX_CONTENT_BATCH_SIZE = 50`）
- `ReviewRule`（段评）：`reviewUrl`、`avatarRule`、`contentRule`、`postTimeRule`、`reviewQuoteUrl`、`voteUpUrl`、`voteDownUrl`、`postReviewUrl`、`postQuoteUrl`、`deleteUrl`、`enabled`，以及 `summary*`、`reviewDetail*`、`detail*`、`reply*` 系列。

**规则语法**（`ruleHelp.md` + `AnalyzeRule.kt`）：标志 `@@` 默认（可省）、`@XPath:`（`//` 开头可省）、`@Json:`（`$.`/`$[` 开头可省）、`@css`/`@CSS:`、`:` 正则（仅列表/目录）、`@js`/`<js>`、`{{}}` JS 模板、`@get:` 取参。组合分隔符 `&&`、`||`、`%%`（`RuleAnalyzer.splitRule`：`||` 取首个非空，`%%` 交叉合并，`&&` 拼接合并）；`##` 正则替换。URL 参数选项：`{"js":...}`、`{"bodyJs":...}`、`{"dnsIp":...}`（不可与 proxy 同用）、`{"proxy":"socks5://..."}`、`{"timeout":5000,"followRedirects":false}`、`{"method":"POST","body":...}`；URL 模板 `{{page}}`、`{{key}}`。并发率 `1000` 或 `20/60000`。登录 UI：JSON 数组（`text`/`password`/`button`/`toggle`/`select`），或 `{"version":2}` 动态协议（`loginUi(state)` / `loginAction(action, state, form)`）。发现 URL 为 JSON（`title`/`url`/`style`/`infoMap`）。

> 本机地址模板口径（2026-12-26，`fix/reader-same-url-sources`，开发中，待复验；非上游协议字段）：搜索（`searchUrl`）与分类加载（`exploreUrl` 分类地址）读取当前书源真实 `bookSourceUrl`，不使用同址异名内部 `sourceKey`；保留 `{{key}}` 的 URL 编码与 `{{page}}` 的页码语义，采用单次白名单展开并支持 `{{source.getBookSourceUrl()}}`。本轮不承诺通用 JS 模板或其他 `source.*` 函数，未知表达式不执行、不当作字面量或空串，在请求前给出不泄露原始表达式的诊断。能构造请求仅表示地址构造与校验通过，不代表公网能取得结果，也不构成联网搜索成功的证据；相关用例见 `core/parser/search_url_template_test.dart`（本轮未执行运行验证）。

> 本机 JS 子集口径（2026-12-26，`fix/reader-same-url-sources`，开发中，待复验；非上游协议能力）：默认规则引擎无通用 JS 运行时，也未接入 `java.*`/`source.*`/`book.*` 等 JS 桥接；仅对 `@js:`/`<js>` 的非模板路径支持受限静态纯字符串后处理：精确的 `String(result).split(<分隔符>).join(<连接符>)` 或 `result.split(<分隔符>).join(<连接符>)`，分隔符为字符串字面量或 `String.fromCharCode(数字[, 数字...])`（最多 4 个码点），连接符仅字符串字面量，末尾可带一个分号；不执行真实 JS，不支持正则、变量、条件、查表、循环或额外语句。`{{}}` 与 `##$##` 模板不走该子集。超出子集时返回空并记日志与 `E_CAPABILITY_UNSUPPORTED` 诊断（capability=`js`）；注入 `JsEvaluator` 时优先委托。可选基础规则（`基础@js:脚本`）无匹配时：未注入仍对脚本做受限判定以保留诊断和日志后返回空；注入时不调用求值器、直接返回空且无诊断。相关用例见 `core/engine/static_pure_js_rule_test.dart`、`core/engine/rule_engine_test.dart:409`（本轮未执行运行验证）。

> 本机规则取值与 replaceRegex 口径（2027-01-01，fix-textnodes，开发中，待复验；对齐上游 `AnalyzeByJSoup` 的 `textNodes` 与 `AnalyzeRule.getString`）：规则取值新增 `@textNodes`（写法 `选择器@textNodes` 或规则末段 `textNodes`），取元素的**直接文本节点**（`element.textNodes()`），逐个裁剪空白字符 `<= ' '`（只裁 code unit `<= 0x20` 的首尾字符，NBSP 等更宽空白保留），非空者用 `\n` 连接；不含后代元素文本，无匹配或无直接文本节点时返回空。`@text` 仍取元素聚合全文，`@ownText`、`@html`、`@outerHtml`、`@all`、`@innerHtml`、`@tag` 与属性名提取语义不变。`ContentRule.replaceRegex` 走 `AnalyzeRule.getString`：除 `##pattern##replacement`、`##pattern##`、`/pattern/flags`（`i`/`m`/`s`）与裸正则（按 `replaceAll` 字面量替换，不展开 `$1`）外，支持 `@js:` / `<js>...</js>` 脚本形态——脚本全局 `result` 为当前正文文本，脚本返回的字符串即替换后的正文（返回空串表示正文被全部过滤）。本机 @js: 脚本未注入求值器、抛出异常或结果不可用时保留原文并记日志（不吞掉正文）；非 JS 形态的非法正则仍按既有 `invalidFormat` 诊断报错。**接线状态**：`source_parser.dart` 的 `_applyReplaceRegex` 已接线到 `RegexRule.applyReplaceRule`（`runJs` 经 `jsEvaluator` 以当前正文为 `result`、上下文取章节页面地址；正文文本路径与图文块文本块均生效），正文阶段 `@js:` / `<js>` 替换规则可用；脚本降级保留原文并在操作日志记「正文替换降级」固定事件。相关用例见 `core/engine/legado_text_nodes_rule_test.dart`、`core/engine/replace_regex_js_rule_test.dart` 与 `core/parser/content_replace_regex_js_test.dart`（端到端正文接线；本轮未做真实站点联网验证）。

**JS 桥接**（`assets/web/help/md/jsHelp.md`，Rhino 引擎 HtmlUnit Core JS 5.3.0-legado.4）：全局变量 `java`、`baseUrl`、`result`、`book`、`chapter`、`source`、`cookie`、`cache`、`title`、`src`、`nextChapterUrl`、`isFromBookInfo`。
- `java.*` 主要：`ajax`/`ajaxAll`/`connect`/`get`/`post`/`head`、`log`、`toast`/`longToast`、`base64Encode/Decode`、`md5Encode`/`md5Encode16`、`createSymmetricCrypto`/`createAsymmetricCrypto`/`createSign`、`HMacBase64`/`HMacHex`、`digestHex`/`digestBase64Str`、`encodeURI`、`htmlFormat`、`s2t`/`t2s`、`timeFormat`/`timeFormatUTC`、`randomUUID`、`getWebViewUA`、`webView`/`webViewGetSource`/`webViewGetOverrideUrl`、`startBrowser`/`startBrowserAwait`/`openUrl`、`unzipFile`/`unrarFile`/`un7zFile`/`unArchiveFile`、`cacheFile`/`deleteFile`/`readTxtFile`、`searchBook`/`addBook`/`open`/`showPhoto`、`upLoginData`、`lock`/`singleFlight`、`getString`/`getStringList`。
- `source.*`：`get`/`put`、`getVariable`/`putVariable`、`getHeaderMap`、`getLoginHeader( Map)`/`putLoginHeader`/`removeLoginHeader`、`getLoginInfo( Map)`/`putLoginInfo`/`removeLoginInfo`、`refreshExplore`、`refreshJSLib`、`getKey`（本机地址模板仅白名单展开 `source.getBookSourceUrl()`，其余 `source.*` 未接入且不在本轮兼容承诺内，见上文地址模板口径）。
- `book.*`：`name`、`bookUrl`、`tocUrl`、`getVariable`/`putVariable`；`chapter.*`：`title`、`url`、`index`、`tag`、`getVariable`/`putVariable`、`putImgUrl`、`putLyric`、`update`。
- `cookie.*`：`getCookie`/`setCookie`/`removeCookie`/`replaceCookie`/`setWebCookie`；`cache.*`：`get`/`put`/`delete`/`getFile`/`putFile`/`getFromMemory`/`putMemory`/`deleteMemory`。
- 回调事件 `event`：`clickBookName`、`longClickBookName`、`clickAuthor`、`longClickAuthor`、`clickCustomButton`、`longClickCustomButton`、`clickShareBook`、`clickClearCache`、`clickCopyBookUrl`、`clickCopyTocUrl`、`clickCopyPlayUrl`、`clickBookLabel`、`longClickBookLabel`、`addBookShelf`、`delBookShelf`、`saveRead`、`startRead`、`endRead`、`startShelfRefresh`、`endShelfRefresh`。
- 纯 JS 单文件书源：`mainJs` 内 `config`、`source`、`sourceApi`，函数契约 `search`/`explore`/`getBookInfo`/`getChapters`/`getContent`/`getContentBatch`/登录。

## 2. MCP Server（`web/mcp/McpToolServer.kt`、`McpFormat.kt`、`McpAccess.kt`、`McpApplication.kt`、`api.md`）
- Streamable HTTP，默认端口 **1236**，路径 **`/mcp`**；请求头 `X-Legado-Token`（令牌保护开启时强制）；Host/Origin 仅允许 `localhost`、`127.0.0.1`、`[::1]` 与设备局域网 IP，无 CORS 预检；`serverInfo.name = "legado"`。工具结果均为文本 content；`TRUNCATE_LIMIT = 100000`（`get_source`/`get_http_log` 上限 200000 字符）。调试通道由 `debugMutex` 互斥（占用时返回"调试通道占用中，请稍后重试"）。
- 上游 Legado 为 **13 个工具**；本项目实现 15 个（在上游 13 个之外新增 `list_drafts`、`get_draft`），并保持草案语义：本项目无 confirm/cancel 工具，草案需在本机 App「Agent 接入」面板确认。
- **上游 13 个工具**（逐项核实）：
  1. `save_source`：`source`(必填，JS 原文或 JSON 对象)、`format`(`js|json`，缺省自动识别) → `已保存：<名>\nbookSourceUrl: <url>`
  2. `debug_source`：`url`、`key`(必填)、`timeoutSec`(默认 120，范围 10..600) → 逐步日志文本，超时附 `[调试超时 Ns，以上为已收到的部分日志]`
  3. `list_sources`：`search`(可选) → `共 N 条` + JSON 数组，每项 `{bookSourceName, bookSourceUrl, bookSourceGroup, enabled, isJsSource}`
  4. `get_source`：`url` → 书源完整 JSON（美化）
  5. `delete_sources`：`urls`(string[]) → `已删除 N 个书源` / `未找到可删除的书源`
  6. `get_http_logs`：`limit`(默认 50) → 摘要行 `#<id> <时间> <方法> <url> -> <statusCode> <duration>ms`
  7. `get_http_log`：`id`(integer) → 单条详情（已脱敏，请求/响应体各 ≤8 KiB）
  8. `set_http_log_recording`：`enabled`(boolean) → 持久化开关，不清空已有记录
  9. `get_cookies`：`url` → 该二级域名持久层+会话层合并的 Cookie 文本
  10. `set_cookie`：`url`、`cookie`（`name=value` 分号分隔）→ 仅合并写持久层
  11. `clear_cookies`：`url` → 清理持久/会话/WebView Cookie
  12. `eval_js`：`js`(必填，≤1 MiB)、`url`(可选绑定书源，不执行 mainJs)、`timeoutSec`(默认 60，范围 5..600) → `-- 结果 --\n<val>\n\n耗时 Xms\n\n-- 日志 --\n<java.log>`
  13. `check_source`：`urls`(最多 50) → 文本汇总（失败 / 通过 / 无法校验 / 未完成 四段）
- 通知：调试与校验期间发 `notifications/message`；请求带 `_meta.progressToken` 时同步发 `notifications/progress`。
- Resources：`legado://help/<文件名>` 只读暴露 `assets/web/help/md/*.md`（如 `jsHelp`、`ruleHelp`、`xpathHelp`），`text/markdown` UTF-8。
- 注解：读工具 `readOnlyHint=true, openWorldHint=false`；本地写 `destructiveHint=true, idempotentHint=true, openWorldHint=false`；`save_source`/`debug_source`/`eval_js`/`check_source` 为 `openWorldWrite`（`destructiveHint=true, idempotentHint=false, openWorldHint=true`）。

## 3. 调试 WebSocket（端口 1235，`web/WebSocketServer.kt`、`web/socket/BookSourceDebugWebSocket.kt`、`BookSearchWebSocket.kt`、`model/Debug.kt`、`api.md`）
- 路由：`/bookSourceDebug`、`/rssSourceDebug`、`/searchBook`，其余 404 `WebSocket route not found`。
- 握手：令牌保护开启时 `Sec-WebSocket-Protocol: legado, legado.token.<令牌 UTF-8 字节 base64url 无填充>`（`legado` 必须第一项），失败 403 `Web 书源访问令牌未配置或不正确`；关闭保护时只需 `legado`。
- 首条消息：JSON `{ "key": "<关键词或入口>", "tag": "<bookSourceUrl>" }`；10 秒内无消息 → close 1008 `认证超时`；非 JSON → close 1008 `认证数据格式错误`；缺 key/tag → 发送提示后正常关闭；书源不存在 → `书源不存在`；通道占用 → `调试通道占用中，请稍后重试`。
- `key` 形式（`debugHelp.md`）：关键词（搜索）、`名称::发现URL`（发现，URL 可含 `{{page}}`）、详情页 URL、`++目录URL`、`--正文URL`。
- 服务端输出：纯文本逐行日志（带耗时前缀），`state ∈ {10,20,30,40}` 不发送；`state == 1000`（解析完成）或 `-1`（错误）发送后 close 1000 `调试结束`；每 30s 服务端 ping。
- `/searchBook`：发送 `{ "key": "<关键词>" }` → 结果以 `GSON.toJson(searchBooks)` 发送（`SearchBook` 数组 JSON），结束 close 1000 `Search finish`。

## 4. Web 服务 API（端口 1234，`api.md`、`web/HttpServer.kt`）
- 认证头 `X-Legado-Token`；访问令牌保护**默认开启**。强制令牌的写路由（`PROTECTED_SOURCE_WRITE_ROUTES`）：`/startBookSourceCheck`、`/stopBookSourceCheck`、`/saveBookSource`、`/saveBookSources`、`/deleteBookSources`、`/saveRssSource`、`/saveRssSources`、`/deleteRssSources`、`/saveReplaceRule`、`/deleteReplaceRule`、`/testReplaceRule`、`/openLegacyReview`、`/runLegacyReview`；`/saveJsSource` 单独校验；HTTP 日志/校验状态读接口（`/getHttpLogs`、`/getHttpLog`、`/getBookSourceCheckStates` 等）同样要求令牌。CORS `Access-Control-Allow-Headers: content-type, x-legado-token`。
- GET：`/getBookSource?url=`、`/getBookSources`、`/getBookSourcesForManagement`、`/getRssSource?url=`、`/getRssSources`、`/getBookshelf`、`/getChapterList?url=`、`/refreshToc`、`/getBookContent?url=&index=`、`/getReplaceRules`、`/cover?path=`、`/image?url=&path=&width=`、`/getReadConfig`、`/getReviewSummary`、`/getReviewDetail`、`/getReviewReplies`。
- POST：`/saveBookSource`、`/saveBookSources`、`/saveJsSource?openedSourceUrl=`（`text/plain; charset=utf-8`，≤1 MiB，须正确 `Content-Length`）、`/deleteBookSources`、`/saveRssSource(s)`、`/deleteRssSources`、`/saveReplaceRule`、`/deleteReplaceRule`、`/testReplaceRule`、`/saveBook`、`/deleteBook`、`/saveBookProgress`、`/addLocalBook`、`/saveReadConfig`、`/openLegacyReview`、`/runLegacyReview`、`/startBookSourceCheck`、`/stopBookSourceCheck`。
- 覆盖已有书源时保留启用状态、发现开关、排序、权重、响应时间与未声明的原分组；无实质变化不改 `lastUpdateTime`。

**参考链接**：`https://github.com/LegadoTeam/legado/blob/92c0a278fffcdef5d5d977711f85971592380c14/api.md`；规则教程 `https://mgz0227.github.io/The-tutorial-of-Legado/`。
