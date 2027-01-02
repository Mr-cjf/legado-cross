# 映想 · 阅读下载与缓存（M3 设计稿）

**v2 · 已确认（用户）· 已实现（终审中）**　[打开离线交互稿](./index.html)。用户已确认 UI 稿「没有问题」后进入实现；实现已全部落地到 Flutter（U-46：下载面板、缓存管理页、设置「阅读下载与缓存」分区），当前处于终审与全量回归阶段。本稿只维护本目录（`index.html`、`README.md`）与 `visual-spec.md` §15 的 U-46 登记，未改业务代码、Web 原型，也未 commit。稿中书名、章节、图片、占用数字均为示例。状态口径为「已实现（终审中）」；原 6 项待确认均按推荐通过，见 §8。

**v2 修订点**（纳入主代理转达的 Legado / hectorqin-reader / 微信读书 / 起点竞品调研与三档建议）：
1. 设置分区定名 **「阅读下载与缓存」**（新增二级页 / 第七组），收敛为三组：**阅读预加载**（预加载章节数、预加载图片数、仅 WiFi 下预加载）、**下载**（整本下载包含图片、图片下载并发、仅 WiFi 下整本下载〔后续〕）、**缓存与存储**（固定保留图片上限、可淘汰图片缓存上限、缓存占用与清理面板）。
2. 「仅 WiFi 下预加载」为新字段、建议默认开；「仅 WiFi 下整本下载 / 移动网络二次确认」列后续；v1 的「同时下载书籍数、自动清理过期缓存、图片重试次数 / 超时、高级折叠区」按 YAGNI 移出本期（写入「后续做 / 不做 YAGNI」）。
3. 缓存面板改为三类占用：**固定保留 / 可淘汰 / 整本下载** + **一键清理可淘汰缓存（带确认）**；固定保留清理与按书清理列为后续（按书清理移到书籍详情页「清除缓存」）。
4. 竞品对照改为调研实证（`autoClearExpired` 只清搜索数据、`threadCount` 兼作图片下载并发、`mangaPreDownloadNum` 是页数且在漫画阅读器菜单、`imageRetainNum` 按章节区间保留、`bitmapCacheSize` 是内存位图缓存），据此修正取舍。

本稿覆盖 M3 三块内容：① 整本下载面板 `reader_download_sheet` 的图片进度、失败口径与下载范围；② 缓存占用与清理面板（落地 U-35 / U-36 的占用展示与清理入口）；③ 设置分区「阅读下载与缓存」。

---

## 1. 背景与问题（M2 审查 P1-1 等）

