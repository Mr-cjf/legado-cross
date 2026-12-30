# icu-live-acceptance：Icu 书源真实联网验收与解析 / JS 宿主能力缺口修复

| 字段 | 内容 |
| --- | --- |
| 需求标识 | icu-live-acceptance |
| 需求名称 | 以真实 Icu 书源做六阶段端到端联网验收，并修复验收暴露的解析与 JS 宿主能力缺口 |
| 绑定功能分支 | dsh-52f927f3-cd6e |
| 目标合并分支 | main |
| 需求状态 | 待验收（实现、离线验证与真实联网验收完成；待 PR 评审与合并，真机与发布未做） |
| 创建日期 | 2026-12-30 |
| 更新日期 | 2026-12-30 |

## 背景与目标

离线单测与夹具无法覆盖真实书源的规则写法。本轮以一份真实 Icu 书源（`bookSourceUrl` 为该站真实地址；书源 JSON 不入版本库）为对象，用纯 Dart harness 跑通 Legado 兼容引擎（`SourceParser` + `default_rule_engine` + 纯 Dart `js_interpreter` 执行器）的完整链路：发现分类 → 发现→书单 → 搜索 → 详情 → 目录 → 正文，并覆盖跨阶段传输重试。

验收过程中暴露的失败全部定位到引擎能力缺口，而非书源规则本身：列表规则的 `&&` 合并语义、旧式同步 `java.connect` 写法的自动 `await`、发现阶段误用 `checkKeyWord`、`ruleBookInfo` 缺少 `book` 上下文、文字源 `imageStyle=FULL` 的图文块路径、JS 传输失败的诊断归类。本分支逐项修复这些缺口并补回归用例，同步能力矩阵与验收证据，使真实书源可以端到端取到内容。

## 交付范围

- **规则引擎 `&&`（列表容器）**：列表容器上下文（`bookList` / `chapterList` / `init` 等）按分支出现顺序追加，各分支命中的容器条目独立成项；标量上下文保持 `first` 拼接与 `all` 按索引合并。
- **旧式同步写法自动 `await`**：允许「前置顶层语句 + 末尾同步 IIFE」（如 `java.longToast(...); (function(){...})();`）被改写为 async/await 形态。
- **`checkKeyWord` 仅搜索阶段生效**：`ruleExplore` 为空整条回退 `ruleSearch` 的发现路径不再执行 `checkKeyWord` 过滤。
- **`ruleBookInfo` 的 `book` 上下文**：`SourceParser.bookInfo` 新增可选只读 `book` 快照参数并透传进本阶段规则求值；`buildJsBookBridge` 补 `coverUrl`（同样剥离 URL userinfo 凭据）。
- **`imageStyle=FULL` 的图文块**：文字源（`bookSourceType=0`）在 `imageStyle` 显式为 `FULL` 且提取值确实含 `<img` 标签时也走图文块路径，产出 `ContentResult.blocks`。
- **JS 传输失败归类**：传输层失败（连接重置、网络中断）抛出 `JsHttpTransportException`（实现 `JsAsyncHostCodedError`，对外错误码 `E_HTTP`），上层据此按可重试的网络/HTTP 错误处理；安全校验拒绝仍归 `E_JS_EXCEPTION`。
- **文档与证据**：同步 `docs/compat/legado-capability-matrix.md`、新增验收证据入口 `docs/evidence/icu-live-acceptance/README.md` 与本需求文档。

明确排除：不改书源数据格式、不为站点或书源写特例；未实现宿主能力不静默成功；真实书源 JSON、抓取样本与 `/tmp` 下 harness 脚本不入版本库（证据保留在仓库外 handoff 目录）；本轮不做真机验收、发布与版本号变更。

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

### 提交与 PR

- 分支 `dsh-52f927f3-cd6e`，基线 `origin/main` = `cc2d657`；提交后推送并开 PR，实际结果以 PR 记录为准。

## 验收标准

- [x] 真实联网六阶段（发现分类 / 书单 / 搜索 / 详情 / 目录 / 正文）全部通过，结果为 57 分类、3 书单、37 搜索、128 章、25 图片块；证据见 [证据入口](../../evidence/icu-live-acceptance/README.md) 与仓库外 `/root/workspace/handoff/icu-acceptance/`。
- [x] 6 项修复各带回归用例：`js_host_await_connect_test.dart`（前置语句 + 同步 IIFE 自动 await）、`rule_engine_test.dart` 与 `search_list_container_and_merge_test.dart`（列表容器 `&&`）、`explore_rule_fallback_test.dart`（发现阶段不过滤 `checkKeyWord`）、`book_info_test.dart`（`book` 上下文与 `coverUrl`）、`content_source_blocks_test.dart`（type 0 + `FULL`）、`js_http_transport_error_test.dart`（传输失败 `E_HTTP` / 跨源仍 `E_JS_EXCEPTION` / `parseExploreUrlAsync` 归类）。
- [x] 离线全量验证：`flutter test --no-pub` 输出 `+3053 ~8: All tests passed!`；`flutter analyze --no-pub` 输出 `No issues found!`。
- [x] 能力矩阵 `docs/compat/legado-capability-matrix.md` 与实际行为、行号一致。
- [x] 本次提交不含真实书源 JSON、抓取样本与 `/tmp` harness 脚本；证据包在仓库外。
- [ ] 真机与发布验收（本轮未做，不纳入本分支完成判定）。

## 依赖与待确认事项

- 已知限制（本轮六阶段未触发，未纳入验收判定）：
  - `loginCheckJs` 未接入响应流程、`result.url()` 契约不兼容（当前页面无验证，未触发）。
  - `java.connect` 不继承书源 UA/Cookie、拒绝 3xx（分类页直接 200，未触发）。
  - 站点多 IP 多数 TLS reset：重试 10 次仍可能失败，复现需按已知限制判断。
- 真机验收与发布按授权与发布流程另行执行；本轮只做本地提交、推送与 PR。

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
