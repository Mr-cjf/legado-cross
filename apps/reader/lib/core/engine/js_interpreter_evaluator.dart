/// 基于纯 Dart `js_interpreter` 的 [JsEvaluator] 实现。
///
/// 只提供 Legado JS 规则的最小执行能力：
/// - 全局 `result`（当前规则内容）、`baseUrl`、`sourceKey`；上下文提供时另有
///   `book`、`chapter`；
/// - Legado 正文 / 目录隐式全局 `title`（当前标题）、`src`（规则上一步结果）、
///   `nextChapterUrl`（正文下一页地址）与 `chapters`（目录章节只读投影数组，
///   仅 `index` / `title` / `url`，按 `maxJsChapters` 截断）：每次求值都显式
///   注入，上下文缺失时分别为空串 / 空数组，避免脚本引用时抛 ReferenceError；
/// - Legado 搜索 / 发现脚本全局 `key`（搜索关键词，取 [RuleContext.variables]
///   同名键，缺省空串）与 `page`（页码，同名键，缺省 `"1"`）：每次求值都重新
///   注入，脚本读写不再抛 ReferenceError，脚本写入的 `key` / `page` 不跨求值
///   残留；
/// - Readori 隐式全局变量 `input` / `previousResult`（均取 `RuleContext.src`）、
///   `url`（`baseUrl`）、`sourceUrl`（`sourceUrl`，缺失回退内部 `sourceKey`）、
///   `variables`（规则变量只读快照）、`headers`（书源公开请求头快照）、
///   `cookieHeader` / `cookieString`（Cookie 请求头文本，来自注入的 Cookie
///   存储或规则上下文请求头）、`bookName` / `bookAuthor`（`book` 投影的
///   `name` / `author`）、`chapterUrl` / `chapterTitle`（`chapter` 投影，
///   `chapterUrl` 剥离 userinfo 凭据、`chapterTitle` 缺失回退 `title`）：每次
///   求值显式覆盖，上下文取不到时注入空串 / 空对象（见
///   `js_readori_bridge.dart` 的 `buildReadoriImplicitGlobals`）；
/// - 朗读全局 `speakText` / `speakVoice` / `speakSpeed`：当前未接入 TTS 宿主，
///   每次求值重新注入默认值（空串 / 空串 / `1`），脚本写值只作用于本次求值的
///   JS 全局，不产生朗读、不跨求值保留；
/// - Legado 环境对象全局 `Env`：每次求值注入一个新的可读写 JS 对象（属性写入
///   只作用于本次求值内的对象，不回写宿主、不跨求值残留），并附带当前书源
///   环境只读快照字段 `bookSourceUrl` / `baseUrl` / `sourceKey`，避免脚本引用
///   `Env` 时抛 ReferenceError；
/// - Legado 临时对象全局 `$$$`：每次求值注入一个新的空 JS 对象（可自由读写
///   属性），脚本 `$$$.url = ...` 不再因全局缺失抛 ReferenceError；写入只在
///   本次求值内可见，不跨求值保留；
/// - Legado 书详页全局 `infoMap`：每次求值注入一个新的可读写 JS 对象，并带
///   Map 方法组 `get` / `put` / `remove` / `putAll` / `set` / `containsKey` /
///   `containsValue` / `isEmpty` / `size` / `clear` 与 no-op `save()` /
///   `saveNow()`（部分书源脚本写 `infoMap["频道"] = ...; infoMap.save()`），
///   属性读写与方法只作用于本次求值内的对象，不写入任何持久存储；
/// - `java.log(...)` 日志桥，写入 [JsEvaluationResult.logs]；
/// - `java.toast(message)` 受限消息桥：只在显式注入 [sourceFormToast] 的
///   表单本地求值会话中注入（见 [JsSourceFormActions] 与
///   [buildJsSourceFormToastBridge]），消息长度、条数与去重均受限；默认
///   规则执行不注入该成员，也不把它写入日志或诊断；
/// - `java.toast(message)` / `java.longToast(message)` 通用消息桥：仅在显式
///   注入 [onToast] 或 [enableToast] 为 true 时追加，回调收到 `(消息, long)`；
///   未提供 [onToast] 时 [enableToast] 提供 no-op 桥，脚本调用不抛
///   ReferenceError；默认规则执行不注入，注入表保持既有行为；
/// - `java.base64Encode` / `java.base64Decode` / `java.encodeURI` 同步桥
///   （见 [buildJsSyncJavaBridge]）；
/// - 全局函数 `$`：legado-ios 风格的规则简写，等价于
///   `java.getString(rule[, mContent][, isUrl])` / `java.getString(rule, unescape)`，
///   复用本次求值同一个本地文档桥实例（同一调用计数上限与诊断口径，成员名
///   仍为 `getString`）；元素集合请用 `java.getElements` / `java.getElement`；
/// - `java` 宿主扩展成员 `getUserAgent()` / `deviceID()` / `copyText(text)` /
///   `startBrowserDp(url[, title])`（见 [JsHostExtBridge]，P2）：`getUserAgent`
///   取书源公开请求头 `User-Agent`（缺失回落默认 UA 常量），`deviceID` 返回
///   调用方注入的设备标识（未注入为空串，不伪造），两者零参且只读；
///   `copyText` / `startBrowserDp` **默认关闭**（成员存在，调用按
///   `E_CAPABILITY_UNSUPPORTED` 拒绝并返回 null），只有显式注入 [onCopyText] /
///   [onStartBrowserDp] 回调时才执行，诊断不回显文本、URL 或标题；
/// - `java.getString(rule[, mContent][, isUrl])` /
///   `java.getStringList(rule)` / `java.getElements(rule)` / `java.getElement(rule)` /
///   `java.setContent(text[, baseUrl])` 本地文档桥（见 [buildJsDocumentBridge]）：每次
///   求值用本次实际初始内容（与全局 `result` 同源）新建一个隔离实例，只做
///   本地选择器匹配，拒绝 `@js:` / `<js>` / `{{}}` / 正则 / XPath / JSONPath
///   等未支持能力，拒绝一律复用 [onHostError] 上报脱敏诊断；
/// - 本地文件 / 解压 / 字体 / 只读配置桥（`java.getFile` / `readTxtFile` /
///   `readFile` / `deleteFile` / `downloadFile`、`java.unzipFile` /
///   `getTxtInFolder` / `getZip*Content` 等、`java.queryTTF` /
///   `queryBase64TTF` / `replaceFont`、`java.getReadBookConfig(Map)` /
///   `getThemeConfig(Map)` / `getThemeMode`）：默认全部为关闭态（成员存在，
///   调用固定按 `E_CAPABILITY_UNSUPPORTED` 拒绝，不抛 ReferenceError）。本地
///   文件 / 归档桥只在显式注入白名单根目录 [jsLocalDirectories] 时开放，路径
///   校验走受限路径沙盒（越界 / `..` / 符号链接逃逸 / 大小超限原子拒绝）；
///   字体桥只在显式注入 [fontLayer] 时开放；只读配置桥的数据只来自调用方投影
///   （[readBookConfig] / [themeConfig] / [themeMode]），不含凭据，且每次调用
///   返回深拷贝快照；`downloadFile(url, path)` 为异步成员（经异步宿主返回
///   Promise），复用本次求值的受限 HTTP 桥拉取并写入白名单内路径，成功返回
///   规范化后的本地绝对路径、失败返回空串并上报脱敏诊断；未注入 HTTP 桥
///   （无安全上下文）或文件桥关闭时同样按 `E_CAPABILITY_UNSUPPORTED` 拒绝；
/// - `cache.getFromMemory` / `cache.putMemory` / `cache.deleteMemory` 内存桥
///   （见 [InMemoryJsHostCache]，按内部 `sourceKey` 分区）；显式注入
///   [JsDiskCache] 时叠加磁盘桥 `cache.get` / `cache.put` / `cache.delete`
///   （同样只按内部 `sourceKey` 分区，不使用 URL 回退）；
/// - `source` 书源快照（见 [buildJsSourceBridge]，取自 [RuleContext] 的
///   `sourceUrl` / `sourceVariable` / `sourceHeaders` / `sourceLoginUrl` /
///   `sourceEnabledCookieJar` / `sourceName` / `sourceLoginHeader` /
///   `sourceLoginInfo`）；除 `bookSourceUrl` 外还提供 Legado 属性别名
///   `source.key`（同 `getKey()`，即真实书源 URL）、`source.loginUrl` 与
///   `source.enabledCookieJar`；显式注入 [JsSourceVariableStore] 时额外提供
///   `source.setVariable(value)` 写回当前内部 `sourceKey`；登录态成员
///   `source.getLoginHeader()` / `getLoginInfo()` / `putLoginHeader()` /
///   `removeLoginHeader()` / `putLoginInfo()` / `removeLoginInfo()` /
///   `getHeaderMap(includeLogin)` / `getTag()` / `login()` 始终注入：显式注入
///   [JsSourceLoginStore] 时写入落到当前内部 `sourceKey` 并在求值末等待落盘，
///   `login()` 固定返回 `E_CAPABILITY_UNSUPPORTED`；`java.getSource()` 返回
///   同一 [buildJsSourceBridge] 只读快照对象（与 `source` 全局同一口径与
///   同一份状态）、`java.getTag()` 复用 `source.getTag()` 同一实现；
/// - 书级变量桥 `book`（见 [buildJsBookGlobal] / `js_reading_context.dart`）：
///   每次求值按 `RuleContext.book` 投影重建 `book` 全局（含 `name` /
///   `bookUrl` / `tocUrl` / `coverUrl` 只读字段与 `variable` / `getVariable` /
///   `putVariable` / `variableMap` / `readConfig` / `setUseReplaceRule`）。
///   投影来自 `RuleContext.book`（求值前归一化，函数成员不随上下文传递，
///   一律在本层重建）；`RuleContext.bookKey` 定位书级变量分区，
///   `RuleContext.bookVariable` 为无覆盖时的回退快照。显式注入
///   [JsBookVariableStore] 时 `putVariable` 写回当前书分区并在求值末等待
///   落盘；未注入时写入只保留在本次求值的桥实例内。`readConfig` 固定
///   null、`setUseReplaceRule` 固定按 `E_CAPABILITY_UNSUPPORTED` 上报
///   （每书 ReadConfig 投影与写回尚未接入）；
/// - 书源内联库 `jsLib` 全局注入：仅当 [RuleContext.jsLib] 非空且通过
///   [JsLibraryScope.wrap] 的静态预检（只接受有名同步函数声明与受限字符串
///   常量绑定，有界长度/个数），且不声明宿主对象/危险属性/内建对象名时，
///   在本次求值前把库声明装入全局作用域，`@js` / `<js>` / `{{}}` 脚本可
///   直接调用库函数（对齐 Legado 的书源级 JS 库）；预检失败或命中保留名时
///   不注入并追加固定脱敏诊断，规则脚本本身仍按原样求值。未配置 `jsLib`
///   的书源行为不变；JSON 映射形态的外部 URL
///   （`{"名称":"https://.../jsLib.js"}`，见
///   [JsLibraryScope.externalJsLibUrls]）在条目首次建立时经受限 HTTP 桥
///   （仅公网 HTTP(S) 目标、逐跳重定向校验、超时与响应大小上限）拉取并
///   内联为库源码，再走同一静态预检，拉取结果随缓存条目复用、不重复拉取；
///   拉取失败或内容不合规时不注入并追加固定脱敏诊断；
/// - 规则临时变量桥 `java.put(key, value)` / `java.get(key)`：每次求值只
///   绑定一次 [JsRuleVariablesView]（未注入 [ruleVariables] 时使用单次临时
///   表，仅本次求值内可见）。`java.put` 同步写入，实参按 JS 语义 `String()`
///   字符串化（数组逗号拼接、对象 `[object Object]`、数字/布尔字面量），
///   与 Legado 允许任意类型值的行为一致；写入失败一律降级为日志并忽略，
///   不上报宿主诊断、不把整个求值结果拖成失败。
///   `java.get` 单参普通键只读该视图（未命中返回 null，绝不回退到网络），
///   明确 `http(s)://` 地址、显式路径（`/`、`./`、`../` 开头）或多参调用
///   委托现有受限网络 get 的 [JSNativeFunction]（不重复执行）；缺少安全
///   上下文时网络形态被拒绝，不支持的类型上报脱敏诊断并返回 null；
/// - `cookie` 桥：`cookie.getCookie(url)`、`cookie.getKey(url, key)`、
///   `cookie.setCookie(url, value)`、`cookie.replaceCookie(url, value)`、
///   `cookie.setWebCookie(url, value)`、`cookie.removeCookie(url)`（仅注入
///   [cookieStore] 时提供，见 [_cookieBridge]；操作前校验目标与可信来源同
///   scheme / host / 有效端口：有非空 `sourceUrl` 时只认该来源，未提供
///   `sourceUrl` 时回退当前规则 `baseUrl`；拒绝 userinfo 与不可信来源并脱敏
///   诊断）。`getKey` 取单键值（缺失返回空串）；`replaceCookie` 按同名覆盖
///   写入；`setWebCookie` 需要内置浏览器 CookieManager 通道，当前固定按
///   `E_CAPABILITY_UNSUPPORTED` 上报；
/// - 全局函数 `getCookie(url[, key])`：单参同 `cookie.getCookie(url)`；带非空
///   `key` 时按 `cookie.getKey(url, key)` 取单键值（同样只在注入 [cookieStore]
///   时提供）。Legado 脚本与 jsLib 在顶层 / 普通函数调用位置写
///   `getCookie(...)`（含 `this.getCookie(...)`，非严格函数调用时 `this` 是
///   globalThis）不再抛 ReferenceError；
/// - `java.getCookieHeader(url)` / `java.setCookie(url, value)`：复用 `cookie`
///   桥的 `getCookie` / `setCookie` 同一实现（同一同源校验与脱敏诊断），只在
///   注入 [cookieStore] 时提供；
/// - 异步 HTTP 宿主桥 `java.ajax(url)` / `java.connect(url)`：仅在同时注入
///   [httpClient] 且当前规则具备可校验的安全上下文（`sourceUrl` / `sourceKey`
///   可解析为公网 HTTP(S) 基址）时开放，见 [JsHttpBridge.forClient] 与
///   [JsAsyncHost.bindAll]；目标允许跨源（与 Legado `java.ajax` 一致），
///   私网/本机地址仍以 `private_network_denied` 拒绝；缺少安全上下文时不
///   注入这两个成员（脚本引用即 `E_JS_EXCEPTION`），不降级为无校验网络访问；
/// - 同一安全上下文下同时开放 `java.get(url[, headers])` 与
///   `java.post(url, body[, headers])`（只接受白名单非敏感请求头与有界
///   UTF-8 文本请求体）；两者返回只读响应对象（`body()` / `header(name)` /
///   `code()`，见 [buildJsSourceResponseObject]），对象在来源校验、响应头
///   白名单过滤与限额检查之后构造。`java.ajax` 仍返回正文文本，
///   `java.connect` 保持既有脱敏字段映射不变；
/// - 同一安全上下文下同时开放 `java.head(url[, headers[, timeoutMs]])`
///   （HEAD 请求，返回与 `get` / `post` 同形态的只读响应对象；headers 兼容
///   对象与 JSON 对象文本，timeoutMs 只能收紧默认超时）、
///   `java.ajaxAll(urlList[, skipRateLimit])`（并发受限批量 GET，返回与输入
///   等长且保序的正文数组，单项失败按空串占位并上报脱敏诊断）与
///   `java.ajaxTestAll(urlList[, timeoutMs[, skipRateLimit]])`（批量测速，
///   返回与输入等长的耗时毫秒数组，失败/超时按 `-1` 占位）；三者与 `ajax` /
///   `get` / `post` 共用同一份目标校验、请求预算与响应限额；
/// - 受限 WebView 宿主桥 `java.webView(html, url, js)`：仅在显式注入
///   [webView] 且书源基址可校验时绑定，见 [JsWebViewBridge]。只渲染调用方
///   已加载的 HTML，基准地址必须与书源同源，未支持的签名/平台与超限一律
///   脱敏拒绝；本层不发起网络请求、不重放脚本，也不在单次求值结束时关闭
///   共享的 [webView] 适配器；
/// - 模板 `{{表达式}}` 转为顶层 JS 表达式求值：每个插值先经
///   [adaptLegacyHostExpression] 处理旧式同步宿主写法，再以顶层
///   `await (...)` 等待 Promise 完成（不把未完成的 Promise 字符串化成
///   `[object Promise]` 当作正文）；不是单个受支持 JS 表达式的插值返回
///   明确诊断。
///
/// Legado 分析上下文全局 `rssArticle` / `fromBookInfo`（别名
/// `isFromBookInfo`）/ `paraIndex` / `paraData`：每次求值显式注入（缺省
/// false / false / 0 / 空串），写入不回写宿主。
///
/// 规则内可调用的分析 / 设置成员（均为 `java` 成员，当前实现策略）：
/// - `java.evalJS(jsStr, result?)`：在当前解释器内递归求值（深度上限
///   [maxEvalJsDepth]，脚本长度沿用 [maxScriptLength]）；`result` 传入时只在
///   本次嵌套求值期间临时覆盖全局 `result`，结束后恢复；内层脚本声明的
///   全局名计入本次求值清理集合；
/// - `java.setBaseUrl(url)` / `java.setRedirectUrl(url)`：受限地址设置，只
///   接受与可信来源（`sourceUrl`，缺失回退初始 `baseUrl`）同 scheme / host /
///   有效端口的 http(s) 地址，拒绝 userinfo、控制字符与跨源目标；`setBaseUrl`
///   同步更新本次求值的 `baseUrl` 全局，`java.initUrl()` 返回当前基准地址；
/// - `java.setLocal(key, value)`：与 `java.put` 共用同一 [JsRuleVariablesView]
///   （JS 语义字符串化、写入失败降级为日志）；
/// - `java.reGetBook()` / `java.refreshTocUrl()`：重新取书 / 刷新目录地址的
///   宿主回调桥；未注入对应回调时按 `E_CAPABILITY_UNSUPPORTED` 上报；
/// - `java.getStrResponse()`：返回本次求值最近一次成功响应的脱敏响应对象
///   （与 `java.connect` 同结构）；尚未成功请求时返回 null；
/// - `source.refreshJSLib()`：剔除当前解释器缓存条目，下次求值重新预检 /
///   拉取书源 `jsLib`。
///
/// 求值前对实际 JS 代码调用 [adaptLegacyHostExpression]（位于任何 IIFE
/// 包裹之前），只为受支持的旧式同步宿主写法注入 `await`：`java.ajax`、
/// `java.connect`（含 `.getBody()` / `.body` 成员链，改写为
/// `(await java.connect(...)).getBody()`）、`java.head`、`java.ajaxAll`、
/// `java.ajaxTestAll`、`java.startBrowserAwait`、`java.cacheFile`、
/// `java.importScript` 与 `java.downloadFile`；
/// 普通 JS、已有 `await` 与同步工具原样保留。
///
/// 求值统一走异步入口 [JSInterpreter.evalAsyncToDart]：单次执行不重放，
/// 每次求值结束在 `finally` 中关闭 HTTP 桥（[JsHttpBridge.close]）与
/// 异步宿主（[JsAsyncHost.close]），停止后不结算残留 Promise 或恢复微任务。
///
/// 不实现定时器与任意原生 Java 访问；WebView 只在显式注入 [webView] 时按
/// 上述受限桥开放；`cache.*` 磁盘缓存与
/// `source.setVariable` 写回仅在显式注入对应
/// 存储时接线，未注入时保持纯内存/只读行为。脚本调用未知 `java.<成员>()`
/// 时归类为 `E_CAPABILITY_UNSUPPORTED`（诊断带成员名，不回显异常原文）；
/// 其余普通执行失败为 `E_JS_EXCEPTION`；本次求值已有宿主诊断时保留宿主
/// 诊断码，不被 `E_JS_EXCEPTION` 覆盖；宿主桥拒绝的调用以对应错误码进入
/// 诊断。
/// `java.toast` 仅在表单本地会话显式注入 [sourceFormToast] 时追加，默认
/// 规则执行路径保持不注入；通用 `toast` / `longToast` 需要显式提供
/// [onToast] 或 [enableToast]。
///
/// 解释器复用：`JSInterpreter` 实例按 `(sourceKey, jsLib, enableToast,
/// enableJsoup, cookie 桥)` 缓存复用（见 [JsInterpreterCache]：容量有界、
/// 空闲过期；同键条目在途时本次回退新建临时解释器，绝不并发共用同一 VM）。
/// 每次求值仍重建 `result` / `baseUrl` / `sourceKey` / `key` / `page` / `Env` /
/// `book` / `chapter` / `title` / `src` / `nextChapterUrl` / `chapters` /
/// Readori 隐式变量（`input` / `url` / `sourceUrl` / `variables` / `headers` /
/// `cookieHeader` / `cookieString` / `bookName` / `bookAuthor` / `chapterUrl` /
/// `chapterTitle` / `previousResult`）/ `speakText` / `speakVoice` /
/// `speakSpeed` / 全局 `$`
/// （命中时 `book` / `chapter` 显式设置或清成 `undefined`，不沿用上一次
/// 求值的值）、全部宿主桥、超时预算、诊断收集与 cleanup；求值后清理本次
/// 脚本声明的全局名，恢复「每次求值都看到干净全局作用域」的语义（`let` /
/// `const` / `class` 词法绑定重复声明会直接抛 SyntaxError）。求值被停止
/// （超时/取消）或脚本失败时剔除缓存条目，不复用可能被污染的解释器。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:js_interpreter/js_interpreter.dart';

