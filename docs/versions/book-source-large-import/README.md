# book-source-large-import：支持导入 36 MB 大书源

| 字段 | 内容 |
| --- | --- |
| 需求标识 | book-source-large-import |
| 需求名称 | 支持导入 36 MB / 9,467 条 Legado 大书源：导入上限提升、UTF-8 字节口径、导入与日常读写性能优化；2027-01-01 判重/校验口径对齐 Legado 全量导入（原始 URL + 名称判重、URL 格式/空名称改 warning） |
| 绑定功能分支 | `dsh-20ac0cd4-6015` |
| 目标合并分支 | main |
| 需求状态 | 已发布（v1.0.21 / 1.0.21+22，PR #44 合并 `a0239cd`，2027-01-01；`flutter analyze --no-pub` 0 issue、全量 `flutter test --no-pub` +3890 通过 / ~14 跳过；真实 36 MB 附件端到端测试通过；Android 真机实测完成：预览 8589 ms、确认 1833 ms，新增 8597 / 已存在 41 / 冲突 745 / 无效 84；Windows 真机大书源导入实测未做）；2027-01-01 判重/校验口径对齐 Legado 全量导入的变更待验收（版本号 `1.0.24+25`；真实 36 MB / 9,467 条附件空库测试 add=9467 / conflict=0 / invalid=0、落盘/重开 9,467、再次导入全部 existing；全量检查计数与 PR/合并、真机验收待按最新代码补记） |
| 创建日期 | 2027-01-01 |
| 更新日期 | 2027-01-01（含 PR #44 合并、v1.0.21 正式版发布与 Android 真机实测记录回写） |

## 背景与目标

真实用户书源附件为 36,002,139 字节、9,467 条 Legado 书源（每条 p50 约 1,486 B、最大 271,820 B，`exploreUrl` 占字段值总字节约 57.88%）。旧实现存在两类问题：

- 本地文件导入上限为 16 MiB，36 MB 书源在选文件阶段就会被拒绝；粘贴 JSON 与地址下载沿用 2 MiB 上限，且体积判定混用 UTF-16 码元数（`String.length`）与字节阈值，中文等非 ASCII 内容的实际允许字节与提示不一致。
- 9,467 条规模下，导入与读写路径有多处平方级或全量重复开销：批量分配 `sourceKey` 时每条都复制整份已占用键集合（O(N²)）、每条书源重复 `BookSource.fromJson`、`getAll()` 逐条深拷贝、备份轮转重读并解析整份旧主文件、书源管理页每次 build 全量过滤排序、添加书源单源下拉一次为全部书源构建菜单项。

目标：支持通过「添加书源 → 从文件导入」导入 36 MB 级书源（预览 → 确认 → 落盘），导入后重新打开、管理页操作与单条保存可在可接受时间内完成，界面不因全量重建而卡死。

## 交付范围

- 本地文件导入上限由 16 MiB 提升为 64 MiB（`apps/reader/lib/features/reader/data/source_import_service.dart:208`，`defaultMaxFileImportBytes`）。
- 粘贴 JSON 保持 2 MiB（同文件 `:200`，`maxImportBytes`）。
- 书源地址下载：响应体上限与文件导入一致（64 MiB），单次下载超时 300 秒（同文件 `:212`，`defaultDownloadTimeout`），不再受粘贴文本的 2 MiB 限制。
- 体积判定统一按 UTF-8 编码字节数：新增 `apps/reader/lib/features/reader/data/source_import_limits.dart` 的 `utf8ByteLengthOf`（不分配字节数组即可计算 UTF-8 字节数）与 `formatSourceImportBytes`（KB / MB 保留一位小数），替换原 `text.length` 判定与各处 `_formatBytes`。
- 导入解析、sourceKey 分配、仓库读写、原子存储备份轮转的性能优化，并同步仓库契约的内存隔离约定（读取侧可返回共享实例）。
- 界面：大文件识别加载态与不确定进度条；书源管理页筛选缓存、输入防抖与「清除筛选」；添加书源单源下拉截断与可搜索分页弹窗。
- 新增规模测试 `apps/reader/test/core/persistence/book_source_scale_test.dart` 及对应单测。
- 同步根 [README.md](../../../README.md)、[source-file-import](../source-file-import/README.md)、[flutter-map.md](../../design/modu-ui-handoff/flutter-map.md) 与[版本需求索引](../README.md)。
- 2027-01-01 追加：对齐 Legado 全量导入，判重身份改为「原始 URL（trim）+ 书源名称（trim）」，`bookSourceUrl` 为空/格式非法与 `bookSourceName` 为空改为 warning；`BookSource` 新增内部字段 `rawBookSourceUrl`（不导出）。

