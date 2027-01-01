# source-compat-fix：得奇小说书源兼容修复与分类列表简介/字数恢复

| 字段 | 内容 |
| --- | --- |
| 需求标识 | source-compat-fix |
| 需求名称 | 得奇小说书源兼容修复（`@textNodes`、`replaceRegex @js:`、`jsLib` 全局注入、`java.ajax` 选项串与请求头）＋ 恢复分类列表简介与字数展示 |
| 绑定功能分支 | `dsh-8817dc6e-04b9` |
| 目标合并分支 | main |
| 需求状态 | 待验收（修复、测试与文档已完成并本地提交，版本号 `1.0.22+23`；本地 `flutter analyze --no-pub` 0 issue、全量 `flutter test --no-pub` 3924 通过 / 14 条件跳过 / 0 失败；合并 `origin/main` 后由 PR CI 复验；真机与真实站点联网验收未做） |
| 创建日期 | 2027-01-01 |
| 更新日期 | 2027-01-01 |

## 目标

得奇小说等 Legado 书源在本机解析时存在能力缺口与界面回退：

- 规则取值缺 `@textNodes`，取不到元素的直接文本节点；
- `ruleContent.replaceRegex` 只按正则处理，不支持 Legado 走 `AnalyzeRule.getString` 的 `@js:` / `<js>...</js>` 脚本形态；
- 书源内联 `jsLib` 仅服务 `searchUrl` 的 `{{函数名()}}` 占位，未作为全局函数库注入脚本求值，书源 JS 库定义的函数（如 `towan`）在 `@js:` / `<js>` 中不可调用；
- `java.ajax` 只接受裸 URL，Legado 的 `url,{...}` 尾随选项串被整条当作 URL，`headers` 里的 `Referer` / `X-Requested-With` 也因不在允许白名单无法外发；
- 分类（发现/搜索）列表行不显示字数（简介仍保留两行展示）。

目标：补齐上述书源兼容能力后，得奇小说书源的字数（如 `548.8万字`、`643.9万字`）与正文可正常解析；分类列表恢复字数展示且不回归简介与详情页布局。

## 交付范围（改动清单）

