# 映想 · 阅读刷新按钮（图文 + 文字）

**v3 · 已确认（用户）· 已实现（终审中）**　[打开离线交互稿](./index.html)。实现已落地到 Flutter（图文与文字阅读统一顶栏刷新按钮），当前处于终审与全量回归阶段；本稿记录 v3 设计口径与实现落点，稿中的书名、章节、画面与状态均为示例。

用户反馈：图文阅读（以及视频阅读/播放，若存在）里的「下拉刷新」手势不合适，希望改成**单独一个刷新按钮、点按触发刷新**。v1 交付后，用户要求「刷新逻辑与交互参考竞品」，并已确认三项：**保留成功/失败 pill 提示**、**移除更多菜单里的「刷新」**、**保留顶栏独立刷新按钮与图标**。v2 按竞品调研结论（Legado / 阅读 3.0 等）修订刷新语义、状态机、失败表现与待确认项并获用户确认；v3 固化了用户新增/确认的四点结论（见下节），**文字阅读也改为顶栏刷新按钮**。

先点改动后顶栏的刷新图标看「加载 → 成功」，再点两侧「更多」看菜单里「刷新」项的去留，点「模拟下拉」对照改前改后，右上角切换视口、浅色/深色与五个状态；下方「文字阅读示例」同步展示同一按钮与状态。

## 本轮修订摘要（v3 定稿，已确认）

用户已确认 v2 稿并开始实现，v3 只固化结论、补齐文字阅读，不再有新的交互变更：

1. **刷新范围**：本期只做点按「刷新当前章」（只清当前章正文缓存 + 重载当前章、保持位置）。长按二级菜单（刷新当前 / 之后 / 全部章节）、独立「更新目录」入口、长按正文图片「刷新图片」均留作**后续项**，本期不做。
2. **失败表现**：按推荐执行——保留旧内容与阅读位置 + 失败 pill（可再点重试）；首次加载 / 切章失败仍用现有整页错误视图。
3. **文字阅读也改为顶栏刷新按钮**：图文、文字滚动、文字分页三种形态统一使用顶栏刷新按钮，**移除三处下拉刷新**（三种形态共用的 `RefreshIndicator` 与各自的 `AlwaysScrollableScrollPhysics`）；文字模式新增按钮位置与图文一致（标题右侧动作组、最后「更多」之前、来源日志左侧）。
4. **视频**：按未接入记录不变；日后接入沿用同一规范（独立刷新按钮、不用下拉刷新）。

## 本轮修订摘要（v1 → v2）

1. **刷新语义对齐 Legado**：点按 = 只清**当前章正文缓存** + 重新联网加载当前章，保持阅读位置（对应 Legado `resetPageOffset=false`）；**不重拉目录、不清其他章节/目录/详情缓存、不清图片缓存**。v1 沿用的 `_refresh()` / `_refreshChapter()` 会先 `clearBookCache()` 清整本书的内容缓存（目录、全部正文、详情快照），范围比 Legado 大，本稿改为新增「只清当前章正文」的清理能力（见「与现有代码的差异」）。
2. **目录更新与刷新分离**：正常刷新不再碰目录；目录重拉只在目录缺失或加载报错时作为**异常保底**保留（与 Legado 的「更新目录」独立菜单项方向一致）；是否新增独立「更新目录」入口 v2 时列为待确认，**v3 已定稿：本期不新增、列为后续项**。
3. **失败表现**：保留旧内容与阅读位置 + 失败 pill（可再点重试）；不再把正文区换成整页错误视图——首次加载 / 切章失败仍沿用现有错误视图。现有 `_loadChapter` 失败会走 `_handleChapterFailure` 换掉正文，实现时需要一条刷新专用的失败路径（见差异说明）。
4. **已确认项固化**：成功 pill「已刷新本章」、失败 pill、顶栏按钮与图标（`Icons.refresh_rounded`，标题与更多之间）保留；更多菜单里的「刷新」移除。
5. **可选增强（v2 时列为待确认；v3 已定稿为后续项，本期不做）**：长按刷新按钮弹二级菜单（刷新当前章 / 之后章节 / 全部章节）、长按正文图片「刷新图片」、独立「更新目录」菜单项。
6. **文字阅读与视频结论（v2 时）**：v2 曾建议文字阅读保留下拉；**v3 已改：文字阅读也改为顶栏刷新按钮并移除下拉**。视频结论不变：无页面可改，未来接入沿用独立按钮规范。

## 已确认项（用户已确认，v3 已定稿，本稿不再作为待确认）

