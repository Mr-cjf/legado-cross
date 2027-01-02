# 本地诊断 · 审阅记录与逐屏复核（P1-37 / P2-11）

- 审阅时间：2027-01-02 17:49（本地时区），分支 `feat/local-diagnostics`，HEAD `d011410`（`chore: snapshot local work before upstream integration`）。
- 性质：**只读审阅**。本记录只新增本文件，不改业务代码、不改测试、不提交 git；审阅过程未运行 `flutter test` / `flutter analyze`（任务书只要求只读 git 命令 + 静态逐屏对照，本记录不替代 P1-30 的全量验证）。
- 设计稿依据：`docs/design/modu-ui-handoff/local-diagnostics/README.md` 与同目录 `index.html`（离线交互稿，2027-01-02 用户确认版）。

---

## 一、git 审阅记录（P1-37）

### 1.1 只读命令、退出码与输出摘要

| 命令 | 退出码 | 输出摘要 |
| --- | --- | --- |
| `git diff --check` | 0 | 输出为空，无空白/冲突标记问题（仅覆盖已跟踪文件的未暂存修改，不含 untracked） |
| `git status --short` | 0 | 108 行：`M`（已跟踪已修改）77 条，`??`（未跟踪）31 条；无暂存/删除/重命名条目 |
| `git diff --cached --stat` | 0 | 输出为空（暂存区无内容，改动全部未暂存） |
| `git diff --stat` | 0 | `77 files changed, 7532 insertions(+), 1006 deletions(-)` |
| `git diff --numstat -- apps/reader/test/features/reader/settings_data_about_test.dart settings_route_test.dart settings_page_test.dart settings_preferences_test.dart` | 0 | data_about `49 0`；route `47 0`；preferences `221 0`；`settings_page_test.dart` 无条目（未改动） |
| `git diff --no-index`-等未使用；逐文件用 `git diff -- <路径>` | 0 | 见 1.2 逐项判定 |
| `git status --short -- docs/evidence/local-diagnostics` | 0 | 审阅前为空且目录不存在（本记录为唯一新增文件） |

未跟踪路径（`??`）中含日志模块新增文件：`apps/reader/lib/core/logging/`、`apps/reader/lib/features/logs/`、`apps/reader/lib/app/global_error_capture.dart`、`apps/reader/lib/app/logging_bootstrap.dart`、`apps/reader/test/features/logs/` 及 `docs/versions/local-diagnostics/` 等；这些内容不在 `git diff --stat` 统计内。

### 1.2 settings 相关测试改动逐项判定