import '../contracts/rule_engine.dart';
import '../contracts/source_http_client.dart';
import '../contracts/source_web_view.dart';
import 'in_memory_js_host_cache.dart';
import 'js_archive_bridge.dart';
import 'js_file_bridge.dart';
import 'js_font_bridge.dart';
import 'js_interpreter_cache.dart';
import 'js_async_host.dart';
import 'js_browser_await_bridge.dart';
import 'js_browser_ui_bridge.dart';
import 'js_book_variable_store.dart';
import 'js_concurrency_bridge.dart';
import 'js_crypto_bridge.dart';
import 'js_disk_cache.dart';
import 'js_document_bridge.dart';
import 'js_evaluator.dart';
import 'js_execution_context.dart';
import 'js_execution_evaluator.dart';
import 'js_host_await.dart';
import 'js_http_bridge.dart';
import 'js_import_script_bridge.dart';
import 'js_java_cache_bridge.dart';
import 'js_jsoup_bridge.dart';
import 'js_library_scope.dart';
import 'js_read_config_bridge.dart';
import 'js_readori_bridge.dart';
import 'js_reading_context.dart';
import 'js_refresh_bridge.dart';
import 'js_rule_variables.dart';
import 'js_sleep_bridge.dart';
import 'js_source_bridge.dart';
import 'js_source_form_actions.dart';
import 'js_source_login_store.dart';
import 'js_source_variable_store.dart';
import 'js_sync_java_bridge.dart';
import 'js_webview_bridge.dart';

const Object _unset = Object();

class JsInterpreterEvaluator implements JsExecutionEvaluator {
  const JsInterpreterEvaluator({
    this.cookieStore,
    this.jsHostCache,
    this.diskCache,
    this.variableStore,
    this.loginStore,
    this.bookVariableStore,
    this.ruleVariables,
    this.httpClient,
    this.webView,
    this.browserAwaitHost,
    this.refreshHost,
    this.browserUiHost,
    this.sourceFormToast,
    this.onToast,
    this.enableToast = false,
    this.enableJsoup = false,
    this.interpreterCache,
    this.jsLocalDirectories = const <String>[],
    this.fontLayer,
    this.readBookConfig,
    this.themeConfig,
    this.themeMode,
    this.deviceId = '',
    this.onCopyText,
    this.onStartBrowserDp,
    this.onReGetBook,
    this.onRefreshTocUrl,
  });

  /// `cookie.*` 桥使用的 Cookie 存储。
  ///
  /// 为 null 时不注入 `cookie` 全局对象（脚本引用 `cookie` 会得到
  /// `E_JS_EXCEPTION` 诊断），避免 Cookie 调用被静默吞掉。
  final CookieStore? cookieStore;

  /// `cache.*` 桥使用的进程内缓存。
  ///
  /// 为 null 时回退到类级默认实例（见 [_defaultHostCache]）：同一进程内
  /// 多次求值共享，按内部 `sourceKey` 分区隔离。需要更严格隔离时由调用方
  /// 显式注入独立实例（`createDefaultAppServices` 即为同一服务实例共享一份）。
  final InMemoryJsHostCache? jsHostCache;

  /// 未显式注入 [jsHostCache] 时使用的默认缓存。
  static final InMemoryJsHostCache _defaultHostCache = InMemoryJsHostCache();

  /// `cache.*` 磁盘持久化桥使用的缓存（`get` / `put` / `delete`）。
  ///
  /// 为 null 时 `cache.*` 保持 [jsHostCache] 的纯内存行为；注入时保留原
  /// 内存 API 并叠加磁盘方法表，两者都按内部 `sourceKey` 分区（不使用 URL
  /// 回退）。缓存生命周期（`open` / `close`）由调用方管理，求值结束时只对
  /// 已打开的缓存 `flush`。
  final JsDiskCache? diskCache;

  /// `source.setVariable` 写回使用的书源变量持久存储。
  ///
  /// 为 null 时 `source` 保持纯只读快照（不注入 `setVariable`）；注入时
  /// 写回当前内部 `sourceKey`，并在求值结束的异步边界等待持久化落盘。
  final JsSourceVariableStore? variableStore;

  /// `source.getLoginHeader` / `putLoginHeader` / `getLoginInfo` /
  /// `putLoginInfo` 使用的书源登录态持久存储。
  ///
  /// 为 null 时登录态保持只读快照（写入按 `E_CAPABILITY_UNSUPPORTED` 上报）；
  /// 注入时写入当前内部 `sourceKey`，并在求值结束的异步边界等待持久化落盘。
  final JsSourceLoginStore? loginStore;

  /// 书级变量（`book.putVariable` / `book.variableMap`）写回使用的持久存储。
  ///
  /// 为 null 时 `book.putVariable` 只改本次求值的桥内存映射（不跨求值持久
  /// 化）；注入时写回 `RuleContext.bookKey` 分区，并在求值结束的异步边界
  /// 等待持久化落盘。
  final JsBookVariableStore? bookVariableStore;

  /// `java.get` / `java.put` 使用的规则临时变量表。
  ///
  /// 为 null 时每次求值使用独立临时表（读写只在本次求值内可见，不跨求值
  /// 保留）；注入时每次求值按当前内部 `sourceKey` 调用一次
  /// [JsRuleVariables.bind]，并在 `java.get` / `java.put` 之间共享同一视图。
  final JsRuleVariables? ruleVariables;

  /// 异步 HTTP 宿主（`java.ajax` / `java.connect` 等）使用的书源 HTTP 客户端。
  final SourceHttpClient? httpClient;

  /// `java.webView(html, url, js)` 使用的书源 WebView 渲染能力。
  ///
  /// 为 null 时不注入 `webView` 成员（脚本引用即 `E_JS_EXCEPTION`）；注入时
  /// 只开放 [JsWebViewBridge] 的受限调用：渲染调用方已加载的 HTML、基准地址
  /// 必须与书源同源，失败按稳定错误码脱敏拒绝。适配器由调用方持有，单次求值
  /// 结束只结束桥（[JsWebViewBridge.close]），不关闭共享适配器。
  final SourceWebView? webView;

  /// `java.startBrowserAwait` 使用的浏览器人机验证宿主。
  ///
  /// 优先于 [webView] 自带的验证能力：统一宿主（如 `AppRuntime` 装配的
  /// InAppWebView 宿主）在这里注入时，即使未注入 [webView] 或 [webView] 不
  /// 实现 [SourceBrowserAwaitHost]，`java.startBrowserAwait` 也走该宿主。
  /// 为 null 时回退 [webView]（若其实现 [SourceBrowserAwaitHost]）。
  final SourceBrowserAwaitHost? browserAwaitHost;

  /// `java.refreshBookInfo` / `refreshToc` / `refreshContent` /
  /// `refreshBookUrl` 的宿主刷新回调。
  ///
  /// 为 null 时四个成员仍注入，但固定上报 `E_CAPABILITY_UNSUPPORTED`
  /// （成员存在但刷新管线尚未接入，不伪造刷新成功）。
  final JsRefreshHost? refreshHost;
  /// `java.showBrowser` / `java.openUrl` / `java.openVideoPlayer` 使用的
  /// 浏览器界面类宿主。
  ///
  /// 为 null 时不注入这三个成员之外的降级路径：只要书源来源可校验就绑定
  /// 成员，调用时以 `E_CAPABILITY_UNSUPPORTED` 明确拒绝（与
  /// `java.startBrowserAwait` 一致）。
  final SourceBrowserUiHost? browserUiHost;

  /// 表单本地求值会话的受限 `java.toast` 消息回调。
  ///
  /// 默认 null：不注入 `java.toast`，默认规则执行不受影响。只有
  /// [JsSourceFormActions] 在已校验的受限求值器副本上显式注入会话级回调，
  /// 并由 [buildJsSourceFormToastBridge] 约束消息长度、条数与去重；该回调
  /// 不写入日志或诊断，也不附带来源、URL、凭据或系统前缀。
  final void Function(String message)? sourceFormToast;

  /// 发现脚本 / explore 解析等通用规则路径的 toast 消息回调。
  ///
  /// 回调收到消息文本与是否长提示（`long`：`java.longToast` 为 true，
  /// `java.toast` 为 false）。为 null 且 [enableToast] 为 false 时不注入
  /// `java.toast` / `java.longToast`，默认注入表保持不变；[enableToast] 为
  /// true 且未提供回调时注入 no-op 桥，脚本调用不抛 ReferenceError。
  final void Function(String message, {bool? long})? onToast;

  /// 未提供 [onToast] 时是否仍注入 no-op 的 `java.toast` / `java.longToast`。
  final bool enableToast;

  /// `java.reGetBook()` 的宿主回调（重新拉取书籍详情）。
  ///
  /// 默认 null：成员仍注入，但固定按 `E_CAPABILITY_UNSUPPORTED` 上报并返回
  /// null（与 `source.login()` 同一做法），不静默吞掉，也不发起任何刷新。
  final void Function()? onReGetBook;

  /// `java.refreshTocUrl()` 的宿主回调（重新解析目录地址）。
  ///
  /// 默认 null：成员仍注入，但固定按 `E_CAPABILITY_UNSUPPORTED` 上报并返回
  /// null；注入时同步调用回调（异常被吞掉并上报 `E_JS_EXCEPTION`）。
  final void Function()? onRefreshTocUrl;

  /// 是否注入 `org.jsoup.Jsoup` 桥（`org.jsoup.Jsoup.parse(html)`）。
  ///
  /// 默认 false：不注入 `org` 全局对象，默认注入表与既有行为保持不变。
  /// 为 true 时注入最小子集（见 `js_jsoup_bridge.dart`）：只做本地 HTML 解析
  /// 与 CSS 选择，不联网、不执行脚本、不暴露原生 DOM 对象。
  final bool enableJsoup;

  /// 解释器复用缓存。
  ///
  /// 默认 null：每个求值器实例自持一份（见 [_interpreterCache]），生命周期
  /// 与求值器一致。worker 串行求值时按求值器实例新建（`isolate_js_worker`
  /// 每次求值新建求值器），需要显式传入 worker 级缓存才能在多次求值之间
  /// 真正复用。
  final JsInterpreterCache? interpreterCache;

  /// `java.getFile` / `readTxtFile` / `readFile` / `deleteFile` 与
  /// `java.unzipFile` / `getZipStringContent` 等本地文件 / 解压桥的白名单根目录。
  ///
  /// 默认空：本地文件与归档桥保持关闭态（成员存在，调用固定按
  /// `E_CAPABILITY_UNSUPPORTED` 拒绝），不降级为任意文件访问。只有调用方显式
  /// 给出白名单根目录时才开放；相对路径按第一个根目录解析，越界 / `..` /
  /// 控制字符按 `E_PERMISSION_DENIED` 拒绝（见 `js_local_path_sandbox.dart`）。
  final List<String> jsLocalDirectories;

  /// `java.queryTTF` / `queryBase64TTF` / `replaceFont` 使用的阅读器字体层。
  ///
  /// 默认 null：本仓库没有可接入的字体层，字体桥保持关闭态（成员存在，调用
  /// 固定按 `E_CAPABILITY_UNSUPPORTED` 拒绝，不伪造字体名）。
  final JsFontLayer? fontLayer;

  /// `java.getReadBookConfig(Map)` 的只读投影数据。
  ///
  /// 由调用方投影注入（必须自行剔除凭据、令牌、存储路径等敏感字段）；
  /// null 时对应成员返回 null。本层不读设置文件、不访问存储或网络。
  final Map<String, Object?>? readBookConfig;

  /// `java.getThemeConfig(Map)` 的只读投影数据（注入约束同 [readBookConfig]）。
  final Map<String, Object?>? themeConfig;

  /// `java.getThemeMode()` 的返回值；null 时用桥的默认值（0）。
  final Object? themeMode;

  /// `java.deviceID()` 返回的设备标识文本。
  ///
  /// 默认空串：本仓库没有设备标识的平台通道，不伪造设备号；调用方显式注入时
  /// 原样返回（调用方负责脱敏与授权口径）。
  final String deviceId;

  /// `java.copyText(text)` 的剪贴板写入回调。
  ///
  /// 默认 null：成员存在但调用按 `E_CAPABILITY_UNSUPPORTED` 拒绝（不降级为
  /// no-op，也不假装复制成功）。
  final void Function(String text)? onCopyText;

  /// `java.startBrowserDp(url[, title])` 的默认浏览器打开回调。
  ///
  /// 默认 null：成员存在但调用按 `E_CAPABILITY_UNSUPPORTED` 拒绝（Readori 的
  /// 默认浏览器打开能力尚未接入宿主通道）。
  final void Function(String url, String? title)? onStartBrowserDp;

  /// 未显式注入 [interpreterCache] 时使用的自持缓存（按实例隔离）。
  ///
  /// 类是可 `const` 构造的，实例字段只能是 final，因此可变缓存按实例身份
  /// 存放在 [Expando] 里（与 [_executionStates] 同一做法）。
  static final Expando<JsInterpreterCache> _ownedInterpreterCaches =
      Expando<JsInterpreterCache>();

  JsInterpreterCache get _interpreterCache =>
      interpreterCache ??
      (_ownedInterpreterCaches[this] ??= JsInterpreterCache());

  /// 本求值器实际使用的解释器缓存（测试用：读取构造/命中指标）。
  @visibleForTesting
  JsInterpreterCache get debugInterpreterCache => _interpreterCache;

  /// 单条脚本的最大长度（字符）。
  static const int maxScriptLength = 65536;

  /// 单次求值结果的最大总长度（字符）。
  static const int maxOutputLength = 262144;

  /// `java.evalJS` 嵌套求值的最大深度（含最外层调用）。
  static const int maxEvalJsDepth = 8;

  /// 单次求值最多收集的宿主诊断条数。
  ///
  /// 宿主桥拒绝调用时按 `(错误码, 成员名, 原因码)` 去重后收集；达到上限后
  /// 不再追加，只在结果末尾附加一条脱敏的截断说明（不含成员名与参数原文），
  /// 防止脚本循环非法调用造成无界内存增长。
  static const int maxHostDiagnostics = 16;

  /// 外部 jsLib（JSON 映射 URL）单个响应体的大小上限（字节）。
  static const int maxExternalJsLibBytes = 512 * 1024;

  /// 外部 jsLib（JSON 映射 URL）单次请求的超时预算。
  static const Duration externalJsLibTimeout = Duration(seconds: 10);

  /// 外部 jsLib（JSON 映射 URL）单次最多拉取的 URL 个数。
  static const int maxExternalJsLibUrls = 8;

  // 保留 const 构造兼容；可变生命周期按求值器实例隔离，不放入共享缓存。
  static final Expando<_EvaluatorExecutionState> _executionStates =
      Expando<_EvaluatorExecutionState>();
  _EvaluatorExecutionState get _executionState =>
      _executionStates[this] ??= _EvaluatorExecutionState();

  @override
  JsExecutionContext beginExecution({
    Duration budget = const Duration(seconds: 30),
  }) => _executionState.scope.begin(budget: budget);

  @override
  void close() {
    final state = _executionState;
    state.scope.close();
    for (final execution in state.active.keys.toList(growable: false)) {
      execution.cancel(JsStopReason.scopeClosed);
    }
    for (final cleanup in state.cleanups.toList(growable: false)) {
      cleanup();
    }
    // 自持缓存随求值器关闭一起释放；显式注入的缓存由调用方持有（worker 级
    // 缓存跨求值器实例存活），不在这里清空。
    if (interpreterCache == null) {
      _ownedInterpreterCaches[this]?.clear();
    }
  }

