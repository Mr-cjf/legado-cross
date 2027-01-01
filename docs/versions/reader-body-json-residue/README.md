# reader-body-json-residue：正文 JSON 残留修复（字面 `<br\/>` 与内联 JSON 字段）

| 字段 | 内容 |
| --- | --- |
| 需求标识 | reader-body-json-residue |
| 需求名称 | 正文 JSON 残留修复：字面 `<br\/>`（`\/` 未还原）与内联 JSON 片段字段残留（`cle_id":6646,"chapter_id":5259137,"content":"“`）的清洗与提取 |
| 绑定功能分支 | `fix/reader-json-escape` |
| 目标合并分支 | main |
| 需求状态 | 已发布（v1.0.33 / 1.0.33+34；PR #102 合并 `4b172da`；2027-01-01 发布 `v1.0.33`（Release id `506847895`，publishedAt 2027-01-01T19:58:05Z；自动构建 run `53189321433` success、自动发布 run `53190179914` success；十二资产全部 `state=uploaded`，sha256 与 `SHA256SUMS.txt` / `SHA256SUMS-1.0.33.txt` 及 `updates/preview.json`、`updates/releases.json` 逐条核对一致）；实现与本地验证：`flutter analyze --no-pub` 0 issue、定向 8 文件 212 通过、全量 `flutter test --no-pub --concurrency=4` 4638 通过 / 0 失败 / 14 跳过；真机与真实站点未验证；按 main 上 fcf9b3a 门禁政策（删除 Flutter 测试代码），本 PR 不包含测试文件改动） |
| 创建日期 | 2027-01-02 |
| 更新日期 | 2027-01-02 |

## 背景与目标

上一轮（[reader-unicode-preload-download](../reader-unicode-preload-download/README.md)）修好字面 `\uXXXX` 乱码后，用户反馈阅读正文仍有两类残留：

- **字面 `<br\/>`**：`\u003cbr\u003e` 解出 `<br\/>` 后，`\/` 没有还原成 `/`，HTML 清洗识别不到真实标签，正文直接显示 `<br\>`（带反斜杠）。
- **开头 JSON 字段残留**：正文开头直接显示 `cle_id":6646,"chapter_id":5259137,"content":"“`——书源把整段正文当 JSON 字符串二次下发，且从中间截断（只剩 `_id` 尾巴与 `content` 字段名）。
- 用户附带的章节加载日志显示单章加载耗时约 29.5s（日志由用户提供，仓库未存该记录），提示解析链路有重复/低效处理，需在修复的同时收敛规范化责任。

目标（分支 `fix/reader-json-escape`）：

1. 还原 JSON 字符串转义（`\/`、`\"`、`\\`、`\n`、`\r`、`\t`、`\b`、`\f`），让 `\u003cbr\u003e` → `<br\/>` → `<br/>` → HTML 清洗后正确分段。
2. 从内联 JSON 片段（含截断尾巴）中提取 `content` 字段纯正文，丢弃字段名与 JSON 结构；不像 JSON 片段的普通正文一律不动。
3. 把「内联 JSON 提取 → 转义解码 → HTML 清洗」收敛为唯一入口 `normalizeBodyText`，正文链、图文块、缓存读回共用；缓存写入带 `escapesNormalized` 标记，读回不二次解码（`decodeJsonStringEscapes` 非幂等）。

## 根因

1. `decodeUnicodeEscapes` 只处理 `\uXXXX` / `\u{...}`，不处理 JSON 字符串转义：`\u003cbr\u003e` 解出字面 `<br\/>`，`\/` 未还原，HTML 清洗看不到标签，`<br\>` 原样展示。
2. 没有内联 JSON 片段提取：整段 JSON 或截断尾巴（`cle_id":6646,...`）被直接当正文渲染，字段名与 `\"` 等转义暴露给用户。
3. 上一轮 4 处挂载各自解码，责任不统一；分页/多段正文只取第一个 `content`，后续页正文丢失；缓存读回与写入侧重复 format 会让 `\\n` 等转义二次解码（从字面 `\n` 变真换行），冷读与热读不一致。

## 修复方案