| 问题 | 现状证据 | 后果 |
| --- | --- | --- |
| 面板把 `errorCount` 当「失败章节」 | [reader_download_sheet.dart:158](../../../../apps/reader/lib/features/reader/presentation/reader_download_sheet.dart#L158) 显示 `失败章节：$errorCount`；[:230](../../../../apps/reader/lib/features/reader/presentation/reader_download_sheet.dart#L230) 显示 `下载完成（有失败章节）` | M2 起 `errorCount` 已累计图片失败（[reader_download_models.dart:84-99](../../../../apps/reader/lib/services/reader_download/reader_download_models.dart#L84-L99)），「失败章节」名不副实 |
| `errorCount` 只增不减，不能代表「当前失败」 | [reader_download_models.dart:84-89](../../../../apps/reader/lib/services/reader_download/reader_download_models.dart#L84-L89)：失败补齐后计数不清零，终态由 `status` 体现 | 即使已补齐为 `completed`，`errorCount` 仍可能 > 0；直接展示会误报 |
| 面板看不到图片进度 | v2 已有 `imagesTotal/imagesDone/imagesFailed`（[reader_download_models.dart:62-64、91-99](../../../../apps/reader/lib/services/reader_download/reader_download_models.dart#L62-L99)），面板未读取；`imagesUnpinned`（图片因固定保留配额满未固定）由并行任务补入 | 用户不知道图片下到哪、失败几张、为何没固定 |
| `completedWithErrors` 不区分原因 | 同一枚举同时覆盖「章节缺失 / 图片失败 / 图片未固定」（[reader_download_models.dart:23-26](../../../../apps/reader/lib/services/reader_download/reader_download_models.dart#L23-L26)） | 用户无法判断是网络问题还是配额满，也不知道该「重试」还是「清缓存 / 调配额」 |
| 没有下载范围切换 | `ReaderSettings.downloadIncludeImages` 已存在（默认 `true`，[reader_settings.dart:323-324](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L323-L324)），无 UI | 用户无法选择「仅正文」并记忆 |
| 缓存管理入口未接线 | `SettingsRouteConfig.cacheLabel/onOpenCache` 与 `SettingsSourcesSection` 行已具备（[settings_route.dart:93-103、154-163](../../../../apps/reader/lib/features/reader/presentation/settings_route.dart#L93-L103)、[settings_data_about_section.dart:233-243](../../../../apps/reader/lib/features/reader/presentation/settings_data_about_section.dart#L233-L243)），但两处调用点都未传（[reader_shell.dart:278-287](../../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L278-L287)、[shelf_page.dart:297-306](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L297-L306)） | 设置里看不到缓存入口；U-35 / U-36 未落地 |
| 设置项缺口 | `preloadImageCount`（默认 2，0–24）、`downloadImageConcurrency`（默认 4，1–8）、`downloadIncludeImages`、`imagePinnedMaxBytes`（默认 1 GiB，0–16 GiB）已在 `ReaderSettings`（[reader_settings.dart:245-263、317-327](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L245-L263)），设置页只有「预加载章数」一行（[settings_preferences_section.dart:223-233](../../../../apps/reader/lib/features/reader/presentation/settings_preferences_section.dart#L223-L233)） | 用户无法控制图片预取、固定保留配额、下载范围与并发 |

可淘汰图片缓存上限 512 MiB 写死在 `ReaderImageCache.defaultMaxBytes`（[reader_image_cache.dart:20](../../../../apps/reader/lib/features/reader/data/reader_image_cache.dart#L20)）；离线固定层默认 1 GiB（[reader_image_offline_store.dart:25](../../../../apps/reader/lib/features/reader/data/reader_image_offline_store.dart#L25)）且在 `main.dart:113` 构造时取一次设置值（改配额后当前不会热更新）。离线层只有 `downloadedBytes()/bookBytes(bookHash)/clearBook/clearAll`（[reader_image_offline_store.dart:119-164](../../../../apps/reader/lib/features/reader/data/reader_image_offline_store.dart#L119-L164)），没有按书枚举与图片张数接口；整本下载的章节正文占用也没有现成统计接口。

---

## 2. 推荐方案总览

1. **下载面板重写信息层级**：状态标签改为「当前阶段」；失败口径改为「当前未完成」——章节行、图片行、失败汇总行分开显示，`errorCount` 不再直接展示。`completedWithErrors` 一律显示「部分完成」，并在下方按原因列出「还有 N 章未缓存 / 图片失败 M 张 / 未固定 U 张（固定保留配额已满）」。面板内新增「下载范围：正文+图片 / 仅正文」分段并写入 `downloadIncludeImages` 记忆。暂停 / 继续 / 取消保持原样；单章重试列后续（Q6）。
2. **缓存占用与清理面板**（设置 › 书源与数据 › 缓存管理，或新分区「缓存占用与清理」同一页）：三类占用——可淘汰图片缓存（used / 上限，默认 512 MiB 可调）、固定保留图片（used / `imagePinnedMaxBytes` 配额）、整本下载（已缓存章节正文占用）；一键「清理可淘汰缓存」带二次确认。固定保留清理、按书离线图片清理列后续（按书清理移到书籍详情页「清除缓存」）。在 `reader_shell` 与 `shelf_page` 两处 `SettingsRouteConfig` 同时接入 `cacheLabel` 与 `onOpenCache`。
3. **新增二级页 / 第七组「阅读下载与缓存」**：位于「应用更新」与「书源与数据」之间，组内三组——阅读预加载 / 下载 / 缓存与存储，共 8 项本期 + 1 项后续占位。把现有「预加载章数」从「外观与阅读」迁入本组「预加载章节数」，与「预加载图片数」并排，消除重复入口。

---

## 3. 下载面板 `reader_download_sheet`

### 3.1 结构（自上而下）

| 区域 | 内容 | 规格 / 备注 |
| --- | --- | --- |
| 标题区 | 「整本下载」+ 书名（最多两行） | 沿用现状：底部弹层、上圆角 22、最大宽 720、`showDragHandle`、`useSafeArea`（[reader_download_sheet.dart:18-41](../../../../apps/reader/lib/features/reader/presentation/reader_download_sheet.dart#L18-L41)） |
| 状态行 | 左：状态标签；右：章节百分比 | 状态标签 14 / 600；百分比 13 / muted。仅「章节」进度决定百分比与进度条，图片进度单独成行（不混算） |
| 当前章提示 | 「正在缓存第 N 章」 | 仅 `running` 且 `currentIndex ≥ 0`；沿用现状 |
| 章节进度条 | 6px、圆角 3、`--accent` 填充、`--line` 底 | 沿用 U-44 规格；`aria-valuetext` 含「已缓存 x/y 章」；减少动效时直切 |
| 章节行 | 「章节：已缓存 48/120」+ 失败时「· 失败 2」 | 失败章节数取「当前未缓存」口径：`total - done`（见 §3.2） |
| 图片行 | 「图片：已离线 512/1,380」+ 失败时「· 失败 4」+ 未固定时「· 未固定 228」 | 仅「正文+图片」且任务扫描到图片（`imagesTotal > 0`）或已有图片计数时显示；「仅正文」时替换为说明行（见 §3.4） |
| 失败汇总行 | 「失败项 4：章节 0 · 图片 4」或「失败项 2：章节 2 · 图片 0」；未固定单独一行「未固定 228 张：固定保留图片配额已满」 | 只在有失败或未固定时出现；颜色 `--error-ink`；失败项 = 未缓存章节 + 图片失败；未固定不计入失败项 |
| 原因 / 提示行 | 部分完成原因、取消 / 失败后的「已缓存内容保留」、配额满提示等 | 见 §3.3 状态表 |
| 下载范围 | 分段：「正文+图片」/「仅正文」，带说明 | 写入 `ReaderSettings.downloadIncludeImages`，全局记忆；与设置分区「整本下载包含图片」共用同一字段 |
| 操作区 | 主按钮（开始 / 暂停 / 继续 / 补齐未完成项 / 重试）+ 取消；部分完成时次按钮「重试失败项」 | 按钮 ≥44 高；顺序与间距沿用现状 `Wrap(spacing:12, runSpacing:8)` |
| 失败明细（可选） | 折叠行「查看失败明细」→ 章节列表 / 图片计数摘要；单章「重试」按钮标「后续」 | 已确认本期不做单章重试（Q6）；原型中仅展示形态，单章重试列后续 |

### 3.2 数据口径（关键决策）

- **不再直接展示 `errorCount`**：它是累计值（只增不减，补齐后不清零，[reader_download_models.dart:84-89](../../../../apps/reader/lib/services/reader_download/reader_download_models.dart#L84-L89)），只保留作诊断 / 持久化字段。
- **当前未缓存章节** = `max(0, total - done)`。面板文案「已缓存 done/total 章」；`done < total` 且任务进入终态时显示「还有 N 章未缓存」。
- **图片失败** = `imagesFailed`（每轮重扫重新统计，[reader_download_models.dart:97-99](../../../../apps/reader/lib/services/reader_download/reader_download_models.dart#L97-L99)）。
- **图片未固定** = `imagesUnpinned`（并行任务即将加入 v2 模型）：图片已下载成功但因固定保留层配额满未能固定，只降级进可淘汰层。**不计入失败项**，单独一行并给出「调整配额 / 清理缓存」方向。
- **图片已离线** = `imagesDone`（固定保留命中或本次固定成功）；`imagesTotal = imagesDone + imagesFailed + imagesUnpinned`（以模型实际语义为准，原型按此示例）。
- **失败项** = 当前未缓存章节 + `imagesFailed`（仅「正文+图片」时含图片）。`errorCount` 与「失败项」可能不相等，这是有意的。
- 任务级失败（如目录加载失败）不计入失败项，由 `status = failed` + 原因行表达（[reader_download_models.dart:84-85](../../../../apps/reader/lib/services/reader_download/reader_download_models.dart#L84-L85)）。

### 3.3 状态与文案

| `status` | 状态标签 | 副文案 / 原因行 | 章节行 | 图片行 | 失败汇总 | 操作按钮 |
| --- | --- | --- | --- | --- | --- | --- |
| `idle` | 未开始 | 「按当前下载范围保存到本机，可离线阅读」 | 「章节：开始后读取目录」 | 隐藏（尚未扫描） | 隐藏 | 开始（主）· 取消禁用；范围可切换 |
| `running` | 下载中 | 「正在缓存第 N 章」 | 已缓存 48/120 章 | 图片：已离线 512/1,380 · 失败 4 | 失败项 4：章节 0 · 图片 4 | 暂停（主）· 取消；范围禁用并提示「当前任务进行中，切换将在下次开始生效」 |
| `paused` | 已暂停 | 「已暂停，已缓存内容保留」 | 已缓存 48/120 章 | 同上 | 同上 | 继续（主）· 取消；范围禁用（同 running） |
| `completed` | 下载完成 | 「正文与图片均可离线阅读」（仅正文：「正文已可离线阅读」） | 已缓存 120/120 章 | 图片：已离线 1,380/1,380 | 隐藏 | 重新下载（次）· 取消禁用；范围可切换 |
| `completedWithErrors` | **部分完成** | 原因 1：「还有 2 章未缓存」；原因 2：「图片失败 4 张」；原因 3：「未固定 228 张图片（固定保留配额已满）」；可多条同时出现 | 已缓存 118/120 章 · 失败 2 | 图片：已离线 1,152/1,380 · 未固定 228（或 · 失败 4） | 失败项 2：章节 2 · 图片 0；未固定另起一行 | 补齐未完成项（主）· 重试失败项（次）· 取消禁用；范围可切换 |
| `cancelled` | 已取消 | 「已缓存内容保留，可继续下载」 | 已缓存 46/120 章 | 图片：已离线 480/1,380 | 有则显示 | 继续下载（主）· 取消禁用；范围可切换 |
| `failed` | 下载失败 | 任务级原因，如「目录加载失败，请检查网络或书源后重试」；「已缓存内容保留」 | 已缓存 12/120 章 | 按实际显示或隐藏 | 有则显示 | 重试（主）· 取消（次）；范围可切换 |

补充文案：
- 配额满提示（未固定 > 0）：「未固定 228 张：固定保留图片配额已满。可清理缓存或在「阅读下载与缓存」调高上限；已下载的图片仍可在线查看。」末尾「缓存管理」「调整上限」为文字按钮（可选，跳转入口）。
- 仅正文说明行：「仅正文：不下载图片，离线阅读时图片按需加载」。
- 范围切换提示（运行中 / 暂停）：「当前任务进行中，切换将在下次开始生效」——实现上直接禁用分段，仅显示说明。
- 失败明细摘要：「失败明细：4 张图片（第 12、27、31、44 章）」；章节失败时逐章列出「第 37 章 · 抓取超时」+「重试」按钮（列后续，见 §8 Q6）。
- 读屏：状态变化通过 live region 播报「下载完成」「部分完成：图片失败 4 张」等；进度条 `aria-valuetext` 包含章节与图片。

### 3.4 下载范围切换规则

- 分段控件两项：「正文+图片」（`downloadIncludeImages = true`，默认）与「仅正文」（`false`）。切换即写入设置并持久化（`ReaderSettings.downloadIncludeImages`，已有字段），设置分区「整本下载包含图片」同步显示同一值。
- `idle / completed / completedWithErrors / cancelled / failed` 可切换；`running / paused` 禁用（避免同一任务范围不一致），下方显示「当前任务进行中，下次开始生效」。
- 切到「仅正文」后：图片行替换为说明行，失败汇总只含章节；`completed` 副文案改为「正文已可离线阅读」。切回「正文+图片」后，已缓存正文的章节下次开始只补图片、不重抓正文（复用现有迁移 / 续传语义）。
- 仅正文**不影响**阅读时的图片缓存（可淘汰层）与预加载（`preloadImageCount` 独立控制）。

### 3.5 暂停 / 继续 / 取消 / 补齐

- 沿用现有按钮语义：暂停在运行中可用；继续在暂停 / 失败时可用；取消在运行 / 暂停 / 失败时可用（[reader_download_sheet.dart:69-81](../../../../apps/reader/lib/features/reader/presentation/reader_download_sheet.dart#L69-L81)）。
- 「补齐未完成项」（`completedWithErrors` 主按钮）等价于重新 `start`：按目录重扫，已缓存章节与已固定图片跳过，只补缺失章节与未成功图片；若配额仍满且未调整，未固定项仍会出现。
- 「重试失败项」（次按钮）等价于 `resume` / `start` 中只补失败项的实现路径；已确认单列（§8 Q6）。取消后再次开始同样只补缺失。
- 竞品对照：hectorqin/reader 离线缓存支持暂停 / 继续 / 取消且已下载保留；Legado 下载无独立面板。本稿沿用现有暂停 / 继续 / 取消并保留已缓存内容。

---

## 4. 缓存占用与清理面板（落地 U-35 / U-36）

### 4.1 入口接线

- 设置页行已存在：`SettingsSourcesSection` 在 `cacheLabel != null || onOpenCache != null` 时渲染「缓存管理」行（图标 `inventory_2_outlined`，副标题「按分类查看占用，清理需确认」，状态 `cacheLabel ?? '查看'`，[settings_data_about_section.dart:233-243](../../../../apps/reader/lib/features/reader/presentation/settings_data_about_section.dart#L233-L243)）。
- 需要同时给两处 `SettingsRouteConfig` 传 `cacheLabel` 与 `onOpenCache`：[reader_shell.dart:278-287](../../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L278-L287)（阅读壳层设置入口）与 [shelf_page.dart:297-306](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L297-L306)（书架设置入口）。`onOpenCache` 推入新的缓存占用与清理页；`cacheLabel` 显示总占用（如 `824 MB`；读取中 `—`，失败 `读取失败`），由同一数据源计算，打开页面后回写最新值。
- 新分区「阅读下载与缓存」的「缓存与存储」组也有同名行（同一页面，两个入口）。建议「书源与数据」行副标题改为「固定保留 / 可淘汰 / 整本下载占用」。

### 4.2 页面结构

| 区域 | 内容 | 规格 / 文案 |
| --- | --- | --- |
| 顶栏 | 返回 + 标题「缓存管理」 | 移动端全屏路由；桌面 / 平板沿用设置三档外壳（compact 全屏、medium 居中对话框、expanded 420 侧滑），与 settings-module 一致 |
| 占用总览卡 | 大数字：缓存总占用（固定保留 + 可淘汰 + 整本下载）；下方三段占比条 | 例：`824.4 MiB`；占比条：可淘汰 `--accent`、固定保留 `--green`、整本下载 `--muted`；图例 |
| 分类占用 | ① 可淘汰图片缓存：`86.4 MiB / 512 MiB`，说明「阅读时自动缓存，超限按最久未使用淘汰」；② 固定保留图片：`412 MiB / 1 GiB`，说明「整本下载固定的离线图片，不自动淘汰」；③ 整本下载：`326 MiB`，说明「整本下载缓存的章节正文；清理请到对应书籍详情页（后续）」 | 上限取自设置 `imageCacheMaxBytes`（新增，默认 512 MiB）与 `imagePinnedMaxBytes`（现有，默认 1 GiB）；本页只读展示 + 文字链「调整上限」跳设置分区 |
| 清理操作 | **「清理可淘汰缓存」**（主按钮，带二次确认）；固定保留清理、按书清理标注「后续」 | 无占用时禁用；清理中按钮禁用并显示「正在清理…」 |
| 离线图片 · 按书（后续） | 标题带「后续」徽标；列表：书名 + 「312 张 · 186 MiB」+「清理」按钮（禁用 + 后续说明） | 本期不落地；按书清理后续放到书籍详情页「清除缓存」。原型保留形态供确认 |
| 页脚说明 | 「清理只影响可淘汰的图片缓存，不删除固定保留的离线图片、已缓存的章节正文、书架与阅读进度。」 | 12px muted |

### 4.3 清理与二次确认文案

| 动作 | 确认标题 | 确认正文 | 确认按钮 | 成功反馈 |
| --- | --- | --- | --- | --- |
| 清理可淘汰缓存（本期） | 清理可淘汰图片缓存？ | 将释放约 86.4 MiB。固定保留的离线图片与已缓存章节正文不受影响；再次阅读时这些图片需要重新下载。 | 清理 | 「已清理可淘汰缓存，释放 86.4 MiB」 |
| 清理固定保留（后续） | 清空固定保留图片？ | 将删除 4 本书的 667 张离线图片，释放约 412 MiB。已缓存的章节正文、书架与阅读进度不受影响；离线阅读这些图片时需要重新下载。 | 清空（危险色） | 「已清空固定保留图片，释放 412 MiB」 |
| 按书清理（后续，详情页） | 清除《长安的荔枝》的缓存？ | 将删除 312 张离线图片与已缓存章节正文，释放约 186 MiB。书架与阅读进度不受影响。 | 清除 | 「已清除《长安的荔枝》的缓存」 |

- 确认对话框：标题 18 / 700，正文 13 / 1.55，按钮右对齐「取消」「清理 / 清空」；默认焦点在「取消」；Esc 关闭并归还焦点到触发按钮；危险确认按钮 `--error-ink` 底 + `--on-fill` 字。
- 清理进行中：触发按钮禁用并显示「正在清理…」；完成后总览、分类、列表与设置页行整体刷新。部分失败（如文件被占用）：「清理未完成：已清理 3 项，1 项失败」+「重试」；全部失败：「清理失败，请稍后重试」+「重试」。

### 4.4 空态 / 加载 / 错误

| 状态 | 展示 |
| --- | --- |
| 加载中 | 总览卡与列表显示骨架占位（3 行），读屏「正在读取缓存占用」 |
| 全部为空（三类均为 0） | 总览 `0 B`；分类行 `0 B / 512 MiB`、`0 B / 1 GiB`、`0 B`；清理按钮禁用；列表空态：「暂无离线图片」+ 说明「在阅读页或书籍详情选择「下载整本」并包含图片后，离线图片会显示在这里。」 |
| 仅可淘汰为空、其余有数据 | 可淘汰行 `0 B`、按钮禁用；其余分类与列表正常 |
| 仅离线为空、可淘汰有数据 | 列表空态：「暂无离线图片」+「当前只有可淘汰的阅读图片缓存；整本下载会在这里生成按书的离线图片。」 |
| 读取失败 | 总览卡显示「缓存占用读取失败」+「重试」；保留返回；设置页行状态显示「读取失败」 |
| 清理后 | 对应数字归零、设置页行状态同步更新；顶部轻量提示（pill / SnackBar）约 2.4 s |
| 固定保留配额为 0（`imagePinnedMaxBytes = 0`） | 固定保留行显示 `0 B / 0 B`，说明「固定保留图片上限为 0，不会保存离线图片」；整本下载的图片显示为「未固定」 |

### 4.5 数据来源与缺口

- 可淘汰层：`ReaderImageCache.totalBytes()`（[reader_image_cache.dart:103](../../../../apps/reader/lib/features/reader/data/reader_image_cache.dart#L103)）、`clear()`（[:91](../../../../apps/reader/lib/features/reader/data/reader_image_cache.dart#L91)）、`maxBytes`（[:31](../../../../apps/reader/lib/features/reader/data/reader_image_cache.dart#L31)）。
- 固定保留层：`ReaderImageOfflineStore.downloadedBytes()`、`bookBytes(bookHash)`、`clearBook(bookHash)`、`clearAll()`（[reader_image_offline_store.dart:119-164](../../../../apps/reader/lib/features/reader/data/reader_image_offline_store.dart#L119-L164)）。
- **需新增后端能力**：① 整本下载占用统计（已缓存章节正文的字节数，来自内容缓存；当前仓库只有 `cachedChapterCount`，[reader_content_repository.dart:820-823](../../../../apps/reader/lib/features/reader/data/reader_content_repository.dart#L820-L823)，无字节统计）；② 按书枚举（`bookHash` → 图片张数、占用）与书名映射——**后续**，按书清理放到详情页；③ 清理可淘汰缓存后失效内存 LRU（通知 `ReaderImageService`），避免清理后仍命中内存缓存；④ 固定保留层在 `main.dart:113` 以构造时 `imagePinnedMaxBytes` 创建（[main.dart:109-113](../../../../apps/reader/lib/main.dart#L109-L113)），配额可调后需让存储读取最新值（可变 `maxBytes` 或重建实例），否则要重启生效。
- 缓存清理只清可淘汰层（`ReaderImageCache.clear()`）；固定保留层本期不提供清理入口（Q5）。

---

## 5. 设置分区「阅读下载与缓存」（新增二级页 / 第七组）

### 5.1 信息架构

- 设置目录新增一组 **阅读下载与缓存**（`SettingsGroupId.readDownloadCache`），位于「应用更新」与「书源与数据」之间；目录副标题：「预加载 · 下载范围 · 图片缓存与清理」。三档外壳、行高 82 / 80、图标圆底、行内状态色沿用 settings-module（[settings-module/README.md](./settings-module/README.md)）。
- 组内三组，顺序：**阅读预加载** → **下载** → **缓存与存储**。每行：线性图标 + 标题 + 一行说明 + 右侧控件 / 状态；行下可有一行 12px muted 提示（联动生效值、边界说明、风险副文案）。
- 控件类型：开关（`role="switch"`）、分段（2 项）、`-/+` 步进（复用现有预加载行的 44×44 按钮，值居中，0 显示「关闭」）、选项（配额与上限档位）。不使用滑块（与 U-44 的步进口径一致）。
- 迁移（已确认，§8 Q1）：现有「外观与阅读 › 预加载章数」行（[settings_preferences_section.dart:223-233](../../../../apps/reader/lib/features/reader/presentation/settings_preferences_section.dart#L223-L233)）移入本组「预加载章节数」，原位置移除并保留 key 兼容测试；不保留旧位置，避免重复入口。

### 5.2 完整设置项表（三组 · 本期 8 项 + 1 项后续占位）

| # | 组 | 名称 | 说明（行内文案） | 类型 | 默认值 | 范围 / 选项 | 联动 | 是否需要新后端字段 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | 阅读预加载 | 预加载章节数 | 读完当前章后后台预取后续章节正文的数量；0 = 关闭 | `-/+` 步进 | 1 | 0–24 | 由「外观与阅读」迁入；为 0 时图片预取一并关闭；调低后图片预取生效值随之封顶 | 否，现有 `preloadChapterCount`（[reader_settings.dart:240-243](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L240-L243)）；需确认预取链路消费 |
| 2 | 阅读预加载 | 预加载图片数 | 预取后续章节图片的数量；0 = 关闭 | `-/+` 步进 | 2 | 0–24 | **联动封顶**：实际生效 `min(preloadImageCount, preloadChapterCount)`；章节预取为 0 时本行禁用并提示「章节预取已关闭，图片预取随之关闭」；行下显示「生效：N 章」 | 否，现有 `preloadImageCount`（[reader_settings.dart:245-251](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L245-L251)）；需接入图片预取链路 |
| 3 | 阅读预加载 | 仅 WiFi 下预加载 | 移动网络下不进行后台预加载，连接 WiFi 后继续；手动阅读不受影响 | 开关 | **开** | 开 / 关 | 开启后：移动网络下章节预取与图片预取暂停（保留已缓存内容），WiFi 恢复后继续；不影响整本下载（另有「仅 WiFi 下整本下载」后续项） | **是**：新增 `preloadWifiOnly`（bool，默认 true）+ 平台网络状态检测 |
| 4 | 下载 | 整本下载包含图片 | 整本下载时同时保存图片；关闭后仅下载正文，更快、更省空间 | 分段：正文+图片 / 仅正文 | 正文+图片 | 两项 | 与下载面板「下载范围」共用同一值并记忆；运行 / 暂停中面板不可切，下次任务生效；不影响阅读图片缓存与预加载 | 否，现有 `downloadIncludeImages`（[reader_settings.dart:323-324](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L323-L324)） |
| 5 | 下载 | 图片下载并发 | 整本下载时同时下载的图片数；过高可能被源站限流 | `-/+` 步进 | 4 | 1–8 | 仅影响整本下载图片阶段；副文案固定为「过高可能被源站限流」；默认 4 即可 | 否，现有 `downloadImageConcurrency`（[reader_settings.dart:253-256](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L253-L256)）；需确认下载器消费 |
| 6 | 下载 | 仅 WiFi 下整本下载 | 移动网络下不下载整本，连接 WiFi 后继续；移动网络开始前二次确认 | 开关（**后续**，本期置灰占位） | 关 | 开 / 关 | 本期不做，列后续；需网络监听与确认弹窗 | 需新增（后续）`downloadWifiOnly` |
| 7 | 缓存与存储 | 固定保留图片上限 | 整本下载固定的离线图片单独配额；0 = 不保存离线图片 | 选项 | 1 GiB | 0 / 256 MiB / 512 MiB / 1 GiB / 2 GiB / 4 GiB / 8 GiB / 16 GiB（0–16 GiB） | 调低不删除已有固定图片，仅阻止新增；调高后「补齐未完成项」可固定此前未固定的图片；与缓存面板「固定保留」上限一致；0 时整本下载图片记为「未固定」，不计失败项 | 否，现有 `imagePinnedMaxBytes`（[reader_settings.dart:258-263](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L258-L263)）；**需让存储热读取**（当前 `main.dart:113` 构造时固定） |
| 8 | 缓存与存储 | 可淘汰图片缓存上限 | 阅读时缓存的图片，超过上限按最久未使用自动淘汰 | 选项 | 512 MiB | 128 MiB / 256 MiB / 512 MiB / 1 GiB / 2 GiB | 与缓存面板「可淘汰」上限一致；调低后下一次写入时按 LRU 淘汰到新上限；不影响固定保留层 | **是**：新增 `imageCacheMaxBytes`（int，默认 536870912，128 MiB–2 GiB）；`ReaderImageCache.maxBytes` 可配（当前构造时固定 512 MiB，[reader_image_cache.dart:20、31](../../../../apps/reader/lib/features/reader/data/reader_image_cache.dart#L20)） |
| 9 | 缓存与存储 | 缓存占用与清理 | 查看固定保留 / 可淘汰 / 整本下载占用，一键清理可淘汰缓存 | 行 → 缓存管理页 | — | — | 右侧状态显示总占用（如 `824 MB`）；读取失败显示「读取失败」；与「书源与数据」组同名入口指向同一页；清理可淘汰缓存带二次确认 | 现有入口 `cacheLabel` / `onOpenCache`（[settings_route.dart:93-103](../../../../apps/reader/lib/features/reader/presentation/settings_route.dart#L93-L103)）**需接 reader_shell 与 shelf_page 两处**；**需新增**整本下载占用统计接口与清理接入 |

### 5.3 后续做 / 不做 YAGNI

**后续做（本期不做，原型中仅以「后续」占位或说明出现）**：
- 按书清理（移到书籍详情页「清除缓存」）；固定保留层清理入口；
- 仅 WiFi 下整本下载 / 移动网络开始前二次确认；
- 自动清理过期或超量缓存（本期只按上限 LRU 淘汰 + 手动清理）；
- 缓存目录可选；
- 漫画模式预加载页数（Legado 的 `mangaPreDownloadNum` 是页数且在漫画阅读器菜单里调，本期「预加载图片数」按章节数口径）；
- 自动缓存新章节。

**不做 YAGNI（明确不纳入本稿与设置页）**：
- 全局 `threadCount`（Legado 同时用作图片下载并发；本稿只暴露图片下载并发 1–8）；
- 内存位图缓存 `bitmapCacheSize`（Flutter `ImageCache` 默认，不暴露）；
- `imageRetainNum` 式按章节保留图片（改用固定保留上限 + 可淘汰上限的容量口径）；
- `autoClearExpired`（Legado 只清过期搜索数据，不是缓存清理，不映射）；
- `loadCoverOnlyWifi`（只影响网络封面）、`previewImageByClick`、`parallelExportBook`（与下载 / 缓存无关）；
- 预下载上限抬到 9999（沿用 0–24）。

### 5.4 联动规则

1. `preloadImageCount` 实际生效 = `min(preloadImageCount, preloadChapterCount)`；`preloadChapterCount == 0` 时图片预取关闭（本行禁用 + 提示）。用户把图片预取调到 8、章节预取调到 2 时：图片行仍显示设定值 8，但提示「生效：2 章（受章节预取章数限制）」；不自动改写用户设定值。
2. `preloadWifiOnly = true`（已确认，§8 Q2）：移动网络下不进行后台章节 / 图片预取；已缓存内容保留；WiFi 恢复后继续；手动阅读不受影响。需平台网络状态检测。
3. `imagePinnedMaxBytes = 0`：固定保留层配额为 0；整本下载的图片全部记为「未固定」，`completedWithErrors` 显示「未固定 N 张（固定保留配额已满）」，不显示为「失败」；缓存面板固定保留行显示 `0 B / 0 B`。
4. `downloadIncludeImages = false`：整本下载仅正文；下载面板隐藏图片行并显示仅正文说明；预加载与阅读图片缓存不受影响。
5. `imageCacheMaxBytes`：容量维度，只作用于可淘汰层；调低后下一次写入按 LRU 淘汰到新上限，不立即删除；可在缓存面板手动「清理可淘汰缓存」。
6. 调低 `imagePinnedMaxBytes`：不立即删除已有固定图片（离线固定层明确不淘汰已有图片，[reader_image_offline_store.dart:19-21](../../../../apps/reader/lib/features/reader/data/reader_image_offline_store.dart#L19-L21)）；提示「已有离线图片不会被立即删除」。

### 5.5 竞品对照（主代理转达的调研结论，Legado 基线 CCSSNE/legado `aa8819f`，除另注外均在 设置→其它设置）

| 竞品项 | 调研结论 | 本稿对应 / 取舍 |
| --- | --- | --- |
| `preDownloadNum` | 默认 10，0–9999；阅读时预下载当前章之后 N 章正文；<2 时只刷新目录 | 预加载章节数 0–24 默认 1（沿用现有上限 24，不抬到 9999） |
| `mangaPreDownloadNum` | 默认 10，0–9999；是「页数」不是章节数，在漫画阅读器菜单里调 | **后续做**：漫画模式预加载页数；本期预加载图片数按章节数口径 |
| `imageRetainNum` | 默认 0，0–999；0 = 不清；>0 时启动清理保留 [当前章-N, 当前章+preDownloadNum] 区间章节的图片 | **不做 YAGNI**：按章节区间保留；改用固定保留上限 + 可淘汰上限（容量口径） |
| `bitmapCacheSize` | 默认 50MB，1–1024；内存位图 LruCache | **不做 YAGNI**；本稿可淘汰上限是磁盘图片缓存，不是内存位图缓存 |
| `threadCount` | 默认 16，1–999；同时被用作图片下载并发（`saveImages`） | 不做全局线程数；单独暴露「图片下载并发」1–8 默认 4，副文案「过高可能被源站限流」 |
| `autoClearExpired` | 默认 true；只清过期搜索数据，**不是**缓存清理 | **不做 YAGNI**，不映射为自动清理缓存；自动清理过期或超量缓存列后续 |
| `cleanCache` | 一键全量清 `book_cache` + `cacheDir`，无占用展示 | 缓存占用与清理面板：三类占用展示 + 一键清理可淘汰缓存（带确认），不做全量无差别清空 |
| `loadCoverOnlyWifi` | 默认 false，在封面设置；只影响网络封面 | **不做 YAGNI** |
| `previewImageByClick` / `parallelExportBook` | 与下载 / 缓存无关 | 不涉及 |
| 缓存目录 / 按书清理 | 缓存目录固定 `externalFiles/book_cache`；按书清理在书架管理 / 详情页 | 缓存目录可选列后续；按书清理列后续并移到详情页「清除缓存」 |
| hectorqin/reader | 离线缓存可暂停 / 继续 / 取消、已下载保留；配额默认 256MiB、可调整或按书清理、不自动淘汰；服务端 `cacheChapterContent` 默认 false | 下载面板暂停 / 继续 / 取消 + 已缓存保留；固定保留上限可调；不自动淘汰固定保留；按书清理后续 |
| 微信读书 | 多选离线下载 / 单本离线阅读；非 WiFi 再次询问；无官方设置数值公开 | 仅 WiFi 整本下载 / 移动网络二次确认列后续 |
| 起点 | 详情页缓存选「最新章节 / 全本」+ 本地缓存入口 | 整本下载入口已有；本地缓存入口 = 缓存管理 |
| 番茄 | 无官方设置资料 | 不作依据 |

---

## 6. 影响范围（§14 强制清单）

- **受影响端**：Flutter 客户端 `apps/reader/`（下载面板、设置路由组装、书源与数据组、外观与阅读组迁移、新增「阅读下载与缓存」设置分组与缓存管理页、`ReaderSettings`、`ReaderImageCache` / `ReaderImageOfflineStore`、`ReaderDownloadManager`、预取链路、`main.dart` 依赖注入）。Web 原型 `docs/design/modu-ui-handoff/prototype/` 不承载整本下载与缓存管理，本次不改；设计稿为本目录。
- **受影响断点**（§17.2 三档，不新增断点）：手机 `<600` 下载面板占满宽、缓存管理页全屏路由、设置组为单组详情（内边距 20，`W<360` 16）；平板 `[600,1200)` 下载面板居中最大宽 720、设置页 medium 外壳；桌面 `≥1200` 侧栏 + 目录 / 详情（详情 ≤850），缓存管理页随设置外壳展开；紧凑横屏 `W≥600 && H≤560` 下载面板可滚动、设置行不压缩控件。
- **受影响输入方式**：触控（按钮 ≥44×44；分段 / 步进 / 开关可点；长按无）、鼠标（悬停淡底、Tooltip）、键盘（Tab 可达、Enter / 空格触发、分段用方向键、Esc 关闭确认框并归还焦点）、混合设备与读屏（状态 live region、进度条 `aria-valuetext`、开关 `role="switch"`、分段 `aria-pressed`、确认框焦点默认「取消」）。
- **亮 / 暗主题**：沿用现有两套 token（`--paper/--surface/--soft/--ink/--text/--muted/--line/--accent/--green/--error-ink/--green-soft/--accent-soft`），不新增色值；危险操作 `--error-ink`。
- **动效与减少动效**：进度条宽度过渡 180 ms；清理结果提示淡变 180 ms；确认框淡入 150 ms；`prefers-reduced-motion: reduce`（Flutter `MediaQuery.disableAnimations`）时全部直切，状态由文字与播报承担（§12.3）。
- **未验证**：实现已落地（终审中）；本次仅做文档回写，未运行 Flutter 构建 / 测试 / 真机 / 读屏；HTML 内置脚本仅用 `node --check` 校验语法。

---

## 7. 备选方案对比

| 决策点 | 方案 A（推荐） | 方案 B | 方案 C | 推荐理由 |
| --- | --- | --- | --- | --- |
| 失败口径 | 拆分「章节行 / 图片行 / 失败汇总行」，按当前未完成计数，`errorCount` 不展示 | 只把 `失败章节：N` 改成 `失败项：N（章节/图片）`，继续用 `errorCount` | 保留原样，只改 `completedWithErrors` 文案 | A 彻底消除累计值误报，用户一眼看清哪类失败；B 改动小但 `errorCount` 只增不减仍会误导；C 不解决 P1-1 |
| 部分完成文案 | 状态统一「部分完成」+ 原因行（章节缺失 / 图片失败 / 未固定配额满） | 保留「下载完成（有失败章节）」按错误类型追加括号 | 按枚举新增 `completedWithUnpinned` 等状态 | A 不改枚举、原因可组合；C 改模型与持久化兼容成本高 |
| 单章重试 | 本期「补齐未完成项 / 重试失败项」重扫补齐；单章重试列后续（Q6） | 本期即做失败明细 + 单章重试 | 不做任何重试按钮 | 单章重试需按章重试 API 与失败明细数据；B 范围扩大；A 与现有 `start/resume` 语义一致 |
| 设置分区 | 新增二级页 / 第七组「阅读下载与缓存」，三组 8 项，迁入「预加载章数」 | 并入「书源与数据」组 | 分散在「外观与阅读」+「书源与数据」 | 三档建议与用户反馈都要完整分区；A 一组看全；B 书源与数据过长；C 就是当前碎片状态 |
| 仅 WiFi | 「仅 WiFi 下预加载」本期做（默认开，需网络检测）；「仅 WiFi 下整本下载」后续 | 两项都本期做 | 两项都后续 | 预加载是后台行为、移动网络下最该省流量；整本下载是显式动作，移动网络二次确认后续 |
| 缓存上限口径 | 容量（固定保留配额 + 可淘汰上限档位） | 张数（`imageRetainNum`） | 可淘汰固定 512 MiB 不可调 | 容量更可预期；张数受图片大小影响大；固定不可调与三档建议不符 |
| 缓存清理范围 | 本期只「清理可淘汰缓存」带确认；固定保留清理、按书清理列后续（详情页清除缓存） | 本期加清空固定保留 + 按书清理 | 只做一键全量清空（Legado `cleanCache` 式） | A 风险最小、可预期；B 扩大后端与页面范围；C 无占用展示且误伤固定保留 |
| 可淘汰上限档位 | 128 / 256 / 512（默认）/ 1 GiB / 2 GiB | 再加 4 GiB | 自由输入 | 档位覆盖常见需求、实现简单；4 GiB 对移动设备过大；自由输入易误填 |

---

## 8. U-46 结论：已确认（用户）

用户已确认 UI 稿「没有问题」，6 项均按推荐通过，进入实现；原「待确认项」关闭，后续项不再阻塞本期。

| # | 结论 | 取值 |
| --- | --- | --- |
| Q1 | **已确认**：新增二级页 / 第七组「阅读下载与缓存」（位于「应用更新」与「书源与数据」之间），并把「预加载章数」从「外观与阅读」迁入（原位置移除，不重复入口） | 迁移后原位置不再重复；不保留旧位置 |
| Q2 | **已确认**：「仅 WiFi 下预加载」本期做且默认开（新字段 `preloadWifiOnly` + 网络状态检测）；「仅 WiFi 下整本下载 / 移动网络二次确认」列后续 | 仅 WiFi 预加载本期做、默认开；整本下载仅 WiFi 列后续 |
| Q3 | **已确认**：「图片下载并发」暴露在「下载」组（1–8，默认 4，步进控件，副文案「过高可能被源站限流」） | 暴露 |
| Q4 | **已确认**：「可淘汰图片缓存上限」可调（新字段 `imageCacheMaxBytes`，档位 128 MiB / 256 MiB / 512 MiB 默认 / 1 GiB / 2 GiB） | 本期做，选项档位 |
| Q5 | **已确认**：缓存面板本期显示固定保留 / 可淘汰 / 整本下载三类占用 + 一键清理可淘汰缓存（带确认）；固定保留清理与按书清理（移详情页「清除缓存」）列后续 | 是；整本下载占用需新增统计接口 |
| Q6 | **已确认**：下载面板失败口径按稿（`errorCount` 不再直接展示，失败项 = 未缓存章节 + 图片失败，未固定单独显示且不计入失败项）；本期不做单章重试，用「补齐未完成项 / 重试失败项」，单章重试列后续 | 是；单章重试后置 |

**后续项（已确认，不阻塞本期）**：固定保留层清理；按书清理（移到书籍详情页「清除缓存」）；仅 WiFi 下整本下载 / 移动网络二次确认；自动清理过期或超量缓存；缓存目录可选；漫画模式预加载页数；自动缓存新章节；单章重试与失败明细。不做项见 §5.3「不做 YAGNI」。

---

## 9. 实现落点（已实现，终审中）

- **实现状态（终审中）**：下载面板 [reader_download_sheet.dart](../../../../apps/reader/lib/features/reader/presentation/reader_download_sheet.dart)、缓存管理页 [reader_cache_management_page.dart](../../../../apps/reader/lib/features/reader/presentation/reader_cache_management_page.dart)（`ReaderCacheManagementPage`）、设置分区 [settings_download_cache_section.dart](../../../../apps/reader/lib/features/reader/presentation/settings_download_cache_section.dart)（`SettingsDownloadCacheSection`，`SettingsGroupId.readDownloadCache`）、`ReaderSettings` 的 `preloadWifiOnly` / `imageCacheMaxBytes` 等字段、`reader_shell.dart` / `shelf_page.dart` 两处缓存入口接线均已落地；固定保留清理、按书清理等仍为后续。
- **下载面板** [reader_download_sheet.dart](../../../../apps/reader/lib/features/reader/presentation/reader_download_sheet.dart)：读取 `imagesTotal/imagesDone/imagesFailed/imagesUnpinned`；状态标签 `_statusLabel` 改为上表文案（`completedWithErrors` →「部分完成」）；删除 `失败章节：$errorCount`（:158）与旧 `completedWithErrors` 文案（:230）；新增章节行 / 图片行 / 失败汇总行 / 原因行；新增范围分段（读 `manager` 或注入 `ReaderSettings` 与 `onDownloadIncludeImagesChanged` 回调，写回 `ReaderSettings.downloadIncludeImages`）；按钮按状态表重排（`补齐未完成项`、`重试失败项`）；`ValueKey` 沿用并新增（如 `reader-download-images`、`reader-download-scope`、`reader-download-reason`）。
- **下载模型 / 管理器**：`imagesUnpinned` 由并行任务加入 v2（`reader_download_models.dart`）；`errorCount` 保留累计语义，面板不直接展示；「补齐 / 重试失败项」复用 `start` / `resume`（[reader_download_sheet.dart:171-198](../../../../apps/reader/lib/features/reader/presentation/reader_download_sheet.dart#L171-L198)）。
- **设置路由**：[settings_route.dart](../../../../apps/reader/lib/features/reader/presentation/settings_route.dart) 的 `SettingsRouteConfig` 两处调用点 [reader_shell.dart:278-287](../../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L278-L287)、[shelf_page.dart:297-306](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L297-L306) 传 `cacheLabel` 与 `onOpenCache`（推入缓存管理页）；新增 `SettingsGroupId.readDownloadCache` 与分组内容 / 摘要；「书源与数据」行副标题可改为「固定保留 / 可淘汰 / 整本下载占用」。
- **缓存管理页（新文件，建议 `features/reader/presentation/cache_management_page.dart`）**：数据来自 `ReaderImageCache`（可淘汰）、`ReaderImageOfflineStore`（固定保留）与整本下载占用统计（新接口）；确认对话框、空态 / 加载 / 错误 / 部分失败；清理可淘汰缓存后刷新并回写设置页 `cacheLabel`。
- **后端缺口**：新增 `imageCacheMaxBytes`（int，默认 512 MiB，128 MiB–2 GiB）与 `preloadWifiOnly`（bool，默认 true）字段及消费路径；`ReaderImageCache.maxBytes` 可配并热更新（当前构造时固定，[reader_image_cache.dart:20、31](../../../../apps/reader/lib/features/reader/data/reader_image_cache.dart#L20)）；`ReaderImageOfflineStore.maxBytes` 读取最新 `imagePinnedMaxBytes`（当前 `main.dart:109-113` 构造时固定）；整本下载占用统计接口（章节正文缓存字节数）；清理可淘汰缓存接入内存 LRU 失效；`preloadImageCount` 与 `preloadChapterCount` 联动封顶（现有 `prefetchAfter` 消费处，[reader_controller.dart:285](../../../../apps/reader/lib/features/reader/data/reader_controller.dart#L285)）；仅 WiFi 预加载需网络状态检测；后续项 `downloadWifiOnly`、按书枚举等不在本期。
- **设置分区**：新增「阅读下载与缓存」分组（建议 `settings_download_cache_section.dart`）；「外观与阅读」移除预加载行（[settings_preferences_section.dart:223-233](../../../../apps/reader/lib/features/reader/presentation/settings_preferences_section.dart#L223-L233)）；行高、步进按钮、开关、分段、选项沿用现有组件与 token。
- **规范**：实现已完成，终审中按 §14 回写 `visual-spec.md` 对应章节（§8 / §12.1 / §13.3–§13.4 / §15 / §17.2）与实现锚点；本稿不触碰 U-45。

---

## 10. 与视觉规范的关系

- 属于 [visual-spec.md](../visual-spec.md) §14「UI 交互变更流程（强制）」的新设计稿，登记为 §15 的 **U-46**（本稿只追加该行）。
- 状态口径为「已实现（终审中）」：用户已确认「UI 稿没有问题」后实现已落地，等待终审与全量回归；6 项结论见 §8，后续项不阻塞本期。
- 均取自现有 token，无新色值、新断点、新字体；下载面板与设置外壳沿用既有规格（U-44、settings-module）。
