# source-risk-control：书源风控自适应与风控可见（首期 + 二期：挑战页识别与自动人机验证闭环）

| 字段 | 内容 |
| --- | --- |
| 需求标识 | source-risk-control |
| 需求名称 | 书源风控自适应与风控可见（首期 S1–S6）＋ 挑战页识别与自动人机验证闭环（二期 P1–P2 与统一 Dart 验证宿主） |
| 绑定功能分支 | dsh-b77b8a6f-da1f |
| 目标合并分支 | main |
| 需求状态 | 已验收并已合并，随 `1.0.17+18` 发布 `preview-4f6cc58`（PR #29 合并 `4f6cc58`；Release id `505855316`；CI run `53039303607` success；四资产 sha256 与 `SHA256SUMS.txt` 核对一致；首期离线全量验证通过，二期 `flutter analyze --no-pub` 无 issue、分批串行定向测试 277 通过 0 失败，全量 `flutter test` 已交由 GitHub CI 通过；真实站点风控效果仅命中 1 条 403 挑战页，真机验证弹窗仍未实测） |
| 创建日期 | 2027-01-01 |
| 更新日期 | 2027-01-01 |

## 背景与目标

legado-cross 阅读器（`apps/reader`）的引擎在站点风控面前既不收敛自身可疑信号，也不给出可诊断的反馈：

- 传输层裸 `HttpClient()` 不写任何 `User-Agent`，`dart:io` 默认的 `Dart/<ver> (dart:io)` 是常见拦截信号。
- `ParserErrorKind.http` 无条件可重试，403 / 429 也被按 500ms 间隔重试，只会加重风控。
- 重试间隔固定 500ms，没有指数退避、抖动与封顶。
- 非 2xx 一律归为 `E_HTTP`，没有风控分类，操作日志与 `debug_source` / 候选验证输出看不到风控原因。
- 草案卡只有整份候选 JSON，没有字段级 diff，审阅时难以看出改了什么。
- `verifyCandidate` 新建 `SourceParser` 时未传 `rateLimiter`，候选验证绕过限速；搜索/校验默认关键词硬编码 `'我的'`（4 处）；能力矩阵对限速器的描述与代码不符（称「未接入请求入口 / 全库无调用方」）。

本分支（`dsh-b77b8a6f-da1f`）按实施计划 `.plan-mode/plan.md` 完成首期 S1–S6：**不加重风控、重试更有分寸、传输层有正常默认 UA、风控可见、草案可审、补齐三个既有缺口**。首期只减少自身可疑信号并让失败可诊断，不承诺「换 UA 就能绕过风控」。

**二期（P1–P2，2027-01-01 追加）**：首期只做到「失败可诊断」，遇到站点挑战页（人机验证 / 反爬挑战）时上层仍只看到 `E_HTTP` 或风控文案，既无法区分「站点要求验证」与普通 403，也没有自愈路径；`java.startBrowserAwait` 也只有 Android 一条平台专用实现可用。二期补齐 **挑战页识别的统一判据 → 引擎侧自动恢复闭环 → 一套 Dart 验证宿主覆盖 Android / Windows / macOS / iOS**：识别到挑战页后给出 `E_RISK_CONTROL` + `challenge` 原因码；需要时弹出验证窗口由用户完成人机验证，回写验证 Cookie 后用**同一请求只重发一次**；`java.startBrowserAwait` 与引擎侧恢复共用同一宿主。二期仍**不承诺自动破解验证码**：过门动作由用户在弹窗内完成，引擎只负责识别、调度、回写与失败收敛。

## 交付范围

**本分支包含（S1–S6 及实现期修正）：**

- **S1 403/429 不重试**：`apps/reader/lib/core/parser/parser_retry.dart`、`apps/reader/test/core/parser/parser_retry_test.dart`。
- **S2 重试退避 + 抖动 + 封顶**：同上文件与测试。
- **S3 默认 User-Agent**：`apps/reader/lib/core/engine/dart_io_source_http_client.dart`、`apps/reader/lib/app/app_runtime.dart`、`apps/reader/test/core/engine/http_client_test.dart`。
- **S4 风控诊断码 `E_RISK_CONTROL`**：`apps/reader/lib/core/contracts/rule_engine.dart`、`apps/reader/lib/core/parser/parser_exception.dart`、`apps/reader/lib/core/parser/source_parser.dart`、`apps/reader/lib/core/services/source_operation_log.dart`、`apps/reader/lib/core/services/source_debugger.dart`、`apps/reader/lib/core/services/source_checker.dart`、`apps/reader/test/core/parser/source_parser_risk_control_test.dart`、`apps/reader/test/core/services/source_operation_log_test.dart`、`apps/reader/test/core/services/source_debugger_test.dart`、`apps/reader/test/core/services/source_checker_test.dart`、`apps/reader/test/features/reader/book_search_page_test.dart`（日志细分断言随 `解析失败(风控)` 更新）。
- **S5 草案字段级 diff**：`apps/reader/lib/services/agent/source_draft_diff.dart`（新）、`apps/reader/lib/features/reader/presentation/draft_review_dialog.dart`、`apps/reader/test/services/agent/source_draft_diff_test.dart`（新）、`apps/reader/test/features/reader/agent_integration_panel_test.dart`。
- **S6 补齐三个缺口**：`verifyCandidate` 接限速器（`source_debugger.dart`）；搜索/校验关键词随机化（新增 `apps/reader/lib/core/parser/verify_search_keywords.dart`，同步 `source_debugger.dart`、`source_checker.dart`、`app_services.dart`、`services/agent/source_draft_service.dart`）；能力矩阵过期备注修正（`docs/compat/legado-capability-matrix.md`）；配套测试 `verify_search_keywords_test.dart`、`source_debugger_test.dart`、`source_checker_test.dart`、`app_services_test.dart`、`source_draft_service_test.dart`。
- **实现期审查修正**：`parser_exception.dart` 的 `kindFromDiagnostic` 将 `E_RISK_CONTROL` 也归为 `ParserErrorKind.http`（保持既有 HTTP 失败归类与可重试判定入口）；`source_draft_diff.dart` 中未使用的死代码已清理。
- **需求文档**：`docs/versions/source-risk-control/README.md`（本文件）与 `docs/versions/README.md` 索引登记。