1. **`unicode_escapes.dart`**：
   - `decodeUnicodeEscapes`（`:53`）：不变（只解字面 `\uXXXX` / `\u{...}`，最多 2 轮有界 `:57-61`，幂等）。
   - 新增 `decodeJsonStringEscapes`（`:80`）：单趟扫描，8 种 JSON 转义 `\/` `\"` `\\` `\n` `\r` `\t` `\b` `\f`；非 JSON 转义（含 `\u`、孤立反斜杠）保留原样；非幂等。
   - 新增 `normalizeEscapedBody`（`:129`）：仅当文本含 `\/` 或 `\"` 时才先 `decodeJsonStringEscapes`，之后 `decodeUnicodeEscapes`；单次、非幂等。
2. **`json_content_extractor.dart`**：新增 `extractJsonContentField`（`:38`）：
   - 找 `"content":"` 或 `"content": "`（冒号两侧允许空白）；
   - `"content"` 键前一个非空白字符必须是 `{`、`,` 或文本开头（`_contentKeyIsStructured` `:81`）；
   - 整体像 JSON 片段：以 `{` 开头，或伴随 `_id` / `chapter_id` / `article_id` / `book_id` / `title` 字段，或截断尾巴 `\w+_id":`（`_looksLikeJsonFragment` `:187`）；
   - 占比约束：长文本中提取值（去空白）≥ 原文（去空白）的 50%（`_contentDominatesInput` `:97`，`_ratioCheckMinLength = 80` `:250`）；短文本（<80）改为要求 `content` 值引号之外不出现散文、只有 ASCII JSON 结构字符（`_outsideValueIsJsonStructure` `:131`）；
   - 闭合字面量用 `jsonDecode` 解码；截断或解码失败用 `decodeJsonStringEscapes` 手动解码（`_readStringLiteral` `:198`）；字面 `\uXXXX` 由调用方统一解一次。
3. **`body_text_normalizer.dart`**：新增 `normalizeBodyText`（`:20`）——`extractJsonContentField` 命中则 `decodeUnicodeEscapes(提取值)`，未命中则 `normalizeEscapedBody`；结果仍像 HTML 时 `HtmlFormatter.format`。挂载：
   - `source_parser._formatContentHtml`（`source_parser.dart:4103`）；
   - `content_block_extractor._normalizeBlockText`（`content_block_extractor.dart:310`，调用 `:315`）；
   - `reader_content_repository._readStoredChapter`（`reader_content_repository.dart:457`，旧缓存兜底 `:484`）与 `_decodeBlockTexts`（`:511`，调用 `:520`）。
4. **`source_parser`**：分页/多段按页规范化后合并（`:2199-2206` `segments.map(_formatContentHtml).join('\n')`），不再只取第一个 `content`；`_finalizeChapterBlocks`（`:2465`）不再重复解码（`:2478` 注释）。
5. **`reader_content_repository`**：缓存 payload 新增 `escapesNormalized: true`（写入 `:613`）；新缓存读回直接返回 `content` / `blocks`（`:480-490`，不再二次 format）；旧缓存（无标记）一次性 `normalizeBodyText` 兜底（`:484` 正文、`:520` 块文本）；缓存文件不改写。

## 功能与行为

### 行为变化

- `\u003cbr\u003e` → `<br/>` → 按标签语义分段；`\u003cbr\/\u003e` → `<br\/>` → `<br/>` → 分段，正文不再显示 `<br\>`。
- 内联 JSON 片段（完整或截断）只显示 `content` 值纯正文，开头 `cle_id":6646,...` 字段名与 `\"` 残留消失。
- 分页/多段章节逐页提取并合并，多页正文不再只保留第一页。
- 新缓存写入带 `escapesNormalized: true`；读回直接返回存储值（不重复 format、不重复解码），冷读与热读一致；`replaceRegex` 之后的文本不会被读侧再清洗。
- 旧缓存（无标记）读回时仍一次性提取+解码兜底，缓存文件不改写、无需清缓存；旧缓存块文本与新 `normalizeBlockText` 的空白折叠差异见「已知取舍」。

### 已知取舍与限制