| 文件 | 增减 | 改动内容 | 是否属「入口行 / 条目数量 / 顺序期望」最小更新 |
| --- | --- | --- | --- |
| `apps/reader/test/features/reader/settings_data_about_test.dart` | +49 / -0 | 仅新增，未改既有断言：<br>① 新用例「未注入 onOpenLogs 时日志与诊断行保留、整行禁用并提示未接入」（新行 232-259）：断言 `logsRowKey` 存在、`logsTop > licensesTop`（开源许可之后）、`当前版本尚未接入本地诊断` 文案、无 `管理本地记录与诊断包`、版本已知时仅许可行有「查看」、点击不触发动作不抛异常；<br>② 新用例「注入 onOpenLogs 后日志与诊断行可点并触发回调」（新行 261-274）：断言 `管理本地记录与诊断包`、无未接入文案、点击计数 1；<br>③ 既有「关于分组返回…透传版本与回调」用例（hunk `@@ -249,12 +293,14 @@`，新行 294 起）追加 `openedLogs` 计数与 `onOpenLogs` 透传断言，原 `aboutRowKey` / `licensesRowKey` / `infoKey` / `sectionKey` / `openedLicenses` 断言原样保留。 | 是（新增入口行自身测试 + 透传断言，未删除或放宽既有关联行为断言） |
| `apps/reader/test/features/reader/settings_route_test.dart` | +47 / -0 | 仅新增，未改既有断言：<br>① 纯函数用例「设置仍为七组且顺序不变（不新增分组）」（hunk `@@ -146,6 +146,53 @@`）：断言 `SettingsGroupId.values` 的 id 序列 `appearance, nav, agent, app, downloadcache, sources, about`；<br>② 「关于组日志与诊断入口注入 onOpenLogs 后可点并触发回调」；<br>③ 「未注入 onOpenLogs 时关于组日志与诊断入口整行禁用」。 | 是（七组顺序守卫 + 入口注入/禁用两态，均为新增） |
| `apps/reader/test/features/reader/settings_page_test.dart` | 0 / 0 | 未修改（`git diff --numstat` 无条目）。既有断言继续生效：:48-57「七组目录顺序固定，来源参数 id 可解析」列出七个 label；:123 `expect(SettingsGroupId.values, hasLength(7))`。 | 不适用（无需同步更新，说明「新增一行、不新增第八组」成立） |
| `apps/reader/test/features/reader/settings_preferences_test.dart` | +221 / -0 | 新增 `group('多角色阅读设置', …)`（hunk `@@ -472,6 +472,227 @@`），涉及 `SettingsAppearanceSection.multiCastGroupKey` / `castTintRowKey` / `castTintSwitchKey` / `speechAutoNextSwitchKey` 等；diff 中无「日志 / 诊断 / logs / Logs」字样。 | 否——与日志入口行无关，属本工作树其他功能（多角色阅读）的测试，本记录不认证其语义 |

实现侧配套改动（供判断「入口行」落地方式）：

- `apps/reader/lib/features/reader/presentation/settings_route.dart`：+6 / -0，仅新增 `SettingsRouteConfig.onOpenLogs` 构造参数（:60）、字段与注释（:125-127）、在 `SettingsGroupId.about` 分组透传（:197）。未改七组枚举。
- `apps/reader/lib/features/reader/presentation/settings_data_about_section.dart`：在 `SettingsAboutSection` 新增 `onOpenLogs` 参数（:383、:401-403）、`logsRowKey`（:417-419）、在「开源许可」行之后追加「日志与诊断」一行（:496-509，含禁用副标题与 `enabled` 语义），并在 `settingsDataAboutSection` 透传（:641、:656）。附带把 `_ActionRow` 改为支持整行禁用（`enabled` 参数与条件 `Semantics`，:673-776），属实现所需的共享行组件扩展，不属于 P1-37 允许的「测试期望最小更新」范围——被授权的只是测试侧，本记录不将实现改动记为豁免。
- `apps/reader/lib/features/reader/presentation/settings_page.dart`：未改动（`settings_page.dart:35-46` 仍为七组，顺序：外观与阅读 → 导航 → Agent 与运行时 → 应用更新 → 阅读下载与缓存 → 书源与数据 → 关于）。

### 1.3 P1-37 判定

**通过（测试侧）。** `git diff apps/reader/test --features/reader/settings_*` 显示只「增」不「改/删」：`settings_data_about_test.dart` 与 `settings_route_test.dart` 全部为新增用例与新增断言（+49/-0、+47/-0），`settings_page_test.dart` 未改动；没有出现放宽既有条数/顺序断言或删除既有行为断言的迹象，符合 `docs/versions/local-diagnostics/acceptance.md:101` 允许的「仅同步更新条目数量/顺序相关期望（并新增入口行自身测试）、不得删除或放宽既有关联行为断言」。`settings_preferences_test.dart` 的 +221 属多角色阅读，不是本项内容。

