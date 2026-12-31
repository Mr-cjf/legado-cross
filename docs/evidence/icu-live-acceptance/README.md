# Icu 书源真实联网验收证据入口

## 目标

以真实站点为对象，验证 Legado 兼容引擎（`SourceParser` + `default_rule_engine` + 纯 Dart `js_interpreter` 0.0.5 执行器）对 Icu 书源的完整六阶段链路是否可用：发现分类 → 发现→书单 → 搜索 → 详情 → 目录 → 正文，并覆盖跨阶段传输重试。

被测代码位于 `apps/reader/lib/core/parser/source_parser.dart`、`apps/reader/lib/core/engine/`。

## 结论

六阶段全部通过（传输重试项在重试内成功）。验收过程中暴露的 11 处失败均定位到**引擎能力缺口**（第一轮 6 项已修复，均带回归用例），另 1 项归因为书源规则语义（`checkKeyWord`）。第二轮整改继续补齐第一轮记录为「未实现/限制」的两处 JS 宿主缺口（`loginCheckJs` 接入响应流程 + `result.body()`/`result.url()` 信封通道；`java.connect` 等网络桥继承书源请求头含 UA / 透传 `enabledCookieJar` / 逐跳安全 3xx），两处均已修复并带回归用例。最终 flutter 全量测试 `+3079 ~8: All tests passed!`（0 失败、8 跳过），`flutter analyze` 无 issue；最终轮真实联网 run8 五步与 `exploreBooks` 成功。

## 六阶段矩阵摘要

| 阶段 | 状态 | 事实要点 | 根因分类 |
|---|---|---|---|
| 发现分类 exploreUrl | 通过 | run8：57 条（55 链接 + 2 分组头），第 4 次尝试成功 | 引擎能力缺口（已修） |
| 发现→书单 exploreBooks | 通过 | run8：分类路径下返回 3 条漫画结果（首次尝试成功） | 引擎能力缺口（`checkKeyWord` 误用，已修） |
| 搜索 searchUrl + ruleSearch | 通过 | run8：37 条（页面 38 条，1 条按 `checkKeyWord` 语义过滤），第 5 次尝试成功 | 引擎能力缺口（列表 `&&` 合并）+ 书源规则 |
| 详情 ruleBookInfo | 通过 | run8：书名 / 封面 / 分类 / 最新章节 / 简介 / 目录链接均正确（首次尝试成功） | 引擎能力缺口（`{{book.*}}` 上下文，已修） |
| 目录 ruleToc | 通过 | run8：128 章，`isComplete=true` | — |
| 正文 ruleContent | 通过 | run8：blocks=25，imageBlocks=25（`imageStyle=FULL`，`data-original`） | 引擎能力缺口（type0 + FULL，已修） |
| 跨阶段传输重试 | 通过（重试内成功） | run8：发现分类 3 次 reset 后第 4 次成功、搜索 4 次 reset 后第 5 次成功（`E_HTTP` 归类生效）；更早轮次曾出现 11 连 reset 失败 | 站点网络问题 + 引擎能力缺口（错误分类，已修） |
| `loginCheckJs` 响应流程 | 已修复 | 第二轮：HTTP 成功响应后、`bodyJs`/`webView` 前执行；`result.body()`/`result.url()` token 级改写；JSON 信封回写正文/URL/状态码；异常降级原响应 | 引擎能力缺口（第二轮已修） |
| `java.connect` 请求语义 | 已修复 | 第二轮：继承书源静态请求头（含 UA，与白名单取交集）、透传 `enabledCookieJar`、逐跳安全 3xx（301/302/303/307/308，≤5 跳，每跳同源 + 公网校验 + IP 固定） | 引擎能力缺口（第二轮已修） |

修复项与代码定位见证据包内 `REPORT.md`；能力矩阵同步见 [legado-capability-matrix.md](../../compat/legado-capability-matrix.md)。

## 证据包路径

`/root/workspace/handoff/icu-acceptance/`（仓库外，不入版本库，避免提交抓取样本与书源原文）