- 触发条件（文本含 `\/` 或 `\"`）是全局的：触发时同段 `\n`、`\t` 等一并解码（如 `甲\/乙\n丙` → 真换行；该段里 `C:\new` 会被变换行）；不含触发特征时 `C:\new`、`D:\temp` 原样保留。
- `\\u0041` 在触发路径下经 JSON 解码为字面 `\u0041` 后再解为 `A`（最多两层）；单独 `\\u0041`（无 `\/` / `\"`）保持原样。
- JSON 片段检测是启发式：短文本中纯 ASCII 英文散文引用 JSON 片段仍可能被误判为片段。
- `@js:` 正文后处理静态截断不变（既有已知限制，不在本轮）。
- 旧缓存块文本与 `normalizeBlockText` 的空白折叠差异、图文路径 `replaceRegex` 双重执行与 `sourceRegex` 用原文、占比判定开销记为已知限制/后续。
- 未验证：真实书源站点联网、六端构建与真机、旧缓存实机读回。

## 实现落点

| 模块 | 文件 | 关键锚点 |
| --- | --- | --- |
| 转义解码 | `apps/reader/lib/core/parser/unicode_escapes.dart` | `decodeUnicodeEscapes` `:53`（有界轮次 `:57-61`、代理对 `:212-220`、`\u{...}` `:229`）、`decodeJsonStringEscapes` `:80`、`normalizeEscapedBody` `:129`、`_jsonEscapeReplacement` `:140` |
| 内联 JSON 提取 | `apps/reader/lib/core/parser/json_content_extractor.dart` | `extractJsonContentField` `:38`、`_findContentValueStart` `:55`、`_contentKeyIsStructured` `:81`、`_contentDominatesInput` `:97`、`_outsideValueIsJsonStructure` `:131`、`_looksLikeJsonFragment` `:187`、`_readStringLiteral` `:198`、`_ratioCheckMinLength` `:250` |
| 统一入口 | `apps/reader/lib/core/parser/body_text_normalizer.dart` | `normalizeBodyText` `:20`（提取 → 解码 → HTML 清洗 `:21-26`） |
| 正文文本链 | `apps/reader/lib/core/parser/source_parser.dart` | 分页按页规范化合并 `:2199-2206`、图文调用 `:2228`、`_finalizeChapterBlocks` `:2465`（不重复解码 `:2478`）、`_formatContentHtml` `:4103` |
| 块文本 | `apps/reader/lib/core/parser/content_block_extractor.dart` | `_normalizeBlockText` `:310`（`normalizeBodyText` `:315`） |
| 缓存读写 | `apps/reader/lib/features/reader/data/reader_content_repository.dart` | `_readStoredChapter` `:457`、`escapesNormalized` 判定 `:480`、新缓存直返 `:482-490`、旧缓存兜底 `:484`、`_decodeBlockTexts` `:511`（`:520`）、写入标记 `:613` |
| HTML 清洗 | `apps/reader/lib/core/parser/html_formatter.dart` | `_format` `:67`、实体解码 `:85`、剥标签 `:89`（本轮未改，顺序沿用上一轮） |

## 交付范围

**本分支包含：** 上述 5 项实现、文档（本文件、[版本索引](../README.md) 索引行、[reader-unicode-preload-download](../reader-unicode-preload-download/README.md) 过期描述与行号、[平台矩阵](../../platform-matrix.md) Dart 侧文件清单）与版本号（1.0.33+34）。测试文件改动仅用于合并前本地验证，按 main 上 fcf9b3a「删除 Flutter 测试代码并同步验证门禁」的政策不随本 PR 提交（备份在仓库外 `/tmp/legado-verify/json-fix-tests/`）。

**明确排除：**

- 不改业务数据模型与既有缓存键（仍 `reader.chapter.v2.<bookId>#<index>`，payload 只加 `escapesNormalized` 标记）。
- 不改写已落盘缓存文件（旧缓存读侧兜底）。
- `@js:` 正文后处理静态截断不在本轮。
- 不做六端构建、真机与真实站点联网验收；不涉及版本号、CI 与发布。

## 测试与验收记录

