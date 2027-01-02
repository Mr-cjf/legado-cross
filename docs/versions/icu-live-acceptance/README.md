# icu-live-acceptance：Icu 书源真实联网验收与解析 / JS 宿主能力缺口修复

| 字段 | 内容 |
| --- | --- |
| 需求标识 | icu-live-acceptance |
| 需求名称 | 以真实 Icu 书源做六阶段端到端联网验收，并修复验收暴露的解析与 JS 宿主能力缺口 |
| 绑定功能分支 | dsh-52f927f3-cd6e |
| 目标合并分支 | main |
| 需求状态 | 已合并（PR #8 合并 `03bfb8c`）并随 `1.0.9+10` 发布 `preview-394d901`（CI run `52793976920` success）、随 `1.0.10+11` 发布 `preview-14d0a2d`（Release id `504791307`，CI run `52881793405` success）、随 `1.0.11+12` 发布 `preview-614359c`（Release id `504949615`，CI run `52904338593` success）、随 `1.0.12+13` 发布 `preview-8204dcb`（Release id `505013103`，CI run `52916314224` success）、随 `1.0.14+15` 发布 `preview-c6af740`（Release id `505462488`，CI run `52978797981` success）、随 `1.0.15+16` 发布 `preview-cb0aa73`（Release id `505685044`，CI run `53011760048` success）、随 `1.0.16+17` 发布 `preview-3356371`（Release id `505821074`，CI run `53034363454` success）、随 `1.0.16+17` 再次发布 `preview-d0b1b26`（Release id `505825344`，CI run `53034589886` success）、随 `1.0.18+19` 发布 `preview-d21be94`（Release id `505968996`，CI run `53060153620` success）、随 1.0.19 正式版发布 `v1.0.19`（Release id `506085881`，CI run `53080525990` success）、随 1.0.20 正式版发布 `v1.0.20`（Release id `506167309`，CI run `53094088095` success）、随 1.0.21 正式版发布 `v1.0.21`（Release id `506237318`，CI run `53105013390` success）、随 1.0.22 正式版发布 `v1.0.22`（Release id `506273759`，CI run `53111062068` success）、随 1.0.23 正式版发布 `v1.0.23`（Release id `506320541`，CI run `53113259258` success）、随 1.0.24 正式版发布 `v1.0.24`（Release id `506363461`，CI run `53124558788` success）、随 1.0.25 正式版发布 `v1.0.25`（Release id `506371570`，CI run `53126681760` success）、随 1.0.26 正式版发布 `v1.0.26`（Release id `506426340`，CI run `53133055654` success）、随 1.0.27 正式版发布 `v1.0.27`（Release id `506479327`，CI run `53140750291` success）、随 1.0.28 正式版发布 `v1.0.28`（Release id `506527823`，CI run `53146718686` success）、随 1.0.31 正式版发布 `v1.0.31`（Release id `506710486`，CI run `53171244145` success）、随 1.0.32 正式版发布 `v1.0.32`（Release id `506786881`，CI run `53181990315` success）、随 1.0.33 正式版发布 `v1.0.33`（Release id `506847895`，CI run `53189321433` success）、随 1.0.34 正式版发布 `v1.0.34`（Release id `506922892`，CI run `53199703599` success）、随 1.0.35 正式版发布 `v1.0.35`（Release id `506951514`，CI run `53203631059` success）、随 1.0.36 正式版发布 `v1.0.36`（Release id `507199330`，CI run `53241956547` success）、随 1.0.37 正式版发布 `v1.0.37`（Release id `507242528`，CI run `53247661896` success）、随 1.0.38 正式版发布 `v1.0.38`（Release id `507269209`，CI run `53251923404` success）、随 1.0.39 正式版发布 `v1.0.39`（Release id `507308877`，CI run `53257951230` success）、随 1.0.40 正式版发布 `v1.0.40`（Release id `507322968`，CI run `53260675920` success）、随 1.0.41 正式版发布 `v1.0.41`（Release id `507473484`，CI run `53279989686` success）、随 1.0.42 正式版发布 `v1.0.42`（Release id `507494887`，CI run `53284487389` success）、随 1.0.43 正式版发布 `v1.0.43`（Release id `507517458`，CI run `53286865540` success）、随 1.0.44 正式版发布 `v1.0.44`（Release id `507562391`，CI run `53292728755` success）；真机验收未做 |
| 创建日期 | 2026-12-30 |
| 更新日期 | 2027-01-01（含 1.0.9+10 发布记录回写、真机反馈修复与 1.0.10+11 升版及发布记录回写、1.0.11+12 升版及发布记录回写、1.0.12+13 升版及发布记录回写、1.0.14+15 升版及发布记录回写、1.0.15+16 升版及发布记录回写、1.0.16+17 升版及发布记录回写、1.0.16+17 再次发布（preview-d0b1b26）及发布记录回写、1.0.18+19 发布记录回写、1.0.19 正式版（`v1.0.19`）发布记录回写、1.0.20 正式版（`v1.0.20`）发布记录回写、1.0.21 正式版（`v1.0.21`）发布记录回写、1.0.22 正式版（`v1.0.22`）发布记录回写、1.0.23 正式版（`v1.0.23`）发布记录回写、1.0.24 正式版（`v1.0.24`）发布记录回写、1.0.25 正式版（`v1.0.25`）发布记录回写、1.0.26 正式版（`v1.0.26`）发布记录回写、1.0.27 正式版（`v1.0.27`）发布记录回写、1.0.28 正式版（`v1.0.28`）发布记录回写、1.0.31 正式版（`v1.0.31`）发布记录回写、1.0.32 正式版（`v1.0.32`）发布记录回写、1.0.33 正式版（`v1.0.33`）发布记录回写、1.0.34 正式版（`v1.0.34`）发布记录回写、1.0.35 正式版（`v1.0.35`）发布记录回写、1.0.36 正式版（`v1.0.36`）发布记录回写、1.0.37 正式版（`v1.0.37`）发布记录回写、1.0.38 正式版（`v1.0.38`）发布记录回写、1.0.39 正式版（`v1.0.39`）发布记录回写）；2027-01-02 追加发现书源按需加载改造说明与验收点、1.0.40 正式版（`v1.0.40`）发布记录回写、1.0.41 正式版（`v1.0.41`）发布记录回写、1.0.42 正式版（`v1.0.42`）发布记录回写、1.0.43 正式版（`v1.0.43`）发布记录回写、1.0.44 正式版（`v1.0.44`）发布记录回写） |

## 背景与目标

离线单测与夹具无法覆盖真实书源的规则写法。本轮以一份真实 Icu 书源（`bookSourceUrl` 为该站真实地址；书源 JSON 不入版本库）为对象，用纯 Dart harness 跑通 Legado 兼容引擎（`SourceParser` + `default_rule_engine` + 纯 Dart `js_interpreter` 执行器）的完整链路：发现分类 → 发现→书单 → 搜索 → 详情 → 目录 → 正文，并覆盖跨阶段传输重试。

验收过程中暴露的失败全部定位到引擎能力缺口，而非书源规则本身：列表规则的 `&&` 合并语义、旧式同步 `java.connect` 写法的自动 `await`、发现阶段误用 `checkKeyWord`、`ruleBookInfo` 缺少 `book` 上下文、文字源 `imageStyle=FULL` 的图文块路径、JS 传输失败的诊断归类。第二轮整改继续补齐第一轮记录为「未实现/限制」的两处 JS 宿主缺口：`loginCheckJs` 接入响应流程与 `result.body()`/`result.url()` 信封通道，`java.connect` 等网络桥继承书源请求头（含 UA）、透传 `enabledCookieJar` 并支持逐跳安全 3xx。两轮修复均补回归用例，同步能力矩阵与验收证据，使真实书源可以端到端取到内容。

## 交付范围

- **规则引擎 `&&`（列表容器）**：列表容器上下文（`bookList` / `chapterList` / `init` 等）按分支出现顺序追加，各分支命中的容器条目独立成项；标量上下文保持 `first` 拼接与 `all` 按索引合并。
- **旧式同步写法自动 `await`**：允许「前置顶层语句 + 末尾同步 IIFE」（如 `java.longToast(...); (function(){...})();`）被改写为 async/await 形态。
- **`checkKeyWord` 仅搜索阶段生效**：`ruleExplore` 为空整条回退 `ruleSearch` 的发现路径不再执行 `checkKeyWord` 过滤。
- **`ruleBookInfo` 的 `book` 上下文**：`SourceParser.bookInfo` 新增可选只读 `book` 快照参数并透传进本阶段规则求值；`buildJsBookBridge` 补 `coverUrl`（同样剥离 URL userinfo 凭据）。
- **`imageStyle=FULL` 的图文块**：文字源（`bookSourceType=0`）在 `imageStyle` 显式为 `FULL` 且提取值确实含 `<img` 标签时也走图文块路径，产出 `ContentResult.blocks`。
- **JS 传输失败归类**：传输层失败（连接重置、网络中断）抛出 `JsHttpTransportException`（实现 `JsAsyncHostCodedError`，对外错误码 `E_HTTP`），上层据此按可重试的网络/HTTP 错误处理；安全校验拒绝仍归 `E_JS_EXCEPTION`。
- **`loginCheckJs` 接入响应流程（第二轮）**：HTTP 成功响应之后、`bodyJs` / `webView` 之前执行一次；脚本以 Legado 形态拿到 `{body, url}` 响应对象（`result.body()` / `result.url()` 由 token 级改写为属性访问），返回字符串或新响应对象经 JSON 信封回写正文 / URL / 状态码等字段，异常与能力缺失降级为原响应。
- **`java.connect` 等网络桥补齐（第二轮）**：继承书源静态请求头（含 `User-Agent`，与公开白名单取交集，敏感头与非法值静默剔除）、透传书源 `enabledCookieJar`、逐跳安全 3xx（301/302/303/307/308，最多 5 跳，每跳重做同源与公网校验并共用超时与请求预算）。
- **文档与证据**：同步 `docs/compat/legado-capability-matrix.md`、新增验收证据入口 `docs/evidence/icu-live-acceptance/README.md` 与本需求文档。

明确排除：不改书源数据格式、不为站点或书源写特例；未实现宿主能力不静默成功；真实书源 JSON、抓取样本与 `/tmp` 下 harness 脚本不入版本库（证据保留在仓库外 handoff 目录）；本轮不做真机验收与发布（版本号与发版准备见阶段成果）。

## 功能与行为

### 列表容器 `&&` 合并

- `_evalAnd` 先判断是否处于列表容器上下文（由 `RuleContext.cssElementAsHtml` / `xpathElementAsXml` 标记，解析层对容器字段置真）。为真时按分支顺序追加所有非空条目（对应 Legado `getElements` 语义），搜索书单两个容器的 `&&` 由 14+24 合并为 38 条。
- 标量字段上下文（`name`、`author` 等）该标记为 false，保持原有 `first` 拼接与 `all` 按索引合并，行为不变。

### 旧式同步写法自动 `await`

- `adaptLegacyHostExpression` 把 `java.connect(...)` / `java.startBrowserAwait(...)` 的同步写法改写为 `await` 形态；本次放宽「同步 IIFE 必须是最后一个顶层表达式语句」的形态：`(` 只能在脚本开头或紧跟前一条顶层语句的分号之后，尾部可有可无分号，嵌套非 async 函数仍 fail-closed 不改写。
- 修复前该形态在 `exploreUrl` 上表现为 `[object Object]` 与 `invalidFormat`；修复后前置语句 + 同步 IIFE 能正确取得 `java.connect(...).getBody()` 的结果。

### `checkKeyWord` 仅搜索生效

- `_parseBookList` 新增必填参数 `applyCheckKeyWord`：`search()` 传 `true`（不匹配条目被过滤，全部不匹配抛 `emptyResult`），`exploreBooks()` 传 `false`——即使 `ruleExplore.bookList` 为空整条回退 `ruleSearch`，发现阶段也不执行该过滤（与 Legado 语义一致）。搜索页 38 条中 1 条按 `checkKeyWord` 语义过滤，得到 37 条。

### `ruleBookInfo` 的 `book` 上下文

- `SourceParser.bookInfo(..., book:)` 接收调用方从真实解析产物构建的只读书籍快照并透传进本阶段每个 `RuleContext`，供 `{{book.name}}` / `{{book.coverUrl}}` 等规则读取；未传且 `fallbackName` 非空时退化为最小 `{name}` 投影，否则保持 null（旧行为）。
- `buildJsBookBridge` 的只读 `book` 快照新增 `coverUrl`，与 `bookUrl` / `tocUrl` 同规则剥离 URL 内嵌 userinfo 凭据；不新增任何写回成员。

### `imageStyle=FULL` 的图文块

- `parseContentImageStyle` 结果显式为 `FULL` 且提取的正文值（含 `subContent`）确实包含 `<img` 时，`bookSourceType=0` 的文字源也进入图文块路径并保留图片块；图片块判定（`hasImages`）同步接受该组合。
- 未配置 `imageStyle`、其它取值，或提取值不含图片标签时，文字源行为完全不变（仍走原有文本提取、清洗与替换路径）。

### JS 传输失败归类

- `JsHttpBridge` 在传输层抛出 `JsHttpTransportException`：`code` 为 `RuleDiagnosticCode.http`，`toString` 仍为既有 `JsHttpBridgeException(transport_failed)` 文案；经 `JsAsyncHost` 归类后不再是 `E_JS_EXCEPTION`，`parseExploreUrlAsync` 等上层可识别为可重试的 HTTP 解析异常。
- 安全校验拒绝（跨源、非公网、重定向、请求头等）仍抛 `JsHttpBridgeException`，归类保持 `E_JS_EXCEPTION` 不变。

### `loginCheckJs` 接入响应流程（第二轮）

- `SourceParser` 在 HTTP 成功响应之后、`bodyJs` / `webView` 处理之前执行一次 `loginCheckJs`（`_applyLoginCheckJs`）：脚本全局 `result` 为 `{body, url}`，`body` 初值为响应正文、`url` 初值为最终响应地址；`result.body()` / `result.url()` 由 `login_check_js.dart` 做 token 级改写为属性访问（跳过字符串、模板字面量、注释与正则字面量）。
- 信封通道：脚本返回字符串只替换正文（`kind: text`）；把 `result` 换成带 `body`/`url` 的新响应对象（如 `java.connect(url)` 的返回值）时回写正文与 URL，并在存在时回写 `statusCode` / `contentType` / `charset`（`kind: response`）；未修改时保持原响应（`kind: original`）。回写后的响应不再携带原始 `bodyBytes` 与 `setCookieHeaders`。
- 降级语义：未注入 JS 引擎、脚本抛异常、无结果或信封非法一律返回原响应、不中断解析；登录流程（`loginUrl` / `loginUi`）仍未实现。

### `java.connect` 继承书源请求头 / Cookie 开关 / 逐跳 3xx（第二轮）

- 书源静态请求头（`RuleContext.sourceHeaders`，含 `User-Agent`）经 `java.connect` / `java.ajax` / `java.get` / `java.post` 继承，与公开白名单（`accept` / `accept-language` / `cache-control` / `content-type` / `pragma` / `user-agent`）取交集；白名单外的公开头（`Accept-Encoding` / `Referer` 等）、敏感头（`Cookie` / `Authorization` / `Proxy-*` 等）与含控制字符/超长值静默剔除、绝不外发；`get` / `post` 的显式请求头仍按白名单校验并大小写不敏感覆盖同名书源头。
- 书源 `enabledCookieJar` 经 `RuleContext.sourceEnabledCookieJar` 透传到每一跳 `SourceRequest.enabledCookieJar`：true 时保存响应 `Set-Cookie`，false 时不保存但仍附带已有 Cookie。
- 底层仍强制 `followRedirects:false`，3xx 由桥接层逐跳处理：仅 301/302/303/307/308 且带合法 `Location` 时跟随（最多 5 跳；303 改 GET 并丢弃请求体，301/302/303 不再重发请求体，307/308 保留方法与请求体），每跳重做同源、全 DNS 公网校验与 IP 固定并共用同一超时与请求预算；循环、304、无 `Location`、跨协议/主机/端口、userinfo 与私网跳转一律拒绝。

## 阶段成果

### 2026-12-30 真实联网验收（工作树基线 `cc2d657`）

