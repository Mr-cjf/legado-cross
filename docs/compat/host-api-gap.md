# 宿主 API 缺口清单

> 静态盘点，记录书源 JS 脚本常用、本仓库 JS 宿主尚未提供（或只部分提供）的宿主 API。对照 Legado 官方（`LegadoTeam/legado`，master）、legado-ios（`Aminark/legado-ios`）与 Readori（`docs.readori.com/api/js-context`），逐项给出缺口、我方现状与建议落点。
>
> **盘点基线**：`origin/main`（`a0c2342`，`apps/reader/pubspec.yaml:19` 版本 `1.0.34+35`）。行号为本仓库当前工作区文件行号。本轮只做静态阅读，**未运行** `flutter test` / `flutter analyze`，也不代表真机或真实站点验收。外部来源只作语义参照，未复制第三方代码或文档原文。
>
> **行号口径**：文中只写文件名的位置默认指 `apps/reader/lib/core/engine/` 下的同名 Dart 文件；其它目录写完整相对路径。未实现项指本轮在 `apps/reader/lib` 内未找到实现入口（grep 关键词见 §2.6）。

## 1. 对照来源

| 来源 | 参照文件 | 对照内容 | 链接 |
| --- | --- | --- | --- |
| Legado 官方（master） | `JsExtensions.kt` | `java.*` 宿主扩展全集：网络、源与交互、编码/加解密、工具、文件五类 | [LegadoTeam/legado](https://github.com/LegadoTeam/legado) |
| Legado 官方（master） | `AnalyzeRule.kt` | `java.*` 规则上下文成员（`setContent`、`getString`、`getStringList`、`evalJS` 等）与全局绑定（`java`、`cookie`、`cache`、`source`、`book`、`result`、`baseUrl`、`chapter`、`chapters`、`title`、`src`、`nextChapterUrl`、`rssArticle`、`fromBookInfo`、`paraIndex`、`paraData`、`page`） | 同上 |
| Legado 官方（master） | `jsHelp.md` | 官方 JS 帮助文档（书源脚本可见的 API 口径） | 同上 |
| legado-ios | `JavaScriptRuleEvaluator.swift` | iOS 端 JS 求值器与宿主桥：`$`、`key`、`page`、`src`、`speakText`/`speakVoice`/`speakSpeed`、`gInt` + 索引、`infoMap` 方法、`java` / `source` / `book` / `cookie` / `cache` 成员 | [Aminark/legado-ios](https://github.com/Aminark/legado-ios) |
| legado-ios | `NestedRuleBridgeTests.swift` | 嵌套规则桥测试（成员存在性与语义断言） | 同上 |
| Readori | `docs.readori.com/api/js-context` | 隐式变量（`result`、`src`/`input`、`baseUrl`/`url`/`sourceUrl`、`bookSourceUrl`、`variables`、`cookieHeader`/`cookieString`、`bookName`/`bookAuthor`、`chapterUrl`/`chapterTitle`、`title`、`headers`、`previousResult`）、`java.get(url, headers)` 双参、`getStrResponse()`、`initUrl()`、`getString` 二次求值、`toNumChapter`、`getUserAgent`、`deviceID`、`copyText`、`showReadingBrowser`、`startBrowserDp`、空操作 `openVideoPlayer`/`refreshContent`/`refreshBookUrl`、内置 CryptoJS | [Readori JS 上下文](https://docs.readori.com/api/js-context) |

口径说明：

- 「Legado 签名/语义」以 `JsExtensions.kt`、`AnalyzeRule.kt` 与 `jsHelp.md` 为准；`legado-ios` / Readori 在非 Android 实现上提供了同名 API 或替代口径，用于判断「是否只是本仓库缺」。
- 我方现状为**当前实现策略**（本仓库自定义的限额、脱敏与拒绝语义），不代表 Legado 官方语义；外部来源未提供、我方也未实现的，按「未实现」单列。

## 2. 我方现状

### 2.1 全局绑定（`js_interpreter_evaluator.dart`）

| 全局 | 形态 / 值 | 代码位置 |
| --- | --- | --- |
| `result` | 本次规则内容文本（与本地文档桥初始内容同源） | `:555-556` |
| `baseUrl` | 当前规则页面地址，每次求值只读注入 | `:557` |
| `sourceKey` | 内部书源键，缺省空串 | `:558` |
| `key` | 搜索关键词（取 `RuleContext.variables['key']`，缺省空串） | `:563` |
| `page` | 页码（取 `RuleContext.variables['page']`，缺省 `1`） | `:564-566` |
| `title` | 当前正文 / 目录标题（`RuleContext.title`，上下文未提供时注入空串）——**2027-01-02 补录（分支 `fix/host-p0-globals`）** | `:577`；`core/parser/source_parser.dart:1731,1971,2019-2032,2247` |
| `src` | 当前规则的上一步结果（`RuleContext.src`，上下文未提供时注入空串）——同上补录 | `:578`；`core/parser/source_parser.dart:1733,2020,2249` |
| `nextChapterUrl` | 正文下一页地址（`RuleContext.nextChapterUrl`，上下文未提供时注入空串）——同上补录 | `:579`；`core/parser/source_parser.dart:2054` |
| `chapters` | 目录章节只读投影 JS 数组（`RuleContext.chapters`，每项仅 `index`/`title`/`url`，URL userinfo 剥离，最多 `maxJsChapters`=1000 条；缺省空数组；脚本写入不回写宿主）——同上补录 | `:580,2261-2274`；`js_reading_context.dart:34,107-128`；`core/parser/source_parser.dart:1735,1819-1821` |
| `book` / `chapter` | 上下文提供时注入，缺省清除为 `undefined`。`book` 由求值器按当前 `RuleContext.book` 投影重建（`buildJsBookGlobal`），含 `name`/`bookUrl`/`tocUrl`/`coverUrl` 只读字段与书级变量成员 `variable`/`getVariable`/`putVariable`/`variableMap`（`readConfig` 固定 `null`、`setUseReplaceRule` 固定 `E_CAPABILITY_UNSUPPORTED`）；`chapter` 仍为只读快照 —— **2027-01-02 补录（分支 `fix/host-p0-book-var`）** | `:616-628,1550-1563`；`js_reading_context.dart:73-103,138-264` |
| `java` | 宿主桥对象；2027-01-02 补录（分支 `fix/gap-p0-http`）含 `getSource()`（书源只读快照，与 `source` 全局同一份 `buildJsSourceBridge` 实例）与 `getTag()`（书源名称，未配置时为空串）；2027-01-02 补录（分支 `fix/gap-p0-crypto`）合并加解密对象桥 `buildJsCryptoBridge`（`createSymmetricCrypto` 本地 AES 对象，`createAsymmetricCrypto` / `createSign` 固定 `E_CAPABILITY_UNSUPPORTED`），并把书源请求头 `RuleContext.sourceHeaders` 透传同步桥供 `getWebViewUA` 取 UA | `:655-672,760-780` |
| `org` | 仅 `enableJsoup` 时注入 `org.jsoup.Jsoup.parse` | `:661`；`js_jsoup_bridge.dart:93` |
| `Packages` | 仅 `Packages.java.lang.Thread.sleep(ms)` | `:663-665`；`js_sleep_bridge.dart:17`（≤30 秒，`:6`） |
| `cache` | 内存三方法；注入 `JsDiskCache` 时叠加磁盘 `get`/`put`/`delete` | `:679`；`in_memory_js_host_cache.dart:214-216`；`js_disk_cache.dart:351` |
| `source` | 只读快照（`source.setVariable` 需注入变量存储）；`java.getSource()` 返回同一 `buildJsSourceBridge` 实例（2027-01-02 补录，分支 `fix/gap-p0-http`） | `:680-693,760-780`；`js_source_bridge.dart:161-176` |
| `infoMap` | 可读写 JS 对象 + no-op `save()` | `:698`；`_buildJsInfoMapGlobal` `:2212-2224` |
| `$$$` | 空 JS 对象 | `:699` |
| `Env` | `{bookSourceUrl, baseUrl, sourceKey}` 只读快照 | `:703`；`_buildJsEnvGlobal` `:2231-2237`（字段 `:2233-2235`） |
| `cookie` | `getCookie` / `getKey` / `setCookie` / `replaceCookie` / `setWebCookie` / `removeCookie` 六方法（需注入 `CookieStore`；`setWebCookie` 无内置浏览器 CookieManager 通道，固定上报 `E_CAPABILITY_UNSUPPORTED`，不触碰存储）——**2027-01-02 补录（分支 `fix/host-p0-cookie`）** | `:784-798`；`_cookieBridge` `:1992-2085` |
| `getCookie` | 顶层函数（需注入 `CookieStore`）；带非空 `key` 时按 `cookie.getKey(url, key)` 取单键值（缺失返回空串），省略 / `null` / 空串时返回全量请求头文本——同上补录 | `:791-797`；`_globalGetCookieBridge` `:2108-2123` |

说明：以上是全部全局注入。`src`、`title`、`nextChapterUrl`、`chapters` 由 2027-01-02 补录（分支 `fix/host-p0-globals`）按上表注入；仍没有 `rssArticle`、`fromBookInfo`、`paraIndex`、`paraData` 等 Legado 全局。脚本引用缺失全局会抛 `ReferenceError`，归类为 `E_JS_EXCEPTION`（`:114-118`）。

### 2.2 `java.*` 同步桥（`js_sync_java_bridge.dart:1052-1076`，23 成员）

| `java.*` 成员 | 我方语义（当前实现策略） | 代码位置 |
| --- | --- | --- |
| `base64Encode(str)` | UTF-8 → 标准 Base64（带填充、不换行）；仅单参 | `:16-17` |
| `base64Decode(str)` | 接受标准/URL-safe、带/无填充；跳过非法字符；UTF-8 宽松解码 | `:18-23` |
| `base64DecodeToByteArray(str)` | 返回 0–255 无符号字节 JS 数组（非 Java 有符号 `byte[]`） | `:39-45` |
| `encodeURI(str)` | JS `encodeURI` 保留集（空格 → `%20`） | `:31-36` |
| `hexDecodeToString(hex)` | 十六进制文本 → UTF-8 字符串；忽略空白与非十六进制字符 | `:24-30` |
| `md5Encode(str)` | UTF-8 MD5 → 32 位小写十六进制 | `:37-38` |
| `digestHex(algorithm, input)` | 支持 `md5`、`sha`/`sha1`、`sha224`、`sha256`、`sha384`、`sha512`，输出小写十六进制 | `:51-55` |
| `timeFormat(time)` | 单参毫秒时间戳；仅默认 `yyyy-MM-dd HH:mm:ss`、本地时区 | `:46-50` |
| `toURL(url[, baseUrl])` | 纯计算 HTTP(S) 解析，只读快照（`href`/`origin`/`searchParams` 等） | `:74-87` |
| `randomUUID()` | 零参，小写 RFC 4122 UUID v4 | `:56-59` |
| `aesBase64DecodeToString(base64, key[, transformationOrIv[, iv]])` | 仅本地 AES **解密**（AES/ECB、AES/CBC，PKCS5/7 与 NoPadding） | `:60-73`（块实现 `:1282-1315`） |
| `t2s(str)` / `s2t(str)` | OpenCC 全量数据繁简/简繁转换 | `:88-95` |
| `md5Encode16(str)` | 单参 String，返回 32 位 MD5 的中间 16 位（小写十六进制，等价 `md5Encode` 输出第 8–23 位）——**2027-01-02 补录（分支 `fix/gap-p0-crypto`）** | `:682-712`、注册 `:1066` |
| `digestBase64Str(algorithm, input)` | 与 `digestHex` 相同算法白名单（md5/sha1/sha224/sha256/sha384/sha512）、参数个数与超限校验，输出改为摘要字节的标准 Base64（带 `=` 填充）——同上补录 | `:714-749`、注册 `:1067` |
| `HMacHex(algorithm, input, key)` / `HMacBase64(...)` | 三参 String，算法白名单同 `digestHex`，输出分别为小写十六进制 / 标准 Base64 的 HMAC；算法名允许出现在任一位置（按首个可识别算法名定位，其余两参按出现顺序为 `input`、`key`），三参均无法识别算法名上报 `E_CAPABILITY_UNSUPPORTED`——同上补录 | `:752-788`、注册 `:1068-1069`；`_hmacMember` `:1183` |
| `timeFormatUTC(time)` | 参数口径与上限同 `timeFormat`（毫秒时间戳，整数 number 或纯十进制数字字符串），按 UTC 输出 `yyyy-MM-dd HH:mm:ss`——同上补录 | `:790-830`、注册 `:1070` |
| `toNumChapter(str)` | 单参 String，从「第 N 章 / 中文数字」取首个数字（阿拉伯数字连串或中文数字串，支持 `十百千万` 组合与全角数字），返回整数，无法识别返回 0——同上补录 | `:832-856`、注册 `:1071` |
| `htmlFormat(html[, redirectUrl])` | 单参等价 `HtmlFormatter.format`（删除标签、还原实体）；提供 `redirectUrl`（合法绝对 HTTP(S) 地址）时等价 `formatKeepImg`，并把保留的 `<img src>` 相对地址按该地址解析为绝对 URL（解析失败原样保留）——同上补录 | `:858-915`、注册 `:1072`；`core/parser/html_formatter.dart` |
| `getWebViewUA()` | 零参，按 `pickAwaitUserAgent` 口径返回书源请求头里的 `User-Agent`（缺失/空白回落内置默认 UA）——同上补录 | `:917-937`、注册 `:1073`；`js_interpreter_evaluator.dart:658-661`；`core/parser/browser_await_target.dart:100` |
| `androidId()` | 成员已注入但设备标识通道未接入，调用固定上报 `E_CAPABILITY_UNSUPPORTED` 并返回 null（不读取任何设备标识）——同上补录 | `:939-951`、注册 `:1074` |
| `getVerificationCode()` | 成员已注入但验证码识别/弹窗通道未接入，调用固定上报 `E_CAPABILITY_UNSUPPORTED` 并返回 null（不弹界面）——同上补录 | `:953-965`、注册 `:1075` |

参数个数固定、不猜测重载；多余实参一律 `E_CAPABILITY_UNSUPPORTED`（`:7-13`、`:749-758`）。同步桥成员表共 23 项（上表；2027-01-02 分支 `fix/gap-p0-crypto` 新增 10 项，`js_sync_java_bridge.dart:1052-1076`）。

`java` 对象还合并加解密对象桥（`js_crypto_bridge.dart:45-159`，成员 `createSymmetricCrypto` / `createAsymmetricCrypto` / `createSign`，由求值器合并进 `java` 成员表 `js_interpreter_evaluator.dart:662-664`）：`createSymmetricCrypto(transformation, key[, iv])` 返回本地 AES 对象（`encrypt`/`decrypt`/`encryptBase64`/`decryptBase64`/`encryptHex`/`decryptHex`，支持 `AES/ECB/PKCS5Padding`、`AES/CBC/PKCS5Padding`、`AES/ECB/NoPadding`、`AES/CBC/NoPadding`，`PKCS7Padding` 视为 `PKCS5Padding`，密钥 UTF-8 16/24/32 字节、CBC 的 `iv` 16 字节且 ECB 不接受 IV），不支持的 `transformation`（DES/DESede/SM4 等）与多余实参上报 `E_CAPABILITY_UNSUPPORTED`；`createAsymmetricCrypto` / `createSign` 成员已注入但 RSA / 国密通道未接入，固定上报 `E_CAPABILITY_UNSUPPORTED` 并返回 null——**2027-01-02 补录（分支 `fix/gap-p0-crypto`）**。

`java` 对象另由求值器合并以下成员：`log`（`js_interpreter_evaluator.dart:656`）、本地文档桥 5 成员（`:667-671`，见 §2.3）、加解密对象桥 3 成员（`:662-664`，见上段）、`getCookieHeader(url)` / `setCookie(url, value)`（`:676-677`，仅注入 `CookieStore` 时提供）。其中 `getCookieHeader` / `setCookie` 直接复用 `cookie.getCookie` / `cookie.setCookie` 的同一实现（同源校验、`url` 缺省/空串回退 `baseUrl`、`E_PERMISSION_DENIED` 脱敏诊断沿用），未注入 `CookieStore` 时不提供（引用即 `E_JS_EXCEPTION`）——**2027-01-02 补录（分支 `fix/host-p0-cookie`）**。

`java` 对象另由求值器追加四类受限桥（2027-01-02 补录，分支 `fix/gap-p1-c`），全部为**默认关闭态**（成员存在，调用固定 `E_CAPABILITY_UNSUPPORTED`，不抛 ReferenceError）：本地文件桥 `getFile`/`readTxtFile`/`readFile`/`deleteFile`/`downloadFile`（`js_file_bridge.dart:1-30,51,97`）、解压桥 `unzipFile`/`un7zFile`/`unrarFile`/`unArchiveFile`/`getTxtInFolder`/`get{Zip,Rar,7z}{String,ByteArray}Content`（`js_archive_bridge.dart:1-30,49,83,111`）、字体桥 `queryTTF`/`queryBase64TTF`/`replaceFont`（`js_font_bridge.dart:1-16,39,57,72`）与只读配置桥 `getReadBookConfig`/`getReadBookConfigMap`/`getThemeConfig`/`getThemeConfigMap`/`getThemeMode`（`js_read_config_bridge.dart:1-20,28,44,48,55`），注册于 `js_interpreter_evaluator.dart:827-858`。文件 / 解压桥只在调用方显式注入白名单根目录 `jsLocalDirectories`（`:242`）时开放，路径校验共用受限路径沙盒（`js_local_path_sandbox.dart:1-20,21`，白名单根目录、拒绝 `..` 段与控制字符、符号链接防逃逸，`E_PERMISSION_DENIED`）；字体桥只在显式注入 `fontLayer`（`:366`，实现 `JsFontLayer`，`js_font_bridge.dart:23-27`）时开放，本仓库当前无生产字体层；只读配置桥数据只来自调用方投影（`readBookConfig` / `themeConfig` / `themeMode`，`:372-378`），本桥不读设置文件、不访问存储或网络，每次返回深拷贝快照。`downloadFile` 未接入受限网络下载，固定 `E_CAPABILITY_UNSUPPORTED` 并返回 null；RAR / 7z 无解码依赖，同样固定 `E_CAPABILITY_UNSUPPORTED`。

### 2.3 `java` 文档桥（`js_document_bridge.dart`）

成员表 `hostMethods`：`getString`（`:187`）、`getStringList`（`:188`）、`getElements`（`:189`）、`getElement`（`:190`）、`setContent`（`:191`），只此五个（`:186-192`）。

- 能力范围：仅本地 HTML 的 CSS 选择器（显式 `@css:`/`@CSS:`/`@css `、Legado 默认规则与 `@@`）；`@js:`、`<js>`、`{{}}`、`:正则`、XPath（`//`、`/`）、JSONPath（`$`）、其它 `@` 指令一律 `E_CAPABILITY_UNSUPPORTED`（`:9-14`；诊断映射 `:478-517` 字符串求值、`:520-551` 元素求值）。
- `getString(rule[, mContent][, isUrl])` / `getString(rule, unescape)`：取首个匹配（`:196-227`）；可选实参形态解析与脱敏拒绝见 `_parseAnalyzeArgs`（`:363-396`）；无匹配返回空串。**2027-01-02 补录（分支 `fix/gap-p0-parse`）**：第二参为 String 时按 `mContent` 在独立本地 DOM 求值（只作用于本次调用，不改写桥当前文档内容）；第二参为布尔时为 `unescape`（true 按既有实体表做 HTML4 反转义，复用 `HtmlFormatter.unescapeHtmlEntities`，`core/parser/html_formatter.dart:44-48`；单参等价 false）；第三参 `isUrl` 为 true 时把结果按当前基准地址纯本地解析为绝对地址（`:410-425`，不联网、无基准或解析失败原样返回）；结果后处理 `:398-408`。第四、五参与以上，或 `unescape` 形态仍带更多实参按 `E_CAPABILITY_UNSUPPORTED` 拒绝；可选参数类型不符按 `E_JS_EXCEPTION` 拒绝。
- `getStringList(rule[, mContent][, isUrl])`：返回全部匹配结果的不可变字符串数组（`:229-270`）；参数形态与提取语义同 `getString`（`all: true`、`elementAsHtml: false`）；无匹配返回空数组；结果数超 `maxNodes` 或总字符数超 `maxOutputLength` 原子拒绝 `E_RESOURCE_LIMIT`。
- `getElements(rule)`：单参，返回匹配元素的 outerHtml/属性值数组（`:272-300`）。
- `getElement(rule)`：单参，返回本地 Jsoup Elements 包装（`:302-323`）。
- `setContent(text[, baseUrl])`：替换本次求值的文档内容（可选第二参同时更新本次求值的基准地址，空串清除基准）并返回 `null`（`:325-359`）；第三参及以后按未确认重载拒绝（`:335-339`），baseUrl 非 String 按 `E_JS_EXCEPTION` 拒绝。
- 限额：规则 4096 字符、文档 262144、输出 262144、节点 200、调用 64（`:79-91`）；拒绝只上报 `(错误码, 固定成员名)`（`:54-57`、`:553-561`）。

### 2.4 `java` 网络 / UI / 异步桥

| 成员 | 我方语义 | 代码位置 |
| --- | --- | --- |
| `java.ajax(url)` | 返回正文字符串；可带尾随 JSON 选项串，**只取 `headers`**，其余键忽略；单 URL | `:596-604`；`js_http_bridge.dart:404-422,437-459` |
| `java.connect(url)` | 返回脱敏响应对象（`url`/`statusCode`/`body`/`headers`/`contentType`/`charset` + `getBody()`/`code()`/`isSuccessful()`/`toString()`）；只取第一参 | `js_http_bridge.dart:412-413,570-571,602-654` |
| `java.get(url[, headers])`、`java.post(url, body[, headers])` | 只读响应对象 `body()`/`header(name)`/`code()`；请求头只放行白名单非敏感头 | `js_http_bridge.dart:573-600,689-719`；响应对象 `js_source_response.dart:152-173`（`body` `:156`、`header` `:162`、`code` `:168`） |
| `java.head(url[, headers[, timeoutMs]])` | HEAD 请求，返回与 `get` / `post` 同形态的只读响应对象（`body()`/`header(name)`/`code()`）；`headers` 兼容对象与 JSON 对象文本（如 `java.head(url, "{}", 3000)`），`timeoutMs` 只能收紧桥默认超时（2027-01-02 补录，分支 `fix/gap-p0-http`） | `js_http_bridge.dart:458-459,658-670,784-797` |
| `java.ajaxAll(urlList[, skipRateLimit])` | 批量 GET 正文数组：输入等长保序，单项失败占位空串并经 `onDenied` 上报脱敏 `ajaxAll`；并发上限 4、列表上限 32、共用请求预算与全部校验；`skipRateLimit` 仅签名兼容（本桥无全局限速器）——同上补录 | `js_http_bridge.dart:219,222,460-461,680-705,733-761,800-826` |
| `java.ajaxTestAll(urlList[, timeoutMs[, skipRateLimit]])` | 批量测速，返回与输入等长的耗时毫秒数组（失败/超时占位 `-1` 并上报 `ajaxTestAll`）；`timeoutMs` 只能收紧默认超时——同上补录 | `js_http_bridge.dart:462-463,707-731,763-782` |
| `java.getSource()` / `java.getTag()` | `getSource()` 返回与 `source` 全局同一份只读快照对象（脚本改返回对象只影响本次求值 JS 副本）；`getTag()` 复用 `source.getTag()`（书源名称，未配置时为空串）——同上补录 | `js_interpreter_evaluator.dart:760-780,803` |
| `java.get(key)` / `java.put(key, value)` | 规则临时变量（单参键读视图；URL/显式路径/多参委托网络 get）；`put` 字符串化写入 | `js_interpreter_evaluator.dart:614,619`；`_ruleGetBridge` `:1751`、`_rulePutBridge` `:1803` |
| `java.webView(html, url[, js])` | 受限异步桥：只渲染调用方已加载 HTML，`url` 须与书源同源；不联网、不重放 | `:624`；`js_webview_bridge.dart:1-26,115-122` |
| `java.startBrowserAwait(url, title)` | 浏览器人机验证异步桥（Android 等平台能力位） | `:637`；`js_browser_await_bridge.dart:58` |
| `java.toast(message)` / `java.longToast(message)` | 通用提示桥；需显式注入回调或开启 | `:649,655`；`buildJsToastBridge` `:2259-2273` |
| `java.log(...)` | 写入本次求值日志 | `:573` |

补充：`java.ajax` / `java.connect` / `java.head` / `java.ajaxAll` / `java.ajaxTestAll` 会自动注入 `await`（`js_host_await.dart:385-391` 支持集 `connect`、`head`、`ajaxAll`、`ajaxTestAll`、`startBrowserAwait`；`head` 后接成员链时改写为 `(await java.head(...)).member`）；HTTP 桥只在安全上下文成立时注入（`js_interpreter_evaluator.dart:585-611`），单次求值请求预算 `maxRequestsPerEvaluation`（`js_http_bridge.dart:147,259,303`），`head` / `ajaxAll` / `ajaxTestAll` 与 `ajax` / `get` / `post` 共用同一份请求预算与校验。

### 2.5 `source` / `book` / `chapter` / `cookie` / `cache` / `org.jsoup`

| 对象 | 我方成员 | 代码位置 |
| --- | --- | --- |
| `source` | `getKey`、`key`、`bookSourceUrl`、`loginUrl`、`enabledCookieJar`、`getVariable`、`variable`、`baseUrl`、`sourceKey`、`header`（敏感头过滤后的公开头 JSON 快照）；注入变量存储时另有 `setVariable`；另有 `getTag`、`getLoginHeader`、`putLoginHeader`、`removeLoginHeader`、`getLoginInfo`、`putLoginInfo`、`removeLoginInfo`、`getHeaderMap`、`login`（`login()` 固定 `E_CAPABILITY_UNSUPPORTED`；其余登录成员未注入 `JsSourceLoginStore` 时写入固定 `E_CAPABILITY_UNSUPPORTED`） | `js_source_bridge.dart:131-312`（过滤口径 `:105-112`；登录/标签成员 `:187-284`；成员表 `:286-310`） |
| `book` | `name`、`bookUrl`、`tocUrl`、`coverUrl`、`variable`（书级变量 JSON 文本构造期快照）、`getVariable([key])`（有参返回当前变量值、无参返回当前变量 JSON 文本）、`putVariable(key, value)`（写入本次求值的内存映射，`null` 删除该键；注入 `JsBookVariableStore` 且 `RuleContext.bookKey` 非空时同步写回该书分区并在求值末 `flush()` 落盘，未注入时只在本次求值内可见）、`variableMap`（构造期内存映射快照 JS 对象，脚本写入不回写宿主）、`readConfig`（固定 `null`，每书 `ReadConfig` 投影未接入）、`setUseReplaceRule`（成员存在但固定上报 `E_CAPABILITY_UNSUPPORTED` 并返回 `null`）——**2027-01-02 补录（分支 `fix/host-p0-book-var`）** | `js_reading_context.dart:138-264`（`buildJsBookBridge`/`buildJsBookGlobal`/`_assembleBookBridge`）；`js_interpreter_evaluator.dart:622,897-902,1550-1563`（重建与 flush）；`js_book_variable_store.dart:1-370`（按内部 `sourceKey` 与 `bookUrl` 拼接的 `bookKey` 分区） |
| `chapter` | `title`、`url`、`index`、`tag`、`getVariable`（只读） | `js_reading_context.dart:97-103` |
| `cookie` | `getCookie(url)`、`getKey(url, key)`、`setCookie(url, value)`（单条 Set-Cookie 行追加）、`replaceCookie(url, value)`（同名同路径覆盖写入）、`setWebCookie(url, value)`（固定 `E_CAPABILITY_UNSUPPORTED`）、`removeCookie(url)`；同源校验、脱敏拒绝——**2027-01-02 补录（分支 `fix/host-p0-cookie`）** | `js_interpreter_evaluator.dart:1992-2085`（校验 `:2010-2022`；`getKey` `:2041-2047`；`replaceCookie` `:2049-2057`；`setWebCookie` `:2059-2067`；键值解析 `_cookieValueFromHeader` `:2088-2099`） |
| `cache`（内存） | `getFromMemory(key)`、`putMemory(key, value)`、`deleteMemory(key)`；按内部 `sourceKey` 分区 | `in_memory_js_host_cache.dart:165,174,189,214-216` |
| `cache`（磁盘） | `get`、`put`、`delete`；仅在注入 `JsDiskCache` 时叠加，同样按内部 `sourceKey` 分区 | `js_disk_cache.dart:351`；`js_interpreter_evaluator.dart:667-678` |
| `org.jsoup.Jsoup` | `parse(html)`（仅 `enableJsoup` 时注入）；Document `:128-187`（`select`/`selectFirst`/`text`/`attr`/`hasClass`/`nextElementSibling`/`equals`）、Element `:190-297`（另有 `html`/`ownText`/`outerHtml`/`hasAttr`/`tagName`/`id`/`children`）、Elements `:301-486`（`size`/`get`/`first`/`last`/`select`/`selectFirst`/`html`/`outerHtml`/`toArray`/`text`/`eachText`/`attr`/`eachAttr`/`hasClass`/`hasAttr`/`equals`，数字索引 `:462`、`length` `:477`）；不暴露原生节点 | `js_jsoup_bridge.dart:91-109` 及上述各行 |

### 2.6 明确未实现的成员（grep 核对）

本轮在 `apps/reader/lib` 内以关键词检索未找到实现入口的宿主成员（含出现于注释但无运行时实现的情况）：

- 工具 / 加解密：`queryTTF`、`replaceFont`（`toNumChapter` / `htmlFormat` / `md5Encode16` / `digestBase64Str` / `HMacHex` / `HMacBase64` / `timeFormatUTC` / `getWebViewUA` 与 `createSymmetricCrypto` 已于 2027-01-02 分支 `fix/gap-p0-crypto` 补录，见 §2.2 与 §3.1；`androidId` / `getVerificationCode` / `createAsymmetricCrypto` / `createSign` 成员已注入但固定上报 `E_CAPABILITY_UNSUPPORTED`，不构成设备标识、验证码或 RSA / 国密能力）。
- 网络 / 并发：`singleFlight`、`lock`、`tick`、`cacheFile`、`cacheContent`、`importScript`、`startBrowser`（非 await）、`webViewGetSource`、`webViewGetOverrideUrl`、`showBrowser`、`openUrl`、`openVideoPlayer`（`java.head` / `java.ajaxAll` / `java.ajaxTestAll` 已于 2027-01-02 分支 `fix/gap-p0-http` 补录，见 §2.4 与 §3.1）。
- 刷新 / 分析：`evalJS`（宿主成员；`apps/reader/lib/core/parser/source_parser.dart:3465` 只是 `bodyJs` 的内部注释）、`reGetBook`、`refreshTocUrl`、`setBaseUrl`、`setRedirectUrl`、`setLocal`、`refreshBookInfo`、`refreshToc`、`refreshContent`、`refreshBookUrl`。
- 源与登录：`getSource`（`java.getSource()` / `java.getTag()` 已于 2027-01-02 分支 `fix/gap-p0-http` 补录，见 §2.4 与 §3.1；`services/mcp/mcp_tools.dart:789` 的 `_getSource` 是 MCP 本地工具方法，与 JS 宿主无关；`source.getTag` 与 `getLoginHeader`/`putLoginHeader`/`removeLoginHeader`/`getLoginInfo`/`putLoginInfo`/`removeLoginInfo`/`getHeaderMap` 已于 2027-01-02 分支 `fix/host-p0-source-login` 补录，见 §2.1 与 §3.1；`source.login()` 成员存在但固定 `E_CAPABILITY_UNSUPPORTED`，不构成登录能力；`book.putVariable`/`book.variableMap` 已于 2027-01-02 分支 `fix/host-p0-book-var` 补录，见 §2.5 与 §3.1；`book.readConfig` 属性固定 `null`、`book.setUseReplaceRule` 成员存在但固定上报 `E_CAPABILITY_UNSUPPORTED`，不构成配置读写能力；`cookie.getKey` / `cookie.replaceCookie` / `java.getCookieHeader` / `java.setCookie` 已于 2027-01-02 分支 `fix/host-p0-cookie` 补录，见 §2.1 / §2.2 / §2.5 / §3.1；`cookie.setWebCookie` 成员存在但固定上报 `E_CAPABILITY_UNSUPPORTED`，不构成 WebView Cookie 写入能力）。
- 全局与文件：`rssArticle`、`fromBookInfo`、`paraIndex`、`paraData`、`downloadFile`、`unzipFile`、`un7zFile`、`unrarFile`、`unArchiveFile`、`readTxtFile`、`getTxtInFolder`、`getFile`、`readFile`、`deleteFile`、`getReadBookConfig`、`getThemeConfig`、`getThemeMode`、`speakText`。

## 3. 缺口清单

### 3.1 P0：书源常见且直接影响解析

| API | Legado 签名 / 语义 | 竞品参考 | 我方现状 | 建议落点 |
| --- | --- | --- | --- | --- |
| `java.getString(rule, mContent?, isUrl?)`、`getString(rule, unescape)` | `AnalyzeRule.getString` 支持自定义内容与 URL 判定；两参 `unescape` 形态 | legado-ios `JavaScriptRuleEvaluator.swift`（`java` 桥 `getString`） | 已实现（2027-01-02 补录，分支 `fix/gap-p0-parse`）：`getString(rule)` / `getString(rule, mContent)` / `getString(rule, mContent, isUrl)` / `getString(rule, unescape)` 四形态，均在本地 HTML 上按 `CssRule` 求值；`mContent` 在独立本地 DOM 求值（不改写桥当前文档内容）、`unescape` 按既有实体表反转义（`HtmlFormatter.unescapeHtmlEntities`）、`isUrl` 按当前基准地址纯本地解析为绝对地址（不联网、不抓取；无基准或解析失败原样返回）；第四、五参与以上或 `unescape` 形态多传实参按 `E_CAPABILITY_UNSUPPORTED` 拒绝，可选参数类型不符（如第三参非布尔）按 `E_JS_EXCEPTION` 拒绝，沿用既有上限与脱敏（`js_document_bridge.dart:196-227,363-396,398-425`；`baseUrl` 由求值器注入 `js_interpreter_evaluator.dart:648-652`；仅本地 CSS `:478-517`） | 已按此落点实现（见 §2.3） |
| `java.getStringList(rule, mContent?, isUrl?)` | 返回全部匹配的字符串列表 | legado-ios `java` 桥 `getStringList`；Readori 未列出 | 已实现（2027-01-02 补录，分支 `fix/gap-p0-parse`）：文档桥新增第 5 个成员 `getStringList`，参数形态与 `getString` 一致（第二参 `mContent` String、两参布尔 `unescape`、第三参 `isUrl` 布尔），`all: true`、`elementAsHtml: false`，返回全部匹配结果的不可变字符串数组；无匹配返回空数组；结果数超 `maxNodes`（默认 200）或总字符数超 `maxOutputLength` 原子拒绝 `E_RESOURCE_LIMIT`，不截断（`js_document_bridge.dart:188,229-270`） | 已按此落点实现（见 §2.3） |
| `java.setContent(content, baseUrl?)` | `AnalyzeRule.setContent` 可带第二参设置基准 URL | legado-ios `setContent`（双参待确认） | 已实现（2027-01-02 补录，分支 `fix/gap-p0-parse`）：`setContent(text[, baseUrl])` 双参——第一参替换本次求值的文档内容并返回 `null`，第二参 String 同时更新本次求值的基准地址（空串清除基准，供后续 `isUrl` 相对解析使用）；第三参及以后按未确认重载上报 `E_CAPABILITY_UNSUPPORTED`，`baseUrl` 非 String 上报 `E_JS_EXCEPTION`；非 String 或超限原子拒绝，原内容与基准保持不变（`js_document_bridge.dart:325-359`）；相对地址解析 `:410-425` | 已按此落点实现（见 §2.3） |
| `java.toNumChapter(str)` | 把「第 N 章 / 中文数字」转数字，用于章节排序 | Readori `toNumChapter` | **已实现**（2027-01-02 补录，分支 `fix/gap-p0-crypto`）：单参 String，从「第 N 章 / 中文数字」取首个数字（阿拉伯数字连串或中文数字串，支持 `十百千万` 组合与全角数字），返回整数，无法识别返回 0；输入超限原子拒绝 `E_RESOURCE_LIMIT`（`js_sync_java_bridge.dart:832-856,1071`） | 已按此落点实现（见 §2.2） |
| `java.htmlFormat(str, redirectUrl?)` | 格式化 HTML，并按 redirectUrl 重写相对链接 | — | **已实现**（同上）：单参等价 `HtmlFormatter.format`（删除标签、还原实体）；提供 `redirectUrl`（合法绝对 HTTP(S) 地址）时等价 `formatKeepImg`，并把保留的 `<img src>` 相对地址按该地址解析为绝对 URL（解析失败原样保留）；多余实参上报 `E_CAPABILITY_UNSUPPORTED`，非 String / 非法 `redirectUrl` 上报 `E_JS_EXCEPTION`（`js_sync_java_bridge.dart:858-915,1072`；`core/parser/html_formatter.dart`） | 已按此落点实现（见 §2.2） |
| `java.md5Encode16(str)` | 返回 16 位 MD5（32 位中间段） | — | **已实现**（同上）：单参 String，返回 32 位 MD5 的中间 16 位（小写十六进制，等价 `md5Encode` 输出的第 8–23 位）；原 32 位 `md5Encode` 行为不变（`js_sync_java_bridge.dart:682-712,1066`） | 已按此落点实现（见 §2.2） |
| `java.digestBase64Str(algorithm, input)` | 返回 Base64 摘要 | — | **已实现**（同上）：与 `digestHex` 相同的算法白名单（md5/sha1/sha224/sha256/sha384/sha512）、参数个数与超限校验，输出改为摘要字节的标准 Base64（带 `=` 填充）（`js_sync_java_bridge.dart:714-749,1067`） | 已按此落点实现（见 §2.2） |
| `java.HMacHex(algorithm, input, key)`、`java.HMacBase64(...)` | 三种参数顺序的 HMAC 输出十六进制 / Base64 | Readori 内置 CryptoJS Hmac | **已实现**（同上）：三参 String，算法白名单同 `digestHex`，输出分别为小写十六进制 / 标准 Base64；算法名允许出现在任一位置（按首个能被识别的算法名定位 `algorithm`，其余两参按出现顺序依次作为 `input`、`key`），三参均无法识别算法名上报 `E_CAPABILITY_UNSUPPORTED`（`js_sync_java_bridge.dart:752-788,1068-1069`；`_hmacMember` `:1183`） | 已按此落点实现（见 §2.2） |
| `java.createSymmetricCrypto(transformation, key, iv)`、`createAsymmetricCrypto`、`createSign` | 返回可加解密/签名对象（`encrypt`/`decrypt`/`encryptHex`/`encryptBase64` 等） | Readori 内置 CryptoJS（AES/DES/TripleDES、CBC/ECB/CFB/OFB/CTR、Pkcs7、OpenSSL/Hex、WordArray、MD5/SHA、Hmac、PBKDF2/EvpKDF） | **部分实现**（2027-01-02 补录，分支 `fix/gap-p0-crypto`）：新增 `js_crypto_bridge.dart` 对象桥并合并进 `java`（`js_interpreter_evaluator.dart:662-664`；原 `aesBase64DecodeToString` 保留不动）——`createSymmetricCrypto(transformation, key[, iv])` 返回本地 AES 对象，方法 `encrypt`（UTF-8 加密后标准 Base64）、`decrypt`（标准/URL-safe、带/不带填充 Base64 解码后按 UTF-8 宽松解码）、`encryptBase64` / `decryptBase64`（与 `encrypt`/`decrypt` 等价的别名）、`encryptHex` / `decryptHex`（小写十六进制）；`transformation` 支持 `AES/ECB/PKCS5Padding`、`AES/CBC/PKCS5Padding`、`AES/ECB/NoPadding`、`AES/CBC/NoPadding`（`PKCS7Padding` 视为 `PKCS5Padding`，省略 mode/padding 默认 `AES/ECB/PKCS5Padding`），密钥 UTF-8 必须 16/24/32 字节、CBC 的 `iv` 必须 16 字节且 ECB 不接受 IV，不支持的 `transformation`（DES/DESede/SM4 等）与多余实参上报 `E_CAPABILITY_UNSUPPORTED`；`createAsymmetricCrypto` / `createSign` 成员已注入但 RSA / 国密通道未接入（无新依赖与平台能力位），调用固定上报 `E_CAPABILITY_UNSUPPORTED` 并返回 null；输入/输出超限原子拒绝 `E_RESOURCE_LIMIT`，脱敏诊断只含 `(错误码, 成员名)`（`js_crypto_bridge.dart:1-502`） | 已按此落点实现（见 §2.2）；`createAsymmetricCrypto` / `createSign` 待 RSA / 国密依赖与平台能力位接入 |
| `source.getLoginHeader` / `putLoginHeader` / `removeLoginHeader` | 源级登录请求头读写 | legado-ios `source` 成员 | 已实现（2027-01-02 补录，分支 `fix/host-p0-source-login`）：`getLoginHeader()` 返回当前内部 `sourceKey` 的登录请求头文本，store 无覆盖条目时回退 `RuleContext.sourceLoginHeader` 快照（当前 parser 传 null）；`putLoginHeader(value)` / `removeLoginHeader()` 写回 / 清除当前内部 `sourceKey` 的覆盖条目（`null` 等价清除，`true`/`false`/有限数字转字符串，其余类型或内部键空白上报 `E_JS_EXCEPTION`；单值超 65536 字符或新分区超 1024 上报 `E_RESOURCE_LIMIT` 并原子拒绝；未注入 `JsSourceLoginStore` 时写入上报 `E_CAPABILITY_UNSUPPORTED`）；写入即时改内存，同一脚本内后续 `getLoginHeader()` / `getHeaderMap()` 立即可读；求值末 `await store.flush()` 落盘（`js_source_bridge.dart:187-247,286-310`；`js_source_login_store.dart:179-226`） | 已按此落点实现（见 §2.1） |
| `source.getLoginInfo` / `putLoginInfo` / `removeLoginInfo` | 源级登录信息（JSON 对象）读写 | legado-ios `source` 成员 | 已实现（同上）：与登录请求头共用同一 `JsSourceLoginStore`（按内部 `sourceKey` 分区）与同一写入规范化、诊断口径（`E_JS_EXCEPTION` / `E_RESOURCE_LIMIT` / `E_CAPABILITY_UNSUPPORTED`），只读写本仓库内部状态，不自动外发（`js_source_bridge.dart:187-247`；`js_source_login_store.dart:179-226`） | 已按此落点实现（见 §2.1） |
| `source.getHeaderMap(includeLogin)`、`source.login()` | 取请求头映射（可含登录头）与触发登录流程 | legado-ios `source` 成员 | 已实现（同上）：`getHeaderMap(includeLogin)` 以构造期过滤后的公开头快照为底，`includeLogin` 非 `false` 时合并当前登录请求头（JSON 对象文本）中的字符串键值，非法 JSON 登录头不参与合并、不回显、不抛错；`login()` 成员已注入但登录管线与宿主通道尚未接入，始终上报 `E_CAPABILITY_UNSUPPORTED`（成员名 `login`）并返回 null，不发起任何登录流程（`js_source_bridge.dart:256-284`）；`loginUrl`/`loginUi` 仍仅模型（`docs/compat/legado-capability-matrix.md` 对应行） | 已按此落点实现（见 §2.1）；`login()` 待登录管线与宿主通道接入 |
| `source.getTag()` | 书源 tag / 名称访问 | legado-ios `source` 的 `getKey` / `getTag` | 已实现（同上）：`source.getTag()` 返回书源名称（`RuleContext.sourceName`：`source_parser.dart:3782-3786,3842-3843` 读 `bookSourceName` 原文，未配置/空白为 null → 求值器注入空串）；`getKey`/`key` 仍返回真实书源 URL（`js_source_bridge.dart:187,298`） | 已按此落点实现（见 §2.1） |
| `book.variable`、`putVariable`、`getVariable`、`variableMap`、`setUseReplaceRule`、`readConfig` | 书籍变量与配置读写（legado-ios `book` 成员） | legado-ios `book` 成员 | 已实现（2027-01-02 补录，分支 `fix/host-p0-book-var`）：`book` 由求值器按 `RuleContext.book` 重建（`js_interpreter_evaluator.dart:622,1550-1563` 的 `_bookGlobalFor`；`js_reading_context.dart:138-264` 的 `buildJsBookGlobal` / `_assembleBookBridge`），含 `variable`（书级变量 JSON 文本构造期快照）、`getVariable([key])`（有参返回当前变量值、无参返回当前变量 JSON 文本）、`putVariable(key, value)`（`null` 删除该键；写入即时改本次求值的内存映射，注入 `JsBookVariableStore` 且 `RuleContext.bookKey` 非空时同步写回该书分区并在求值末 `flush()` 落盘，未注入时只在本次求值内可见）、`variableMap`（构造期内存映射快照 JS 对象，脚本写入不回写宿主）；`readConfig` 属性固定 `null`（每书 `ReadConfig` 投影尚未接入，不伪造默认配置）；`setUseReplaceRule` 成员存在但固定上报 `E_CAPABILITY_UNSUPPORTED` 并返回 `null`，不写任何持久字段；写入值接受 `null`/字符串/有限数字/布尔（转字符串），其余类型或空键上报 `E_JS_EXCEPTION`，单值超 65536 字符 / 每书 256 键 / 512 书分区超限上报 `E_RESOURCE_LIMIT` 并原子拒绝；书级变量按 `bookKey`（内部 `sourceKey` 与 `bookUrl` 拼接）分区（`js_book_variable_store.dart:1-370`；`AppRuntime` 落盘 `js_book_variables/book-variables.json`，损坏或未来版本按空快照启动、上报 `E_STORAGE`/`open` 且拒绝覆盖原文件；`createDefaultAppServices` 默认进程内存储；`IsolateJsEvaluator` / `JsWorkerContext` 透传 `bookKey`/`bookVariable` 与 `bookVariableStore` 能力位并回放差量） | 已按此落点实现（见 §2.5）；`readConfig` 投影与 `setUseReplaceRule` 持久写回待接入 |
| `cookie.setWebCookie(url, cookie)`、`cookie.replaceCookie(url, cookie)`、`cookie.getKey()` | WebView Cookie 写入、同名 Cookie 覆盖、按 key 查询 | legado-ios `cookie` 成员（getCookie/getKey/setCookie/replaceCookie/setWebCookie/removeCookie）；Readori 隐式 `cookieHeader`/`cookieString` | 已实现（2027-01-02 补录，分支 `fix/host-p0-cookie`）：`getKey(url, key)` 从请求头文本取单键值（键缺失 / 空 key / 被拒绝时返回空串）；`replaceCookie(url, value)` 把 `value` 当作单条 Set-Cookie 行交给新增的 `CookieStore.replaceCookies`（按目标域名匹配、同名同路径旧记录删除后写入，不保留旧值，不额外补写属性）；`setWebCookie(url, value)` 成员已注入但内置浏览器 CookieManager 写入通道未接入，固定上报 `E_CAPABILITY_UNSUPPORTED`（成员名 `cookie.setWebCookie`）并返回 null，不触碰任何存储；三者沿用既有同源校验与 `E_PERMISSION_DENIED` 脱敏诊断（`js_interpreter_evaluator.dart:2041-2067`；`core/contracts/source_http_client.dart:188-204`；`core/engine/in_memory_cookie_store.dart:52-71`；`core/persistence/file_cookie_store.dart:237-241`）；isolate worker 新增 `cookieReplace` RPC 回放同名覆盖（`isolate_js_worker.dart:95,1216-1223`；`isolate_js_evaluator.dart:768-769,986-1004`） | 已按此落点实现（见 §2.1 / §2.5）；`setWebCookie` 待内置浏览器 CookieManager 通道接入 |
| `java.getCookieHeader(url)`、`java.setCookie(url, value)` | legado-ios `java` 桥的 Cookie 读写成员 | legado-ios `java` 桥 | 已实现（同上）：注入 `CookieStore` 时求值器把 `java.getCookieHeader` / `java.setCookie` 合并进 `java` 对象，直接复用 `cookie.getCookie` / `cookie.setCookie` 同一实现（同源校验、`url` 缺省/空串回退 `baseUrl`、`E_PERMISSION_DENIED` 脱敏诊断）；未注入 `CookieStore` 时两者不提供（引用即 `E_JS_EXCEPTION`），不降级（`js_interpreter_evaluator.dart:636-654`） | 已按此落点实现（见 §2.2） |
| 全局 `src` | `AnalyzeRule` 全局：当前规则的上一步结果 | Readori 隐式 `src`/`input` | 已实现（2027-01-02 补录，分支 `fix/host-p0-globals`）：求值器每次求值显式注入（上下文缺失为空串）；解析器在目录阶段传本页 HTML、正文阶段传渲染后的页面 HTML、`replaceRegex` 阶段传整章原始正文（`js_interpreter_evaluator.dart:578`；`core/parser/source_parser.dart:1733,2020,2249`） | 已按此落点实现（见 §2.1） |
| 全局 `title` | `AnalyzeRule` 全局：正文 / 章节标题 | Readori 隐式 `title` | 已实现（同上）：求值器注入（缺失空串）；目录阶段取 `book.name` 只读快照，正文阶段取章节快照标题，并在首次解析出非空正文标题后覆盖（`js_interpreter_evaluator.dart:577`；`core/parser/source_parser.dart:1731,1971,2019-2032,2247`） | 已按此落点实现（见 §2.1） |
| 全局 `nextChapterUrl` | `AnalyzeRule` 全局：正文下一页地址 | Readori `nextChapterUrl` 未列出 | 已实现（同上）：求值器注入（缺失空串）；正文阶段先解析 `nextContentUrl`，再把结果注入本页内容 / 子内容 / 替换规则上下文（分页终止与页数上限语义不变；`js_interpreter_evaluator.dart:579`；`core/parser/source_parser.dart:2040-2054`） | 已按此落点实现（见 §2.1） |
| 全局 `chapters` | `AnalyzeRule` 全局：目录章节列表 | — | 已实现（同上）：目录阶段用 `buildJsChaptersBridge` 投影已解析章节（仅 `index`/`title`/`url`，URL userinfo 剥离，最多 1000 条），注入只读 JS 数组，`nextTocUrl` 规则可读本页已解析章节；每次求值新建数组副本，脚本写入不回写宿主（`js_interpreter_evaluator.dart:580,2261-2274`；`js_reading_context.dart:34,107-128`；`core/parser/source_parser.dart:1735,1819-1821`） | 已按此落点实现（见 §2.1） |
| `java.getSource()`、`java.getTag()` | 返回当前书源对象与书源 tag | — | **已实现**（2027-01-02 补录，分支 `fix/gap-p0-http`）：`java.getSource()` 返回与 `source` 全局同一份 `buildJsSourceBridge` 只读快照对象（复用 `js_source_bridge.dart:161-176` 的公开快照口径，不发起 IO，脚本写入只影响本次求值 JS 副本）；`java.getTag()` 复用 `source.getTag()`（返回 `RuleContext.sourceName` 书源名称，未配置/空白为空串；`getKey`/`key` 仍返回真实书源 URL）；三处注册于 `js_interpreter_evaluator.dart:760-780,803` | 已按此落点实现（见 §2.4） |
| `java.ajaxAll(urlList[], skipRateLimit=false)`、`java.ajaxTestAll(urlList, timeout, skipRateLimit)` | 批量请求返回数组、批量测速 | — | **已实现**（2027-01-02 补录，分支 `fix/gap-p0-http`）：`ajaxAll` 并发受限批量执行 `java.ajax` 语义（同一目标校验、`url,{json}` 选项串、请求预算与响应限额），返回与输入等长保序的正文数组，单项失败按空串占位并经 `onDenied` 上报脱敏 `ajaxAll`；`ajaxTestAll` 返回等长耗时毫秒数组，失败/超时按 `-1` 占位并上报 `ajaxTestAll`；并发上限 4、URL 列表上限 32、`skipRateLimit` 仅签名兼容（本桥无全局限速器）；注册于 `js_interpreter_evaluator.dart:698-703` | 已按此落点实现（见 §2.4） |
| `java.head(url, headers?, timeout?)` | HEAD 请求返回响应对象 | — | **已实现**（2027-01-02 补录，分支 `fix/gap-p0-http`）：`js_http_bridge.dart:458-459,658-670` 新增 case，返回与 `get`/`post` 同形态的只读响应对象（`body()`/`header(name)`/`code()`，`js_source_response.dart:152-173`）；`headers` 兼容对象与 JSON 对象文本、按同一白名单/敏感头规则校验，`timeoutMs` 只能收紧桥默认超时；注册于 `js_interpreter_evaluator.dart:695`；三者均受 `js_host_await.dart:385-391` 的旧式同步写法自动 `await` 支持 | 已按此落点实现（见 §2.4） |
| `java.timeFormatUTC(time)` | 按 UTC 格式化时间 | — | **已实现**（2027-01-02 补录，分支 `fix/gap-p0-crypto`）：参数口径与上限同 `timeFormat`（毫秒时间戳，整数 number 或纯十进制数字字符串），按 UTC 输出 `yyyy-MM-dd HH:mm:ss`（年份限 0–9999）；多余实参 `E_CAPABILITY_UNSUPPORTED`，非法类型或越界时间戳 `E_JS_EXCEPTION`；原 `timeFormat`（本地时区）行为不变（`js_sync_java_bridge.dart:790-830,1070`） | 已按此落点实现（见 §2.2） |
| `java.androidId()` | 设备 Android ID | — | 成员已注入但平台通道未接入：调用固定上报 `E_CAPABILITY_UNSUPPORTED`（成员名 `androidId`）并返回 null，不读取任何设备标识（2027-01-02 补录，分支 `fix/gap-p0-crypto`，`js_sync_java_bridge.dart:939-951,1074`） | 待 `core/platform/platform_capabilities.dart` 能力位 + 平台通道接入（只读且需显式开关，隐私口径） |
| `java.getWebViewUA()` | WebView 默认 UA | — | **已实现**（同上）：零参，按 `pickAwaitUserAgent` 口径返回书源请求头里的 `User-Agent`（缺失/空白回落内置默认 UA），求值器把 `RuleContext.sourceHeaders` 透传给同步桥；多余实参 `E_CAPABILITY_UNSUPPORTED`，超限 `E_RESOURCE_LIMIT`（`js_sync_java_bridge.dart:917-937,1073`；`js_interpreter_evaluator.dart:658-661`；`core/parser/browser_await_target.dart:100`） | 已按此落点实现（见 §2.2） |
| `java.getVerificationCode()` | 打开验证码识别 | — | 成员已注入但验证码通道未接入：调用固定上报 `E_CAPABILITY_UNSUPPORTED`（成员名 `getVerificationCode`）并返回 null，不弹界面、不读取任何图像（2027-01-02 补录，分支 `fix/gap-p0-crypto`，`js_sync_java_bridge.dart:953-965,1075`）；现有唯一人机验证路径仍是 `java.startBrowserAwait` 与挑战页闭环（`js_browser_await_bridge.dart:1-15`、`docs/compat/legado-capability-matrix.md:216`） | 待新平台验证码桥（识别 + 弹窗）接入，无能力位时保留 `E_CAPABILITY_UNSUPPORTED` |

### 3.2 P1：常见但有替代路径、或影响面较窄

| API | Legado 签名 / 语义 | 竞品参考 | 我方现状 | 建议落点 |
| --- | --- | --- | --- | --- |
| `java.webViewGetSource(...)`、`java.webViewGetOverrideUrl(...)`、`webView(html, url, js, cacheFirst=false)` 的联网加载 | 用 WebView 加载 URL（可执行 js）后取源码 / 被拦截的重定向 URL；`cacheFirst` 控制缓存优先 | Readori 无对应 | `webView` 只渲染调用方已加载的 HTML（`js_webview_bridge.dart:4-7`），`html` 为 null 直接拒绝（`:120-122`），无取源码 / 重定向成员；`cacheFirst` 第四参不支持 | `js_webview_bridge.dart` + `core/contracts/source_web_view.dart` 适配器新增联网加载与 URL 观测，沿用同源 / 公网 / 渲染预算校验 |
| `java.showBrowser(url, title?)` | 打开内置浏览器界面 | Readori `showReadingBrowser`、`startBrowserDp` | `java` 无 UI 类成员（`js_interpreter_evaluator.dart:572-656`），浏览器交互只有 `startBrowserAwait`（`:630-642`） | 新 UI 桥（`AppRuntime` 回调注入），无宿主时给 `E_CAPABILITY_UNSUPPORTED` |
| `java.openUrl(url)` | 用系统浏览器 / 应用打开 URL | Readori 无对应 | 未实现（同上） | 新 UI 桥 + 平台 URL 打开能力 |
| `java.openVideoPlayer(url)` | 打开视频播放器 | Readori 为空操作 | 未实现；非文本书源目前无运行时分支（`docs/compat/legado-capability-matrix.md:214`） | 新 UI 桥；无播放器时按 no-op 或 `E_CAPABILITY_UNSUPPORTED` 明确其一 |
| `java.startBrowser(url, title?)` | 打开浏览器（不等待） | legado-ios 未列出 | 仅 `startBrowserAwait(url, title)`（`js_interpreter_evaluator.dart:637`、`js_browser_await_bridge.dart:58`） | `js_browser_await_bridge.dart` 复用宿主，不等待结果 |
| `java.refreshBookInfo()`、`refreshToc()`、`refreshContent()`、`refreshBookUrl()` | 让宿主刷新书籍信息 / 目录 / 正文 / 地址 | Readori 空操作 `refreshContent`、`refreshBookUrl` | 未实现；刷新管线在 `features/reader/data/reader_content_repository.dart` 与 `source_parser.dart`，未暴露给 JS | `js_async_host.dart` + `AppRuntime` 回调桥（重入与预算保护） |
| `java.singleFlight(name, action, timeoutMs=15000)`、`java.lock(name, action, timeoutMs)`、`java.tick(name)` | 键控去重 / 互斥 / 计时 | — | 未实现；`js_async_host.dart` 仅 Promise / 超时 / 取消 | `js_async_host.dart` 新增键控互斥与计时器（受同一执行预算），evaluator `:572-656` 注册 |
| `java.importScript(url)` | 拉取并执行远程脚本 | — | 未实现；外部 `jsLib` URL 拉取已有独立口径（`js_interpreter_evaluator.dart:52-57`）但非脚本成员 | 复用 jsLib 拉取校验路径 + 受限执行 |
| `java.cacheFile(url, saveTime)` | 缓存 URL 文件（带保存时长） | — | 未实现；`cache` 桥仅内存三方法 + 磁盘 `get`/`put`/`delete`（`in_memory_js_host_cache.dart:214-216`、`js_disk_cache.dart:351`） | `js_disk_cache.dart` 扩展（受限目录、大小上限、脱敏） |
| `java.cacheContent(url, content)` | 写入正文缓存 | — | 未实现 | `cache` 桥新成员（仅本地存储，不出网） |
| `java.getFile(path)`、`readTxtFile`、`readFile`、`deleteFile`、`downloadFile` | 文件读写 / 删除 / 下载 | — | **已实现（默认关闭态）**（2027-01-02 补录，分支 `fix/gap-p1-c`）：求值器始终注入受限文件桥，成员存在但默认按 `E_CAPABILITY_UNSUPPORTED` 拒绝（不抛 ReferenceError），**仅在调用方显式注入白名单根目录 `jsLocalDirectories` 时开放**（`js_file_bridge.dart:1-30,51,97`；`js_local_path_sandbox.dart:1-20,21`；接线 `js_interpreter_evaluator.dart:242,827-838`）；路径只允许落在白名单根目录内（相对路径按第一个根目录解析），拒绝空路径 / 超长 / 控制字符 / 任何 `..` 段与符号链接逃逸（`E_PERMISSION_DENIED`）；读入 8 MiB / 文本 2 MiB / 下载写入 8 MiB 超限按 `E_RESOURCE_LIMIT` 原子拒绝、不截断；`getFile` 返回 0–255 无符号字节 JS 数组（非 Java 有符号 `byte[]`），`readTxtFile` / `readFile` 支持可选字符集（未提供按 BOM / `<meta charset>` 自动检测，默认 UTF-8），`deleteFile` 只删白名单内普通文件；`downloadFile` 未接入受限网络下载，固定 `E_CAPABILITY_UNSUPPORTED` 并返回 null | 已按此落点实现（见 §2.2） |
| `java.unzipFile`、`un7zFile`、`unrarFile`、`unArchiveFile`、`getTxtInFolder`、`get{Zip,Rar,7z}{String,ByteArray}Content` | 解压与读取压缩包文本 / 字节 | — | **部分实现（默认关闭态）**（2027-01-02 补录，分支 `fix/gap-p1-c`）：`JsArchiveBridge` 提供 `unzipFile(archivePath, destPath)`、`un7zFile`、`unrarFile`、`unArchiveFile`、`getTxtInFolder(folderPath)` 与 `getZipStringContent` / `getZipByteArrayContent`、`getRarStringContent` / `getRarByteArrayContent`、`get7zStringContent` / `get7zByteArrayContent`（`js_archive_bridge.dart:1-30,49,83,111`；接线 `js_interpreter_evaluator.dart:839-844`）；**默认关闭**（`jsLocalDirectories` 为空时全部按 `E_CAPABILITY_UNSUPPORTED` 拒绝）；只有 ZIP 具备本机纯 Dart 解码能力（`package:archive` 3.6.1，MIT，`apps/reader/pubspec.yaml` 新增依赖），RAR / 7z 无解码依赖、固定 `E_CAPABILITY_UNSUPPORTED`；归档路径 / 目标目录 / 文件夹走同一受限路径沙盒，归档条目名拒绝绝对路径、盘符、`..` 段、符号链接与非法控制字符（`E_PERMISSION_DENIED`），解压目标必须落在 `destPath` 之下；限额（归档 128 MiB / 单条目 32 MiB / 2048 条 / 累计 128 MiB / 文本 4 MiB）超限按 `E_RESOURCE_LIMIT` 原子拒绝；`getTxtInFolder` 递归收集 `.txt`（不跟随符号链接）按相对路径升序返回文本数组；`cacheFile` 仍属未实现 | 已按此落点实现（见 §2.2） |
| `java.queryTTF(url)`、`queryBase64TTF`、`replaceFont` | 读取字体与替换字体 | — | **已实现（默认关闭态）**（2027-01-02 补录，分支 `fix/gap-p1-c`）：`JsFontBridge` 提供 `queryTTF(url)` / `queryBase64TTF(base64)` / `replaceFont(name)`（`js_font_bridge.dart:1-16,39,57,72`；接线 `js_interpreter_evaluator.dart:845-849`）；本仓库当前**没有可接入的阅读器字体层**（无字体下载注册表、无运行时动态字体替换入口），故求值器默认注入关闭态桥：三成员存在、调用固定 `E_CAPABILITY_UNSUPPORTED`（`replaceFont` 返回 false，其余返回 null），**仅显式注入实现 `JsFontLayer` 的字体层（`fontLayer`，`js_interpreter_evaluator.dart:366`）时开放**，且不伪造字体名；参数校验（一参 String、长度上限，缺参 / 类型非法 `E_JS_EXCEPTION`，超长 `E_RESOURCE_LIMIT`，多余实参 `E_CAPABILITY_UNSUPPORTED`）、`queryTTF` 只接受 http(s) 绝对地址、诊断只报 `(错误码, 固定成员名)` 且不回显 URL / 字体名 / 字体字节 | 已按此落点实现（见 §2.2） |
| `java.getReadBookConfig`、`getReadBookConfigMap`、`getThemeConfig`、`getThemeConfigMap`、`getThemeMode` | 读取阅读 / 主题配置 | — | **已实现（只读、默认空投影）**（2027-01-02 补录，分支 `fix/gap-p1-c`）：`JsReadConfigBridge` 提供零参 `getReadBookConfig` / `getReadBookConfigMap` / `getThemeConfig` / `getThemeConfigMap` / `getThemeMode`（`js_read_config_bridge.dart:1-20,28,44,48,55`；接线 `js_interpreter_evaluator.dart:850-858`），传入任何实参按 `E_CAPABILITY_UNSUPPORTED` 拒绝（不猜测重载）；**数据只来自调用方投影注入**（`readBookConfig` / `themeConfig` / `themeMode`，`js_interpreter_evaluator.dart:372-378`），本桥不读设置文件、不访问存储或网络，调用方须自行剔除凭据 / 令牌 / 存储路径；无投影时四个配置成员返回 null、`getThemeMode` 返回默认值 0；每次调用返回深拷贝快照，脚本写入不回写宿主、不跨调用保留，不提供任何写配置成员 | 已按此落点实现（见 §2.2） |
| `evalJS(jsStr, result?)` | AnalyzeRule 内递归求值 | Readori `getString` 二次求值 | 无；文档桥遇 `@js:` / `<js>` / `{{}}` 直接 `E_CAPABILITY_UNSUPPORTED`（`js_document_bridge.dart:9-14,399-409`） | evaluator / 文档桥递归求值（深度与预算上限），与 `getString` 二次求值统一 |
| `reGetBook()`、`refreshTocUrl()` | AnalyzeRule 重新取书 / 刷新目录地址 | — | 未实现 | 同 refresh* 回调桥 |
| `setBaseUrl(url)`、`setRedirectUrl(url)` | AnalyzeRule 设置基准 / 重定向地址 | — | 无；`baseUrl` 每次求值只读注入（`js_interpreter_evaluator.dart:557`） | evaluator / 文档桥新增受限设置（同源校验、脱敏诊断） |
| `setLocal(key, value)` | AnalyzeRule 本地变量 | — | 无；只有每次求值临时变量 `java.put`/`get`（`js_interpreter_evaluator.dart:581-584,614-619`） | `JsRuleVariables` 视图扩展 |
| 全局 `rssArticle`、`fromBookInfo`、`paraIndex`、`paraData` | `AnalyzeRule` 全局绑定 | — | 未注入（全局表 `js_interpreter_evaluator.dart:556-571,698-720`） | evaluator 注入 + `RuleContext` 字段 + parser / 订阅源传值 |
| `java.ajax(url, callTimeout?)`、`java.connect(url, header?, callTimeout?)` | 带调用超时 / 连接头的重载 | — | `_fetchAjax` 只取第一参（`js_http_bridge.dart:437-441`），`connect` 只取第一参（`:413,570-571`）；`ajax` 尾随 JSON 选项串只取 `headers`（`:429-436,442-454`） | `js_http_bridge.dart` 扩展参数与单次超时覆盖 |
| `java.getStrResponse()`、`initUrl()` | 取响应对象 / 初始化 URL（Readori） | Readori 明确列出 | 无；响应对象只有 `body()` / `header(name)` / `code()`（`js_source_response.dart:152-173`） | `js_source_response.dart` 增成员 + `js_http_bridge.dart` 入口 |
| `infoMap` 的 Map 方法：`get` / `put` / `remove` / `putAll` / `set` / `containsKey` / `containsValue` / `isEmpty` / `size` / `clear` / `saveNow` | 书详页信息映射方法（`save` 之外） | legado-ios `infoMap` 成员 | 仅 no-op `save()`（`js_interpreter_evaluator.dart:2212-2224`，注入 `:698`）；属性读写可用，不持久化、无这组方法 | `_buildJsInfoMapGlobal` 扩展（或接 infoMap 存储） |
| `source.refreshJSLib()` | 重新加载 jsLib | — | 未实现（`docs/compat/legado-capability-matrix.md:308` 已记） | `js_source_bridge.dart` + jsLib 缓存失效钩子 |

### 3.3 P2：低频 / 已废弃 / 依赖其他子系统

| API | Legado 签名 / 语义 | 竞品参考 | 我方现状 | 建议落点 |
| --- | --- | --- | --- | --- |
| 旧 `java.aes*`、`des*`、`tripleDES*` 系列 | 官方已标 deprecated，老书源仍在用 | — | 仅 `aesBase64DecodeToString` 一项（`js_sync_java_bridge.dart:60-73,743`） | 不补旧成员；由 `createSymmetricCrypto`（P0）覆盖 |
| `JavaImporter`、`JavaAdapter` | Rhino Java 互操作语法 | — | `js_interpreter` 不支持；`Packages` 之外无 Java 互操作 | 评估语法支持成本，优先提供等价宿主 API |
| `Packages.*`（`java.lang.Thread.sleep` 之外） | 访问任意 Java 类 | — | `js_sleep_bridge.dart:8-17` 仅开放 `sleep(ms)`（≤30 秒，`:6`） | 保持白名单，不开放通用包访问 |
| 内置 CryptoJS（Readori） | 书源脚本直接 `CryptoJS.AES.encrypt(...)` 等 | Readori 内置 | 无内置 JS 库 | 由 P0 Java 加密对象或书源 `jsLib` 替代；如需内置，在 `js_library_scope.dart` 中处理保留名与注入 |
| `speakText`、`speakVoice`、`speakSpeed` | 朗读文本 / 音色 / 语速 | legado-ios | 无（TTS 未接入 JS 宿主） | 阅读器 TTS 层 + 新桥 |
| `$`（全局选择器快捷函数） | legado-ios 的规则简写 | legado-ios | 无；文档桥只暴露 5 成员（`js_document_bridge.dart:186-192`） | evaluator 全局注入，转调文档桥 `getString` / `getElements` |
| `gInt` + 索引取值 | legado-ios 的全局辅助 | legado-ios | 无 | 待明确语义后补，或由 `java.get` / 数组取值替代 |
| Readori 隐式变量与扩展：`input`、`url`、`sourceUrl`、`variables`、`cookieHeader`、`cookieString`、`bookName`、`bookAuthor`、`chapterUrl`、`chapterTitle`、`headers`、`previousResult`；`getUserAgent`、`deviceID`、`copyText`、`startBrowserDp` | Readori 扩展上下文 | Readori | 仅 `book` / `chapter` 部分字段（`js_reading_context.dart:73-103`）与 `key` / `page`（`js_interpreter_evaluator.dart:563-566`） | 按真实书源引用频度逐步补齐；与 P0/P1 重叠项合并实现 |

## 4. 结论与后续

1. **现状定位**：当前 JS 宿主覆盖三类能力——① 同步字符串 / 编码 / 摘要 / 工具成员（`js_sync_java_bridge.dart:1052-1076`，23 项）与加解密对象桥（`js_crypto_bridge.dart`）；② 本地 HTML CSS 文档桥（`js_document_bridge.dart:186-192`，5 成员）；③ 受限网络、Cookie、缓存、书源 / 书籍（含书级变量）/ 章节快照（`js_http_bridge.dart:404-422`、`js_interpreter_evaluator.dart:556-720`）。这覆盖了搜索 / 发现 / 详情 / 目录 / 正文的常见纯字符串处理，但**书源脚本用到的源交互、上下文变量与加解密族缺口集中**。
2. **P0 影响**：缺失成员多以两种方式出现——全局或成员不存在（`E_JS_EXCEPTION`），或签名不支持（`E_CAPABILITY_UNSUPPORTED`）。前者直接中断整条 JS 规则，是书源解析失败的主要来源（全局 `src` / `title` / `nextChapterUrl` / `chapters` 已于 2027-01-02 补齐，见 §2.1 / §3.1；`java.getSource` / `getTag`、`source` 登录头 / 登录信息、`book` 书级变量 `variable`/`getVariable`/`putVariable`/`variableMap`、`cookie` 覆盖写入）。建议第一批先补「文档桥多参与 `getStringList` + 全局隐式变量 + `java` 工具（`toNumChapter` / `htmlFormat` / `md5Encode16` / `digestBase64Str` / `HMac*`）」，第二批补「`source` 登录头 / 登录信息、`cookie` 覆盖写入」（`book.variable` / `putVariable` / `variableMap` 已于 2027-01-02 分支 `fix/host-p0-book-var` 补齐，见 §2.5 / §3.1），第三批补「`ajaxAll` / `head`、`timeFormatUTC` / `androidId` / `getWebViewUA` / `getVerificationCode`、`createSymmetricCrypto`」。（文档桥多参 `getString` / `getStringList` 与 `setContent` 双参已于 2027-01-02 分支 `fix/gap-p0-parse` 补齐，见 §2.3 / §3.1；`java.head`、`java.ajaxAll`、`java.ajaxTestAll`、`java.getSource`、`java.getTag` 已于 2027-01-02 分支 `fix/gap-p0-http` 补齐，见 §2.4 / §3.1；`java` 工具 / 摘要 / 加解密成员 `md5Encode16` / `digestBase64Str` / `HMacHex` / `HMacBase64` / `timeFormatUTC` / `toNumChapter` / `htmlFormat` / `getWebViewUA` / `createSymmetricCrypto` 已于 2027-01-02 分支 `fix/gap-p0-crypto` 补齐，`androidId` / `getVerificationCode` / `createAsymmetricCrypto` / `createSign` 已注入但固定 `E_CAPABILITY_UNSUPPORTED`，见 §2.2 / §3.1）
3. **实现口径**：P0/P1 新增成员沿用现有桥的脱敏诊断（只报 `(错误码, 固定成员名)`）、限额（原子拒绝、不截断）与同源 / 公网校验；涉及文件、压缩、WebView、UI、TTS、验证码的成员须挂平台能力位，无能力时给 `E_CAPABILITY_UNSUPPORTED`，不降级为无校验实现（文件 / 解压 / 字体 / 只读配置桥已于 2027-01-02 分支 `fix/gap-p1-c` 按此口径补录，见 §2.2 / §3.2）。
4. **验证**：本轮只做静态盘点，**未运行** `flutter test` / `flutter analyze`，也未做真机 / 联网验收；每条补齐都应有定向单测（`js_sync_java_bridge_test.dart`、`js_document_bridge*`、`js_source_bridge_test.dart`、`js_reading_context` 相关与 `js_http_bridge_source_gaps_test.dart`）+ 真实书源回归，再回填本清单与 `legado-capability-matrix.md`。
5. **与能力矩阵的关系**：本清单只列宿主 API 缺口，不改写 `docs/compat/legado-capability-matrix.md` 的状态统计；矩阵中 `java.*` 行按功能类别合并，逐成员明细与行号以本文件为准。矩阵侧的入口见 [Legado 规则能力覆盖矩阵](./legado-capability-matrix.md)。