**二期包含（P1–P2 与统一验证宿主）：**

- **P1 挑战页识别**：`apps/reader/lib/core/parser/challenge_detector.dart`（新）、`apps/reader/lib/core/contracts/rule_engine.dart`（`riskControlChallengeReason = 'challenge'`）、`apps/reader/lib/core/services/source_operation_log.dart`（原因码白名单追加 `'challenge'`，17 个固定枚举）、`apps/reader/test/core/parser/challenge_detector_test.dart`（新，19 项）、`apps/reader/test/core/parser/source_parser_challenge_test.dart`（新，14 项）、`apps/reader/test/core/services/source_operation_log_test.dart`。
- **P2 引擎闭环**：`apps/reader/lib/core/parser/browser_await_target.dart`（新，同源 / 公网校验、Cookie 行拆分、UA 选取）、`apps/reader/lib/core/parser/source_parser.dart`（`_fetch` 内 `loginCheckJs` 之后检测挑战；`_recoverFromChallenge`、`_challengeBlocked`、`_challengeAwaitErrorMessage`、`challengeRetryDelay`）、`apps/reader/lib/core/services/app_services.dart` 与 `apps/reader/lib/core/services/source_debugger.dart`（`browserAwaitHost` 透传）、`apps/reader/test/core/parser/browser_await_target_test.dart`（新，8 项）、`apps/reader/test/core/services/app_services_test.dart`（12 项）、`apps/reader/test/core/services/source_debugger_test.dart`（30 项）。
- **统一 Dart 验证宿主**：`apps/reader/lib/app/inappwebview_source_browser_await_host.dart`（新，784 行，依赖 `flutter_inappwebview: 6.1.5`，`apps/reader/pubspec.yaml` / `pubspec.lock`）、`apps/reader/lib/app/app_runtime.dart`（创建并注入宿主）、`apps/reader/lib/main.dart`（`appNavigatorKey`）、`apps/reader/lib/features/reader/presentation/reader_shell.dart`（`navigatorKey` 挂到 `MaterialApp`）、`apps/reader/lib/core/contracts/source_web_view.dart`（`SourceBrowserAwaitHost` 契约）、`apps/reader/lib/core/engine/js_interpreter_evaluator.dart`、`apps/reader/lib/core/engine/isolate_js_evaluator.dart`、`apps/reader/lib/core/engine/isolate_js_worker.dart`（`java.startBrowserAwait` 同走统一宿主）、macOS / Windows 生成插件注册文件（`macos/Flutter/GeneratedPluginRegistrant.swift`、`windows/flutter/generated_plugin_registrant.cc`、`windows/flutter/generated_plugins.cmake`）、`apps/reader/test/app/inappwebview_source_browser_await_host_test.dart`（新，34 项）、`apps/reader/test/core/engine/js_browser_await_bridge_test.dart`（17 项）、`apps/reader/test/core/engine/isolate_js_evaluator_test.dart`（26 项）。
- **二期开发过程中已回退的改动**：平台专用实现的 `windows_source_browser_await_host.dart` 与 3 个 windows runner 文件均未落库（仓库历史与当前工作区都不存在），`android_source_web_view.dart` 与 `SourceWebViewChannel.kt` 的 await 改造也未在二期继续（`git diff` 中无这两处改动，保持 `2c4be11` 原有内容）；统一宿主 `InAppWebViewSourceBrowserAwaitHost` 是二期唯一新增的验证宿主实现。
- **需求文档**：本文件与 `docs/versions/README.md` 索引、`docs/compat/legado-capability-matrix.md` 同步。

**明确不包含（首期与二期非目标）：**

- 自动修改用户书源（含 header / UA 批量回写）、自动改选择器规则、自动生成新书源。
- 验证码识别与自动破解（OCR、自动滑块 / 点选、打码平台）；`java.startBrowserAwait` 仍只由书源 JS 调用触发（引擎侧挑战恢复弹窗为二期 P2 新增能力，二者共用统一宿主）。
- TLS / JA3 / HTTP2 指纹伪装，伪造 `sec-ch-ua` / `Accept-CH` / `sec-fetch-*` 等客户端提示头。
- IP 声誉、机房 IP / 代理出口、站点侧频率上限；`dnsIp` / `proxy` 自动填充与出口切换。
- 默认全局并发限速（仍只沿用书源自身 `concurrentRate`）。
- 站点改版导致的选择器失效、登录/付费墙类站点、地区封锁。