- 环境：本机 Flutter 3.50.4 / Dart 3.14.4（Linux 容器，`PATH=/tmp/flutter-run/bin`），分支 `fix/reader-json-escape`。
- 测试文件（合并前本地验证，不随 PR 提交；备份在仓库外 `/tmp/legado-verify/json-fix-tests/`）：新增 `apps/reader/test/core/parser/json_content_extractor_test.dart`（14 项）；更新 `test/core/parser/unicode_escapes_test.dart`（扩至 24 项）、`content_test.dart`、`content_blocks_test.dart`、`content_source_blocks_test.dart`、`test/features/reader/reader_content_repository_test.dart`。
- `flutter analyze --no-pub`（`apps/reader`）：`No issues found!`（exit 0，日志 `/tmp/legado-verify/analyze-r4.log`）。
- 定向测试（8 文件）：`flutter test --no-pub test/core/parser/json_content_extractor_test.dart test/core/parser/unicode_escapes_test.dart test/core/parser/html_formatter_test.dart test/core/parser/content_test.dart test/core/parser/content_blocks_test.dart test/core/parser/content_source_blocks_test.dart test/features/reader/reader_content_repository_test.dart test/features/reader/reader_controller_test.dart`：`+212 All tests passed!`。
- 全量测试（`flutter test --no-pub --concurrency=4`）：`04:57 +4638 ~14: All tests passed!`（4638 通过、0 失败、14 跳过；日志 `/tmp/legado-verify/full-r6.log`）。
- 以上为合并前本地验证；按 main 上 fcf9b3a 门禁政策（删除 Flutter 测试代码，门禁为 `flutter analyze --no-pub`），本 PR 不包含测试文件改动。
- **未验证**：真实书源站点联网、六端构建与真机、旧缓存实机读回。
- 以上只覆盖离线单测与静态分析，不代表真实书源站点与真机效果。
- **发布后核验（2027-01-02）**：`v1.0.33` 已发布（Release id `506847895`，publishedAt `2027-01-01T19:58:05Z`，非草稿/非预发布），自动构建 run `53189321433` 与自动发布 run `53190179914` 均 success；12 资产全部 `state=uploaded`，`SHA256SUMS.txt`（5 条旧名）与 `SHA256SUMS-1.0.33.txt`（5 条带版本号）sha256 一致且与 Release 资产、`updates/preview.json` / `updates/releases.json` 逐条比对 12/12 一致；`README.md`、`docs/windows-install.md` 下载入口已指向 1.0.33。**异常**：`release-auto` 的 notarize-macos 签名/公证步骤实际被 skipped，macOS 产物未签名未公证（Release 说明已注明未签名与首次打开处理方式）。

## 验收标准

- [x] `decodeJsonStringEscapes` 单趟解 8 种 JSON 转义、非 JSON 转义保留、非幂等（`unicode_escapes_test.dart`）。
- [x] `normalizeEscapedBody` 仅含 `\/` 或 `\"` 触发 JSON 转义解码，之后 `decodeUnicodeEscapes`（`unicode_escapes_test.dart`）。
- [x] `extractJsonContentField` 覆盖完整/截断内联 JSON、结构约束、伴随字段、占比与短文本约束、误判保护（`json_content_extractor_test.dart`，14 项）。
- [x] `\u003cbr\u003e` / `\u003cbr\/\u003e` 不再显示字面标签或 `<br\>`；JSON 字段残留被提取（`content_test.dart`、`content_source_blocks_test.dart`、`content_blocks_test.dart`）。
- [x] 分页/多段按页规范化后合并；`_finalizeChapterBlocks` 不重复解码（实现见 `source_parser.dart:2199-2206`、`:2478`；定向测试 212 通过）。
- [x] 缓存：新缓存带 `escapesNormalized: true` 读回直返、旧缓存兜底、缓存文件不改写（`reader_content_repository_test.dart`）。
- [x] 定向 8 文件 212 通过；`flutter analyze --no-pub` 0 issue。
- [x] 全量 `flutter test --no-pub --concurrency=4`：`04:57 +4638 ~14: All tests passed!`（4638 通过 / 0 失败 / 14 跳过；合并前本地验证）。
- [ ] 真实书源站点联网验收、六端构建与真机：本轮未执行。
- [ ] `@js:` 正文后处理截断：已知限制，不在本轮。