- 六阶段全部通过（传输重试项在重试内成功）：
  - 发现分类 `exploreUrl`：57 条（55 链接 + 2 分组头）。
  - 发现→书单 `exploreBooks`：分类路径下返回 3 条漫画结果。
  - 搜索 `searchUrl` + `ruleSearch`：37 条（页面 38 条，1 条按 `checkKeyWord` 语义过滤）。
  - 详情 `ruleBookInfo`：书名 / 封面 / 分类 / 最新章节 / 简介 / 目录链接均正确。
  - 目录 `ruleToc`：128 章，`isComplete=true`。
  - 正文 `ruleContent`：`blocks=25`、`imageBlocks=25`（`imageStyle=FULL`，`data-original`）。
  - 跨阶段传输重试：TLS reset → `E_HTTP` 重试后成功（期间一次 run 曾连续 11 次 reset 失败，后续轮次成功）。
- 离线验证：`flutter test` 全量 `+3053 ~8: All tests passed!`；`flutter analyze` `No issues found!`。
- 能力矩阵 `docs/compat/legado-capability-matrix.md` 同步 9 行（`ruleExplore`、`ruleBookInfo`、`checkKeyWord`、`imageStyle`、`&&` 合并、JS 全局变量、`java.*` 网络请求、发现流水线、图片显示模式）。
- 证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)；完整证据包在仓库外 `/root/workspace/handoff/icu-acceptance/`（多轮 live 日志 run4~run7、全量测试与静态分析日志、纯 Dart harness 源码、书源快照、`changes.diff`、`REPORT.md`、`SHA256SUMS.txt`），不入版本库。

### 2026-12-30 第二轮整改与最终验证（工作树基线 `a0237fa`）

- 补齐两处 JS 宿主缺口：`loginCheckJs` 接入响应流程 + `result.body()`/`result.url()` 信封通道；`java.connect` 等网络桥继承书源请求头（含 UA）/ 透传 `enabledCookieJar` / 逐跳安全 3xx。新增测试 `apps/reader/test/core/parser/login_check_js_test.dart`（8 项）与 `apps/reader/test/core/engine/js_http_bridge_source_gaps_test.dart`（18 项）。
- 离线验证：`flutter test --no-pub` 全量 `+3079 ~8: All tests passed!`（0 失败、8 跳过）；`flutter analyze --no-pub` `No issues found!`。
- 真实联网 run8（最终轮）：五步全部成功——发现分类 57 条（第 4 次尝试成功）、搜索 37 条（第 5 次尝试成功）、详情字段正确、目录 128 章 `isComplete=true`、正文 `blocks=25` / `imageBlocks=25`（`imageStyle=FULL`）；`exploreBooks` 成功（分类路径下 3 条漫画结果）。
- run8-try1（同轮首次运行）：`exploreUrl` 因站点风控（脚本检测到 `easy_slider_html` / `安全验证` 并调用 `java.startBrowserAwait`，纯 Dart harness 无 Android WebView 宿主）失败，诊断 `E_JS_EXCEPTION`；重试轮 run8 未触发风控并成功。
- 能力矩阵 `docs/compat/legado-capability-matrix.md` 同步 5 行（`loginCheckJs` 由「仅模型」改为「已实现」、`enabledCookieJar` 补网络桥透传、`java.*` 网络请求行补第二轮三项能力、`java.*` 日志/UI 行补 `startBrowserAwait` 实测记录）并更新状态统计（已实现 93 / 仅模型 16，合计 165 不变）。
- 证据包新增：`final4-all-tests.log`、`final4-analyze.log`、`live-icu-run8.log`、`live-icu-run8-explore-books.log`、`live-icu-run8-try1.log`，以及 `login_check_js.dart`、`login_check_js_test.dart`、`js_http_bridge_source_gaps_test.dart` 三份源码；`changes.diff` 与 `REPORT.md` 重建。

### 提交与 PR

- 分支 `dsh-52f927f3-cd6e`，基线 `origin/main` = `cc2d657`；PR #8 已合并入 `main`（merge 提交 `03bfb8c`，2026-12-30T16:30:57Z）。
- 发版准备分支 `feat/icu-acceptance-followup`（基于 `origin/main` `03bfb8c`）：应用版本号 `1.0.8+9` → `1.0.9+10`，只改 `apps/reader/pubspec.yaml` 的 `version` 与本需求文档、需求索引状态；提交后推送并开 PR，实际结果以 PR 记录为准。

### 2026-12-31 发布记录（1.0.9+10 / preview-394d901）