**挑战页识别与自动人机验证闭环已在二期交付**（见上方「二期包含」与下方二期章节）。二期仍不做：自动修改用户书源（含 header / UA 批量回写、选择器改写、自动生成新书源）、TLS / JA3 / HTTP2 指纹伪装、Linux 及 Android / Windows / macOS / iOS 之外平台的验证宿主（Linux 无稳定 `flutter_inappwebview` 插件，固定降级 `E_RISK_CONTROL` + `challenge`）、外部自动化浏览器（Playwright / Selenium 等无头浏览器）、验证码自动破解。其余备选见 `.plan-mode/plan.md` §6。

## 功能与行为

### S1：403 / 429 不再重试

- `parser_retry.dart` 新增 `_nonRetryableHttpStatuses = <int>{403, 429}`；`isRetryableParserError` 在函数最前按 `ParserException.statusCode` 短路返回 false，同时覆盖 `kind=http` 与 `kind=ruleEvaluation` 两个来源，避免诊断码调整后判定漂移。
- 500 / 502 / 503 / 超时 / 网络异常（`statusCode == null`）保持可重试；`ParserRetryPolicy` 默认 `maxRetries`（explore 2 次 / search 1 次）不变。

### S2：退避 + 抖动 + 封顶

- `ParserRetryPolicy` 新增 `backoffCap = Duration(milliseconds: 8000)`、`jitterRatio = 0.2` 与 `delayForRetry(int retryIndex, {int? Function(int max)? randomInt})`：`retryDelay × 2^retryIndex` 封顶后，在 `[0.8c, 1.2c]` 区间均匀取样（毫秒精度，与 `IpConnectionDialer.backoffFor` 同风格）；`retryDelay` 非正（含 `Duration.zero`）返回 `Duration.zero`，保持「不等待」语义。
- `runWithParserRetry` 新增可选参数 `wait`、`randomInt`（默认 `Future.delayed` 与 `Random().nextInt`），等待时长为零时不调用 `wait`；测试全部通过注入 `wait` / `randomInt` 断言，不真实 sleep。

### S3：默认 User-Agent

- `DartIoSourceHttpClient.defaultUserAgentValue` 固定为 `Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36`；构造参数 `defaultUserAgent` 默认该值，传 `null`（或空串）可完全关闭，作为逃生口。
- `_run` 在构造请求头后、进入重定向循环前补 `User-Agent`：大小写不敏感判定，**绝不覆盖书源显式 UA**；重定向复用同一请求头 map，跨跳 UA 保持一致。
- `app_runtime.dart` 显式传 `defaultUserAgent: DartIoSourceHttpClient.defaultUserAgentValue`，留下唯一、可追溯的可覆盖点；不伪造 `sec-ch-ua` / `Accept-CH` / `sec-fetch-*` 等客户端提示头。

### S4：风控诊断码 `E_RISK_CONTROL`

- `RuleDiagnosticCode` 新增 `riskControl = 'E_RISK_CONTROL'`、`riskControlReason = 'risk_control'`、`isRiskControlStatus(int? statusCode)`（仅 403 / 429），并把 `riskControl` 加入 `executionFailureCodes`，使 `classifyRuleOutcome` 归入 `executionError`、`RuleDiagnosticCode.isError` 为 true。
- `SourceParser` 非 2xx 分支按状态分类（只在 `loginCheckJs` 判定之后）：403 / 429 → `code: E_RISK_CONTROL`、`reasonCode: risk_control`（`loginCheckJs` 原因码优先）；其它非 2xx 保持 `E_HTTP`。`riskControl` 同时加入 `_knownTraceCodes`，避免日志短码被降级成 `E_UNKNOWN`。
- `SourceOperationLog`：新增 `errorParserRisk = '解析失败(风控)'`；`_loggableReasonCodes` 追加 `'risk_control'`；`_classifyParserError` 在 HTTP 网络分支之前按风控码或 403/429 状态归为风控细分。
- `SourceDebugger._formatError` 与 `_describeVerifyError` 在 `ParserException` 分支追加 `诊断码: …`（有 `reasonCode` 时追加 `原因: …`），使 `debug_source` 终态日志与候选验证阶段文案都能看到风控码；`SourceChecker._describe` 仅在风控状态码时追加 `（风控：403/429）`，保持既有失败文案不变。
- 误判防护：只用 HTTP 状态码 403 / 429 分类，不解析响应正文、不读自定义响应头；分类结果只影响诊断码 / 原因码、日志显示与重试决策，不弹浏览器、不改请求头、不改书源。
- `parser_exception.dart` 的 `kindFromDiagnostic` 将 `E_RISK_CONTROL` 也映射为 `ParserErrorKind.http`，风控语义由诊断码、原因码与日志细分承载。

### S5：草案字段级 diff

- 新增纯函数文件 `services/agent/source_draft_diff.dart`：`DraftFieldChangeKind { added, modified, removed }`、`DraftFieldChange { field, kind, before, after }`、`diffSourceFields(BookSource? baseline, BookSource candidate)`；比较基准为 `toJson()` 顶层键值，`null` / 空串 / 空容器归一为缺省（不产生假 diff），输出按字段名升序、值截断到 80 字符。
- `draft_review_dialog.dart` 的 `DraftCard` 新增「字段变更」区块：异步读取正式库基底（`controller.repository.getByUrl(draft.bookSourceUrl)`），摘要行 `新增 N / 修改 M / 删除 K`，每字段一行（`＋` 新增 / `～ 旧 → 新` 修改 / `－` 删除）；读取失败或无基底时按新建书源展示全部新增；`DraftOperation.delete` 不展示 diff；保留 `展开候选 JSON` 入口与 `_prettyJson`。
- `source_draft_diff.dart` 中实现期发现的死代码已清理，无对外接口变化。