## 依赖与待确认事项

- 全量 r6 已回填（4638 通过 / 0 失败 / 14 跳过）；发版已完成：`v1.0.33`（Release id `506847895`；自动构建 run `53189321433` success、自动发布 run `53190179914` success；十二资产 sha256 核对一致）。
- JSON 片段检测的误判取舍（纯 ASCII 英文散文引用 JSON 片段）待真实样本验证，必要时收紧。
- `\/` 触发时同段 `\n` / `\t` 一并解码的副作用（Windows 路径）为已知取舍，待用户确认可接受。
- 旧缓存块文本与 `normalizeBlockText` 空白折叠差异、图文路径 `replaceRegex` 双重执行、`sourceRegex` 用原文、占比判定开销记为后续优化项。

## 关联文档

- [版本与功能分支规范](../README.md)
- [reader-unicode-preload-download 需求文档](../reader-unicode-preload-download/README.md)（上一轮正文乱码修复、预加载与整本下载；本轮扩展其转义边界与挂载）
- [六端平台矩阵](../../platform-matrix.md)
- [source-compat-fix 需求文档](../source-compat-fix/README.md)（`replaceRegex` / `@js:` 能力边界参考）

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-02 | 用户反馈：`\uXXXX` 乱码修好后正文出现字面 `<br\/>` 与开头 JSON 字段残留；附带章节加载日志单章约 29.5s | 原「只解字面 `\uXXXX`、不做 JSON 转义与内联 JSON 提取」被取代：新增 JSON 字符串转义解码、内联 JSON `content` 提取、统一入口 `normalizeBodyText`、分页按页规范化合并、缓存 `escapesNormalized` 标记与旧缓存兜底 | `unicode_escapes.dart`、`json_content_extractor.dart`、`body_text_normalizer.dart`、`source_parser.dart`、`content_block_extractor.dart`、`reader_content_repository.dart`、5 个测试文件更新 + 1 个新增、本文件与[版本索引](../README.md)、[reader-unicode-preload-download](../reader-unicode-preload-download/README.md) 过期描述与行号、[平台矩阵](../../platform-matrix.md) Dart 侧文件清单 | 实现与本地验证完成（`flutter analyze --no-pub` 0 issue、定向 8 文件 212 通过、全量 `04:57 +4638 ~14: All tests passed!`（4638 通过 / 0 失败 / 14 跳过））；版本号升至 1.0.33+34；按 main 上 fcf9b3a 门禁政策测试代码不纳入仓库；文档同步完成，状态待发版 |
| 2027-01-02 | 提交前准备（全量结果回填 + 门禁政策对齐） | 原「全量 r6 待回填、测试随 PR 提交」改为实绩回填，并按 main 上 fcf9b3a 门禁政策（删除 Flutter 测试代码，门禁 = `flutter analyze --no-pub`）不把测试文件改动纳入 PR；版本号升至 1.0.33+34 | 本文件、[reader-unicode-preload-download](../reader-unicode-preload-download/README.md)、[版本索引](../README.md)、`apps/reader/pubspec.yaml` | 全量 `04:57 +4638 ~14: All tests passed!`（`/tmp/legado-verify/full-r6.log`）、analyze 0 issue（`/tmp/legado-verify/analyze-r4.log`）回填；测试备份在 `/tmp/legado-verify/json-fix-tests/`；版本 1.0.32+33 → 1.0.33+34 |
| 2027-01-02 | 发布后核验回写（1.0.33 已发布） | 需求状态由「待发版」改为「已发布」并补发布与核验事实（Release id `506847895`、自动构建 run `53189321433`、自动发布 run `53190179914`、十二资产 sha256 与 SHA256SUMS / 更新清单逐条一致） | 本文件「需求状态」「测试与验收记录」「依赖与待确认事项」、[版本索引](../README.md) 索引行 | `v1.0.33` 发布后核验通过（12/12 资产 `state=uploaded`、sha256 一致、下载入口指向 1.0.33）；docs-sync 不自动更新本需求状态，本次手动回写状态与验收记录 |