- 预发布 [preview-394d901](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-394d901)（`墨读 1.0.9 试用版`，prerelease，Release id `504265132`）已创建，代码基线 `394d9018`；构建 CI run [`52793976920`](https://github.com/Mr-cjf/legado-cross/actions/runs/52793976920) 为 `success`（`main` push，head `394d9018`）。
- 三资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致）：
  - `legado-cross-android.apk`（104730396 B）：`7897f690c2048574e4b3f3ce3bd05e8d1b1f3d98ab092e70155a7a3419c72714`
  - `legado-cross-windows-x64.zip`（16692893 B）：`8a54aab4407e1a30d1cba2853c06899e1e039422366a49c5376d2d13f8966c28`
  - `SHA256SUMS.txt`（186 B）：`57318e807a85af3bbd0885e630e55a1aa5621462b0120720b310b8b0ac237e79`
- 发版后回写已同步：`updates/preview.json`（仅保留 `preview-394d901` 一条与三项资产，body 与 Release 一致）、`README.md`（下载入口 / 版本说明 / 校验和链接切到 `preview-394d901`，补 `preview-3362b4f`（1.0.8+9）可直接覆盖升级）、`docs/windows-install.md`（适用范围、代码基线 `394d9018` 与 SHA256SUMS 链接）、`docs/versions/README.md` 本需求索引状态、本文档发布记录。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-394d901/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2026-12-31 发布记录（1.0.10+11 / preview-14d0a2d）

- 预发布 [preview-14d0a2d](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-14d0a2d)（`墨读 1.0.10 试用版`，prerelease，Release id `504791307`）已创建，代码基线 `14d0a2d8`；构建 CI run [`52881793405`](https://github.com/Mr-cjf/legado-cross/actions/runs/52881793405) 为 `success`（`main` push，head `14d0a2d8`）。
- 三资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致）：
  - `legado-cross-android.apk`（104795932 B）：`239ec16a9ae87068a21850df6821bc24cb14ba75a6fdb85ca9b979f8f7b878d7`
  - `legado-cross-windows-x64.zip`（16716542 B）：`305926f9c19ed1609e9a54acad82562043607f249761b576c83acab863fa3028`
  - `SHA256SUMS.txt`（186 B）：`3c93533723a7c1d4754b8c48b84420c8037d27634b6481f1a032b8239fa4b0c9`
- 发版后回写已同步：`updates/preview.json`（仅保留 `preview-14d0a2d` 一条与三项资产，body 与 Release 一致）、`README.md`（下载入口 / 版本说明 / 校验和链接切到 `preview-14d0a2d`，当前试用版标注 1.0.10+11，补 `preview-394d901`（1.0.9+10）可直接覆盖升级）、`docs/windows-install.md`（适用范围、代码基线 `14d0a2d8` 与 SHA256SUMS 链接）、`docs/versions/README.md` 本需求索引状态、本文档发布记录。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-14d0a2d/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2026-12-31 发布记录（1.0.11+12 / preview-614359c）

- 预发布 [preview-614359c](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-614359c)（`墨读 1.0.11 试用版`，prerelease，Release id `504949615`）已创建，代码基线 `614359ce`；构建 CI run [`52904338593`](https://github.com/Mr-cjf/legado-cross/actions/runs/52904338593) 为 `success`（`main` push，head `614359ce`）。
- 三资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致）：
  - `legado-cross-android.apk`（104836892 B）：`76e563646167ff3540a82e881b710af7f021c08eb567ac751833f0adffa3f278`
  - `legado-cross-windows-x64.zip`（16729027 B）：`6d0392311af77953b1ffd8f313fb1272738112f1a7d28b4eec7400d73b2ad5f8`
  - `SHA256SUMS.txt`（186 B）：`f31852be51ffc921f3cff4d144fe4d72f39e1144c593535e768a3f06ef28bfa0`
- 发版后回写已同步：`updates/preview.json`（仅保留 `preview-614359c` 一条与三项资产，body 与 Release 一致）、`README.md`（下载入口 / 版本说明 / 校验和链接切到 `preview-614359c`，当前试用版标注 1.0.11+12，补 `preview-14d0a2d`（1.0.10+11）可直接覆盖升级）、`docs/windows-install.md`（适用范围、代码基线 `614359ce` 与 SHA256SUMS 链接）、`docs/versions/README.md` 本需求索引状态、本文档发布记录。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-614359c/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2026-12-31 发布记录（1.0.12+13 / preview-8204dcb）

- 预发布 [preview-8204dcb](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-8204dcb)（`墨读 1.0.12 试用版`，prerelease，Release id `505013103`）已创建，代码基线 `8204dcbd`；构建 CI run [`52916314224`](https://github.com/Mr-cjf/legado-cross/actions/runs/52916314224) 为 `success`（`main` push，head `8204dcbd`）。
- 三资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致）：
  - `legado-cross-android.apk`（104836892 B）：`e147543942118bf1bdcc5a105375f9625085daa04cb9deffc5a0e9ba7a5ac39e`
  - `legado-cross-windows-x64.zip`（16726099 B）：`1a30abf2f988a89194412cf9c9c09034e821363194172c494c9cf366dd64906c`
  - `SHA256SUMS.txt`（186 B）：`cf44f49ab418a6a2f067ef97fb9f84adca25e253682ed08c02dd89247d8f9eae`
- 发版后回写已同步：`updates/preview.json`（仅保留 `preview-8204dcb` 一条与三项资产，body 与 Release 一致）、`README.md`（下载入口 / 版本说明 / 校验和链接切到 `preview-8204dcb`，当前试用版标注 1.0.12+13，补 `preview-614359c`（1.0.11+12）可直接覆盖升级）、`docs/windows-install.md`（适用范围、代码基线 `8204dcbd` 与 SHA256SUMS 链接）、`docs/versions/README.md` 本需求索引状态、本文档发布记录。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-8204dcb/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2026-12-31 发布记录（1.0.14+15 / preview-c6af740）

- 预发布 [preview-c6af740](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-c6af740)（`映想 1.0.14 试用版`，prerelease，Release id `505462488`）已创建，代码基线 `c6af740f`；构建 CI run [`52978797981`](https://github.com/Mr-cjf/legado-cross/actions/runs/52978797981) 为 `success`（`main` push，head `c6af740f`）。
- 三资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致）：
  - `legado-cross-android.apk`（105059588 B）：`b34ec4e1a505c6c3736f324cf16aab355ec3cd94ee4bdbb922cdc6eb57777d1e`
  - `legado-cross-windows-x64.zip`（16741805 B）：`abf1c359cbaa598bbb3e5dd610741c32599f54be5eba41fe824c04dd601a413c`
  - `SHA256SUMS.txt`（186 B）：`3bd8e640707dc00d391512f644a56b23d0f0f0a9531c0ab70eb6fa67aec69030`
- 发版后回写已同步：`updates/preview.json`（仅保留 `preview-c6af740` 一条与三项资产，body 与 Release 一致）、`README.md`（下载入口 / 版本说明 / 校验和链接切到 `preview-c6af740`，当前试用版标注 1.0.14+15，补 `preview-e231a17`（1.0.13+14）可直接覆盖升级）、`docs/windows-install.md`（适用范围、代码基线 `c6af740` 与 SHA256SUMS 链接）、`docs/versions/README.md` 本需求索引状态、本文档发布记录。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-c6af740/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2026-12-31 发布记录（1.0.15+16 / preview-cb0aa73）

- 预发布 [preview-cb0aa73](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-cb0aa73)（`映想 1.0.15 试用版`，prerelease，Release id `505685044`）已创建，代码基线 `cb0aa737`；构建 CI run [`53011760048`](https://github.com/Mr-cjf/legado-cross/actions/runs/53011760048) 为 `success`（`main` push，head `cb0aa737`）。
- 三资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致）：
  - `legado-cross-android.apk`（105223428 B）：`b637911eb414d65fa71b0ecbdfc022dad3826a35be0b18fb6244e5f642a3dbd6`
  - `legado-cross-windows-x64.zip`（16813978 B）：`c900172bb9d34617b84adaa7541c76cb1d5c6166f016b4097dafe5979810de65`
  - `SHA256SUMS.txt`（186 B）：`d2d87f504b9c0c016103e26be101bcee1c4014df35acfadbc3c169dab32904e2`
- 发版后回写已同步：`updates/preview.json`（仅保留 `preview-cb0aa73` 一条与三项资产，body 与 Release 一致）、`README.md`（下载入口 / 版本说明 / 校验和链接切到 `preview-cb0aa73`，当前试用版标注 1.0.15+16，补 `preview-c6af740`（1.0.14+15）可直接覆盖升级）、`docs/windows-install.md`（适用范围、代码基线 `cb0aa73` 与 SHA256SUMS 链接）、`docs/versions/README.md` 本需求索引状态、本文档发布记录。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-cb0aa73/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2026-12-31 发布记录（1.0.16+17 / preview-3356371）

- 预发布 [preview-3356371](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-3356371)（`映想 1.0.16 试用版`，prerelease，Release id `505821074`）已创建，代码基线 `33563717`；构建 CI run [`53034363454`](https://github.com/Mr-cjf/legado-cross/actions/runs/53034363454) 为 `success`（`main` push，head `33563717`，PR #27 合并提交）。
- 五资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版起新增 macOS / Linux 发行包）：
  - `legado-cross-android.apk`（105391364 B）：`507c54267ca9ae2fb209ad2482848664cab20903e2878894724485d9db970bc7`
  - `legado-cross-windows-x64.zip`（16898955 B）：`7cd9599fd3a79593d15d829a71f07b65b47713a1eb7d5f00b9475119a8e47e31`
  - `legado-cross-linux-x64.tar.gz`（14343483 B）：`f82858c876cb8a4e809e53cbf125f5f86d5553a66f272fbafd43fa0d85232a81`
  - `legado-cross-macos-universal.zip`（27395736 B）：`391d18a8c2d8d8901081a4684efd161f80a967754d3294bc279dc5e01490ea26`
  - `SHA256SUMS.txt`（381 B）：`3be35cdb9932e48e749174b71a41bebba03896dadcb5f9c0755cd466ecf571b6`
- 本版内容与验证：阅读页正文显示原始 HTML 标签修复（PR #27，merge `33563717`）与后台下载 / 自动检查 / 失败自动重试及应用内更新链路（PR #26，merge `b306b7de`）；`flutter test` 3660 通过 / 14 跳过 / 0 失败、`flutter analyze` 无 issue（与 Release body 一致）。
- 发版后回写已同步：`updates/preview.json`（仅保留 `preview-3356371` 一条与五项资产，body 与 Release 一致）、`README.md`（下载入口 / 版本说明 / 校验和链接切到 `preview-3356371`，当前试用版标注 1.0.16+17，补 `preview-cb0aa73`（1.0.15+16）可直接覆盖升级，并补 macOS / Linux 下载入口）、`docs/windows-install.md`（适用范围、代码基线 `33563717` 与 SHA256SUMS 链接）、`docs/versions/README.md` 本需求索引状态、本文档发布记录。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-3356371/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2026-12-31 发布记录（1.0.16+17 再次发布 / preview-d0b1b26）

- 预发布 [preview-d0b1b26](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-d0b1b26)（`映想 1.0.16 试用版`，prerelease，Release id `505825344`）已创建，代码基线 `d0b1b263`（PR #28 合并 `d0b1b263ec1709ab4f2f238bfefa64482bd95755`）；构建 CI run [`53034589886`](https://github.com/Mr-cjf/legado-cross/actions/runs/53034589886) success（main，14 job 全部成功或 skipped）。
- 三资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版未上传 macOS / Linux 发行包）：
  - `legado-cross-android.apk`（105440516 B）：`65f25b401d2444e647bcdacb0c6114bc3e522891eb7e0370c120c4b5a810f37c`
  - `legado-cross-windows-x64.zip`（16911673 B）：`91c55225739d7f6c7e59860c9cc251ff81039cba9c3666ecf92a6f9daf63397c`
  - `SHA256SUMS.txt`（186 B）：`014c5b56524ff75bcb2c16cf331897c11733a89d6159e226a59dbfa23c0fe739`
- 本版内容与验证：在 1.0.16+17 既有内容（正文 HTML 标签修复 PR #27、后台下载 / 自动检查 / 失败自动重试 PR #26）之上，追加发现书单多段打点、主线程停顿监测与主要页面下拉强制刷新（PR #28，提交 `d56d61f`）；`flutter test` 3399 通过 / 9 跳过 / 0 失败、`flutter analyze` 无 issue（与 Release body 一致）；APK 签名证书 SHA-256 `b0579983c42ab2769e3e429172eb0fb58d12ea48446196b7f39117740056c3ec`（沿用同一正式签名证书）。
- 发版后回写已同步：`updates/preview.json`（仅保留 `preview-d0b1b26` 一条与三项资产，body 与 Release 一致）、`README.md`（下载入口 / 版本说明 / 校验和链接切到 `preview-d0b1b26`，当前试用版标注 1.0.16+17，`preview-cb0aa73`（1.0.15+16）可直接覆盖升级）、`docs/windows-install.md`（适用范围、代码基线 `d0b1b263` 与 SHA256SUMS 链接）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-d0b1b26/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.18+19 / preview-d21be94）

- 预发布 [preview-d21be94](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-d21be94)（`映想 1.0.18 试用版`，prerelease，Release id `505968996`）已创建，代码基线 `d21be949`（PR #37 合并 `d21be949093d0ffba9338b94f1bcf6fd7639d6ec`）；构建 CI run [`53060153620`](https://github.com/Mr-cjf/legado-cross/actions/runs/53060153620) success（main，14 job 全部成功或 skipped）。
- 三资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版未上传 macOS / Linux 发行包）：
  - `legado-cross-android.apk`（106576612 B）：`accff3d6c90d7e69da30905ebe7c121db65fd3f9d969b40a8c34a99a4b4c0545`
  - `legado-cross-windows-x64.zip`（17428813 B）：`7cdfbcc87ab8e8c237cb681652f3b4f76da325f2800c46f2d072eaf19a3ca66a`
  - `SHA256SUMS.txt`（186 B）：`a5b3836346973d2c5e2eacbbf14ba2cd60b3dab83da64310f50fe2bd6359cb4c4`
- 本版内容与验证：只修「联网时卡死 20 秒以上」这一个已定位并复现的卡顿根因——`LoggingSourceHttpClient._record` → `HttpLogEntry` → `http_log_sanitizer.dart` 的 `sanitizeBody` 对完整响应 body 先跑 3 个正则脱敏、最后才截断到 8192 字节，全程同步跑在主 isolate；修复改为先 `truncateUtf8(body, maxBodyBytes * 4)` → `redactBody` → 再截断，`RegExp(r'[_\-\s]')` 提为 `static final`，`_isSensitiveName` 加便宜剪枝，`http_log_entry.dart` 的 `_sanitizeError` 同样先截断到 32KiB（提交 `3745fe1`；版本号提交 `fe95920`）；`_record` 前后加 mark、`限速等待` mark 提前并按 phase 区分文案；新增 1MB HTML body 回归用例（实测 71ms，断言 < 500ms 且脱敏截断后不超过 8KiB）；`flutter test --no-pub` 3856 通过 / 14 跳过 / 0 失败、`flutter analyze --no-pub` 无 issue（与 Release body 一致）；APK 签名证书 SHA-256 `b0579983c42ab2769e3e429172eb0fb58d12ea48446196b7f39117740056c3ec`（沿用同一正式签名证书）。
- 发版后回写已同步：`updates/preview.json`（仅保留 `preview-d21be94` 一条与三项资产，body 与 Release 一致）、`README.md`（下载入口 / 版本说明 / 校验和链接切到 `preview-d21be94`，当前试用版标注 1.0.18+19，补 `preview-4f6cc58`（1.0.17+18）可直接覆盖升级）、`docs/windows-install.md`（适用范围、代码基线 `d21be949` 与 SHA256SUMS 链接）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-d21be94/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.19 正式版 / v1.0.19）

- 正式版 [v1.0.19](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.19)（`映想 1.0.19`，Latest Release，Release id `506085881`）已创建，代码基线 `cc0d85cd`（PR #39 合并 `cc0d85cde08e2427fadfc163a04d97b61af4cf8b`）；构建 CI run [`53080525990`](https://github.com/Mr-cjf/legado-cross/actions/runs/53080525990) success。
- 四资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版未上传 macOS 发行包）：
  - `legado-cross-android.apk`（106584804 B）：`efd7507192366eccc39222ac98bc8871d02fd404549ce7746f328586f07ac1d6`
  - `legado-cross-windows-x64.zip`（17430639 B）：`f41d828933a1b5b32239bffe838102d5fda03b683c731ba7a9e64d0b522cc2e1`
  - `legado-cross-linux-x64.tar.gz`（14445702 B）：`06500519c5234eb254c0664666a4f71840620ac4dfa6d048bd7cf2a8580a5d96`
  - `SHA256SUMS.txt`（282 B）：`dcb724cfe30b469e0d8ec97cfad9d6f149ffbc0dc9c41186fc6741f6b9caa804`
- 另提供带版本号副本（4 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.19.apk`、`legado-cross-windows-x64-1.0.19.zip`、`legado-cross-linux-x64-1.0.19.tar.gz`、`SHA256SUMS-1.0.19.txt`（303 B，sha256 `ab9b3c272383c8c771d4e9e0286246752d31cd4d7317fe92e4052dc4bbe0e810`）；旧名资产保留供 App 内更新。
- 本版内容与验证：修复联网请求期间主线程卡顿（线性脱敏、前缀截断、书单解析让出事件循环）并修复图片章节「没有正文内容」的回归（提交 `064eb32`；版本号提交 `1b2d86d`）；`flutter test` 3862 通过 / 14 跳过 / 0 失败、`flutter analyze` 无 issue（与 Release body 一致）；APK 沿用同一正式签名证书。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.19`，当前正式版标注 1.0.19，补 `preview-d21be94`（1.0.18+19）可直接覆盖升级，四资产表述）、`docs/windows-install.md`（适用范围、代码基线 `cc0d85cd` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/preview.json` 不因正式版而改（保持 `preview-d21be94` 回退源），`AGENTS.md` 补「正式版发布」说明。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.19/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.20 正式版 / v1.0.20）

- 正式版 [v1.0.20](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.20)（`映想 1.0.20`，Latest Release，Release id `506167309`）已创建，代码基线 `c14a127a`（PR #42 合并 `c14a127aef8422e42f7bb75e5548943903a124b7`）；构建 CI run [`53094088095`](https://github.com/Mr-cjf/legado-cross/actions/runs/53094088095) success（14 job 全部成功）。
- 四资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版未上传 macOS 发行包）：
  - `legado-cross-android.apk`（106584804 B）：`26485ff8cc6f76f11639401314fe41ff1b5491502d2b4a64ea0931ee1632da62`
  - `legado-cross-windows-x64.zip`（17430373 B）：`9c8b6b10035b3bc34d7dd28be6fbdb3cc5021f6733d169f33034447813440727`
  - `legado-cross-linux-x64.tar.gz`（14445561 B）：`c9dc637c52681de924ec7e38bb46b1de0fae00fa48ee81ec2419fb3872d16cfd`
  - `SHA256SUMS.txt`（282 B）：`57b5ed424a91b3a53bb16834d441a9d51e940fa3bd8b7974b459e17ddd9c3785`
- 另提供带版本号副本（4 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.20.apk`、`legado-cross-windows-x64-1.0.20.zip`、`legado-cross-linux-x64-1.0.20.tar.gz`、`SHA256SUMS-1.0.20.txt`（303 B，sha256 `2fd1a57aaacc0adbcee2af3f80d2a9e20edcf989306e8ec03d0904df0a96559c`）；旧名资产保留供 App 内更新。
- 本版内容与验证：修复阅读布局——漫画图片按真实比例显示且图间距为 0（原写死 300:430 比例导致大空白）；小说隐藏上下菜单后不再留空白（菜单改为叠层覆盖不占位、上下留白收紧：翻页 8，滚动章首 12 / 章末 16）（提交 `86d9942`；版本号提交 `448aa4f`）；`flutter test` 3862 通过 / 14 跳过 / 0 失败（`03:18 +3862 ~14: All tests passed!`）、`flutter analyze` 无 issue（与 Release body 一致）；APK 沿用同一正式签名证书。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.20`，当前正式版标注 1.0.20，补 `v1.0.19`（1.0.19）可直接覆盖升级，四资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `c14a127a` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/preview.json` 不因正式版而改（保持 `preview-d21be94` 回退源）。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.20/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
### 2027-01-01 发布记录（1.0.21 正式版 / v1.0.21）

- 正式版 [v1.0.21](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.21)（`映想 1.0.21`，Latest Release，Release id `506237318`）已创建，代码基线 `ee248630`（PR #45 合并 `ee2486309e863e9ca9233c55a1866dee2acb11a2`；PR #44 大书源 fix `752e07f`、固定 PR #45 fix `589bdcd`；版本号提交 `9268875`（1.0.21+22））；构建 CI run [`53105013390`](https://github.com/Mr-cjf/legado-cross/actions/runs/53105013390) success（14 job：12 success / 2 skipped）。
- 四资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版未上传 macOS 发行包）：
  - `legado-cross-android.apk`（106625764 B）：`15ba36408011909e78747dccad1bdc0cfcc7de63658351af352c722114c5ab7c`
  - `legado-cross-windows-x64.zip`（17446110 B）：`c9935daa34a6b87cada13129e6b5a90a812d7f9de54aa4568dddbad7370cae4b`
  - `legado-cross-linux-x64.tar.gz`（14455349 B）：`bfc788d9a99d786e0a0f4a6a14bf0d8e9e676790c379797c597ffc9340f72d72`
  - `SHA256SUMS.txt`（282 B）：`0827e3500e0afa8b58281b1e91c3cad989e4414e9e421c72e2ae28131a198207`
- 另提供带版本号副本（4 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.21.apk`、`legado-cross-windows-x64-1.0.21.zip`、`legado-cross-linux-x64-1.0.21.tar.gz`、`SHA256SUMS-1.0.21.txt`（303 B，sha256 `50ccbc12ec1e37ac439bed1393e0f904c0df78083fb17e7c39afdf1da7a78596`）；旧名资产保留供 App 内更新。
- 本版内容与验证：① PR #44 支持导入 36 MB 大书源（文件导入上限 16 → 64 MiB、地址下载 64 MiB / 最大等待 300 秒、书源预览与管理交互、性能优化，修复 `752e07f`）；② PR #45 修复小说阅读菜单可见时底部文字被遮挡（菜单可见时正文避让顶/底栏真实高度，隐藏时铺满无留白，修复 `589bdcd`）；`flutter test` 3898 通过 / 14 跳过 / 0 失败（`06:24 +3898 ~14: All tests passed!`）、`flutter analyze` 无 issue（与 Release body 一致）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.21`，当前正式版标注 1.0.21，补 `v1.0.20`（1.0.20）可直接覆盖升级，四资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `ee248630` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/preview.json` 不因正式版而改（保持 `preview-d21be94` 回退源）。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.21/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.22 正式版 / v1.0.22）

- 正式版 [v1.0.22](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.22)（`映想 1.0.22`，Latest Release，Release id `506273759`）已创建，代码基线 `56e08db5`（PR #50 合并 `56e08db51fb2568f615cb675660341b933469ac3`；PR #50 fix `edd5e9a`；PR #46 `32039d6` + `4e2c885`，合并 `eec4993`；版本号 `1.0.22+23`）；构建 CI run [`53111062068`](https://github.com/Mr-cjf/legado-cross/actions/runs/53111062068) success（14 job：12 success / 2 skipped）。
- 四资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版未上传 macOS 发行包）：
  - `legado-cross-android.apk`（106646244 B）：`d08f724d4a8e88d7526e121080a005a6257bdba31574fbd46f9af8ddd625e196`
  - `legado-cross-windows-x64.zip`（17454861 B）：`1ec2f31e6a788da8cccc12bf0e22a5e9bc7c2979cf35e2bf86c1f70cd19f38d7`
  - `legado-cross-linux-x64.tar.gz`（14461742 B）：`95279cc6b5a55fc98852666d3d3837c15f86ac70e1b4d4ad532a6bb9f64dc296`
  - `SHA256SUMS.txt`（282 B）：`a50a252a71be2111b21251b2654c38385983f6013eeb30d138c973fc7ececd79`
- 另提供带版本号副本（4 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.22.apk`、`legado-cross-windows-x64-1.0.22.zip`、`legado-cross-linux-x64-1.0.22.tar.gz`、`SHA256SUMS-1.0.22.txt`（303 B，sha256 `31c653150274087cea9cf1c91d6e81e7d64b3cd1b0a5453f8d24646f1f59d96d`）；旧名资产保留供 App 内更新。
- 本版内容与验证：① PR #50 修复 App 内自行更新失败（残留旧候选 `1.0.18+19`、确定性失败重试 3 次、当前版本显示「—」，修复 `edd5e9a`）；② PR #46 支持 Legado 书源兼容（`@textNodes`、`replaceRegex` 的 `@js:` / `<js>` 形态、`jsLib` 全局注入、`java.ajax` 选项串与 `Referer` / `X-Requested-With` 请求头）并恢复发现 / 搜索列表字数展示（`32039d6` + `4e2c885`，合并 `eec4993`）；`flutter test` 3965 通过 / 14 跳过 / 0 失败（`03:41 +3965 ~14: All tests passed!`）、`flutter analyze` 无 issue（与 Release body 一致）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.22`，当前正式版标注 1.0.22，补 `v1.0.21`（1.0.21）可直接覆盖升级，四资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `56e08db5` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/preview.json` 不因正式版而改（保持 `preview-d21be94` 回退源）。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.22/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.23 正式版 / v1.0.23）

- 正式版 [v1.0.23](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.23)（`映想 1.0.23`，Latest Release，Release id `506320541`）已创建，代码基线 `b1a49bd3`（b1a49bd3b4a6e6dac5acf3d2bd2b894a2d69ffe3）；构建 CI run [`53113259258`](https://github.com/Mr-cjf/legado-cross/actions/runs/53113259258) success（14 job：12 success / 2 skipped）。
- 四资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版未上传 macOS 发行包）：
  - `legado-cross-android.apk`（106687204 B）：`99d092b76c1217419894cf3dfe5596ae714c83c36715832f1ea986336160e00a`
  - `legado-cross-windows-x64.zip`（17468336 B）：`4e0e5d2a27fa9d55048a8cd7374844e16cdfea8eb7f8ed170d8b678a65647c2b`
  - `legado-cross-linux-x64.tar.gz`（14477246 B）：`7775e059f8be1560088110f0c67bd381db9663b732f6a076b48909114edc99a7`
  - `SHA256SUMS.txt`（282 B）：`81c05e1842f4101f10be8134578076887f58ee66d00c1f8682e8167b106a1f15`
- 另提供带版本号副本（4 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.23.apk`、`legado-cross-windows-x64-1.0.23.zip`、`legado-cross-linux-x64-1.0.23.tar.gz`、`SHA256SUMS-1.0.23.txt`（303 B，sha256 `969bbed33f06085a890187a1ba0aa76d32fb267f00539f6b47c816c48f9cf8ab`）；旧名资产保留供 App 内更新。
- 本版内容与验证：实现侧边栏悬浮抽屉、漫画图片旋转与统一设置模块；合并 origin/main 并将版本号升至 1.0.23+24；构建来源 CI run `53113259258` success（本地 `flutter test` / `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.23`，当前正式版标注 1.0.23，补 `v1.0.22`（1.0.22）可直接覆盖升级，四资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `b1a49bd3` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/preview.json` 不因正式版而改。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.23/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.24 正式版 / v1.0.24）

- 正式版 [v1.0.24](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.24)（`映想 1.0.24`，Latest Release，Release id `506363461`）已创建，代码基线 `9cb181ea`（9cb181ea4aea666d0fdfb305dffbec98d7be2924）；构建 CI run [`53124558788`](https://github.com/Mr-cjf/legado-cross/actions/runs/53124558788) success（`workflow_dispatch`，18 job：13 success / 5 skipped）。
- 四资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版未上传 macOS 发行包）：
  - `legado-cross-android.apk`（106691300 B）：`494b30832ecd0822d10595cb365c4052646a78181c41c435573db889fb0c422a`
  - `legado-cross-windows-x64.zip`（17472983 B）：`eee1069d1cc6e7804549af2840c0c285a69effb41dda2ba4d7a354198632ccf8`
  - `legado-cross-linux-x64.tar.gz`（14483595 B）：`2d84f26ba36df24e4e859028b1cd38d7e8b158ce743a820d34ec249382f95297`
  - `SHA256SUMS.txt`（282 B）：`7ebb5e2681a457104d078b5dfbe37d93dcb5c5b9b69deb00939391984509f8d8`
- 另提供带版本号副本（4 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.24.apk`、`legado-cross-windows-x64-1.0.24.zip`、`legado-cross-linux-x64-1.0.24.tar.gz`、`SHA256SUMS-1.0.24.txt`（303 B，sha256 `2090f8f51d42261dcdd80283d5db379f55866f4c27b9f703a88ff006748add52`）；旧名资产保留供 App 内更新。
- 本版内容与验证：① 修复发现分类大量书源解析失败（容错 JSON 清洗重试、跳过空占位项与非对象项、JS 结果优先于宿主诊断、放开 JS 宿主 ajax 跨源与跨主机重定向且私网仍拒、`java.put` 按 JS `String()` 语义字符串化）与发现→得奇小说→字数榜列表不显示字数（`jsLib` 随 `JsWorkerContext` 协议透传进 isolate worker，PR #53 / commit `d6495d2`）；② 大书源全量导入 9467 条（PR #55，判重改为原始内容 raw + 名称，URL / 名称不合法降级为 warning）；③ 全流程自动发布（PR #52）、CI 构建加速（PR #54）、测试稳定化（PR #59，`bc9d241`）与发布文档同步（PR #51 / #56）；版本号 `1.0.24+25`；`flutter test` 全量 `11:11 +4094 ~14: All tests passed!`、`flutter analyze` `No issues found!`（与 Release body 一致）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.24`，当前正式版标注 1.0.24，补 `v1.0.23`（1.0.23）可直接覆盖升级，四资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `9cb181ea` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/preview.json` 不因正式版而改。2027-01-01 手工校正：自动同步曾写入不存在的 Release id `506362009`、错误基线 `da594ba7`、push 事件 run `53125159675` 与不匹配的 Windows ZIP / `SHA256SUMS*.txt` 校验值，已按 GitHub API 实测改为 Release id `506363461`、基线 `9cb181ea`、`workflow_dispatch` run `53124558788` 与正确字节数 / sha256。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.24/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.25 正式版 / v1.0.25）

- 正式版 [v1.0.25](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.25)（`映想 1.0.25`，Latest Release，Release id `506371570`）已创建，代码基线 `fef14c24`（fef14c24828266d6886fdccffe4f0edca7c32b9a）；构建 CI run [`53126681760`](https://github.com/Mr-cjf/legado-cross/actions/runs/53126681760) success（18 job：13 success / 5 skipped）。
- 四资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版未上传 macOS 发行包）：
  - `legado-cross-android.apk`（106699492 B）：`06f88d816edc178b47f27695d8384bbf8f10c33cafcb0116f4b96973aa3b72c1`
  - `legado-cross-windows-x64.zip`（17472729 B）：`271efd08b770390027f645ba5e74ac7f6487ec717fc88ebd42271c3d4e0bfc90`
  - `legado-cross-linux-x64.tar.gz`（14485403 B）：`9bebf22ec58df7c3dc3c04a9318a1a9eeff38abb7e7cb9822b4dcf2cba7d53c6`
  - `SHA256SUMS.txt`（282 B）：`77081c97d789c2515f4e91887f08ad0691f77f9837d5e852663442b0b033cd91`
- 另提供带版本号副本（4 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.25.apk`、`legado-cross-windows-x64-1.0.25.zip`、`legado-cross-linux-x64-1.0.25.tar.gz`、`SHA256SUMS-1.0.25.txt`（303 B，sha256 `8ad769fb6a9241ec2d280345dfb7918f7ede03c2520521eb23f02a4b6cd87df9`）；旧名资产保留供 App 内更新。
- 本版内容与验证：更新更新回退清单 preview.json 为最新正式版 v1.0.23，修复检查更新误报已最新；收敛 flutter test 分片并发为 2，避免计时敏感测试抖动；构建来源 CI run `53126681760` success（本地 `flutter test` / `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.25`，当前正式版标注 1.0.25，补 `v1.0.24`（1.0.24）可直接覆盖升级，四资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `fef14c24` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/preview.json` 不因正式版而改。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.25/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.26 正式版 / v1.0.26）

- 正式版 [v1.0.26](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.26)（`映想 1.0.26`，Latest Release，Release id `506426340`）已创建，代码基线 `c4e949f`（c4e949f0011590d3c4dd2c0123f725896a35a0b0）；构建 CI run [`53133055654`](https://github.com/Mr-cjf/legado-cross/actions/runs/53133055654) success（18 job：13 success / 5 skipped）。
- 四资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版未上传 macOS 发行包）：
  - `legado-cross-android.apk`（106818276 B）：`633d07ba97c25fdf13db6d9b791f2165cec151dd9ccaa687338376ab357de162`
  - `legado-cross-windows-x64.zip`（17510963 B）：`5a084404a29831d2a82c0e024d044409ab6e6c3f034d26f29cfeddb08859b771`
  - `legado-cross-linux-x64.tar.gz`（14523541 B）：`79123cb749b2a44a61a6bd9fe0b23b1d2aa61ded992fa9c1a036781e06cfc51c`
  - `SHA256SUMS.txt`（282 B）：`9d9c9d1181523dfd81394ebd3cf281285c4a5fc135d8345b08b6ee6d0395ae55`
- 另提供带版本号副本（4 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.26.apk`、`legado-cross-windows-x64-1.0.26.zip`、`legado-cross-linux-x64-1.0.26.tar.gz`、`SHA256SUMS-1.0.26.txt`（303 B，sha256 `48aa92458772d0b991619063a92d0605cf5d8f39f301d81aff86173a2ae0a6ef`）；旧名资产保留供 App 内更新。
- 本版内容与验证：发现分类与书源解析第二轮修复（jsLib 静态预检放宽、exploreUrl 宽松解析、java 宿主成员补齐与诊断归类、传输错误细分）；验证 `flutter test` 全量 `04:40 +4159 ~14: All tests passed!`、`flutter analyze` `No issues found!`（与 Release 说明一致）；构建来源 CI run `53133055654` success（提交 `c4e949f`，PR #68）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.26`，当前正式版标注 1.0.26，补 `v1.0.25`（1.0.25）可直接覆盖升级，四资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `c4e949f` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.26/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.27 正式版 / v1.0.27）

- 正式版 [v1.0.27](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.27)（`映想 1.0.27`，Latest Release，Release id `506479327`）已创建，代码基线 `4b47016b`（4b47016b81832453645f55ad1b921e96b19cea40）；构建 CI run [`53140750291`](https://github.com/Mr-cjf/legado-cross/actions/runs/53140750291) success（20 job：14 success / 6 skipped）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（106855140 B）：`7cdc56a06362a2fa3f668607d0743335b1012e9e4ebe76a26d01989530b95165`
  - `legado-cross-windows-x64.zip`（17534908 B）：`9f435236623eb83d7bff0b377f765d2c4f31c754a4bf077af8a917b3dcda3a72`
  - `legado-cross-linux-x64.tar.gz`（14543732 B）：`1f53cf41e4a7f2277d622e777cf8eaf4c7feba5e80f4df078937d8d152f7ee6d`
  - `SHA256SUMS.txt`（468 B）：`9cd36443ec442dc56b5e9b9d386b05672a55f0f7ca2f55f654f83b016d7bf68f`
  - `legado-cross-macos-universal.zip`（29200247 B）：`462f6c7981d9e6bfd77c3a9cf83dbc29b3024a1ae4770dab6170b0f6a5d0af95`
  - `legado-cross-ios.ipa`（13038285 B）：`f41b4dbb24f342150e45cbb89499e1c6fc05c16e684031cfdedcf22e4693b5f9`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.27.apk`、`legado-cross-windows-x64-1.0.27.zip`、`legado-cross-linux-x64-1.0.27.tar.gz`、`legado-cross-macos-universal-1.0.27.zip`、`legado-cross-ios-1.0.27.ipa`、`SHA256SUMS-1.0.27.txt`（503 B，sha256 `6f1161deae4effe7449834f03edcf0461637ddf0d11197a54db35e2318c39388`）；旧名资产保留供 App 内更新。
- 本版内容与验证：自动发布支持 macOS 与 iOS 安装包并优化多平台构建；补充 iOS 路径打包触发并加固自动发版 Latest 判定；构建来源 CI run `53140750291` success（本地 `flutter test` / `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.27`，当前正式版标注 1.0.27，补 `v1.0.26`（1.0.26）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `4b47016b` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.27/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.28 正式版 / v1.0.28）

- 正式版 [v1.0.28](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.28)（`映想 1.0.28`，Latest Release，Release id `506527823`）已创建，代码基线 `caf9d646`（caf9d64671e46434b813368293cab2d2af7d8d9e）；构建 CI run [`53146718686`](https://github.com/Mr-cjf/legado-cross/actions/runs/53146718686) success（20 job：14 success / 6 skipped）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（106871524 B）：`41e154b17e97382ccaf920d14ef3852982d1f2f2bd6209ab84122277f54292f8`
  - `legado-cross-windows-x64.zip`（17538502 B）：`ff440226da6a6afba436c52ef675fa0fbe849bcc452b471fc19c9471d6f3ca9c`
  - `legado-cross-linux-x64.tar.gz`（14547955 B）：`3b2525783113f563dd34c49dc1a4b5523557f65b2d62bef73759b6f1f588f473`
  - `SHA256SUMS.txt`（468 B）：`318bc4c91c20f52cec53931de1387d7fc3d6482be3c0bc39534a854190365f1a`
  - `legado-cross-macos-universal.zip`（29204212 B）：`d24a97f20e2ba0db4ade8e33a97fb76158a76ebf09790c035cabff1bfe2784d7`
  - `legado-cross-ios.ipa`（13044561 B）：`79355203c304d5e6540079eb7c6fbb5f1f63a3c31b8583b34ec08b21ae9c39ce`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.28.apk`、`legado-cross-windows-x64-1.0.28.zip`、`legado-cross-linux-x64-1.0.28.tar.gz`、`legado-cross-macos-universal-1.0.28.zip`、`legado-cross-ios-1.0.28.ipa`、`SHA256SUMS-1.0.28.txt`（503 B，sha256 `372d09ee819f7e2c778905370ed055ebeadd92b11c00d555c5564c0e55fe33d8`）；旧名资产保留供 App 内更新。
- 本版内容与验证：支持已发版本补全 Mac 与 iOS 包并增强下载重试；合并最新 main（含 Windows C++ 编译修复）；构建来源 CI run `53146718686` success（本地 `flutter test` / `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.28`，当前正式版标注 1.0.28，补 `v1.0.27`（1.0.27）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `caf9d646` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.28/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.31 正式版 / v1.0.31）

- 正式版 [v1.0.31](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.31)（`映想 1.0.31`，Latest Release，Release id `506710486`）已创建，代码基线 `1efdff37`（1efdff37461fbd3ba45b7d745e5b1978ffb2755a）；构建 CI run [`53171244145`](https://github.com/Mr-cjf/legado-cross/actions/runs/53171244145) success（20 job：14 success / 6 skipped）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（108579612 B）：`78fa8ae7ea5af203612336ab3442a1defdef78ca56378d5a7c47c27baa7bbbfd`
  - `legado-cross-windows-x64.zip`（18086167 B）：`dab7c30c88173cb306f4cbff96e9cebfecd4f4eb2552e002e273e8ea43986f0c`
  - `legado-cross-linux-x64.tar.gz`（15138882 B）：`a42e1c165c84ddd54c151b773708547eed224092c70cf7ed24dbc8333487da57`
  - `SHA256SUMS.txt`（468 B）：`df3c1c6bdc771c4e70cb3a9533f306545fb95b455182183016e052069fc7cbd5`
  - `legado-cross-macos-universal.zip`（30333329 B）：`473e2ec09e5c681b2eb4f93f31401c9b31659ed8afebdc9ad8beb75586d87e2d`
  - `legado-cross-ios.ipa`（13649046 B）：`99f79501609e691a3a006a098595845544ed2ae546cad4d5a3de81325136127d`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.31.apk`、`legado-cross-windows-x64-1.0.31.zip`、`legado-cross-linux-x64-1.0.31.tar.gz`、`legado-cross-macos-universal-1.0.31.zip`、`legado-cross-ios-1.0.31.ipa`、`SHA256SUMS-1.0.31.txt`（503 B，sha256 `e3341512e7a679191b89529a37a1aae5fcd123a380652bee1c0383f89a153c23`）；旧名资产保留供 App 内更新。
- 本版内容与验证：同步 1.0.28 正式版发布信息、下载入口与更新清单；同步 1.0.28 正式版发布信息、下载入口与更新清单（PR #81）；构建来源 CI run `53171244145` success（本地 `flutter test` / `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.31`，当前正式版标注 1.0.31，补 `v1.0.28`（1.0.28）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `1efdff37` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.31/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.32 正式版 / v1.0.32）

- 正式版 [v1.0.32](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.32)（`映想 1.0.32`，Latest Release，Release id `506786881`）已创建，代码基线 `a8836257`（a8836257262e8d0bb6d28f5e4aee430d91adde01）；构建 CI run [`53181990315`](https://github.com/Mr-cjf/legado-cross/actions/runs/53181990315) success（20 job：14 success / 6 skipped）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（108591900 B）：`0b91fa803a4d6971ed62b7fc6ec728839c2d2c6e8c57feff056fa6f53a966379`
  - `legado-cross-windows-x64.zip`（18089839 B）：`8aea7d1b11084b9ab2cdc82f87eeb87e7e2640202b7c06727681c1ca1c40c92f`
  - `legado-cross-linux-x64.tar.gz`（15143361 B）：`e79120924ce753ed9b87a560a1da8a6bbdb34d8a6c13c58fe981dcbe911ca788`
  - `SHA256SUMS.txt`（468 B）：`b0d998889ef691bc1eb9d8fbe4c37718ed125adaea35c0a91cae5b673db579d1`
  - `legado-cross-macos-universal.zip`（30338330 B）：`195bde0a854d249cb21800966f8846f04384c5d94814223d9b35db26eb6b5ad3`
  - `legado-cross-ios.ipa`（13654088 B）：`b9e9b85d6bce7a44ce100ae3136e251c09b1b6b98a1ae825a3cee6bfe64b5ab9`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.32.apk`、`legado-cross-windows-x64-1.0.32.zip`、`legado-cross-linux-x64-1.0.32.tar.gz`、`legado-cross-macos-universal-1.0.32.zip`、`legado-cross-ios-1.0.32.ipa`、`SHA256SUMS-1.0.32.txt`（503 B，sha256 `50cea99e5a912ef0bef11dae9d26f917b8af1676e4b7485c44c9aa85731df7bc`）；旧名资产保留供 App 内更新。
- 本版内容与验证：稳定 IP 拨号预算用例的时间敏感失败；Merge remote-tracking branch 'origin/main' into fix/ip-dialer-budget-flaky；构建来源 CI run `53181990315` success（本地 `flutter test` / `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.32`，当前正式版标注 1.0.32，补 `v1.0.31`（1.0.31）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `a8836257` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.32/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.33 正式版 / v1.0.33）

- 正式版 [v1.0.33](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.33)（`映想 1.0.33`，Latest Release，Release id `506847895`）已创建，代码基线 `fc9691f4`（fc9691f4aa51cf935abdeda89e1d4455d613ec3c）；构建 CI run [`53189321433`](https://github.com/Mr-cjf/legado-cross/actions/runs/53189321433) success（9 job：9 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（108665628 B）：`2681e2e4e3e16bd7b730a87961299c6c4f555b2f919f95d633340a22f28bfb83`
  - `legado-cross-windows-x64.zip`（18114684 B）：`0a06639f7fad357f8e46703821f2ca002f113a1f19a7afad49e8b9e3b43c967b`
  - `legado-cross-linux-x64.tar.gz`（15167686 B）：`07a6f800290b765f4568a84c0e3372c98620acfd4c942cd1293f5c2d32cdab31`
  - `SHA256SUMS.txt`（468 B）：`433530ad336a13dc80eed0b818fb9a8f5bc0ed88030248d86493dbecc5865ed9`
  - `legado-cross-macos-universal.zip`（30383298 B）：`d5a22331b17f057a76fb2cf3a3bbfd23e93fdc9919bdd5931d5982dea4c2a54f`
  - `legado-cross-ios.ipa`（13680243 B）：`5c26c12f40e0fe5f69dcd73d4b962c554601977879a2c2d3cb49140ecb73d2d1`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.33.apk`、`legado-cross-windows-x64-1.0.33.zip`、`legado-cross-linux-x64-1.0.33.tar.gz`、`legado-cross-macos-universal-1.0.33.zip`、`legado-cross-ios-1.0.33.ipa`、`SHA256SUMS-1.0.33.txt`（503 B，sha256 `af27e9f102cf9df40d787d03973457ce5256511a25571713cbfc6b0ed987b8e1`）；旧名资产保留供 App 内更新。
- 本版内容与验证：自动构建去测试与 PR 调试构建，macOS 公证迁入 release-auto；添加后台保活能力；构建来源 CI run `53189321433` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.33`，当前正式版标注 1.0.33，补 `v1.0.32`（1.0.32）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `fc9691f4` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.33/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.34 正式版 / v1.0.34）

- 正式版 [v1.0.34](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.34)（`映想 1.0.34`，Latest Release，Release id `506922892`）已创建，代码基线 `243f865b`（243f865b80936271a2f31636330f7545c1f5f110）；构建 CI run [`53199703599`](https://github.com/Mr-cjf/legado-cross/actions/runs/53199703599) success（8 job：8 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（108710684 B）：`db4535fa65b6dd02ee48aaf1c91036b1402a453c40b3346c28cd2532acb79f25`
  - `legado-cross-windows-x64.zip`（18130635 B）：`235820df703154a3f7f2edc870fb3e00261c73ead98009913fac9c009ddf4ab2`
  - `legado-cross-linux-x64.tar.gz`（15175982 B）：`bf60445941860dc0c4f395ed8bd92d4c4fcd9ba06a32dc1d6da793eac614f613`
  - `SHA256SUMS.txt`（468 B）：`95f0c9f0d2366aef4a8ddb4c254a97e02d484dee390afddb36c668cf54853af0`
  - `legado-cross-macos-universal.zip`（30413934 B）：`1f381896ac1abe64f36b891e65989819a1ad59e9717a026e57b7a44ff03f9dea`
  - `legado-cross-ios.ipa`（13700150 B）：`d75d43d9006247e70416be4fa1746c1c59189c9640100d5de010a483f8fb7e8b`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.34.apk`、`legado-cross-windows-x64-1.0.34.zip`、`legado-cross-linux-x64-1.0.34.tar.gz`、`legado-cross-macos-universal-1.0.34.zip`、`legado-cross-ios-1.0.34.ipa`、`SHA256SUMS-1.0.34.txt`（503 B，sha256 `7446abd587e6ef1c5ba89ba787278dbc87ae95b1acbe69237a3058c7d1dc7e3c`）；旧名资产保留供 App 内更新。
- 本版内容与验证：同步 1.0.33 正式版发布信息、下载入口与更新清单；同步 1.0.33 正式版发布信息、下载入口与更新清单（PR #105）；构建来源 CI run `53199703599` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.34`，当前正式版标注 1.0.34，补 `v1.0.33`（1.0.33）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `243f865b` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.34/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-01 发布记录（1.0.35 正式版 / v1.0.35）

- 正式版 [v1.0.35](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.35)（`映想 1.0.35`，Latest Release，Release id `506951514`）已创建，代码基线 `9c0b2b93`（9c0b2b93dceb132ab0e53f4d8edc740023ed37fc）；构建 CI run [`53203631059`](https://github.com/Mr-cjf/legado-cross/actions/runs/53203631059) success（8 job：8 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（108751644 B）：`16e22d78e13b854f85dce0e34e4ceeed6ce635a7de0f43ccdd3b3fef9aeaeb29`
  - `legado-cross-windows-x64.zip`（18143748 B）：`3d249c1da5bcfcca689b62b7973c608422f99a98bfb95f47108cca1620b7382b`
  - `legado-cross-linux-x64.tar.gz`（15192745 B）：`95897b899288a61c361a55ffc17022d18fe18686582278626a04057c6ccf4c86`
  - `SHA256SUMS.txt`（468 B）：`1083fc31aa882430f06bc2c8571a7e06d44623e5b71b24ab63ac62f7a74fd301`
  - `legado-cross-macos-universal.zip`（30439032 B）：`481d0e0899975362d24d74eb53f9b1eabd46fffc8fcbf630bb9d91a461ee9f93`
  - `legado-cross-ios.ipa`（13713607 B）：`14fe32f94ca7373a94ce7ba6cb62466c4f9da07a4963123d083514065a285087`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.35.apk`、`legado-cross-windows-x64-1.0.35.zip`、`legado-cross-linux-x64-1.0.35.tar.gz`、`legado-cross-macos-universal-1.0.35.zip`、`legado-cross-ios-1.0.35.ipa`、`SHA256SUMS-1.0.35.txt`（503 B，sha256 `6063c3bb3e8fbf1d6b21640248100e082602d9f31c4864d6e47e694a3dd3ab22`）；旧名资产保留供 App 内更新。
- 本版内容与验证：补 book 变量存储与 book.variable/putVariable/getVariable/variableMap（P0）；补 book 变量存储与 book.variable/putVariable/getVariable/variableMap（P0）（PR #113）；构建来源 CI run `53203631059` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.35`，当前正式版标注 1.0.35，补 `v1.0.34`（1.0.34）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `9c0b2b93` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.35/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-02 发布记录（1.0.36 正式版 / v1.0.36）

- 正式版 [v1.0.36](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.36)（`映想 1.0.36`，Latest Release，Release id `507199330`）已创建，代码基线 `1b92065c`（1b92065c127478e64616bdd8c45cdd4ff2d2d71b）；构建 CI run [`53241956547`](https://github.com/Mr-cjf/legado-cross/actions/runs/53241956547) success（8 job：8 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（109320988 B）：`365635a20ea6506fdca181334df6564bc336e1e5b00b9d3505cc9cf21c22600a`
  - `legado-cross-windows-x64.zip`（18347094 B）：`fb9f2cae7b792e7321be2449b95add85a475816d42e464a289330cef0eba4e59`
  - `legado-cross-linux-x64.tar.gz`（15372305 B）：`e00d0d3fd761707246a04e839fd7b250d18abf0f8d1425869df4fff4bb5e8931`
  - `SHA256SUMS.txt`（468 B）：`43e02e7c44f5e0e090da468be1b0c9f8d37257d5bfcf47346eba80d7d7e720c7`
  - `legado-cross-macos-universal.zip`（30843341 B）：`d93e8986b826bdc503cf9d76b5537947caeab6c6ac753d43ed6522fcc581aa4c`
  - `legado-cross-ios.ipa`（13918593 B）：`db173214836eff6aadc8c119de21de87b9c285b28b790f1bd5bdc0c44b523bc5`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.36.apk`、`legado-cross-windows-x64-1.0.36.zip`、`legado-cross-linux-x64-1.0.36.tar.gz`、`legado-cross-macos-universal-1.0.36.zip`、`legado-cross-ios-1.0.36.ipa`、`SHA256SUMS-1.0.36.txt`（503 B，sha256 `f46f58979f0004f9b41f140a41af51b4a141a9e8ff77385c851b31e5a78ede17`）；旧名资产保留供 App 内更新。
- 本版内容与验证：同步 1.0.35 正式版发布信息、下载入口与更新清单；同步 1.0.35 正式版发布信息、下载入口与更新清单（PR #117）；构建来源 CI run `53241956547` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.36`，当前正式版标注 1.0.36，补 `v1.0.35`（1.0.35）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `1b92065c` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.36/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-02 发布记录（1.0.37 正式版 / v1.0.37）

- 正式版 [v1.0.37](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.37)（`映想 1.0.37`，Latest Release，Release id `507242528`）已创建，代码基线 `55e94864`（55e9486460325c738886123c23150bd4b9b7907d）；构建 CI run [`53247661896`](https://github.com/Mr-cjf/legado-cross/actions/runs/53247661896) success（8 job：8 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（109792028 B）：`77390d3d17627ea5725cdd0c295bb0a3f63f7d422b3b2a58ed8c02a4fb026c8c`
  - `legado-cross-windows-x64.zip`（18505746 B）：`4e6bb40d8b68817483d3b5ad4f7fdf517b0f3f31be401b678e9917d95e4d8727`
  - `legado-cross-linux-x64.tar.gz`（15526199 B）：`af0a3edffd57afc285595147e20e283aa0ebcec8ef35303e78dd25b191d2cf96`
  - `SHA256SUMS.txt`（468 B）：`e54c1b5e310248a3f75332f02e4a6251192aea88866233c906ac5f3e07c5c833`
  - `legado-cross-macos-universal.zip`（31143284 B）：`82af6692c5f5a2a8457cc2591b93847b48e638b1a014d9c635d798c7515fd026`
  - `legado-cross-ios.ipa`（14072327 B）：`282b9d82c86869eb6af0da363b699422fc22f3b4ab1e59a3c9b4468ccd30f39d`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.37.apk`、`legado-cross-windows-x64-1.0.37.zip`、`legado-cross-linux-x64-1.0.37.tar.gz`、`legado-cross-macos-universal-1.0.37.zip`、`legado-cross-ios-1.0.37.ipa`、`SHA256SUMS-1.0.37.txt`（503 B，sha256 `a35980dab45415d2f96623d95eae61cbb50b37fe7ef5314e0117399a3076176f`）；旧名资产保留供 App 内更新。
- 本版内容与验证：同步 1.0.36 正式版发布信息、下载入口与更新清单；同步 1.0.36 正式版发布信息、下载入口与更新清单（PR #119）；构建来源 CI run `53247661896` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.37`，当前正式版标注 1.0.37，补 `v1.0.36`（1.0.36）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `55e94864` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.37/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-02 发布记录（1.0.38 正式版 / v1.0.38）

- 正式版 [v1.0.38](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.38)（`映想 1.0.38`，Latest Release，Release id `507269209`）已创建，代码基线 `d191ce49`（d191ce49171e196e734dd3e9a01bb482a7812d7e）；构建 CI run [`53251923404`](https://github.com/Mr-cjf/legado-cross/actions/runs/53251923404) success（8 job：8 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（109824796 B）：`90988da6937677d469bfcbaa8efe3e6177d63cd85d1484edd1e4448d5ad33036`
  - `legado-cross-windows-x64.zip`（18516800 B）：`01408978c8e65e77ae784a42e4e6d3c1344bec12a72c9ae7f7ff38a802d00222`
  - `legado-cross-linux-x64.tar.gz`（15536716 B）：`de05a37eb4f358577de758a3436d50c9968eccce7aeb04735a3540176c0a3b12`
  - `SHA256SUMS.txt`（468 B）：`debe5cdd107ba2e12d7b230794341fb0f9c883ebd9c913b0666cfe2e8c62cc41`
  - `legado-cross-macos-universal.zip`（31173472 B）：`4195ad38b99d627c08529d194be74b41cc73e3bc8e497ab48fa8afe0ea9007f7`
  - `legado-cross-ios.ipa`（14081793 B）：`254c5b6f2bb5d924165268ba326363adc49dfeae351a1528677e581d591b3def`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.38.apk`、`legado-cross-windows-x64-1.0.38.zip`、`legado-cross-linux-x64-1.0.38.tar.gz`、`legado-cross-macos-universal-1.0.38.zip`、`legado-cross-ios-1.0.38.ipa`、`SHA256SUMS-1.0.38.txt`（503 B，sha256 `a4b6c135b1fcddfe9abbc8613ded901fa4416d3eae86bdef60e5d26a920e0d90`）；旧名资产保留供 App 内更新。
- 本版内容与验证：同步 1.0.37 正式版发布信息、下载入口与更新清单；同步 1.0.37 正式版发布信息、下载入口与更新清单（PR #130）；构建来源 CI run `53251923404` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.38`，当前正式版标注 1.0.38，补 `v1.0.37`（1.0.37）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `d191ce49` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.38/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-02 发布记录（1.0.39 正式版 / v1.0.39）

- 正式版 [v1.0.39](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.39)（`映想 1.0.39`，Latest Release，Release id `507308877`）已创建，代码基线 `ebcc5eb6`（ebcc5eb69694535e8740087b038e442a494a7581）；构建 CI run [`53257951230`](https://github.com/Mr-cjf/legado-cross/actions/runs/53257951230) success（8 job：8 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（110062364 B）：`0dd888b0ddb3d78b6d202a4ebe5a07460a3ac1086e54e6c99dd393f74cfaf49f`
  - `legado-cross-windows-x64.zip`（18661078 B）：`19f37c41499147e91c6818f66ff6ba5ee49ee6f1aa22d5a8cfc52dabcccecc59`
  - `legado-cross-linux-x64.tar.gz`（15616780 B）：`a248d8b72b1ce9019393a65341061c55ba3a14761aef253c06ce5c3073c21280`
  - `SHA256SUMS.txt`（468 B）：`5c608974ef40ab8232beac52ed1e4624023fa22d17d0cddb1e49aaf688008320`
  - `legado-cross-macos-universal.zip`（31434137 B）：`122592eb4631b15b8c5418291373d8bba7b40aa4bfc309b38016ccebfe1ca95e`
  - `legado-cross-ios.ipa`（14204165 B）：`5b3157d76d4c07812facd4e72840274184652fce131729e23607a0ab6de6cf74`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.39.apk`、`legado-cross-windows-x64-1.0.39.zip`、`legado-cross-linux-x64-1.0.39.tar.gz`、`legado-cross-macos-universal-1.0.39.zip`、`legado-cross-ios-1.0.39.ipa`、`SHA256SUMS-1.0.39.txt`（503 B，sha256 `82e0bb33f0276488b57bc3c2b5e50f1ed272189aa581fdd5bc00a8694ca1ff92`）；旧名资产保留供 App 内更新。
- 本版内容与验证：同步 1.0.38 正式版发布信息、下载入口与更新清单；同步 1.0.38 正式版发布信息、下载入口与更新清单（PR #135）；构建来源 CI run `53257951230` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.39`，当前正式版标注 1.0.39，补 `v1.0.38`（1.0.38）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `ebcc5eb6` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.39/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-02 发布记录（1.0.40 正式版 / v1.0.40）

- 正式版 [v1.0.40](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.40)（`映想 1.0.40`，Latest Release，Release id `507322968`）已创建，代码基线 `50567b72`（50567b72800a8fb634662e68205985a4a4cae9b9）；构建 CI run [`53260675920`](https://github.com/Mr-cjf/legado-cross/actions/runs/53260675920) success（8 job：8 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（110082844 B）：`1de4040697aaa2b0a3787fa96cfd9db26a38a6258c233d51196185de53e266f6`
  - `legado-cross-windows-x64.zip`（18669348 B）：`2352f24f0e0d1b50285ef97265b6101c887139d0f69d7100362aef668cfa2fc1`
  - `legado-cross-linux-x64.tar.gz`（15623405 B）：`ed251834259a43f132d9d1916ef5bbeef5809a432dbbf2b993ef040b62077812`
  - `SHA256SUMS.txt`（468 B）：`4aa5c56d201544c60c9ee4b464643357c48f094435b73dba7feb65c9157562fa`
  - `legado-cross-macos-universal.zip`（31448237 B）：`2395237053c766d4a9d709828ddb58f13422bd4614ed4fe1cc3a675d913df4f6`
  - `legado-cross-ios.ipa`（14215086 B）：`63c6f1d8796e12f48d39ce53ceb3b44a223abdcf7723c24482638e6bb5b09135`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.40.apk`、`legado-cross-windows-x64-1.0.40.zip`、`legado-cross-linux-x64-1.0.40.tar.gz`、`legado-cross-macos-universal-1.0.40.zip`、`legado-cross-ios-1.0.40.ipa`、`SHA256SUMS-1.0.40.txt`（503 B，sha256 `63854d8e9cc59f0e62a067d54e729f0fe9d711eef1c394ece9a3510c395144e5`）；旧名资产保留供 App 内更新。
- 本版内容与验证：发现页书源按需加载（展开才解析分类）；将版本号升至 1.0.39+41；构建来源 CI run `53260675920` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.40`，当前正式版标注 1.0.40，补 `v1.0.39`（1.0.39）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `50567b72` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.40/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-02 发布记录（1.0.41 正式版 / v1.0.41）

- 正式版 [v1.0.41](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.41)（`映想 1.0.41`，Latest Release，Release id `507473484`）已创建，代码基线 `dba0c2b7`（dba0c2b771cdb041ddc608463fc915c04081ecd1）；构建 CI run [`53279989686`](https://github.com/Mr-cjf/legado-cross/actions/runs/53279989686) success（8 job：8 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（110172956 B）：`f97702cb8ccf05e0965845d0aaf920eb77cc37f2ce071146d9010bfb04e11097`
  - `legado-cross-windows-x64.zip`（18704656 B）：`268352133618d32014d7b80b428af19e610bbdd8119904507e360aa8f360e707`
  - `legado-cross-linux-x64.tar.gz`（15649207 B）：`bcccc51bd639bc16ad273b82ab198c1f5a56da8d944a3d0a0706272f590b0535`
  - `SHA256SUMS.txt`（468 B）：`51bd635f676ed4808f59997e1068d94df0be6d3d48e3429b863126eaeda6bbed`
  - `legado-cross-macos-universal.zip`（31502285 B）：`a543169979023ca1e22049bca00947b9221692e91082670a1870e7fb5813abb3`
  - `legado-cross-ios.ipa`（14239598 B）：`db2743771a2a28fe22a82ef686cd4e8b6c4093d06ee3656a6327a347aee264eb`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.41.apk`、`legado-cross-windows-x64-1.0.41.zip`、`legado-cross-linux-x64-1.0.41.tar.gz`、`legado-cross-macos-universal-1.0.41.zip`、`legado-cross-ios-1.0.41.ipa`、`SHA256SUMS-1.0.41.txt`（503 B，sha256 `1443a9af0c9343fbf546a97f992b72e3d080e14b1acdb47a273803fbb1a65eaf`）；旧名资产保留供 App 内更新。
- 本版内容与验证：同步 1.0.40 正式版发布信息、下载入口与更新清单；同步 1.0.40 正式版发布信息、下载入口与更新清单（PR #139）；构建来源 CI run `53279989686` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.41`，当前正式版标注 1.0.41，补 `v1.0.40`（1.0.40）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `dba0c2b7` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.41/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-02 发布记录（1.0.42 正式版 / v1.0.42）

- 正式版 [v1.0.42](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.42)（`映想 1.0.42`，Latest Release，Release id `507494887`）已创建，代码基线 `ec0a5008`（ec0a50081539af4ad37a5a50da893e5f958725de）；构建 CI run [`53284487389`](https://github.com/Mr-cjf/legado-cross/actions/runs/53284487389) success（8 job：8 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（110431004 B）：`9b6942bba56d2db7ca7589b6b488dcc25c40f28bac128b8ba8ad190a509078b7`
  - `legado-cross-windows-x64.zip`（18792896 B）：`b0aa9dc15ff265dfd55f48c566a816c3624fc8c9852131645bc9e317fef71b87`
  - `legado-cross-linux-x64.tar.gz`（15740528 B）：`7199f4325278073e9a8623fe8b0c24c015cdf1183f718e1047a1d55f90290874`
  - `SHA256SUMS.txt`（468 B）：`56f3954281900b388dd1c0c9e9285e42e3a2223bd4a7c2acc157f1e67cea4fde`
  - `legado-cross-macos-universal.zip`（31669378 B）：`869348aaae8e08e3a1424542f5f4114896bdc4b340b1e85f0284e0cf85bd86fc`
  - `legado-cross-ios.ipa`（14325844 B）：`10a02b8eac27618263afa1879a1dde013c0320d26b60ac68fa4615a9af0a6392`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.42.apk`、`legado-cross-windows-x64-1.0.42.zip`、`legado-cross-linux-x64-1.0.42.tar.gz`、`legado-cross-macos-universal-1.0.42.zip`、`legado-cross-ios-1.0.42.ipa`、`SHA256SUMS-1.0.42.txt`（503 B，sha256 `6e3a22c918bd7ad77eb7282a664d62556ba46b9be12629a9bba1408091690e47`）；旧名资产保留供 App 内更新。
- 本版内容与验证：同步 1.0.41 正式版发布信息、下载入口与更新清单；同步 1.0.41 正式版发布信息、下载入口与更新清单（PR #141）；构建来源 CI run `53284487389` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.42`，当前正式版标注 1.0.42，补 `v1.0.41`（1.0.41）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `ec0a5008` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.42/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-02 发布记录（1.0.43 正式版 / v1.0.43）

- 正式版 [v1.0.43](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.43)（`映想 1.0.43`，Latest Release，Release id `507517458`）已创建，代码基线 `f1731260`（f173126090c0edfe74dee97ac38b61fbbc9a1e3e）；构建 CI run [`53286865540`](https://github.com/Mr-cjf/legado-cross/actions/runs/53286865540) success（8 job：8 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（110537500 B）：`ff40e1fb0d87e0b438b9d3b27045af23364815a4e8e376bbb36775cb9267687b`
  - `legado-cross-windows-x64.zip`（18826748 B）：`a5260f7116d43bca60ff122b7179d176bcf43e0f9d799f251109e1da98152289`
  - `legado-cross-linux-x64.tar.gz`（15769880 B）：`73b00a979881109d668a5265bfbef51f1ae2023896dd06da4458ba34a33180df`
  - `SHA256SUMS.txt`（468 B）：`c8ede2046ff32892f9f66f4392e60147c173b34f1388d74844180b61d18eee78`
  - `legado-cross-macos-universal.zip`（31746090 B）：`2f27b84f9ea766c7f2b93abc7fc003de6a196d83f1dc83fb3d6c9a7da2ddbd13`
  - `legado-cross-ios.ipa`（14368626 B）：`9b70f48f8d37b1b21fc5307656ddfd29402dfa8b4a18d60dc3f6a91c89d5d17e`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.43.apk`、`legado-cross-windows-x64-1.0.43.zip`、`legado-cross-linux-x64-1.0.43.tar.gz`、`legado-cross-macos-universal-1.0.43.zip`、`legado-cross-ios-1.0.43.ipa`、`SHA256SUMS-1.0.43.txt`（503 B，sha256 `d58d42bd272e79ebabb4d7c207c953143eb47d4344b3ebe9bbf5b6296d4b4582`）；旧名资产保留供 App 内更新。
- 本版内容与验证：同步 1.0.42 正式版发布信息、下载入口与更新清单；同步 1.0.42 正式版发布信息、下载入口与更新清单（PR #143）；构建来源 CI run `53286865540` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.43`，当前正式版标注 1.0.43，补 `v1.0.42`（1.0.42）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `f1731260` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.43/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

### 2027-01-02 发布记录（1.0.44 正式版 / v1.0.44）

- 正式版 [v1.0.44](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.44)（`映想 1.0.44`，Latest Release，Release id `507562391`）已创建，代码基线 `3eddfadc`（3eddfadc2bbc1516ad335c7ade7d67d7ff863cee）；构建 CI run [`53292728755`](https://github.com/Mr-cjf/legado-cross/actions/runs/53292728755) success（8 job：8 success）。
- 六资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；本版另含 macOS 发行包）：
  - `legado-cross-android.apk`（145075704 B）：`7059d2da6755bd2b214b08609dc42a432cee64acec2d0c0ea0d75339a10d09ab`
  - `legado-cross-windows-x64.zip`（27873343 B）：`d4079ddcb5f35915ee00885cd1d379b5b26236fc64f61f547d4fd254e5815703`
  - `legado-cross-linux-x64.tar.gz`（27322062 B）：`2f8723865bda0edebf00dcb06f3f737767cb939287539414ec5a4c288efbf7fe`
  - `SHA256SUMS.txt`（468 B）：`7d8ee74378d7bdd83f1d072bb217bd24ccc967d8fba3dff9dbd918fd2f79fc1e`
  - `legado-cross-macos-universal.zip`（52063458 B）：`b2cfbc2d59b59514ea9c098ca0cc7396e56c8cfc85bcb45b468c27c79d655b3f`
  - `legado-cross-ios.ipa`（25261747 B）：`c7d10c0ef74ce0513e84804e96090dd372ad4eb54544132208177eb6d3fe9fa8`
- 另提供带版本号副本（6 个，与旧名资产逐字节一致）：`legado-cross-android-1.0.44.apk`、`legado-cross-windows-x64-1.0.44.zip`、`legado-cross-linux-x64-1.0.44.tar.gz`、`legado-cross-macos-universal-1.0.44.zip`、`legado-cross-ios-1.0.44.ipa`、`SHA256SUMS-1.0.44.txt`（503 B，sha256 `7d0aa6fb287baf6fc58da03284b9bb5583e80ef10f742699df5e25a958941b36`）；旧名资产保留供 App 内更新。
- 本版内容与验证：同步 1.0.43 正式版发布信息、下载入口与更新清单；同步 1.0.43 正式版发布信息、下载入口与更新清单（PR #145）；构建来源 CI run `53292728755` success（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。
- 发版后回写已同步：`README.md`（下载入口 / 版本说明 / 校验和链接切到 `v1.0.44`，当前正式版标注 1.0.44，补 `v1.0.43`（1.0.43）可直接覆盖升级，六资产与带版本号副本表述）、`docs/windows-install.md`（适用范围、代码基线 `3eddfadc` 与 SHA256SUMS 链接）、`docs/versions/app-self-update/README.md`（正式版检查更新边界）、`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、`docs/versions/README.md` 本需求索引状态；`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.44/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。
- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。

## 复核优化（第二轮）

针对 Icu 验收遗留问题做的一轮复核优化，共六项，均已入仓并带测试：

1. **`loginCheckJs` 的 `StrResponse` 成员契约**：`login_check_js.dart` 的 token 级改写补齐 Legado `StrResponse` 成员——`result.body()` / `result.url()` / `result.headers()` 改写为属性访问，`result.code()` / `result.code` → `result.statusCode`，`result.message()` / `result.message` 与 `result.isSuccessful()` / `result.isSuccessful` → 注入的辅助函数；全局 `result` 注入 `{body, url, statusCode, headers, message}`（`headers` 为公开白名单过滤后的响应头）。字符串 / 模板字面量 / 行块注释 / 正则字面量内的同名文本原样保留，`x.result.body()` 这类属性访问不改写，赋值形态不改写为函数调用。
2. **失败不静默 + 非 2xx 也执行登录检查**：`SourceParser._applyLoginCheckJs` 在 HTTP 状态判定之前、`bodyJs` 之前执行一次 `loginCheckJs`（非 2xx 响应同样执行）；未注入 JS 引擎、脚本执行失败、无结果或信封非法时降级为原响应并附固定诊断码 `E_LOGIN_CHECK`（`loginCheckFailedCode`，固定文案，不含脚本、响应正文、URL 或凭据），不再静默吞掉；脚本合法执行且未修改响应（`kind: original`）不产生诊断。
3. **验收 harness 入仓**：`apps/reader/tool/live_acceptance/`（`run.dart` + `README.md`）把真实联网六步固化为可重复命令与断言阈值（分类 ≥55 / 书单 ≥1 / 搜索 ≥30 / 详情 `name`+`coverUrl` 非空 / 目录 ≥100 / 正文 `imageBlocks>0`），每步带重试与耗时统计；`apps/reader/test/live_acceptance/live_acceptance_test.dart` 由 `LEGADO_LIVE_ACCEPTANCE=1` 门控（默认跳过，`flutter test` 不联网），书源 JSON 只由运行时 `--source` / `LEGADO_ACCEPTANCE_SOURCE` 提供，不入库。
4. **TLS reset 观测与多地址轮换 / 退避**：`SourceRequest.dnsIps`（去重后的全部已验证公网 IP 名单，与 `dnsIp` / `proxy` 互斥）交给连接层 `IpConnectionDialer`（`dart_io_source_http_client.dart`）：逐个 IP 拨号（必须 TCP + TLS 握手成功才算成功），失败销毁连接后按 100ms×2^n（封顶 1s、±20% 抖动）退避换下一个 IP，名单大于预算时随机轮转起点，总尝试预算 `maxConnectionAttempts=10` 与请求超时 / 取消共用截止时间；每次尝试记录脱敏统计（`ConnectionAttemptRecord`：IP / 耗时 / 错误类别 / 成功轮次，`lastAttempts` / `lastSuccessAttempt`）。`js_http_bridge.dart` 解析并校验全部地址、把全部公网地址交给 `dnsIps`，任一地址非公网即整体拒绝；Host 头、TLS SNI 与证书校验始终使用原域名。新增测试 `apps/reader/test/core/engine/dart_io_source_http_client_retry_test.dart`（14 项）。
5. **书源→引擎能力静态审计器**：`apps/reader/tool/source_audit/`（`audit.dart` + `README.md`）对书源规则文本做静态能力盘点（JS 宿主成员、模板占位、选择器语法、正文规则取值），输出文本或 JSON 报告与风险汇总，不执行脚本、不联网、不改书源；测试 `apps/reader/test/tool/source_audit_test.dart`（28 项）。
6. **record / replay 双轨验收**：`apps/reader/tool/live_acceptance/replay.dart` 提供 `RecordingSourceHttpClient`（真实联网录制并脱敏，移除 `set-cookie` / `cookie` / `authorization` 等敏感头）与 `ReplaySourceHttpClient`（按 URL 回放，未命中抛 `ReplayMissException` 且不当作可重试网络错误），`run.dart --record` / `--replay` 用同一套断言离线可跑；测试 `apps/reader/test/live_acceptance/live_acceptance_replay_test.dart`（10 项，合成 HTML，不联网）。

验证：`flutter test` 全量 3139 通过 / 9 跳过；`flutter analyze` 0 issues；harness 真实联网 6 步断言通过；replay 10 条测试通过；audit 28 条测试通过。真实书源 JSON、录制 fixture 与抓取样本仍不入库。

## 真机反馈修复（1.0.10+11）

`1.0.9+10` 真机验收反馈两个问题：发现页逐源失败只显示「解析失败」（看不出原因），搜索在慢源下长期卡死（loading 不退出）。本轮针对反馈做日志详细化与发现 / 搜索逐源超时重试：

1. **日志与错误诊断详细化**：
   - `SourceOperationLog` 新增 `detail` 与 `stack`（堆栈摘要）可选字段：写入前统一脱敏（URL 只保留 `scheme://host/…`、疑似凭据键值替换为 `***`、空白压缩并限长），事件行下方追加 `↳ 详情:` / `↳ 堆栈:` 续行；解析失败按 `ParserException` 细分为七类——超时 / 网络 / JS 异常 / 格式错误 / 无匹配 / 能力缺失 / 规则缺失。
   - 发现页逐源记录失败原因（错误类别 + `detail` + 堆栈），单源异常用 catch-all 捕获不再中断整页，`loading` 在 `finally` 中复位（带代次守卫，避免页面已销毁或新一轮加载时误复位）。
   - 搜索不再吞错：单源搜索失败写入操作日志并向调用方抛出可展示的失败信息（附重试次数），「正常无匹配」与「搜索出错」分开记录。
2. **超时与重试**：
   - JS 桥超时改抛 `JsHttpTimeoutException`（保留内部码 `timeout`），对外诊断码归为 `E_HTTP`（可重试），不再落到 `E_JS_EXCEPTION`。
   - 逐源解析重试策略（`parser_retry.dart`）仅对瞬态错误（`E_HTTP` / 超时类）重试：发现页 30s 超时 + 最多 2 次重试，搜索 30s 超时 + 最多 1 次重试（重试间隔均为 500ms）。
3. **验证**：`flutter test` 全量 3165 通过 / 9 跳过（0 失败）；`flutter analyze` 0 issues。

## 发现分类缓存与 IP 亲和（1.0.11+12）

本轮为发现页补上持久化分类缓存与连接层 IP 亲和，两类缓存均持久化在本地：

1. **发现分类持久化缓存（`DiscoverCatalogCache`）**：以 `sourceKey + exploreUrl` 生成指纹缓存发现分类；命中缓存直接展示（不联网），未命中才联网拉取并回写；书源或 `exploreUrl` 指纹变化时失效重拉；拉取失败保留旧缓存并向用户提示；手动刷新强制重拉；书源删除后清理对应孤儿缓存。
2. **IP 亲和缓存（`IpAffinityCache`）**：按 host 记住上次成功连接的 IP，下次拨号时优先排序；持久化存储，TTL 30 分钟、上限 32 条；连接失败清除对应记录。仅影响候选 IP 的排序，既有安全校验（地址校验、TLS SNI / Host / 证书校验等）不变。
3. **验证**：`flutter test` 全量 3192 通过 / 9 跳过；`flutter analyze` 0 issues。

## 发现书源按需加载（2027-01-02 改造）

上一节记录的是 `1.0.11+12` 当时「进入发现页即逐源解析并写缓存」的行为，作为历史事实保留。本次改造把分类加载改为按展开书源按需触发，`DiscoverCatalogCache` 的持久化与指纹失效语义沿用；当前行为如下：

1. **打开发现页只列本地轻量书源**：仅读取本地书源仓库，列出启用发现且配置了 `exploreUrl` 的轻量书源（名称、分组、筛选、总数）；默认全部收起，不解析 `exploreUrl`、不联网、不读写分类缓存。目录行去掉「N 个入口」副标题与读屏入口数播报，只保留名称与分组。
2. **展开某书源才加载该源分类**：分类加载状态只在对应书源面板内局部展示——加载中、有分类、空态、失败并可「重试」、刷新失败标出旧缓存（`显示的是缓存，刷新失败…`）；其他书源不受影响、可继续操作。同一源依次复用内存中已有结果（`ready` / `empty` / `error`）与同源在途请求；首次加载才读磁盘缓存（`sourceKey + exploreUrl` 指纹匹配且含可用分类入口才命中），未命中才联网解析，不重复解析。收起只隐藏面板，不清空结果、不取消已开始的请求。
3. **刷新（顶部「刷新」/ 下拉刷新）**：先重读本地目录（书源仓库），随后仅对当前已展开且仍存在的书源强制刷新分类（跳过内存与磁盘缓存、联网并覆盖缓存）；全部收起时只重读目录、零分类解析。已在加载中的源不重复发起，各源完成后各自显示。
4. **「去逛逛」定向进入**：从书源管理 / 添加书源等入口定向进入时，只展开（其余源收起）并自动加载目标书源分类；清空筛选与旧书单，回到分类视图，不自动选中任何具体分类。
5. **点具体分类入口才联网取书单**：分类点击仍走 `CategoryBookList` / `exploreBooks` 联网链路，行为不变。
6. **缓存批量读写**：`DiscoverCatalogCache` 新增 `loadOne(sourceKey, fingerprint)`（只反序列化目标书源，不解析其他源）与 `saveAll(writes)`（同一批次只读一次、合并后在内存中一次落盘，消除逐源整文件重写）；`save` 等价于单条 `saveAll`；存取仍为 `schemaVersion: 1` 顶层 JSON，v1 格式兼容。指纹不匹配、源不存在、文件缺失或损坏返回未命中；失败 / 空结果不写缓存，成功结果在请求仍有效时才写缓存。
7. **失效规则沿用**：书源被删除、关闭发现或 `exploreUrl` 变化时作废该源的内存分类与在途结果，解析器更换时全部作废；迟到的旧请求不得覆盖当前状态；孤儿缓存清理语义不变。

验收点见下方「验收标准」末尾新增项。

## connect 拒绝原因可见化与重试分类（1.0.12+13）

本轮把 JS HTTP 桥的内部拒绝原因从「一律 `E_JS_EXCEPTION`」改为可见、可分类，并按原因决定是否重试：

1. **15 种内部拒绝码 → 对外诊断码 + `reasonCode`**：`JsHttpBridgeException` 实现 `JsAsyncHostDiagnosticError`，`code` 仍保留桥内部原因码（15 种固定枚举：`destination_unverified` / `transport_failed` / `timeout` / `private_network_denied` / `origin_denied` / `redirect_denied` / `header_not_allowed` / `sensitive_header_denied` / `response_not_publishable` / `invalid_request` / `unsupported_bridge` / `request_limit` / `request_body_too_large` / `response_too_large` / `cancelled`），另把内部原因码作为 `reasonCode` 传给上层诊断与日志；`JsAsyncHost` 优先用 `diagnosticCode` 作为 JS Promise 的拒绝错误码（错误消息仍为固定文案，不含 URL / 参数 / 异常原文）。
   - `E_HTTP`（可重试）：`destination_unverified` / `transport_failed` / `timeout`。
   - `E_PERMISSION_DENIED`（不可重试）：`private_network_denied` / `origin_denied` / `redirect_denied` / `header_not_allowed` / `sensitive_header_denied` / `response_not_publishable`。
   - `E_RESOURCE_LIMIT`：`request_limit` / `request_body_too_large` / `response_too_large`。
   - `E_MEMBER_UNSUPPORTED`：`unsupported_bridge`；`E_CANCELLED`：`cancelled`；`E_JS_EXCEPTION`：`invalid_request` 及未知原因。
2. **日志 `detail` 输出 `reason=`**：`SourceOperationLog` 的错误 `detail` 行新增 `reason=<内部原因码>`（白名单外一律记为 `unknown`，避免把脚本或异常原文写进日志），与既有 `code=` 并列，便于区分「网络抖动」与「被安全校验拒绝」。
3. **重试分类**：`isRetryableParserError` 明确 `E_PERMISSION_DENIED` 与 `E_RESOURCE_LIMIT` / `E_CANCELLED` / `E_JS_EXCEPTION` 等一样不可重试；只有 `E_HTTP`（含桥的 `destination_unverified` / `transport_failed` / `timeout`）等瞬态错误走既有的逐源超时重试。
4. **验证**：`flutter test` 全量 3205 通过 / 9 跳过（0 失败）；`flutter analyze` 0 issues。

## 发现页 private_network_denied 修复（1.0.14+15）

`1.0.14+15` 修复 Icu 书源发现页解析失败（此前在代理 / TUN 网络下报 `private_network_denied`、关代理时报网络 / JS 异常）。本轮做三类改动：

1. **书源网络跟随系统（不再 pin DNS）**：JS 桥与普通书源请求都不再把 DNS 解析结果 pin 成固定 IP 后直连，也不再发送前解析域名做公网预校验与 `dnsIp` / `dnsIps` 轮换；静态公网主机校验、同源校验（含逐跳重定向）、TLS 证书与主机名校验全部保留，`private_network_denied` 仅用于静态校验情形。代价是放弃 DNS rebinding 防护（见 Release「已知限制」）。
2. **适配 Android Wi-Fi 系统代理**：新增 `legado/system_proxy` 原生通道（`SystemProxyChannel.kt`，在 `MainActivity.kt` 注册）与 `ACCESS_NETWORK_STATE` 权限；Dart 侧新增 `SystemProxyProvider`（缓存 30 秒，按目标主机判断排除列表）；优先级为显式 `SourceRequest.proxy` > 系统代理 > 直连。PAC 尚不支持，一律降级直连并记录 `pac_unsupported_fallback_direct`。
3. **DoH 兜底解析**：新增 `DohResolver`（Google DoH `dns.google/resolve` 固定 IP `8.8.8.8`、阿里 DoH `dns.alidns.com/resolve` 固定 IP `223.5.5.5`，按原域名做 SNI 与证书校验），仅在直连路径且请求尚未发出（连接阶段）失败时固定公网 IP 重试一次；结果只保留公网地址、IPv4 优先、缓存 60 秒、单端点超时 4 秒、仅 A 查询。可观测字段 `lastDohFallback` / `lastDohIps` / `lastProxySource` / `lastProxyDiagnostic` 经白名单写入日志。

验证：`flutter test` 全量 3259 通过 / 9 跳过 / 0 失败；`flutter analyze` 0 issues。真机验收未做（Android 开 / 关代理两场景与 Windows / iOS / macOS / Linux 实机均待验证）。

## 验收标准

- [x] 真实联网六阶段（发现分类 / 书单 / 搜索 / 详情 / 目录 / 正文）全部通过，结果为 57 分类、3 书单、37 搜索、128 章、25 图片块；证据见 [证据入口](../../evidence/icu-live-acceptance/README.md) 与仓库外 `/root/workspace/handoff/icu-acceptance/`。
- [x] 两轮共 8 项修复各带回归用例：`js_host_await_connect_test.dart`（前置语句 + 同步 IIFE 自动 await）、`rule_engine_test.dart` 与 `search_list_container_and_merge_test.dart`（列表容器 `&&`）、`explore_rule_fallback_test.dart`（发现阶段不过滤 `checkKeyWord`）、`book_info_test.dart`（`book` 上下文与 `coverUrl`）、`content_source_blocks_test.dart`（type 0 + `FULL`）、`js_http_transport_error_test.dart`（传输失败 `E_HTTP` / 跨源仍 `E_JS_EXCEPTION` / `parseExploreUrlAsync` 归类）、`login_check_js_test.dart`（`result.body()`/`result.url()` 改写与信封解析，真实 `JsInterpreterEvaluator` 执行 4 项）、`js_http_bridge_source_gaps_test.dart`（书源请求头继承 3 项、Cookie 开关透传 3 项、逐跳 3xx 与安全校验 10 项、evaluator/parser 集成 2 项）。
- [x] 离线全量验证：`flutter test --no-pub` 输出 `+3079 ~8: All tests passed!`（0 失败、8 跳过）；`flutter analyze --no-pub` 输出 `No issues found!`。
- [x] 能力矩阵 `docs/compat/legado-capability-matrix.md` 与实际行为、行号一致。
- [x] 本次提交不含真实书源 JSON、抓取样本与 `/tmp` harness 脚本；证据包在仓库外。
- [x] 复核优化六项已入仓并带测试：`loginCheckJs` 的 `StrResponse` 成员契约、失败不静默 + 非 2xx 也执行登录检查（诊断 `E_LOGIN_CHECK`）、验收 harness 入仓、`SourceRequest.dnsIps` + `IpConnectionDialer` 多地址轮换 / 退避、书源能力静态审计器、record / replay 双轨；`flutter test` 全量 3139 通过 / 9 跳过，`flutter analyze` 0 issues。
- [ ] 发现书源按需加载改造（2027-01-02，待验收）：打开发现页仅本地列出轻量书源（名称 / 分组 / 筛选 / 总数）且默认全部收起，不解析 `exploreUrl`、不联网、不读写分类缓存，目录行与读屏不再出现入口数；展开书源才加载该源分类并在源面板局部展示 loading / 成功 / 空 / 失败+重试 / 旧缓存兜底，内存、在途请求、磁盘（指纹匹配）依次命中不重复解析；顶部与下拉刷新只重读本地目录并仅刷新已展开源，全收起时零解析；「去逛逛」自动展开并加载目标源、不自动选中分类；点具体分类仍走 `CategoryBookList` / `exploreBooks` 联网；`DiscoverCatalogCache.loadOne` / `saveAll` 批量写入并保持 v1 格式兼容。
- [ ] 真机与发布验收（本轮未做，不纳入本分支完成判定）。

## 依赖与待确认事项

- 已知限制（第二轮整改后仅余站点侧因素）：
  - 站点多 IP 多数 TLS reset：重试 10 次仍可能失败，复现需按已知限制判断（run8 发现分类第 4 次尝试、搜索第 5 次尝试才成功）。
  - 站点偶发风控：分类页可能返回人机验证页，书源脚本会调用 `java.startBrowserAwait` 走 Android WebView 弹窗验证；纯 Dart harness 无 WebView 宿主时该调用固定返回 `E_CAPABILITY_UNSUPPORTED`，本次表现为 run8-try1 的 `E_JS_EXCEPTION`，重试轮成功。
  - 第一轮记录的两项 JS 宿主缺口已修复：`loginCheckJs` 已接入响应流程并支持 `result.body()`/`result.url()` 信封通道；`java.connect` 已继承书源请求头（含 UA）、透传 `enabledCookieJar` 并支持逐跳安全 3xx。
  - 登录流程（`loginUrl` / `loginUi`）仍未实现，非本轮验收范围。
- 真机验收按授权与发布流程另行执行；本需求分支的提交、推送与 PR 合并已完成，`1.0.9+10` 已发布 `preview-394d901`、`1.0.10+11` 已发布 `preview-14d0a2d`、`1.0.11+12` 已发布 `preview-614359c`、`1.0.12+13` 已发布 `preview-8204dcb`、`1.0.14+15` 已发布 `preview-c6af740`、`1.0.15+16` 已发布 `preview-cb0aa73`、`1.0.16+17` 已发布 `preview-3356371`、`1.0.16+17` 再次发布 `preview-d0b1b26`、`1.0.18+19` 已发布 `preview-d21be94`、`1.0.19` 正式版已发布 `v1.0.19`、`1.0.20` 正式版已发布 `v1.0.20`、`1.0.21` 正式版已发布 `v1.0.21`、`1.0.22` 正式版已发布 `v1.0.22`、`1.0.23` 正式版已发布 `v1.0.23`、`1.0.24` 正式版已发布 `v1.0.24`、`1.0.25` 正式版已发布 `v1.0.25`、`1.0.26` 正式版已发布 `v1.0.26`、`1.0.27` 正式版已发布 `v1.0.27`、`1.0.28` 正式版已发布 `v1.0.28`、`1.0.31` 正式版已发布 `v1.0.31`、`1.0.32` 正式版已发布 `v1.0.32`、`1.0.33` 正式版已发布 `v1.0.33`、`1.0.34` 正式版已发布 `v1.0.34`、`1.0.35` 正式版已发布 `v1.0.35`、`1.0.36` 正式版已发布 `v1.0.36`、`1.0.37` 正式版已发布 `v1.0.37`、`1.0.38` 正式版已发布 `v1.0.38`、`1.0.39` 正式版已发布 `v1.0.39`、`1.0.40` 正式版已发布 `v1.0.40`、`1.0.41` 正式版已发布 `v1.0.41`、`1.0.42` 正式版已发布 `v1.0.42`、`1.0.43` 正式版已发布 `v1.0.43`、`1.0.44` 正式版已发布 `v1.0.44`，均已完成发版后回写（见「2026-12-31 发布记录」与「2027-01-01 发布记录」）。

## 关联文档

- [版本与功能分支规范](../README.md)
- [需求文档模板](../_template.md)
- [Git 工作流规范](../../standards/git-workflow.md)
- [Legado 能力矩阵](../../compat/legado-capability-matrix.md)
- [Icu 书源真实联网验收证据入口](../../evidence/icu-live-acceptance/README.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-30 | 用户明确授权本地提交、推送分支并开 PR，要求补齐该分支绑定的主需求文档 | 原无该分支绑定的需求文档、无验收记录 → 新建唯一绑定主文档，纳入本次 6 项修复与真实联网验收事实 | 本文档、[版本与功能分支规范](../README.md) 需求索引 | 新建本文件并登记索引；未改其它 managed 文件正文；未改版本号，未发版 |
| 2026-12-30 | 第二轮整改：补齐 Icu 验收记录为「未实现/限制」的两处 JS 宿主缺口并重新验证 | 原记录 `loginCheckJs` 未接入响应流程、`java.connect` 不继承书源请求头/Cookie 且拒绝 3xx → 改为已修复（`loginCheckJs` 接入响应流程 + `result.body()`/`result.url()` 信封通道；`java.connect` 继承白名单书源 header 含 UA / 透传 `enabledCookieJar` / 逐跳安全 3xx）；全量测试由 `+3053 ~8` 更新为 `+3079 ~8`，真实联网以 run8 为准 | 本文档、[证据入口](../../evidence/icu-live-acceptance/README.md)、[Legado 能力矩阵](../../compat/legado-capability-matrix.md)、仓库外证据包 | 更新阶段成果、验收标准与已知限制；已知限制仅留站点网络波动与偶发风控；未改版本号，未发版 |
| 2026-12-31 | 用户授权发版，做 1.0.9+10 版本号与文档准备 | 原「本轮不做版本号变更」、版本号 `1.0.8+9`、需求状态「待验收（待 PR 评审与合并）」 → 版本号升 `1.0.9+10`；需求状态更新为已合并（PR #8 合并 `03bfb8c`）且版本号就绪待发布 | `apps/reader/pubspec.yaml`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 只改 `pubspec.yaml` 的 `version` 与两份文档的状态 / 记录；未改代码与 lock；真机验收与发布仍待执行 |
| 2026-12-31 | 用户授权发版后回写发布信息与下载入口 | 原「版本号就绪待发布、发布记录待发版后回写」 → `1.0.9+10` 已发布 `preview-394d901`（Release id `504265132`，CI run `52793976920` success），补录三资产 sha256 与已同步清单 | `updates/preview.json`、`README.md`、`docs/windows-install.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2026-12-31 | 「1.0.9+10」真机反馈发现页「解析失败」与搜索卡死，用户授权修复并升版「1.0.10+11」 | 原版本号 `1.0.9+10`、无真机反馈修复记录 → 追加「真机反馈修复（1.0.10+11）」一节并升版 `1.0.10+11` | `apps/reader/pubspec.yaml`、本文档 | 只改 `pubspec.yaml` 的 `version` 并追加本节与变更记录；日志详细化与重试实现见代码提交；未改 lock |
| 2026-12-31 | 用户授权发版后回写 1.0.10+11 发布信息与下载入口 | 原「1.0.10+11 升版完成、发布记录待发版后回写」 → `1.0.10+11` 已发布 `preview-14d0a2d`（Release id `504791307`，CI run `52881793405` success），补录三资产 sha256 与已同步清单 | `updates/preview.json`、`README.md`、`docs/windows-install.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2026-12-31 | 用户授权发版后回写 1.0.11+12 发布信息与下载入口 | 原「1.0.11+12 升版完成、发布记录待发版后回写」 → `1.0.11+12` 已发布 `preview-614359c`（Release id `504949615`，CI run `52904338593` success），补录三资产 sha256 与已同步清单 | `updates/preview.json`、`README.md`、`docs/windows-install.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2026-12-31 | 用户授权发版后回写 1.0.12+13 发布信息与下载入口 | 原「1.0.12+13 升版完成、发布记录待发版后回写」 → `1.0.12+13` 已发布 `preview-8204dcb`（Release id `505013103`，CI run `52916314224` success），补录三资产 sha256 与已同步清单 | `updates/preview.json`、`README.md`、`docs/windows-install.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2026-12-31 | 用户授权发版后回写 1.0.14+15 发布信息与下载入口 | 原「1.0.14+15 升版完成、发布记录待发版后回写」 → `1.0.14+15` 已发布 `preview-c6af740`（Release id `505462488`，CI run `52978797981` success），补录三资产 sha256 与已同步清单 | `updates/preview.json`、`README.md`、`docs/windows-install.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2026-12-31 | 用户授权发版后回写 1.0.15+16 发布信息与下载入口 | 原「1.0.15+16 升版完成、发布记录待发版后回写」 → `1.0.15+16` 已发布 `preview-cb0aa73`（Release id `505685044`，CI run `53011760048` success），补录三资产 sha256 与已同步清单 | `updates/preview.json`、`README.md`、`docs/windows-install.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2026-12-31 | 用户授权发版后回写 1.0.16+17 发布信息与下载入口 | 原「1.0.16+17 升版完成、发布记录待发版后回写」 → `1.0.16+17` 已发布 `preview-3356371`（Release id `505821074`，CI run `53034363454` success），补录五资产 sha256 与已同步清单 | `updates/preview.json`、`README.md`、`docs/windows-install.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2026-12-31 | 用户授权发版后回写 1.0.16+17（preview-d0b1b26）发布信息与下载入口 | 原「1.0.16+17 已发布 `preview-3356371`」 → `1.0.16+17` 再次发布 `preview-d0b1b26`（Release id `505825344`，CI run `53034589886` success，代码基线 `d0b1b263`；PR #28 合并 `d0b1b26`），补录三资产 sha256 与已同步清单 | `updates/preview.json`、`README.md`、`docs/windows-install.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 用户授权发版后回写 1.0.18+19 发布信息与下载入口 | 原「1.0.17+18 已发布 `preview-4f6cc58`」 → `1.0.18+19` 已发布 `preview-d21be94`（Release id `505968996`，CI run `53060153620` success，代码基线 `d21be949`；PR #37 合并 `d21be94`），补录三资产 sha256 与已同步清单 | `updates/preview.json`、`README.md`、`docs/windows-install.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 用户授权发布 1.0.19 正式版后回写发布信息与下载入口 | 原「`1.0.18+19` 已发布 `preview-d21be94`」 → `1.0.19` 正式版已发布 `v1.0.19`（Release id `506085881`，CI run `53080525990` success，代码基线 `cc0d85cd`；PR #39 合并 `cc0d85c`），补录四资产 sha256 与已同步清单；`updates/preview.json` 不因正式版而改 | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 用户授权发布 1.0.20 正式版后回写发布信息与下载入口 | 原「`1.0.19` 正式版已发布 `v1.0.19`」 → `1.0.20` 正式版已发布 `v1.0.20`（Release id `506167309`，CI run `53094088095` success，代码基线 `c14a127a`；PR #42 合并 `c14a127a`），补录四资产与带版本号副本 sha256 与已同步清单；`updates/preview.json` 不因正式版而改 | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 用户授权发布 1.0.21 正式版后回写发布信息与下载入口 | 原「`1.0.20` 正式版已发布 `v1.0.20`」 → `1.0.21` 正式版已发布 `v1.0.21`（Release id `506237318`，CI run `53105013390` success，代码基线 `ee248630`；PR #45 合并 `ee248630`），补录四资产与带版本号副本 sha256 与已同步清单；`updates/preview.json` 不因正式版而改 | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 用户授权发布 1.0.22 正式版后回写发布信息与下载入口 | 原「`1.0.21` 正式版已发布 `v1.0.21`」 → `1.0.22` 正式版已发布 `v1.0.22`（Release id `506273759`，CI run `53111062068` success，代码基线 `56e08db5`；PR #50 合并 `56e08db5`、PR #46 合并 `eec4993`），补录四资产与带版本号副本 sha256 与已同步清单；`updates/preview.json` 不因正式版而改 | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 自动同步 1.0.23 正式版发布信息与下载入口 | 原「`1.0.22` 正式版已发布 `v1.0.22`」 → `1.0.23` 正式版已发布 `v1.0.23`（Release id `506320541`，CI run `53113259258` success，代码基线 `b1a49bd3`），补录四资产与带版本号副本 sha256 与已同步清单；`updates/preview.json` 不因正式版而改 | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 自动同步 1.0.24 正式版发布信息与下载入口 | 原「`1.0.23` 正式版已发布 `v1.0.23`」 → `1.0.24` 正式版已发布 `v1.0.24`（Release id `506363461`，CI run `53124558788` success，代码基线 `9cb181ea`），补录四资产与带版本号副本 sha256 与已同步清单；`updates/preview.json` 不因正式版而改 | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 校正 1.0.24 正式版自动同步数据 | 原自动同步写入「Release id `506362009`、CI run `53125159675`、代码基线 `da594ba7`」与不匹配的 Windows ZIP（17472982 B / `600b246c…`）、`SHA256SUMS.txt`（`43eb5675…`）、`SHA256SUMS-1.0.24.txt`（`d56621bb…`）校验值 → 按 GitHub API 实测改为 Release id `506363461`、CI run `53124558788`（`workflow_dispatch`，18 job：13 success / 5 skipped）、代码基线 `9cb181ea`（`9cb181ea4aea666d0fdfb305dffbec98d7be2924`）与正确校验值（Windows ZIP 17472983 B / `eee1069d…`、`SHA256SUMS.txt` `7ebb5e26…`、`SHA256SUMS-1.0.24.txt` `2090f8f5…`） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 仅校正文档中的发布数据；未改代码、版本号、workflows 与 `updates/*.json`（`updates/preview.json` 首条仍为 `v1.0.23`，`updates/releases.json` 的 Release body 仍含旧 run 号，是否同步另行决定）；真机验收仍未做 |
| 2027-01-01 | 自动同步 1.0.25 正式版发布信息与下载入口 | 原「`1.0.24` 正式版已发布 `v1.0.24`」 → `1.0.25` 正式版已发布 `v1.0.25`（Release id `506371570`，CI run `53126681760` success，代码基线 `fef14c24`），补录四资产与带版本号副本 sha256 与已同步清单；`updates/preview.json` 不因正式版而改 | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 自动同步 1.0.26 正式版发布信息与下载入口 | 原「`1.0.25` 正式版已发布 `v1.0.25`」 → `1.0.26` 正式版已发布 `v1.0.26`（Release id `506426340`，CI run `53133055654` success，代码基线 `c4e949f`），补录四资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 校正 1.0.26 正式版自动同步数据（Release 已按新构建重建） | 原自动同步写入「Release id `506410728`、CI run `53132144864`、代码基线 `d3013339`」与不匹配的 Android APK（106760932 B / `e8862b26…`）、Windows ZIP（17498475 B / `e57bf1b8…`）、Linux tarball（14506367 B / `6679a4d8…`）、`SHA256SUMS.txt`（`dbe83a4f…`）、`SHA256SUMS-1.0.26.txt`（`74f93bcd…`）校验值，条目 body 仍为旧自动发布说明 → 按 GitHub API 实测改为 Release id `506426340`、CI run `53133055654`（`push`，18 job：13 success / 5 skipped）、代码基线 `c4e949f`（`c4e949f0011590d3c4dd2c0123f725896a35a0b0`）与正确字节数 / sha256（Android 106818276 B / `633d07ba…`、Windows 17510963 B / `5a084404…`、Linux 14523541 B / `79123cb7…`、`SHA256SUMS.txt` `9d9c9d11…`、`SHA256SUMS-1.0.26.txt` `48aa9245…`），条目 body 换为重建后的 Release 说明 | `updates/releases.json`、`updates/preview.json`、`docs/versions/icu-live-acceptance/README.md`、`docs/windows-install.md` | 仅校正文档与两份更新清单中的发布数据；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 自动同步 1.0.27 正式版发布信息与下载入口 | 原「`1.0.26` 正式版已发布 `v1.0.26`」 → `1.0.27` 正式版已发布 `v1.0.27`（Release id `506479327`，CI run `53140750291` success，代码基线 `4b47016b`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 自动同步 1.0.28 正式版发布信息与下载入口 | 原「`1.0.27` 正式版已发布 `v1.0.27`」 → `1.0.28` 正式版已发布 `v1.0.28`（Release id `506527823`，CI run `53146718686` success，代码基线 `caf9d646`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 自动同步 1.0.31 正式版发布信息与下载入口 | 原「`1.0.28` 正式版已发布 `v1.0.28`」 → `1.0.31` 正式版已发布 `v1.0.31`（Release id `506710486`，CI run `53171244145` success，代码基线 `1efdff37`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 自动同步 1.0.32 正式版发布信息与下载入口 | 原「`1.0.31` 正式版已发布 `v1.0.31`」 → `1.0.32` 正式版已发布 `v1.0.32`（Release id `506786881`，CI run `53181990315` success，代码基线 `a8836257`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 自动同步 1.0.33 正式版发布信息与下载入口 | 原「`1.0.32` 正式版已发布 `v1.0.32`」 → `1.0.33` 正式版已发布 `v1.0.33`（Release id `506847895`，CI run `53189321433` success，代码基线 `fc9691f4`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 自动同步 1.0.34 正式版发布信息与下载入口 | 原「`1.0.33` 正式版已发布 `v1.0.33`」 → `1.0.34` 正式版已发布 `v1.0.34`（Release id `506922892`，CI run `53199703599` success，代码基线 `243f865b`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-01 | 自动同步 1.0.35 正式版发布信息与下载入口 | 原「`1.0.34` 正式版已发布 `v1.0.34`」 → `1.0.35` 正式版已发布 `v1.0.35`（Release id `506951514`，CI run `53203631059` success，代码基线 `9c0b2b93`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-02 | 自动同步 1.0.36 正式版发布信息与下载入口 | 原「`1.0.35` 正式版已发布 `v1.0.35`」 → `1.0.36` 正式版已发布 `v1.0.36`（Release id `507199330`，CI run `53241956547` success，代码基线 `1b92065c`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-02 | 自动同步 1.0.37 正式版发布信息与下载入口 | 原「`1.0.36` 正式版已发布 `v1.0.36`」 → `1.0.37` 正式版已发布 `v1.0.37`（Release id `507242528`，CI run `53247661896` success，代码基线 `55e94864`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-02 | 自动同步 1.0.38 正式版发布信息与下载入口 | 原「`1.0.37` 正式版已发布 `v1.0.37`」 → `1.0.38` 正式版已发布 `v1.0.38`（Release id `507269209`，CI run `53251923404` success，代码基线 `d191ce49`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-02 | 自动同步 1.0.39 正式版发布信息与下载入口 | 原「`1.0.38` 正式版已发布 `v1.0.38`」 → `1.0.39` 正式版已发布 `v1.0.39`（Release id `507308877`，CI run `53257951230` success，代码基线 `ebcc5eb6`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-02 | 发现书源按需加载改造（当前工作区实现） | 原发现页打开即逐源解析发现分类、目录行显示/播报「N 个入口」→ 打开只读本地目录并默认全部收起（不解析 `exploreUrl`、不联网、不读写分类缓存）；展开某源才加载该源分类（局部 loading / 成功 / 空 / 失败重试 / 旧缓存兜底；内存 → 在途 → 磁盘指纹依次命中）；刷新重读目录并仅刷新已展开源（全收起零解析）；「去逛逛」自动展开加载目标源、不自动选中分类；点分类入口仍走 `CategoryBookList` / `exploreBooks` 联网；`DiscoverCatalogCache` 新增 `loadOne` / `saveAll` 批量写入并保留 v1 格式兼容 | 本文档（行为说明、验收点、变更记录）；发现页与 `discover_catalog_cache.dart` 实现及相关测试由实现任务另行提交 | 追加「发现书源按需加载（2027-01-02 改造）」一节与验收点；旧版本历史记录与旧验收事实不改写；未改代码 / 测试、未运行 Flutter 构建或测试、未提交 |
| 2027-01-02 | 自动同步 1.0.40 正式版发布信息与下载入口 | 原「`1.0.39` 正式版已发布 `v1.0.39`」 → `1.0.40` 正式版已发布 `v1.0.40`（Release id `507322968`，CI run `53260675920` success，代码基线 `50567b72`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-02 | 自动同步 1.0.41 正式版发布信息与下载入口 | 原「`1.0.40` 正式版已发布 `v1.0.40`」 → `1.0.41` 正式版已发布 `v1.0.41`（Release id `507473484`，CI run `53279989686` success，代码基线 `dba0c2b7`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-02 | 自动同步 1.0.42 正式版发布信息与下载入口 | 原「`1.0.41` 正式版已发布 `v1.0.41`」 → `1.0.42` 正式版已发布 `v1.0.42`（Release id `507494887`，CI run `53284487389` success，代码基线 `ec0a5008`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-02 | 自动同步 1.0.43 正式版发布信息与下载入口 | 原「`1.0.42` 正式版已发布 `v1.0.42`」 → `1.0.43` 正式版已发布 `v1.0.43`（Release id `507517458`，CI run `53286865540` success，代码基线 `f1731260`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
| 2027-01-02 | 自动同步 1.0.44 正式版发布信息与下载入口 | 原「`1.0.43` 正式版已发布 `v1.0.43`」 → `1.0.44` 正式版已发布 `v1.0.44`（Release id `507562391`，CI run `53292728755` success，代码基线 `3eddfadc`），补录六资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；真机验收仍未做 |