  @override
  Future<JsEvaluationResult> evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    bool asTemplate = false,
  }) async {
    JsExecutionContext? execution;
    try {
      execution = beginExecution();
      return await evaluateWithExecution(
        script,
        content: content,
        context: context,
        execution: execution,
        asTemplate: asTemplate,
      );
    } on JsExecutionStopped catch (error) {
      return _failure(
        const <String>[],
        Stopwatch()..start(),
        const <JsDiagnostic>[],
        errorType: 'other',
        diagnosticCode: _diagnosticCodeForStopped(error),
      );
    } finally {
      execution?.dispose();
    }
  }

  @override
  Future<JsEvaluationResult> evaluateWithExecution(
    String script, {
    Object? content,
    required RuleContext context,
    required JsExecutionContext execution,
    bool asTemplate = false,
  }) async {
    final state = _executionState;
    final stopwatch = Stopwatch()..start();
    // 本次求值已收集的宿主诊断：求值中途被 execution 停止时也要随失败诊断
    // 一起保留（不因停止而丢失）。
    final hostDiagnostics = <JsDiagnostic>[];
    try {
      if (state.scope.isClosed) {
        throw const JsExecutionStopped(JsStopReason.scopeClosed);
      }
      execution.checkActive();
      state.active.update(execution, (count) => count + 1, ifAbsent: () => 1);
      try {
        return await execution.guard(
          () => _evaluate(
            script,
            content: content,
            context: context,
            execution: execution,
            hostDiagnostics: hostDiagnostics,
            asTemplate: asTemplate,
          ),
        );
      } finally {
        final count = state.active[execution] ?? 1;
        if (count <= 1) {
          state.active.remove(execution);
          // 最外层求值结束：兜底释放本次执行占用的解释器条目（正常路径已在
          // _evaluate 里按结果保留或剔除；这里保证异常路径也不会让条目永远
          // 停留在“在途”状态）。
          _releaseInterpreters(state, execution);
        } else {
          state.active[execution] = count - 1;
        }
      }
    } catch (error) {
      final metadata = _safeErrorMetadata(error);
      final stoppedCode = _diagnosticCodeForStopped(error);
      // 非 execution 停止的意外失败：已有宿主诊断时同样保留宿主归类码，
      // 不让 E_JS_EXCEPTION 覆盖；停止原因始终优先（超时 / 取消）。
      final hostCode = error is JsExecutionStopped
          ? null
          : _primaryHostDiagnosticCode(hostDiagnostics);
      return _failure(
        const <String>[],
        stopwatch,
        hostDiagnostics,
        errorType: metadata.errorType,
        scriptLine: metadata.scriptLine,
        scriptCol: metadata.scriptCol,
        diagnosticCode: hostCode ?? stoppedCode,
      );
    }
  }

  /// 兜底释放 [execution] 占用的解释器条目。
  ///
  /// 只清在途标记：是否保留在缓存里已由 `_evaluate` 判定（失败时已剔除），
  /// 已剔除的条目 [JsInterpreterCache.release] 会静默忽略。
  void _releaseInterpreters(
    _EvaluatorExecutionState state,
    JsExecutionContext execution,
  ) {
    final leased = state.leases.remove(execution);
    if (leased == null) return;
    final cache = _interpreterCache;
    for (final entry in leased) {
      cache.release(entry);
    }
  }

  Future<JsEvaluationResult> _evaluate(
    String script, {
    Object? content,
    required RuleContext context,
    required JsExecutionContext execution,
    required List<JsDiagnostic> hostDiagnostics,
    bool asTemplate = false,
  }) async {
    execution.checkActive();
    final logs = <String>[];
    // 宿主桥拒绝调用时收集的脱敏诊断（只含错误码与成员名）。
    //
    // 有界：按 `(错误码, 成员名, 原因码)` 去重，最多收集 [maxHostDiagnostics]
    // 条；超出后只记录一次截断标记，并在结果中附加一条脱敏的截断诊断，
    // 防止脚本循环非法调用造成无界内存增长。
    final seenHostErrors = <String>{};
    var hostDiagnosticsTruncated = false;
    final stopwatch = Stopwatch()..start();
    void onHostError(String code, String member, [String? reasonCode]) {
      if (!seenHostErrors.add('$code\u0000$member\u0000${reasonCode ?? ''}')) {
        return;
      }
      if (hostDiagnostics.length >= maxHostDiagnostics) {
        hostDiagnosticsTruncated = true;
        return;
      }
      hostDiagnostics.add(
        JsDiagnostic(
          code: code,
          message: '[js] 宿主成员 $member 拒绝了本次调用',
          capability: 'js',
          member: member,
          reasonCode: reasonCode,
          elapsedMs: stopwatch.elapsedMilliseconds,
        ),
      );
    }

    // 返回对外诊断列表：截断时附加一条不含成员名与参数原文的说明。
    List<JsDiagnostic> hostDiagnosticList() {
      if (!hostDiagnosticsTruncated) return hostDiagnostics;
      return <JsDiagnostic>[
        ...hostDiagnostics,
        JsDiagnostic(
          code: RuleDiagnosticCode.resourceLimit,
          message: '[js] 宿主拒绝调用过多，诊断已截断（上限 $maxHostDiagnostics 条）',
          capability: 'js',
          elapsedMs: stopwatch.elapsedMilliseconds,
        ),
      ];
    }

    if (script.length > maxScriptLength) {
      return JsEvaluationResult(
        diagnostics: <JsDiagnostic>[
          JsDiagnostic(
            code: RuleDiagnosticCode.resourceLimit,
            message: '[js] 脚本超出长度上限（$maxScriptLength）',
            capability: 'js',
            elapsedMs: stopwatch.elapsedMilliseconds,
          ),
        ],
      );
    }

    final String rawCode;
    if (asTemplate) {
      final conversion = _templateToJs(script);
      final templateCode = conversion.code;
      if (templateCode == null) {
        const message = '[js] 模板表达式不受支持：仅支持单个 JS 表达式';
        return JsEvaluationResult(
          logs: <String>[message],
          diagnostics: <JsDiagnostic>[
            JsDiagnostic(
              code: RuleDiagnosticCode.jsException,
              message: message,
              capability: 'js',
              elapsedMs: stopwatch.elapsedMilliseconds,
            ),
          ],
        );
      }
      rawCode = templateCode;
    } else {
      rawCode = script;
    }
    // 实际 JS 求值前接入旧式同步宿主写法的 await 注入：位于任何 IIFE 包裹
    // 之前，只作用于实际 JS 代码；普通 JS、已有 await 与同步工具原样保留。
    final code = adaptLegacyHostExpression(rawCode);

    // 本次脚本可能写入全局作用域的名字：求值结束后按它清理（缓存复用的解释器
    // 必须回到干净的全局作用域，否则 `let` / `const` / `class` 重声明会直接
    // 抛 SyntaxError）。null 表示脚本解析不了，无法判断全局写入，求值后剔除
    // 缓存条目。
    var declaredNames = _scriptGlobalNames(code);
    // `java.evalJS` 内层脚本声明的全局名也计入清理集合；内层脚本无法解析时
    // 按「无法判断全局写入」处理，求值后剔除缓存条目。
    var declaredNamesUnknown = declaredNames == null;
    void recordEvalJsGlobals(String nestedCode) {
      if (declaredNamesUnknown) return;
      final nested = _scriptGlobalNames(nestedCode);
      if (nested == null) {
        declaredNamesUnknown = true;
        return;
      }
      final current = declaredNames;
      if (current == null) return;
      declaredNames = <String>{...current, ...nested};
    }
    final initialDeclaredNames = declaredNames;
    // 解释器复用：`JSInterpreter` 的固定开销（BytecodeVM + 内建 globals +
    // jsLib 预检/求值）按 (sourceKey, jsLib, enableToast, enableJsoup, cookie
    // 桥) 缓存；下面所有与本次内容、上下文、预算绑定的状态逐个重建。
    final cacheStore = _interpreterCache;
    final entry = await _preparedInterpreter(cacheStore, context, execution);
    final interpreter = entry.interpreter;
    final libraryDiagnostic = entry.libraryDiagnostic;
    if (libraryDiagnostic != null) {
      hostDiagnostics.add(libraryDiagnostic);
    }
    // 本次求值的实际初始文档内容：与全局 `result` 同源，也作为本地文档桥
    // 隔离实例的初始内容。
    final contentText = _contentText(content);
    interpreter.setGlobal('result', contentText);
    interpreter.setGlobal('baseUrl', context.baseUrl);
    interpreter.setGlobal('sourceKey', context.sourceKey ?? '');
    // Legado 搜索 / 发现脚本全局 `key`（搜索关键词）与 `page`（页码）：真实值
    // 取自 [RuleContext.variables] 的同名键，缺省注入空串与 "1"。每次求值都显式
    // 设置：缓存命中的解释器不会沿用上一次求值的值（脚本写过的 `key` / `page`
    // 也在这里被重新覆盖），脚本引用不再抛 ReferenceError。
    interpreter.setGlobal('key', _jsVariableText(context.variables['key']));
    interpreter.setGlobal(
      'page',
      _jsVariableText(context.variables['page'], fallback: '1'),
    );
    // Legado 正文 / 目录隐式全局：`title`（当前标题）、`src`（当前规则上一步
    // 结果）、`nextChapterUrl`（正文下一页地址）与 `chapters`（目录章节只读
    // 投影）。每次求值都显式覆盖：缓存命中的解释器不会沿用上一次的值，上下文
    // 缺失时分别注入空串 / 空数组，脚本引用这些全局不再抛 ReferenceError。
    interpreter.setGlobal('title', context.title ?? '');
    interpreter.setGlobal('src', context.src ?? '');
    interpreter.setGlobal('nextChapterUrl', context.nextChapterUrl ?? '');
    interpreter.setGlobal('chapters', _buildJsChaptersGlobal(context));
    // Readori 隐式全局变量（`input` / `url` / `sourceUrl` / `variables` /
    // `headers` / `cookieHeader` / `cookieString` / `bookName` / `bookAuthor` /
    // `chapterUrl` / `chapterTitle` / `previousResult`）：每次求值显式覆盖，
    // 上下文取不到的字段注入空串 / 空对象（缓存命中的解释器不沿用上一次的
    // 值），脚本引用这些全局不再抛 ReferenceError。Cookie 文本来自本项目
    // Cookie 存储或规则上下文请求头（见 [_implicitCookieText]），不伪造。
    final implicitGlobals = buildReadoriImplicitGlobals(
      context: context,
      cookieText: _implicitCookieText(context, cookieStore),
    );
    for (final entry in implicitGlobals.entries) {
      interpreter.setGlobal(entry.key, entry.value);
    }
    // 朗读全局 `speakText` / `speakVoice` / `speakSpeed`：当前未接入 TTS 宿主，
    // 每次求值重新注入默认值（空串 / 空串 / 1）；脚本写值只作用于本次求值的
    // JS 全局，不产生朗读、不跨求值保留。
    for (final entry in buildJsSpeakGlobals().entries) {
      interpreter.setGlobal(entry.key, entry.value);
    }
    // Legado 分析上下文全局：`rssArticle` / `fromBookInfo`（别名
    // `isFromBookInfo`）/ `paraIndex` / `paraData`。每次求值显式覆盖，缺省
    // 分别为 false / false / 0 / 空串，脚本引用不再抛 ReferenceError。
    interpreter.setGlobal('rssArticle', context.rssArticle);
    interpreter.setGlobal('fromBookInfo', context.fromBookInfo);
    interpreter.setGlobal('isFromBookInfo', context.fromBookInfo);
    interpreter.setGlobal('paraIndex', context.paraIndex);
    interpreter.setGlobal('paraData', context.paraData ?? '');
    // `book` / `chapter` 显式设置或清除：缓存命中的解释器可能带着上一次求值
    // 的值，不能沿用「非空才设置」，否则缺省上下文的求值会读到旧书 / 旧章节。
    // `book` 由求值器按当前上下文重建（含 getVariable / putVariable 等函数
    // 成员）：worker 路径下 `RuleContext.book` 经 isolate 归一化后函数成员
    // 只剩文本，不重建则 `book.getVariable()` 不可调用。上下文缺书时走
    // 清除路径（旧缓存解释器不沿用上一次的书）。
    final bookGlobal = _bookGlobalFor(context, onHostError);
    if (bookGlobal == null) {
      _setOptionalGlobal(interpreter, 'book', context.book);
    } else {
      interpreter.setGlobal('book', bookGlobal);
    }
    _setOptionalGlobal(interpreter, 'chapter', context.chapter);
    // Cookie 桥：`cookie.*` 与 `java.getCookieHeader` / `java.setCookie` 共用
    // 同一实现（同一同源校验与脱敏诊断）；只在注入 [cookieStore] 时提供。
    final store = cookieStore;
    final cookieBridge = store == null
        ? null
        : _cookieBridge(store, context.baseUrl, context.sourceUrl, onHostError);
    // 本地文档桥：每次求值新建隔离实例（内容与调用计数按求值隔离），
    // 拒绝复用同一 [onHostError] 收集脱敏诊断；实例同时供全局 `$` 复用。
    final documentBridge = buildJsDocumentBridge(
      content: contentText,
      baseUrl: context.baseUrl,
      onError: onHostError,
    );
    final javaBridge = <String, dynamic>{
      'log': _logBridge(logs),
      // `getWebViewUA` 复用书源请求头里的 UA（缺失回落内置默认 UA）。
      ...buildJsSyncJavaBridge(
        onError: onHostError,
        userAgentHeaders: context.sourceHeaders,
      ),
      // 加解密对象桥：`createSymmetricCrypto`（本地 AES）/ `createAsymmetricCrypto`
      // / `createSign`（后两者固定 `E_CAPABILITY_UNSUPPORTED`）。
      ...buildJsCryptoBridge(onError: onHostError),
      ...documentBridge,
    };
    if (cookieBridge != null) {
      // Legado `java.getCookieHeader(url)` / `java.setCookie(url, cookie)`：
      // 与 `cookie.getCookie` / `cookie.setCookie` 共用同一实现。
      javaBridge['getCookieHeader'] = cookieBridge['getCookie'];
      javaBridge['setCookie'] = cookieBridge['setCookie'];
    }
    // 变量视图：每次求值只 bind 一次；未注入 [ruleVariables] 时使用单次
    // 临时表（读写只在本次求值内可见，不跨求值保留）。
    final ruleVars = ruleVariables;
    final ruleVariableView = ruleVars == null
        ? JsRuleVariables().bind(null)
        : ruleVars.bind(context.sourceKey);
    // 异步宿主：每次求值新建一个，绑定 `ajax` / `connect` 为返回 Promise 的
    // 原生函数。HTTP 桥只在有安全上下文时构造（见 [_httpBridgeFor]），
    // 构造失败时不注入这两个成员，避免放开无校验的网络访问。
    final asyncHost = JsAsyncHost(
      interpreter: interpreter,
      onErrorWithReason: onHostError,
      execution: execution,
    );
    final httpBridge = _httpBridgeFor(context, execution);
    JSNativeFunction? networkGet;
    if (httpBridge != null) {
      javaBridge.addAll(
        asyncHost.bindAll(<String, JsAsyncHandler>{
          'ajax': httpBridge.bridgeFor('ajax'),
          'connect': httpBridge.bridgeFor('connect'),
          // `post` / `head` 返回只读响应对象（body()/header(name)/code()）；
          // 响应头剔除与不可公开响应的诊断以 (错误码, 固定成员名) 上报。
          'post': httpBridge.bridgeFor('post', onDenied: onHostError),
          'head': httpBridge.bridgeFor('head', onDenied: onHostError),
          // `ajaxAll` / `ajaxTestAll`：批量正文数组 / 批量测速（毫秒）数组，
          // 单项失败按空串 / -1 占位并以 (错误码, 固定成员名) 上报诊断。
          'ajaxAll': httpBridge.bridgeFor('ajaxAll', onDenied: onHostError),
          'ajaxTestAll': httpBridge.bridgeFor(
            'ajaxTestAll',
            onDenied: onHostError,
          ),
        }),
      );
      // 网络 `get` 只绑定一次为受限 [JSNativeFunction]，由变量桥按形态派发；
      // 每次调用只执行一次处理函数，响应对象与诊断语义保持既有实现。
      networkGet = asyncHost.bind(
        'get',
        httpBridge.bridgeFor('get', onDenied: onHostError),
      );
      // `java.getStrResponse()`：同步返回本次求值最近一次成功响应的脱敏
      // 响应对象（与 `java.connect` 同结构）；尚未成功请求时返回 null。
      javaBridge['getStrResponse'] = _strResponseBridge(httpBridge);
    }
    // 规则临时变量桥：`put` 同步写入；`get` 单参普通键只读本次变量视图
    // （未命中绝不发请求），明确 URL / 显式路径 / 多参形态才委托网络 get。
    javaBridge['get'] = _ruleGetBridge(
      view: ruleVariableView,
      networkGet: networkGet,
      onHostError: onHostError,
    );
    javaBridge['put'] = _rulePutBridge(ruleVariableView, logs);
    // 键控并发与计时桥：`lock` / `singleFlight` / `tick`，受同一执行预算
    // 约束；关闭时不再结算挂起 Promise。
    final concurrencyBridge = JsConcurrencyBridge(
      interpreter: interpreter,
      execution: execution,
      onError: onHostError,
    );
    javaBridge.addAll(concurrencyBridge.bridgeFor());
    // 文件缓存桥：`java.cacheFile` / `java.cacheContent`。未注入磁盘缓存时
    // 成员仍存在，但固定按 `E_CAPABILITY_UNSUPPORTED` 拒绝；`cacheFile`
    // 经异步宿主返回 Promise（受限 HTTP GET + 本地缓存文件），`cacheContent`
    // 同步写盘。两者共用同一缓存目录与 URL 哈希文件名。
    final cacheFileBridge = JsJavaCacheBridge(
      execution: execution,
      onError: onHostError,
      diskCache: diskCache,
      httpBridge: httpBridge,
    );
    javaBridge['cacheFile'] = asyncHost.bind(
      'cacheFile',
      cacheFileBridge.cacheFile,
    );
    javaBridge['cacheContent'] = cacheFileBridge.cacheContent;
    // 远程脚本导入：`java.importScript(url)`。复用受限 HTTP 桥与 jsLib
    // 静态预检；执行过远程脚本的求值结束后剔除解释器缓存条目，避免远程
    // 脚本声明的全局名污染后续求值。
    var importedScripts = false;
    final importScriptBridge = JsImportScriptBridge(
      execution: execution,
      onError: onHostError,
      onImported: () => importedScripts = true,
      httpBridge: httpBridge,
    );
    javaBridge['importScript'] = asyncHost.bind(
      'importScript',
      importScriptBridge.handle,
    );
    // 宿主刷新回调桥：`refreshBookInfo` / `refreshToc` / `refreshContent` /
    // `refreshBookUrl`。未注入 [refreshHost] 时固定按
    // `E_CAPABILITY_UNSUPPORTED` 拒绝，不触碰任何存储。
    javaBridge.addAll(
      buildJsRefreshBridge(
        execution: execution,
        onError: onHostError,
        host: refreshHost,
      ),
    );
    // Legado `java.setLocal(key, value)`：与 `java.put` 共用同一变量视图与
    // 字符串化口径（失败降级为日志，不上报宿主诊断）。
    javaBridge['setLocal'] = _ruleSetLocalBridge(ruleVariableView, logs);
    // 规则内可修改的基准 / 重定向地址：`java.setBaseUrl(url)` 同步更新本次
    // 求值的 `baseUrl` 全局；`java.setRedirectUrl(url)` 只影响相对地址解析
    // 基准；`java.initUrl()` 返回当前基准地址。可信来源取 `sourceUrl`，缺失
    // 时回退初始 `baseUrl`；跨源 / userinfo / 控制字符一律脱敏拒绝。
    var currentBaseUrl = context.baseUrl;
    String? currentRedirectUrl;
    final trustedAnalysisOrigin = _parseCookieOrigin(
      (context.sourceUrl ?? '').trim().isEmpty
          ? context.baseUrl
          : context.sourceUrl!,
    );
    String? validateAnalysisUrl(dynamic raw, String member) {
      if (raw is! String) {
        onHostError(RuleDiagnosticCode.jsException, member);
        return null;
      }
      final text = raw.trim();
      if (text.isEmpty ||
          text.length > 8192 ||
          _hasControlCharacters(text) ||
          _authorityHasAtSign(text)) {
        onHostError(RuleDiagnosticCode.jsException, member);
        return null;
      }
      final parsed = Uri.tryParse(text);
      if (parsed == null) {
        onHostError(RuleDiagnosticCode.jsException, member);
        return null;
      }
      // 相对地址按当前重定向地址（未设置时按当前 baseUrl）解析。
      final baseUri = Uri.tryParse(currentRedirectUrl ?? currentBaseUrl);
      final resolved = baseUri == null ? parsed : baseUri.resolveUri(parsed);
      final origin = _parseCookieOrigin(resolved.toString());
      if (origin == null ||
          trustedAnalysisOrigin == null ||
          origin.scheme != trustedAnalysisOrigin.scheme ||
          origin.host != trustedAnalysisOrigin.host ||
          origin.port != trustedAnalysisOrigin.port) {
        onHostError(RuleDiagnosticCode.permissionDenied, member);
        return null;
      }
      return resolved.toString();
    }

    dynamic setBaseUrl([dynamic raw]) {
      final value = validateAnalysisUrl(raw, 'setBaseUrl');
      if (value == null) return null;
      currentBaseUrl = value;
      interpreter.setGlobal('baseUrl', value);
      return null;
    }

    dynamic setRedirectUrl([dynamic raw]) {
      final value = validateAnalysisUrl(raw, 'setRedirectUrl');
      if (value == null) return null;
      currentRedirectUrl = value;
      return null;
    }

    dynamic initUrl([dynamic unused]) => currentBaseUrl;
    javaBridge['setBaseUrl'] = setBaseUrl;
    javaBridge['setRedirectUrl'] = setRedirectUrl;
    javaBridge['initUrl'] = initUrl;
    // `java.reGetBook()` / `java.refreshTocUrl()`：宿主刷新回调桥，未注入
    // 回调时固定按能力不支持上报。
    javaBridge['reGetBook'] = _refreshCallbackBridge(
      onReGetBook,
      'reGetBook',
      onHostError,
    );
    javaBridge['refreshTocUrl'] = _refreshCallbackBridge(
      onRefreshTocUrl,
      'refreshTocUrl',
      onHostError,
    );
    // `java.evalJS(jsStr, result?)`：在当前解释器内递归求值（深度预算）。
    var evalJsDepth = 0;
    dynamic evalJs([dynamic jsStr = _unset, dynamic resultArg = _unset]) {
      if (evalJsDepth >= maxEvalJsDepth) {
        onHostError(RuleDiagnosticCode.resourceLimit, 'evalJS');
        return null;
      }
      if (jsStr is! String) {
        onHostError(RuleDiagnosticCode.jsException, 'evalJS');
        return null;
      }
      if (jsStr.length > maxScriptLength) {
        onHostError(RuleDiagnosticCode.resourceLimit, 'evalJS');
        return null;
      }
      execution.checkActive();
      String? overrideResult;
      if (!identical(resultArg, _unset) && resultArg != null) {
        try {
          overrideResult = _jsStringOf(resultArg);
        } catch (_) {
          onHostError(RuleDiagnosticCode.jsException, 'evalJS');
          return null;
        }
        if (overrideResult.length > maxOutputLength) {
          onHostError(RuleDiagnosticCode.resourceLimit, 'evalJS');
          return null;
        }
      }
      // 内层脚本声明的全局名先计入清理集合（求值中途抛错也可能已声明）。
      recordEvalJsGlobals(jsStr);
      final previousResult = interpreter.getGlobal('result');
      evalJsDepth++;
      try {
        if (overrideResult != null) {
          interpreter.setGlobal('result', overrideResult);
        }
        return interpreter.eval(jsStr);
      } catch (_) {
        onHostError(RuleDiagnosticCode.jsException, 'evalJS');
        return null;
      } finally {
        evalJsDepth--;
        if (overrideResult != null) {
          interpreter.setGlobal('result', previousResult);
        }
      }
    }

    javaBridge['evalJS'] = evalJs;
    // 受限 WebView 桥：只在显式注入适配器且书源基址可校验时开放。每次调用只
    // 渲染一次，失败按稳定错误码脱敏拒绝，不联网、不重放脚本。
    final webViewBridge = _webViewBridgeFor(context, onHostError);
    if (webViewBridge != null) {
      javaBridge[JsWebViewBridge.memberName] = asyncHost.bind(
        JsWebViewBridge.memberName,
        webViewBridge.handle,
        timeout: webViewBridge.hostTimeout,
      );
      // `java.webViewGetSource` / `java.webViewGetOverrideUrl`：与 `webView`
      // 共用同一桥实例与渲染预算，联网加载需适配器实现
      // [SourceWebViewUrlLoader]，否则调用时以 `E_CAPABILITY_UNSUPPORTED` 拒绝。
      javaBridge[JsWebViewBridge.getSourceMemberName] = asyncHost.bind(
        JsWebViewBridge.getSourceMemberName,
        webViewBridge.handleGetSource,
        timeout: webViewBridge.hostTimeout,
      );
      javaBridge[JsWebViewBridge.getOverrideUrlMemberName] = asyncHost.bind(
        JsWebViewBridge.getOverrideUrlMemberName,
        webViewBridge.handleGetOverrideUrl,
        timeout: webViewBridge.hostTimeout,
      );
    }
    // 浏览器人机验证桥：`java.startBrowserAwait(url, title)`。与 WebView 桥
    // 使用相同的书源来源解析与同源上下文；只要来源可校验就绑定（即使未注入
    // [webView] 或适配器不支持浏览器验证），让脚本得到固定的
    // `E_CAPABILITY_UNSUPPORTED` 而不是成员缺失异常。验证成功后 Cookie 由
    // 桥写入共享 [cookieStore]，不回传给脚本。
    final browserAwaitBridge = _browserAwaitBridgeFor(context, onHostError);
    if (browserAwaitBridge != null) {
      javaBridge[JsBrowserAwaitBridge.memberName] = asyncHost.bind(
        JsBrowserAwaitBridge.memberName,
        browserAwaitBridge.handle,
        timeout: browserAwaitBridge.hostTimeout,
      );
      // `java.startBrowser(url, title?)`：复用同一宿主打开浏览器窗口但不
      // 等待用户操作，立即返回 null。
      javaBridge[JsBrowserAwaitBridge.startBrowserMemberName] = asyncHost.bind(
        JsBrowserAwaitBridge.startBrowserMemberName,
        browserAwaitBridge.handleStartBrowser,
        timeout: browserAwaitBridge.hostTimeout,
      );
    }
    // 浏览器界面类桥：`java.showBrowser` / `java.openUrl` /
    // `java.openVideoPlayer`。来源可校验就绑定，未注入宿主时调用以
    // `E_CAPABILITY_UNSUPPORTED` 明确拒绝。
    final browserUiBridge = _browserUiBridgeFor(context, onHostError);
    if (browserUiBridge != null) {
      javaBridge[JsBrowserUiBridge.showBrowserMemberName] = asyncHost.bind(
        JsBrowserUiBridge.showBrowserMemberName,
        browserUiBridge.handleShowBrowser,
      );
      javaBridge[JsBrowserUiBridge.openUrlMemberName] = asyncHost.bind(
        JsBrowserUiBridge.openUrlMemberName,
        browserUiBridge.handleOpenUrl,
      );
      javaBridge[JsBrowserUiBridge.openVideoPlayerMemberName] = asyncHost.bind(
        JsBrowserUiBridge.openVideoPlayerMemberName,
        browserUiBridge.handleOpenVideoPlayer,
      );
    }
    // 表单本地会话的受限 toast 桥：只在显式注入 [sourceFormToast] 时追加
    // `java.toast(message)`，默认规则执行不注入。消息长度/条数/去重由
    // [buildJsSourceFormToastBridge] 与会话层共同约束；不写入日志或诊断，
    // 也不附带来源、URL、凭据或系统提示。
    final formToast = sourceFormToast;
    if (formToast != null) {
      javaBridge.addAll(buildJsSourceFormToastBridge(onToast: formToast));
    }
    // 通用 toast 桥：仅在显式提供回调（或显式开启 no-op）时追加，
    // 默认注入表不变；`longToast` 以 `long: true` 标记长提示。
    final toast = onToast;
    if (toast != null || enableToast) {
      javaBridge.addAll(buildJsToastBridge(onToast: toast));
    }
    // 书源只读快照：`source` 全局与 `java.getSource()` / `java.getTag()` 共用
    // 同一份 [buildJsSourceBridge] 快照口径（`getSource()` 返回该快照对象，
    // `getTag()` 复用 `source.getTag()` 同一实现），均不发起任何 IO。
    final sourceBridge = buildJsSourceBridge(
      bookSourceUrl: context.sourceUrl ?? context.sourceKey ?? '',
      variable: context.sourceVariable,
      loginUrl: context.sourceLoginUrl,
      baseUrl: context.baseUrl,
      sourceKey: context.sourceKey,
      enabledCookieJar: context.sourceEnabledCookieJar,
      headers: context.sourceHeaders,
      sourceName: context.sourceName,
      loginHeader: context.sourceLoginHeader,
      loginInfo: context.sourceLoginInfo,
      variableStore: variableStore,
      loginStore: loginStore,
      // `source.refreshJSLib()`：剔除当前解释器缓存条目，下次求值重新
      // 预检 / 拉取书源 jsLib（本次求值已装入的库函数仍留在全局作用域）。
      onRefreshJsLib: () {
        entry.libraryLoaded = false;
        entry.libraryCode = null;
        entry.libraryDiagnostic = null;
        entry.libraryNames = const <String>{};
        cacheStore.discard(entry);
      },
      onHostError: onHostError,
    );
    // `java.getSource()`：返回书源只读快照对象（与 `source` 全局同一口径、
    // 同一份状态；脚本改返回对象只影响本次求值的 JS 副本，不回写宿主）；
    // `java.getTag()`：复用 `source.getTag()`（书源名称，未配置时为空串）。
    javaBridge['getSource'] = () => sourceBridge;
    javaBridge['getTag'] = sourceBridge['getTag'];
    // 本地文件 / 解压受限桥（`java.getFile` / `readTxtFile` / `readFile` /
    // `deleteFile` / `downloadFile` 与 `java.unzipFile` / `getTxtInFolder` /
    // `getZip*Content` 等）：默认关闭态（成员存在，调用按
    // `E_CAPABILITY_UNSUPPORTED` 拒绝）；只有显式注入 [jsLocalDirectories]
    // 白名单根目录时才开放，路径越界 / 符号链接逃逸 / 大小超限一律原子拒绝。
    // `downloadFile(url, path)` 为异步成员：经异步宿主返回 Promise，复用本次
    // 求值的受限 HTTP 桥拉取并写入白名单内路径；未注入 HTTP 桥（无安全上下文）
    // 时同样按 `E_CAPABILITY_UNSUPPORTED` 拒绝。
    final fileBridge = JsFileBridge(
      allowedDirectories: jsLocalDirectories,
      httpBridge: httpBridge,
      execution: execution,
    );
    javaBridge.addAll(fileBridge.buildMembers(onError: onHostError));
    javaBridge['downloadFile'] = asyncHost.bind(
      'downloadFile',
      (args) => fileBridge.downloadFile(args, onError: onHostError),
    );
    javaBridge.addAll(
      JsArchiveBridge(
        allowedDirectories: jsLocalDirectories,
      ).buildMembers(onError: onHostError),
    );
    // 字体桥（`queryTTF` / `queryBase64TTF` / `replaceFont`）：默认关闭态；
    // 仅在显式注入 [fontLayer] 时开放，诊断不回显 URL 与字体名。
    javaBridge.addAll(
      JsFontBridge(layer: fontLayer).buildMembers(onError: onHostError),
    );
    // 只读配置桥（`getReadBookConfig(Map)` / `getThemeConfig(Map)` /
    // `getThemeMode`）：数据只来自调用方投影（[readBookConfig] /
    // [themeConfig] / [themeMode]），每次调用返回深拷贝快照，不回写宿主。
    javaBridge.addAll(
      JsReadConfigBridge(
        readBookConfig: readBookConfig,
        themeConfig: themeConfig,
        themeMode: themeMode,
      ).buildMembers(onError: onHostError),
    );
    // `java` 宿主扩展成员（P2）：`getUserAgent()` / `deviceID()` /
    // `copyText(text)` / `startBrowserDp(url[, title])`。UA 取书源公开请求头
    // （缺失回落默认 UA 常量），设备标识由调用方注入（未注入为空串，不伪造）；
    // `copyText` 与 `startBrowserDp` 默认关闭（未注入回调时按
    // `E_CAPABILITY_UNSUPPORTED` 拒绝，不降级为无校验实现）。
    javaBridge.addAll(
      JsHostExtBridge(
        headers: context.sourceHeaders,
        deviceId: deviceId,
        onCopyText: onCopyText,
        onStartBrowserDp: onStartBrowserDp,
      ).buildMembers(onError: onHostError),
    );
    interpreter.setGlobal('java', javaBridge);
    // 全局 `$`：legado-ios 风格的规则简写，等价于 `java.getString(rule[, mContent]
    // [, isUrl])` / `java.getString(rule, unescape)`——复用同一文档桥实例、同一
    // 调用计数上限与同一诊断口径（成员名仍为 `getString`）；元素集合请用
    // `java.getElements` / `java.getElement`。
    interpreter.setGlobal(r'$', documentBridge['getString']);
    // Jsoup 桥：仅在显式开启 [enableJsoup] 时注入 `org` 全局对象，默认注入
    // 表不变；只做本地解析与 CSS 选择，不联网、不执行脚本。
    if (enableJsoup) {
      interpreter.setGlobal('org', buildJsJsoupBridge());
    }
    interpreter.setGlobal(
      'Packages',
      createPackagesSleepBridge(host: asyncHost, execution: execution),
    );
    final cacheBridge = (jsHostCache ?? _defaultHostCache).bridgeFor(
      context.sourceKey,
      onError: onHostError,
    );
    // 磁盘缓存桥只叠加 `get` / `put` / `delete`；原有内存方法表保持不变，
    // 且两者都只按内部 `sourceKey` 分区，不使用 URL 回退。
    final disk = diskCache;
    if (disk != null) {
      cacheBridge.addAll(
        disk.bridgeFor(context.sourceKey, onError: onHostError),
      );
    }
    interpreter.setGlobal('cache', cacheBridge);
    interpreter.setGlobal('source', sourceBridge);
    // Legado 书详页全局 `infoMap` 与临时对象全局 `$$$`：每次求值各注入一个
    // 全新的可读写 JS 对象（`Map` 经 js_interpreter 转成独立 JS 对象，写入
    // 不回写宿主、也不跨求值残留），避免真实书源脚本因全局缺失抛
    // ReferenceError。`infoMap.save()` 是 no-op：不写任何持久存储。
    interpreter.setGlobal('infoMap', _buildJsInfoMapGlobal());
    interpreter.setGlobal(r'$$$', <String, dynamic>{});
    // Legado 环境对象全局 `Env`：每次求值一个新的可读写 JS 对象，只读字段
    // 来自当前书源上下文（见 [_buildJsEnvGlobal]），避免脚本引用 `Env` 时抛
    // ReferenceError；属性写入不回写宿主、不跨求值残留。
    interpreter.setGlobal('Env', _buildJsEnvGlobal(context));
    if (cookieBridge != null) {
      interpreter.setGlobal('cookie', cookieBridge);
      // Legado 顶层全局函数 `getCookie(url[, key])`：单参同
      // `cookie.getCookie(url)`，带非空 key 时同 `cookie.getKey(url, key)`。
      // 魔丸小说 jsLib 的 `Api()` 写 `this.getCookie(...)`，在顶层 / 普通函数
      // 调用时 `this` 是 globalThis，全局缺少 getCookie 会抛 E_JS_EXCEPTION；
      // 与 `cookie` 对象一样只在注入 CookieStore 时提供。
      interpreter.setGlobal(
        'getCookie',
        _globalGetCookieBridge(
          cookieBridge['getCookie'],
          cookieBridge['getKey'],
        ),
      );
    }
    // 书源内联 JS 库 `jsLib`：预检与库源码求值都在 [_preparedInterpreter]
    // 里按缓存条目做一次；命中缓存时库函数已在解释器全局作用域里，诊断也在
    // 上面按条目重新追加到本次诊断列表。

    dynamic value;
    Object? scriptError;
    // 实际交给解释器的源码：库源码、规则脚本，或顶层 return 重试时的
    // `(async function(){...})()` 包裹代码；用于按报错位置回溯未知 java 成员。
    var executedCode = code;
    void cleanup() {
      httpBridge?.close();
      webViewBridge?.close();
      browserAwaitBridge?.close();
      concurrencyBridge.close();
      cacheFileBridge.close();
      browserUiBridge?.close();
      asyncHost.close();
    }

    _executionState.cleanups.add(cleanup);
    // 停止时只关闭桥，不通过拒绝 Promise 后排空微任务来恢复脚本。
    unawaited(execution.stopped.then((_) => cleanup()));
    // 求值前已存在的全局名：本次脚本声明的名字若与它重名（宿主注入、内建
    // 对象、库函数），求值后不删除，避免把宿主桥或内建对象删掉。
    final preexistingGlobals = initialDeclaredNames == null
        ? const <String>{}
        : <String>{
            for (final name in initialDeclaredNames)
              if (interpreter.hasGlobal(name)) name,
          };
    try {
      try {
        // 库源码只在条目首次使用时求值一次：单独求值即把函数装入全局作用域
        // （库函数声明随顶层脚本执行进入全局绑定）。不把库原文并入规则脚本，
        // 避免改变规则脚本的报错行号与单条脚本长度口径。
        final libraryCode = entry.libraryLoaded ? null : entry.libraryCode;
        if (libraryCode != null) {
          executedCode = libraryCode;
          await execution.guard(() => interpreter.evalAsyncToDart(libraryCode));
          entry.libraryLoaded = true;
        }
        executedCode = code;
        value = await execution.guard(() => interpreter.evalAsyncToDart(code));
      } on JSSyntaxError catch (error) {
        if (!asTemplate && _isTopLevelReturn(error)) {
          // Legado 的 Rhino 脚本允许顶层 `return`；js_interpreter 只允许
          // 函数内 return，这里包一层 `async` 函数重试：函数体内的 `await`
          // （含显式 `await` 与注入的旧式宿主写法 `await`）与顶层 `return`
          // 同时合法；IIFE 返回的 Promise 由 evalAsyncToDart 等待解析，
          // 不把未完成的 Promise 当作求值结果。重试只在顶层 return 解析
          // 错误时发生，运行时异常不重放脚本。
          try {
            executedCode = '(async function(){\n$code\n})()';
            value = await execution.guard(
              () => interpreter.evalAsyncToDart(executedCode),
            );
          } catch (retryError) {
            scriptError = retryError;
          }
        } else {
          scriptError = error;
        }
      } catch (error) {
        scriptError = error;
      }
    } finally {
      // 单次执行不重放：求值结束（含异常）后关闭 HTTP 桥（拒绝尚未开始的
      // 请求）、WebView 桥（只结束本次求值的桥，不关闭共享适配器）与异步
      // 宿主（丢弃残留等待与迟到结果，不通过排空微任务恢复脚本）。
      cleanup();
      _executionState.cleanups.remove(cleanup);
    }

    // 解释器复用的收尾：求值成功时把本次脚本声明的全局名清掉（恢复「每次
    // 求值都看到干净全局作用域」的语义）；求值被停止（超时 / 取消）或脚本
    // 失败时直接剔除条目——半途停止的求值可能留下悬挂帧与残留 Promise，
    // 绝不复用被污染的解释器。脚本声明了与库函数同名的全局时同样剔除，因为
    // 库函数已被遮蔽且无法就地恢复。
    final currentDeclaredNames = declaredNames;
    final shadowedLibrary =
        currentDeclaredNames != null &&
        currentDeclaredNames.any(entry.libraryNames.contains);
    if (scriptError != null ||
        currentDeclaredNames == null ||
        declaredNamesUnknown ||
        shadowedLibrary ||
        importedScripts) {
      cacheStore.discard(entry);
    } else {
      final removable = <String>[
        for (final name in currentDeclaredNames)
          if (!preexistingGlobals.contains(name) &&
              !_hostGlobalNames.contains(name) &&
              !entry.libraryNames.contains(name))
            name,
      ];
      if (_clearScriptGlobals(interpreter, removable)) {
        cacheStore.release(entry);
      } else {
        cacheStore.discard(entry);
      }
    }

    // 写回后的异步边界：等待书源变量持久化落盘，并对已打开的磁盘缓存等待
    // 写盘队列清空（未打开时不 flush，避免写盘覆盖尚未加载的磁盘分区）。
    // 持久化失败不改变本次求值结果与既有错误处理：变量存储的落盘错误由
    // store 自身的 onPersistError 上报，磁盘缓存内部已转为脱敏诊断。
    final sourceVariables = variableStore;
    if (sourceVariables != null) {
      try {
        await execution.guard(sourceVariables.flush);
      } catch (_) {
        // 落盘错误已由 store 上报，保留其可重试的脏快照。
      }
    }
    final sourceLogins = loginStore;
    if (sourceLogins != null) {
      try {
        await execution.guard(sourceLogins.flush);
      } catch (_) {
        // 落盘错误已由 store 上报，保留其可重试的脏快照。
      }
    }
    final bookVariables = bookVariableStore;
    if (bookVariables != null) {
      try {
        await execution.guard(bookVariables.flush);
      } catch (_) {
        // 落盘错误已由 store 上报，保留其可重试的脏快照。
      }
    }
    if (disk != null && disk.isOpened) {
      try {
        await execution.guard(disk.flush);
      } catch (_) {
        // JsDiskCache 内部队列已捕获磁盘错误并转为脱敏诊断。
      }
    }

    if (scriptError != null) {
      final metadata = _safeErrorMetadata(scriptError);
      final hostList = hostDiagnosticList();
      final stoppedCode = _diagnosticCodeForStopped(scriptError);
      if (scriptError is JsExecutionStopped) {
        return _failure(
          logs,
          stopwatch,
          hostList,
          errorType: metadata.errorType,
          scriptLine: metadata.scriptLine,
          scriptCol: metadata.scriptCol,
          diagnosticCode: stoppedCode,
        );
      }
      // 本次求值已有宿主诊断时，按宿主诊断归类并原样保留，不让
      // E_JS_EXCEPTION 覆盖宿主码（如 E_CAPABILITY_UNSUPPORTED /
      // E_RESOURCE_LIMIT）。宿主诊断列表已按发生顺序排列在前。
      final hostCode = _primaryHostDiagnosticCode(hostList);
      if (hostCode != null) {
        return _failure(
          logs,
          stopwatch,
          hostList,
          errorType: metadata.errorType,
          scriptLine: metadata.scriptLine,
          scriptCol: metadata.scriptCol,
          diagnosticCode: hostCode,
        );
      }
      // 无宿主诊断且错误来自未知 `java.<成员>()` 调用：归类为能力不支持并
      // 带成员名（仅 ASCII 标识符，不回显异常原文）。
      final unknownMember = _unknownJavaMember(scriptError, executedCode);
      if (unknownMember != null) {
        return _failure(
          logs,
          stopwatch,
          hostList,
          errorType: metadata.errorType,
          scriptLine: metadata.scriptLine,
          scriptCol: metadata.scriptCol,
          diagnosticCode: RuleDiagnosticCode.capabilityUnsupported,
          message: '[js] 宿主成员 java.$unknownMember 不存在或未注入，能力不支持',
          member: unknownMember,
        );
      }
      return _failure(
        logs,
        stopwatch,
        hostList,
        errorType: metadata.errorType,
        scriptLine: metadata.scriptLine,
        scriptCol: metadata.scriptCol,
        diagnosticCode: stoppedCode,
      );
    }

    final values = _toValues(value);
    final totalLength = values.fold<int>(0, (sum, v) => sum + v.length);
    if (totalLength > maxOutputLength) {
      return JsEvaluationResult(
        logs: logs,
        diagnostics: <JsDiagnostic>[
          ...hostDiagnosticList(),
          JsDiagnostic(
            code: RuleDiagnosticCode.resourceLimit,
            message: '[js] 求值结果超出长度上限（$maxOutputLength）',
            capability: 'js',
            elapsedMs: stopwatch.elapsedMilliseconds,
          ),
        ],
      );
    }
    return JsEvaluationResult(
      values: values,
      logs: logs,
      diagnostics: hostDiagnosticList(),
    );
  }

  static bool _isTopLevelReturn(JSSyntaxError error) =>
      error.toString().contains('Return statement outside function');

  /// 预检书源内联 JS 库 `jsLib`，返回可装入全局作用域的库源码。
  ///
  /// 未配置或纯空白时返回 `(code: null, diagnostic: null)`：不注入、不产生
  /// 诊断，未配置 `jsLib` 的书源行为不变。配置了库时必须通过
  /// [JsLibraryScope.wrap] 的 AST 预检（内联、有名同步函数声明与受限字符串
  /// 常量绑定、长度与个数上限），且不得声明宿主对象/危险属性/内建对象名
  /// （[JsLibraryScope.hasReservedIdentifiers]）。不通过时不注入，返回固定
  /// 脱敏文案的诊断（不回显库源码），由调用方追加到本次求值诊断；规则脚本
  /// 本身仍继续求值，不因库不合法而丢失原有脚本能力。
  /// 外部脚本 URL（[JsLibraryScope.isExternalScriptUrl]）透出「外部 jsLib
  /// URL 不支持」专用文案（不回显 URL 原文），其余预检失败保持通用文案。
  /// JSON 映射中全为 http(s) URL 的形态不进入本方法（保留名判定与预检在
  /// [_loadExternalJsLibrary] 拉取内联后执行），非 http(s) 形态仍在此拒绝。
  static ({String? code, JsDiagnostic? diagnostic}) _prepareJsLibrary(
    String? raw,
  ) {
    if (raw == null) return (code: null, diagnostic: null);
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return (code: null, diagnostic: null);
    final wrapped = JsLibraryScope.wrap(trimmed);
    if (!wrapped.ok) {
      return (
        code: null,
        diagnostic: JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          // 外部脚本 URL（scheme://、//host、data: 或 JSON 映射）不属于内联
          // 函数声明集合，透出专用原因（不回显 URL 原文）；其余预检失败保持
          // 通用文案。
          message: JsLibraryScope.isExternalScriptUrl(wrapped)
              ? '[js] 书源 jsLib ${wrapped.message}，未注入全局函数库'
              : '[js] 书源 jsLib 未通过静态预检，未注入全局函数库',
          capability: 'js',
        ),
      );
    }
    if (JsLibraryScope.hasReservedIdentifiers(wrapped)) {
      return (
        code: null,
        diagnostic: const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '[js] 书源 jsLib 声明了保留名，未注入全局函数库',
          capability: 'js',
        ),
      );
    }
    return (code: trimmed, diagnostic: null);
  }

  /// 宿主每次求值都会重新注入的全局名：脚本全局清理时跳过它们（下一次求值
  /// 本来就会重新 `setGlobal`，删掉只会破坏本次求值之后的其他桥）。
  static const Set<String> _hostGlobalNames = <String>{
    'result',
    'baseUrl',
    'sourceKey',
    'key',
    'page',
    'title',
    'src',
    'nextChapterUrl',
    'chapters',
    'rssArticle',
    'fromBookInfo',
    'isFromBookInfo',
    'paraIndex',
    'paraData',
    'Env',
    'book',
    'chapter',
    'java',
    'org',
    'Packages',
    'cache',
    'source',
    'cookie',
    'getCookie',
    'infoMap',
    r'$$$',
    r'$',
    'speakText',
    'speakVoice',
    'speakSpeed',
    'input',
    'url',
    'sourceUrl',
    'variables',
    'headers',
    'cookieHeader',
    'cookieString',
    'bookName',
    'bookAuthor',
    'chapterUrl',
    'chapterTitle',
    'previousResult',
  };

  /// 取本次求值可用的解释器条目（命中缓存复用 / 未命中新建），并登记到本次
  /// execution，由 [evaluateWithExecution] 兜底释放。
  ///
  /// 缓存键只由「决定解释器里注入什么」的条件组成（见
  /// [JsInterpreterCacheKey]）：`sourceKey` / `jsLib` / `enableToast` /
  /// `enableJsoup` / 是否注入 `cookie` 桥。命中时不再重复 jsLib 预检与库源码
  /// 求值（外部 jsLib URL 的拉取结果同样随条目复用，不重复拉取）；同键条目
  /// 正在被另一次求值占用时，本次回退新建临时解释器（不入缓存），绝不并发
  /// 共用同一个 VM。
  Future<JsInterpreterCacheEntry> _preparedInterpreter(
    JsInterpreterCache cacheStore,
    RuleContext context,
    JsExecutionContext execution,
  ) async {
    final jsLib = (context.jsLib ?? '').trim();
    final key = JsInterpreterCacheKey(
      sourceKey: context.sourceKey ?? '',
      jsLib: jsLib,
      enableToast: enableToast,
      enableJsoup: enableJsoup,
      hasCookieBridge: cookieStore != null,
    );
    // 外部 jsLib URL（JSON 映射）：先建条目，拉取到内联源码后再回填库字段。
    // 只拉取全为 http(s) URL 的形态；含非 http(s) 外部 URL（file:/data:/
    // 协议相对等）时不拉取，交给 [_prepareJsLibrary] 按既有规则拒绝。
    final external = JsLibraryScope.externalJsLibUrls(jsLib);
    final externalUrls = external != null && !external.unsupported
        ? external.urls
        : const <String>[];
    final lease = cacheStore.lease(
      key: key,
      build: (interpreter) {
        if (externalUrls.isNotEmpty) {
          // 拉取是异步的：先建条目，随后在 await 之后回填库源码 / 诊断。
          return JsInterpreterCacheEntry(
            key: key,
            interpreter: interpreter,
            libraryCode: null,
            libraryDiagnostic: null,
            libraryNames: const <String>{},
          );
        }
        // 书源内联 JS 库 `jsLib`：对齐 Legado 的「书源级 JS 库」语义，仅在
        // 书源配置了非空 jsLib 时注入，让 @js / <js> / {{}} 脚本可直接调用
        // 库函数。注入前先做静态预检（有名同步函数声明与受限字符串常量绑定，
        // 且不声明宿主对象/危险属性/内建对象）；预检不通过时不注入并追加
        // 脱敏诊断，规则脚本本身仍按原样求值。
        final library = _prepareJsLibrary(context.jsLib);
        return JsInterpreterCacheEntry(
          key: key,
          interpreter: interpreter,
          libraryCode: library.code,
          libraryDiagnostic: library.diagnostic,
          libraryNames: _scriptGlobalNames(library.code) ?? const <String>{},
        );
      },
    );
    final entry = lease.entry;
    // 先登记租约再 await 拉取：拉取中途被停止（异常传播）时由
    // evaluateWithExecution 的兜底释放清掉在途标记，条目不会永久不可用。
    _executionState.leases.update(
      execution,
      (entries) => entries..add(entry),
      ifAbsent: () => <JsInterpreterCacheEntry>[entry],
    );
    // 缓存命中且已回填（库源码或诊断至少一项非空）时不重复拉取；首次建立、
    // 在途冲突回退的临时条目，以及中途被停止而尚未回填的条目才拉取。
    if (externalUrls.isNotEmpty &&
        entry.libraryCode == null &&
        entry.libraryDiagnostic == null) {
      await _loadExternalJsLibrary(
        entry,
        externalUrls,
        context: context,
        execution: execution,
      );
    }
    return entry;
  }

  /// 拉取外部 jsLib URL（JSON 映射）并内联为库源码。
  ///
  /// 只接受 [JsLibraryScope.externalJsLibUrls] 给出的 http(s) 目标，复用
  /// [JsHttpBridge.forClient] 的受限请求路径（静态公网校验、逐跳重定向校验、
  /// 超时与响应大小上限）；每个 URL 单独 GET 并按出现顺序以换行拼接，再交给
  /// [JsLibraryScope.wrap] 做既有静态预检（保留名判定不变）。成功时回填
  /// [entry] 的库源码与声明全局名（缓存命中后不再重复拉取）；失败时不注入，
  /// 写入固定脱敏诊断（不回显 URL 原文或底层异常）。
  Future<void> _loadExternalJsLibrary(
    JsInterpreterCacheEntry entry,
    List<String> urls, {
    required RuleContext context,
    required JsExecutionContext execution,
  }) async {
    const fetchFailedMessage = '[js] 书源 jsLib 外部 URL 拉取失败，未注入全局函数库';
    void deny(String message, {String? reasonCode}) {
      entry.libraryDiagnostic = JsDiagnostic(
        code: RuleDiagnosticCode.capabilityUnsupported,
        message: message,
        capability: 'js',
        reasonCode: reasonCode,
      );
    }

    void failFetch(JsDiagnostic diagnostic) =>
        entry.libraryDiagnostic = diagnostic;

    if (urls.length > maxExternalJsLibUrls) {
      deny(
        '[js] 书源 jsLib 外部 URL 数量超出上限（$maxExternalJsLibUrls），'
        '未注入全局函数库',
      );
      return;
    }
    final client = httpClient;
    final rawBase = (context.sourceUrl ?? '').trim();
    final baseUri = rawBase.isEmpty ? null : Uri.tryParse(rawBase);
    if (client == null || baseUri == null) {
      deny(
        '[js] 书源 jsLib 外部 URL 无法拉取'
        '（缺少可用的 HTTP 客户端或来源基址），未注入全局函数库',
      );
      return;
    }
    final JsHttpBridge bridge;
    try {
      bridge = JsHttpBridge.forClient(
        client: _ExecutionHttpClient(client, execution),
        baseUri: baseUri,
        sourceKey: context.sourceKey ?? '',
        timeout: externalJsLibTimeout,
        // 每个 URL 一次 GET，另留逐跳重定向（最多 5 跳）的请求预算。
        maxRequestsPerEvaluation: urls.length * 6,
        maxResponseBytes: maxExternalJsLibBytes,
        sourceHeaders: context.sourceHeaders,
        enabledCookieJar: context.sourceEnabledCookieJar,
      );
    } on JsHttpBridgeException catch (error) {
      deny(
        '[js] 书源 jsLib 外部 URL 拉取被拒绝（来源基址不可校验），未注入全局函数库',
        reasonCode: error.reasonCode,
      );
      return;
    } catch (_) {
      deny('[js] 书源 jsLib 外部 URL 拉取被拒绝（来源基址不可校验），未注入全局函数库');
      return;
    }
    try {
      final segments = <String>[];
      for (final raw in urls) {
        final Uri target;
        try {
          target = bridge.resolve(raw);
        } on JsHttpBridgeException catch (error) {
          deny(
            '[js] 书源 jsLib 外部 URL 被拒绝（仅支持公网 HTTP(S) 地址），'
            '未注入全局函数库',
            reasonCode: error.reasonCode,
          );
          return;
        }
        final SourceResponse response;
        try {
          response = await bridge.fetch(target);
        } on JsHttpBridgeException catch (error) {
          failFetch(
            JsDiagnostic(
              code: error.diagnosticCode,
              message: fetchFailedMessage,
              capability: 'js',
              reasonCode: error.reasonCode,
            ),
          );
          return;
        } catch (_) {
          failFetch(
            const JsDiagnostic(
              code: RuleDiagnosticCode.http,
              message: fetchFailedMessage,
              capability: 'js',
            ),
          );
          return;
        }
        if (!response.isSuccess) {
          failFetch(
            const JsDiagnostic(
              code: RuleDiagnosticCode.http,
              message: fetchFailedMessage,
              capability: 'js',
            ),
          );
          return;
        }
        segments.add(response.body);
      }
      final source = segments.join('\n').trim();
      final wrapped = JsLibraryScope.wrap(source);
      if (!wrapped.ok) {
        entry.libraryDiagnostic = JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: JsLibraryScope.isExternalScriptUrl(wrapped)
              ? '[js] 书源 jsLib ${wrapped.message}，未注入全局函数库'
              : '[js] 书源 jsLib 外部 URL 内容未通过静态预检，未注入全局函数库',
          capability: 'js',
        );
        return;
      }
      if (JsLibraryScope.hasReservedIdentifiers(wrapped)) {
        entry.libraryDiagnostic = const JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '[js] 书源 jsLib 声明了保留名，未注入全局函数库',
          capability: 'js',
        );
        return;
      }
      entry.libraryCode = source;
      entry.libraryNames = _scriptGlobalNames(source) ?? const <String>{};
    } on JsExecutionStopped {
      rethrow;
    } catch (_) {
      // 兜底：任何未归类的失败都不注入、不抛出，只留固定脱敏诊断。
      entry.libraryDiagnostic = const JsDiagnostic(
        code: RuleDiagnosticCode.http,
        message: fetchFailedMessage,
        capability: 'js',
      );
    } finally {
      bridge.close();
    }
  }

  /// 可选宿主全局（`book` / `chapter`）：有值时注入，没有时显式清成
  /// `undefined`。
  ///
  /// 缓存命中的解释器可能带着上一次求值的值，因此不能「非空才设置」；清成
  /// `undefined` 后 `typeof book === 'undefined'`、`if (book)` 为假，与全局
  /// 不存在的既有语义一致（只有 `'book' in globalThis` 为真）。
  static void _setOptionalGlobal(
    JSInterpreter interpreter,
    String name,
    Object? value,
  ) {
    interpreter.setGlobal(name, value ?? JSValueFactory.undefined());
  }

  /// 清理本次求值脚本写进全局作用域的名字。
  ///
  /// 复用解释器必须让每次求值看到与「全新解释器」一致的全局作用域：`let` /
  /// `const` / `class` 词法绑定重声明会直接抛 SyntaxError，`var` 与函数声明
  /// 也会把值带到下一次求值。删除走 `delete globalThis[name]`：VM 的全局删除
  /// 会同时移除词法绑定与普通全局（[JSInterpreter] 没有公开的删除 API）。
  /// 返回 false 表示清理脚本求值失败，调用方据此剔除缓存条目。
  static bool _clearScriptGlobals(
    JSInterpreter interpreter,
    List<String> names,
  ) {
    if (names.isEmpty) return true;
    final buffer = StringBuffer();
    for (final name in names) {
      buffer.write('delete globalThis[${jsonEncode(name)}];');
    }
    try {
      interpreter.eval(buffer.toString());
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 静态收集脚本可能写进全局作用域的名字（顶层 `var` / `let` / `const` /
  /// 函数 / 类声明，含块级、分支与循环内的声明）。
  ///
  /// 返回 null 表示脚本无法解析（语法错误等）：调用方按「无法判断全局写入」
  /// 处理，求值后剔除缓存条目。脚本里没有任何声明关键字时直接返回空集，避免
  /// 为每次求值多解析一遍脚本（explore 的 `if(result){ eval(result) }` 走
  /// 这条快路径）。函数体与类体不进入：其中的声明是局部绑定。
  static Set<String>? _scriptGlobalNames(String? code) {
    if (code == null) return const <String>{};
    if (!_declarationKeywords.hasMatch(code)) return const <String>{};
    final Program program;
    try {
      program = JSParser.parseString(code, allowTopLevelAwait: true);
    } catch (_) {
      return null;
    }
    final names = <String>{};
    void addPatternNames(Object? pattern) {
      if (pattern is IdentifierPattern) {
        names.add(pattern.name);
        return;
      }
      if (pattern is ObjectPattern) {
        for (final property in pattern.properties) {
          addPatternNames(property.value);
        }
        addPatternNames(pattern.restElement);
        return;
      }
      if (pattern is ArrayPattern) {
        for (final element in pattern.elements) {
          addPatternNames(element);
        }
        addPatternNames(pattern.restElement);
        return;
      }
      if (pattern is AssignmentPattern) {
        addPatternNames(pattern.left);
      }
    }

    void addDeclarationNames(Declaration declaration) {
      if (declaration is VariableDeclaration) {
        for (final variable in declaration.declarations) {
          addPatternNames(variable.id);
        }
        return;
      }
      if (declaration is AwaitUsingDeclaration) {
        for (final variable in declaration.declarations) {
          addPatternNames(variable.id);
        }
      }
    }

    void collect(List<Statement> statements) {
      for (final statement in statements) {
        final effective = statement is ExportDeclarationStatement
            ? statement.declaration
            : statement;
        if (effective is VariableDeclaration) {
          addDeclarationNames(effective);
          continue;
        }
        if (effective is AwaitUsingDeclaration) {
          addDeclarationNames(effective);
          continue;
        }
        if (effective is FunctionDeclaration) {
          names.add(effective.id.name);
          continue;
        }
        if (effective is ClassDeclaration) {
          final id = effective.id;
          if (id != null) names.add(id.name);
          continue;
        }
        if (effective is BlockStatement) {
          collect(effective.body);
        } else if (effective is IfStatement) {
          collect(<Statement>[effective.consequent]);
          final alternate = effective.alternate;
          if (alternate != null) collect(<Statement>[alternate]);
        } else if (effective is SwitchStatement) {
          for (final switchCase in effective.cases) {
            collect(switchCase.consequent);
          }
        } else if (effective is LabeledStatement) {
          collect(<Statement>[effective.body]);
        } else if (effective is TryStatement) {
          collect(effective.block.body);
          final handler = effective.handler;
          if (handler != null) collect(handler.body.body);
          final finalizer = effective.finalizer;
          if (finalizer != null) collect(finalizer.body);
        } else if (effective is ForStatement) {
          final init = effective.init;
          if (init is VariableDeclaration) {
            addDeclarationNames(init);
          }
          collect(<Statement>[effective.body]);
        } else if (effective is ForInStatement) {
          final left = effective.left;
          if (left is VariableDeclaration) {
            addDeclarationNames(left);
          }
          collect(<Statement>[effective.body]);
        } else if (effective is ForOfStatement) {
          final left = effective.left;
          if (left is VariableDeclaration) {
            addDeclarationNames(left);
          }
          collect(<Statement>[effective.body]);
        } else if (effective is WhileStatement) {
          collect(<Statement>[effective.body]);
        } else if (effective is DoWhileStatement) {
          collect(<Statement>[effective.body]);
        }
      }
    }

    collect(program.body);
    return names;
  }

  /// 声明关键字：脚本里出现其中之一才需要解析一遍取全局名。
  static final RegExp _declarationKeywords = RegExp(
    r'\b(?:var|let|const|function|class)\b',
  );

  /// execution 停止原因映射诊断码：`deadlineExceeded` → `E_TIMEOUT`（可重试
  /// 的瞬态超时）；其余停止原因（取消 / scope 关闭 / 已释放）→ `E_CANCELLED`。
  /// 非 execution 停止的普通 JS 异常保持 `E_JS_EXCEPTION`，不改为可重试。
  static String _diagnosticCodeForStopped(Object error) {
    if (error is! JsExecutionStopped) return RuleDiagnosticCode.jsException;
    return error.reason == JsStopReason.deadlineExceeded
        ? RuleDiagnosticCode.timeout
        : RuleDiagnosticCode.cancelled;
  }

  /// 按当前规则上下文构造受限 HTTP 桥；无安全上下文时返回 null（不开放）。
  ///
  /// 安全上下文要求：注入了 [httpClient]，且非空 `sourceUrl` 可解析为
  /// 合法的公网 HTTP(S) 基址。
  /// [JsHttpBridge.forClient] 的校验失败（非 HTTP(S)、无主机、私网或内网
  /// 主机、userinfo 等）一律视为无安全上下文，不注入 `ajax` / `connect`。
  JsHttpBridge? _httpBridgeFor(
    RuleContext context,
    JsExecutionContext execution,
  ) {
    final client = httpClient;
    if (client == null) return null;
    final raw = (context.sourceUrl ?? '').trim();
    if (raw.isEmpty) return null;
    final baseUri = Uri.tryParse(raw);
    if (baseUri == null) return null;
    try {
      return JsHttpBridge.forClient(
        client: _ExecutionHttpClient(client, execution),
        baseUri: baseUri,
        sourceKey: context.sourceKey ?? '',
        // 书源静态请求头（已按公开白名单快照）与 Cookie 开关透传给桥；
        // 桥内再与自身白名单取交集，不扩大既有白名单。
        sourceHeaders: context.sourceHeaders,
        enabledCookieJar: context.sourceEnabledCookieJar,
      );
    } on JsHttpBridgeException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 按当前规则上下文构造受限 WebView 桥；未注入适配器或缺安全上下文时返回
  /// null（不注入 `webView` 成员）。
  ///
  /// 安全上下文要求 [webView] 非空，且非空 `sourceUrl` 可解析为合法的
  /// http(s) 基址。解析失败或桥构造拒绝一律视为无
  /// 安全上下文，不开放该成员；适配器是否声明平台支持在调用时判定，以便以
  /// `E_CAPABILITY_UNSUPPORTED` 明确拒绝而不是静默吞掉。
  JsWebViewBridge? _webViewBridgeFor(
    RuleContext context,
    void Function(String code, String member)? onHostError,
  ) {
    final adapter = webView;
    if (adapter == null) return null;
    final raw = (context.sourceUrl ?? '').trim();
    if (raw.isEmpty) return null;
    final baseUri = Uri.tryParse(raw);
    if (baseUri == null) return null;
    try {
      return JsWebViewBridge(
        webView: adapter,
        sourceUri: baseUri,
        onError: onHostError,
      );
    } on JsWebViewBridgeException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 按当前规则上下文重建 `book` 全局对象；上下文没有书籍投影时返回 null。
  ///
  /// `RuleContext.book` 只携带可发送的书目数据（`name` / `bookUrl` / `tocUrl` /
  /// `coverUrl` 等）与变量快照；`getVariable` / `putVariable` /
  /// `setUseReplaceRule` 等函数成员一律在求值器一侧重建，保证 worker 路径
  /// （函数成员在跨 isolate 归一化时会被转成文本）与进程内路径语义一致。
  /// 注入 [bookVariableStore] 时写回 `RuleContext.bookKey` 分区。
  Map<String, dynamic>? _bookGlobalFor(
    RuleContext context,
    void Function(String code, String member)? onHostError,
  ) {
    final book = context.book;
    if (book == null) return null;
    return buildJsBookGlobal(
      projection: book,
      variable: context.bookVariable,
      bookKey: context.bookKey,
      variableStore: bookVariableStore,
      onHostError: onHostError,
    );
  }

  /// 按当前规则上下文构造浏览器人机验证桥；来源不可校验时返回 null
  /// （不注入 `startBrowserAwait` 成员）。
  ///
  /// 来源解析与 [_webViewBridgeFor] 相同：非空 `sourceUrl` 可解析为合法的
  /// http(s) 基址。验证宿主优先取 [browserAwaitHost]（统一宿主），未注入时
  /// 回退 [webView]（若其实现 [SourceBrowserAwaitHost]）；两者都取不到时
  /// host 为 null，桥仍绑定并以 `E_CAPABILITY_UNSUPPORTED` 明确拒绝。
  JsBrowserAwaitBridge? _browserAwaitBridgeFor(
    RuleContext context,
    void Function(String code, String member)? onHostError,
  ) {
    final raw = (context.sourceUrl ?? '').trim();
    if (raw.isEmpty) return null;
    final baseUri = Uri.tryParse(raw);
    if (baseUri == null) return null;
    final adapter = webView;
    final SourceBrowserAwaitHost? host =
        browserAwaitHost ??
        (adapter is SourceBrowserAwaitHost
            ? adapter as SourceBrowserAwaitHost
            : null);
    try {
      return JsBrowserAwaitBridge(
        host: host,
        sourceUri: baseUri,
        cookieStore: cookieStore,
        onError: onHostError,
      );
    } on JsBrowserAwaitBridgeException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 按当前规则上下文构造浏览器界面类桥；来源不可校验时返回 null
  /// （不注入 `showBrowser` / `openUrl` / `openVideoPlayer` 成员）。
  ///
  /// 来源解析与 [_webViewBridgeFor] 相同：非空 `sourceUrl` 可解析为合法的
  /// http(s) 基址。宿主可为 null（调用时以 `E_CAPABILITY_UNSUPPORTED`
  /// 明确拒绝）。
  JsBrowserUiBridge? _browserUiBridgeFor(
    RuleContext context,
    void Function(String code, String member)? onHostError,
  ) {
    final raw = (context.sourceUrl ?? '').trim();
    if (raw.isEmpty) return null;
    final baseUri = Uri.tryParse(raw);
    if (baseUri == null) return null;
    try {
      return JsBrowserUiBridge(
        host: browserUiHost,
        sourceUri: baseUri,
        onError: onHostError,
      );
    } on JsBrowserUiBridgeException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 优先读取 JSException 的固定自有数据字段，不读 message/stack 或转换对象。
  /// evalAsyncToDart 若已转为字符串，只认开头的标准类型，不恢复行列或扫描正文。
  static _SafeErrorMetadata _safeErrorMetadata(Object error) {
    String? name;
    int? scriptLine;
    int? scriptCol;
    if (error is LibraryAwaitRejected) {
      name = 'ASYNC_UNSAFE';
    } else if (error is JSException) {
      // name 是库异常构造时已保存的 Dart 字符串；安全数据字段存在时优先使用。
      name = error.name;
      final value = error.value;
      if (value is JSObject) {
        final ownName = _ownErrorData(value, 'name');
        if (ownName is JSString) name = ownName.value;
        scriptLine = _safeErrorPosition(
          _ownErrorData(value, 'lineNumber'),
          minimum: 1,
        );
        scriptCol = _safeErrorPosition(
          _ownErrorData(value, 'columnNumber'),
          minimum: 0,
        );
      }
    } else if (error is JSError) {
      name = error.name;
    } else if (error is TimeoutException) {
      name = 'TimeoutException';
    } else if (error is String) {
      name = RegExp(
        r'^(Error|EvalError|RangeError|ReferenceError|SyntaxError|TypeError|URIError|TimeoutException)(?::|$)',
      ).firstMatch(error)?.group(1);
    }
    final errorType = switch (name) {
      'Error' => 'Error',
      'EvalError' => 'EvalError',
      'RangeError' => 'RangeError',
      'ReferenceError' => 'ReferenceError',
      'SyntaxError' => 'SyntaxError',
      'TypeError' => 'TypeError',
      'URIError' => 'URIError',
      'TimeoutException' => 'TimeoutException',
      'ASYNC_UNSAFE' => 'ASYNC_UNSAFE',
      _ => 'other',
    };
    return _SafeErrorMetadata(errorType, scriptLine, scriptCol);
  }

  /// 仅普通 JSObject 的描述符查询已确认是纯数据读取；拒绝 Proxy 及其他子类，
  /// 避免覆写方法或代理 trap 执行脚本。不查原型，不调用 getProperty/getter。
  static JSValue? _ownErrorData(JSObject object, String key) {
    if (object.runtimeType != JSObject) return null;
    final descriptor = object.getOwnPropertyDescriptor(key);
    if (descriptor == null ||
        !descriptor.isData ||
        !descriptor.hasValueProperty) {
      return null;
    }
    return descriptor.value;
  }

  static int? _safeErrorPosition(JSValue? value, {required int minimum}) {
    if (value is! JSNumber) return null;
    final number = value.value;
    if (!number.isFinite ||
        number < minimum ||
        number > 1000000 ||
        number != number.truncateToDouble()) {
      return null;
    }
    return number.toInt();
  }

  /// 从本次求值已收集的宿主诊断中取失败归类码；无宿主诊断返回 null。
  ///
  /// 与 [classifyRuleOutcome] 的优先级一致：能力不支持类优先于普通执行
  /// 失败类，其余取最后一条宿主诊断的码；截断说明（E_RESOURCE_LIMIT）不
  /// 覆盖此前已有的能力诊断。
  static String? _primaryHostDiagnosticCode(List<JsDiagnostic> diagnostics) {
    if (diagnostics.isEmpty) return null;
    for (final diagnostic in diagnostics) {
      if (RuleDiagnosticCode.isUnsupported(diagnostic.code)) {
        return diagnostic.code;
      }
    }
    return diagnostics.last.code;
  }

  /// 从未知 `java.<成员>()` 调用的 TypeError 位置反推成员名；无法确认时返回
  /// null。
  ///
  /// js_interpreter 对「调用 undefined」抛出固定消息 `undefined is not a
  /// function`，错误位置指向调用括号。这里只在错误为 [JSException]、错误
  /// 对象自有数据字段可安全读取、消息精确匹配且执行源码该位置恰为
  /// `java.<标识符>(` 调用的 `(` 时返回 ASCII 标识符成员名；不读 getter、
  /// 不转换对象，也不回显异常原文或源码片段。`x.java.foo()` 或局部变量
  /// 同名等无法确认的情形返回 null，保持 E_JS_EXCEPTION。
  static String? _unknownJavaMember(Object error, String? executedCode) {
    if (executedCode == null || error is! JSException) return null;
    final value = error.value;
    if (value is! JSObject) return null;
    final nameData = _ownErrorData(value, 'name');
    if (nameData is! JSString || nameData.value != 'TypeError') return null;
    final messageData = _ownErrorData(value, 'message');
    if (messageData is! JSString ||
        messageData.value != 'undefined is not a function') {
      return null;
    }
    final line = _safeErrorPosition(
      _ownErrorData(value, 'lineNumber'),
      minimum: 1,
    );
    final column = _safeErrorPosition(
      _ownErrorData(value, 'columnNumber'),
      minimum: 0,
    );
    if (line == null || column == null) return null;
    final target = _sourceOffsetAt(executedCode, line, column);
    if (target == null || executedCode.codeUnitAt(target) != 0x28) {
      return null;
    }
    final pattern = RegExp(
      r'java[ \t\r\n]*\.[ \t\r\n]*([A-Za-z_$][A-Za-z0-9_$]*)[ \t\r\n]*\(',
    );
    for (final match in pattern.allMatches(executedCode)) {
      if (match.end - 1 != target) continue;
      // 接收者必须是独立的 `java` 标识符：跳过前导空白后，前一字符不能是
      // 标识符字符或 `.`（排除 `x.java.nope()`、`myjava.nope()`）。
      var before = match.start - 1;
      while (before >= 0 && _isJsWhitespace(executedCode.codeUnitAt(before))) {
        before--;
      }
      if (before >= 0 && _isJsIdentifierPart(executedCode.codeUnitAt(before))) {
        continue;
      }
      return match.group(1);
    }
    return null;
  }

  /// 1 起行号与列号转换为 [code] 的字符偏移；越界或行不存在返回 null。
  static int? _sourceOffsetAt(String code, int line, int column) {
    if (line < 1 || column < 1) return null;
    var offset = 0;
    var currentLine = 1;
    while (currentLine < line) {
      final newline = code.indexOf('\n', offset);
      if (newline < 0) return null;
      offset = newline + 1;
      currentLine++;
    }
    final index = offset + column - 1;
    if (index < 0 || index >= code.length) return null;
    return index;
  }

  static bool _isJsIdentifierPart(int codeUnit) {
    return (codeUnit >= 0x41 && codeUnit <= 0x5a) ||
        (codeUnit >= 0x61 && codeUnit <= 0x7a) ||
        (codeUnit >= 0x30 && codeUnit <= 0x39) ||
        codeUnit == 0x5f ||
        codeUnit == 0x24 ||
        codeUnit == 0x2e;
  }

  static bool _isJsWhitespace(int codeUnit) {
    return codeUnit == 0x20 ||
        codeUnit == 0x09 ||
        codeUnit == 0x0a ||
        codeUnit == 0x0d;
  }

  static JsEvaluationResult _failure(
    List<String> logs,
    Stopwatch stopwatch,
    List<JsDiagnostic> hostDiagnostics, {
    String? errorType,
    int? scriptLine,
    int? scriptCol,
    String diagnosticCode = RuleDiagnosticCode.jsException,
    String? message,
    String? member,
  }) {
    // 只回显固定脱敏文案：原始异常消息可能携带脚本片段、URL 或宿主细节，
    // 分类与诊断码承担定位职责。execution 停止改用超时类固定文案与诊断码；
    // 已有宿主诊断时按宿主码归类；未知 java 成员传 capabilityUnsupported 与
    // 含成员名的固定文案；其余普通 JS 异常仍归类 E_JS_EXCEPTION（不可重试）。
    final resolvedMessage =
        message ??
        switch (diagnosticCode) {
          RuleDiagnosticCode.timeout => '[js] JS 执行超时: 执行预算已耗尽',
          RuleDiagnosticCode.cancelled => '[js] JS 执行已取消或中止',
          RuleDiagnosticCode.capabilityUnsupported =>
            '[js] JS 执行失败：宿主已有不支持能力诊断，异常详情已脱敏',
          RuleDiagnosticCode.resourceLimit => '[js] JS 执行失败：宿主已有资源超限诊断，异常详情已脱敏',
          _ => '[js] JS 执行失败: 异常详情已脱敏',
        };
    return JsEvaluationResult(
      logs: <String>[...logs, resolvedMessage],
      diagnostics: <JsDiagnostic>[
        ...hostDiagnostics,
        JsDiagnostic(
          code: diagnosticCode,
          message: resolvedMessage,
          capability: 'js',
          member: member,
          elapsedMs: stopwatch.elapsedMilliseconds,
          errorType: errorType,
          scriptLine: scriptLine,
          scriptCol: scriptCol,
        ),
      ],
    );
  }

  static String _contentText(Object? content) {
    if (content == null) return '';
    if (content is String) return content;
    try {
      return jsonEncode(content);
    } catch (_) {
      return content.toString();
    }
  }

  /// `java.log(...)` 日志桥：按调用顺序收集参数并格式化。
  static dynamic _logBridge(List<String> logs) {
    dynamic log([
      dynamic a = _unset,
      dynamic b = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
      dynamic e = _unset,
      dynamic f = _unset,
      dynamic g = _unset,
      dynamic h = _unset,
    ]) {
      final parts = <String>[];
      for (final arg in <dynamic>[a, b, c, d, e, f, g, h]) {
        if (identical(arg, _unset)) break;
        parts.add(_stringifyValue(arg));
      }
      logs.add(parts.join(' '));
      return null;
    }

    return log;
  }

  /// `java.get` 派发桥：单参普通键同步读本次求值绑定的变量视图，未命中
  /// 返回 null 且绝不发起网络请求；明确 `http(s)://` URL、显式路径
  /// （`/`、`./`、`../` 开头）或多参调用委托现有受限网络 get 的
  /// [JSNativeFunction]（每次调用只执行一次）。非字符串实参、无参或未注入
  /// 网络桥时上报脱敏诊断并返回 null。
  static JSNativeFunction _ruleGetBridge({
    required JsRuleVariablesView view,
    required JSNativeFunction? networkGet,
    required void Function(String code, String member) onHostError,
  }) {
    return JSNativeFunction(
      functionName: 'get',
      nativeImpl: (List<JSValue> args) {
        if (!_isNetworkGetCall(args)) {
          if (args.length != 1 || args.first is! JSString) {
            onHostError(RuleDiagnosticCode.jsException, 'get');
            return JSValueFactory.nullValue();
          }
          final value = view.get(args.first.toString());
          return value == null
              ? JSValueFactory.nullValue()
              : JSValueFactory.string(value);
        }
        final network = networkGet;
        if (network == null) {
          onHostError(RuleDiagnosticCode.permissionDenied, 'get');
          return JSValueFactory.nullValue();
        }
        return network.call(args);
      },
    );
  }

  /// 判定 `java.get` 调用是否为网络形态：多参，或唯一实参是明确的
  /// `http(s)://` 地址、以 `/` 开头的路径或以 `./` / `../` 开头的相对路径。
  /// 其余单参字符串一律视为变量键（非字符串由调用方按不支持类型拒绝）。
  static bool _isNetworkGetCall(List<JSValue> args) {
    if (args.length > 1) return true;
    if (args.length != 1) return false;
    final arg = args.first;
    if (arg is! JSString) return false;
    final target = arg.toString();
    final lower = target.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return true;
    }
    return target.startsWith('/') ||
        target.startsWith('./') ||
        target.startsWith('../');
  }

  /// `java.setLocal(key, value)` 同步桥：与 `java.put` 共用同一变量视图与
  /// 字符串化口径（失败降级为日志、不上报宿主诊断、不抛出）。
  static dynamic _ruleSetLocalBridge(JsRuleVariablesView view, List<String> logs) {
    dynamic setLocal([
      dynamic key = _unset,
      dynamic value = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
      dynamic e = _unset,
      dynamic f = _unset,
      dynamic g = _unset,
      dynamic h = _unset,
    ]) {
      if (identical(key, _unset) || key == null || identical(value, _unset)) {
        logs.add('[js] java.setLocal 实参缺失，已忽略本次写入');
        return null;
      }
      final String keyText;
      final String valueText;
      try {
        keyText = _jsStringOf(key);
        valueText = _jsStringOf(value);
      } catch (_) {
        logs.add('[js] java.setLocal 实参无法字符串化，已忽略本次写入');
        return null;
      }
      switch (view.set(keyText, valueText)) {
        case JsRuleVariableWriteResult.written:
          return null;
        case JsRuleVariableWriteResult.resourceLimit:
          logs.add('[js] java.setLocal 变量超出容量上限，已忽略本次写入');
          return null;
        case JsRuleVariableWriteResult.invalidKey:
        case JsRuleVariableWriteResult.invalidValue:
        case JsRuleVariableWriteResult.closed:
          logs.add('[js] java.setLocal 变量键无效或变量表已关闭，已忽略本次写入');
          return null;
      }
    }

    return setLocal;
  }

  /// `java.reGetBook()` / `java.refreshTocUrl()` 宿主回调桥：未注入回调时按
  /// `E_CAPABILITY_UNSUPPORTED` 上报；回调异常被吞掉并上报 `E_JS_EXCEPTION`。
  static dynamic _refreshCallbackBridge(
    void Function()? callback,
    String member,
    void Function(String code, String member) onHostError,
  ) {
    dynamic invoke([dynamic unused]) {
      if (callback == null) {
        onHostError(RuleDiagnosticCode.capabilityUnsupported, member);
        return null;
      }
      try {
        callback();
      } catch (_) {
        onHostError(RuleDiagnosticCode.jsException, member);
      }
      return null;
    }

    return invoke;
  }

  /// `java.getStrResponse()`：返回本次求值最近一次成功响应的脱敏响应对象。
  static dynamic _strResponseBridge(JsHttpBridge bridge) {
    dynamic getStrResponse([dynamic unused]) => bridge.lastResponseObject();
    return getStrResponse;
  }

  /// `java.put(key, value)` 同步桥：按 JS 语义 `String()` 字符串化实参后写入
  /// 本次求值的变量视图（Legado 的 `java.put` 接受任意类型值：数组按
  /// `join(',')` 拼接、对象为 `[object Object]`、数字/布尔按字面量），多余
  /// 实参静默忽略。参数缺失、变量表拒绝写入（非法键 / 超限 / 已关闭）等
  /// 失败一律降级为日志并返回 null：不上报宿主诊断、也不抛出异常，避免
  /// 因一次 `put` 失败把整个求值结果拖成解析失败。
  static dynamic _rulePutBridge(JsRuleVariablesView view, List<String> logs) {
    dynamic put([
      dynamic key = _unset,
      dynamic value = _unset,
      dynamic c = _unset,
      dynamic d = _unset,
      dynamic e = _unset,
      dynamic f = _unset,
      dynamic g = _unset,
      dynamic h = _unset,
    ]) {
      if (identical(key, _unset) || key == null || identical(value, _unset)) {
        logs.add('[js] java.put 实参缺失，已忽略本次写入');
        return null;
      }
      final String keyText;
      final String valueText;
      try {
        keyText = _jsStringOf(key);
        valueText = _jsStringOf(value);
      } catch (_) {
        logs.add('[js] java.put 实参无法字符串化，已忽略本次写入');
        return null;
      }
      switch (view.put(keyText, valueText)) {
        case JsRuleVariableWriteResult.written:
          return null;
        case JsRuleVariableWriteResult.resourceLimit:
          logs.add('[js] java.put 变量超出容量上限，已忽略本次写入');
          return null;
        case JsRuleVariableWriteResult.invalidKey:
        case JsRuleVariableWriteResult.invalidValue:
        case JsRuleVariableWriteResult.closed:
          logs.add('[js] java.put 变量键无效或变量表已关闭，已忽略本次写入');
          return null;
      }
    }

    return put;
  }

  /// `cookie.*` 桥（对应 Legado 的 `cookie.getCookie` / `getKey` / `setCookie` /
  /// `replaceCookie` / `setWebCookie` / `removeCookie`）。
  ///
  /// 官方帮助文档只确证方法名与参数形态（`cookie.getCookie(url)`、
  /// `cookie.setCookie(url, value)`、`cookie.removeCookie(url)`），未确证返回值
  /// 类型与属性细节；以下均为**当前实现策略**（并非官方明文）：
  ///
  /// - `getCookie(url)`：返回 [CookieStore.getCookieHeader] 得到的请求头文本
  ///   （`a=1; b=2` 形态）；无 Cookie 时返回空字符串 `''`，不返回 null。
  /// - `getKey(url, key)`：从同一请求头文本解析单键值（`a=1; b=2` 中取 `a`）；
  ///   键缺失、`key` 为空或目标被拒绝时返回空字符串 `''`。
  /// - `setCookie(url, value)`：把 `value` 当作**一条** `Set-Cookie` 行原样交给
  ///   [CookieStore.saveFromResponse]（`name=value` 加可选 `; Path=/`、`; Domain=`
  ///   等属性），复用现有 Set-Cookie 解析与校验，不额外补写属性；需要写多条
  ///   Cookie 时按条多次调用。`value` 缺失/为空时不写入。
  /// - `replaceCookie(url, value)`：同样把 `value` 当作一条 `Set-Cookie` 行解析，
  ///   但交给 [CookieStore.replaceCookies] 做同名同路径覆盖写入（不保留旧值）。
  /// - `setWebCookie(url, value)`：内置浏览器 CookieManager 通道尚未接入
  ///   WebView 宿主，固定按 `E_CAPABILITY_UNSUPPORTED` 上报，不写任何存储。
  /// - `removeCookie(url)`：调用 [CookieStore.clear] 清除该 URL 域下的 Cookie。
  /// - `url` 省略/为空字符串时回退到当前规则的 `baseUrl`；两者都为空时不读不写。
  /// - 每次操作前校验目标与可信来源同 scheme / 规范化 host / 有效端口：
  ///   上下文提供非空 `sourceUrl` 时只认该来源（非法即拒绝，不回退；缺失
  ///   `sourceUrl` 时回退当前规则 `baseUrl` 作为可信来源），并拒绝含 userinfo
  ///   的目标及不可信来源；拒绝时不触碰 [CookieStore]，只调用 [onHostError]
  ///   上报固定错误码与成员名，不回显 URL、userinfo 或底层异常文本。
  ///
  /// 底层 [CookieStore] 按域名/路径共享、没有书源分区，因此桥接后的 Cookie
  /// 与其他 HTTP 请求共用同一存储。
  static Map<String, dynamic> _cookieBridge(
    CookieStore store,
    String baseUrl,
    String? sourceUrl,
    void Function(String code, String member)? onHostError,
  ) {
    // 书源来源（sourceUrl）存在时以其为准；未提供时沿用规则页面地址
    // （baseUrl）作为可信来源，目标仍须与该来源同源，不是无限制放行。
    final sourceText = (sourceUrl ?? '').trim();
    final trustedOrigin = _parseCookieOrigin(
      sourceText.isEmpty ? baseUrl : sourceText,
    );

    String resolveUrl(dynamic url) {
      final text = url == null ? '' : _stringifyValue(url).trim();
      return text.isEmpty ? baseUrl.trim() : text;
    }

    bool checkTarget(String target, String member) {
      final origin = _parseCookieOrigin(target);
      if (origin != null &&
          trustedOrigin != null &&
          origin.scheme == trustedOrigin.scheme &&
          origin.host == trustedOrigin.host &&
          origin.port == trustedOrigin.port) {
        return true;
      }
      // 脱敏拒绝：只上报固定错误码与固定成员名。
      onHostError?.call(RuleDiagnosticCode.permissionDenied, member);
      return false;
    }

    dynamic getCookie([dynamic url]) {
      final target = resolveUrl(url);
      if (target.isEmpty) return '';
      if (!checkTarget(target, 'cookie.getCookie')) return '';
      return store.getCookieHeader(target) ?? '';
    }

    dynamic setCookie([dynamic url, dynamic value]) {
      final target = resolveUrl(url);
      final text = value == null ? '' : _stringifyValue(value).trim();
      if (target.isEmpty) return null;
      if (!checkTarget(target, 'cookie.setCookie')) return null;
      if (text.isEmpty) return null;
      store.saveFromResponse(target, <String>[text]);
      return null;
    }

    dynamic getKey([dynamic url, dynamic key]) {
      final target = resolveUrl(url);
      final name = key == null ? '' : _stringifyValue(key).trim();
      if (target.isEmpty || name.isEmpty) return '';
      if (!checkTarget(target, 'cookie.getKey')) return '';
      return _cookieValueFromHeader(store.getCookieHeader(target), name);
    }

    dynamic replaceCookie([dynamic url, dynamic value]) {
      final target = resolveUrl(url);
      final text = value == null ? '' : _stringifyValue(value).trim();
      if (target.isEmpty) return null;
      if (!checkTarget(target, 'cookie.replaceCookie')) return null;
      if (text.isEmpty) return null;
      store.replaceCookies(target, <String>[text]);
      return null;
    }

    dynamic setWebCookie([dynamic url, dynamic value]) {
      // 内置浏览器 CookieManager 尚无写入通道（WebView 宿主未暴露 Cookie 管理
      // 能力），固定按能力不支持上报，不触碰任何存储。
      onHostError?.call(
        RuleDiagnosticCode.capabilityUnsupported,
        'cookie.setWebCookie',
      );
      return null;
    }

    dynamic removeCookie([dynamic url]) {
      final target = resolveUrl(url);
      if (target.isEmpty) return null;
      if (!checkTarget(target, 'cookie.removeCookie')) return null;
      store.clear(target);
      return null;
    }

    return <String, dynamic>{
      'getCookie': getCookie,
      'getKey': getKey,
      'setCookie': setCookie,
      'replaceCookie': replaceCookie,
      'setWebCookie': setWebCookie,
      'removeCookie': removeCookie,
    };
  }

  /// 从 Cookie 请求头文本（`a=1; b=2` 形态）取单键值；键缺失返回空串。
  static String _cookieValueFromHeader(String? header, String key) {
    if (header == null || header.isEmpty) return '';
    for (final segment in header.split(';')) {
      final part = segment.trim();
      if (part.isEmpty) continue;
      final index = part.indexOf('=');
      if (index <= 0) continue;
      if (part.substring(0, index).trim() != key) continue;
      return part.substring(index + 1).trim();
    }
    return '';
  }

  /// 顶层全局 `getCookie(url[, key])` 桥：复用 `cookie` 桥的同一实现。
  ///
  /// - 单参 `url`：语义与 `cookie.getCookie(url)` 完全一致（缺省 / 空串回退当前
  ///   规则 `baseUrl`，返回 Cookie 请求头文本，无 Cookie 返回空串；目标与可信
  ///   来源校验、脱敏诊断沿用 [_cookieBridge] 的同一逻辑）；
  /// - 第二参数 `key`（Legado 的 tag/key 形态）：非空时按 `cookie.getKey(url,
  ///   key)` 取单键值（缺失返回空串）；省略 / null / 空串时仍返回全量请求头。
  static dynamic _globalGetCookieBridge(dynamic readCookie, dynamic readKey) {
    final read = readCookie as Function;
    final readByKey = readKey as Function;
    dynamic getCookie([dynamic url = _unset, dynamic key = _unset]) {
      final urlValue = identical(url, _unset) ? null : url;
      final keyText = identical(key, _unset) || key == null
          ? ''
          : _stringifyValue(key).trim();
      if (keyText.isEmpty) {
        return Function.apply(read, <dynamic>[urlValue]);
      }
      return Function.apply(readByKey, <dynamic>[urlValue, keyText]);
    }

    return getCookie;
  }

  /// 解析并严格校验 Cookie 目标/可信来源：只接受无 userinfo、端口有效的
  /// HTTP(S) 绝对地址；非法输入返回 null（调用方按不可信来源拒绝）。
  static _CookieOrigin? _parseCookieOrigin(String raw) {
    final text = raw.trim();
    if (text.isEmpty || _hasControlCharacters(text)) return null;
    if (_authorityHasAtSign(text)) return null;
    final uri = Uri.tryParse(text);
    if (uri == null) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return null;
    return _CookieOrigin(
      scheme,
      _normalizeCookieHost(uri.host),
      uri.hasPort ? uri.port : (scheme == 'https' ? 443 : 80),
    );
  }

  /// authority 部分是否存在 userinfo 标记（含空 userinfo，如 `https://@host`）。
  static bool _authorityHasAtSign(String raw) {
    final schemeEnd = raw.indexOf('://');
    if (schemeEnd < 0) return false;
    final start = schemeEnd + 3;
    var end = raw.length;
    for (final delimiter in const <String>['/', '?', '#']) {
      final index = raw.indexOf(delimiter, start);
      if (index >= 0 && index < end) end = index;
    }
    return raw.substring(start, end).contains('@');
  }

  static bool _hasControlCharacters(String value) {
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (code < 0x20 || code == 0x7f) return true;
    }
    return false;
  }

  static String _normalizeCookieHost(String rawHost) {
    var host = rawHost.trim().toLowerCase();
    if (host.length > 2 && host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    return host;
  }

  /// 把含 `{{表达式}}` 的规则模板转为顶层 JS 表达式；无模板时按普通脚本执行。
  ///
  /// 每个 `{{表达式}}` 先经 [adaptLegacyHostExpression] 处理旧式同步宿主写法
  /// （`JSON.parse(java.ajax(...))` / `String(java.ajax(...))`），再以顶层
  /// `await (...)` 求值后与文本片段按 JS 字符串拼接：表达式返回 Promise 时
  /// 等待其完成，不会把未完成的 Promise 字符串化为 `[object Promise]` 当作
  /// 正文。表达式不是单个受支持的 JS 表达式时返回不支持结果（不执行任何
  /// 部分求值），由调用方给出明确诊断。
  static _TemplateConversion _templateToJs(String template) {
    if (!template.contains('{{')) return _TemplateConversion.ok(template);
    final buffer = StringBuffer("''");
    var last = 0;
    for (final match in RegExp(r'\{\{([\s\S]*?)\}\}').allMatches(template)) {
      final text = template.substring(last, match.start);
      if (text.isNotEmpty) {
        buffer.write(' + ${_jsStringLiteral(text)}');
      }
      final expression = adaptLegacyHostExpression(match.group(1)!.trim());
      if (!_isSingleJsExpression(expression)) {
        return const _TemplateConversion.unsupported();
      }
      buffer.write(' + await ($expression)');
      last = match.end;
    }
    final tail = template.substring(last);
    if (tail.isNotEmpty) {
      buffer.write(' + ${_jsStringLiteral(tail)}');
    }
    return _TemplateConversion.ok(buffer.toString());
  }

  /// 单个受支持 JS 表达式：以 `(表达式)` 形式在允许顶层 `await` 的语法下
  /// 解析，必须恰好是一条表达式语句；空表达式、多条语句与语法错误返回 false。
  static bool _isSingleJsExpression(String expression) {
    if (expression.trim().isEmpty) return false;
    final Program program;
    try {
      program = JSParser.parseString('($expression)', allowTopLevelAwait: true);
    } catch (_) {
      return false;
    }
    if (program.body.length != 1) return false;
    return program.body.single is ExpressionStatement;
  }

  /// JS 双引号字符串字面量：JSON 转义后再转义行分隔符，避免脚本换行歧义。
  static String _jsStringLiteral(String text) =>
      jsonEncode(text)
          .replaceAll('\u2028', r'\u2028')
          .replaceAll('\u2029', r'\u2029');

  static List<String> _toValues(dynamic value) {
    if (value == null) return const <String>[];
    if (value is String) {
      return value.isEmpty ? const <String>[] : <String>[value];
    }
    if (value is num) return <String>[_formatNumber(value)];
    if (value is bool) return <String>[value ? 'true' : 'false'];
    if (value is List) {
      final out = <String>[];
      for (final item in value) {
        out.addAll(_toValues(item));
      }
      return out;
    }
    if (value is Map) {
      final normalized = <String, dynamic>{};
      for (final entry in value.entries) {
        normalized[entry.key.toString()] = _normalizeJson(entry.value);
      }
      try {
        return <String>[jsonEncode(normalized)];
      } catch (_) {
        return <String>[normalized.toString()];
      }
    }
    return <String>[_stringifyValue(value)];
  }

  static dynamic _normalizeJson(dynamic value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    if (value is List) return value.map(_normalizeJson).toList();
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString(): _normalizeJson(entry.value),
      };
    }
    return value.toString();
  }

  static String _stringifyValue(dynamic value) {
    if (value == null) return 'null';
    if (value is String) return value;
    if (value is num) return _formatNumber(value);
    if (value is bool) return value ? 'true' : 'false';
    if (value is List || value is Map) {
      try {
        return jsonEncode(_normalizeJson(value));
      } catch (_) {
        return value.toString();
      }
    }
    return value.toString();
  }

  /// 宿主成员实参的 JS 语义字符串化（对应 JS `String(value)`）。
  ///
  /// - `null` → `null`；数字 / 布尔按 JS 字面量（`1.0` → `1`）；
  /// - JS 数组（桥转换为 `List<JSValue>`）按 `Array.prototype.toString` 的
  ///   逗号拼接，`null` / `undefined` 元素记为空串；
  /// - JS 对象（桥转换后仍为 [JSValue]）取自身 `toString()`，普通对象即
  ///   `[object Object]`；Dart `Map` 同样按普通对象处理。
  static String _jsStringOf(dynamic value) {
    if (value == null) return 'null';
    if (value is String) return value;
    if (value is bool) return value ? 'true' : 'false';
    if (value is num) return _formatNumber(value);
    if (value is JSValue) return value.toString();
    if (value is List) {
      final parts = <String>[];
      for (final item in value) {
        if (item == null ||
            (item is JSValue && (item.isNull || item.isUndefined))) {
          parts.add('');
        } else {
          parts.add(_jsStringOf(item));
        }
      }
      return parts.join(',');
    }
    if (value is Map) return '[object Object]';
    return value.toString();
  }

  /// JS 数字的字符串形式：整数不带 `.0`（`1.0` → `1`），与 JS `String(n)` 一致。
  static String _formatNumber(num value) {
    if (value.isNaN) return 'NaN';
    if (value.isInfinite) return value > 0 ? 'Infinity' : '-Infinity';
    if (value == value.truncateToDouble()) return value.toInt().toString();
    return value.toString();
  }
}

class _EvaluatorExecutionState {
  final JsExecutionScope scope = JsExecutionScope();
  final Map<JsExecutionContext, int> active = <JsExecutionContext, int>{};
  final Set<void Function()> cleanups = <void Function()>{};

  /// 每次执行占用的解释器缓存条目（按 execution 记录）：求值结束时兜底释放
  /// 在途标记，异常路径也不会让条目永远停在「在途」状态。
  final Map<JsExecutionContext, List<JsInterpreterCacheEntry>> leases =
      <JsExecutionContext, List<JsInterpreterCacheEntry>>{};
}

/// 仅复制请求并收紧剩余超时；不重启、不重放，也不声称取消底层 socket。
class _ExecutionHttpClient implements SourceHttpClient {
  _ExecutionHttpClient(this.client, this.execution);

  final SourceHttpClient client;
  final JsExecutionContext execution;

  @override
  Future<SourceResponse> send(SourceRequest request) {
    return execution.guard(() {
      execution.checkActive();
      final remaining = execution.remaining;
      execution.checkActive();
      final timeout = request.timeout <= remaining
          ? request.timeout
          : remaining;
      return client.send(request.copyWith(timeout: timeout));
    });
  }

  @override
  void close() {} // 共享客户端由服务持有，单次执行不能关闭它。
}

/// 脱敏的错误元数据；缺少安全结构化位置时保持 null，不解析消息或栈补全。
class _SafeErrorMetadata {
  const _SafeErrorMetadata(this.errorType, this.scriptLine, this.scriptCol);

  final String errorType;
  final int? scriptLine;
  final int? scriptCol;
}

/// 模板转换结果：成功时 [code] 为可求值的顶层 JS 表达式，不支持时为 null。
class _TemplateConversion {
  const _TemplateConversion.ok(this.code);
  const _TemplateConversion.unsupported() : code = null;

  final String? code;
}

/// Cookie 桥校验后的来源三元组（scheme / 规范化 host / 有效端口）。
class _CookieOrigin {
  const _CookieOrigin(this.scheme, this.host, this.port);

  final String scheme;
  final String host;
  final int port;
}

/// 构造 Legado 书详页全局 `infoMap`：一个可读写属性的 JS 对象，附带 Map
/// 风格方法组与 no-op `save()` / `saveNow()`。
///
/// 每次求值新建一个对象：属性读写与方法只作用于本次求值内的那个对象，不回写
/// 宿主、也不跨求值保留。方法以不可枚举、不可写、不可配置定义，因此
/// `for..in`、`Object.keys`、`size()`、`isEmpty()`、`clear()` 与 `putAll`
/// 只看到脚本写入的数据属性。
///
/// 方法语义（当前实现策略，非 Legado 原文）：
/// - `get(key)`：取数据属性值，缺失返回 null；
/// - `put(key, value)`：写入并返回旧值（缺失为 null）；
/// - `set(key, value)`：写入并返回 null；
/// - `remove(key)`：删除并返回旧值（缺失为 null）；
/// - `putAll(obj)`：复制实参对象（JS 对象）的全部可枚举自有属性，返回 null；
/// - `containsKey(key)` / `containsValue(value)` / `isEmpty()` / `size()`：
///   只看可枚举自有数据属性；`containsValue` 按原始值相等或对象同一性比较；
/// - `clear()`：删除全部可枚举自有数据属性，返回 null；
/// - `save(...)` / `saveNow(...)`：no-op，接受至多 8 个任意实参并返回 null
///   （不写任何存储、不抛异常、不上报诊断、不回显参数原文）。
///
/// 键按 JS 属性键字符串化（字符串原样、数字/布尔按字面量）；对象键忽略。
JSObject _buildJsInfoMapGlobal() {
  final object = JSValueFactory.object();

  void defineMethod(
    String name,
    int expectedArgs,
    JSValue Function(List<JSValue> args) impl,
  ) {
    object.defineProperty(
      name,
      PropertyDescriptor(
        value: JSNativeFunction(
          functionName: name,
          expectedArgs: expectedArgs,
          nativeImpl: impl,
        ),
        writable: false,
        enumerable: false,
        configurable: false,
      ),
    );
  }

  List<String> dataKeys() => object.getPropertyNames(enumerableOnly: true);

  String? keyOf(JSValue? value) {
    if (value == null || value.isUndefined || value.isNull) return null;
    if (value is JSString) return value.value;
    if (value is JSBoolean) return value.value ? 'true' : 'false';
    if (value is JSNumber) {
      final number = value.value;
      if (!number.isFinite) return number.toString();
      if (number == number.truncateToDouble()) return number.toInt().toString();
      return number.toString();
    }
    return null;
  }

  defineMethod('get', 1, (args) {
    final key = keyOf(args.isEmpty ? null : args[0]);
    if (key == null || !dataKeys().contains(key)) {
      return JSValueFactory.nullValue();
    }
    return object.getProperty(key);
  });

  defineMethod('put', 2, (args) {
    final key = keyOf(args.isNotEmpty ? args[0] : null);
    if (key == null) return JSValueFactory.nullValue();
    final value = args.length > 1 ? args[1] : JSValueFactory.undefined();
    final had = dataKeys().contains(key);
    final previous = had
        ? object.getProperty(key)
        : JSValueFactory.nullValue();
    object.setProperty(key, value);
    return previous;
  });

  defineMethod('set', 2, (args) {
    final key = keyOf(args.isNotEmpty ? args[0] : null);
    if (key == null) return JSValueFactory.nullValue();
    final value = args.length > 1 ? args[1] : JSValueFactory.undefined();
    object.setProperty(key, value);
    return JSValueFactory.nullValue();
  });

  defineMethod('remove', 1, (args) {
    final key = keyOf(args.isEmpty ? null : args[0]);
    if (key == null || !dataKeys().contains(key)) {
      return JSValueFactory.nullValue();
    }
    final previous = object.getProperty(key);
    object.deleteProperty(key);
    return previous;
  });

  defineMethod('putAll', 1, (args) {
    final source = args.isEmpty ? null : args[0];
    if (source is JSObject) {
      for (final key in source.getPropertyNames(enumerableOnly: true)) {
        object.setProperty(key, source.getProperty(key));
      }
    }
    return JSValueFactory.nullValue();
  });

  defineMethod('containsKey', 1, (args) {
    final key = keyOf(args.isEmpty ? null : args[0]);
    return JSValueFactory.boolean(key != null && dataKeys().contains(key));
  });

  defineMethod('containsValue', 1, (args) {
    final target = args.isEmpty ? null : args[0];
    for (final key in dataKeys()) {
      if (_jsValueEquals(object.getProperty(key), target)) {
        return JSValueFactory.boolean(true);
      }
    }
    return JSValueFactory.boolean(false);
  });

  defineMethod(
    'isEmpty',
    0,
    (args) => JSValueFactory.boolean(dataKeys().isEmpty),
  );

  defineMethod(
    'size',
    0,
    (args) => JSValueFactory.number(dataKeys().length),
  );

  defineMethod('clear', 0, (args) {
    for (final key in dataKeys()) {
      object.deleteProperty(key);
    }
    return JSValueFactory.nullValue();
  });

  JSValue noOp(List<JSValue> args) => JSValueFactory.nullValue();
  defineMethod('save', 0, noOp);
  defineMethod('saveNow', 0, noOp);
  return object;
}

/// JS 值相等判定：`undefined` / `null` 按类型相等，对象按同一性，其余按原始值。
bool _jsValueEquals(JSValue left, JSValue? right) {
  if (right == null) return left.isUndefined;
  if (left.isUndefined || right.isUndefined) {
    return left.isUndefined && right.isUndefined;
  }
  if (left.isNull || right.isNull) return left.isNull && right.isNull;
  if (left is JSObject || right is JSObject) return identical(left, right);
  return left.primitiveValue == right.primitiveValue;
}

/// 构造 Legado 环境对象全局 `Env`：每次求值一个全新的可读写 JS 对象，属性写入
/// 只作用于本次求值内的那个对象（不回写宿主、不跨求值残留）。
///
/// 只读字段取自当前规则上下文：`bookSourceUrl`（真实书源地址，缺失回退内部
/// `sourceKey`）、`baseUrl`（当前页面地址）与 `sourceKey`（内部书源键）。
Map<String, dynamic> _buildJsEnvGlobal(RuleContext context) {
  return <String, dynamic>{
    'bookSourceUrl': context.sourceUrl ?? context.sourceKey ?? '',
    'baseUrl': context.baseUrl,
    'sourceKey': context.sourceKey ?? '',
  };
}

/// 取当前求值的 Cookie 请求头文本（供 Readori `cookieHeader` / `cookieString`）。
///
/// 优先读注入的 [store]（按当前页面地址，缺失用书源真实地址）；未注入 Cookie
/// 存储或未命中时回退规则上下文请求头里的 `Cookie`（大小写不敏感）。读取异常
/// 按空串处理，不把 Cookie 原文写入日志或诊断。
String _implicitCookieText(RuleContext context, CookieStore? store) {
  var text = '';
  if (store != null) {
    final pageUrl = context.baseUrl.trim();
    final sourceUrl = (context.sourceUrl ?? '').trim();
    final target = pageUrl.isNotEmpty ? pageUrl : sourceUrl;
    if (target.isNotEmpty) {
      try {
        text = store.getCookieHeader(target) ?? '';
      } catch (_) {
        text = '';
      }
    }
  }
  if (text.trim().isNotEmpty) return text;
  final headers = context.headers;
  if (headers == null) return '';
  for (final entry in headers.entries) {
    if (entry.key.trim().toLowerCase() != 'cookie') continue;
    return entry.value;
  }
  return '';
}
/// 构造 Legado 目录全局 `chapters`：按 [maxJsChapters] 截断并复制为 JS 数组
/// 可消费的只读快照副本。
///
/// 每项复制上下文中已投影的字段（解析器侧只公开 `index` / `title` / `url`）；
/// 新数组与新对象写入不回写宿主上下文，也不跨求值残留。
List<Map<String, dynamic>> _buildJsChaptersGlobal(RuleContext context) {
  final result = <Map<String, dynamic>>[];
  for (final chapter in context.chapters) {
    if (result.length >= maxJsChapters) break;
    result.add(<String, dynamic>{
      for (final entry in chapter.entries) entry.key: entry.value,
    });
  }
  return result;
}

/// 取 [RuleContext.variables] 同名键的 JS 全局文本值。
///
/// 与规则引擎 `@get:` / `{{}}` 模板的变量取值口径一致：字符串原样，数字/布尔
/// 用 `toString()`，其余按 JSON 编码；null 或无法编码时返回 [fallback]。
String _jsVariableText(Object? value, {String fallback = ''}) {
  if (value == null) return fallback;
  if (value is String) return value;
  if (value is num || value is bool) return value.toString();
  try {
    return jsonEncode(value);
  } catch (_) {
    return fallback;
  }
}

/// 构造通用 `java.toast(message)` / `java.longToast(message)` 桥。
///
/// 只接受单个字符串实参：非字符串或缺少实参时静默返回 null，不上报诊断、
/// 不回显消息原文；[onToast] 为 null 时为 no-op（配合 [enableToast] 使用）。
/// `longToast` 以 `long: true` 调用回调，`toast` 以 `long: false` 调用。
Map<String, dynamic> buildJsToastBridge({
  required void Function(String message, {bool? long})? onToast,
}) {
  dynamic toast([dynamic message]) {
    _deliverJsToast(onToast, message, long: false);
    return null;
  }

  dynamic longToast([dynamic message]) {
    _deliverJsToast(onToast, message, long: true);
    return null;
  }

  return <String, dynamic>{'toast': toast, 'longToast': longToast};
}

/// 把单条字符串消息交给 toast 回调；非字符串静默丢弃，回调异常不影响求值。
void _deliverJsToast(
  void Function(String message, {bool? long})? onToast,
  dynamic message, {
  required bool long,
}) {
  if (onToast == null || message is! String) return;
  try {
    onToast(message, long: long);
  } catch (_) {
    // 回调异常不改变脚本求值结果。
  }
}