内容：多轮 live 运行日志（run4~run7 共 6 份 + 第二轮 run8 共 3 份：`live-icu-run8.log`、`live-icu-run8-explore-books.log`、`live-icu-run8-try1.log`）、全量测试与静态分析日志（`final3-*` 与 `final4-*`）、纯 Dart harness 源码（`live_icu.dart`、`live_icu2.dart`）、`icu-source.json`（书源快照）、`changes.diff`（工作树已跟踪文件改动）、新增回归测试文件（`js_http_transport_error_test.dart`、`search_list_container_and_merge_test.dart`、`js_http_bridge_source_gaps_test.dart`、`login_check_js_test.dart`）与新增实现文件（`login_check_js.dart`）、`REPORT.md`、`SHA256SUMS.txt`。

## 关键 sha256 前缀

| 文件 | sha256（前 16 位） | 说明 |
|---|---|---|
| live-icu-run8.log | `2fee0eb76ea56d93` | 最终轮五步（发现 57 / 搜索 37 / 详情 / 目录 128 / 正文 25 图片块） |
| live-icu-run8-explore-books.log | `5da91130b976538c` | 最终轮 `exploreBooks`（3 条漫画） |
| live-icu-run8-try1.log | `f3a2d5a93712f78b` | 同轮首次运行：`exploreUrl` 站点风控 → `E_JS_EXCEPTION`，重试轮成功 |
| final4-all-tests.log | `5a46308c857d9fff` | 全量测试 `+3079 ~8: All tests passed!` |
| final4-analyze.log | `ecd7929b91f0b0d6` | 静态分析 `No issues found!` |
| login_check_js.dart | `9e11be0872496b6e` | 第二轮新增：`loginCheckJs` 包裹与信封解析 |
| login_check_js_test.dart | `888d37f772232d1c` | 第二轮新增回归测试（8 项） |
| js_http_bridge_source_gaps_test.dart | `8a182ee3e541a11e` | 第二轮新增回归测试（18 项） |
| live-icu-run5.log | `c28c53621a69d3be` | 第一轮五步 |
| live-icu-run5-explore-books.log | `5d32aceae74c612d` | 第一轮 `exploreBooks` |
| live-icu-run7-explore-books-try1.log | `128db11049a9c47b` | 第一轮 `exploreBooks` 重试轮 |
| final3-all-tests.log | `ad3c862efd690149` | 第一轮全量测试 `+3053 ~8` |
| final3-analyze.log | `8cb9e185226bd499` | 第一轮静态分析 |
| icu-source.json | `e631f8e35f573962` | 书源快照 |

完整校验值见证据包内 `SHA256SUMS.txt`。

## 入仓工具与测试（复核优化）

原仓库外 `/tmp` harness 已固化为入仓工具，验收可重复执行：

- 真实联网验收 harness：`apps/reader/tool/live_acceptance/run.dart`（用法与阈值见同目录 `README.md`），测试入口 `apps/reader/test/live_acceptance/live_acceptance_test.dart`（`LEGADO_LIVE_ACCEPTANCE=1` 门控，默认跳过，`flutter test` 不联网）。
- record / replay 双轨：`apps/reader/tool/live_acceptance/replay.dart`（`RecordingSourceHttpClient` 脱敏录制、`ReplaySourceHttpClient` 离线回放），测试 `apps/reader/test/live_acceptance/live_acceptance_replay_test.dart`（10 项，合成 HTML、不联网）。
- 书源→引擎能力静态审计器：`apps/reader/tool/source_audit/audit.dart`（文本 / JSON 报告，用法见同目录 `README.md`），测试 `apps/reader/test/tool/source_audit_test.dart`（28 项）。
- 多地址轮换与退避：`apps/reader/lib/core/engine/dart_io_source_http_client.dart`（`IpConnectionDialer`）与 `SourceRequest.dnsIps`，测试 `apps/reader/test/core/engine/dart_io_source_http_client_retry_test.dart`（14 项）。
- `loginCheckJs` 契约与诊断：`apps/reader/lib/core/parser/login_check_js.dart` 与 `apps/reader/lib/core/parser/source_parser.dart`（诊断码 `E_LOGIN_CHECK`），测试 `apps/reader/test/core/parser/login_check_js_test.dart`。