### S6：补齐三个缺口

- **`verifyCandidate` 接限速器**：候选验证的临时 `SourceParser` 透传 `rateLimiter: parser.rateLimiter`，候选请求按书源 `concurrentRate` 等待后放行；未注入限速器时行为不变。
- **关键词随机化 / 可配置**：新增 `core/parser/verify_search_keywords.dart`（`kVerifySearchKeywords = ['我', '的', '爱', '看', '小说', '完本']`、`pickVerifyKeyword({randomInt, keywords})`，去重、跳过空项、`max <= 0` 或越界回退首项）；`SourceDebugger.verifyCandidate` 默认 `searchKeyword = ''`，空则从词表随机取词并支持注入 `randomInt`，搜索阶段文案追加 `搜索关键词：<实际值>` 以便复现；删除 `verifyDefaultKeyword`；`SourceChecker` 构造时空关键词取有效词（字段始终非空）；`AppServicesConfig.checkerSearchKeyword` 与 `SourceDraftService.verifyDraft` 默认值改为 `''`（表示走词表随机）；显式传入的非空关键词优先，不受随机化影响。
- **能力矩阵修正**：`docs/compat/legado-capability-matrix.md` 中 `concurrentRate` 与「并发限速（`concurrentRate` 执行）」两行备注更正为「限速器已装配（`createDefaultAppServices`）并在 `source_parser.dart` 的 `_sendRequest` 调用 `SourceRateLimiter.run<T>`」，并同步 `source_rate_limiter.dart` 行号（`:28-73`、`:98-187`、`:122`、`:189-283`）；只改备注列，不动状态列与统计口径。

### 二期 P1：挑战页识别（`challenge_detector.dart`）

- `detectChallenge(SourceResponse)` 是纯函数：无 IO、无网络，只读状态码 / 响应体积 / 少量响应头 / 首个 `<title>` / 正文指纹，**不读 `setCookieHeaders`**；结果 `ChallengeHit` 只带固定信号枚举名（`ChallengeHit.signal`），不携带响应正文与标题原文，可直接进日志。
- 判据为 AND 组合：响应体积 ≤ 32 KiB（`maxChallengeBodyBytes`，超出直接不判挑战）、状态码 ∈ {200, 403, 429, 503}（`challengeStatusWhitelist`），否则一律不判挑战。
- 强信号（任一命中即判挑战，按固定顺序取第一个）：响应头 `cf-mitigated` / `cf-chl-out` 非空 → `header_cf_mitigated` / `header_cf_chl_out`；首个 `<title>` 去空白转小写后精确等于 `just a moment...` / `attention required!` / `安全验证` → `title`；正文含 `__cf_chl_` / `challenge-platform` / `cf-browser-verification` → `body_cf_chl` / `body_challenge_platform` / `body_cf_browser`。
- 中文弱词（`安全验证` / `人机验证` / `滑动验证` / `点击验证`）**只在非 2xx 响应**（403 / 429 / 503）参与判定，命中为 `weak_cn`；**`200` 响应只含弱词永不判挑战**——避免把正常页面里的「安全验证」字样误判成挑战页。
- 命中后统一走 `E_RISK_CONTROL`：`rule_engine.dart:45` 新增 `riskControlChallengeReason = 'challenge'`；`source_operation_log.dart` 的 `_loggableReasonCodes` 追加 `'challenge'`（17 个固定枚举），日志细分仍是 `解析失败(风控)`，`challenge` 不会降级成 `E_UNKNOWN`。异常只携带固定中文文案、状态码与本页 URL，不含 Cookie 值、正文与标题原文。

### 二期 P2：引擎闭环（`source_parser.dart` + `browser_await_target.dart`）

- 位置：`SourceParser._fetch` 内、`loginCheckJs` 处理之后、非 2xx 判定之前调用 `detectChallenge`（`source_parser.dart:2592-2607`）；未命中时完全走原路径，首期 403 / 429 分支不变。
- 命中后进入 `_recoverFromChallenge`，按**固定分支表**决策，任一「不能自动」的路径都直接抛固定诊断，不弹窗、不多发请求：
  1. `loginCheckJs` 已降级（存在原因码）→ 拦截，避免「用户取消脚本弹窗 → 立刻再弹」；
  2. 未注入 `browserAwaitHost`，或宿主 `supportsBrowserAwait=false`（Linux 等）→ 拦截；
  3. 目标 URL 未通过同源 / 公网校验（`resolveBrowserAwaitUrl` + `isPublicBrowserAwaitHost`）→ 拦截。