| 项 | 结论 |
| --- | --- |
| 成功 / 失败反馈 | 保留轻量 pill 提示：成功「已刷新本章」，失败「刷新失败，已保留当前内容，可再点刷新重试」 |
| 更多菜单 | 移除菜单里的「刷新」项，不保留两处入口 |
| 顶栏按钮与图标 | 「返回 ｜ 标题（目录）｜ 刷新 ｜ 更多」，`Icons.refresh_rounded` 22 px，44×44 热区，纯图标 + 读屏名「刷新」 |
| 刷新范围 | 只做点按「刷新当前章」；长按二级菜单、独立「更新目录」入口、长按图片「刷新图片」均留作后续项 |
| 失败表现 | 保留旧内容与阅读位置 + 失败 pill（可再点重试）；首次加载 / 切章失败仍用现有整页错误视图 |
| 文字阅读 | 与图文一致：文字滚动与文字分页顶栏新增同款刷新按钮，移除文字侧的下拉刷新（三种形态都不再下拉刷新） |
| 视频 | 项目未接入、无页面可改；日后接入沿用独立按钮规范 |

## 推荐方案：顶栏独立图标按钮（与 Legado 一致）

Legado / 阅读 3.0（CCSSNE/legado `aa8819f`）阅读页操作栏里 `menu_refresh` 为 `showAsAction="always"` 的常驻顶栏图标按钮（图标 `ic_refresh_black_24dp`、文案「刷新」，与「换源」「离线缓存」并列）。映想的顶栏结构与它不同，但入口形态一致：「返回 ｜ 标题（目录）｜ **刷新** ｜ 更多」，刷新按钮放在标题与更多之间，读图文时一次点按即可，不再去「更多」里找。

| 项目 | 规格 |
| --- | --- |
| 位置 | 图文顶栏右侧动作组，位于「标题（目录入口）」与「更多」之间；**文字阅读顶栏**（`_buildTopBar`）同样放在书名右侧动作组、最后「更多」按钮之前（来源日志按钮左侧）。顺序固定，左右手模式不镜像（与顶栏既有按钮一致） |
| 图标 | `Icons.refresh_rounded`，22 px，线宽 1.8，颜色随顶栏文字 `--read-ink`；不加文字标签 |
| 文案与语义 | 读屏名与悬停提示为「刷新」；无可见文案，避免挤占标题；标题保底单行省略且保留完整 Tooltip |
| 热区 | 44×44（`kModuMinTapTarget`），按压 / 悬停区圆角 8，图标居中 |
| 点按 | 刷新当前章：只清当前章正文缓存 → 重新加载当前章 → 保持阅读位置（见「刷新语义」） |
| 长按 | **后续项，本期不做**：对齐 Legado 弹出二级菜单「刷新当前章节 / 刷新之后章节 / 刷新全部章节」（`book_read_refresh.xml`）；本期按钮无长按行为，仅读屏名 |
| 加载中 | 图标替换为 20 px 环形进度（描边 2，`--accent`，约 0.9 s 一圈）；按钮保持原位、重复点按无效（防重入）；读屏 `aria-busy` 并播报「正在刷新」；**旧内容与阅读位置保持可见** |
| 成功 | 按钮恢复刷新图标；底栏上方 pill 提示「已刷新本章」（`--ink` 底、`--surface` 字、圆角 24、内边距 8×16、13 px，约 2.4 s 后消失）；读屏播报「已刷新」 |
| 失败 | 按钮恢复可再点；**保留已加载的旧内容与阅读位置**，pill 提示「刷新失败，已保留当前内容，可再点刷新重试」（`--error-ink` 底，最多两行、约 3 s）；不把正文区换成整页错误视图。仅当页面本来就没有可显示内容（首次加载 / 切章失败）时沿用现有错误视图与「重试」入口 |
| 禁用 | 目录或章节加载中（`_tocLoading` / `_chapterLoading`）按钮透明 38%、不可点，读屏报告禁用；加载结束自动恢复 |
| 与沉浸 chrome | 点画面中央（横向 27%–73%）隐藏顶栏时，刷新按钮随顶栏一起隐藏；恢复显示回到原状态，不单独常驻 |
| 动效 | 加载环 0.9 s/圈；pill 出现 / 消失淡变约 180 ms；减少动效时环为静态弧线、pill 直切，状态由文字与播报承担 |

## 刷新语义：对齐 Legado / 阅读 3.0

