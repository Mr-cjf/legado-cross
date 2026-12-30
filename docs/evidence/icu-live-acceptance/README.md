# Icu 书源真实联网验收证据入口

## 目标

以真实站点为对象，验证 Legado 兼容引擎（`SourceParser` + `default_rule_engine` + 纯 Dart `js_interpreter` 0.0.5 执行器）对 Icu 书源的完整六阶段链路是否可用：发现分类 → 发现→书单 → 搜索 → 详情 → 目录 → 正文，并覆盖跨阶段传输重试。

被测代码位于 `apps/reader/lib/core/parser/source_parser.dart`、`apps/reader/lib/core/engine/`。

## 结论

六阶段全部通过（传输重试项在重试内成功）。验收过程中暴露的 11 处失败均定位到**引擎能力缺口**（6 项已修复，均带回归用例），另 1 项归因为书源规则语义（`checkKeyWord`）。修复后 flutter 全量测试 `+3053 ~8: All tests passed!`，`flutter analyze` 无 issue。

## 六阶段矩阵摘要

| 阶段 | 状态 | 事实要点 | 根因分类 |
|---|---|---|---|
| 发现分类 exploreUrl | 通过 | 57 条（55 链接 + 2 分组头） | 引擎能力缺口（已修） |
| 发现→书单 exploreBooks | 通过 | 分类路径下返回 3 条漫画结果 | 引擎能力缺口（`checkKeyWord` 误用，已修） |
| 搜索 searchUrl + ruleSearch | 通过 | 37 条（页面 38 条，1 条按 `checkKeyWord` 语义过滤） | 引擎能力缺口（列表 `&&` 合并）+ 书源规则 |
| 详情 ruleBookInfo | 通过 | 书名 / 封面 / 分类 / 最新章节 / 简介 / 目录链接均正确 | 引擎能力缺口（`{{book.*}}` 上下文，已修） |
| 目录 ruleToc | 通过 | 128 章，`isComplete=true` | — |
| 正文 ruleContent | 通过 | blocks=25，imageBlocks=25（`imageStyle=FULL`，`data-original`） | 引擎能力缺口（type0 + FULL，已修） |
| 跨阶段传输重试 | 通过（重试内成功） | TLS reset → `E_HTTP` 重试后成功；曾出现 11 连 reset 失败，后续轮次成功 | 站点网络问题 + 引擎能力缺口（错误分类，已修） |

修复项与代码定位见证据包内 `REPORT.md`；能力矩阵同步见 [legado-capability-matrix.md](../../compat/legado-capability-matrix.md)。

## 证据包路径

`/root/workspace/handoff/icu-acceptance/`（仓库外，不入版本库，避免提交抓取样本与书源原文）

内容：多轮 live 运行日志（run4~run7 共 6 份）、全量测试与静态分析日志、纯 Dart harness 源码（`live_icu.dart`、`live_icu2.dart`）、`icu-source.json`（书源快照）、`changes.diff`（本次工作树改动）、2 个新增回归测试文件、`REPORT.md`、`SHA256SUMS.txt`。

## 关键 sha256 前缀

| 文件 | sha256（前 16 位） |
|---|---|
| live-icu-run5.log | `c28c53621a69d3be` |
| live-icu-run5-explore-books.log | `5d32aceae74c612d` |
| live-icu-run7-explore-books-try1.log | `128db11049a9c47b` |
| final3-all-tests.log | `ad3c862efd690149` |
| final3-analyze.log | `8cb9e185226bd499` |
| icu-source.json | `e631f8e35f573962` |

完整校验值见证据包内 `SHA256SUMS.txt`。

## 复现命令

```bash
# 全量测试
cd apps/reader && PUB_CACHE=/root/.pub-cache /tmp/flutter-src/bin/flutter test --no-pub

# 静态分析
cd apps/reader && /tmp/flutter-src/bin/flutter analyze --no-pub

# 纯 Dart 真实联网 harness（apps/reader 隔离副本，去 flutter 依赖）
# 先把 apps/reader/lib 覆盖到 /tmp/legado-live-reader/lib
cd /tmp/legado-live-reader
/tmp/dart-sdk/bin/dart run bin/live_icu.dart    # 五步：发现/搜索/详情/目录/正文
/tmp/dart-sdk/bin/dart run bin/live_icu2.dart   # exploreBooks
```

结论依赖真实网络，站点侧 TLS 行为会导致偶发失败，复现需按「已知限制」判断。

## 已知限制

- `loginCheckJs` 未接入响应流程、`result.url()` 契约不兼容（当前页面无验证，未触发）。
- `java.connect` 不继承书源 UA/Cookie、拒绝 3xx（当前分类页直接 200，未触发）。
- 站点多 IP 多数 TLS reset：重试 10 次仍可能失败，验收期间出现过连续 reset 失败。
- 以上限制均未被本轮六阶段触发，因此未纳入验收判定。

## 未提交说明

本次改动仅存在于工作树与证据包中，**未执行 `git commit` / `push`**（项目规范要求用户明确授权）。改动明细见证据包 `changes.diff`；工作树基线提交 `cc2d657`。