复核验证：`flutter test` 全量 3139 通过 / 9 跳过，`flutter analyze` 0 issues；harness 真实联网 6 步断言通过；replay 10 条测试通过；audit 28 条测试通过。真实书源 JSON、录制 fixture 与抓取样本仍不入库。

## 复现命令

```bash
# 全量测试（最终结果 +3079 ~8: All tests passed!）
cd apps/reader && PUB_CACHE=/root/.pub-cache /tmp/flutter-src/bin/flutter test --no-pub

# 静态分析（最终结果 No issues found!）
cd apps/reader && /tmp/flutter-src/bin/flutter analyze --no-pub

# 第二轮新增定向测试
cd apps/reader && PUB_CACHE=/root/.pub-cache /tmp/flutter-src/bin/flutter test --no-pub \
  test/core/parser/login_check_js_test.dart test/core/engine/js_http_bridge_source_gaps_test.dart

# 纯 Dart 真实联网 harness（apps/reader 隔离副本，去 flutter 依赖）
# 先把 apps/reader/lib 覆盖到 /tmp/legado-live-reader/lib（含 login_check_js.dart）
cd /tmp/legado-live-reader
/tmp/dart-sdk/bin/dart run bin/live_icu.dart    # 五步：发现/搜索/详情/目录/正文（run8）
/tmp/dart-sdk/bin/dart run bin/live_icu2.dart   # exploreBooks（run8）

# 入仓 harness（flutter test 形态，门控开启才联网；书源 JSON 由运行时提供）
cd apps/reader && LEGADO_LIVE_ACCEPTANCE=1 LEGADO_ACCEPTANCE_SOURCE=/tmp/icu-source.json \
  /tmp/flutter-src/bin/flutter test --no-pub test/live_acceptance/live_acceptance_test.dart

# 入仓离线测试：replay（10 项，不联网）与能力静态审计（28 项）
cd apps/reader && /tmp/flutter-src/bin/flutter test --no-pub \
  test/live_acceptance/live_acceptance_replay_test.dart test/tool/source_audit_test.dart
```

结论依赖真实网络，站点侧 TLS 行为与偶发风控会导致偶发失败，复现需按「已知限制」判断。

## 已知限制

- 站点多 IP 多数 TLS reset：重试 10 次仍可能失败，验收期间出现过连续 reset 失败（run8 发现分类第 4 次、搜索第 5 次尝试才成功）。
- 站点偶发风控：分类页可能返回人机验证页，书源脚本会调用 `java.startBrowserAwait` 走 Android WebView 弹窗验证；纯 Dart harness 无 WebView 宿主时该调用固定返回 `E_CAPABILITY_UNSUPPORTED`，表现为 run8-try1 的 `E_JS_EXCEPTION`，重试轮成功。
- 第一轮记录的两项 JS 宿主缺口已修复，不再作为限制：`loginCheckJs` 已接入响应流程并支持 `result.body()`/`result.url()` 信封通道；`java.connect` 已继承书源请求头（含 UA）、透传 `enabledCookieJar` 并支持逐跳安全 3xx。
- 登录流程（`loginUrl` / `loginUi`）仍未实现，非本轮验收范围。

## 提交说明

第一轮 6 项修复已提交为 `a0237fa`（分支 `dsh-52f927f3-cd6e`，基线 `cc2d657`）；第二轮两处缺口修复已作为本分支第 2 个提交提交并推送（提交标题 `fix: 补齐 loginCheckJs 响应检查与 java.connect 头/Cookie/重定向能力`）。第二轮改动明细见证据包 `changes.diff`（4 个已跟踪文件：`rule_engine.dart`、`js_http_bridge.dart`、`js_interpreter_evaluator.dart`、`source_parser.dart`；另 3 个新增文件随证据包副本提供：`login_check_js.dart`、`login_check_js_test.dart`、`js_http_bridge_source_gaps_test.dart`）；真实书源 JSON、抓取样本与 `/tmp` harness 脚本不入版本库，完整证据包保留在仓库外 `/root/workspace/handoff/icu-acceptance/`。