Legado 源码证据（CCSSNE/legado `aa8819f`）：`ReadBookActivity.kt` 点按 `menu_refresh` → `curTextChapter=null` → `upContent()` → `ReadBookViewModel.refreshContentDur`：取当前章 → `BookHelp.delContent(book, chapter)` 只删本章正文缓存 → `ReadBook.loadContent(durChapterIndex, resetPageOffset=false)` 重新联网获取当前章；`resetPageOffset=false` 保持阅读位置、不回顶部；不重拉目录、不清全书缓存、不清图片缓存。长按 `menu_refresh` 弹出二级菜单（`book_read_refresh.xml`：刷新当前章节 / 刷新之后章节 / 刷新全部章节），其中「刷新之后章节」= 删除当前章到末章的章节缓存，「刷新全部章节」= `BookHelp.clearCache(book)`。图片缓存单独处理：长按正文图片 → PopupAction「刷新」→ `refreshImage(src)` 移除内存 LRU 并删缓存文件后再 `loadContent(false)`。「更新目录」是独立菜单项 `menu_update_toc`（溢出菜单，`loadChapterList` 重新拉目录），与刷新分离。Legado 刷新期间**无成功 Toast**（静默重载），出错用 `ReadBook.upMsg` 把错误文案显示在正文区；加载中由 `addLoading` 防重复进入。Legado 官方帮助：书架刷新是书架界面下拉；阅读页刷新是按钮/菜单（下拉属于书架/列表页，与阅读滚动/翻页手势冲突）。

映想本稿的映射：

| 环节 | Legado | 映想（本稿） |
| --- | --- | --- |
| 入口 | 阅读操作栏常驻顶栏图标「刷新」 | 图文 / 文字顶栏独立图标按钮「刷新」（已确认） |
| 点按范围 | 只删当前章正文缓存并重载当前章 | 新增 `clearChapterContent(bookId, index)`，只删当前章正文缓存，再 `_loadChapter(当前章)` 强制联网重取 |
| 阅读位置 | `resetPageOffset=false` 保持位置、不回顶部 | `_loadChapter(target, restoreOffset: null, restoreFraction: _restoreFractionForRefresh)`；图文用 `_imageFraction` 图片进度比例恢复（[reader_page.dart:709–710](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L709-L710)、[:621](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L621)），成功后 `_chapterRevision++`（[:608](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L608)）重建 `ReaderImageFlow`（`key: ValueKey(_chapterRevision)`，[:3322](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3322)）按原比例落位；底栏进度不归零 |
| 目录 | 不重拉；「更新目录」独立菜单项 | 正常刷新不调 `_refreshToc`；仅 `_tocError != null` 或目录为空时异常保底重拉目录；独立「更新目录」入口列后续 |
| 其他章节 / 详情 | 不清 | 不清：不动目录缓存、其他章正文缓存、索引、详情快照、内存目录副本 |
| 图片缓存 | 不动；长按图片单独刷新 | 不动 `ReaderImageCache` 磁盘 / 内存缓存；长按正文图片「刷新图片」列后续 |
| 防重入 | `addLoading` | 按钮加载态 + `_chapterLoading || _tocLoading` 期间禁用；重复点按无效 |
| 成功反馈 | 静默重载，无 Toast | **保留 pill「已刷新本章」**（用户已确认；与 Legado 的有意差异） |
| 失败反馈 | `upMsg` 在正文区显示错误文案（异常另 toast） | **保留旧内容与位置 + 失败 pill**（可再点重试）；首次加载 / 切章失败仍用现有整页错误视图 |
| 刷新范围 | 当前章 / 之后章节 / 全部章节（长按二级菜单） | 本期只做「当前章」点按（图文与文字相同）；长按二级菜单列后续 |

## 状态机

```
默认（可点） ──点按──▶ 刷新中（转圈、按钮防重入、旧内容与位置保持可见）
                              ├──成功──▶ 成功 pill「已刷新本章」→ 默认（位置不变）
                              └──失败──▶ 失败 pill「已保留当前内容，可再点重试」→ 默认（旧内容与位置不变，可再点）

章节 / 目录加载中（_tocLoading / _chapterLoading）：禁用（38%）；加载结束回默认
文字滚动 / 分页：同一状态机；只清当前章正文缓存后按 _scrollFraction 恢复位置（分页按字符偏移锚点恢复），不再经下拉触发
目录缺失 / 目录报错（异常保底）：点按 → 重拉目录并重载当前章（_refreshToc 路径）→ 成功 / 失败 pill
章节报错（正文区显示错误视图）：点按等同「重试」→ 清当前 / 失败章正文缓存 → _retryChapter → 恢复正文
```

- **点按（正常态）**：`clearChapterContent(bookId, _chapterIndex)` → `_loadChapter(_chapterIndex, restoreOffset: null, restoreFraction: _restoreFractionForRefresh)`；期间不调 `_clearBookCache()`、不调 `_refreshToc()`。成功后 pill「已刷新本章」；失败保留 `_chapter` 与 `_imageFraction` 不动，只出失败 pill。
- **异常保底**：目录缺失 / `_tocError` 时沿用 `_refreshToc()`（[reader_page.dart:729–737](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L729-L737)，内部仍走 `_clearBookCache()` + `_loadInitial`）；章节报错时点按等同错误视图的「重试」（`_retryChapter`，[:681–689](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L681-L689)），只清失败章正文缓存后重试，不再清全书。这两条是异常路径，不是正常刷新行为。
- **长按（后续项，本期不做）**：长按刷新按钮弹出二级菜单「刷新当前章节 / 刷新之后章节 / 刷新全部章节」——分别对应只清当前章、清当前章到末章、清全书内容缓存（对应 Legado 的 `delContent` / 删除当前到末章 / `clearCache`），二级菜单项沿用更多菜单的 44 px 行高与 248 px 宽度。本期按钮无长按行为。