明确排除（2027-01-01 调整）：不改书源 JSON 格式与规则引擎；不改变粘贴 JSON 的 2 MiB 限制；未做 isolate 后台化（解析仍在主 isolate 执行）；不涉及下载直链、版本号、发布声明与真机验收。原排除项「判重与更新规则（规范 URL 与去空白名称都相同才判重复）、校验规则」已由 2027-01-01 全量导入口径变更替代（见下节与变更记录）。

## 判重/校验口径变更（对齐 Legado 全量导入，2027-01-01）

当前有效口径（与本文既有判重/校验描述冲突处以本节及变更记录为准）：

- **背景**：真实 36 MB / 9,467 条附件中，745 条与同批次更早条目规范化 URL 相同（多数只差 `#片段` 或结尾 `/`）、82 条 URL 非有效 http(s)、1 条 URL 与名称均为空；旧口径产生 add=8638、conflict=745、invalid=84，无法全量导入。Legado 以书源 URL 为主键、不做 URL 格式校验，可以直接导入全部 9,467 条；本机据此对齐。
- **原始 URL 内部字段**：`BookSource` 新增内部字段 `rawBookSourceUrl`（存储键 `_rawBookSourceUrl`；`toInternalJson` 保留、导出 Legado JSON 不带、旧数据 null）；判重时取 `source.rawBookSourceUrl ?? source.bookSourceUrl` 后 trim。
- **判重身份**：由「规范 URL + 去空白名称」改为「导入原始 URL（trim）+ 书源名称（trim）」，不再使用 `canonicalSourceUrl` 判重；同批内同身份重复按同站变体新增（不再产生不可选的「冲突」状态，`conflictCount` 恒为 0），由 `allocateSourceKey` 分配 `~2`、`~3`… 变体键；已在库同身份条目按 `lastUpdateTime` 走 update/existing。
- **校验放宽**：`bookSourceUrl` 为空或格式非法、`bookSourceName` 为空由 error 改为 warning（不阻断导入）；其它字段类型/范围校验保持 error。`canonicalSourceUrl` 对非法 URL 不再抛异常，回退返回 trim 后的原文；空或含控制字符的 canonical 地址在分配 `sourceKey` 时改用摘要生成键。
- **不变项**：书源 JSON 格式与规则引擎不变；旧数据与真实 URL 不变；导出外部格式不新增内部字段。
- **实测结果（真实 36 MB / 9,467 条附件，空库）**：预览 add=9467 / conflict=0 / invalid=0；确认落盘 9,467 条；重新打开读回 9,467 条；再次导入 9,467 条全部 existing，不新增、revision 不变。耗时：预览 1962 ms、确认 1985 ms、重开 1434 ms、`getAll()` 0 ms。

## 功能与行为（改动摘要）

### 上限与体积口径

- **文件导入**：仍要求 `.json` 或内容为 Legado 书源 JSON 结构的 `.txt`、UTF-8（可含 BOM）、单个书源对象或数组；大小上限改为 64 MiB，按 UTF-8 编码字节数计算。读取按流累计，超过上限立即中断并提示「文件过大，书源文件请控制在 64.0 MB 以内。」（`source_import_service.dart:359`），不整份读入。
- **粘贴 JSON**：上限仍为 2 MiB，同样按 UTF-8 字节数判定；超限提示「书源内容过大（<实际字节>），单个文件请控制在 <上限> 以内。」。
- **地址下载**：`SourceRequest(timeout: 300 秒, maxResponseBytes: 64 MiB)`；`importFromInput` 与预览对下载文本都按 `maxFileImportBytes`（64 MiB）判定体积，不再套用粘贴的 2 MiB。响应体超限提示「下载的书源内容过大（超过 <上限>），请改用本地文件导入。」（不可重试），下载超时提示「下载书源超时，请检查网络后重试。」（可重试），其余网络异常、非 2xx、404、空内容沿用原有「下载书源失败：…」分类提示（`downloadSourceJson`）。

### 导入与解析

