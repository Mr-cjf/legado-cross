# modu-ui-handoff：flow / transition / CASE 到 Flutter 测试覆盖清单

> 快照：2026-12-26（第七轮；只登记有定向通过或日志确证、且能按用例名与断言定位的行为；全量分析/测试/静态校验结果以 [README 验收记录](README.md#阶段成果) 为准，本文不重复数字；四条录屏人工走查未完成）。
> 输入：[flows.json](../../design/modu-ui-handoff/flows.json)（8 视图 / 11 flow / 68 transitions / 12 CASE）、[flutter-map.md](../../design/modu-ui-handoff/flutter-map.md) 的 Flutter 规则（原型专用行为以 Flutter 适配为准）、各测试源码的真实用例名与断言。
> 本轮已确证：`reader_shell_navigation_test` 7 条全过（原发现/开关与搜书试读 4 条，加上在架/试读/图文三组「阅读器→详情选章实际跳转、退出重开与同章重复指令」）；`reader_shell_switch_source_test` 2 条均过（滚动模式偏移 43；默认分页模式真实 UI 翻到非首页后换源、回书架重开仍同一章同一非首页）；`discover_page_test` 20 条（含双栏重复激活聚焦不重拉/不丢页码与滚动、图库选择器键盘、同源显式跳转、静态外部源、04 回放及「还没有可展示的发现书源」空态文案/读屏语义/管理按钮）与 `category_book_list_test` 7 条；更早 `discover_page_test` + `category_book_list_test` + `reader_tuku_flow_test` 三文件合跑 25 条是测试条数，不是 25 种组合（130 为组合总数，代表性筛选动作有测试）；`reader_shell_sources_flow_test` 7 条全过（第 7 条为真实 ReaderApp 01→同址 02 更新：默认勾选保留后手动取消保存，弹窗显示「成功导入 1 个书源。」「成功更新 1 个。」，仓库仅 1 份并按 02 配置（分组「旧书」、停用搜索、开启发现），管理与发现即时刷新、0 请求、空书架；03 精确提示「成功导入 3 个书源，另有 1 个未通过校验。」；保留勾选分支由测试宿主覆盖而非完整 ReaderApp）、`reader_shell_responsive_test` 7 条、`reader_controls_flow_test` 5 条、`reader_tuku_flow_test` 04 真实 ReaderApp 回放（非零滚动恢复误差 ≤0.5、退出后零 HttpClient / 规则 / 网络）、`offline_sample` 解析器组、`add_source_dialog_test` 复用 04 可搜可看分类但禁入架、`reader_persistence_test` 04 拒入架/拒切源与重启保护、各页面 widget 测试（发现/书单/搜书/详情/图文/书源管理/书架/响应式/控件）。
> 导入统计口径：成功统计仅在导入弹窗 `_ImportSummaryBox` 显示，测试断言的精确文案为「成功导入 1 个书源。」（01 新增）、「成功更新 1 个。」（02 同址更新）、「成功导入 3 个书源，另有 1 个未通过校验。」（03 混合批次）；无额外壳层 SnackBar 要求。
> 全量口径：全量分析/测试/静态校验已通过（早于第 7 条补测），详见 [README 验收记录](README.md#阶段成果)，本文不重复数字、不将静态校验等同业务测试。仍缺项仅为人工走查：`visual-spec.md` 四条录屏路线人工走查未完成（未标为通过），见 [§5.2](#52-人工走查与口径边界)。
> 新覆盖范围（2026-12-26，`fix/reader-same-url-sources`，开发中，待复验）：全量导入口径下判重/更新按「导入原文 URL（去空白）」与「名称（去空白）」都相同判定（原文 URL 保留在内部字段 `rawBookSourceUrl`，不再用 `canonicalSourceUrl` 判重）；同址异名、写法不同（大小写/片段/尾斜杠）或同批同身份重复都按同站变体新增并各自规划独立 `sourceKey`，不再有不可选的「冲突」；`bookSourceUrl` 为空/非 http(s)、`bookSourceName` 为空只给 warning 仍可导入；`canonicalSourceUrl` 对非法 URL 回退去空白原文，空/控制字符 canonical 的 `sourceKey` 用摘要生成键。旧口径（「规范 URL + 名称」判重、非法地址整批报错、缺名拒绝）为历史记录，保留在下方并标注；本文 03 混合批次「缺名项无效/未写入、另有 1 个未通过校验」的统计为旧口径快照，待测试同步后回填。新需求与验证目标见 [reader-same-url-sources](../reader-same-url-sources/README.md)，实际结果待复验后回填。

> 2027-01-01 更新（三份新稿落地）：[sidebar-overlay](../../design/modu-ui-handoff/sidebar-overlay/README.md)、[comic-image-rotate](../../design/modu-ui-handoff/comic-image-rotate/README.md)、[settings-module](../../design/modu-ui-handoff/settings-module/README.md) 三份设计稿已落地到 Web 原型与 Flutter（漫画旋转只在 Flutter 图片阅读模式，Web 原型不新增旋转工具），状态为「已落地 · 参数待确认」，未确认取值见 [视觉规范](../../design/modu-ui-handoff/visual-spec.md) §15 的 U-17～U-32。侧栏口径随之更新：手机（≤599）与平板（600–1199）的 72px / 80px 图标栏已由 **0 占位悬浮抽屉**取代（正文满宽；中间横滑为主入口，顶栏菜单与边缘把手为辅，抽屉内「收起」、反向滑动 / 选中项 / Esc 关闭，点遮罩不关闭），桌面 ≥1200 仍为 232px 常驻侧栏；本文下文凡出现「72px 图标栏」「80px 图标栏」均为落地前口径，已按 §3.11 的 t-viewport-* 行逐条改写。本轮新增定向测试：`sidebar_overlay_test.dart` 12 条、`settings_page_test.dart` 11 条、`settings_route_test.dart` 6 条、`settings_preferences_test.dart` 10 条、`settings_data_about_test.dart` 13 条、`image_reader_page_test.dart` 23 条、`image_rotation_controls_test.dart` 12 条、`image_rotation_state_test.dart` 31 条、`reader_controls_flow_test.dart` 5 条、`agent_integration_controller_test.dart` 64 条、`agent_integration_panel_test.dart` 与 `agent_integration_panel_runtime_test.dart` 等 43 条，另有 n1 37 条、n2 46 条回归。分档计数本轮不变（47 直接 / 0 部分 / 15 替代 / 6 无）：六条 `t-sidebar-*` 仍按「未取得本轮定向通过记录」计入「无」，不按新增用例条数追认。未验证项为真机触控与系统手势冲突、读屏、Agent 真实下载与安装、四条录屏人工走查（§5.2）。

## 0. 总览

| 归类 | 数量 | 判定口径 |
| --- | ---: | --- |
| 直接 | 47 | 该 transition 的核心行为已被真实用例断言覆盖（含经 Flutter 适配后的入口/文案） |
| 部分 | 0 | 页面层或单段有测试，跨页衔接、壳层联动或端到端链尚未通过/未验证（本轮无剩余部分项） |
| 替代 | 15 | 原型行为由 Flutter 适配替代，已有适配后的测试（见 [§5.1](#51-flutter-适配替代替代不算缺失)），不声称与原行为逐字等价 |
| 无 | 6 | 原型侧栏收展 / 左右手 / 悬浮二级导航 / 手势 / Escape 遮罩 / 跨断点保持（`t-sidebar-*`）：Flutter 侧已落地 0 占位悬浮抽屉（手机 / 平板 600–1199 同一形态、桌面 232px 常驻、取消底部标签栏、左右手镜像；`sidebar_navigation.dart` 的 `ModuSidebarFrame`，原 72px / 80px 图标栏已被取代），并已有 `sidebar_overlay_test.dart` 12 条与左右手断言（见 §3.11），但本轮未按 transition 取得定向通过记录，不计入覆盖 |
| 不适用 | 0 | — |
| 合计 | 68 | 11 flow 分表合计与 `flows.json` 一致 |

## 1. 测试文件索引与壳层现状

### 1.1 已核实的测试文件

路径均相对仓库根 `apps/reader/`。

| 文件 | 本轮用途 |
| --- | --- |
| [discover_page_test.dart](../../../apps/reader/test/features/reader/discover_page_test.dart) | 已通过（20 条）：目录/筛选/图库选择器键盘/单双栏/重复激活聚焦/重试空态/静态外部源/同源显式跳转/04 回放/未配置发现空态文案与读屏语义 |
| [category_book_list_test.dart](../../../apps/reader/test/features/reader/category_book_list_test.dart) | 已通过（7 条）：书单排名、筛选、追加、末页与封面回退 |
| [book_search_page_test.dart](../../../apps/reader/test/features/reader/book_search_page_test.dart) | 搜索表单/归并/范围/加载/错误/分页焦点；已通过 |
| [book_search_scope_test.dart](../../../apps/reader/test/features/reader/book_search_scope_test.dart) | 范围失效、单源/静态外部规则、空态恢复、分页键盘；已通过 |
| [book_detail_page_test.dart](../../../apps/reader/test/features/reader/book_detail_page_test.dart) | 详情头部/目录/试读/在架/换源/回放禁入架；已通过 |
| [image_reader_page_test.dart](../../../apps/reader/test/features/reader/image_reader_page_test.dart) | 图文流排版/工具栏/目录/试读退出/04 回放；已通过 |
| [book_sources_page_test.dart](../../../apps/reader/test/features/reader/book_sources_page_test.dart) | 书源管理双开关/筛选/菜单/批量/静态外部源；已通过 |
| [add_source_dialog_test.dart](../../../apps/reader/test/features/reader/add_source_dialog_test.dart) | 导入弹窗复用/预览/文件/在架生命周期/换源迟到/真实 04 复用与禁入架；已通过 |
| [source_import_preview_test.dart](../../../apps/reader/test/features/reader/source_import_preview_test.dart) | 导入预览/文件/校验/落盘与保留设置；已通过 |
| [source_import_service_test.dart](../../../apps/reader/test/features/reader/source_import_service_test.dart) | 导入计数、回调、失败与静态源短路；已通过 |
| [region_status_test.dart](../../../apps/reader/test/features/reader/region_status_test.dart) | 区域圆环/失败重试/减少动效/空态文案；已通过 |
| [modu_responsive_test.dart](../../../apps/reader/test/features/reader/modu_responsive_test.dart) | 320 窄屏大字、紧凑横屏、599/600、1.8 倍字号、壳层/详情/搜书触摸；已通过 |
| [shelf_page_test.dart](../../../apps/reader/test/features/reader/shelf_page_test.dart) | 书架筛选/菜单/导入回调/响应式/快捷键；已通过 |
| [reader_controls_flow_test.dart](../../../apps/reader/test/features/reader/reader_controls_flow_test.dart) | 5 条全过：分页与滚动共用 Slider、方向键翻页/翻章/上下滚动、进度条、已在架不重加、文字试读「再读一会儿/暂不加入，返回」且重启不落库 |
| [reader_tuku_flow_test.dart](../../../apps/reader/test/features/reader/reader_tuku_flow_test.dart) | 真实 ReaderApp 04 离线回放导入→看分类→筛选第 2 页→详情→第一话图文→退出回同一书单第 2 页；已通过 |
| [offline_sample_test.dart](../../../apps/reader/test/core/parser/offline_sample_test.dart) | 04 离线样本识别/搜索/分类/详情/目录/正文与越界防护；在 parser 全组通过 |
| [reader_persistence_test.dart](../../../apps/reader/test/features/reader/reader_persistence_test.dart) | 试读/移出/换源的迟到写入与事务回滚、真实 04 样本拒入架/拒换源与重启保护；已通过 |
| [reader_storage_test.dart](../../../apps/reader/test/features/reader/reader_storage_test.dart) | 存储损坏/原子读写/文件存储；已通过 |
| [reader_state_wave23_test.dart](../../../apps/reader/test/features/reader/reader_state_wave23_test.dart) | 试读、加架、换源、进度/书签底层状态；已通过 |
| [reader_controller_test.dart](../../../apps/reader/test/features/reader/reader_controller_test.dart) | 控制器行为与持久化；已通过 |
| [reader_content_repository_test.dart](../../../apps/reader/test/features/reader/reader_content_repository_test.dart) | 正文缓存/图文 blocks 读写；已通过（与 pipeline/state 合组） |
| [reader_image_pipeline_test.dart](../../../apps/reader/test/features/reader/reader_image_pipeline_test.dart) | 图片加载与离线回放流水线；已通过（与 content/state 合组） |
| [book_result_row_test.dart](../../../apps/reader/test/features/reader/book_result_row_test.dart) | 结果行排版/来源计数/详情头部/动作回调；已通过 |
| [book_result_cover_test.dart](../../../apps/reader/test/features/reader/book_result_cover_test.dart) | 封面不联网回退/注入封面优先；已通过 |
| [reader_shell_navigation_test.dart](../../../apps/reader/test/features/reader/reader_shell_navigation_test.dart) | 7 条全过：发现/开关与搜书试读 4 条 + 在架/试读/图文三组阅读器→详情选章、退出重开与同章重复指令 |
| [reader_shell_sources_flow_test.dart](../../../apps/reader/test/features/reader/reader_shell_sources_flow_test.dart) | 7 条全过（前 3 条为页面联动测试宿主，后 4 条为真实 ReaderApp 壳层）：发现/搜索开关联动、去搜书/去逛逛、同址更新与 03 混合批次（精确提示「成功导入 3 个书源，另有 1 个未通过校验。」）、静态外部源批次落库与普通/静态并存、重复去逛逛切回与发现面板进单源搜书并返回、真实 ReaderApp 01→同址 02 更新（取消保留勾选后「成功更新 1 个。」，仓库仅 1 份并按 02 配置，管理与发现即时刷新，0 请求空书架） |
| [reader_shell_switch_source_test.dart](../../../apps/reader/test/features/reader/reader_shell_switch_source_test.dart) | 2 条均过：滚动模式偏移 43；默认分页模式非首页换源、回书架重开仍同一章同一非首页 |
| [reader_shell_responsive_test.dart](../../../apps/reader/test/features/reader/reader_shell_responsive_test.dart) | 7 条全过：真实 ReaderApp 599/600、1199/1200 跨断点保留 State/筛选/分组或启用筛选、发现与书源管理往返无 Material 异常、真实桌面 Ctrl+K 打开搜书 |

### 1.2 真实壳层现状（只按本轮已通过计）

- **已定向通过**：`reader_shell_navigation_test.dart` 7 条全过——「书架→搜书→详情→指定章节试读：系统返回取消与放弃、点退出放弃均清试读且不入架，原路返回搜书保留查询与页码」「书架→搜书→详情→第二章试读→加入并返回：详情与书架入架，重开应用续读第二章并能返回书架」「书架→发现→展开书源进入分类→书源目录返回：筛选词、展开状态与分类焦点保留」「书架→书源管理切换「开启发现」→发现页刷新：空态与恢复可展示书源」「在架书：阅读器→详情→选另一章返回即实际跳转，退出重开保存；同章再次指令仍回到该章，普通继续阅读不回写」「试读书：阅读器→详情→选另一章返回即跳到所选章并保留试读；加入并返回后入架进度为所选章」「图文来源：壳层分派 ImageReaderPage，阅读器→详情选另一章实际跳转，同一章重复指令仍回到该章」；`reader_shell_switch_source_test.dart` 2 条均过——「壳层在架换源：阅读器内换源后正文更新，章节、书签与单本条目保留」（滚动模式，偏移 43）「默认分页模式：真实 UI 翻到非首页后换源、回书架并重开，仍停在同一章同一非首页」；`reader_shell_sources_flow_test.dart` 7 条全过——「关闭已有源的发现开关后：发现页不再出现，仍可全量与单源搜索」「复用已有源去搜书/去逛逛；导入窗口复用已有源，预览后取消不写入」「同址更新保留本地设置；混合批次加入书架 0 本的生命周期跨页刷新」「真实 ReaderApp 壳层：静态外部源批次导入落库，书架 0 本、不伪造书目、0 出站请求」「真实 ReaderApp 壳层：普通源与静态外部源并存，搜书与发现只请求普通源」「真实 ReaderApp 壳层：同一已启用书源再次去逛逛应切回并进入该源范围的搜书页」「真实 ReaderApp 壳层：同址替换导入 02 后统计提示、管理页与发现页刷新新配置且仅一份、0 请求」（前 3 条为页面联动测试宿主，后 4 条为真实 ReaderApp 壳层）；`reader_shell_responsive_test.dart` 7 条全过——「599/600 边界保留同一 State、筛选输入与单套导航，并可返回书架」（发现 tab 与书源管理 tab 各一条）、「1199/1200 边界保留同一 State、筛选输入与 80/232 侧栏宽度，并可返回书架」（发现 tab 与书源管理 tab 各一条）、「发现→书架→发现往返保留筛选/分组状态，离屏页面不抛 Material 异常」「书源管理→书架→书源管理并跨 599→600 保留筛选与启用筛选状态」「桌面 Ctrl+K 在真实壳层打开搜书、提交查询并返回书架」；`reader_controls_flow_test.dart` 5 条全过——含「手机分页：方向键逐页翻页、在章末进入下一章并可回章」「桌面滚动模式：左右方向键翻章，上下方向键滚动正文」「手机分页：拖动章节进度条跳章并保存进度」「已在架：阅读页不显示加入入口，阅读并返回书架后书架仍只一条且进度保留」「文字试读：系统返回选「再读一会儿」保留位置，点返回暂不加入清除试读且书架进度书签不落库」。
- **导入提示已纳入**：`reader_shell_sources_flow_test.dart` 第 7 条及 03 用例以精确字串断言导入弹窗 `_ImportSummaryBox`——01 新增「成功导入 1 个书源。」、02 同址更新「成功更新 1 个。」、03 混合批次「成功导入 3 个书源，另有 1 个未通过校验。」；无额外壳层 SnackBar 要求。**分支区分**：同址更新「默认保留勾选（保留本地设置）」分支由第 3 条页面联动测试宿主（非完整 ReaderApp）覆盖；完整 ReaderApp 第 7 条覆盖「默认勾选后手动取消保留→保存」分支（仓库仅 1 份「旧书」/停用搜索/开启发现，管理与发现即时刷新，0 请求、空书架）。`discover_page_test.dart`、`category_book_list_test.dart` 已全过（见 §1.1），发现空态「还没有可展示的发现书源」由「未配置发现的空态文案与读屏语义完整，可打开管理」覆盖。
- **全量与人工**：全量分析/测试/静态校验已通过（早于第 7 条补测），详见 [README 验收记录](README.md#阶段成果)；四条录屏人工走查未完成。

### 1.3 口径与 Flutter 适配

- 结果分档只表示「测试证据强度」：本文只把真实存在并用例名可检索的测试记为证据；「已通过」指该用例或分组通过；全量结果以 [README 验收记录](README.md#阶段成果) 为准；不代表人工走查已完成；状态以证据列与 §5.2 为准。
- 原型专用行为按 Flutter 规则替换（内置示例源、hash/popstate、原生下拉、facet 分页、整批拒绝/空名回退、「重新选择」清空等），替代项见 [§5.1](#51-flutter-适配替代替代不算缺失)；其中全量导入口径下 `bookSourceUrl` 为空/非 http(s)、`bookSourceName` 为空只给 warning 仍为新增可导入（旧口径「缺名判无效不写入」已取消），跨页 CASE 仍依赖下方真实壳层用例。
- 详情未入架主按钮文案为「阅读 / 继续阅读」，点击行为仍是内存试读，不显示「试读」文案。
- 发现空态无字面「未配置发现」独立文案：由标题「还没有可展示的发现书源」+ 说明「添加带有发现入口的书源，或在书源管理中开启发现。」+ live region 语义 +「管理书源」按钮表达（`discover_page_test.dart`「未配置发现的空态文案与读屏语义完整，可打开管理」）。
- 试读退出确认分两种：普通可加入试读为三按钮（「把这本书留在书架？」+「再读一会儿」/「暂不加入，返回」/「加入并返回」）；不可加入的离线图文试读为两按钮（「退出试读？」+「此图文试读暂不支持加入书架。」+「退出后不保留本次阅读位置。」+「再读一会儿」/「放弃并返回」，无「加入并返回」「暂不加入，返回」「把这本书留在书架？」）。

## 2. CASE-REUSE-EXISTING-SOURCE：Flutter 规则替代原型专用行为

| 原型要求 | Flutter 对应与判定 | 用例 / 断言 |
| --- | --- | --- |
| 打开弹窗直接复用已有可搜源 / 源卡 `data-search-source` 快捷入口 | 替代（Flutter 适配）：复用弹窗内单源搜索入口；停用源被过滤且不自动改 `enabled`；快捷入口设 `enabled`/`enabledExplore` 对应用途后跨页 | `add_source_dialog_test.dart`「复用已有源并搜索时聚焦该源输入；停用源被过滤且不自动启用」「已保存列表读取失败后重试成功恢复可操作状态」「复用 04 图库漫画可搜可看分类，但加入书架被拦截且无写入」；`reader_shell_sources_flow_test.dart`「复用已有源去搜书/去逛逛；导入窗口复用已有源，预览后取消不写入」；`book_search_scope_test.dart`「初始指定书源已停用时改用所有参与源」 |
| 空态三文案（没有书源/均停用/缺搜索地址） | 替代：保留三文案与读取失败单列，不把读取异常显示成空态 | `add_source_dialog_test.dart`（输入阶段空态与错误文案）；`source_import_service_test.dart`、`reader_shell_sources_flow_test.dart`（「没有参与搜书的源」路线） |
| 默认选中首个可搜源 | 替代（Flutter 规则） | `add_source_dialog_test.dart`「复用已有源并搜索时聚焦该源输入；停用源被过滤且不自动启用」「识别并预览解析文本/列表/元数据；再次预览可更换选中书源」 |
| 摘要不显示虚假成功 | 替代（Flutter 规则）：本轮初始复用或未真实落盘时不显示摘要 | `add_source_dialog_test.dart`「复用已有源…」「同址无变化显式勾选不通知书源提交且回报跳过」 |
| 导入确认/同址更新 | 直接（行为规则由 Flutter 适配）：同址同名更新默认保留本地名称/分组与开关，缺失能力不补成可用规则；全量导入口径下同址异名按新增保存、互不覆盖 | `add_source_dialog_test.dart`「链接生成预览，显式选中已有项并取消保留可替换本地配置」「同址异名导入按新增保存并保留原书源」；`source_import_preview_test.dart`「保留本地名称/分组/开关：verify 开关取交集、时间取较新」「不保留本地时采用新值（名称/分组/开关/时间）」「同址异名与同批重复条目分别规划独立 sourceKey」；`reader_shell_sources_flow_test.dart`「同址更新保留本地设置；混合批次加入书架 0 本的生命周期跨页刷新」 |
| 源卡「去搜书」 | 替代（Flutter 适配为书源页快捷入口）；真实壳层 去搜书→搜书页已通过 | `reader_shell_sources_flow_test.dart`「复用已有源去搜书/去逛逛…」「关闭已有源的发现开关后…」；`book_sources_page_test.dart`「独立保存两个开关，快捷入口只补齐对应用途」 |
| 源卡「去逛逛」`data-browse-source` | 直接（Flutter 适配：去逛逛 → `enabledExplore=true` 并在发现页展开该书源；04 走「看分类」） | `reader_shell_sources_flow_test.dart`「复用已有源去搜书/去逛逛…」；`reader_tuku_flow_test.dart`（空书架导入 04 后「看分类」→ 定向展开图库漫画源）；`discover_page_test.dart`「外部静态开关默认关闭，保留域名书源仍按联网书单处理」 |
| 发现页「在这个书源里搜书」 | 直接（回调与真实壳层联动均通过） | `discover_page_test.dart`「独立展开书源、按名称和分组筛选，返回还原分类焦点」（`onSearchSource` 仅一次）；`reader_shell_sources_flow_test.dart`「真实 ReaderApp 壳层：同一已启用书源再次去逛逛应切回并进入该源范围的搜书页」（发现页甲源面板「在这个书源里搜书」→ `BookSearchPage` scope `source:$alphaUrl`，并返回发现页） |
| 内置示例源 `sample-import` | 替代：不内置正式示例源；以离线夹具导入 + 内存仓库替代 | `source_import_preview_test.dart`；`add_source_dialog_test.dart`；`discover_page_test.dart`「目录无源时可打开管理，有源无匹配时可清除筛选」；`reader_tuku_flow_test.dart` |

## 3. 逐 flow / transition 映射

> 动作列为 `flows.json` 中该 transition 的原始动作的简明定位；状态：直接 / 部分 / 替代 / 无。口径边界与人工走查见 §5.2。表格合计与 §0 一致（47 直接 / 0 部分 / 15 替代 / 6 无）；三档侧栏落地只改写判定说明，不改变分档计数。

### 3.1 flow-catalog-browse（直接 6 / 替代 2）

| transition | 原型动作（准确起止） | 判定 | Flutter 用例 / 断言 |
| --- | --- | --- | --- |
| t-catalog-enter | VIEW-SHELF→VIEW-DISCOVER｜点主导航「发现」`data-nav="discover"` 或空态按钮 | 直接 | `reader_shell_navigation_test.dart`「书架→发现→展开书源进入分类→书源目录返回：筛选词、展开状态与分类焦点保留」（真实 ReaderApp 进入 DiscoverPage「1 / 1 个发现书源」）；`shelf_page_test.dart`「空书架引导搜书，手机的发现和书源入口可用」 |
| t-catalog-expand | VIEW-DISCOVER→VIEW-DISCOVER｜点书源行展开 `data-expand` | 直接 | `discover_page_test.dart`「独立展开书源、按名称和分组筛选，返回还原分类焦点」；`reader_shell_navigation_test.dart` 同上用例（返回目录后展开的「科学」仍在） |
| t-catalog-choose-entry | VIEW-DISCOVER→VIEW-LIST｜点入口 `[data-entry]`（分类 chip） | 直接 | `reader_shell_navigation_test.dart` 同上（点「人文」进入 CategoryBookList「发现的书」，`client.requests` 仅 1 次 `/humanities`）；`reader_tuku_flow_test.dart`「04 图库漫画离线回放：真实 ReaderApp 导入 → 看分类 → 筛选第 2 页 → 详情 → 第一话图文 → 退出恢复」（「热血-港台」→ `/comics-region1-tag1-status1-p1/`） |
| t-list-filter | VIEW-LIST→VIEW-LIST｜原型 `data-discover-facet` / `data-discover-facet-option` 筛选 | 替代 | Flutter 用「状态/地区/题材」选择器：`discover_page_test.dart`「图库的状态切换优先保留地区并从首个题材的第 1 页读取」；`reader_tuku_flow_test.dart`（点「已完结」→`status2-p1`；「示例栏目甲」回 `status1-p1`；「示例栏目乙」→`region2-tag1-status1-p1`；「示例栏目丙」→`region2-tag2-status1-p1`）；`category_book_list_test.dart`「在架筛选保留榜单名次，空筛选可清除并继续追加」 |
| t-list-next-page | VIEW-LIST→VIEW-LIST｜原型分页按钮 | 替代 | Flutter 为「下一页」/「加载更多」/滚动追加：`reader_tuku_flow_test.dart`（第 1 页滚底「第 1 页」且目标书不在第 1 页；点「下一页」滚顶且滚底「第 2 页」、目标书与示例栏目丙短篇 五/六出现、二不存在）；`discover_page_test.dart`「文本发现首批不足一屏时自动追加，拖拽可看到全部八本且不重复请求」「大视口文本发现保留手动追加，加载更多可逐批看到八本」；`category_book_list_test.dart`「尾部 160 像素内触发追加，同一页仅请求一次并保留滚动位置」 |
| t-list-open-detail | VIEW-LIST→VIEW-DETAIL｜点书籍行/标题详情链接 | 直接 | `reader_tuku_flow_test.dart`（第 2 页目标书详情链接 → BookDetailPage「书籍详情」：作者「青叶遥（演示）」、状态「示例栏目甲」、「12 章」）；`book_detail_page_test.dart`「静态书目头部、状态和空字段、分类简介及返回按钮语义」 |
| t-detail-return-list | VIEW-DETAIL→VIEW-LIST｜点「返回原书单」 | 直接 | `reader_tuku_flow_test.dart`（放弃试读回详情→详情 tooltip「返回」→ DiscoverPage 书单：地址仍 `/catalog/fictional-entry/`、筛选「示例栏目甲」「示例栏目乙」「示例栏目丙」仍在、滚底「第 2 页」、目标书/五/六在、二不在）；`book_detail_page_test.dart`（`onBack` 回调） |
| t-list-back-catalog | VIEW-LIST→VIEW-DISCOVER｜点「书源目录」`data-action="discover-catalog"` | 直接 | `reader_shell_navigation_test.dart` 同上（点「书源目录」→无 CategoryBookList、筛选词「山川」保留、科学仍展开、焦点回到「人文」）；`discover_page_test.dart`「内容宽度 760 两侧切换单栏和双栏，保留当前书单」 |

### 3.2 flow-cross-source-search（直接 7）

| transition | 原型动作（准确起止） | 判定 | Flutter 用例 / 断言 |
| --- | --- | --- | --- |
| t-search-open | VIEW-SHELF→VIEW-SEARCH｜顶栏 `data-action="search"` / Ctrl+K / `/` 或空态 | 直接 | `reader_shell_navigation_test.dart`「书架→搜书→详情→指定章节试读：系统返回取消与放弃、点退出放弃均清试读且不入架，原路返回搜书保留查询与页码」「书架→搜书→详情→第二章试读→加入并返回：详情与书架入架，重开应用续读第二章并能返回书架」（真实 ReaderApp 从书架搜书「潮」进入搜索）；`reader_shell_responsive_test.dart`「桌面 Ctrl+K 在真实壳层打开搜书、提交查询并返回书架」（windows 1440×900 真实 ReaderApp：书架 Ctrl+K→BookSearchPage，提交「雾港」→ 请求 `(_shelfSourceUrl, '雾港')`、「1 部作品 · 1 个候选来源」、标题「雾港来信」，tooltip「返回」回书架）；`shelf_page_test.dart`「桌面 Ctrl+K 打开外部搜书一次，长按、输入框与弹窗都不重复触发」「搜书快捷键提示只在桌面 1440 常规档显示 Ctrl K」「macOS 桌面搜书提示显示 ⌘ K」（外部搜书回调）；`book_search_page_test.dart` 独立页面 |
| t-search-suggest-open | VIEW-SEARCH→VIEW-SEARCH｜输入或聚焦 `#book-search-input`，200ms 去抖后打开框下联想面板 | 直接 | `book_search_suggest_test.dart`「框下联想」组：`输入停 200ms 才出建议，加载态可区分`、`面板以输入框为锚点：左右齐边、下方 6px、上限 220`、`方向键从首末项开始并停到边界，Enter 选中活动项提交`、`无活动项时方向键不改词，空态回车提交原词`、`Esc 收起保留输入，点击外部也收起`、`减少动效取消旋转与出现动画，文字仍可读`、`普通动效：出现时淡入 150ms`、`窄屏展开时隐藏范围控件，收起后恢复`、`宽屏点搜索范围先收起建议`、`读屏：实时播报加载、条数与空态，行带序号与总数`、`组合输入期间暂停联想，组合结束重新计时`；`buildSearchSuggestions` 组（`书名前缀至多两条，再排作者、历史与其余书名，同文案去重`、`只取包含关键词的建议，limit 截断，作者与书名可同文案去重`、`匹配片段只标首次出现`） |
| t-search-suggest-history | VIEW-SEARCH→VIEW-SEARCH｜提交后 `afterSubmit()` 记入最近搜索，空框聚焦回看历史 | 直接 | `book_search_suggest_test.dart`「空框聚焦无历史不展开」「空框聚焦有历史时只列最近搜索」「点击建议回填、提交并记入最近搜索」；`SearchHistoryStore` 组「按提交顺序记录：新词置顶、去重、上限截断」「内容损坏、非字符串与重复项按空或去重处理」及 `buildSearchSuggestions`「空词只返回最近搜索，没有历史返回空列表」 |
| t-search-submit | VIEW-SEARCH→VIEW-SEARCH｜点 `data-query="潮汐档案"` 或提交 `#book-search-form` | 直接 | `book_search_page_test.dart`「跨源同书归并，去掉同源重复，行与链接传同一组候选」（输入「  雾港  」、请求仅启用两源、「1 部作品 · 2 个候选来源」）；`book_search_scope_test.dart`「空输入与超过 60 字的关键词被拦截，60 字可提交」；`reader_shell_navigation_test.dart` 同上（「5 部作品 · 5 个候选来源」） |
| t-search-scope | VIEW-SEARCH→VIEW-SEARCH｜`#search-scope` 切 `source:lamp` / `all` | 直接 | `book_search_page_test.dart`（切「分组 · 推荐」→最后请求仅第一源、「1 部作品 · 1 个候选来源」）；`reader_shell_sources_flow_test.dart`「关闭已有源的发现开关后…」（切 `source:$_liubaiUrl` 自动重搜只请求留白书局）「复用已有源去搜书/去逛逛…」（scope=`source:$_liubaiUrl`）；`book_search_scope_test.dart`「混合静态源只查真实源，错误分母按真实源计算」「仅静态范围不请求真实源，空态提示后可切到全部参与源」 |
| t-search-open-detail | VIEW-SEARCH→VIEW-DETAIL｜点结果 `data-open-detail` 打开《潮汐档案》 | 直接 | `reader_shell_navigation_test.dart`「书架→搜书→详情→指定章节试读…」「书架→搜书→详情→第二章试读→加入并返回…」（翻到「第 2 / 2 页」点「详情链接 · https://one.example/book/5」→ `BookDetailPage`「书籍详情」）；`book_search_page_test.dart`「跨源同书归并，去掉同源重复，行与链接传同一组候选」（点击标题与详情链接传给 `onOpenDetail` 同一组候选） |
| t-detail-return-search | VIEW-DETAIL→VIEW-SEARCH｜点「返回搜书结果」，保留 query/scope/页码 | 直接 | `reader_shell_navigation_test.dart`「书架→搜书→详情→指定章节试读…」（详情 tooltip「返回搜书结果」→ 回 `BookSearchPage`：查询「潮」、scope `all`、「5 部作品 · 5 个候选来源」、「第 2 / 2 页」保留，`search.requests` 仅 1 次；试读已清、未入架）；`book_detail_page_test.dart`「搜索进入详情显示本次去重来处数，非搜索入口不显示」「非搜索入口不显示本次来处数」及返回按钮语义/回调 |

### 3.3 flow-independent-switches（直接 5）

| transition | 原型动作（准确起止） | 判定 | Flutter 用例 / 断言 |
| --- | --- | --- | --- |
| t-switch-enter-sources | VIEW-SHELF→VIEW-SOURCES｜点 `data-nav="sources"` | 直接 | `reader_shell_navigation_test.dart`「书架→书源管理切换「开启发现」→发现页刷新：空态与恢复可展示书源」；`shelf_page_test.dart`「空书架引导搜书，手机的发现和书源入口可用」「注入导入书源回调时手机有书与桌面侧栏入口各自调用一次」 |
| t-switch-search-toggle | VIEW-SOURCES→VIEW-SOURCES｜点 `data-source-search` 关闭/恢复「参与搜书」 | 直接 | `book_sources_page_test.dart`「独立保存两个开关，快捷入口只补齐对应用途」（只改 `enabled`，`enabledExplore` 不变）；`reader_shell_sources_flow_test.dart`「关闭已有源的发现开关后…」（关闭发现后参与搜书仍 true） |
| t-switch-discover-toggle | VIEW-SOURCES→VIEW-SOURCES｜点 `data-source-discover` 关闭发现 | 直接 | `reader_shell_navigation_test.dart`「书架→书源管理切换「开启发现」→发现页刷新…」（关→仓库 `enabledExplore=false`；开→true）；`reader_shell_sources_flow_test.dart`「关闭已有源的发现开关后…」（`enabledExplore=false`、`enabled=true` 保持）；`book_sources_page_test.dart`「独立保存两个开关，快捷入口只补齐对应用途」 |
| t-switch-capability-disabled | VIEW-SOURCES→VIEW-SOURCES｜能力不足槽位 disabled，点击不改变 state | 直接 | `book_sources_page_test.dart`「能力缺失的书源开关保留真实启用状态但禁用」「按分组和名称筛选，清除筛选恢复书源」；`source_import_preview_test.dart`「图片书源类型标签与启用状态…」 |
| t-switch-reflect-discover | VIEW-SOURCES→VIEW-DISCOVER｜进发现页核对关闭源消失/恢复出现 | 直接 | `reader_shell_navigation_test.dart`「书架→书源管理切换「开启发现」→发现页刷新：空态与恢复可展示书源」（关→「还没有可展示的发现书源」；重开→「1 / 1 个发现书源」「山川文库」「人文」）；`reader_shell_sources_flow_test.dart`「关闭已有源的发现开关后：发现页不再出现，仍可全量与单源搜索」（留白书局消失、仅发现测试源在）；`discover_page_test.dart`「未配置发现的空态文案与读屏语义完整，可打开管理」（空态标题「还没有可展示的发现书源」+ 说明 + live region 语义 +「管理书源」；Flutter 无字面「未配置发现」独立文案） |

### 3.4 flow-reuse-existing-source（直接 3 / 替代 2）

| transition | 原型动作（准确起止） | 判定 | Flutter 用例 / 断言 |
| --- | --- | --- | --- |
| t-reuse-search-from-sources | VIEW-SOURCES→VIEW-SEARCH｜源卡 `data-search-source` 或弹窗复用已有源进入搜书 | 直接 | `reader_shell_sources_flow_test.dart`「复用已有源去搜书/去逛逛；导入窗口复用已有源，预览后取消不写入」（书源页「去搜书」→ `BookSearchPage` scope=`source:$_liubaiUrl`，搜「雾港」只请求该源；缺源返回「导入书源」）；`add_source_dialog_test.dart`「复用已有源并搜索时聚焦该源输入；停用源被过滤且不自动启用」 |
| t-reuse-search-from-discover | VIEW-DISCOVER→VIEW-SEARCH｜发现页「在这个书源里搜书」 | 直接 | `reader_shell_sources_flow_test.dart`「真实 ReaderApp 壳层：同一已启用书源再次去逛逛应切回并进入该源范围的搜书页」（发现页甲源面板「在这个书源里搜书」→ `BookSearchPage` scope 值为 `source:https://alpha.example`，随后返回发现页）；`discover_page_test.dart`「独立展开书源、按名称和分组筛选，返回还原分类焦点」（`onSearchSource` 收到该源一次） |
| t-reuse-browse-source | VIEW-SOURCES→VIEW-LIST/DISCOVER｜`data-browse-source`（去逛逛）或复用已有源看分类 | 直接 | `reader_shell_sources_flow_test.dart`「复用已有源去搜书/去逛逛…」（「去逛逛」→ `enabledExplore=true` 且 `enabled=true`，发现页目录展开留白书局）「真实 ReaderApp 壳层：同一已启用书源再次去逛逛应切回并进入该源范围的搜书页」（甲→乙→回甲「去逛逛」切回甲源发现页、退出乙源分类结果、无新增请求）；`reader_tuku_flow_test.dart`（空书架导入 04 后「看分类」→ DiscoverPage 定向展开图库漫画源、书架仍空）；`discover_page_test.dart`「显式跳转序号重选同源并消费一次，普通重建与刷新保留手动选择」「写库更新已有源后显式跳转使用最新发现配置」（同源显式跳转复用已有源不重读仓库，普通重建/刷新保留手动选择） |
| t-reuse-sample-import | VIEW-*→VIEW-IMPORT｜`data-action="sample-import"` 导入南窗小集 | 替代 | 无内置示例源：空态入口改为管理书源/导入夹具；`discover_page_test.dart`「目录无源时可打开管理，有源无匹配时可清除筛选」；`shelf_page_test.dart`「注入导入书源回调时手机空架入口调用一次且不弹本地对话框」；`reader_tuku_flow_test.dart`（离线夹具代替示例源） |
| t-reuse-sample-search | VIEW-SOURCES→VIEW-SEARCH｜示例源参与搜索 | 替代 | 离线夹具导入后搜索：`book_search_page_test.dart`「跨源同书归并，去掉同源重复，行与链接传同一组候选」；`offline_sample_test.dart`「search：命中真实书名返回本地结果，空结果不联网」 |

### 3.5 flow-trial-read（直接 7）

| transition | 原型动作（准确起止） | 判定 | Flutter 用例 / 断言 |
| --- | --- | --- | --- |
| t-trial-open-from-detail | VIEW-DETAIL→VIEW-READER｜选来源/目录选章进入试读 | 直接 | `reader_shell_navigation_test.dart`「书架→搜书→详情→指定章节试读：系统返回取消与放弃、点退出放弃均清试读且不入架，原路返回搜书保留查询与页码」（详情「查看目录」→「第二章 退潮刻痕」→ 阅读页正文为第二章）「试读书：阅读器→详情→选另一章返回即跳到所选章并保留试读；加入并返回后入架进度为所选章」（详情「阅读」开启试读）；`reader_tuku_flow_test.dart`（详情「查看目录」→「第1话 一起长大的早晨」→ ImageReaderPage + ReaderPage + ReaderImageFlow，书架仍空）；`book_detail_page_test.dart`「未入架入口显示阅读，点击行为仍是内存试读」（FilledButton「阅读」→ `onOpenBook(book, null, null)`，仍创建内存试读）「从第二章试读，放弃与改源后入架分别保留预期状态」；Flutter 适配：未入架主按钮「阅读/继续阅读」，来源由换源面板选 |
| t-trial-read-chapter | VIEW-READER→VIEW-READER｜翻页/滚动、切章、图片按序加载与失败重试 | 直接 | `reader_tuku_flow_test.dart`（首话旁白含「（演示旁白）青梅竹马的早晨，总是从同一班电车开始。」；滚动 `ValueKey('reader-image-scroll')` 到底；`OfflineComicIllustration` indices `[3..8]`「离线示意图」6 张；无「图片加载失败」「重试」）；`reader_controls_flow_test.dart` 5 条全过（手机分页/桌面滚动共用 Slider、方向键翻页/翻章、上下滚动、进度条拖章并保存，第 5 条为文字试读退出与重启不落库）；`reader_shell_navigation_test.dart`「在架书：阅读器→详情→选另一章返回即实际跳转，退出重开保存；同章再次指令仍回到该章，普通继续阅读不回写」「试读书：阅读器→详情→选另一章返回即跳到所选章并保留试读；加入并返回后入架进度为所选章」「图文来源：壳层分派 ImageReaderPage，阅读器→详情选另一章实际跳转，同一章重复指令仍回到该章」（实际跳章到第三章、同章重复指令仍回到该章）；`image_reader_page_test.dart`「图文流按块顺序排版、串行加载，单图失败后可重试」「真实 04 离线回放无注入时按序展示本地示意图，外部注入仍走注入」「减少动效下的目录加载、章节失败重试与空章返回目录」 |
| t-trial-exit-request | VIEW-READER→VIEW-READER｜点返回出现「暂不加入，返回 / 加入并返回」确认 | 直接 | `reader_shell_navigation_test.dart`「书架→搜书→详情→指定章节试读：…」（系统返回与点退出「暂不加入，返回」均出现「把这本书留在书架？」「再读一会儿」「暂不加入，返回」「加入并返回」）；`reader_controls_flow_test.dart`「文字试读：系统返回选「再读一会儿」保留位置，点返回暂不加入清除试读且书架进度书签不落库」（系统返回弹确认框，可选「再读一会儿」，tooltip「返回来处」）；`reader_tuku_flow_test.dart`（不可加入的离线图文试读为两按钮：点「返回」→「退出试读？」「此图文试读暂不支持加入书架。」「退出后不保留本次阅读位置。」，有「再读一会儿」「放弃并返回」；无「加入并返回」「暂不加入，返回」「把这本书留在书架？」）；`image_reader_page_test.dart`「离线图文试读可继续读或放弃并返回来处」（两按钮：无「加入并返回」「暂不加入，返回」「把这本书留在书架？」，有「退出试读？」「再读一会儿」「放弃并返回」） |
| t-trial-resume | 确认框→「再读一会儿」留在阅读器 | 直接 | `reader_shell_navigation_test.dart`「书架→搜书→详情→指定章节试读：…」（点「再读一会儿」留在阅读页，试读保留）；`reader_controls_flow_test.dart`「文字试读：系统返回选「再读一会儿」保留位置，点返回暂不加入清除试读且书架进度书签不落库」（第 2 章非初始位置及临时书签在选「再读一会儿」后保留）；`reader_tuku_flow_test.dart`（离线图文两按钮确认框「退出试读？」点「再读一会儿」后仍在试读，滚动位置恢复误差 ≤0.5，无网络/规则/HttpClient）；`image_reader_page_test.dart`「离线图文试读可继续读或放弃并返回来处」（点「再读一会儿」后退出数 0、仍在 `ImageReaderPage`、`isTrialBook=true`、焦点回「返回」） |
| t-trial-discard | 确认框→「暂不加入，返回」清试读回详情 | 直接 | `reader_shell_navigation_test.dart`「书架→搜书→详情→指定章节试读：系统返回取消与放弃、点退出放弃均清试读且不入架，原路返回搜书保留查询与页码」（系统返回取消后再系统返回放弃、点退出后放弃：均回 `BookDetailPage`、`trialSession` 空、未入架、无试读进度/lastRead）；`reader_controls_flow_test.dart`「文字试读：系统返回选「再读一会儿」保留位置，点返回暂不加入清除试读且书架进度书签不落库」（再返回点「暂不加入，返回」清试读，重启同 storage 后书架进度与书签不落库）；`reader_tuku_flow_test.dart`（离线图文两按钮确认框「退出试读？」点「放弃并返回」→回 `BookDetailPage`、无 `ReaderPage`、`controller.books` 空、`isTrialBook=false`、主按钮仍「阅读/继续阅读」、无「开始阅读/继续试读」、「12 章」仍在）；`book_detail_page_test.dart`「从第二章试读，放弃与改源后入架分别保留预期状态」（`discardTrial` 清试读与书签）；`image_reader_page_test.dart`「离线图文试读可继续读或放弃并返回来处」（点「放弃并返回」出门 1 次、`trialSession` 空、不入架） |
| t-trial-add | 确认框→「加入并返回」入架并保留进度/书签 | 直接 | `reader_shell_navigation_test.dart`「书架→搜书→详情→第二章试读→加入并返回：详情与书架入架，重开应用续读第二章并能返回书架」（「加入并返回」→详情「已在书架」/「继续阅读」、进度 `chapterIndex=1`、`lastRead` 非空、无「阅读/试读/继续试读」；重开续读第二章、返回书架显示 33%）「试读书：阅读器→详情→选另一章返回即跳到所选章并保留试读；加入并返回后入架进度为所选章」（加入并返回后入架进度 `chapterIndex=2`）；`image_reader_page_test.dart`「文字试读从所选章开始，加入书架后保留进度和书签」「真实 04 元数据离线路径禁入架，仅注释、同址正式路径与无元数据不误伤」；`book_detail_page_test.dart`「从第二章试读，放弃与改源后入架分别保留预期状态」「离线回放作品拦截加入书架并提示，窄屏大字仍可阅读」；`reader_persistence_test.dart`「加入书架写入失败时回滚内存与磁盘，重启后不出现半状态」「真实文件存储：丢弃试读/移出书架后的迟到进度重启不污染」「离线回放样本入架与换源收敛（真实 04 夹具）」组；`reader_tuku_flow_test.dart`（点击「放入书架」提示「离线回放样本暂不支持加入书架，仍可阅读。」，书架/仓库不变；离线图文两按钮确认框无「加入并返回」，属离线回放拦截，不代表文字链缺失） |
| t-trial-shelf-continue | VIEW-READER→VIEW-SHELF｜加架后回书架→继续阅读 | 直接 | `reader_shell_navigation_test.dart`「书架→搜书→详情→第二章试读→加入并返回：详情与书架入架，重开应用续读第二章并能返回书架」（加入并返回→详情「已在书架」「继续阅读」→重开应用自动续读第二章、无第一章→tooltip「返回书架」→书架单条显示书名与 33%）；`reader_controls_flow_test.dart`「已在架：阅读页不显示加入入口，阅读并返回书架后书架仍只一条且进度保留」；`book_detail_page_test.dart`（详情/书架续读回调与会话恢复） |

### 3.6 flow-source-switch（直接 3）

| transition | 原型动作（准确起止） | 判定 | Flutter 用例 / 断言 |
| --- | --- | --- | --- |
| t-source-switch-open-detail | VIEW-DETAIL→VIEW-DETAIL｜点「换源」打开选择来源 | 直接 | `reader_shell_switch_source_test.dart`「壳层在架换源：阅读器内换源后正文更新，章节、书签与单本条目保留」「默认分页模式：真实 UI 翻到非首页后换源、回书架并重开，仍停在同一章同一非首页」（阅读器 tooltip「换源」→ 详情点「换源」→面板「选择书源」「当前来源」→ 选「白鹭书屋」）；`book_detail_page_test.dart`「书架入口直接换源，保留旧 id、偏移、书签和单本条目」（打开 `AlertDialog`「当前来源」）「换源自动查找其它来源：旧来源含空白时不重复查当前源，选中后切换」「旧书架来源含首尾空白时换源面板识别当前来源且不重复」 |
| t-source-switch-change | 选择来源→切到目标来源，保留进度/书签/单本条目 | 直接 | `reader_shell_switch_source_test.dart`「壳层在架换源：阅读器内换源后正文更新，章节、书签与单本条目保留」（滚动模式、偏移 43：`books.single.id` 不变、`sourceUrl/sourceName/bookUrl` 为白鹭书屋、`tocRequests.last` 为二源；进度 `chapterIndex=1`、`charOffset=43`、书签 `[1]` 保留；默认分页模式：翻到非首页后换源同一章同一非首页，页码标签与 `charOffset` 保持，回书架重开一致）；`book_detail_page_test.dart`「书架入口直接换源，保留旧 id、偏移、书签和单本条目」（`id` 不变、`offset=43`、书签 `[1]`、单本）「目标来源已在架时提示冲突，保留当前详情和目录」「换源自动查找失败提示并可重试，无结果后不再重复查找」「窄屏大字下在架书换源，成功反馈保留进度且不溢出」；`reader_persistence_test.dart`「换源写入失败时回滚书架与磁盘，重启后仍为旧来源」「切源目标命中真实 04 样本时拒绝，书架来源与进度书签保持并可重启」；`reader_controller_test.dart`（换源/进度/书签保存） |
| t-source-switch-read | 切源后进入阅读器读新源正文 | 直接 | `reader_shell_switch_source_test.dart`「壳层在架换源：阅读器内换源后正文更新，章节、书签与单本条目保留」（shell 详情点「继续阅读」→ 阅读页正文来自白鹭书屋、无松窗书房正文；「第 2/3 章」保持、书签 `[1]` 保留、无「放入书架」、`chapterRequests.last` 为二源第 1 章）；默认分页模式「默认分页模式：真实 UI 翻到非首页后换源、回书架并重开，仍停在同一章同一非首页」（翻到非首页换源后仍停同一章同一非首页，`charOffset` 与页码标签保持，正文来自白鹭书屋，回书架重开一致） |

### 3.7 flow-duplicate-add（直接 2）

| transition | 原型动作（准确起止） | 判定 | Flutter 用例 / 断言 |
| --- | --- | --- | --- |
| t-dup-add-guard | VIEW-DETAIL→VIEW-DETAIL｜已在架书再点加入/核对按钮状态 | 直接 | `book_detail_page_test.dart`「在架时主入口显示已在书架且不可重复加入，移除入口仍可用」；`reader_tuku_flow_test.dart`（离线回放「放入书架」被拦截且书架/仓库不变）；`reader_persistence_test.dart`「加入书架写入失败时回滚内存与磁盘，重启后不出现半状态」 |
| t-dup-add-reader-sync | VIEW-READER→VIEW-READER｜阅读器中核对/隐藏重复加入入口 | 直接 | `reader_controls_flow_test.dart`「已在架：阅读页不显示加入入口，阅读并返回书架后书架仍只一条且进度保留」；`image_reader_page_test.dart`「真实 04 元数据离线路径禁入架…」；`reader_tuku_flow_test.dart`（离线回放图文试读为「退出试读？」两按钮确认框，仅「再读一会儿」「放弃并返回」，无「加入并返回」「暂不加入，返回」「把这本书留在书架？」） |

### 3.8 flow-import-same-url-update（直接 7 / 替代 1）

| transition | 原型动作（准确起止） | 判定 | Flutter 用例 / 断言 |
| --- | --- | --- | --- |
| t-import-open | VIEW-SOURCES→VIEW-IMPORT｜点书源页/顶栏 `data-action="import"` | 直接 | `reader_shell_sources_flow_test.dart`「复用已有源去搜书/去逛逛；导入窗口复用已有源，预览后取消不写入」（书源页「导入书源」→对话框复已有源，可「再导入一个」）「同址更新保留本地设置；混合批次…」（书源页导入 02）；`reader_tuku_flow_test.dart`（空书架「添加书源」）；`add_source_dialog_test.dart`「复用已有源…」「已保存列表读取失败后重试成功恢复可操作状态」 |
| t-import-read-file | VIEW-IMPORT→VIEW-IMPORT｜选文件读取，超 2MB/读取失败提示 | 直接 | `source_import_preview_test.dart`「previewFromFile 解析 UTF-8 文本、容器字段与元数据提取，支持数组与单对象」「文件超限拒绝：1.5MB 二进制被拒绝且不读取文件字节」「有效 UTF-8 超过 2MB 被拒绝，不读取文件字节」；`add_source_dialog_test.dart`（粘贴输入与空内容/非法 JSON 提示）；Flutter 文件读取走 `previewFromFile`，弹窗内以粘贴为主 |
| t-import-parse-single | VIEW-IMPORT→VIEW-IMPORT｜`#confirm-import` 解析 01，预览新增/能力 | 直接 | `source_import_preview_test.dart`「fixture 01：新增、规范化 URL、能力与展示字段、默认勾选且不写仓库」「fixture 03：能力判定与空名称态（空名称按 Legado 口径仍为新增）」「混合状态与输入顺序：按原始地址+名称判重，无冲突状态」「同址异名与同批重复条目分别规划独立 sourceKey」；`add_source_dialog_test.dart`「文本框为空时可从文件预览，确认写入后进入搜索」「原粘贴入口仍可导入 JSON 并选中新增书源」；`reader_shell_sources_flow_test.dart`「同址更新…」；`reader_tuku_flow_test.dart`（「识别并预览」） |
| t-import-apply-new | VIEW-IMPORT→VIEW-SOURCES｜`data-action="apply-import"` 保存新增 | 直接 | `reader_shell_sources_flow_test.dart`「同址更新保留本地设置；混合批次…」（03 旧口径快照：新增 3 / 无效 1 → 弹窗精确提示「成功导入 3 个书源，另有 1 个未通过校验。」→仓库 4 条、缺名项未写入、无重复；新口径下缺名项为 warning 仍新增可导入，待测试同步）「真实 ReaderApp 壳层：同址替换导入 02 后…」（首轮 01 新增 1 条 → 弹窗「成功导入 1 个书源。」）；`reader_tuku_flow_test.dart`（「保存所选书源」→仓库 1 条含 `extra.offlineSample`）；`add_source_dialog_test.dart`「确认成功但入架 0 时通知书源提交一次并返回 0」「同一弹窗多轮导入只回传实际累计入架数量」；`source_import_service_test.dart`「空地址与空名称按 Legado 全量口径仍可导入，字段取值错误才提示校验失败」「整包导入同址异名互不覆盖，重复导入同一包不产生多份」 |
| t-import-parse-update | 再导入 02 解析同址可更新/保留本地设置 | 直接 | `add_source_dialog_test.dart`「链接生成预览，显式选中已有项并取消保留可替换本地配置」「同址异名导入按新增保存并保留原书源」；`source_import_preview_test.dart`「重复导入：已有同址同时间默认不勾选；确认不产生重复条目」「同原文同名批内重复条目落盘后再次导入逐条配对为已存在」「保留本地名称/分组/开关：verify 开关取交集、时间取较新」「不保留本地时采用新值（名称/分组/开关/时间）」；`reader_shell_sources_flow_test.dart`「同址更新保留本地设置…」（02→「可更新 1」「保留本地名称、分组及搜索 / 发现开关」默认勾选；测试宿主，非完整 ReaderApp）「真实 ReaderApp 壳层：同址替换导入 02 后…」（02 预览「可更新 1」、保留勾选默认勾选后手动取消） |
| t-import-apply-update | 预览中保持/取消保留设置→`apply-import` 替换 | 直接 | **保留勾选分支（测试宿主，非完整 ReaderApp）**：`reader_shell_sources_flow_test.dart`「同址更新保留本地设置…」（默认保留勾选保存后弹窗精确提示「成功更新 1 个。」、无「已加入」、`books` 空；仓库 1 条：留白书局/随笔/`enabled=true`/`enabledExplore=false`/`lastUpdateTime=1735000000000`）；**取消保留分支（完整 ReaderApp）**：`reader_shell_sources_flow_test.dart`「真实 ReaderApp 壳层：同址替换导入 02 后统计提示、管理页与发现页刷新新配置且仅一份、0 请求」（默认勾选保留→手动取消→保存后弹窗精确提示「成功更新 1 个。」；仓库仅 1 份：留白书局/「旧书」/`enabled=false`/`enabledExplore=true`/`lastUpdateTime=1735000000000`；管理页「显示 1 / 1 个书源」「文本 · 已停用 · 尚未连接」、搜索开关 false、发现开关 true；发现页「1 / 1 个发现书源」；0 请求、书架空）；提示统计仅在导入弹窗 `_ImportSummaryBox` 断言，无额外壳层 SnackBar 要求；`source_import_preview_test.dart`「保留本地时新源能力缺失会关闭对应开关」「保留本地名称/分组/开关：verify 开关取交集、时间取较新」「不保留本地时采用新值（名称/分组/开关/时间）」；`source_import_service_test.dart`（更新计数与通知） |
| t-import-back | VIEW-IMPORT→VIEW-IMPORT｜点 `data-action="import-back"`「重新选择」 | 替代 | Flutter 以「返回输入」保留已粘贴内容与阶段状态，不清空输入：`add_source_dialog_test.dart`「返回输入保留已粘贴内容与阶段状态，重新预览可更换选中书源」「回到输入会恢复列表并回到顶部」；`reader_shell_sources_flow_test.dart`（关闭对话框后 `recorder.lastAddedCount=0`、仓库不变） |
| t-import-error | 空/非法 JSON/非 http(s)/带凭证/超 100 项报错 | 直接 | 全量导入口径：空内容/非法 JSON/非数组/超 100 项整体报错不做部分保存；`bookSourceUrl` 非 http(s)/带凭证、`bookSourceName` 为空只给 warning 仍按新增可导入（旧口径「非法地址整批报错、缺名拒绝」已取消）：`source_import_preview_test.dart`「空/非法输入与体积上限」「非法地址不抛异常，回退返回去空白后的原文」「根地址补尾斜杠并规范化主机与协议」；`add_source_dialog_test.dart`「文本框为空时可从文件预览，确认写入后进入搜索」「文件读取或导入失败时给出友好提示且可重试，不泄露路径与堆栈」 |

### 3.9 flow-import-mixed-static（直接 2 / 替代 3）

| transition | 原型动作（准确起止） | 判定 | Flutter 用例 / 断言 |
| --- | --- | --- | --- |
| t-mixed-preview | 03 混合批次 `#confirm-import` 预览新增/能力 | 替代 | Flutter 逐项判定（新增/无效/可更新/已存在，无冲突状态）；全量导入口径下缺名项为 warning 仍按新增（旧口径「缺名判无效不写入」已取消，hostname 仅作展示名回退不写入）：`source_import_preview_test.dart`「fixture 03：能力判定与空名称态（空名称按 Legado 口径仍为新增）」「混合状态与输入顺序：按原始地址+名称判重，无冲突状态」；`add_source_dialog_test.dart`「五种状态与默认勾选，空选择可恢复，确认只保存选中项」「320×640 大字号下预览摘要按完整类别换行且底部按钮可操作」；`reader_shell_sources_flow_test.dart`「同址更新保留本地设置；混合批次加入书架 0 本的生命周期跨页刷新」（03 旧口径快照：新增 3 / 无效 1，待同步） |
| t-mixed-apply | 预览勾选→`apply-import` 保存外部记录 | 直接 | `reader_shell_sources_flow_test.dart`「同址更新保留本地设置；混合批次加入书架 0 本的生命周期跨页刷新」（03 旧口径快照：保存后弹窗精确提示「成功导入 3 个书源，另有 1 个未通过校验。」、`books` 空、仓库 4 条、缺名项未写入、无重复；新口径下缺名项为 warning 仍新增可导入，待测试同步）「真实 ReaderApp 壳层：静态外部源批次导入落库…」（同样断言旧口径「成功导入 3 个书源，另有 1 个未通过校验。」）；`book_sources_page_test.dart`「静态外部源窄屏标示尚未连接且不误标示例，普通源与能力保持原样」「外部刷新保留筛选与分组，已删除项从多选计数和批量操作剔除」；`add_source_dialog_test.dart`「确认成功但入架 0 时通知书源提交一次并返回 0」 |
| t-mixed-search-limit | 外部源 `data-search-source`→搜书只计入「外部源仅静态记录」不生成结果 | 直接 | `book_search_scope_test.dart`「混合静态源只查真实源，错误分母按真实源计算」「仅静态范围不请求真实源，空态提示后可切到全部参与源」「全部参与源均为静态时同样不请求并给出外部空态」「静态源开关关闭时按普通源搜索并展示结果」「searchBookSources 在静态源旗标启用时跳过静态外部源」；`book_search_page_test.dart`「单源初始范围、加载去动效、错误重试及零结果保留关键词」 |
| t-mixed-discover-limit | 仅发现外部源 `data-browse-source`/发现入口「全部」 | 替代 | Flutter 用静态外部分类提示，不联网、不生成书：`discover_page_test.dart`「静态外部开关默认关闭，保留域名书源仍按联网书单处理」「外部静态源展示静态分类但不联网，可返回并在宽窄屏切换其它源」（提示「入口已记录，尚未连接书源」，请求为空）；`discover_page_test.dart`「04 真实回放：状态地区题材可用，地址规范一致，分页保留选择且零请求」 |
| t-mixed-invalid-batch | 混合批次任一项格式错误整批拒绝 | 替代 | Flutter 逐项判定：无效项（非对象/校验 error 如类型越界）计入「无效」不阻断有效项；全量导入口径下 `bookSourceUrl` 非 http(s)/带凭证、`bookSourceName` 为空仅 warning，仍为新增可导入（旧口径「缺名无效」已取消）：`source_import_preview_test.dart`「混合状态与输入顺序：按原始地址+名称判重，无冲突状态」「空/非法输入与体积上限」「fixture 03：能力判定与空名称态（空名称按 Legado 口径仍为新增）」；`reader_shell_sources_flow_test.dart`「同址更新…」（03 旧口径快照：新增 3 / 无效 1，待同步）；`source_import_service_test.dart`（失败计数与不通知） |

### 3.10 flow-no-result-recovery（直接 2 / 替代 4）

| transition | 原型动作（准确起止） | 判定 | Flutter 用例 / 断言 |
| --- | --- | --- | --- |
| t-search-empty-reset | VIEW-SEARCH→VIEW-SEARCH｜无匹配→点 `data-action="reset-search-scope"` | 直接 | `book_search_scope_test.dart`「调整范围返回后清除已过期的范围重置提示」「点击空态「搜索全部参与源」恢复全部范围、关键词与可见结果」「仅静态范围不请求真实源，空态提示后可切到全部参与源」「调整范围返回时真实失效仍提示，下一轮返回后再清除」；`book_search_page_test.dart`「没有找到匹配的书」与零结果保留关键词 |
| t-search-no-source | VIEW-SEARCH→VIEW-IMPORT｜无参与源→点 `data-action="sample-import"` | 替代 | Flutter 入口改为「管理书源」，无内置示例源：`book_search_page_test.dart`「没有参与源时可进入书源管理，返回后更新搜索范围」（回调后「1 个书源参与搜书」并请求成功） |
| t-discover-filter-empty | VIEW-DISCOVER→VIEW-DISCOVER｜无匹配书源→点 `data-action="clear-discover-filter"` | 直接 | `discover_page_test.dart`「目录无源时可打开管理，有源无匹配时可清除筛选」（「没有匹配的书源」→清除筛选恢复「文学」且输入框清空） |
| t-discover-no-source | VIEW-DISCOVER→VIEW-IMPORT｜无发现源→点 `data-action="sample-import"` | 替代 | Flutter 无内置示例源，空态提供「管理书源」回调：`discover_page_test.dart`「目录无源时可打开管理，有源无匹配时可清除筛选」（空仓库→「还没有可展示的发现书源」）；`reader_shell_navigation_test.dart`（关发现后空态）；`discover_page_test.dart`「外部静态源展示静态分类但不联网…」（空仓库+静态开关） |
| t-list-filter-empty | VIEW-LIST→VIEW-LIST｜书单 0 结果→点 `data-action="clear-result-filter"` | 替代 | Flutter 筛选为「在架筛选/题材/状态」，空态按钮为「清除书单筛选」：`category_book_list_test.dart`「在架筛选保留榜单名次，空筛选可清除并继续追加」「列表解析无匹配显示空态，字段解析失败走重试」；`discover_page_test.dart`「目录重试保留指定书源，书单重试保留分类并能从空态返回」 |
| t-discover-external-empty | VIEW-LIST→VIEW-IMPORT｜外部静态入口无书→点 `data-action="sample-import"` | 替代 | Flutter 展示「入口已记录，尚未连接书源」，无内置示例源导入按钮：`discover_page_test.dart`「外部静态源展示静态分类但不联网，可返回并在宽窄屏切换其它源」；`discover_page_test.dart`「静态外部开关默认关闭，保留域名书源仍按联网书单处理」 |

### 3.11 flow-viewport-switch（直接 3 / 替代 3 / 无 6）

| transition | 原型动作（准确起止） | 判定 | Flutter 用例 / 断言 |
| --- | --- | --- | --- |
| t-viewport-mobile-results | VIEW-DISCOVER→VIEW-LIST｜容器内容盒宽 C ≤760 点入口 `chooseEntry` | 直接 | `discover_page_test.dart`「内容宽度 760 两侧切换单栏和双栏，保留当前书单」（820 宽 C=760 单栏：点「人文」→书单显示、目录隐藏、「书源目录」出现）；`reader_tuku_flow_test.dart`（390×844 手机真实 App 进书单、翻到第 2 页、返回同书单第 2 页） |
| t-viewport-mobile-back | VIEW-LIST→VIEW-DISCOVER｜C ≤760 点 `.results-back`「书源目录」/C >760 面包屑「发现」 | 直接 | `discover_page_test.dart` 同上（点「书源目录」→目录恢复、无 CategoryBookList；821 宽双栏时目录与书单并存）；`reader_shell_navigation_test.dart`（书源目录返回保留筛选与展开状态、焦点回「人文」）；`reader_tuku_flow_test.dart`（详情返回同一书单第 2 页） |
| t-viewport-desktop-split | VIEW-LIST→VIEW-LIST｜容器内容盒宽 C >760 双栏/权重布局 | 直接 | `discover_page_test.dart`「内容宽度 760 两侧切换单栏和双栏，保留当前书单」「宽版按分类布局权重排版，窄版入口三列且分组项独占一行」「双栏重复激活已选分类聚焦已有结果，不重拉、不丢页码和滚动」「图库分类选择器键盘切换后焦点留在选中按钮，指针切换不抢焦点」；`modu_responsive_test.dart`（599/600、1.8 倍字号、紧凑横屏与 320 窄屏） |
| t-sidebar-hand-toggle | VIEW-SHELF→VIEW-SHELF｜`#navigation-settings` 的 `button[data-hand]` / `[data-action="toggle-hand"]` 切换左右手 | 无 | Flutter 已实现左右手对话框与栏位镜像（`sidebar_navigation.dart` 的 `SidebarSurface(hand:)`、`showSidebarHandDialog`），新增 `reader_shell_responsive_test.dart`「右手模式：侧栏贴右缘、正文让位镜像，切回左手后复位」（232px 侧栏贴右、正文让出右侧、切回左手复位），但本轮无该用例的执行记录，不计入覆盖 |
| t-sidebar-toggle-expand | VIEW-SHELF→VIEW-SHELF｜桌面 ≥1200 点 `#sidebar-toggle` 在 232px 图文侧栏与 80px 图标栏之间收展；<1200 同一 click 委托改由 `#menu`（顶栏菜单）、`#handle`（边缘把手）与 `#close`（抽屉内「收起」）呼出与收起悬浮抽屉 | 无 | Flutter 已实现 `ModuSidebarFrame._setExpanded()`（220/260 ms、`kSidebarMotionCurve`）与悬浮抽屉呼出 / 收起；`sidebar_overlay_test.dart` 12 条覆盖抽屉开关，但无定向收展 transition 用例名确证；不计入覆盖 |
| t-sidebar-flyout-group | VIEW-SHELF→VIEW-DISCOVER｜悬停/键盘打开 `#sidebar-flyout` 选二级分组 | 无 | Flutter 未实现悬浮二级导航（`sidebar_navigation.dart` 无 flyout 组与 `SidebarNavGroup` 之外的悬停面板），也无对应用例；不计入覆盖 |
| t-sidebar-gesture | VIEW-SHELF→VIEW-SHELF｜<1200 悬浮抽屉下用触控 / 笔横滑：内容区任意位置横向滑动呼出（主入口，仅非阅读页启用）、抽屉上反向滑动收起、从边缘 `#handle` 向内拖动；桌面 ≥1200 不启用手势 | 无 | Flutter 已实现 `_onDragStart/_onDragUpdate/_onDragEnd`（36px 位移或 0.35px/ms 速度、5px 抖动过滤、约 80ms 采样）；`sidebar_overlay_test.dart` 12 条覆盖中间横滑呼出与反向滑动收起，但本轮无定向手势 transition 用例名确证；不计入覆盖 |
| t-sidebar-escape-veil | VIEW-SHELF→VIEW-SHELF｜<1200 展开态点抽屉内「收起」`#close`、抽屉上反向横滑、选中任一导航项，或无 dialog 且阅读器隐藏时按 Escape；点 `#sidebar-veil` 不关闭抽屉，仅隔离背景 | 无 | Flutter 手机 / 平板为 0 占位悬浮抽屉（`sidebar_navigation.dart` 零占位、遮罩、把手与 `inert`），Esc 与「收起」/ 反向滑动关闭由 `sidebar_overlay_test.dart` 12 条断言；本轮未按 transition 取得定向通过记录，不计入覆盖 |
| t-sidebar-breakpoint-keep | VIEW-SOURCES→VIEW-SOURCES｜1199↔1200 边界改变视口宽度（`sidebarDesktop` media query 触发 `syncSidebarForViewport()`）；手机 599↔600 同属 <1200 悬浮抽屉，不再切换形态 | 无 | 跨断点保留 State 由 `reader_shell_responsive_test.dart`「599/600 边界保留同一 State…」「1199/1200 边界保留同一 State…」确证（已计入 t-viewport-phone-nav / t-viewport-tablet-rail），侧栏按 `SidebarTier` 档位重置本身无用例名；不计入覆盖 |
| t-viewport-phone-nav | VIEW-DISCOVER→VIEW-SHELF｜<1200 视口（手机 ≤599 与平板 600–1199 共用悬浮抽屉）点顶栏菜单 `#menu` 或边缘把手 `#handle` 呼出抽屉，再点 `data-nav="shelf"`（选中自动收起）；也可在内容区横向滑动呼出 | 替代 | 原型与 Flutter 现均为三档形态：≤1199（手机与平板）为 0 占位悬浮抽屉（正文满宽、中间横滑 / 顶栏菜单 / 边缘把手呼出、点遮罩不关闭，原 72px / 80px 图标栏已被取代），≥1200 为 232px 常驻完整侧栏，底部标签栏已取消，左右手镜像整套栏位（`kSidebarExpandedWidth=232`；`kSidebarPhoneRailWidth=72`、`kSidebarRailWidth=80` 仅桌面收起与兼容保留）：`reader_shell_responsive_test.dart` 7 条（「599/600 边界保留同一 State、筛选输入与单套导航，并可返回书架」发现与书源管理各一条：跨断点同 State、筛选保留、单套导航、tooltip「书架」可返回；「1199/1200 边界保留同一 State、筛选输入与 80/232 侧栏宽度，并可返回书架」；「右手模式：侧栏贴右缘、正文让位镜像，切回左手后复位」）；`modu_responsive_test.dart`「书架同一 State 跨 360/600 与 1199/1200 切换保留查找词与结果，底栏和 80/232 侧栏对应」（用例名沿用；断言为 360 宽 72px 图标栏、无 `NavigationBar`，600 宽 80px 图标栏）「599/600 边界下紧凑网格网络书显示作者与来源无溢出，跨断点查找状态保留」「大字下书架网格在 320/599/600/1199/1200 切换无溢出且保留作者与来源」「紧凑横屏短高下书架、搜书与详情页无布局错误且主要操作可见」；`shelf_page_test.dart`「空书架引导搜书，手机的发现和书源入口可用」；`reader_shell_navigation_test.dart`「手机图标栏 AI 助手入口：进入显示未接入提示，可切回书架」；单侧栏与无底栏另由 `reader_shell_responsive_test.dart` 右手模式用例断言 |
| t-viewport-tablet-rail | VIEW-SOURCES→VIEW-SOURCES｜600–1199 点边缘 `#handle` 或顶栏 `#menu` 呼出悬浮抽屉，再点 `data-nav="sources"`；也可用 `#close` / 反向横滑 / Esc 收起；≥1200 保留 232px 常驻侧栏与 `#sidebar-toggle` 收展 | 替代 | 原型平板档为 0 占位悬浮抽屉（原 80px 图标栏 `--rail:80px` 已由 sidebar-overlay 取代，抽屉宽 `min(84vw,320px)`，桌面档才展开 232px）；Flutter 同为悬浮抽屉（仅桌面 ≥1200 保留 80/232）：`reader_shell_responsive_test.dart`「1199/1200 边界保留同一 State、筛选输入与 80/232 侧栏宽度，并可返回书架」（发现/书源管理各一条：`ShelfSidebar` 80、>=600 唯一侧栏、状态与筛选保留）「书源管理→书架→书源管理并跨 599→600 保留筛选与启用筛选状态」；`modu_responsive_test.dart`（80/232 侧栏切换）；`shelf_page_test.dart`「1440 桌面 232 侧栏英文副标完整显示，默认字号与大字数下都不截断」「跨视口宽度按工作区选列，切换列表仍保留分组」；`book_sources_page_test.dart`「窄版快捷入口单独一行，跨断点保留筛选和最小触控尺寸」 |
| t-viewport-hash-route | VIEW-SHELF→VIEW-DISCOVER｜浏览器 hash/popstate 路由 | 替代 | Flutter 无浏览器地址栏路由，用 App 内导航与 `initialView`/页面状态替代：`reader_shell_navigation_test.dart`（真实 ReaderApp `initialView` 到 discover / sources，返回保留筛选、展开与焦点）；`reader_shell_responsive_test.dart`「发现→书架→发现往返保留筛选/分组状态，离屏页面不抛 Material 异常」「书源管理→书架→书源管理并跨 599→600 保留筛选与启用筛选状态」（同一 State、输入控制器、筛选/分组/启用筛选保留）；`book_search_scope_test.dart`「旧的书源读取晚返回不覆盖新范围与提示」；无浏览器前进后退用例 |

## 4. 12 个 CASE 到 Flutter 用例映射

| CASE | flow | 主要 Flutter 用例（真实名称）与状态 |
| --- | --- | --- |
| CASE-CATALOG-BROWSE | flow-catalog-browse | `discover_page_test.dart` 20 条（目录展开筛选、图库状态地区题材、760 单双栏「内容宽度 760 两侧切换单栏和双栏，保留当前书单」、权重「宽版按分类布局权重排版，窄版入口三列且分组项独占一行」、「双栏重复激活已选分类聚焦已有结果，不重拉、不丢页码和滚动」、「图库分类选择器键盘切换后焦点留在选中按钮，指针切换不抢焦点」、「桌面分类 chip 实际命中高度达到 44，边缘命中可点」、「显式跳转序号重选同源并消费一次，普通重建与刷新保留手动选择」、「写库更新已有源后显式跳转使用最新发现配置」、重试空态；「04 真实回放：状态地区题材可用，地址规范一致，分页保留选择且零请求」130 个组合与 虚构示例书源地址 `https://source.example/catalog/fictional-entry/` 往返；「图库地址按源解析保留协议查询编码，普通文本源不显示图库地址」「普通文本源不显示图库地址，模板查询与编码保持不变」）；`category_book_list_test.dart` 7 条（排名/筛选/追加/末页/重复激活与选择器键盘）；`reader_shell_navigation_test.dart`「书架→发现→展开书源进入分类→书源目录返回：筛选词、展开状态与分类焦点保留」；`reader_tuku_flow_test.dart`（真实 ReaderApp：看分类→筛选 示例栏目甲/示例栏目乙/示例栏目丙→第 2 页→详情→返回同一书单第 2 页，滚动恢复误差 ≤0.5）。更早三文件合跑 25 条为测试条数（不是 25 种组合）；130 为组合总数，代表性筛选动作有测试。剩余：原型 facet/按钮分页为 Flutter 适配（替代）。 |
| CASE-CROSS-SOURCE-SEARCH | flow-cross-source-search | `reader_shell_navigation_test.dart`「书架→搜书→详情→指定章节试读：系统返回取消与放弃、点退出放弃均清试读且不入架，原路返回搜书保留查询与页码」「书架→搜书→详情→第二章试读→加入并返回：详情与书架入架，重开应用续读第二章并能返回书架」（同作者数据：5 部作品 · 5 个候选来源→第 2/2 页→详情→返回保留查询/范围/页码）；`book_search_page_test.dart`（归并去重、范围、加载/错误重试、分页焦点、零结果）；`book_search_scope_test.dart`（范围失效、静态外部、空态恢复、60 字校验、并发/顺序）；`shelf_page_test.dart`（Ctrl+K/⌘K 外部搜书回调）；`reader_shell_responsive_test.dart`「桌面 Ctrl+K 在真实壳层打开搜书、提交查询并返回书架」（windows 1440×900 真实 ReaderApp：Ctrl+K→搜书页、提交「雾港」请求可搜源并显示「1 部作品 · 1 个候选来源」、tooltip「返回」回书架）；`book_detail_page_test.dart`「搜索进入详情显示本次去重来处数，非搜索入口不显示」。剩余：原型跨源合并/来源标签文案按 Flutter 归并结果适配（非真实跨源网络）。 |
| CASE-INDEPENDENT-SWITCHES | flow-independent-switches | `book_sources_page_test.dart`（独立保存双开关、快捷入口只补对应用途、能力缺失禁用、刷新清错、静态外部源）；`book_search_scope_test.dart`（单源范围）；`book_search_page_test.dart`（停用源过滤）；`discover_page_test.dart`（静态外部源不联网）；`reader_shell_navigation_test.dart`「书架→书源管理切换「开启发现」→发现页刷新：空态与恢复可展示书源」；`reader_shell_sources_flow_test.dart`「关闭已有源的发现开关后：发现页不再出现，仍可全量与单源搜索」；`discover_page_test.dart`「未配置发现的空态文案与读屏语义完整，可打开管理」（空态标题「还没有可展示的发现书源」+ 说明 + live region 语义 +「管理书源」）。剩余：无字面「未配置发现」独立文案，以空态行为表达（Flutter 适配）。 |
| CASE-REUSE-EXISTING-SOURCE | flow-reuse-existing-source | `add_source_dialog_test.dart`（复用已有源聚焦、停用过滤、空态、同址更新、返回输入、确认成功/失败；「复用 04 图库漫画可搜可看分类，但加入书架被拦截且无写入」）；`source_import_preview_test.dart`（逐项预览、保留本地设置）；`source_import_service_test.dart`；`reader_shell_sources_flow_test.dart` 7 条全过（前 3 条为页面联动测试宿主，后 4 条为真实 ReaderApp 壳层）：「复用已有源去搜书/去逛逛；导入窗口复用已有源，预览后取消不写入」「真实 ReaderApp 壳层：同一已启用书源再次去逛逛应切回并进入该源范围的搜书页」（甲→乙→回甲「去逛逛」切回甲源发现页；发现页甲源面板「在这个书源里搜书」→ `BookSearchPage` scope `source:$alphaUrl` 并返回发现页）；`discover_page_test.dart`「显式跳转序号重选同源并消费一次，普通重建与刷新保留手动选择」「写库更新已有源后显式跳转使用最新发现配置」（同源重复跳转复用已有源不重读仓库）；`reader_tuku_flow_test.dart`（看分类）。剩余：内置示例源入口按 Flutter 规则替代（§5.1）、t-reuse-sample-* 属替代。 |
| CASE-TRIAL-READ-DISCARD | flow-trial-read | `reader_shell_navigation_test.dart`「书架→搜书→详情→指定章节试读：系统返回取消与放弃、点退出放弃均清试读且不入架，原路返回搜书保留查询与页码」（文本阅读：系统返回取消/放弃、点退出放弃三种路径均清试读与书签、未入架、原路回搜书保留查询与第 2/2 页）；`reader_controls_flow_test.dart`「文字试读：系统返回选「再读一会儿」保留位置，点返回暂不加入清除试读且书架进度书签不落库」（文字试读翻到第 2 章加临时书签→系统返回选「再读一会儿」保留位置→再返回点「暂不加入，返回」清除试读→重启同 storage 无落库）；`reader_tuku_flow_test.dart`（详情→目录→第 1 话图文→返回两按钮确认框「退出试读？」→点「放弃并返回」→回详情→返回同一书单第 2 页，0 HTTP/JS/HttpClient）；`image_reader_page_test.dart`「离线图文试读可继续读或放弃并返回来处」（两按钮：无「加入并返回」「暂不加入，返回」「把这本书留在书架？」，有「退出试读？」「再读一会儿」「放弃并返回」）「真实 04 空章变体在回放中提示并返回目录」；`book_detail_page_test.dart`「从第二章试读，放弃与改源后入架分别保留预期状态」；`reader_state_wave23_test.dart` / `reader_persistence_test.dart`（放弃后迟到进度与书签不落盘）。 |
| CASE-TRIAL-READ-ADD | flow-trial-read | `reader_shell_navigation_test.dart`「书架→搜书→详情→第二章试读→加入并返回：详情与书架入架，重开应用续读第二章并能返回书架」（加入并返回→详情「已在书架」「继续阅读」→重开续读第二章→返回书架 33%）「试读书：阅读器→详情→选另一章返回即跳到所选章并保留试读；加入并返回后入架进度为所选章」（加入并返回后入架进度 `chapterIndex=2`）；`image_reader_page_test.dart`「文字试读从所选章开始，加入书架后保留进度和书签」「真实 04 元数据离线路径禁入架，仅注释、同址正式路径与无元数据不误伤」；`book_detail_page_test.dart`「从第二章试读，放弃与改源后入架分别保留预期状态」「离线回放作品拦截加入书架并提示，窄屏大字仍可阅读」；`reader_persistence_test.dart`「离线回放样本入架与换源收敛（真实 04 夹具）」5 条（`addBook`/`commitAddToShelf` 拒绝、试读转正拒绝但试读保留、切源拒绝、重启无残留）及加入/回滚/重启用例；`add_source_dialog_test.dart`「复用 04 图库漫画可搜可看分类，但加入书架被拦截且无写入」；`reader_controls_flow_test.dart`「已在架：阅读页不显示加入入口，阅读并返回书架后书架仍只一条且进度保留」。 |
| CASE-SOURCE-SWITCH-PRESERVE | flow-source-switch | `reader_shell_switch_source_test.dart`「壳层在架换源：阅读器内换源后正文更新，章节、书签与单本条目保留」（滚动模式、偏移 43：阅读器内换源→正文来自白鹭书屋、第 2/3 章保持、书签 [1] 保留、单本条目与 id 不变）；`book_detail_page_test.dart`（打开换源面板、自动查找其它来源、冲突保留当前详情、保留旧 id/偏移/书签/单本条目、失败重试、窄屏大字）；`reader_persistence_test.dart`「换源写入失败时回滚书架与磁盘，重启后仍为旧来源」「切源目标命中真实 04 样本时拒绝，书架来源与进度书签保持并可重启」「试读换源目标命中真实 04 样本时拒绝且试读保持原来源」；`reader_controller_test.dart`；`reader_shell_switch_source_test.dart`「默认分页模式：真实 UI 翻到非首页后换源、回书架并重开，仍停在同一章同一非首页」（两模式均过：非首页换源重开同一章同一非首页，滚动偏移 43）。 |
| CASE-DUPLICATE-ADD | flow-duplicate-add | `reader_controls_flow_test.dart`「已在架：阅读页不显示加入入口，阅读并返回书架后书架仍只一条且进度保留」；`book_detail_page_test.dart`「在架时主入口显示已在书架且不可重复加入，移除入口仍可用」；`reader_tuku_flow_test.dart`（离线回放「放入书架」被拦截、书架/仓库不变）；`reader_persistence_test.dart`「离线回放样本入架与换源收敛（真实 04 夹具）」组（`addBook`/`commitAddToShelf`/试读转正/切源均拒绝且重启无污染）；`book_result_row_test.dart`（在架状态）；`shelf_page_test.dart`（书架移除确认）；`add_source_dialog_test.dart`「复用 04 图库漫画可搜可看分类，但加入书架被拦截且无写入」。 |
| CASE-IMPORT-UPDATE-SAME-URL | flow-import-same-url-update | `add_source_dialog_test.dart`（同址更新/新导入/保留设置/返回输入/失败事务；「复用 04 图库漫画可搜可看分类，但加入书架被拦截且无写入」）；`source_import_preview_test.dart`；`source_import_service_test.dart`；`reader_shell_sources_flow_test.dart` 7 条全过：「同址更新保留本地设置；混合批次加入书架 0 本的生命周期跨页刷新」（测试宿主，非完整 ReaderApp：02 默认保留勾选→保存弹窗精确提示「成功更新 1 个。」→仓库 1 条、时间/开关保持本地设置）「真实 ReaderApp 壳层：同址替换导入 02 后统计提示、管理页与发现页刷新新配置且仅一份、0 请求」（完整 ReaderApp：01 空书架导入显示「成功导入 1 个书源。」→02 默认勾选保留后手动取消→「成功更新 1 个。」；仓库仅 1 份「旧书」/停用搜索/开启发现，管理页与发现页即时刷新，0 请求、空书架）；提示统计仅在导入弹窗 `_ImportSummaryBox` 断言，无额外壳层 SnackBar 要求；`reader_tuku_flow_test.dart`（空书架导入 04）。t-import-back 为 Flutter 适配（替代）。 |
| CASE-IMPORT-MIXED-STATIC | flow-import-mixed-static | `source_import_preview_test.dart`（03 逐项新增/无效/可更新/已存在）；`add_source_dialog_test.dart`（混合状态/输入顺序/确认成功 0 本入架）；`reader_shell_sources_flow_test.dart` 7 条全过：「同址更新保留本地设置；混合批次加入书架 0 本的生命周期跨页刷新」（03 旧口径快照：新增 3、无效 1→弹窗精确提示「成功导入 3 个书源，另有 1 个未通过校验。」→仓库 4 条、缺名项未写入）「真实 ReaderApp 壳层：静态外部源批次导入落库，书架 0 本、不伪造书目、0 出站请求」（同样断言 03 精确提示）「真实 ReaderApp 壳层：普通源与静态外部源并存，搜书与发现只请求普通源」；`book_sources_page_test.dart`「静态外部源窄屏标示尚未连接且不误标示例，普通源与能力保持原样」；`discover_page_test.dart`（静态外部源不联网）；`book_search_scope_test.dart`（静态外部仅计数、不发请求）。导入统计仅在弹窗 `_ImportSummaryBox` 显示，无额外壳层 SnackBar 要求。 |
| CASE-NO-RESULT-RECOVERY | flow-no-result-recovery | `book_search_scope_test.dart`（空态点击「搜索全部参与源」恢复全部与关键词、静态范围空态、失效范围提示）；`book_search_page_test.dart`（没有参与源→管理书源、零结果保留关键词、失败重试）；`discover_page_test.dart`（无匹配清除筛选、无源管理回调）；`category_book_list_test.dart`（在架筛选空态与清除、追加错误重试）；`shelf_page_test.dart`「书源多分组与阅读状态交叉筛选，空态可以清除筛选」。剩余：示例源入口为替代（无内置示例源）。 |
| CASE-VIEWPORT-SWITCH | flow-viewport-switch | `reader_shell_responsive_test.dart` 7 条全过（真实 ReaderApp：599/600 与 1199/1200 边界保留同一 State、筛选输入与单套导航，发现 tab 与书源管理 tab 各两条；发现→书架→发现往返保留筛选/分组状态且无 Material 异常；书源管理→书架→书源管理跨 599→600 保留筛选与启用筛选状态；桌面 Ctrl+K 在真实壳层打开搜书并返回书架）；`discover_page_test.dart`（C≤760 单栏/C>760 双栏、单栏返回、权重、选择器键盘）；`modu_responsive_test.dart`（320 窄屏大字、紧凑横屏、599/600、1.8 倍字号、360/600 与 1199/1200 状态保留、1023/1024 阅读模式）；`shelf_page_test.dart`（按工作区选列、232 侧栏）；`book_sources_page_test.dart`（窄版跨断点）；`reader_tuku_flow_test.dart`（390×844 手机真实流）。原型本轮新增的 6 条侧栏 transition（收展、左右手、悬浮二级导航、手势、Escape 遮罩、跨断点重置）在 Flutter 侧只有实现、无定向用例，计为无；剩余：hash/popstate 无浏览器路由用例（替代）。 |

## 5. 缺口与未验证项

### 5.1 Flutter 适配替代（替代不算缺失）

| 原型行为 | Flutter 替代 | 已核实证据 | 相关 transition / CASE |
| --- | --- | --- | --- |
| 内置示例源 `sample-import`（南窗小集） | 不内置正式示例源；用离线夹具导入 + 内存仓库 + 管理书源入口 | `source_import_preview_test.dart`、`add_source_dialog_test.dart`、`reader_tuku_flow_test.dart`、`discover_page_test.dart`（空态回调） | t-reuse-sample-import、t-reuse-sample-search、t-search-no-source、t-discover-no-source、t-discover-external-empty；CASE-REUSE、CASE-NO-RESULT |
| 浏览器 hash / popstate 路由 | App 内导航 + `initialView`/页面状态；无浏览器前进后退 | `reader_shell_navigation_test.dart`（initialView 与返回状态）、`reader_shell_responsive_test.dart`（发现/书源管理→书架往返保留 State、输入与非默认筛选）、`book_search_scope_test.dart`（迟到结果不覆盖） | t-viewport-hash-route；CASE-VIEWPORT |
| 原生 `<select>` 下拉 | `DropdownButton` / 单选 chip / 列表项 | `discover_page_test.dart`、`book_search_page_test.dart`、`book_search_scope_test.dart`、`book_sources_page_test.dart` | t-list-filter、t-search-scope、t-mixed-search-limit；CASE-CATALOG-BROWSE、CASE-CROSS-SOURCE-SEARCH |
| 书单 facet/option 筛选 + 原型分页按钮 | 状态/地区/题材选择器 + 「下一页」/「加载更多」/滚动追加 | `discover_page_test.dart`、`category_book_list_test.dart`、`reader_tuku_flow_test.dart` | t-list-filter、t-list-next-page、t-list-filter-empty；CASE-CATALOG-BROWSE |
| 混合批次整批拒绝、空名回退 hostname | 预览逐项判定（新增/无效/可更新/已存在，无冲突状态）；全量导入口径下缺名/非法地址仅 warning 仍按新增可导入（旧口径「缺名无效不写入」已取消），hostname 仅作展示名回退不写入；校验 error 项不计入保存 | `source_import_preview_test.dart`、`add_source_dialog_test.dart`、`reader_shell_sources_flow_test.dart` | t-mixed-preview、t-mixed-invalid-batch；CASE-IMPORT-MIXED |
| 「重新选择」清空内容 | 「返回输入」保留已粘贴内容与阶段状态 | `add_source_dialog_test.dart` | t-import-back；CASE-IMPORT-UPDATE |
| 侧栏形态：手机与平板 0 占位悬浮抽屉（≤1199，取消底部标签栏、点遮罩不关闭、Esc 与「收起」/ 反向滑动关闭）、桌面 232px 常驻完整侧栏（≥1200），左右手镜像 | 已按新稿落地（`sidebar_navigation.dart` 的 `ModuSidebarFrame`：手机 / 平板 0 占位悬浮抽屉、桌面 232px，全程无底部 `NavigationBar`，左右手镜像栏位与正文留位）；无底栏断言已写入响应式用例，抽屉行为由 `sidebar_overlay_test.dart` 12 条断言，左右手有「右手模式」用例但未取得本轮通过记录，六条侧栏 transition 仍计「无」，分档计数不变 | `reader_shell_responsive_test.dart`（真实 ReaderApp 599/600、1199/1200 边界保留同一 State 与单套导航、80/232 侧栏；「右手模式：侧栏贴右缘、正文让位镜像，切回左手后复位」）、`modu_responsive_test.dart`（360 宽 72px 图标栏、无 `NavigationBar`）、`shelf_page_test.dart`、`book_sources_page_test.dart`；收展/遮罩/悬浮分组/手势见 `sidebar_navigation.dart`（无定向通过记录） | t-viewport-phone-nav、t-viewport-tablet-rail、t-sidebar-hand-toggle、t-sidebar-toggle-expand、t-sidebar-escape-veil；CASE-VIEWPORT |
| 书单/发现外部静态源「离线演示」文案、导入确认能力摘要 | Flutter 用「入口已记录，尚未连接书源」、按 `bookSourceType` 标签与开关禁用表达；不显示能力摘要 | `discover_page_test.dart`、`book_sources_page_test.dart`、`add_source_dialog_test.dart` | t-mixed-discover-limit、t-switch-capability-disabled；CASE-IMPORT-MIXED |
| 详情未入架主按钮「试读 / 继续试读」 | 主按钮文案改为「阅读 / 继续阅读」，行为仍是内存试读 | `book_detail_page_test.dart`「未入架入口显示阅读，点击行为仍是内存试读」「未入架入口按进度已开始且未完成显示继续阅读，已读完显示阅读」 | t-trial-open-from-detail、t-trial-discard；CASE-TRIAL-READ |
| 发现页无可用源/能力说明中的「未配置发现」提示 | 无字面「未配置发现」独立文案：空态标题「还没有可展示的发现书源」+ 说明「添加带有发现入口的书源，或在书源管理中开启发现。」+ live region 语义 +「管理书源」按钮（「未配置搜索」仅书源页开关旁） | `discover_page_test.dart`「未配置发现的空态文案与读屏语义完整，可打开管理」；`book_sources_page_test.dart`「能力缺失的书源开关保留真实启用状态但禁用」 | t-switch-capability-disabled、t-discover-filter-empty、t-discover-no-source；CASE-INDEPENDENT-SWITCHES、CASE-NO-RESULT-RECOVERY |
| 试读退出确认（确认框按钮集合） | 普通可加入试读三按钮「把这本书留在书架？」（再读一会儿/暂不加入，返回/加入并返回）；不可加入的离线图文两按钮「退出试读？」（此图文试读暂不支持加入书架。/退出后不保留本次阅读位置。/再读一会儿/放弃并返回） | `reader_tuku_flow_test.dart`、`image_reader_page_test.dart`「离线图文试读可继续读或放弃并返回来处」、`reader_shell_navigation_test.dart`、`reader_controls_flow_test.dart` | t-trial-exit-request、t-trial-resume、t-trial-discard、t-trial-add；CASE-TRIAL-READ-DISCARD、CASE-TRIAL-READ-ADD |

### 5.2 人工走查与口径边界

1. **人工走查未完成**：`visual-spec.md` 的四条录屏路线人工走查未执行（未完成，未标为通过）；正式平台 `main()` UI 运行未做。服务/控制器层已在临时数据目录用真实 `AppRuntime.create` 通过 04 离线外部导入、放弃试读与关闭重开验证（网络为拒绝型替身、不能注入规则计数），不计入整库 2550，详见 [walkthroughs.md](walkthroughs.md) §4。原始 04 目录不含 `variants`，原样外贴不能从界面选到空章与坏图；组件已覆盖空态与重试，临时派生样本的壳层实测与人工复现要求见 [walkthroughs.md](walkthroughs.md) 路线 3。
2. **全量与静态结果口径**：全量分析/测试/静态校验已通过（早于第 7 条补测），结果以 [README 验收记录](README.md#阶段成果) 为准；本文不重复数字，也不将静态校验 `validate_flows.py` 通过等同于业务测试通过。
3. **同址更新两条分支的覆盖方式**：同址更新「保留本地设置（默认勾选）」分支由 `reader_shell_sources_flow_test.dart` 第 3 条页面联动测试宿主（非完整 ReaderApp）覆盖；完整 ReaderApp 第 7 条覆盖「默认勾选后手动取消保留→采用 02 新配置」分支，并断言管理与发现即时刷新、0 请求、空书架。
4. **导入统计位置**：统计仅在导入弹窗 `_ImportSummaryBox` 显示并以精确字串断言（「成功导入 1 个书源。」「成功更新 1 个。」「成功导入 3 个书源，另有 1 个未通过校验。」），无额外壳层 SnackBar 要求。
5. **transition 分档**：47 直接 / 0 部分 / 15 Flutter 适配替代 / 6 无（侧栏收展、左右手、悬浮二级导航、手势、Escape 遮罩、跨断点重置）；未完成事项为第 1 条（四条人工走查与正式平台 `main()` UI 走查，服务/控制器层补测不等同人工验收）。

## 6. 维护约定

- 复核以代码中的真实用例名与断言为准，不按测试数量累计；不在正文堆叠重复的批次统计。
- 只有能定位到真实用例名并通过的用例才进入证据列；失败、跳过或仅在补测计划中的用例不计。
- 每次刷新只改本文件（`docs/versions/modu-ui-handoff/flow-coverage.md`），不改原型与其它文档；分表合计须等于 `flows.json` 的 11 flow / 68 transitions / 12 CASE。
- 校验：用临时脚本核对 §0 合计等于各 flow 分表（`flows.json` 68 transitions、12 CASE 全覆盖不重复）、汇总数字一致、所有 Markdown 链接目标存在、无行尾空白、无乱码替换字符。