- 可自动时：`host.openBrowserAwait(...)` 传固定窗口标题 `人机验证`、`timeout: SourceWebViewLimits.maxTimeout`、`userAgent: pickAwaitUserAgent(request.headers)`、`preloadCookieHeader: cookieStore?.getCookieHeader(targetUrl)`；返回的 Cookie 头经 `browserAwaitCookieLines` 拆成 Set-Cookie 行写入 `CookieStore`（Cookie 值不回传脚本、不进日志）；等待 `challengeRetryDelay`（默认 300ms）后**用同一 `SourceRequest` 只重发一次**（不重新 `_buildRequest`，限速器照常生效）；第二次仍挑战或非 2xx 直接以固定文案 `完成人机验证后仍被站点拦截` 拦截，不进入第二次恢复、绝不循环。
- 错误映射（`_challengeAwaitErrorMessage`，按错误码判别、不匹配平台文案）：`browserCancelled` → `人机验证已取消，书源请求被站点拦截`；`browserTimeout` / `timeout` → `人机验证超时，请稍后重试`；`browserUnavailable` / `capabilityUnavailable` → `当前平台暂不支持自动人机验证，请稍后重试`；其它 → `人机验证失败，书源请求被站点拦截`。所有失败路径均为 `E_RISK_CONTROL` + `challenge`，`statusCode` 记**首次**响应状态码，平台原始异常文本一律不外传，绝不降级成 `E_CAPABILITY_UNSUPPORTED`。
- `browser_await_target.dart` 纯函数：`resolveBrowserAwaitUrl`（相对地址按书源 `bookSourceUrl` 解析、剥离 userinfo、拒绝私有 host 后缀）、`isPublicBrowserAwaitHost`（公网校验）、`browserAwaitCookieLines`（Cookie 头拆行，保留值中的 `=`）、`pickAwaitUserAgent`（从请求头取 UA，缺失 / 空白 / 超过 512 UTF-8 字节回退默认 UA）。
- 透传：`createDefaultAppServices` 新增 `browserAwaitHost` 参数（缺省回退到实现了 `SourceBrowserAwaitHost` 的 `webView`），注入 `SourceParser`、`JsInterpreterEvaluator`、`IsolateJsEvaluator`；`SourceDebugger.verifyCandidate` 透传 `parser.browserAwaitHost`。

### 二期：统一 Dart 验证宿主（`inappwebview_source_browser_await_host.dart`）

- 依赖 `flutter_inappwebview: 6.1.5`（`apps/reader/pubspec.yaml:54`）。`isInAppWebViewSupportedPlatform` 覆盖 Android / iOS / macOS / Windows，Linux 与 Fuchsia 声明不支持（`supportsBrowserAwait=false`），由上层降级为 `E_RISK_CONTROL` + `challenge`（`当前平台暂不支持自动人机验证，请稍后重试`）。
- 弹窗内用 `InAppWebView` 加载挑战页：设置 UA（`request.userAgent`，缺失 / 空白 / 超 512 UTF-8 字节回退默认 UA）、加载前把 `request.preloadCookieHeader` 逐条写入 `CookieManager`（拆条或单条写入失败均忽略、不阻断验证）、页面加载完成后立即检测一次并每 800ms 调 `evaluateJavascript(kInAppWebViewAutoDetectScript)` 自动检测过门（标题不是挑战标题、`#challenge-running` / `#challenge-form` / `.cf-browser-verification` / `#challenge-stage` / `#cf-please-wait` 全部消失且页面有可见正文返回 `'1'`；`CookieManager` 出现 `cf_clearance` 也视为通过），用户也可点「完成」/「取消」。
- 结束前经 `CookieManager.getCookies(url:)` 读取该 URL 的全部 Cookie（含 HttpOnly 的 `cf_clearance`），拼成 `name=value; ...` 返回；读取失败降级 `document.cookie`（仅非 HttpOnly）。错误映射：取消 → `browserCancelled`、超时 → `browserTimeout`、无 Navigator / 平台不支持 / 并发弹窗 → `browserUnavailable`，各带固定中文消息；地址、标题或超时不合规以 `invalidRequest` 拒绝，不弹窗。
- 接线：`app_runtime.dart` 创建 `InAppWebViewSourceBrowserAwaitHost(navigatorKey: navigatorKey)` 并传给 `createDefaultAppServices`；`main.dart` 的 `appNavigatorKey` 同时传给 `AppRuntime.create` 与 `ReaderApp`（`reader_shell.dart` 挂到 `MaterialApp.navigatorKey`）。Android 上 `AndroidSourceWebView`（`2c4be11` 的原有宿主）仍作为 `webView` 注入，但 `browserAwaitHost` 非空时统一宿主优先，不再回退 Android 专用实现。
- JS 桥：`JsInterpreterEvaluator` / `IsolateJsEvaluator` 新增可选参数 `browserAwaitHost`，`java.startBrowserAwait` 优先用统一宿主（未注入时回退实现了 `SourceBrowserAwaitHost` 的 `webView`），因此 Android / Windows / macOS / iOS 均可弹窗验证，Linux 仍固定 `E_CAPABILITY_UNSUPPORTED`。
- 隐私边界：Cookie 值、页面标题与正文不进日志、不进异常消息；验证窗口标题固定为 `人机验证`。

## 阶段成果