- **复用已解析模型**：`DefaultBookSourceValidator` 新增 `validateParsedJson(json, source)`（`default_book_source_validator.dart:235`），与 `validateJson` 结果一致；导入预览对每条书源只执行一次 `BookSource.fromJson`，地址规范化后仅在需要时 `copyWith`，不再重新解析整份 JSON。
- **释放原始条目引用**：预览循环处理完每条后把 `rawItems[i]` 置空，降低整份 JSON 树与预览列表同时驻留的峰值内存。
- **sourceKey 线性分配**：新增 `BookSource.allocateSourceKeyInto`（`book_source.dart:208`）与可变索引 `ImportedSourceKeyIndex`（`source_key_policy.dart:9`）；预览与确认流程持有同一个已占用键集合，整体由 O(N²) 降为 O(N)。原有 `allocateSourceKey` / `resolveImportedSourceKey` 保留，结果逐字节一致。
- **仓库批量导入**：`FileBookSourceRepository.importJson` 只构建一次 `ImportedSourceKeyIndex`；同时改为先校验、校验通过后再解析键并登记，未通过校验的条目不占用键，结果与原逐条口径一致。

### 仓库读写与备份轮转

- **读共享、写隔离**：`getAll()` / `getByUrl()` / `getBySourceKey()` 不再逐条深拷贝，返回仓库内部共享实例（`getAll` 每次新建只读列表）；`save` / `commitBatch` / `importJson` 等写入侧仍保存独立副本，调用方之后修改入参不影响仓库与磁盘。调用方须把读到的书源视为只读：`extra` 与规则 `extra` 的嵌套 Map/List 可变，修改会污染仓库内存态；契约与类注释已补充该约定。
- **提交 diff 判定**：新增 `_jsonContentEquals`（`file_book_source_repository.dart:704`）直接比较 JSON 值树（Map 键顺序不敏感、List 顺序敏感、数值区分 int 与 double），替代两次 `jsonEncode` 文本比较；仅在内容确实不同时写入并复制入参。
- **深拷贝直拷值树**：`_copy` 直接在 JSON 值树上递归复制，替代 `jsonEncode + jsonDecode + fromInternalJson` 往返，字段归一化与未知字段保留结果与旧往返一致。
- **备份轮转轻量化**：`AtomicJsonStore` 记录「已确认有效」主文件的指纹（大小、修改时间、头部 64 字节、`isValid` 口径）。后续写盘若指纹与口径未变，直接把旧主文件字节复制为备份（`AtomicStoreHooks.copyFile`，默认 `source.copy`），不再 `readAsString + jsonDecode + isValid`；写入前会用内存值做一次 `isValid` 自检，自检不通过则不记指纹；外部改写、口径切换或自检失败时回退完整校验，校验不通过仍保留既有有效备份。

### 界面

- **添加书源预览**：条目统计、可保存条目数、是否存在已有项与已选新增/替换数量在预览加载与勾选变化时缓存/增量维护，`build` 不再每次全表扫描；识别文件期间显示「正在识别文件内容，大文件可能需要几秒…」与不确定进度条；保存时显示「正在保存 N 个书源…」。
- **单源下拉与可搜索选源弹窗**：书源超过 12 条时，下拉只展示当前选中项与少量候选（当前选中项始终在列），顶部提供「搜索全部 N 个书源…」；弹窗按名称、地址、分组关键词过滤（预先构造小写检索串），未输入关键词时当前选中项置顶，每页最多展示 50 条并支持「加载更多（还有 N 个）」，换关键词回到第一页。
- **书源管理页**：书源超过 200 条时筛选输入 200ms 防抖，小数据集即时生效；可见列表、行索引与分组候选按 `sources` 列表身份与筛选条件缓存；列表非空时也提供「清除筛选」，清除后焦点归还筛选输入框。

### 规模测试

- 新增 `book_source_scale_test.dart`：合成 9,467 条合法书源、UTF-8 总字节精确等于 36,002,139 的夹具（其中 120 条带大 `exploreUrl` 均摊字节）；流程为 `previewFromFile`（空库预览）→ `confirmPreview` 批量原子落盘 → 重新 `open` 并抽样比对 → `getAll()` 耗时 → 单条 `save()` 耗时（9,467 条规模重写 envelope）→ 同一文件再次预览（全部「已存在」）→ 命令式确认已存在条目（全部 skipped、实际写入 0）。
- 断言门槛：`getAll()` < 1s、单条 `save()` < 2s（宽松阈值，原因写在断言里），并打印 `PERF ...` 行报告实测耗时。

## 阶段成果

- 代码、测试与文档已完成并在分支 `dsh-20ac0cd4-6015` 本地提交（含合并 `main` 的 merge 提交与版本号 `1.0.21+22`）。
- 2027-01-01 本容器（Linux，Flutter 3.50.4）运行 `flutter test --no-pub test/core/persistence/book_source_scale_test.dart` 通过（约 11 秒），`PERF` 输出：
  - 空库预览 9,467 条（previewFromFile）：2974 ms
  - confirmPreview 落盘 9,467 条：2420 ms
  - 重新 open 仓库（36MB 级 envelope）：1949 ms
  - getAll() 9,467 条：1 ms
  - save() 单条（9,467 条规模重写 envelope）：1267 ms
  - 再次预览同一文件 9,467 条：1460 ms
  - 再次确认 3 条已存在书源：78 ms