**范围说明（必须如实记录）**：本次 `git diff --stat` 为 **77 个文件、+7532/-1006**，远超本地诊断模块（如 `discover_page.dart` 1181 行、`reader_page.dart` 1050 行、`mcp_tools.dart` 318 行、`source_operation_log.dart` 208 行等），工作树混有其他功能（多角色阅读、发现页、语音朗读等）改动；本记录只对日志模块相关文件与 settings 测试做判定，不对其余改动做正确性认证。P1-37 的「全量测试」判定仍需独立执行；`acceptance.md:94` 与 `:122` 记录的「全量 `flutter test --no-pub` 多次超时未完成」在本记录中仍然成立（本次未运行）。

---

## 二、逐屏复核记录（P2-11）

对照对象：`docs/design/modu-ui-handoff/local-diagnostics/README.md`（设计说明）与 `index.html`（交互稿：设置/关于 :245-270，日志页 :271-299，ErrorWidget :300-305，启动失败 :306-312，确认层 :315-326，确认行为与反馈 :409-445）。实现只看静态代码，不做设备/浏览器实测（README:33 已注明未实测，本记录沿用该限制）。

| # | 场景 | 设计稿依据 | 实现位置 | 一致 / 偏差 | 阻断 |
| --- | --- | --- | --- | --- | --- |
| 1 | 设置入口（七组目录 + 关于组入口行） | README:11「设置 → 关于 → 日志与诊断」「在开源许可后增加一行，不显示事件内容，不新增第八组」；index.html:245-270（七组列表 :248-254、关于页三行 :261-268） | `settings_page.dart:35-46`（七组顺序不变，未改）；`settings_data_about_section.dart:490-509`（开源许可行之后追加「日志与诊断」，副标题 `管理本地记录与诊断包`，无事件内容）；`settings_route.dart:60/125-127/197`（透传）；`reader_shell.dart:323/334-341` 与 `shelf_page.dart:330/338-346`（生产注入 `openLogsPage`） | 一致。小偏差：设计稿关于页底部提示为「诊断记录默认关闭。你可以随时开启或停止记录。」（index.html:269），实现该组底部仍是既有提示「检查应用更新保留在「应用更新」分组；本组只展示产品、版本与许可信息。」（:510），缺前者。 | 否 |
| 2 | 关于 · 未接入（入口行保留并整行禁用） | README:11「选择「关于 · 未接入」查看未注入回调时的禁用说明」；index.html:217、:392-393（`disabled` + `当前版本尚未接入本地诊断`）、:94-96（禁用行弱化样式） | `settings_data_about_section.dart:503-508`（`onOpenLogs == null` → 副标题 `当前版本尚未接入本地诊断`、`status: ''`、`enabled: false`）；`:692-694` 与 `:760-769`（禁用行不挂 `ModuAction`，标题弱化、无尾部状态/箭头、`Semantics(enabled: false, button: true)`）；调试断言 `:683` `assert(!enabled \|\| onTap != null)`；测试 `settings_data_about_test.dart` 新增用例与 `settings_route_test.dart` 新增未注入用例 | 一致（行保留、禁用、不触发、不崩溃）。偏差：设计稿禁用行仍画尾部箭头（index.html:263-267 的 `.end` 图标不受 disabled 影响），实现禁用时隐藏箭头与状态（:742-755）。 | 否 |
| 3 | 日志页（默认关闭 / 首次为空 / 开关 / 筛选 / 存储摘要 / 空态 / 按钮可用性） | README:12（默认关闭、开启不补录历史、筛选、队列丢弃数、致命筛选无匹配、关闭仅停新增）；index.html:271-299（记录卡 :273-278、存储摘要 :279、级别筛选 :282-283、空态 :286-289、范围说明 :291、按钮 :293-296）、:340-359（渲染逻辑，含 `exportButton.disabled = unsupported \|\| !hasRecords`、`clearButton.disabled = !hasRecords`） | `logs_page.dart:429-538`（组装）；`:540-593`（记录卡 + 开关 + 两段说明文案逐字同 index.html:277）；`:595-619`（存储摘要）；`:644-669` 与 `:122-140`（五级筛选，`all` 不含 debug）；`:671-702`（空态三态：筛选无匹配 / 已开启无记录 / 未开启）；`:704-742`（按钮区，`_canExport`/`_canClear` :277-285）；`:795-908`（事件行仅时间/日期/固定中文释义/事件码/级别徽标）；`logs_page_route.dart:148-194`（读真实快照）、`:349-359`（开关接 `_BootstrapRecordingController`）、`:367-402`（先持久化再启停、失败回滚）；`logging_bootstrap.dart:204-225`（关闭只停新增，不删除已有文件） | 一致（默认关闭、空态文案与 index.html:353-354 一致、筛选只影响列表、关闭不删旧记录）。偏差：① 存储摘要多出「无效丢弃 / 启动前丢弃」两项计数（logs_page.dart:609-615），设计稿只有「队列丢弃 N 条」（index.html:279）；② 计数文案实现为「共 N 条」（:635），设计稿为示例标注「示例 · N 条」；③ 开关为右侧 `Switch`（:571-578），设计稿为整行 `role="switch"` 按钮（index.html:274）；④ 新增加载占位与「本地诊断目录不可用，无法读取诊断记录。」（logs_page_route.dart:283-346），设计稿无此状态。 | 否 |
| 4 | 导出确认 | README:13「先核对普通与异常事件、版本与统计、隐私说明，再取消或确认」；index.html:315-326（弹层）、:416-423（标题/正文/按钮文案） | `logs_page.dart:316-328`（先 `showDialog<bool>` 再 `_runExport`，取消或确认前重新校验 `_canExport`）；`:910-1022`：标题「导出诊断包？」(:927)、正文「将本机全部 N 条记录和统计信息保存为一个 UTF-8 JSON 文件，不限当前筛选级别。」(:934-936)、「普通与异常事件」明细 (:949-961)、「版本与统计」明细 (:964-975)、隐私说明两句 (:981-998)、取消 autofocus (:1003-1008)、确认导出 (:1010-1018)；记录数口径去 debug（`:256-257`） | 一致（三处正文与 index.html:318-323、:416-419 等义/逐字；默认焦点「取消」同 index.html:325 `autofocus`）。偏差仅按钮样式：设计为文本按钮「取消」+ 主色「确认导出」，实现为 `TextButton` + `FilledButton`（非阻断）。导出成功后提示「诊断包已保存。」（:33、:347-355），设计稿该场景为「演示完成…」（index.html:443），属真实流程应有的收尾文案。 | 否 |
| 5 | 保存失败（`EXPORT_FAILED`，可重试） | README:13「选「保存失败」后确认，查看固定错误码，再点导出可重试」；index.html:438-441 | `logs_page.dart:29-30`（`logsExportFailedMessage = '保存失败（EXPORT_FAILED）。请重新选择导出诊断包。'`，与 index.html:441 逐字相同）；`:330-357`（异常/失败归 `failed`，置错误反馈并复位 `_exporting`，不显示路径或系统错误原文，按钮恢复可点 → 可重试）；`logs_page_route.dart:215-239`（`flush → rebuild → saver.save`，`failed/disabled` 映射为 `failed`，`cancelled` 不提示） | 一致 | 否 |
| 6 | 平台禁用说明（能力位非 `available`） | README:23（唯一门禁 `PlatformCapabilities.diagnosticsSave`；macOS `planned` 默认禁用导出、仍可查看/清空；HarmonyOS `unavailable` 不启用导出与本地落盘；`unknown` 同样禁用）；index.html:292（固定提示）、:355-357（`exportButton.disabled = unsupported \|\| !hasRecords`） | `logs_page.dart:24-26`（`logsExportUnsupportedMessage`，与 index.html:292 文本逐字相同）；`:272-275`（`_exportSupported` 只读 `capabilities.diagnosticsSave.isAvailable`）；`:277-282`（不支持 → 导出按钮禁用）；`:284-285`（清空不读导出能力位，仍可用）；`:484-502`（说明块位于范围说明与按钮区之间，同 index.html:291-295 顺序）；`platform_capabilities.dart:141-148`（android/ios/windows/linux `available`、macos `planned`、ohos/unknown `unavailable`）；`log_export_saver.dart:119-122`（保存器同读 `diagnosticsSave`，无平台名旁路） | 一致（唯一门禁、文案、位置、清空不受导出限制）。偏差（登记）：HarmonyOS 实机无 `path_provider` 适配时 `logs_page_route.dart:148-159` 会落 `_unavailable`，整页显示「本地诊断目录不可用，无法读取诊断记录。」（:313-328）而不是「日志页 + 平台说明条」；README:23 已写明「本地落盘另依赖 `getApplicationSupportDirectory()` 可用，不可用时按 OFF 行为运行」，属允许的降级。 | 否 |
| 7 | 清空二次确认 | README:17（提示清空全部本机记录、不止当前筛选、无法恢复；取消或 Esc 不改记录；确认只清本模块匹配的普通与异常日志，不动开关与其他数据；清空后回空列表并把焦点移至开关）；index.html:409-437 | `logs_page.dart:359-400`（先确认；`ok` 后 `_locallyCleared = true`、`_filter = all`、反馈「已清空本机诊断记录。记录开关保持不变。」、`:395-399` `addPostFrameCallback` 把焦点移到记录开关）；`:1024-1068`：标题「清空全部诊断记录？」(:1041)、正文「将删除本机全部 N 条普通与异常记录，无法恢复。记录开关、书架、下载和已导出的文件不受影响。」(:1044-1046)、取消 autofocus (:1049-1052)、危险色「确认清空」(:1056-1064)；`logs_page_route.dart:241-273`（只走 `RollingLogSink.clear` / 同实现与命名匹配，不动偏好；失败透传 `false`(:268-272)，页面置「清空失败，请稍后重试。」(:39、:390-392)） | 一致（文案与 index.html:416-422、:431-437 等义；已由 `logs_page_test` / `logs_page_route_test` 覆盖的接线口径在 `acceptance.md:110` 已记录）。Esc/系统返回关弹层由 Flutter `Dialog` 默认行为提供，未实测。 | 否 |
| 8 | ErrorWidget 安全占位 | README:14「仅在出错区域显示固定文案「这部分内容暂时无法显示」。无异常原文、堆栈、复制或上报动作。外层返回键仍可用」；index.html:300-305（标题栏返回、小标题「最近事件」、占位块 :303、提示句 :304） | `global_error_capture.dart:24`（`safeErrorPlaceholderText = '这部分内容暂时无法显示'`）；`:26-57`（`SafeErrorPlaceholder` 只渲染固定文案，不读主题/媒体查询/路由/异常详情，自带文字方向，无复制或上报控件）；`:166-167`、`:235-244`（`install()` 安装 `ErrorWidget.builder`）；`:369-372`（忽略 `details` 直接返回占位，不产生事件）；装配入口 `main.dart:60-66`（`logging.capture.install()` 在 `runApp` 之前） | 一致（固定文案、无原文/堆栈、无动作、占位只替换出错区域，外层返回键不受影响）。偏差（登记）：设计稿局部异常页另有标题栏、小标题「最近事件」与「你仍可返回「关于」并重新进入。」提示（index.html:301-304），实现只输出固定占位文本、无该提示句。**实现位置说明**：任务清单列出的 5 个文件中不含占位实现，`main.dart` 只负责 `install()` 装配；占位本体位于 `apps/reader/lib/app/global_error_capture.dart`（新增未跟踪文件）。 | 否 |
| 9 | 启动失败重试 | README:15「显示固定错误码 `BOOT_FAILED`。沿用启动失败后自动释放本次已创建运行时的流程，不清空记录、不重置用户数据。点「重试」时防止重复操作…再次失败应留在错误页」；index.html:306-312、:456-469 | `main.dart:60-66`（`runGuarded` 内 `runApp(BootstrapApp)`）；`:208-215`（重试进入 `_bootstrap`，清 `_error`）；`:220-349`（装配 `try`；`catch` 中经 `recordBootFailure` 记录固定分类的 `BOOT_FAILED`（:332-335），`_closeQuietly(runtime)` 释放本次已建运行时（:339-341），置 `_error`（:342-348）→ 再次失败仍回到错误页）；`:375-380`（`_error != null` 即渲染 `StartupFailureApp`）；`:640-704`（`startupFailureCode = 'BOOT_FAILED'` :641、「启动失败」标题 :671、说明 :678、「错误码」+可选中 `BOOT_FAILED` :686-688、清理说明「已清理本次启动创建的运行时资源。书架、下载和设置均已保留。」:691、`_retrying` 防重复 :653-664、按钮文案「正在重试…」/「重试」:693-696）；日志引导 `ReaderEntryLogging.recordBootFailure`（main.dart:137-150）不写异常原文/堆栈 | 一致（固定码、清理本次运行时、不清数据、防重复点击、再次失败留在错误页、成功后进入阅读应用 `:399-420`）。偏差（登记）：① 视觉结构不同——实现为 `AppBar('启动失败')` + 文本流（:670-701），设计稿是居中图标圆形 + 独立标题（index.html:307-311）；② 实现多出一句「本地数据或服务初始化失败，请检查存储权限后重试。」（:678），设计稿无此句；③ `StartupFailureApp` 的 `MaterialApp` 未指定 `theme`（:668-671），使用 Material 默认主题而非 `buildShelfTheme()`（同文件 `:392` 的加载页有）；④ 设计稿「启动成功」演示态（index.html:463-469）在正式版对应直接进入应用，无独立成功页。 | 否 |

