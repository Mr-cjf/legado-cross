# 书源 → 引擎能力静态审计器

## 用途

给一份 Legado 书源 JSON 做**静态**能力盘点：把书源规则字段里用到的
引擎能力（JS 宿主成员、模板占位、选择器语法、正文规则取值）逐条列出来，
每条给出「能力名 / 状态 / 命中字段 / 风险提示」，末尾汇总风险等级。

它是验收/排查的前置筛查工具：**只看规则文本**，不执行脚本、不联网、不改
书源，因此可以放心对真实书源（含私有站点地址）跑。

扫描范围（书源顶级字段，按此顺序）：

`exploreUrl`、`loginCheckJs`、`searchUrl`、`ruleSearch`、`ruleBookInfo`、
`ruleToc`、`ruleContent`、`ruleExplore`。

其中 `exploreUrl` 与 `loginCheckJs` 整段按 JS 脚本处理，其余字段里以
`<js>` / `@js:` / `javascript:` 开头的字符串也按 JS 处理；JS 文本只匹配
宿主成员与模板占位，**不匹配** `&&` / `||` 这类选择器语法（否则 JS 的
逻辑运算符会全部误报）。

## 用法

```bash
cd apps/reader

# 文本报告
dart run tool/source_audit/audit.dart --source /tmp/icu-source.json

# JSON 报告（便于脚本消费）
dart run tool/source_audit/audit.dart --source /tmp/icu-source.json --json

# 书源路径也可由环境变量提供（与 live_acceptance harness 共用同一变量）
LEGADO_ACCEPTANCE_SOURCE=/tmp/icu-source.json dart run tool/source_audit/audit.dart
```

`--source <path>` 优先于 `LEGADO_ACCEPTANCE_SOURCE`；两者都缺、文件读不到
或不是合法 JSON 时，错误打到 stderr、退出码 2。未知参数同样退出码 2。

文本报告形态（每命中能力一行，末尾一行汇总）：

```
== 书源能力静态审计 ==
书源：<bookSourceName>（<bookSourceUrl>）
扫描字段：exploreUrl、loginCheckJs、...
命中能力（N）：
  [部分] java.connect | 字段：exploreUrl、loginCheckJs | 风险：<提示>
  ...
汇总：命中 N 项（支持 a / 部分 b / 不支持 c）→ 需注意
```

JSON 报告形态：`{source:{name,url}, scannedFields:[...], hits:[{capability,
status, fields, hint}], summary:{total, supported, partial, unsupported, risk}}`。
未命中的能力不输出。

## 状态口径

能力状态取自 `docs/compat/legado-capability-matrix.md` 的**当前工作区**
实现（含 1.0.6+7 之后的本地开发条目），只分三档：

| 状态 | 含义 |
| --- | --- |
| 支持 | 当前工作区有实现，语义按矩阵口径可用 |
| 部分 | 有实现但只覆盖子集，或需额外开启/注入、仅某平台可用、语义待验证 |
| 不支持 | 仓库内没有实现入口（当前表内暂无此档条目，保留以防回填） |

风险汇总：任一命中不是「支持」→ `需注意`；全部命中都是「支持」（或没有
命中）→ `无风险`。

**重要**：这里的「支持/部分」描述的是**当前工作区**，不区分已发布版本。
矩阵明确记录的「已发布 1.0.4+5 不含 X」这类差异，本工具不体现——要判断
某个已发布版本能不能跑，必须按矩阵逐条核对发布口径，不能拿本工具的输出
当放行凭证。

## 局限（务必先读）

1. **动态生成的 JS 会漏报**：本工具是正则文本匹配，不解析 JS AST。
   `java["con" + "nect"]`、`java[fn]()`、运行时拼出的 `result.body()`、
   从 `jsLib` / 字符串模板拼出来的成员名，一律扫不出来。
2. **只看文本，不看语义**：命中不等于会执行到（死分支、注释、被 try/catch
   吞掉的路径也会命中）；未命中也不等于安全。
3. **不做上下文求值**：`{{book.name}}` 这类模板只报「用到了」，不判断该
   阶段是否真的注入了 `book` 上下文；`java.startBrowserAwait` 只报「用到
   了」，不判断当前是不是 Android。
4. **能力表是内置快照**：矩阵更新后需要同步 `audit.dart` 里的
   `kCapabilityRules`（能力名 / 状态 / 风险提示 / 匹配正则），本工具不读
   矩阵文件。
5. **不校验书源合法性**：只做能力盘点，不做 `bookSourceUrl` 格式、必填字段
   等结构校验（那是 `SourceChecker` / 校验器的职责）。
6. **扫描范围固定**：只扫 8 个顶级字段；`header`、`jsLib`、`ruleReview`、
   `ruleToc.preUpdateJs` / `formatJs`、URL 选项等不在范围内。
7. **结论只作风险提示**：本工具的输出**不能当作放行凭证**。真实可用性仍要
   靠 `tool/live_acceptance/run.dart`（真实联网验收）与测试套件验证。

## 测试

> **测试代码已按用户要求删除（2027-01-02）**：`apps/reader/test` 不再存在，下述 `flutter test` 命令与用例清单均为删除前的历史记录，不再可执行；源码静态检查改用 `flutter analyze --no-pub`。

```bash
cd apps/reader
flutter test test/tool/source_audit_test.dart
```

用例覆盖：`result.code()` / `result.body()` 命中、`java.connect` 命中、
`&&` 选择器命中（且 JS 字段里的 `&&` 不误报）、`{{page}}` / `{{book.name}}`
模板命中、`imageStyle FULL` 命中、无命中与全「支持」命中时汇总为「无风险」、
JSON 报告结构、参数解析错误。