- 上述数字仅为本容器单次测量，不代表 CI、其他机器或真机；正式验收以实际运行输出为准。
- 全量 `flutter analyze --no-pub` 0 issue；全量 `flutter test --no-pub` +3890 通过 / ~14 跳过；真实 36 MB 附件端到端测试通过：预览 3.7 s、确认 2.4 s、重开 1.7 s、`getAll()` 1 ms，add=8638、conflict=745、invalid=84，重开后读回 8638 条，再次导入全部「已存在」（2027-01-01 判重/校验口径变更前记录，历史保留）。
- **PR 与发布**：PR #44 已合并 main（合并提交 `a0239cd`，2027-01-01T06:04:36Z；修复提交 `752e07f`）；随 1.0.21 正式版发布 `v1.0.21`（Latest Release，Release id `506237318`，target `ee24863`，版本号 `1.0.21+22`（提交 `9268875`）；构建 CI run `53105013390` success，14 job：12 success / 2 skipped）。本版提供 Android APK、Windows x64 ZIP、Linux x64 tar.gz 与 `SHA256SUMS.txt` 四资产及带版本号副本，未上传 macOS 发行包（unsigned 未上传）。
- **Android 真机实测**（2027-01-01）：导入预览 8589 ms、确认 1833 ms，均可完成；结果为新增 8597 / 已存在 41 / 冲突 745 / 无效 84（合计 9,467 条）。Windows 真机大书源导入实测未做。
- 2027-01-01 判重/校验口径变更（对齐 Legado 全量导入）后，真实 36 MB / 9,467 条附件端到端测试通过（空库）：预览 add=9467 / conflict=0 / invalid=0（1962 ms）；确认落盘 9,467 条（1985 ms）；重新打开读回 9,467 条（1434 ms）；`getAll()` 0 ms；再次导入 9,467 条全部 existing，不新增、revision 不变。全量检查计数与真机验收待按最新代码实际运行后补记。

## 验收命令

在仓库根目录执行（本容器 Flutter 位于 `/tmp/flutter-run/bin`，按需加入 PATH）：

```bash
export PATH="/tmp/flutter-run/bin:$PATH"
cd apps/reader
flutter analyze --no-pub
flutter test --no-pub test/core/persistence/book_source_scale_test.dart
flutter test --no-pub test/features/reader/source_import_file_test.dart
flutter test --no-pub test/features/reader/source_import_preview_test.dart test/features/reader/add_source_dialog_test.dart test/features/reader/book_sources_page_test.dart test/features/reader/source_import_service_test.dart
flutter test --no-pub test/core/persistence/file_book_source_repository_test.dart test/core/persistence/atomic_json_store_test.dart test/core/same_url_sources_test.dart
flutter test --no-pub
```

逐项期望：

- `flutter analyze --no-pub`：0 issue。
- `book_source_scale_test.dart`：通过，打印上述 7 条 `PERF`；重新 open 后条数 == 9,467，再次导入 0 add、全部「已存在」，命令式确认全部 skipped。
- 导入与弹窗测试：全部通过，覆盖「默认上限为 64 MiB，超过原 2 MiB 的文件可以正常导入」「下载带 64 MiB 响应上限与 300 秒超时，URL 导入按文件上限判定体积」「响应体超限与下载超时的独立提示」「文本体积按 UTF-8 字节数判定」「sourceKey 线性分配」「大量书源选择器」「筛选防抖与清除筛选」等新增用例。
- 仓库与原子存储测试：全部通过，覆盖读共享/写隔离、`_jsonContentEquals` 内容判定、备份轮转指纹快速路径与回退场景。
- 全量 `flutter test --no-pub`：通过（+3890 通过 / ~14 跳过；该计数为 2027-01-01 判重/校验口径变更前记录，最新全量结果待实际运行更新）。

## 已知限制与后续