- **`@textNodes`**（`apps/reader/lib/core/engine/css_rule.dart`）：新增 `@textNodes` / 规则末段 `textNodes` 提取——取元素**直接**文本节点，逐个按 `<= 0x20` 裁剪（对齐 Kotlin `trim { it <= ' ' }`，不裁 NBSP 等更宽空白），非空者以 `\n` 连接，不含后代文本；条目根上下文下 `@text` / `@textNodes` 仍按根元素取值；`@text`、`@ownText`、`@html`、`@outerHtml`、`@all`、`@innerHtml`、`@tag` 与属性名提取不变。
- **`replaceRegex` 的 `@js:` 脚本形态**（`apps/reader/lib/core/engine/regex_rule.dart`）：新增 `jsScriptOf`、`applyReplaceRule` 与 `ReplaceRegexResult`——`@js:` 与 `<js>...</js>` 走脚本（全局 `result` 为当前正文文本，返回字符串即替换后正文，允许返回空串表示正文被全部过滤）；`##pattern##replacement`、`##pattern##`、`/pattern/flags`（`i`/`m`/`s`）与裸正则仍按字面量 `replaceAll`；未注入求值器 / 抛错 / 返回 null 时保留原文并标记降级（`degraded`）；非 JS 形态的非法正则仍产出 `error`。
- **`source_parser` 接线**（`apps/reader/lib/core/parser/source_parser.dart`）：`_applyReplaceRegex` 改为 `async` 并接线到 `RegexRule.applyReplaceRule`（`runJs` 经 `jsEvaluator` 以当前正文为 `result`，规则上下文取章节最后一页地址）；正文文本路径与图文块路径（`_finalizeChapterBlocks`）均生效；脚本降级只写固定标签事件「正文替换降级」（脚本原文、正文与异常文本不进操作日志）；非法正则仍抛 `invalidFormat`。
- **`jsLib` 全局注入**（`apps/reader/lib/core/engine/js_interpreter_evaluator.dart`）：`RuleContext.jsLib` 非空且通过 `JsLibraryScope.wrap` 预检、不含保留名时，在本次求值前单独求值库源码装入全局作用域，`@js:` / `<js>` / `{{}}` 脚本可直接调用库函数；预检失败或命中保留名不注入并追加固定脱敏 `E_CAPABILITY_UNSUPPORTED` 诊断，规则脚本仍照原样求值；`jsLib` 未配置或纯空白时行为不变。
- **`java.ajax` 选项串与请求头**（`apps/reader/lib/core/engine/js_http_bridge.dart`）：解析 Legado 尾随选项串 `url,{...}`（`_splitAjaxOptionString` 从右向左扫描，严格 JSON 对象才拆分）；只取 `headers` 经白名单/敏感头/长度/控制字符过滤后覆盖同名书源静态头；`referer` / `x-requested-with` 加入允许白名单；有选项串但选项与书源头均无 `Referer` 时用 `baseUri` 兜底（基址含查询串/片段时不外发）；选项串非法/超长/缺 URL 主体时整条按 URL 处理、不抛解析异常；无选项串旧行为不变；选项其它键（`method`/`body`/`charset`/`timeout`）当前忽略。
- **分类列表字数 UI**（`apps/reader/lib/features/reader/presentation/book_result_row.dart`）：发现/搜索列表行恢复字数标签（`tag` 统一标签实现，字数用 `accentSoft` 底色、`语义标签 字数，<值>`、单行省略，空/纯空白不占位且不占用标签行），简介保持两行省略展示；详情页不显示字数，标签与布局不变。
- **测试**（新增 4 个文件 + 修改 2 个文件）：`apps/reader/test/core/engine/legado_text_nodes_rule_test.dart`（12 项）、`replace_regex_js_rule_test.dart`（13 项）、`legado_js_library_rule_test.dart`（13 项）、`apps/reader/test/core/parser/content_replace_regex_js_test.dart`（11 项，正文端到端接线）；`apps/reader/test/core/engine/js_http_bridge_source_gaps_test.dart`（33 项，新增 `java.ajax` 选项串与请求头转发 8 项）；`apps/reader/test/features/reader/book_result_row_test.dart`（字数与两行简介布局）。
- **文档**：`docs/compat/legado-compat-spec.md`（新增本机规则取值与 `replaceRegex` 口径段）、`docs/compat/legado-capability-matrix.md`（`@js:` / `<js>`、JS 引擎接入、JS 全局变量、`java.*` 网络请求等行与阶段记录更新）、本文件与 `docs/versions/README.md` 索引。

明确不包含：`java.ajax` 选项串的 `method` / `body` / `charset` / `timeout`；`IsolateJsEvaluator` 路径不读 `jsLib`、`source.refreshJSLib` 未实现；不涉及版本发布声明、`updates/preview.json` 与 `AGENTS.md`；真机 / 真实站点联网验收。

## 验收记录

- 本地（Linux，分支 `dsh-8817dc6e-04b9`）`flutter analyze --no-pub`：0 issue。
- 本地全量 `flutter test --no-pub`：3924 通过 / 14 条件跳过 / 0 失败。
- 合并 `origin/main`（`a0239cd`）后未再跑本地全量测试，由 PR CI 复验。
- **真机与真实站点联网验收未做**：以上仅覆盖离线单测与静态分析，不代表得奇小说书源在真实站点上的解析成功。

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | 得奇小说书源解析兼容需求 | 新增 `@textNodes`、`replaceRegex @js:` + `source_parser` 接线、`jsLib` 全局注入、`java.ajax` 选项串与请求头转发；分类列表恢复字数与简介展示 | 引擎规则、正文解析、JS 求值与 HTTP 桥、分类列表 UI、`docs/compat` 与版本文档 | 已实现并本地验证；版本号升至 `1.0.22+23`；待 PR CI 复验、合并与真机验收 |

## 关联文档

- [Legado 兼容规格](../../compat/legado-compat-spec.md)
- [Legado 能力矩阵](../../compat/legado-capability-matrix.md)
- [版本需求索引](../README.md)