- **S1 403/429 不重试**：已完成（`parser_retry.dart` 与测试）。
- **S2 退避抖动封顶**：已完成（同文件与测试）。
- **S3 默认 UA**：已完成（`dart_io_source_http_client.dart`、`app_runtime.dart` 与测试）。
- **S4 风控诊断码**：已完成（诊断码、原因码、三处白名单、日志分类、调试/校验/日志输出与测试）。
- **S5 草案字段级 diff**：已完成（纯函数、草案卡区块与测试）。
- **S6 三个缺口**：已完成（候选验证限速、关键词随机化、能力矩阵修正与测试）。
- **收尾（2027-01-01）**：需求文档与索引登记；本地分组提交（不 push）；最终验证见下节。
- **二期 P1 挑战页识别**：已完成（`challenge_detector.dart`、`riskControlChallengeReason`、日志白名单与 33 项定向测试）。
- **二期 P2 引擎闭环**：已完成（`browser_await_target.dart`、`source_parser.dart` 挑战恢复闭环、`app_services` / `source_debugger` 透传与测试）。
- **二期统一验证宿主**：已完成（`inappwebview_source_browser_await_host.dart`、`app_runtime.dart` / `main.dart` / `reader_shell.dart` 接线、`flutter_inappwebview: 6.1.5`、`java.startBrowserAwait` 同走统一宿主）。
- **二期收尾（2027-01-01）**：需求文档、索引与能力矩阵同步；验证见下节；工作区改动尚未提交、未建 PR（本次交付只改文档）。
- **发布（2027-01-01）**：PR #29 已合并（merge commit `4f6cc58`），随 `1.0.17+18` 发布 `preview-4f6cc58`（四资产：`legado-cross-android.apk`、`legado-cross-linux-x64.tar.gz`、`legado-cross-windows-x64.zip` 与合并 `SHA256SUMS.txt`）。

## 验收标准

- [x] `flutter analyze --no-pub` 输出 `No issues found!`，退出码 0——2027-01-01 实测：`No issues found! (ran in 5.9s)`，exit 0（Flutter 3.50.4 / Dart 3.14.4，`/tmp/flutter-run/bin`）。
- [x] `flutter test --no-pub` 全部通过，退出码 0——2027-01-01 实测：末行 `+3388 ~9: All tests passed!`，exit 0。
- [x] 定向 V1–V6 通过——覆盖测试文件（`parser_retry_test.dart`、`http_client_test.dart`、`source_parser_risk_control_test.dart`、`source_operation_log_test.dart`、`source_debugger_test.dart`、`source_checker_test.dart`、`app_services_test.dart`、`source_draft_diff_test.dart`、`agent_integration_panel_test.dart`、`verify_search_keywords_test.dart`、`source_draft_service_test.dart`、`book_search_page_test.dart`）均包含在上述全量测试中并全部通过。
- [x] 403 / 429 不重试：`isRetryableParserError` 对 403 / 429 返回 false、对 500 / 502 / 503 / 无状态码返回 true；`runWithParserRetry` 遇 403 时 `calls=1`、`retries=0`；状态码短路同时覆盖 `kind=ruleEvaluation`。
- [x] 退避区间：第 1 次等待 ∈ `[400, 600]ms`、第 2 次 ∈ `[800, 1200]ms`、`delayForRetry(8)` 封顶 ∈ `[6400, 9600]ms`；`retryDelay` 非正时返回零且不调用 `wait`。
- [x] 默认 UA：注入值生效；未注入时补 `defaultUserAgentValue`；书源显式小写 `user-agent` 不被覆盖；`defaultUserAgent: null` 时不补。
- [x] 风控诊断：403 / 429 抛 `E_RISK_CONTROL` 且 `reasonCode=risk_control`、`statusCode` 保留、不可重试；500 仍 `E_HTTP` 可重试；`loginCheckJs` 原因码优先；200 正文含「403 / 验证」不误判；操作日志含 `E_RISK_CONTROL` 与 `解析失败(风控)`、不含 `E_UNKNOWN`；`debug_source` 日志含 `诊断码: E_RISK_CONTROL`；`SourceChecker` 风控失败文案追加 `（风控：403）`。
- [x] 草案 diff：只列出变更字段、新增/修改/删除分类与计数正确、`null` 与默认值归一不产生假 diff、输出按字段名升序、长值截断 80 字符；草案卡显示「字段变更」且 `展开候选 JSON` 仍存在并可展开。
- [x] 候选验证限速：`verifyCandidate` 复用 `parser.rateLimiter`，按 `concurrentRate` 等待后放行；未注入限速器时旧用例全部通过。
- [x] 关键词随机化：默认关键词来自 6 词词表、可注入 `randomInt` 复现并记录在搜索阶段文案；显式 `searchKeyword` 优先；`SourceChecker` / `AppServices` / `SourceDraftService` 默认空关键词走词表。
- [x] 能力矩阵两处过期备注已修正（`docs/compat/legado-capability-matrix.md` 的 `concurrentRate` 与「并发限速（`concurrentRate` 执行）」行）。
- [x] `git diff --check` 无输出，退出码 0——2027-01-01 实测。
- [x] 实施计划 `.plan-mode/plan.md` 未被改动（196 行）；`.plan-mode/` 未纳入提交。
- [x] `flutter analyze --no-pub`（二期）输出 `No issues found!`，退出码 0——2027-01-01 实测。
- [x] 二期定向测试分批串行（`--concurrency=1`）共 277 通过 0 失败——A 批 75（`app/inappwebview_source_browser_await_host_test.dart` 34 / `core/parser/challenge_detector_test.dart` 19 / `core/parser/browser_await_target_test.dart` 8 / `core/parser/source_parser_challenge_test.dart` 14）；B 批 61（`source_parser_risk_control_test.dart` / `parser_retry_test.dart` / `http_client_test.dart` / `source_operation_log_test.dart`）；C 批 141（`source_debugger_test.dart` 30 / `app_services_test.dart` 12 / `js_browser_await_bridge_test.dart` 17 / `isolate_js_evaluator_test.dart` 26 / `source_checker_test.dart` 5 / `source_draft_service_test.dart` 51）。
- [x] 全量 `flutter test`（二期）——本容器未执行（内存限制会触发环境重启），交由 GitHub CI 执行：main `4f6cc58` 的 CI run `53039303607` 结论 `success`（2027-01-01 发布时核对）。
- [x] 挑战页识别：体积 ≤ 32 KiB 且状态码 ∈ {200, 403, 429, 503} 才判；强信号（`cf-mitigated` / `cf-chl-out` 响应头、`just a moment...` / `attention required!` / `安全验证` 标题、`__cf_chl_` / `challenge-platform` / `cf-browser-verification` 正文）命中即判；非 2xx 中文弱词命中；`200` 响应只含弱词永不判挑战；命中抛 `E_RISK_CONTROL` + `reasonCode=challenge`，操作日志仍为 `解析失败(风控)`、含 `challenge`、不含 `E_UNKNOWN`。
- [x] 引擎闭环：宿主缺失 / `supportsBrowserAwait=false` / `loginCheckJs` 已降级 / URL 非法或非公网 → 不弹窗直接 `E_RISK_CONTROL` + `challenge`；可自动时弹窗一次、Cookie 回写、同一请求只重发一次；第二次仍挑战或非 2xx 给固定文案；取消 / 超时 / 不可用映射固定中文文案；平台异常文本不外传。
- [x] 统一宿主：Android / Windows / macOS / iOS 声明支持、Linux 不支持；预置 Cookie、UA 透传、自动过门检测、`CookieManager.getCookies` 含 HttpOnly、超时 / 取消错误映射均有定向测试（34 项）。
- [x] JS 桥统一宿主：`JsInterpreterEvaluator` / `IsolateJsEvaluator` 接受 `browserAwaitHost`，`java.startBrowserAwait` 优先使用统一宿主（`js_browser_await_bridge_test.dart` 17 项、`isolate_js_evaluator_test.dart` 26 项）。
- [ ] 二期真实联网与真机验收——**部分完成**：附件 29 条非成人类合格书源全测，容器网络下 0 成功（多数超时 / 连接重置 / parking 页），但 `www.ixuanquge.com` 的 403 挑战页被 `E_RISK_CONTROL` + `challenge` 命中；真机 / 真桌面弹窗、人工过门后的 Cookie 回写与重发尚未实测。
- [x] 建立 PR 与合并——PR #29 已合并（merge commit `4f6cc58`，2027-01-01），随 `1.0.17+18` 发布 `preview-4f6cc58`。
- [ ] 真实站点验收——**待完成**（真实站点 403/429 表现、UA 效果与候选验证限速的真实网络行为未实测；目前仅命中 1 条 403 挑战页）。