- **解析未后台化**：36 MB 文件的 JSON 解析、预览组装仍在主 isolate 同步执行（计划中的 `Isolate.run` 未实施）。本容器预览约 1.5–3 秒，期间界面显示不确定进度条但无法响应其他交互；低端 Android 可能更慢或触发 OOM，后续可把解析/预览移入 isolate。
- **内存峰值未实测**：9,467 条模型与原始 JSON 树在预览期间同时驻留，64 MiB 只是导入护栏；尚未记录 RSS / 内存峰值。
- **读共享约定依赖调用方**：仓库读取接口返回共享实例，修改 `extra` 嵌套结构会污染仓库内存态；目前靠注释约定，未做运行时冻结。
- **备份轮转快速路径**：依赖「大小 + 修改时间 + 头部 64 字节 + `isValid` 口径」指纹；同大小、同头部且修改时间未变的外部改写不会被识别（正常外部改写会改变修改时间）；指纹未命中时回退完整校验，语义与旧实现一致。
- **地址下载超时口径**：实现与测试统一为 `defaultDownloadTimeout = Duration(seconds: 300)`，并补充响应体超限与下载超时的独立提示及测试；根 README、source-file-import、flutter-map 与版本索引已同步为 300 秒。
- **超长 JS 规则另有 64K 上限**（`js_interpreter_evaluator.dart:212`、`js_library_scope.dart:119`），与本轮导入无关，列为后续问题。
- 已完成基本实测：PR #44 已合并并随 `v1.0.21` 发布；Android 真机大书源导入预览与确认均可完成（见阶段成果）；Windows 真机大书源导入实测未做。其余限制（解析在主 isolate、内存峰值未实测、64K JS 规则上限、`v1.0.21` 未上传 macOS unsigned 发行包）保留。

## 关联文档

- [仓库 README](../../../README.md)
- [source-file-import：书架「添加书源」从文件导入](../source-file-import/README.md)
- [版本与功能分支规范](../README.md)
- [墨读 Flutter 现状交接](../../design/modu-ui-handoff/flutter-map.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | 用户要求支持导入 36 MB 大书源（真实附件 36,002,139 字节 / 9,467 条） | 新增本需求：文件导入上限 16 MiB → 64 MiB；地址下载按 64 MiB 限额、超时 300 秒；粘贴 JSON 保持 2 MiB；体积判定统一按 UTF-8 字节数；导入/仓库读写/UI 性能优化；新增规模测试 | 导入服务与限额工具、书源模型与键分配、校验器、文件仓库、原子存储、添加书源与书源管理页、测试、根 README、source-file-import 与 flutter-map 文档、版本索引 | 代码、测试与文档已完成并本地提交；全量检查与真实 36 MB 附件端到端测试通过；PR/合并与真机验收待补 |
| 2027-01-01 | 用户授权合并与发布后回写需求状态及 Android 真机实测记录 | 原「待验收（…PR/合并与真机验收待实际结果）」→ 已发布（v1.0.21 / 1.0.21+22，PR #44 合并 `a0239cd`，2027-01-01）；补录 v1.0.21 正式版发布（target `ee24863`）与 Android 真机实测（预览 8589 ms、确认 1833 ms；新增 8597 / 已存在 41 / 冲突 745 / 无效 84） | 本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步需求状态、阶段成果与已知限制；未改代码与版本号；Windows 真机大书源导入实测未做 |
| 2027-01-01 | 对齐 Legado 全量导入（真实 36 MB / 9,467 条附件按旧口径为 add=8638 / conflict=745 / invalid=84，无法全部导入；Legado 以书源 URL 为主键、不做 URL 格式校验） | 判重身份改为「原始 URL（trim）+ 书源名称（trim）」，不再使用 `canonicalSourceUrl` 判重；新增内部字段 `rawBookSourceUrl`（存储键 `_rawBookSourceUrl`，`toInternalJson` 保留、导出 JSON 不带、旧数据 null）；同批同身份重复按同站变体新增（取消冲突状态，`conflictCount` 恒 0），已在库同身份按 `lastUpdateTime` 走 update/existing；`bookSourceUrl` 为空/格式非法、`bookSourceName` 为空改为 warning，其它字段类型/范围校验保持 error；`canonicalSourceUrl` 对非法 URL 回退 trim 原文（不抛异常），空/控制字符 canonical 的 `sourceKey` 改用摘要生成键 | 书源模型与内部存储、校验器、导入预览与确认、相关测试、本文档及关联文档 | 真实 36 MB / 9,467 条附件空库结果：add=9467 / conflict=0 / invalid=0，确认落盘 9,467，重新打开读回 9,467，再次导入 9,467 条全部 existing、不新增、revision 不变（预览 1962 ms、确认 1985 ms、重开 1434 ms、`getAll()` 0 ms）；旧口径 8638/745/84 结果保留为历史；全量检查计数与真机验收待按最新代码补记 |