### 2.1 逐屏复核小结

- 九个场景（设置入口、关于·未接入、日志页、导出确认、保存失败、平台禁用说明、清空确认、ErrorWidget 安全占位、启动失败）**功能语义与已确认设计稿全部一致，无阻断偏差**。
- 存在的均为**非阻断**偏差：文案/信息密度（关于页缺默认关闭提示、存储摘要多两项丢弃计数、启动失败页多一句存储权限说明）、视觉形态（禁用行隐藏箭头、开关形态、确认层按钮样式、启动失败页无图标与居中标题且用默认主题、ErrorWidget 占位无返回提示句）、以及 HarmonyOS 目录不可用时的整页降级。
- 不变量复核：七组目录顺序未变（`settings_page.dart:35-46`，`settings_page_test.dart:48-57/123` 守卫）；未注入回调时入口行保留并整行禁用；导出唯一门禁为 `diagnosticsSave`（`logs_page.dart:272-275`、`log_export_saver.dart:119-122`）；筛选只影响查看、导出与清空针对全部保留记录（`logs_page.dart:8-9`、`:424-426`、`:935`）；列表仅白名单字段（`logs_page.dart:66-99`、`:795-855`）；清空不触碰偏好（`logs_page_route.dart:241-273`）。

---

## 三、结论与剩余偏差