## 与现有代码的差异与风险（实现前必读）

1. **现有刷新范围比 Legado 大**：`_refresh()`（[reader_page.dart:1361–1372](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1361-L1372)）正常分支走 `_refreshChapter()`（[:713–726](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L713-L726)），后者先 `_clearBookCache()`（[:698–706](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L698-L706)）→ `clearBookCache(book.id)`（[reader_content_repository.dart:835–875](../../../../apps/reader/lib/features/reader/data/reader_content_repository.dart#L835-L875)）：推进整书缓存版本、取消在途与排队预取、删除**全部已缓存章节正文**与缓存索引、目录、旧 schema 残留、内存副本与详情快照。它不动图片缓存，但会清全书目录 / 正文 / 详情——比 Legado「只删当前章正文」大得多。**本稿要求改掉这一路径**，不能直接复用 `_refresh()` 作为按钮动作。
2. **仓库没有「只清单章正文」的 API**：`ReaderContentRepository` 目前只有 `clearBookCache(bookId)`（[:835](../../../../apps/reader/lib/features/reader/data/reader_content_repository.dart#L835)），没有按章清理的方法（正文缓存 key 为 `chapterKey(bookId, index)`，索引登记见 `_markCachedChapter` [:814–826](../../../../apps/reader/lib/features/reader/data/reader_content_repository.dart#L814-L826)）。对齐 Legado 需新增 `clearChapterContent(String bookId, int index)`：只删该章 `chapterKey`、从索引集合与 `_cacheIndexMemo` 移除该章、丢弃该章在途请求与 `_chapterMemo` 对应项，并推进缓存版本防止清理前发起的抓取把旧正文写回。推进整书版本会一并取消在途预取——可接受，`_loadChapter` 成功后会在 [:634](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L634) 重新触发 `prefetchAfter`。此为新能力，需补仓库层单测。
3. **现有失败路径会换掉正文**：`_loadChapter`（[:563–657](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L563-L657)）失败时走 `_handleChapterFailure`（[:659–679](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L659-L679)）设置 `_chapterError`，正文区在 [:3252–3261](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3252-L3261) 改渲染错误视图，旧内容被替换。本稿要求刷新失败保留旧内容 + 失败 pill，需加一条**刷新专用**的加载 / 失败路径（失败时不写 `_chapterError`、不改 `_chapter` 与位置，仅用 pill / SnackBar 报错）；首次加载、切章、跳章失败仍走现有错误视图。
4. **`_refresh()` 的「章节报错清缓存重试」分支**：[:1365–1368](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1365-L1368) 在 `_chapterError != null` 时 `_clearBookCache()` + `_retryChapter()`。修订后该分支只清失败章正文缓存（`clearChapterContent(bookId, _failedIndex ?? _chapterIndex)`）再 `_retryChapter()`；目录分支（[:1363–1364](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1363-L1364)）保留 `_refreshToc()` 作为异常保底。`_refreshChapter()` 本身原被下拉与「更多 → 刷新」共用；v3 起三种形态都不再有下拉，它只服务刷新按钮 / 异常保底，同步收窄为「只清当前章正文缓存 + 重载当前章」，文字侧（`_scrollFraction` 恢复位置）随之受益。
5. **加载中 chrome 强制显示**：`_chapterLoading` 为真时 `chromeVisible` 恒真（[:2016–2020](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2016-L2020)），刷新期间顶栏 / 底栏会保持显示——与从可见顶栏点按的路径一致，不新增问题；沉浸隐藏状态下按钮不可见，无法触发。
6. **pill 复用**：现有 `_showMessage`（[:1388–1411](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1388-L1411)）是 2 s 浮动 SnackBar，颜色取当前调色板；成功 / 失败 pill 可复用它，失败需 `--error-ink` 变体并延长到约 3 s。成功 pill 只在「确实重新拉取成功且仍在原章」时出现。

## 影响范围

| 阅读形态 | 是指什么 | 现状 | 本稿 |
| --- | --- | --- | --- |
| 图文阅读 `bookSourceType = 2` | `ImageReaderPage` 进入的图文流，顶栏「返回 ｜ 标题（目录）｜ 更多」，底栏两行 | 正文被 `RefreshIndicator` 包住，下拉即 `_refreshChapter`（先清全书内容缓存再重载当前章）；更多菜单有「刷新」 | **已确认（v3）**：取消下拉刷新；顶栏新增刷新按钮；菜单移除「刷新」；点按只清当前章正文缓存 + 重载当前章，保持位置，不清图片缓存；底栏两行、旋转/缩放/自动下一章等全部不变 |
| 文字阅读 `bookSourceType = 0` | 文字排版阅读页（滚动版与分页版） | 同一个全局 `RefreshIndicator` 包裹正文（三种形态共用）；下拉是文字正文现有的唯一刷新入口；文字顶栏 `_buildTopBar` 现有加入书架 / 换源 / 下载整本 / 夜间 / 书签 / 更多与来源日志，无刷新项 | **v3 已确认改按钮**：文字滚动与文字分页同图文一样使用顶栏独立刷新按钮（位置与图文一致：书名右侧动作组、最后「更多」之前、来源日志左侧），移除文字侧下拉刷新（共用 `RefreshIndicator` 与文字滚动 / 分页两处 `AlwaysScrollableScrollPhysics`）；其余翻页、滚动、排版、手势不变 |
| 视频 `bookSourceType = 4`（视频阅读/播放） | 无（项目内**不存在**独立视频阅读页或播放器；未引入 `video_player` / `chewie` / `media_kit`） | [source_dispatch.dart:31–32、179–197](../../../../apps/reader/lib/core/parser/source_dispatch.dart#L31-L32) 把视频标为未接入，`isPlayable` 恒为 false（[:142–143](../../../../apps/reader/lib/core/parser/source_dispatch.dart#L142-L143)）；入口提示「视频书源暂未接入」（[:167](../../../../apps/reader/lib/core/parser/source_dispatch.dart#L167)）或「视频内容暂未接入播放」（[:158](../../../../apps/reader/lib/core/parser/source_dispatch.dart#L158)） | **无页面可改**；不存在可取消的下拉刷新。日后接入视频阅读 / 播放器时须遵循同一刷新规范：**用独立刷新按钮、不用下拉刷新**（位置与状态另出设计稿，并写入本规范 §15） |
| 音频 `1` / 文件 `3` | 未接入（同一处 `source_dispatch.dart`） | 不可读不可播 | 不涉及 |

视频结论的依据：在 `apps/reader/lib` 搜索 `video`、`视频`、`VideoReaderPage`、`video_player`，未见播放页面或相关依赖；`source_dispatch.dart` 与 `media_content_kind.dart` 明确音频、文件、视频未接入，且「即使被识别也不声称可播放」。

## 与竞品对照

| 产品 | 阅读页刷新入口 | 刷新语义 | 目录更新 | 图片缓存 | 反馈 | 对映想的取舍 |
| --- | --- | --- | --- | --- | --- | --- |
| Legado / 阅读 3.0（CCSSNE/legado `aa8819f`） | 阅读操作栏常驻顶栏图标「刷新」（`menu_refresh`，`showAsAction="always"`，`ic_refresh_black_24dp`），与「换源」「离线缓存」并列；长按弹二级菜单 | 点按只删当前章正文缓存并重载当前章（`delContent` + `loadContent(resetPageOffset=false)`）；长按可选当前 / 之后 / 全部（之后 = 删当前到末章缓存；全部 = `clearCache`） | 独立菜单项 `menu_update_toc`（溢出菜单，`loadChapterList`） | 刷新不动；长按正文图片 →「刷新」→ `refreshImage(src)` 清 LRU + 缓存文件再 `loadContent(false)` | 静默重载无成功 Toast；错误用 `upMsg` 显示在正文区；`addLoading` 防重入 | **主要参照**：顶栏图标按钮、只清当前章、保持位置、不清图片、目录独立；成功 pill 为映想有意差异（用户已确认） |
| QieKan-3.0（第三方 Compose fork） | `RefreshActionButton`，`Icons.Default.Refresh` | 单击刷新之后章节；长按展开下拉菜单 | — | — | — | 佐证「图标按钮 + 长按二级菜单」的方向；其默认范围更大，映想取 Legado 的「当前章」 |
| 起点 | 只有书架 `refresh` 接口，阅读页无公开刷新入口 | — | — | — | — | 说明阅读页刷新并非必需常驻能力，映想按用户要求保留按钮 |
| 微信读书 / 番茄阅读 | 未找到公开资料 | — | — | — | — | 不作依据 |
| KOReader | 「刷新」为墨水屏重绘 | 与章节内容无关 | — | — | — | 不相关，排除 |
| **映想（本稿 v3）** | 图文与文字阅读顶栏独立图标按钮（已确认）；长按二级菜单列后续 | 点按只清当前章正文缓存 + 重载当前章，保持位置；不重拉目录、不清其他章 / 详情 / 图片缓存 | 正常刷新不碰；目录缺失 / 报错时异常保底；独立入口列后续 | 不动；长按图片刷新列后续 | 加载中转圈防重入；成功 / 失败 pill（已确认）；失败保留旧内容 | — |

主流总结：阅读页很少用下拉刷新（下拉属于书架 / 列表页，与阅读滚动、翻页手势冲突）；刷新 = 按范围清章节正文缓存（当前 / 之后 / 全部）；目录更新独立；不清图片缓存（图片单独长按刷新）；保持阅读位置；反馈以静默 / 错误提示为主——映想保留已确认的 pill，作为有意差异。

## 备选方案与推荐

| 方案 | 做法 | 评价 |
| --- | --- | --- |
| A · 顶栏独立图标按钮（**推荐，已确认，图文与文字通用**） | 「返回 ｜ 标题（目录）｜ 刷新 ｜ 更多」，点按刷新当前章 | 一个明确入口、一步可达；不遮挡图面；与「返回 / 更多」同一动作组、同一 44 px 口径；与 Legado 入口形态一致；加载态、禁用态有稳定位置 |
| B · 只保留更多菜单里的「刷新」 | 菜单已有「刷新」，不做新按钮 | 要两步点击，且要先知道菜单里有；用户明确要「单独一个按钮」；已确认移除菜单项 |
| C · 悬浮按钮（FAB） | 阅读区右下角悬浮刷新 | 遮住漫画 / 图文画面；层级混乱；与沉浸 chrome、底栏两行、自动下一章、旋转后的画面抢位置 |
| D · 底栏工具行加按钮 | 和旋转 / 缩放 / 适合窗口同一行 | 底栏是「对当前画面操作」的工具，刷新是章节数据层动作，信息架构不符；手机 360 宽底栏本就横向滚动 |
| E · 顶部下拉手势换成「点顶栏触发」等手势 | 轻点标题刷章 | 手势不可发现、与「标题即目录」冲突 |

推荐 A：与用户诉求「单独一个刷新按钮、点按触发」一致，入口与 Legado 一致，刷新语义按本稿对齐 Legado，改动面最小，同时保留既有底栏。

## 多端自适应、主题与无障碍（§14 清单）

- **受影响端**：Flutter 客户端 `apps/reader/`（`reader_page.dart` 的图文模式与文字滚动 / 分页模式、`image_reader_page.dart` 不变）；Web 原型 `prototype/` 不承载图文下拉刷新（[discovery.html:261–284](../prototype/discovery.html#L261-L284) 的图文流无刷新手势、`js/08-reader-image.js` 无 refresh 相关逻辑），本次不改；设计稿为本目录文件。
- **受影响断点**（§17.2 三档 + 紧凑横屏，不新增断点）：
  - 手机 `W < 600`：图文顶栏 `返回 ｜ 标题 ｜ 刷新 ｜ 更多` 共 4 项；标题 `clamp(13, 2.4vw, 18)` 衬线 600 单行省略，刷新按钮 44×44 不压缩。文字顶栏 `_buildTopBar` 动作更多（加入书架 / 换源 / 下载整本 / 夜间 / 书签 / 更多），按 `actionCount` 收缩触控区（下限 32，为书名保底 48），新增刷新后 `actionCount` + 1，来源日志 40 宽不动。窄手机 `<360` 标题仍保底不溢出。
  - 平板 `600–1199` / 桌面 `≥1200`：同一顺序，标题留白更宽；图文列宽封顶 720 逻辑像素（既有）；桌面 1080 预览中等比例放大，按钮热区仍 44。
  - 紧凑横屏 `W ≥ 600 && H ≤ 560`：顶栏高度沿用现有（不新增），刷新按钮仍在右侧动作组。
  - 跨断点 / 横竖屏切换：按钮位置、状态与正在进行的刷新不变。
- **受影响输入方式**：触控（点按 44×44；本期无长按行为，长按二级菜单列后续）；鼠标（悬停淡底、Tooltip「刷新」、点击）；键盘（Tab 可达、Enter / 空格触发、焦点环 2px `--accent` 偏移 2；Esc 先关菜单再退回更多按钮）；混合设备与读屏（语义 label「刷新」、加载中 `aria-busy` / 播报「正在刷新」、成功播报「已刷新本章」一次、失败播报错误文案一次）。图文与文字模式同一口径。
- **亮 / 暗主题**：沿用现有两套 token（`--paper/--surface/--soft/--ink/--text/--muted/--line/--accent/--green/--error-ink`，[visual-spec.md §3](../visual-spec.md)）。阅读器纸张仍是四套预设（白/柔沙/青瓷/夜读）；本稿的预览在浅色主题用「纸白」、深色主题用「夜读」，刷新按钮的图标 / 加载环 / pill 都跟随当前纸张的 `--read-ink`、`--read-muted` 与 `--accent`，深色不另造颜色。
- **动效与减少动态效果**：转圈 0.9 s/圈、pill 淡变约 180 ms；`prefers-reduced-motion: reduce`（Flutter `MediaQuery.disableAnimations`）时取消旋转与淡变，环为静态弧线，状态由文字与相关播报承担（§12.3）。
- **未验证**：本轮（v3）只修订设计稿；未跑真实 Flutter 构建 / 测试 / 读屏 / 真机手势，也没有生成预览截图。HTML 稿为静态自包含的离线审阅样稿（同 `comic-image-rotate` / `app-update-progress` 风格），示例画面用内联 SVG 绘制；内置脚本已用 `node --check` 校验语法。

## 与视觉规范的关系

- 属于 [visual-spec.md](../visual-spec.md) §14「UI 交互变更流程（强制）」的新设计稿；**已实现（终审中）**，实现只动 `apps/reader/`，`prototype/` 不改。
- 登记为 [visual-spec.md §15](../visual-spec.md) 的 **U-45**（本稿更新该行状态为「已实现（终审中）」）；按 §14 回写：§8「漫画阅读体验优化」顶栏 / 更多菜单条目、§8「纵向图文流」旧工具栏条款的注记、§12.1 动效、§13.2–§13.4 无障碍、§15 标已确认（后续项单列）、§17.2 矩阵备注，并同步 `flows.json` / `validate_flows.py` 中依赖「更多菜单刷新」或三种形态下拉刷新的 flow。
- 均取自现有 token，无新色值、新断点、新字体。

## U-45 结论：已确认与后续项（v3 定稿，无待确认项）

1. **刷新范围（已确认）**：本期只做点按「刷新当前章」（与 Legado 点按一致）。**后续项**：长按二级菜单「刷新当前章节 / 刷新之后章节 / 刷新全部章节」（对应 Legado `book_read_refresh.xml`、QieKan 长按下拉）；长按不触发点按刷新。
2. **「更新目录」（已确认 + 后续项）**：本期不新增独立入口，正常刷新不碰目录，目录缺失 / 报错时异常保底重拉；独立「更新目录」按 Legado 属溢出菜单（`menu_update_toc`）列为**后续项**，可放进「更多」菜单，不占顶栏。
3. **长按正文图片「刷新图片」（后续项）**：Legado 长按图片 →「刷新」清该图缓存再重载；映想现有 `ReaderImageFlow` 无此菜单，需新增图片长按菜单与单图缓存清理，工作量独立，本期不做。
4. **失败表现（已确认，按推荐）**：「保留旧内容与阅读位置 + 失败 pill（可再点重试）」，首次加载 / 切章失败仍用现有整页错误视图；为刷新加一条专用失败路径（不改 `_chapterError`、不换正文）。
5. **文字阅读（已确认，v3 新增）**：与图文统一，改为顶栏刷新按钮——文字滚动与文字分页都在顶栏新增同款按钮（位置与图文一致），移除文字侧下拉刷新；`_refresh()` / `_refreshChapter()` 收敛为只清当前章正文缓存 + 重载当前章，位置由 `_scrollFraction` 恢复。
6. **视频模式（已确认，记录不变）**：项目未接入、无页面可改。日后接入视频阅读 / 播放器，须遵循同一规范：**用独立刷新按钮、不用下拉刷新**；具体位置（顶栏 / 播放器控制条）与加载、失败、重连态另出设计稿并登记本规范 §15。

## 实现落点（已实现，终审中）

- **顶栏（图文）**：在 `_buildImageHeader`（[reader_page.dart:2319–2387](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2319-L2387)）的 `_buildImageMenu(palette)`（[:2381](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2381)）前插入刷新按钮（`_ChromeButton` 或同规格 `IconButton`，key 建议 `reader-image-refresh`，`Icons.refresh_rounded`，tooltip「刷新」）。加载态用按钮作用域的 `_refreshing` 标志（比 `_tocLoading || _chapterLoading` 更准确：只反映本按钮触发的刷新），并保证 `_chapterLoading || _tocLoading` 时同样禁用；重复点按无效。
- **顶栏（文字）**：在 `_buildTopBar`（[reader_page.dart:2184–2317](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2184-L2317)）的右侧动作组内、`onOpenDetails` 的「更多」按钮（[:2297–2304](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2297-L2304)）之前、`SourceLogButton` 左侧插入同款刷新按钮（`_ChromeButton`，key 建议 `reader-text-refresh`）；`actionCount`（[:2211–2216](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2211-L2216)）+ 1，沿用 `actionSize` 收缩（[:2217–2220](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2217-L2220)）与加载态 / 禁用态口径；文字顶栏不新增第二个菜单。
- **刷新动作（对齐 Legado，图文与文字共用）**：新增 `_refreshCurrentChapter()`：`if (_refreshing || _chapterLoading || _tocLoading) return;` → 取当前章 `index` → `await controller.content.clearChapterContent(book.id, index)`（新 API）→ 刷新专用加载：`_loadChapter(index, restoreOffset: null, restoreFraction: _restoreFractionForRefresh, keepContentOnError: true)`（或等价参数），成功 → `_refreshing = false` + 成功 pill「已刷新本章」；失败 → 保留旧 `_chapter` / `_imageFraction`（文字为 `_scrollFraction`），`_refreshing = false` + 失败 pill。全程不调 `_clearBookCache()`、`_refreshToc()`。文字滚动与分页同走此动作，位置由 `_restoreFractionForRefresh`（[:709–710](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L709-L710)）取 `_scrollFraction` 恢复。
- **仓库层**：在 [reader_content_repository.dart](../../../../apps/reader/lib/features/reader/data/reader_content_repository.dart) 的 `clearBookCache`（[:835–875](../../../../apps/reader/lib/features/reader/data/reader_content_repository.dart#L835-L875)）旁新增 `clearChapterContent(String bookId, int index)`：推进 `_cacheGeneration`、取消该章在途请求与排队预取、删除 `chapterKey(bookId, index)`、从 `cachedChapterIndexes` 集合与 `_cacheIndexMemo` 移除该章、`_chapterMemo.remove(chapterKey)`；不删 `tocKey`、`cacheIndexKey`、`_bookInfoMemo` 与其他章。补单测：只清目标章、其他章与目录 / 详情缓存保留、清理前发起的抓取不回写。
- **`_refresh()` 与 `_refreshChapter()` 收敛**：[:1361–1372](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1361-L1372) 正常分支改为 `_refreshCurrentChapter()`；`_chapterError != null` 分支（[:1365–1368](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1365-L1368)）改为只清失败章正文缓存后 `_retryChapter()`；`_tocError` / 目录空分支保留 `_refreshToc()` 作异常保底。`_refreshChapter()`（[:713–726](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L713-L726)）去掉 `_clearBookCache()` 调用，改走 `clearChapterContent`；v3 起两处都不再由下拉触发。
- **失败路径**：`_loadChapter`（[:563–657](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L563-L657)）增加刷新专用参数或独立方法：失败时不调用 `_handleChapterFailure`（[:659–679](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L659-L679)）、不写 `_chapterError`、不改 `_chapter` / `_chapterIndex` / `_imageFraction`，仅回调失败并弹失败 pill；现有首次加载 / 切章 / 跳章失败保持原样。若本期不做长按二级菜单，则不加长按回调；若做，长按弹 `PopupMenuButton` 同款菜单（当前 / 之后 / 全部），分别调 `clearChapterContent` / 删当前到末章 / `clearBookCache`。
- **反馈**：成功 pill 复用 `_showMessage`（[:1388–1411](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1388-L1411)，2 s 浮动 SnackBar，可调到约 2.4 s）；失败 pill 用 `--error-ink` 变体、约 3 s，可带「重试」动作（可选）。
- **取消三处下拉刷新**：① `_buildReaderColumn` 的共用 `RefreshIndicator`（[:2045–2051](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2045-L2051)）整体移除，直接 `_buildBodyArea`；② 图文分支外层的 `ScrollConfiguration` + `AlwaysScrollableScrollPhysics`（[:3315–3320](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3315-L3320)）去掉，恢复默认滚动物理；③ 文字分页（`reader-paged-scroll`，[:3514–3518](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3514-L3518)）与文字滚动（[:3649–3654](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3649-L3654)）两处 `AlwaysScrollableScrollPhysics` 一并改为默认物理（原注释「只为承接下拉刷新」同步删除）。`NotificationListener<ScrollNotification>` 的自动下一章监听（[:3307–3314](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3307-L3314)）与 `ReaderImageFlow` 本身（[image_reader_page.dart:661–680](../../../../apps/reader/lib/features/reader/presentation/image_reader_page.dart#L661-L680)）不动；文字翻页手势（横向拖动、点按左右区、点中间切 chrome）不动。
- **菜单**：移除 `_ImageMenu.refresh` 项（[:2487–2491](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2487-L2491)）、`_ImageMenu.refresh` 分支（[:2409–2410](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2409-L2410)）及枚举成员（[:3798–3808](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3798-L3808)）。同步更新依赖「更多 → 刷新」或图文下拉刷新的 widget 测试（`reader_page`、`image_reader_page` 相关测试）。
- **规范**：按 §14 回写实现锚点与 `visual-spec.md` 对应章节，并更新 `flows.json` / `validate_flows.py`。
- **后续项（本期不做，不在实现范围）**：长按刷新二级菜单（当前 / 之后 / 全部章节）、独立「更新目录」入口、长按正文图片「刷新图片」、视频阅读 / 播放接入时的刷新设计。