## 依赖与待确认事项

- 首期（S1–S6）无新增第三方依赖，不涉及 `THIRD_PARTY_NOTICES.md`；二期新增依赖已登记，见下条；不新增工程命令，`AGENTS.md` 与 `.project-standards.yml` 无需改动。
- 验证环境：本机无 `pwsh` 与系统 `flutter`，使用 `/tmp/flutter-run/bin` 的 Flutter 3.50.4 / Dart 3.14.4 执行 `flutter analyze --no-pub` 与 `flutter test --no-pub`；`.project-standards.yml` 声明的 pwsh 统一命令需在开发机复核。
- 默认 UA 改变既有行为：个别站点按 UA 区分返回（可能变好或变坏）；逃生口为 `defaultUserAgent: null`（或空串），回滚只需移除常量与 `_run` 补全块。
- 不可控项：TLS / JA3 / HTTP2 指纹、IP 声誉、验证码类型、站点改版、登录站点；首期不做承诺。
- 二期新增第三方依赖 `flutter_inappwebview: 6.1.5`（`apps/reader/pubspec.yaml:54`、`pubspec.lock`，并连带更新 macOS / Windows 生成插件注册文件；Android 侧为其内置的 WebView 插件）。**已登记于 `THIRD_PARTY_NOTICES.md`（「统一 Dart 书源验证 WebView 依赖（flutter_inappwebview）」一节，:76-95）与 `docs/licensing.md` 第 8 节（:45-48）**：`flutter_inappwebview` 6.1.5 及 7 个传递包（`flutter_inappwebview_android` 1.1.3、`flutter_inappwebview_ios` 1.1.2、`flutter_inappwebview_macos` 1.1.2、`flutter_inappwebview_windows` 0.6.0、`flutter_inappwebview_web` 1.1.2、`flutter_inappwebview_platform_interface` 1.3.0+1、`flutter_inappwebview_internal_annotations` 1.3.0）均为 Apache-2.0，许可证与传递依赖已核对并补录（二期交付当时范围只含 3 份文档，未改动该文件）。
- 二期平台限制：Linux（以及 Android / Windows / macOS / iOS 之外平台）无稳定 `flutter_inappwebview` 插件，固定降级为 `E_RISK_CONTROL` + `challenge`；验证弹窗依赖应用级 `navigatorKey`，无 Navigator 的环境（无头测试 / 纯 Dart harness）声明不支持。
- 二期验证环境：全量 `flutter test` 因容器内存限制未执行，交由 GitHub CI 复核；真机 / 真桌面弹窗与真实站点人工过门回写待实测。
- 待确认：无。

## 关联文档

