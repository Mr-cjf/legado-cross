# source-risk-control：书源风控自适应与风控可见（首期）

| 字段 | 内容 |
| --- | --- |
| 需求标识 | source-risk-control |
| 需求名称 | 书源风控自适应与风控可见（首期 S1–S6） |
| 绑定功能分支 | dsh-b77b8a6f-da1f |
| 目标合并分支 | main |
| 需求状态 | 待验收（本地实现与离线全量验证完成，尚未建 PR / 合并；真实站点风控效果未实测） |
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

**明确不包含（首期非目标）：**

- 自动修改用户书源（含 header / UA 批量回写）、自动改选择器规则、自动生成新书源。
- 挑战页识别 / 验证码识别 / 自动过验证、自动弹出 `startBrowserAwait`（该桥仍只由书源 JS 调用触发）。
- TLS / JA3 / HTTP2 指纹伪装，伪造 `sec-ch-ua` / `Accept-CH` / `sec-fetch-*` 等客户端提示头。
- IP 声誉、机房 IP / 代理出口、站点侧频率上限；`dnsIp` / `proxy` 自动填充与出口切换。
- 默认全局并发限速（仍只沿用书源自身 `concurrentRate`）。
- 站点改版导致的选择器失效、登录/付费墙类站点、地区封锁。

以上挑战页识别与自动改书源等列入后续备选，见 `.plan-mode/plan.md` §6。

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

## 阶段成果

- **S1 403/429 不重试**：已完成（`parser_retry.dart` 与测试）。
- **S2 退避抖动封顶**：已完成（同文件与测试）。
- **S3 默认 UA**：已完成（`dart_io_source_http_client.dart`、`app_runtime.dart` 与测试）。
- **S4 风控诊断码**：已完成（诊断码、原因码、三处白名单、日志分类、调试/校验/日志输出与测试）。
- **S5 草案字段级 diff**：已完成（纯函数、草案卡区块与测试）。
- **S6 三个缺口**：已完成（候选验证限速、关键词随机化、能力矩阵修正与测试）。
- **收尾（2027-01-01）**：需求文档与索引登记；本地分组提交（不 push）；最终验证见下节。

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
- [ ] 建立 PR、合并与真实站点验收——**待完成**（本地提交已完成，未 push；真实站点 403/429 表现、UA 效果与候选验证限速的真实网络行为未实测）。

## 依赖与待确认事项

- 无新增第三方依赖，不涉及 `THIRD_PARTY_NOTICES.md`；不新增工程命令，`AGENTS.md` 与 `.project-standards.yml` 无需改动。
- 验证环境：本机无 `pwsh` 与系统 `flutter`，使用 `/tmp/flutter-run/bin` 的 Flutter 3.50.4 / Dart 3.14.4 执行 `flutter analyze --no-pub` 与 `flutter test --no-pub`；`.project-standards.yml` 声明的 pwsh 统一命令需在开发机复核。
- 默认 UA 改变既有行为：个别站点按 UA 区分返回（可能变好或变坏）；逃生口为 `defaultUserAgent: null`（或空串），回滚只需移除常量与 `_run` 补全块。
- 不可控项：TLS / JA3 / HTTP2 指纹、IP 声誉、验证码类型、站点改版、登录站点；首期不做承诺。
- 待确认：无。

## 关联文档

- 实施计划：`.plan-mode/plan.md`（本地未跟踪，不随本次提交入库）。
- 需求规范与索引：[`docs/versions/README.md`](../README.md)、[`docs/versions/_template.md`](../_template.md)。
- 兼容矩阵：[`docs/compat/legado-capability-matrix.md`](../../compat/legado-capability-matrix.md)。
- 规范依据：[`AGENTS.md`](../../../AGENTS.md)、[`docs/standards/verification.md`](../../standards/verification.md)、[`docs/standards/git-workflow.md`](../../standards/git-workflow.md)、[`.project-standards.yml`](../../../.project-standards.yml)。
- 关键代码：`apps/reader/lib/core/parser/parser_retry.dart`、`apps/reader/lib/core/engine/dart_io_source_http_client.dart`、`apps/reader/lib/core/contracts/rule_engine.dart`、`apps/reader/lib/core/parser/parser_exception.dart`、`apps/reader/lib/core/parser/source_parser.dart`、`apps/reader/lib/core/services/source_operation_log.dart`、`apps/reader/lib/core/services/source_debugger.dart`、`apps/reader/lib/core/services/source_checker.dart`、`apps/reader/lib/core/parser/verify_search_keywords.dart`、`apps/reader/lib/services/agent/source_draft_diff.dart`、`apps/reader/lib/features/reader/presentation/draft_review_dialog.dart`。

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | 初始创建（依据 `.plan-mode/plan.md` 与已完成的 S1–S6 实现、最终验证结果） | 新增需求 `source-risk-control`：记录首期风控自适应与风控可见的范围、行为、非目标与验收证据 | 本文件、`docs/versions/README.md` 索引、`docs/compat/legado-capability-matrix.md`、S1–S6 代码与测试 | 已完成 S1–S6 实现与离线全量验证（`flutter analyze` 0 issue、`flutter test` `+3388 ~9` 全通过），本地分组提交收尾；PR / 合并与真实站点验收待完成 |