### 3.1 结论

1. **P1-37（关于组件既有测试预检）**：`git diff` 审阅通过。`settings_data_about_test.dart`（+49/-0）与 `settings_route_test.dart`（+47/-0）只新增入口行两态用例、透传断言与七组顺序守卫，既有断言未改未删；`settings_page_test.dart` 未改动，其七组断言继续有效。`settings_preferences_test.dart`（+221/-0）为多角色阅读设置，与入口行无关。`git diff --check` 退出码 0。
2. **P2-11（P2 UI 设计稿确认复核）**：逐屏复核完成。设计稿依据与实现位置见上表；结论为**一致，无阻断偏差**，共登记 9 处非阻断偏差（D1-D9）与 2 项待验证/范围事项（V1-V2）。
3. **本次无法提供的判定**：全量 `flutter test` / `flutter analyze` 未在本会话运行（无对应执行权限与任务授权），P1-30 全量回归与 P1-37 判定中的「全量测试」仍以单独的实跑回执为准；设备与浏览器走查（README:33）仍待做。

### 3.2 剩余偏差清单（非阻断，均为静态核对结论）

| 编号 | 偏差 | 设计依据 → 实现位置 | 建议（Oracle 意见，不实施） |
| --- | --- | --- | --- |
| D1 | 关于页缺默认关闭提示行 | index.html:269 → `settings_data_about_section.dart:510` 仍是旧提示 | 补一句「诊断记录默认关闭。你可以随时开启或停止记录。」或在设计稿侧登记豁免；低优先 |
| D2 | 未接入（禁用）入口行隐藏尾部状态与箭头 | index.html:263-267/.row:disabled:94-96 → `settings_data_about_section.dart:742-755` | 维持实现（禁用行无箭头更符合「整行禁用」语义）并回写 README；或按稿恢复灰色箭头 |
| D3 | 存储摘要多出「无效丢弃 / 启动前丢弃」两项计数 | index.html:279 → `logs_page.dart:609-615` | 保留（与事件契约计数口径一致），同步 README 说明为超出稿的信息增强 |
| D4 | 事件计数文案「共 N 条」 vs 稿中「示例 · N 条」 | index.html:345 → `logs_page.dart:635` | 无需处理（「示例」为评审标注） |
| D5 | 确认层/动作区按钮视觉与稿不同（Filled/Outlined vs 文本/危险色文字） | index.html:294-295、:325、:421 → `logs_page.dart:704-741`、`:1002-1019`、`:1048-1065` | 记入设计走查清单；非阻断，视觉评审时确认 |
| D6 | 启动失败页无图标/居中标题结构、多一句存储权限说明、未用应用主题 | index.html:306-312 → `main.dart:667-702`（`MaterialApp` 无 `theme`、`:678` 额外文案） | 若要视觉对齐：改用 `buildShelfTheme()` 并精简/合并文案为「启动失败 / 错误码 BOOT_FAILED / 清理说明 / 重试」；当前功能不影响发布 |
| D7 | ErrorWidget 局部异常页无「你仍可返回「关于」并重新进入。」提示 | index.html:303-304 → `global_error_capture.dart:30-57`（只有固定文案） | 属于安全口径（固定文案、无其余内容）的有意取舍，登记即可 |
| D8 | HarmonyOS 实机以「本地诊断目录不可用」整页降级，不渲染平台说明条 | README:23 允许 → `logs_page_route.dart:148-159`、`:313-328` | 无需处理；README:33 的实机验证项保留 |
| D9 | 注释陈旧：`settings_page.dart:1/8-9/34` 与 `settings_route.dart:1/130` 仍称「六组」，实际 `SettingsGroupId` 为 7 项 | 实现自证（`settings_page.dart:35-46`） | 建议顺手改正注释，不属于日志模块改动范围，仅记录 |

待验证 / 范围事项：

- **V1 设备与交互走查未做**：触控/键盘/读屏/Esc 与焦点归还、359/360、599/600、1199/1200、1440/1600、800×400 横屏、亮暗与换手，均未实测（README:33）。
- **V2 工作树范围与全量测试**：`git diff --stat` 77 文件 / +7532-1006 混有其他功能；全量 `flutter test --no-pub` 仍无通过回执（`acceptance.md:45/94/122` 记录多次超时）。本记录不替代 P1-30。

### 3.3 本次审阅动作留痕

- 执行命令均为只读 git 查询（见 1.1），未修改工作树既有文件，未执行 `git add` / `git commit`。
- 新增文件：`docs/evidence/local-diagnostics/review-record.md`（本文件）。
- 审阅后自检：`git status --short -- docs/evidence/local-diagnostics` 应仅显示 `?? docs/evidence/local-diagnostics/`。