- 实施计划：`.plan-mode/plan.md`（本地未跟踪，不随本次提交入库）。
- 需求规范与索引：[`docs/versions/README.md`](../README.md)、[`docs/versions/_template.md`](../_template.md)。
- 兼容矩阵：[`docs/compat/legado-capability-matrix.md`](../../compat/legado-capability-matrix.md)。
- 规范依据：[`AGENTS.md`](../../../AGENTS.md)、[`docs/standards/verification.md`](../../standards/verification.md)、[`docs/standards/git-workflow.md`](../../standards/git-workflow.md)、[`.project-standards.yml`](../../../.project-standards.yml)。
- 关键代码：`apps/reader/lib/core/parser/parser_retry.dart`、`apps/reader/lib/core/engine/dart_io_source_http_client.dart`、`apps/reader/lib/core/contracts/rule_engine.dart`、`apps/reader/lib/core/parser/parser_exception.dart`、`apps/reader/lib/core/parser/source_parser.dart`、`apps/reader/lib/core/services/source_operation_log.dart`、`apps/reader/lib/core/services/source_debugger.dart`、`apps/reader/lib/core/services/source_checker.dart`、`apps/reader/lib/core/parser/verify_search_keywords.dart`、`apps/reader/lib/services/agent/source_draft_diff.dart`、`apps/reader/lib/features/reader/presentation/draft_review_dialog.dart`。
- 二期关键代码：`apps/reader/lib/core/parser/challenge_detector.dart`、`apps/reader/lib/core/parser/browser_await_target.dart`、`apps/reader/lib/app/inappwebview_source_browser_await_host.dart`、`apps/reader/lib/core/parser/source_parser.dart`（`_recoverFromChallenge`）、`apps/reader/lib/core/services/app_services.dart`、`apps/reader/lib/core/services/source_debugger.dart`、`apps/reader/lib/app/app_runtime.dart`、`apps/reader/lib/main.dart`、`apps/reader/lib/core/engine/js_interpreter_evaluator.dart`、`apps/reader/lib/core/engine/isolate_js_evaluator.dart`、`apps/reader/pubspec.yaml`。

## 发布记录

| 发布日期 | 版本 | Release | 资产 | 记录 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | `1.0.17+18` | [`preview-4f6cc58`](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-4f6cc58)（Release id `505855316`） | 4 个资产：`legado-cross-android.apk`、`legado-cross-linux-x64.tar.gz`、`legado-cross-windows-x64.zip` 与合并 `SHA256SUMS.txt`（sha256 与 `sha256sum -c` 核对一致；macOS universal ZIP 未上传） | main `4f6cc58` CI run `53039303607` success；PR #29 合并 `4f6cc58`；`updates/preview.json`、`README.md`、`docs/windows-install.md` 已同步 |

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | 初始创建（依据 `.plan-mode/plan.md` 与已完成的 S1–S6 实现、最终验证结果） | 新增需求 `source-risk-control`：记录首期风控自适应与风控可见的范围、行为、非目标与验收证据 | 本文件、`docs/versions/README.md` 索引、`docs/compat/legado-capability-matrix.md`、S1–S6 代码与测试 | 已完成 S1–S6 实现与离线全量验证（`flutter analyze` 0 issue、`flutter test` `+3388 ~9` 全通过），本地分组提交收尾；PR / 合并与真实站点验收待完成 |
| 2027-01-01 | 二期追加（P1 挑战页识别 + P2 自动人机验证闭环 + 统一 Dart 验证宿主） | 首期非目标中的「挑战页识别 / 自动过验证」改为二期交付：新增挑战页识别器与 `challenge` 原因码、引擎侧「弹窗 → Cookie 回写 → 同一请求只重发一次」闭环、统一宿主覆盖 Android / Windows / macOS / iOS；`java.startBrowserAwait` 由仅 Android 改为同一宿主；仍不做自动改书源、TLS 指纹伪装、Linux 宿主、外部自动化浏览器与验证码自动破解 | 本文件、`docs/versions/README.md` 索引、`docs/compat/legado-capability-matrix.md`、`challenge_detector.dart` / `browser_await_target.dart` / `inappwebview_source_browser_await_host.dart`（新）、`source_parser.dart` / `rule_engine.dart` / `source_operation_log.dart` / `app_services.dart` / `source_debugger.dart` / `app_runtime.dart` / `main.dart` / `reader_shell.dart` / `js_interpreter_evaluator.dart` / `isolate_js_evaluator.dart` / `source_web_view.dart`、`pubspec.yaml` 与 `pubspec.lock` 及配套测试 | 已完成 P1–P2 与统一宿主实现；`flutter analyze --no-pub` 0 issue；分批串行定向测试 277 通过 0 失败；全量 `flutter test` 未在本容器跑（交 GitHub CI）；真实联网 sweep 命中 1 条 403 挑战页；真机弹窗待验；`flutter_inappwebview` 6.1.5 及 7 个传递包已登记于 `THIRD_PARTY_NOTICES.md` 与 `docs/licensing.md`（Apache-2.0） |
| 2027-01-01 | 发布同步（PR #29 合并 `4f6cc58` 后随 `1.0.17+18` 发布 `preview-4f6cc58`） | 需求状态由「待验收」改为「已验收并已合并」；验收项按事实勾选（建 PR 与合并、全量 `flutter test` 交由 CI 通过），未完成项（二期真实联网与真机验收、真实站点验收）保持未勾选；新增「发布记录」章节 | 本文件、`docs/versions/README.md` 索引 | 已同步 `updates/preview.json`、`README.md`、`docs/windows-install.md` 下载入口与两份版本文档 |
