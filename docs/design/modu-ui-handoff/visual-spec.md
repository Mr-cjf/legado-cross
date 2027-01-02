# 墨读 · 视觉规范（交接）

组件尺寸取自当前离线原型。Flutter 按逻辑像素实现，浏览器现状和 Flutter 验收条件在对应组件下标注。视图编号沿用交接索引。[原型](./prototype/discovery.html) · [交接索引](./README.md) · [历史实测](./verification.md)

## 规范状态与唯一入口（先读）

**唯一入口**：本文件是墨读 UI 规范的唯一入口。其他文档、设计稿或代码注释与本文件冲突时，按本章「口径与冲突处置」表的处置执行；用户确认后的口径必须回写本文件，不得只留在设计稿或对话记录里。

**规范版本**：统一版（在原有 §1–§11 基础上并入六份设计稿：§16.1–§16.3 为三份已落地稿，§16.4 为 sidebar-overlay、comic-image-rotate、settings-module 三份新稿，2027-01-01 已落地到 Web 原型与 Flutter）。§1–§11 为离线原型与历史实测（侧栏形态以 §4 统一表为准）；§12 起为跨设计稿的统一口径与强制流程；§17 为多端自适应强制规范（断点形态、安全区、文本缩放、输入方式、动态变化、浮层叠加与验收清单）。§16.4 三份新稿已落地，未确认参数保留为「已落地 · 参数待确认」（U-19～U-32；U-17、U-18 已确认：抽屉宽度 `min(64vw, 240px)` 与移除边缘把手；其中 U-23 双指旋转未实现，U-25、U-26、U-29、U-30、U-32 部分落地），U-33 为已确认留档。**漫画阅读体验优化（2027-01-02）**已在 Web 原型与 Flutter 落地（§8「漫画阅读体验优化」），新增待确认项 U-34～U-37；**应用更新下载按钮修复与通知栏下载进度（2027-01-02）**已落地到 Flutter 与六端原生通知（§8「应用更新与通知栏下载进度」、§16.5），新增待确认项 U-38～U-40，原生代码除 Linux 外未在本地编译验证（由 CI 构建验证）。仅 Flutter 客户端的功能「整本下载与章节预加载」记于 §16.7（新增待确认项 U-44）。**Web 原型侧边栏改版与小说沉浸阅读（2027-01-02）**：用户已确认移动档抽屉宽度改为 `min(64vw, 240px)`、边缘把手移除（U-17、U-18 已确认，见 §4 与 §16.4）；新增 §16.6「小说沉浸阅读（reader-immersive）」：设计稿自述为提案 · 待用户确认，Flutter 侧沉浸浮层、底部小进度、隐藏状态栏与翻页动画设置 `pageTurnAnimation` 已落地（cover 280 ms / `easeOutCubic`；滑淡 210 ms / 4.5%），翻页动画**已确认默认 cover**（设置项：滑淡 / cover / 无动画），其余参数按「已落地 · 参数待确认」登记（U-41、U-42），翻页动画参数按「已落地 · 参数待确认」登记（U-43）；[交互稿](./reader-immersive/index.html) 已按 Flutter 行为对齐（8 px 死区、`(|dx| − 8) / 跨页宽` 进度、章首 / 章末 0.22 阻力回弹、手柄直径 `max(44, 12% 跨页宽)`、自动播保留接缝与分界线只隐藏手柄）。**发现页书源按需加载（2027-01-02）**已在 Web 原型与 Flutter 落地（§16.8）：目录只列轻量书源、展开才解析该源分类、刷新只刷新已展开源、「去逛逛 / 看分类」只自动展开不自动选中分类；设计稿 [discover-lazy](./discover-lazy/README.md) 自述仍为「提案 · 待用户确认」，未确认参数按「已落地 · 参数待确认」登记（U-47～U-49）。

| 域 | 权威来源 | 状态 | 细目 |
| --- | --- | --- | --- |
| 应用更新下载按钮修复与通知栏下载进度（Flutter 设置 → 应用更新 + 六端系统通知） | 本文件 §8「应用更新与通知栏下载进度」、§12.1、§13.2、§13.3、§15、§16.5 + [app-update-progress](./app-update-progress/README.md) | 已落地（Flutter + 六端原生通知；原生编译除 Linux 外未本地验证；设计稿自述仍为「提案 · 待用户确认」，参数待确认，见 U-38～U-40） | [交互稿](./app-update-progress/index.html)；实现锚点：[app_update_progress_button.dart:8–32](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L8-L32)、[app_update_notifier.dart:17–123](../../../apps/reader/lib/services/app_update/app_update_notifier.dart#L17-L123)、[app_update_manager.dart:1348–1418](../../../apps/reader/lib/services/app_update/app_update_manager.dart#L1348-L1418) |
| 现有原型（书架、发现、搜书、详情、目录、文字/图文阅读） | 本文件 §1–§11 + [交互原稿](./prototype/discovery.html) | 已实测 | [历史实测](./verification.md) |
| 昼夜主题圆形揭示 | 本文件 §12.1、§12.4、§16.1 + [circular-theme-reveal](./circular-theme-reveal/README.md) | 已落地（原型 + Flutter；待用户确认视觉细节） | [单文件交互稿](./circular-theme-reveal/index.html)；实现锚点：[09-theme-connect.js:9–48](./prototype/js/09-theme-connect.js#L9-L48)、[responsive.css:402–406](./prototype/css/responsive.css#L402-L406)（减少动效）、`reader_theme.dart:561–575`（`ReaderMotion.themeReveal` 550 ms） |
| 侧边栏、左右手模式、手机取消底部标签栏 | 本文件 §4「响应式与导航统一口径」、§12.1、§16.2 + [sidebar-navigation](./sidebar-navigation/README.md) | 已落地（原型 + Flutter；待用户确认视觉细节） | [交互稿](./sidebar-navigation/index.html)；实现锚点：[tokens-base.css:49–129](./prototype/css/tokens-base.css#L49-L129)（桌面 80/232 与左右手镜像）、[responsive.css:100–141](./prototype/css/responsive.css#L100-L140)（0 占位悬浮抽屉、遮罩、`touch-action`）、[02-nav.js:24–278](./prototype/js/02-nav.js#L24-L278)（收展/左右手/二级导航/中间横滑/顶栏菜单/Esc/阅读页不启用）、`apps/reader/lib/features/reader/presentation/sidebar_navigation.dart`（`ModuSidebarFrame`、`kSidebarPhoneRailWidth=72`、`kSidebarRailWidth=80`、`kSidebarExpandedWidth=232`，移动档已由 sidebar-overlay 抽屉取代） |
| 搜书框下联想 | 本文件 §12.1、§13、§16.3 + [search-suggest](./search-suggest/README.md) | 已落地（原型 + Flutter；待用户确认视觉细节） | [交互稿](./search-suggest/index.html)；实现锚点：[04-search.js:75–327](./prototype/js/04-search.js#L75-L327)（200 ms 去抖、最多 8 条、220/272 上限、150 ms 出现）、`apps/reader/lib/features/reader/presentation/book_search_suggestions.dart`、`book_search_suggest_test.dart` |
| 多端自适应（断点形态、安全区与键盘避让、文本缩放、输入方式、浮层叠加、验收清单） | 本文件 §4「断点定义（决议 D6）」+ §17（强制规范） | 强制规范 · 新增章节（含 U-13～U-16 待确认） | 见本文件 §17.8 验收清单 |
| 手机 / 平板悬浮导航抽屉（零占位、中间横滑、顶栏菜单、点遮罩不关闭；边缘把手已确认移除） | 本文件 §4「响应式与导航统一口径」、§6、§12.1、§16.2、§16.4 + [sidebar-overlay](./sidebar-overlay/README.md) | 已落地（原型 + Flutter；抽屉宽度 `min(64vw, 240px)` 与移除边缘把手已确认（U-17、U-18），Web 原型与 Flutter 均已同步；圆角、阈值与采样、遮罩参数待确认，见 U-19～U-21；真机与读屏未验证） | [交互稿](./sidebar-overlay/index.html)；实现锚点：[sidebar_navigation.dart:404–431](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L404-L431)（`min(64vw, 240px)`、圆角 18、36px / 0.35px·ms、5px 抖动、1.5 倍、80ms 采样；Flutter 已同步 `kSidebarDrawerWidthFactor=0.64`、`kSidebarDrawerMaxWidth=240`（[sidebar_navigation.dart:409–411](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L409-L411)），边缘把手已移除）、[sidebar_navigation.dart:900–1134](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L900-L1134)（零占位、遮罩、`inert`）、[responsive.css:100–141](./prototype/css/responsive.css#L100-L140)、[02-nav.js:223–278](./prototype/js/02-nav.js#L223-L278) |
| 漫画图片旋转（Flutter 图片阅读模式、旋转作用域与缩放复位） | 本文件 §8「图片旋转」、§12.1、§13.3、§16.4 + [comic-image-rotate](./comic-image-rotate/README.md) | 已落地（仅 Flutter 图片阅读模式；Web 原型不新增旋转工具；双指旋转、切章保留与过渡参数待确认，见 U-22～U-24；真机与读屏未验证） | [交互稿](./comic-image-rotate/index.html)；实现锚点：[image_rotation_state.dart:1–149](../../../apps/reader/lib/features/reader/presentation/image_rotation_state.dart#L1-L149)、[image_rotation_controls.dart:28–48](../../../apps/reader/lib/features/reader/presentation/image_rotation_controls.dart#L28-L48)（44px 热区、48px 高、200ms）、[image_reader_page.dart:731–767](../../../apps/reader/lib/features/reader/presentation/image_reader_page.dart#L731-L767)（`RotatedBox` 与宽高互换）、[reader_page.dart:2571](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2571)、[reader_settings.dart:228–229、269](../../../apps/reader/lib/features/reader/data/reader_settings.dart#L228-L229)（`imageQuarterTurns` 0…3） |
| 统一设置模块（六组设置页、Agent 安装状态机、应用更新与运行时更新分列） | 本文件 §4、§6、§12.1、§13、§16.4、§17.2 + [settings-module](./settings-module/README.md) | 已落地（原型 + Flutter；第五项命名、三档外壳、首装确认与任务并行规则等待确认，见 U-25～U-32；真实下载安装未验证）；移动端「后台保活」扩展见 §16.4，单独验收 | [交互稿](./settings-module/index.html)；实现锚点：[settings_page.dart:145–175](../../../apps/reader/lib/features/reader/presentation/settings_page.dart#L145-L175)（三档外壳、行高 82/80）、[settings_route.dart:209–234](../../../apps/reader/lib/features/reader/presentation/settings_route.dart#L209-L234)（`openSettingsRoute` 与快捷直达）、[discovery.html:197–249](./prototype/discovery.html#L197-L249)（六组目录与面板）、[09b-settings.js](./prototype/js/09b-settings.js)、[09a-settings-tasks.js:102–126](./prototype/js/09a-settings-tasks.js#L102-L126)（状态机动作表） |
| 整本下载与章节预加载（阅读页顶栏下载按钮、图文菜单下载项、详情页「下载整本」、下载面板 `reader_download_sheet`、设置「预加载章数」行 0–24） | 本文件 §16.7（**无独立设计稿；Web 原型与 `prototype/` 不新增下载入口与预加载设置项**） | 已落地（**仅 Flutter 客户端**；参数待确认，见 U-44；Android 前台服务原生已落地但未编译、未实机，真机与读屏未验证） | 实现锚点：[reader_page.dart:2207–2215](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2207-L2215)（顶栏下载按钮）、[reader_page.dart:2433–2442](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2433-L2442)（图文菜单「下载」）、[book_detail_page.dart:1213–1219](../../../apps/reader/lib/features/reader/presentation/book_detail_page.dart#L1213-L1219)（详情页「下载整本」）、[reader_download_sheet.dart:18–41](../../../apps/reader/lib/features/reader/presentation/reader_download_sheet.dart#L18-L41)（下载面板）、[settings_preferences_section.dart:223–229](../../../apps/reader/lib/features/reader/presentation/settings_preferences_section.dart#L223-L229) 与 `:483`（预加载章数行） |
| 发现页书源按需加载（目录只列轻量书源、展开才解析该源分类、刷新只刷新已展开源、「去逛逛 / 看分类」自动展开不自动选中分类） | 本文件 §14、§15、§16.8 + [discover-lazy](./discover-lazy/README.md) | 已落地（原型 + Flutter；设计稿自述仍为「提案 · 待用户确认」，未确认参数按「已落地 · 参数待确认」登记，见 U-47～U-49；真机与读屏未验证） | [交互稿](./discover-lazy/index.html)；实现锚点：[03-discover.js:83–126](./prototype/js/03-discover.js#L83-L126)、[06-sources.js:129–143](./prototype/js/06-sources.js#L129-L143)；Flutter [discover_page.dart:294](../../../apps/reader/lib/features/reader/presentation/discover_page.dart#L294)、[discover_catalog_cache.dart:75](../../../apps/reader/lib/core/services/discover_catalog_cache.dart#L75) |

状态用词固定为：**已实测**（离线原型实测事实）、**已落地**（设计稿口径已在原型与 Flutter 实现，后附实现锚点；视觉细节仍待用户确认）、**设计稿定稿 · 待用户确认**（设计稿给出明确参数但尚未落地时使用）、**提案 · 待用户确认**（设计稿自述为提案或待定使用）。§16.1–§16.3 与 §16.4 的六份设计稿当前均为「已落地」（[sidebar-overlay](./sidebar-overlay/README.md)、[comic-image-rotate](./comic-image-rotate/README.md)、[settings-module](./settings-module/README.md) 三份新稿已按设计稿实现，实现锚点上表与 §16.4）；未确认的取值保留为「已落地 · 参数待确认」（U-19～U-32；U-17、U-18 已确认：抽屉宽度 `min(64vw, 240px)` 与移除边缘把手；其中 U-23 双指旋转未实现，U-25、U-26、U-29、U-30、U-32 部分落地，见 §15），不得写成「已实测」；漫画旋转只落在 Flutter 图片阅读模式，Web 原型无对应控件。「设计稿定稿 · 待用户确认」暂无在册条目，保留定义供后续设计稿使用；本轮新增的 [reader-immersive](./reader-immersive/README.md) 设计稿自述为「提案 · 待用户确认」，其中 Flutter 侧沉浸浮层、底部小进度、隐藏状态栏与翻页动画设置 `pageTurnAnimation` 已落地，按「已落地 · 参数待确认」登记（U-41～U-43）；Web 原型 `prototype/` 未改动（§16.6）。

**app-update-progress 的状态口径**：[app-update-progress/README.md](./app-update-progress/README.md) 自述为「提案 · 待用户确认」，本轮按钮修复与通知服务已按稿中取值落地到 Flutter 与六端原生通知，本文件按「已落地 · 参数待确认」登记（U-38～U-40），不得写成「已实测」；稿中 iOS Live Activity 与鸿蒙进度模板未实现，仍按提案保留，Web 原型（`prototype/`）无对应入口。

**口径与冲突处置**（逐条）：

| 冲突点 | 旧口径与位置 | 当前统一口径 | 处置 |
| --- | --- | --- | --- |
| 手机导航形态 | 侧栏隐藏 + 底部导航 70px、5 项（§4「手机 `<600`」；§4 底部导航顺序段） | 取消底部标签栏与 70px 占位；手机 / 平板改 **0 占位悬浮抽屉**（正文始终满宽），桌面保留 232px 常驻侧栏；左右手切换全局生效（sidebar-navigation 与 sidebar-overlay 均已落地） | 旧描述在本文件标注为**历史口径**；新口径写进 §4 统一表，已落地（原型 + Flutter），抽屉参数与默认手别待确认（U-05～U-08、U-17～U-21、U-33） |
| 动效时长三分裂 | §6 过渡 `.15s`–`.25s`（无缓动；原型实测 `shelf-discover.css` 的 `.source-entry` 背景 `.15s`、`.cover` 变换 `.24s`）；circular-theme-reveal 550 ms `cubic-bezier(.38,0,.22,1)`；sidebar-navigation 220/260 ms `cubic-bezier(.22,.8,.28,1)`；Flutter `ReaderMotion` 现有 180/320/520 ms | 按语义分表，见 §12.1 | **不合并为一个时长**：旧 `.15s`–`.25s` 只约束既有微交互，边界见 §12.2 |
| 断点 | §4 决议 D6 三档 `<600`、`[600,1200)`、`≥1200` | 与 D6 完全一致，sidebar-navigation 采用同一三档；仅手机档的侧栏形态改变 | 写进 §4「响应式与导航统一口径」，不新增断点 |
| 触控下限 | 通则 44px，例外 40px（状态/地区按钮）、36px（详情链接、图文流章节选择器），见 §6 | 通则 44px + 已知例外清单，见 §13.2；抽屉「收起」≥84×44、图片旋转主键 48px 高、设置行 82px（手机 80px） | 新设计稿一律按 ≥44px，不新增例外；Flutter 可扩大有效触控区 |
| 主题预设数量 | 应用主题 2 套（§3）；阅读纸张 4 套（§3、§8） | 两套独立体系、不合并计数，见 §3 口径段 | 补写口径，避免「主题数」歧义 |
| 走查路线数量 | §11「录屏对应的三条路线」；三端预览器 4 条任务路线（`index.html:308-311` 的 `task-browse/search/read/sources`） | 用途不同：前者是录屏取证路线，后者是预览器可走查任务 | §11 补口径，不合并计数 |

## 1. 设计目标
- 安静的中文阅读空间：暖纸底、墨绿为主色、赭石点缀；衬线标题 + 无衬线界面字；细分割线代替卡片堆叠。
- 书、书源、入口优先：封面用 300:430 书封比例，纸质阴影与轻微书脊光照；不引入插画背景以外的装饰性位图。
- 字号层级密集（9–33px），小字号配 `1px` 左栏色条、2px 下划线与填充底色表达选中，不用重边框。

## 2. 字体与回退（实测）
- `--serif: "Noto Serif SC","Source Han Serif SC","Songti SC","STSong","SimSun",serif`：品牌名、页/区块标题、书名、正文、按钮衬线文案。
- `--sans: "PingFang SC","Microsoft YaHei UI","Microsoft YaHei","Noto Sans SC",sans-serif`：界面正文（`14px/1.6`）、标签、说明。
- 数字/排榜：`Georgia,serif`（`.aa`、`.rank-number`、stepper 符号）。
- 使用系统字体回退、本地样式、脚本和插图。原型的 CSP 以 `default-src 'none'` 限制资源来源。

## 3. 颜色 token
`data-theme="light"` / `[data-theme="dark"]` 切换，`color-scheme` 同步。

| 变量 | light | dark | 用途 |
| --- | --- | --- | --- |
| `--paper` | `#f8f7f3` | `#13201b` | 页面底、输入框底 |
| `--surface` | `#fffefa` | `#1b2b23` | 对话框、消息、搜索框表面 |
| `--sidebar` | `#efeee8` | `#101b16` | 左侧栏 |
| `--soft` | `#eeeee7` | `#22342a` | 悬停、次按钮、标签底 |
| `--ink` | `#263e35` | `#e0e8da` | 标题墨色 |
| `--text` | `#29382f` | `#d6dfd1` | 正文 |
| `--muted` | `#7a8279` | `#96a492` | 辅助文字 |
| `--line` | `#e4e5dc` | `#304034` | 分割线、描边 |
| `--accent` | `#b47d4f` | `#d6a475` | 赭石强调、焦点环、>3 排名 |
| `--accent-soft` | `#f0e5d6` | `#3d3425` | 淡强调底 |
| `--green-soft` | `#e4ece4` | `#2c4335` | 选中/激活填充 |
| `--green` | `#2a5142` | `#abc7ab` | 主操作、选中文字、链接 |
| `--on-green` | `#fbfaf2` | `#14281b` | 绿色底上文字 |
| `--hero` | `#e4eee9` | `#233d34` | 续读卡底 |
| `--shadow` | `0 18px 60px #233a2914` | `0 20px 70px #0004` | 对话框阴影 |
| `--error-ink` | `#963f31` | `#f0a395` | 导入字段、图片加载错误文字 |

阅读器纸张变量（`.reader` 作用域）：`--reader-size:20px`、`--reader-line:1.95`、`--read-paper`、`--read-ink`、`--read-muted`；`data-paper` 预设实测值：
- `white`（纸白）：`#f8f5ec / #394238 / #8b8c7e`
- `sand`（柔沙）：`#efe5cf / #514a39 / #94866d`
- `celadon`（青瓷）：`#e8eee5 / #374e3d / #81917b`
- `night`（夜读）：`#16251f / #c5d2c0 / #7f927d`，`color-scheme:dark`

两种阅读模式沿用同一组纸张色。文字顶栏、底栏和图文流工具栏以 `--read-paper` 为底，标题和操作用 `--read-ink`，辅助文字用 `--read-muted`。应用主题和文字阅读样式独立设置。

**主题与纸张的套数口径**：应用主题 **2 套**（`data-theme` 的 light / dark，见上表）；阅读纸张预设 **4 套**（`data-paper` 的 white / sand / celadon / night，见下）。两者独立设置、不合并计数，设置里的「夜间模式」只切应用主题。深色根变量不重设 `--read-paper` 与 `--read-ink`，Web 端夜间阅读仍走 `data-paper="night"`，无需新增 `[data-theme="dark"] .reader` 规则（[circular-theme-reveal](./circular-theme-reveal/README.md) 第 9 行）。三项新设计稿的取色逐项取自 [tokens-base.css](./prototype/css/tokens-base.css) 第 1–17 行（`:root` 第 1–10 行、`[data-theme="dark"]` 第 11–17 行），与本章表值一致，无新色值。

封面类型化变量（仅 `.type-cover` 内联）：`--cover-bg`、`--cover-ink`（原型色对：`#839887/#f5f0dc`、`#805744/#f4e8cc`、`#4a6172/#e4e8d7`）。

其他语义色包括选区 `#b7cbb4 / #1b3627`、开关开态 `#66866a`、Toast `#2c4337 / #f5f3e7`、对话框遮罩 `#10251c55` 配 `blur(5px)`、文字阅读进度条 `#7f977a` 与滑块 `#7d9474`，以及续读卡按钮 `#315441 / #fffdf4`（暗色 `#c3d4b9 / #213a2a`）。手机 / 平板悬浮抽屉的遮罩沿用 `#10251c55` 但**不加模糊**（[sidebar_navigation.dart:420–421](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L420-L421)、[responsive.css:124](./prototype/css/responsive.css#L115)）；浓度与淡入时长仍待确认（U-20）。

## 4. 原型断点与实现建议

以下断点来自墨读原型 CSS。Flutter 响应式验收待验证。

**断点定义（决议 D6）**：本章节区分两个宽度，CSS px 数值对应 Flutter logical px：
- `W` = 布局视口宽（壳层 `LayoutBuilder` 约束宽，与 `MediaQuery.sizeOf(context).width` 同值）；`H` = 布局视口高。
- `C` = `.workspace` 内容盒宽（壳层扣除侧栏后、`.page-wrap` 内边距与 `max-width:1416px` 限制之前的可用宽）。
- 壳层三档按 `W` 判断：`<600`、`[600,1200)`、`≥1200`；紧凑横屏覆盖按 `W≥600 && H≤560` 判断，叠加在三档之上；安全区由 `MediaQuery` 统一读取一次后向下传递，不在子组件重复读取。
- 容器查询（`1320/1050/990/930/780/760/600`）按 `C` 判断。`W<600` 触发手机壳层，`C≤600` 触发书架 `.book-grid` 三列及搜书按钮图标化。`W=600` 有 80px 侧栏，`C` 无滚动条时为 520px，经典滚动条占 15px 时为 505px，两者均触发容器 `600` 规则。
- **容器查询**（`.workspace { container-type:inline-size }`，按 `C`）：`min-width:1320px` 书架 7 列；`max-width:1050px` 搜书双栏收单栏；`max-width:990px` 发现栏收窄；`max-width:930px` 书架 5 列；`max-width:780px` 书架 4 列、续读卡 208 高；`max-width:760px` 发现目录/结果单栏切换（`data-mode="catalog"|"results"`）；`max-width:600px` 书架 3 列、搜书按钮图标化。
- `C≤760` 时，选分类后进入单栏书单并滚至顶部，返回入口为「书源目录」或面包屑「发现」。`C>760` 时并排显示目录与书单，经面包屑回目录。分类条目的宽度按 §5 的布局权重计算。
- **桌面 ≥1200（`W`）**：`.shell` 232px 常驻侧栏 + 内容（无遮罩与边缘手势）；侧栏 `padding:42px 24px 24px`；顶栏 `min-height:121px`（发现/搜书 96px）。
- **平板 600–1199（`W`）**：**0 占位悬浮抽屉**（正文始终满宽，抽屉 `min(64vw, 240px)`、内侧圆角 18px；已落地，宽度与移除把手已确认（U-17、U-18），圆角与阈值待确认见 U-19～U-21），取代历史口径的 80px 图标栏（`.nav-item` 52×52，隐藏文字与手记）；`page-wrap` 左右 30px，顶栏 112px（发现/搜书 96px）。
- **手机 <600（`W`）**：**以下侧栏/底栏描述为历史口径（原原型实测），已被本章「响应式与导航统一口径」取代（该口径已落地，原型 + Flutter；参数待确认，见 U-05～U-08、U-17～U-21、U-33）**——原为侧栏隐藏改底部导航（`min-height:70px`，5 项，`active` 带 2px 底点），现为 0 占位悬浮抽屉 + 取消底部标签栏。其余实测仍有效：`page-wrap` 左右 20px、底部留白 `calc(33px + env(safe-area-inset-bottom))`（零占位后已重算，[responsive.css:162](./prototype/css/responsive.css#L162)）；顶栏早期规则 `79px + safe-top`（发现/搜书 `72px + safe-top`），被后置规则覆盖为各页均为 `72px + safe-top`；续读卡 171 高、圆角 9；对话框改底部抽屉（`max-height:88dvh`，上圆角 18），书架查找全屏。
- **窄手机 <360**：左右 16px，续读卡进度隐藏，书架 3 列间距 16px，筛选计数隐藏。
- **紧凑横屏 `W≥600 && H≤560`**：侧栏顶部 16px、导航项 44px、隐藏手记；顶栏 64px（各页，标题 25px、副标题隐藏）；续读卡 136px；书架工具栏 margin 10/13；阅读顶栏高 54px、底部工具栏最小高 58px、正文上内边距 82px（原型早期横屏规则写 `padding-top:100px`，被后置规则覆盖为 82px）。
- **减少动效**：`prefers-reduced-motion:reduce` 关闭所有动画与过渡。

**顶栏（实测）**：左侧为页名与副标题（手机为品牌标记加页名），右侧为搜书与导入（手机为「搜书」图文加导入图标）；紧凑横屏隐藏副标题（`.appbar-title h1` 25px）。

| 档位 / 视图 | 左侧 | 右侧 | 最小高 |
| --- | --- | --- | --- |
| 桌面 ≥1200 常规 | 页名与副标题 | 搜书（带 Ctrl K 提示）与导入 | 121px |
| 桌面 ≥1200 发现、搜书 | 页名与副标题 | 搜书与导入 | 96px |
| 平板 600–1199 | 页名与副标题 | 搜书与导入 | 112px（发现、搜书 96px） |
| 手机 <600 | 品牌标记 + 页名（书架显示「墨读」） | 「搜书」图文与导入图标 | `72px + safe-top`（各页最终值） |
| 紧凑横屏 `W≥600 && H≤560` | 页名（隐藏副标题） | 搜书与导入 | 64px（各页） |

**底部导航与主导航顺序（决议 D5，未来完整主导航的验收条件）**：五项从左到右固定为 书架 → 发现 → 书源 → AI 助手 → 我的；搜书不占导航项，从顶栏「搜书」进入。原型手机底部导航已按此顺序（`data-nav`：`shelf`、`discover`、`sources`、`assistant`、`profile`），完整主导航验收须保持顺序与「搜书从顶栏进入」。**底栏载体已被本章下文的「响应式与导航统一口径」取代（手机 / 平板改 0 占位悬浮抽屉，桌面 232px 常驻侧栏），D5 仅保留顺序约束。**

**响应式与导航统一口径（已落地（原型 + Flutter）；参数待确认，见 U-05～U-08、U-19～U-21、U-33；抽屉宽度与边缘把手已确认（U-17、U-18））**：`sidebar-navigation` 与 `sidebar-overlay` 两稿沿用决议 D6 的三档 `W` 断点，只改变导航形态；下表为当前统一口径，取代上文「手机隐藏侧栏改底部导航」与「手机 72px / 平板 80px 图标栏」的历史实现说明。该口径只需一套主导航，删除手机底栏及其占位。

| `W`（CSS px，对应 Flutter logical px） | 导航形态 | 展开 / 收起后的正文 |
| --- | --- | --- |
| 手机 `≤599` | **0 占位悬浮抽屉**：正文始终满宽，取消底部标签栏及其 70px 占位（`html` 最小宽 280px，[tokens-base.css](./prototype/css/tokens-base.css) 第 19 行）；抽屉 `min(64vw, 240px)`、内侧圆角 18px | 抽屉覆盖正文，正文**不平移**（`--sidebar-space:0px`，[responsive.css:100–102](./prototype/css/responsive.css#L100-L102)）；遮罩期间正文不可操作，关闭方式见下 |
| 平板 `600–1199` | 0 占位悬浮抽屉（与手机同形；原 80px 图标栏为历史口径） | 同上，正文不平移 |
| 桌面 `≥1200` | 232px 常驻图文侧栏（无遮罩与边缘手势） | 收至 80px，正文使用释放的宽度 |

- **呼出方式（已落地，U-33 已确认）**：① 屏幕中间横向滑动为主入口（内容区任意位置起手，不限边缘 24px；左手模式向右滑、右手模式向左滑）；② 顶栏菜单按钮点击（44×44，[shelf_page.dart:1167–1192](../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L1167-L1192)、[discovery.html:84](./prototype/discovery.html#L84)）。**边缘把手已确认移除（U-18，2027-01-02）**：呼出入口只留「内容区横滑 + 顶栏菜单按钮」，Web 原型与 Flutter 均已移除（[sidebar_navigation.dart:407–408](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L407-L408)：收起后不显示边缘把手）。**阅读页不启用中间横滑**（保留翻页手势），仅书架 / 发现 / 书源 / 助手等非阅读页面启用（[02-nav.js:277–278](./prototype/js/02-nav.js#L277-L278)）。
- **关闭方式（已落地，U-33 已确认）**：① 抽屉内固定「收起」按钮（拇指可达、左右手镜像、≥84×44，[shelf_components.dart:858–868](../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L858-L868)（另见 1195–1257）、[reader_shell.dart:924–932](../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L924-L932)）；② 抽屉上反向滑动（左手左滑 / 右手右滑）；③ 选中导航项自动收起（[reader_shell.dart:661–675](../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L661-L675)、[shelf_page.dart:522–539](../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L522-L539)）；④ Esc（抽屉焦点域，[sidebar_navigation.dart:958–962](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L958-L962)、[02-nav.js:340–342](./prototype/js/02-nav.js#L340-L342)）与 Flutter 系统返回（[reader_shell.dart:648–655](../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L648-L655)）。**点遮罩不关闭**，只隔离背景；边缘把手已确认移除（U-18），Web 原型不再有「展开时隐藏把手」的规则（[responsive.css:126–127](./prototype/css/responsive.css#L126-L127)），Flutter 侧已无把手与展开隐藏逻辑（[sidebar_navigation.dart:995–1014](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L995-L1014) 为正文 `inert` 区域；407–408 注释「收起后不显示边缘把手」）。
- **手势阈值与采样**：先过滤 5px 抖动，横移必须大于纵移的 1.5 倍才接管；松手时沿开合方向位移 ≥36px **或**速度 ≥0.35px/ms（Flutter 350 逻辑像素/秒）完成动作，否则回弹；速度按最近约 80ms 样本估速（[sidebar_navigation.dart:412–418](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L412-L418)（另见 580–592、784–846）、[02-nav.js:223–226](./prototype/js/02-nav.js#L223-L226)；参数待确认见 U-19）。
- **背景隔离与语义**：展开或拖动期间正文 `inert`（点击与语义同时隔离：`IgnorePointer` + `ExcludeSemantics` + `BlockSemantics`），抽屉以 `Semantics(scopesRoute, namesRoute, label: '导航菜单')` 命名路由，Tab / Shift+Tab 在抽屉内循环（[sidebar_navigation.dart:943–944](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L943-L944)（另见 931–934、1026–1027、1060–1065））；Web 侧展开时给抽屉 `role="dialog"` + `aria-modal="true"`（[02-nav.js:55–66](./prototype/js/02-nav.js#L55-L66)）。遮罩 `#10251c55`、随展开进度变深、200 ms 线性（U-20）。
- **左右手镜像**：默认左手，仅支持手动切换（已落地；默认手别待确认，见 U-05）。左手时侧栏固定左缘、右侧 1px `--line` 分隔线、展开内边距左 22px 右 16px、选中槽 3×22px 指示条在左、二级菜单向右开；右手时整套位置对调，分隔线移到左侧、指示条靠右，菜单按钮与「收起」按钮随侧栏镜像（边缘把手已移除，U-18）。文字阅读方向、图标语义和条目顺序不随换边改变；底部主题键与收展键随侧栏换边，方向箭头反转。
- **尺寸与安全区**：导航入口高 48px（与 `.navigation { --nav-height:48px }` 一致，[tokens-base.css:92](./prototype/css/tokens-base.css#L92)；`.nav-item` 见同文件 104 行）、操作热区至少 44px；侧栏尊重屏幕安全区（`--sidebar-safe`，[tokens-base.css:53、64](./prototype/css/tokens-base.css#L53)），短屏可单独滚动侧栏。跨断点时使用新宽度的初始形态，当前图标、二级分组与正文滚动位置保持不变（[sidebar_navigation.dart:905–916](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L905-L916)）。
- **桌面收展**：点击侧栏下方收展键，或从栏内朝屏幕中间滑动（左手右滑展开、右手左滑展开、向外滑收起）；仅在横移超过 36px 且大于纵移的 1.5 倍时响应，正文保留滚动与系统返回手势（[sidebar_navigation.dart:866–892](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L866-L892)；真机手势与参数待确认，见 U-07）。
- **主导航顺序不变**：决议 D5 的五项顺序与「搜书从顶栏进入」仍然有效，该口径只取消手机底栏、不改变顺序。Flutter 端当前只有书架、发现、书源、AI 助手四项，设置入口在两套壳侧栏底部（[shelf_components.dart:834–845](../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L834-L845)、[reader_shell.dart:902–911](../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L902-L911)），第五项与导航设置入口的落点见 [sidebar-navigation 设置入口](./sidebar-navigation/README.md#设置入口和实现落点桌面档与历史锚点)（U-26）。

**建议（原型未设的精确阈值）**：Dart 侧按 D6 定义实现：壳层 `LayoutBuilder` 取 `W` 判定三档与紧凑覆盖，内容层取 `C` 复刻容器查询阈值；安全区用 `MediaQuery` 统一处理一次。其余数值（990/930/780/760/1320 等）按 `C` 判断，不新增断点。
- **Flutter 开发建议（自适应验收预期，非原型或实机已验证事实）**：窗口跨 600/1200 主档或横竖屏切换时，保留当前书源、分类/搜索词与结果、详情与阅读的所选来源、章节和阅读位置，且不得因此重复加架或重复提交。
- `W<600` 时文字阅读底栏贴底计入安全区，书源行的开关与快捷入口分行显示。图文流在所有档位使用同一工具栏和独立滚动区，尺寸见 §8。

## 5. 内容宽度与网格（实测）
- `.page-wrap`：`max-width:1416px`，水平 `clamp(28px,3.8vw,64px)`；平板 30px；手机 20px（<360 为 16px）。
- 书架 `.book-grid`：6 列，间距 `clamp(22px,2.6vw,37px)` / 行距 31px；7/5/4/3 列见 §4；列表模式 `.list` 行式，封面 60px，`border-bottom` 分隔。
- 发现 `.discovery-layout`：`minmax(230px,300px) minmax(0,1fr)`，gap 35px（≤990 为 `210–245px`、gap 24）；结果区左描边 + `padding-left:35px`（≤990 24px）；≤760 单栏，仅显示 `data-mode` 对应一侧。
- 搜书 `.book-search-layout`：`minmax(0,760px) minmax(190px,1fr)`，gap 50px；≤1050 单栏并隐藏侧注。
- 助手 `.assistant-layout`：`max-width:810px` 居中，`min-height:calc(100dvh - 177px)`；设置 `.settings-group`：`max-width:850px`；阅读正文 `max-width:690px`。

### 书源与导入

| 组件 | 结构与尺寸 | 状态与交互 |
| --- | --- | --- |
| 导入输入 | `#main-dialog` 的「添加书源」中，从上到下为文件选择、分隔说明、粘贴区、错误提示和确认操作。`#choose-source-file` 最小高 60px、1px 虚线描边、7px 圆角、图标与文案间距 10px。粘贴区为 `#source-content`。 | 选本地 JSON / TXT 或粘贴内容，点 `#confirm-import`「识别并预览」。`#import-error` 放在输入下方并就地提示。暂不添加可关掉弹窗。 |
| 导入摘要 | `.import-review` 最大高 `38dvh` 并独立滚动。`.import-review-row` 有 1px 顶分割线、纵向内边距 16px、列距 12px（手机 10px）。勾选框 18×18；源名 12px/500；地址、类型、启用状态和说明 9px、行高 1.9、顶距 4px，长地址可换行。 | 每行显示书源名称、规范化地址、「文本」或「图片」、「已启用」或「已停用」，并标记新增、可更新或已存在。勾选条目后用「保存所选书源」确认。原型按同址合并，更新时可保留本地名称、分组及开关。 |
| 保存后入口 | 确认界面使用描边和主按钮，详情链接沿用文字按钮。 | 图库漫画提供「看分类」与「在此搜书」。前者打开已展开对应源的发现目录，后者将搜索范围设为该源。外部静态源显示识别说明。 |
| 书源行 | `.managed-source` 顶部 1px 分割线，纵向内边距 20px。上部间距 15px，名称 13px，类型与启用状态 10px，地址 9px。下部含搜索与发现开关及快捷入口，间距 12px。桌面左缩进 63px，平板和手机取消缩进。 | 按源启用「参与搜书」「开启发现」。具备搜书能力的源显示「去搜书」，图片分类源显示「看分类」，一般可发现的文本源显示「去逛逛」。行菜单包含置顶、搜索、刷新和删除。 |

### 发现分类

| 项目 | 视觉与交互 |
| --- | --- |
| 维度 | 从导入源 `exploreUrl` 的静态条目推导。空 URL 标题建立状态分组。条目 URL 中的 `region{N}` 和 `tag{N}` 标识地区及题材，名称取条目标题「题材-地区」。组合数统计各状态下各地区的条目。随稿图库漫画示例有 2 个状态、每状态 5 个地区、每地区 13 个题材，共 130 个组合。 |
| 两级选择区 | `.comic-picker` 用 1px `--line` 描边、8px 圆角、`--surface` 背景，内边距 `14px 15px 11px`，上、下外边距 15px、16px。由状态组与地区下的题材选择组成，分成「状态」「地区」「题材」三行。行间距 10px，行内标题占宽 34px，字号 10px、行高 44px，与按钮间距 10px。 |
| 状态、地区、题材 | 状态和地区按钮最小高 40px，题材 chip 最小高 44px。三行控件均为 1px 描边、20px 圆角，常规字号 10px、横向内边距 13px。选中项用 `--green-soft` 底、`--green` 字、淡绿描边和 600 字重，并设置 `aria-pressed`。切换状态优先保留同地区，切换状态或地区后默认选择该组首个题材。重选组合回第 1 页。 |
| 组合说明 | `.comic-picker-note` 使用 9px `--muted` 文字，显示维度数量、分类组合总数与当前 URL。翻页将 `{{page}}` 替换为当前页码。 |
| 权重容器 | `.source-entry-list` 的目标布局为 `display:flex`、`flex-wrap:wrap`、`gap:6px`。条目 `box-sizing:border-box`、`min-width:0`，可断行的文本保留完整内容。Flutter 用可换行的测量与布局计算每行条目，宽度包含内边距与描边。 |
| `layout_flexBasisPercent` | `0 < p < 1` 时，基准宽度为容器可用宽度 × `p` 减去 `6px × (1 − p)`。例如 `0.25` 对应 `flex-basis:calc(25% - 4.5px)`，四项和三个 6px 间距恰好排成一行。`p ≥ 1` 时占满一行。 |
| `layout_flexGrow` | 有限且非负时映射为 `flex-grow`，按同一行各条目的权重分配剩余空间。权重为 `0` 时保持基准宽度。 |
| `layout_wrapBefore` 与默认项 | 启用时优先使用 `flex-basis:100%`，占独立一行。无有效 `style` 时，以内容宽为基准自由换行，条目默认增长权重为 1，行内分配剩余宽度，缩减权重为 0。 |

浏览器窄版容器规则在 `C≤760` 时将 `.source-entry-list` 覆盖为三列网格，间距 8px，题材改用 11px 文字与 15px 横向内边距。手机横向内边距为 12px，条目间距为 7px。Flutter 分类布局按上表权重规则实现。[基础样式](./prototype/css/shelf-discover.css) · [断点覆盖](./prototype/css/responsive.css)

### 结果卡、分页与详情

| 组件 | 视觉与交互 |
| --- | --- |
| 结果卡 | 发现 `#discover-results` 和搜书共用纵向列表中的横向卡。上方 1px 分割线，左边书封，右边书名和元信息。常规行距为封面到文字 18px、纵向内边距 21px，标题 19px/600、行高 1.5。发现宽版封面占行宽约 21%，其他规格见 §9。 |
| 详情链接 | 有 `bookUrl` 时在卡片主按钮之后独立呈现 `a.result-detail-link`，文本为「详情链接 · URL」。绿色 10px，下划线偏移 3px，最小高 36px，底部间距 14px，长 URL 允许断行。点击时脚本阻止默认跳转，沿用当前结果的书目、来源和候选源打开详情。卡片主按钮也可打开同一详情。 |
| 图库漫画翻页 | 每个常规分类在夹具中有两页、每页 3 本，控制条为上一页、当前页/总页数、下一页。高度至少 65px，按钮至少 44px，横向间距 8px，首末页按钮按边界禁用。常规文本发现仍每批追加 3 本，接近列表尾部约 160px 或点「加载更多」触发，尾部显示累计数量。 |
| 搜书结果 | 文字搜书按同书名、同作者聚合，候选源按 ID 去重。每页 3 条，显示作品数与候选来源数。单源图库漫画结果卡同样显示封面、书名与详情链接。 |
| 详情字段 | `.detail-info` 先显示「书籍信息」，字段按「作者、状态、来源、最新、分组、目录」排列。每行至少 44px、1px 顶分割线、标签与值间距 8px。标签 11px、顶部内边距 12px，值 12px。空值保留标签及行高。来源、分组和目录行提供对应操作，底部保留「放入书架」和「阅读」。 |

### 章节目录

图文详情与阅读器目录读取同一份章节数组，按原顺序显示标题。原生章节 `<button>` 可用 Tab 聚焦，Enter 或空格打开。Flutter 两处目录共用章节数据并以 `chapterUrl` 作为稳定键。

| 入口 | 结构与尺寸 | 交互与定位 |
| --- | --- | --- |
| 详情「查看目录」 | `details.detail-catalogue` 中的 `summary` 高至少 44px，带章节计数。展开箭头转 90°。`#detail-chapters` 最大高 235px（手机 `27dvh`），上、下内边距 3px、12px。按钮占满宽，最小高 44px、字号 11px、5px 圆角、左右内边距 9px。 | 直接打开所选章。详情按钮使用 `data-detail-chapter-key` 和 `data-chapter-url`，图文章节的两项值均取 `chapterUrl`。焦点环为 2px `--accent`、偏移 2px，文字转绿。 |
| 阅读器「目录」 | 共用 `#contents-dialog` 和 `#chapter-list`。桌面从右侧打开，宽 360px、高 `100dvh`。手机为全宽底部抽屉，高 `82dvh`、上圆角 18px。列表内边距 `12px 17px 24px`。`.chapter-row` 最小高 49px、字号 12px、6px 圆角、横向内边距与间距 12px，序号列 24px，字号 10px。 | 当前章用 `--green-soft` 底、`--green` 字和 `aria-current`，打开目录时滚至当前章。焦点环沿用全局 2px `--accent`、偏移 4px。文字目录按钮带 `data-chapter-key` 和 `data-chapter-url`，本地文字无 URL 时使用索引作键。图文目录按钮由点击回调按共享数组索引取章，目前未带上述两项 `data-*` 属性。 |

[详情与文字目录](./prototype/js/05-detail.js) · [图文目录](./prototype/js/08-reader-image.js)

## 6. 触控与交互尺寸（实测）
- 常规触控目标最小 **44px**。图标按钮 44×44，`.button` 最小高 44px、左右 20px 内边距、8px 圆角，`.text-button` 和单行输入最小高 44px。阅读目录行 49px，文字阅读顶栏返回与底栏按钮 48px，分页按钮 44px。
- 状态和地区按钮为 40px，结果详情链接和图文流章节选择器为 36px。Flutter 可在保持视觉尺寸的同时扩大有效触控区。
- **悬浮导航抽屉（手机 / 平板，已落地）**：抽屉 `min(64vw, 240px)`、内侧圆角 18px；顶栏菜单按钮 44×44 为唯一视觉呼入口（另一入口为内容区横滑）；边缘把手已确认移除（U-18）；抽屉内固定「收起」按钮 ≥84×44（[shelf_components.dart:1195–1257](../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L1195-L1257)）；点遮罩不关闭。
- **图片旋转（仅 Flutter 图片阅读模式，已落地）**：主键最小热区 44px、底栏按钮高 48px、手机单行底栏 76px、角度徽标最小宽 40px（[image_rotation_controls.dart:28–44](../../../apps/reader/lib/features/reader/presentation/image_rotation_controls.dart#L28-L44)）。
- **漫画阅读（已落地，Web 原型 + Flutter）**：顶栏标题按钮最小高 44px、更多菜单按钮 44×44、底栏工具行与「画面」面板按钮最小 44px（[reader_page.dart:2260–2812](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2260-L2812)）；Web 原型图文流顶栏按钮最小高 44px、更多菜单项最小高 40px（[reader.css:95–97](./prototype/css/reader.css#L95-L97)）。
- **统一设置（已落地）**：设置行整行高 82px、手机 80px（[settings_page.dart:174–175](../../../apps/reader/lib/features/reader/presentation/settings_page.dart#L174-L175)），触控 ≥44×44。
- 图标：`.icon` 21px、`.small` 17px、`stroke-width:1.65` 圆头；按钮内 15–18px。
- 圆角：卡片/对话框 12–16px，按钮 6–8px，书封 `2px 5px 5px 2px`，标签 4px，推荐胶囊 20px。
- 动效：视图入场 `arrive .35s`（8px 上移淡入）；对话框 `dialog-in .22s`；既有微交互过渡 `.15s`–`.25s`（`.icon-button` 背景与颜色 `.18s`、`.button` 背景与位移 `.18s`、折叠箭头 `.18s`、开关滑块位移 `.18s`、`.toast` 透明度与位移 `.2s`、阅读顶栏与底栏 `.25s`；另有 `.source-entry` 背景 `.15s`、`.cover` 变换 `.24s`）；按钮按下 `translateY(1px)`。**以上为既有原型实测，只约束这些微交互；主题揭示、侧栏收展、搜索联想、悬浮抽屉、图片旋转与设置任务进度各有独立 token，见 §12，不得互相套用。**
- 装饰图标从无障碍树隐藏。降低动效时取消过渡与旋转，状态文字保持可读。焦点环、aria 口径与减少动效的统一条文见 §13。

## 7. 状态规范

| 状态 | 视觉与交互 |
| --- | --- |
| 发现加载 | `#discover-results` 内的 `.region-status` 显示「加载中…」，圆环 16×16px、2px 描边，底色 `--line`、活动弧 `--green`，约 0.8 秒一圈。圆环与 12px `--text` 文字相距 8px，提示下方留 14px。手机改用 11px 文字及 6px 内间距，下方留 10px。区域设 `aria-busy` 并降至 0.65 不透明度，完成后恢复。同页本地结果可在同一渲染周期内完成。 |
| 发现失败 | 在加载提示位置之后显示 `.region-error`，用 `role="alert"` 播报「加载失败」。沿用居中的空状态排版，上、下 65px，左右 15px，标题 21px，正文 12px，描边「重试」按钮上距 20px。保留已有结果时可显示缓存提示。重试沿用当前分类、页码与筛选。 |
| 无结果 | 书架无书时引导搜书，有书但筛选无匹配时引导清除筛选。发现目录在无可用源时引导管理书源或导入示例源，有源无匹配时提供清除筛选。发现书单无匹配用 21px 标题、12px 说明和「清除书单筛选」。搜书未提交时提供示例查询，提交后即使 0 条仍显示作品数并保留范围和查询。 |
| 外部静态源 | 普通静态发现入口显示「入口已记录，尚未连接书源」和「试用含本地书籍的示例源」。搜书的范围说明提示外部源只做静态记录。 |
| 导入错误 | `.field-error` 字号 11px、行高和预留高度 20px、上距 8px，使用 `--error-ink`。错误在粘贴输入下方播报，用户可改正后再次识别。 |
| 选中与展开 | 导航以 `--green-soft` 底、`--green` 字和 3px 左侧色条表示当前页，手机用图标下色点。分类项与目录行用绿色填充和文字，开关打开时轨道 `#66866a`、滑块右移 17px。来源折叠箭头在展开时旋转 90°。 |
| 焦点与悬停 | 全局 `:focus-visible` 用 2px `--accent` 焦点环，偏移 4px。组合输入外框在 `:focus-within` 时换色。悬停用 `--soft` 或 `--green-soft`；书封上移约 4px、轻微旋转并加强阴影。 |
| 禁用 | 按钮透明度 0.4。分页到首末页时禁用相应方向，仅有一个可选来源时禁用换源，仅一章可选时禁用图文流的章节选择。 |
| 试读退出 | 未加架时弹出「把这本书留在书架？」；「暂不加入，返回」清除临时会话并恢复来处。文字试读可显式加入书架并保留章节、进度和来源。图库漫画本地夹具加架会提示暂不支持。 |

Flutter 的键盘和读屏验收沿用来源可读名称、开关状态、选中与忙碌语义。导入、查找、分页、追加和错误在对应区域播报一次。重建内容后优先保留当前控件焦点，控件消失时移到相邻控件或区域标题。关闭详情、目录、导入及退出确认时归还触发点。图文流的章节与图片状态见 §8。

### 书源菜单与辅助状态

- 书源行的菜单按钮、右键、触屏长按和 `Shift+F10` 打开同一源的菜单。浮层离视口至少 8px，菜单项最小高 44px。触屏长按约 500ms，移动超过 10px 时取消触发。关闭时归还触发入口。
- Agent 接入显示「设计示意 · 未实际连接」，分别展示 MCP、调试 WebSocket、Web 服务的本地模拟状态。助手预设回复可停止或在同一轮重试，最终回复进入消息日志，生成状态独立播报。

## 8. 阅读排版（实测）

阅读入口按当前有效来源的 `bookSourceType` 选择布局。值为 `2` 时进入图文流，其余进入文字排版。用于图文走查的是导入后的图库漫画。旧样例《山野图记》（`imagePreviewBook`，id 15）的慢页茶屋来源为 `0`，现进入文字排版的「加载失败」状态。

### 文字阅读

- 正文容器 `.reading-article`：`width:calc(100% - 100px); max-width:690px; margin:0 auto; padding:129px 0 160px`（紧凑横屏 `W≥600 && H≤560` 顶距 `82px`；原型早期横屏规则写 `100px`，被后置 `82px` 覆盖，与 §4 一致）。
- 章节眉 `.chapter-kicker`：10px、字距 3px、`--read-muted`，前导 23px×1px 线；标题 `h1` 600 33px/1.6 衬线、字距 4px、下距 37px。
- `.prose`：`400 var(--reader-size)/var(--reader-line) var(--serif)`，字距 .5px，`text-align:justify`，`overflow-wrap:anywhere`；段落首行缩进 2em、段距 `1.15em`；首段不缩进且首字 `1.5em`、字重 500；章末居中 11px 字距 5px；上/下一章按钮 48px 高。
- 阅读顶栏：高 75px（紧凑横屏 `W≥600 && H≤560` 高 54px）、底色 `--read-paper`、居中书名 13px 衬线（超长省略），右上图标按钮悬停 `#8994791a`；底栏 `.reader-dock` 宽 `min(620px, calc(100% - 64px))`、高≥70px（紧凑横屏最小高 58px、`padding:5px 15px`、`bottom:9px`）、圆角 12、`--read-paper` 底；进度滑轨 2px、滑块 10px。
- 手机：正文左右 25px（<360 为 21px）、顶部 `108px + safe-top`、底部 145px；底栏贴底全宽、上圆角 14、`min-height:87px`；字号设置项：字号 step 20 基准、行距滑块 1.4–2.4 步 0.05、字体可选「书宋 / 黑体」、四种纸张。

### 小说沉浸阅读（reader-immersive，Flutter 侧已落地 · 参数待确认）

[reader-immersive/README.md](./reader-immersive/README.md) · [交互稿](./reader-immersive/index.html)。设计稿自述为提案 · 待用户确认，参数待确认（U-41～U-43）；翻页动画默认值已确认 cover（三选项滑淡 / cover / 无动画）。Web 原型 `prototype/` 未改动；Flutter 侧「隐藏状态栏」（默认关闭）、沉浸浮层与底部小进度已落地（[reader_page.dart:2013–2037](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2013-L2037)、[reader_page.dart:3889–3933](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3889-L3933)、[reader_style_panel.dart:287–318](../../../apps/reader/lib/features/reader/presentation/reader_style_panel.dart#L287-L318)），翻页动画设置 `pageTurnAnimation` 与 cover 跟手拖动已落地（默认 `cover`；[reader_settings.dart:145–153、203、276–277、344、364、425–429](../../../apps/reader/lib/features/reader/data/reader_settings.dart#L145-L153)、[reader_style_panel.dart:275–283](../../../apps/reader/lib/features/reader/presentation/reader_style_panel.dart#L275-L283)、[reader_page.dart:3555–3595](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3555-L3595)、[reader_page.dart:4099–4697](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L4099-L4697)，§16.6）。

- **浮层不重排**：正文始终使用同一个 `Stack`，顶栏与底栏独立于排版；切换菜单只变浮层可见性，不改正文约束、分页键与滚动偏移（同一行文字位移应为 **0 px**）。轻点正文中间 27%–73% 切换菜单；隐藏时底部保留 36px 高、12px 字的小进度（章名 + 章内页码 / 全书百分比，不响应点击），末页前百分比最多 99.9%。菜单淡入约 200 ms（暂定），顶栏距上 14px、底栏距下 18px。
- **隐藏状态栏（默认关闭）**：从底栏「界面」或「设置 → 界面设置」开启，只在阅读期间隐藏顶部系统状态栏，展开菜单仍沿用偏好，退出阅读恢复进入前状态；Android / iOS 需核验平台授权，桌面端禁用并说明仅适用于移动端。
- **翻页动画（已落地，已确认默认 cover）**：设置项「界面 → 翻页动画」提供 滑淡 / cover / 无动画 三档；**用户已确认默认 cover**——当前页整页跟手平移（木板感，以按下处为原点做相对位移、不跳变），下层目标页静止；接缝阴影约 28 px 从当前页边缘向下层渐隐，2 px 分界线与圆形手柄（直径 `max(44, 12% 跨页宽)`）贴当前页边缘同步移动；停手即停。进度以跨页宽为基准：**8 px 死区**（`dragDeadZone`）内不计进度、不建目标层，越过后进度 `= (|dx| − 8) / 跨页宽`，当前页位移仍 1:1 等于 `|dx|`；本章首页 / 末页没有目标页时只保留 **0.22 阻力跟手**（`boundaryResistance`），不画接缝与手柄，松手一律回弹、不整章跳转。松手进度 ≥ 35% 或同向速度 ≥ 400 px/s 完成，否则回弹，收尾均为 240 ms `easeOutCubic` 且接缝随进度更新；点击两侧或方向键自动播放仍为 280 ms 且用同一叠层视觉，接缝阴影与分界线可见、只隐藏手柄（`_CoverPageTurn`，[reader_page.dart:4099–4697](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L4099-L4697)），菜单与进度不跟着滑动；换章或重排直切、不重新分页。滑淡沿用 210 ms 淡变（`switchInCurve: easeOutCubic` 入 / `switchOutCurve: easeInCubic` 出）与 4.5% 短距离滑入（`easeOutCubic`）；无动画与减少动效直接替换。仅文字分页模式播放，滚动与图片阅读保留各自手势（U-43）。[交互稿](./reader-immersive/index.html) 与上述 Flutter 行为一致（死区、跨页宽进度、0.22 阻力回弹、手柄直径、自动播接缝与分界线、收尾接缝更新、跨章直切）。
- **自适应与无障碍**：减少动效时菜单与翻页立即切换；旧页最多保留一层且不接受触摸与读屏焦点（§12.3、§13.3、§13.4）。

### 纵向图文流
**口径更新（2027-01-02）**：下表为离线原型历史实测。漫画（图片）阅读的顶栏与底栏已改版：取消 `#image-flow-chapters` 章节选择器，目录入口移到顶栏标题按钮，更多菜单承载下载与「画面」，Flutter 底栏固定两行。以本章「漫画阅读体验优化（已落地 · 参数待确认）」小节为准；容器、文字块、图片块与状态 / 操作表仍有效。


| 组件 | 结构与视觉 |
| --- | --- |
| 容器 `#image-reader` | 填满阅读器。由工具栏与滚动区两个直接子节点组成，行高为 `auto minmax(0,1fr)`。Flutter 可用顶栏加剩余高度内的纵向滚动部件，横屏仍能滚到最后一个图文块。 |
| 工具栏 `#image-flow-toolbar` | 从左到右是 `#image-flow-back`「返回」、`#image-flow-toc`「目录」、`#image-flow-title` 当前章节、`#image-flow-chapters` 章节选择。项目居中对齐，间距 `clamp(4px,1.5vw,16px)`，左右内边距取 12px 和各侧安全区的较大值，顶部考虑上安全区。纸张底色，底部 1px `#8a957533` 分割线。 |
| 工具栏控件 | 返回与目录为 44px 最小高的文字按钮，左右内边距 8px。章标题占剩余宽，衬线 600、字号 `clamp(13px,2.4vw,18px)`、行高 1.4，单行省略并保留完整标题。章节选择器宽 `clamp(96px,30vw,220px)`、最小高 36px、圆角 6px，横向内边距 8px、字号 12px，1px `#8a957566` 描边，只有一个章节时禁用。 |
| 滚动区 `#image-flow-scroll` | 纵向滚动，最小高 0，左右内边距取 8px 与各侧安全区的较大值，底部留 20px 加下安全区。包含 `#image-flow-loading` 状态文本和 `#image-flow-blocks` 图文块容器。内容居中、宽 `min(100%,560px)`，首块上留 12px，块间距 12px。 |
| 文字块 `p.image-flow-text` | 按原始 `blocks` 顺序插入。左右内边距 8px、上下 6px，无外边距。字号、行高及字体沿用阅读设置，`--read-ink` 字色，保留换行，长文本可折行。 |
| 图片块 `figure.image-flow-image` | 同列等宽，`aspect-ratio:300/430`，无外边距。图像使用 300×430 尺寸声明、`object-fit:contain` 和可读替代文字。等待、加载和失败时均保留同样大小的占位，底色由 `--read-paper` 与 12% `--read-muted` 混合。 |

| 状态或操作 | 行为 |
| --- | --- |
| 首图加载 | 有图片块时在滚动区顶端 12px 居中显示「加载数据中...」。状态标签字号 12px，内边距 4px × 10px，6px 圆角，`--read-paper` 底、`--read-ink` 字。首图开始加载，成功或失败后隐藏这条提示。 |
| 顺序与预加载 | 首图立即加载。后续图使用以滚动区为根的 `IntersectionObserver`，上下各提前约一个滚动区高度触发。按内容顺序推进图片队列。跳到靠后的占位时将其前面尚未加载的图一并排队。窗口尺寸变化后按滚动区高度更新预加载范围。 |
| 单图失败 | 图片的 `data-image-state` 从 `waiting`、`loading` 到 `loaded` 或 `error`。失败在原占位中部叠加 `.image-flow-error`，显示「图片加载失败」及描边「重试」，维持滚动位置。提示用 `--error-ink`，字号 14px、行高 1.6，提示与按钮相距 12px，内边距 12px。重试只重新加载对应图块，其余图继续按序加载。 |
| 空章 | `div.image-flow-empty` 最小高 `min(240px,50dvh)`。提示「本章暂无图文内容」和「返回目录」居中，内边距与间距均为 12px。纯文字章按原样呈现文字块。 |
| 切章、返回 | 章节选择或目录按钮从共享章节列表定位，切章后从新章顶部开始。切章或实际退出后，清理旧章的可见性监听并忽略旧加载回调。退出试读时按 §7 恢复原分类和页码或搜索范围、查询及详情。 |

### 图片旋转（Flutter 图片阅读模式，已落地）

**范围**：仅 Flutter 图片阅读模式（`image_reader_page.dart` 的图片块与 `reader_page.dart` 的图片工具组）。Web 原型（`prototype/`）不新增旋转工具，图文流保持上文既有工具栏与控件；旋转设计稿的交互验证只在其独立稿 [comic-image-rotate/index.html](./comic-image-rotate/index.html) 进行。

- **控件**：图片底栏工具组新增「旋转图片」分体按钮。主键单击顺时针 `0° → 90° → 180° → 270° → 0°`；箭头打开方向菜单（向左 90°、向右 90°、重置、应用到本章，菜单顶部显示范围说明如「仅第 1 张 · 当前 90°」，含「设为全局默认」）。主键最小热区 44px、按钮高 48px；手机（`<600`）主键只留图标与角度徽标，360px 宽底栏单行 76px；右手模式镜像主键与箭头位置，旋转方向与阅读顺序不反转（[image_rotation_controls.dart:28–48](../../../apps/reader/lib/features/reader/presentation/image_rotation_controls.dart#L28-L48)（另见 1–48、161–303）、[reader_page.dart:2571–2585](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2571-L2585)）。
- **角度作用域**：单图显式值（含 0°）> 本章值 > 会话全局默认；按本章内图片位置（1 起序号）存储，同一 URL 在不同位置互不影响；「应用到本章」赋当前绝对角度并覆盖此前单图调整；只有「设为全局默认」写入 `ReaderSettings.imageQuarterTurns`（0…3，缺失或非法回退 0），且不改当前章其他图；切章 / 换源 / 退出清除临时值（[image_rotation_state.dart:1–149](../../../apps/reader/lib/features/reader/presentation/image_rotation_state.dart#L1-L149)、[reader_settings.dart:228–229、269](../../../apps/reader/lib/features/reader/data/reader_settings.dart#L228-L229)（另见 420–423））。
- **渲染与重排**：以 `RotatedBox(quarterTurns: …)` 参与布局，90° / 270° 交换宽高后按真实比例完整显示；旋转后重置共享缩放 `1.0` 并按图像锚点校正滚动位置与预加载范围（[image_reader_page.dart:731–767](../../../apps/reader/lib/features/reader/presentation/image_reader_page.dart#L731-L767)（另见 346–356））。
- **动效**：单次旋转 200 ms `easeOutCubic`（`kImageRotationTransitionDuration`，[image_rotation_controls.dart:46–47](../../../apps/reader/lib/features/reader/presentation/image_rotation_controls.dart#L46-L47)）；整章统一即时完成；减少动效时徽标直切、菜单不播动画（同文件 161–163、303）。是否对所有设备保留 200 ms 待确认（U-24）。
- **无障碍**：主键 `Semantics.label` 为「旋转图片」、当前角度作值或描述；变化后用单个 `liveRegion` 礼貌播报「已旋转 90°」或「已重置为 0°」；图标与重复徽标不朗读（[image_rotation_controls.dart:199–205](../../../apps/reader/lib/features/reader/presentation/image_rotation_controls.dart#L199-L205)（另见 267–271））。
- **待确认**：切章是否保留临时角度、是否开放双指旋转、200 ms 过渡与共享缩放复位是否符合连续阅读习惯（U-22～U-24）。
- **验证**：Flutter 测试用例数为 `image_reader_page_test` 23 例、`image_rotation_controls_test` 8 例、`image_rotation_state_test` 31 例、`reader_controls_flow_test` 5 例（按测试定义统计）；本轮环境无 `flutter` 命令，未重跑这些测试；真机、读屏与空章 / 失败态未验证。

### 漫画阅读体验优化（已落地 · 参数待确认）

**范围**：图片（漫画）阅读，Web 原型（[discovery.html:262–282](./prototype/discovery.html#L262-L282)、[08-reader-image.js](./prototype/js/08-reader-image.js)、[reader.css:73–104](./prototype/css/reader.css#L73-L104)）与 Flutter（`reader_page.dart`、`image_reader_page.dart`、`reader_image_cache.dart`、`book_download_manager.dart`）。取代上文「纵向图文流」表中工具栏与章节选择器两行的旧口径；文字阅读与图文流其余状态不变。

- **顶栏（两端一致）**：返回 + 标题 + 更多。标题即目录入口（`reader-image-title-toc`，单行省略、`Tooltip` 保留完整标题、最小高 44px），章节信息不再在标题、目录按钮与章节下拉里重复三遍；取消章节选择器（[reader_page.dart:2260–2328](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2260-L2328)、[discovery.html:264–267](./prototype/discovery.html#L262-L265)、[reader.css:73–77](./prototype/css/reader.css#L73-L77)）。
- **更多菜单**：换源 / 刷新 / 下载（已下载时显示「已下载」）/ 下载整本 / 夜读（日间阅读）/ 加入书架 / 画面 / 界面与设置（[reader_page.dart:2330–2467](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2330-L2467)）；Web 原型为「下载本章 / 清除下载」（[discovery.html:282–284](./prototype/discovery.html#L280-L282)）。
- **底栏（Flutter）**：固定两行，取消原 dock 行。工具行 = 旋转（分体按钮）/ 缩小 / 放大 / 适合窗口 / 本卷书签 / 画面，右手模式整行镜像；进度行 = 上一章 / 进度条与页码（只留页码，如「3/12 25.0%」，章节标题已在顶栏）/ 下一章（[reader_page.dart:2469–2497](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2469-L2497)、[2555–2629](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2555-L2629)、[2958–3153](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2958-L3153)）。
- **底栏（Web 原型）**：单行进度条 `#image-flow-progress`（上一章 / 进度条 + 页码（含「已下载」标记）/ 下一章，[reader.css:86–92](./prototype/css/reader.css#L86-L92)）；Web 原型不新增旋转、缩放与亮度工具（与上文「图片旋转」口径一致）。
- **「画面」面板**：亮度、旋转（四档 / 重置 / 应用到本章 / 设为全局默认）与缩放（缩小 / 放大 / 复位）收入底部面板；左侧不再常驻竖条遮挡画面；面板按钮最小 44px（[reader_page.dart:2670–2812](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2670-L2812)）。
- **沉浸与 chrome**：点画面中央（横向 27%–73%）切换 chrome，chrome 隐藏后顶 / 底栏不占位（[reader_page.dart:3230–3232](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3230-L3232)、[2016–2037](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2016-L2037)）；Web 原型复用 `.reader.controls-hidden`（[reader.css:93–94](./prototype/css/reader.css#L93-L94)、[08-reader-image.js:397](./prototype/js/08-reader-image.js#L397)）。chrome 隐藏时 Esc 恢复（[reader_page.dart:1539–1544](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1539-L1544)）。
- **黑边与列宽**：图块底色与阅读背景一致（`paper.background`），列宽 `clamp(0, 720)` 逻辑像素封顶、图片宽 = 列宽 × 缩放倍数（[image_reader_page.dart:772](../../../apps/reader/lib/features/reader/presentation/image_reader_page.dart#L772)、[844](../../../apps/reader/lib/features/reader/presentation/image_reader_page.dart#L844)、[997](../../../apps/reader/lib/features/reader/presentation/image_reader_page.dart#L997)）。不新增断点，窄屏仍满宽（§17.2）。
- **自动下一章**：滚到距底 ≤`max(80px, 视口高 / 3)` 自动切下一章；同一内容高度只触发一次，滚离底部或内容高度变化后重新武装；末章、章节加载中与退出中不触发；触发前先回顶（新章从章首挂载）并提示「正在加载下一章…」（[image_reader_page.dart:668–687](../../../apps/reader/lib/features/reader/presentation/image_reader_page.dart#L668-L687)、[reader_page.dart:780–804](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L780-L804)、[190–192](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L190-L192)）。Web 原型同阈值（`IMAGE_AUTO_NEXT_THRESHOLD`，[08-reader-image.js:363–386](./prototype/js/08-reader-image.js#L363-L386)）。当前无独立开关（U-34）。
- **图片磁盘缓存**：`ReaderImageCache`——文件名 `sha256(url).img`、默认上限 512 MiB、超限按文件修改时间升序淘汰、命中刷新修改时间（LRU）、刚写入的文件始终保留、写操作串行；失败落回网络加载（[reader_image_cache.dart:12–22](../../../apps/reader/lib/features/reader/data/reader_image_cache.dart#L12-L22)、[128](../../../apps/reader/lib/features/reader/data/reader_image_cache.dart#L128)、[177–196](../../../apps/reader/lib/features/reader/data/reader_image_cache.dart#L177-L196)）。
- **离线下载**：`BookDownloadManager`——单章 `downloadChapter`、整本按目录串行 `downloadBook`、`cancel`、`removeBook`、进度事件（已完成 / 总图片数）、单图失败重试一次、已下载章节索引持久化到 `book_downloads.json`（[book_download_manager.dart:1–10](../../../apps/reader/lib/features/reader/data/book_download_manager.dart#L1-L10)、[139](../../../apps/reader/lib/features/reader/data/book_download_manager.dart#L139)、[184](../../../apps/reader/lib/features/reader/data/book_download_manager.dart#L184)、[192](../../../apps/reader/lib/features/reader/data/book_download_manager.dart#L192)、[240](../../../apps/reader/lib/features/reader/data/book_download_manager.dart#L240)、[252](../../../apps/reader/lib/features/reader/data/book_download_manager.dart#L252)）。入口为阅读页更多菜单「下载 / 下载整本」，外部 `onDownload` 回调优先（[reader_page.dart:1483–1537](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1483-L1537)、[2433–2442](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2433-L2442)）。Web 原型以 `localStorage` 前缀 `modu.downloaded.` 模拟离线保存与清除（[08-reader-image.js:6](./prototype/js/08-reader-image.js#L6)、[24](./prototype/js/08-reader-image.js#L24)、[201–224](./prototype/js/08-reader-image.js#L201-L224)）。
- **待确认**：自动下一章开关与阈值（U-34）、图片缓存上限与清理入口（U-35）、下载范围与取消 / 续传（U-36）、底栏两行与「画面」面板收纳（U-37）。
- **验证**：本轮新增 `reader_image_cache_test.dart`、`book_download_manager_test.dart` 并更新 `image_reader_page_test.dart`、`reader_tuku_flow_test.dart` 等；文档回写环境未运行 `flutter test`，真机手势、真实网络下载与读屏未验证（§17.8）。

### 应用更新与通知栏下载进度（已落地 · 参数待确认）

**范围**：Flutter 设置 →「应用更新」分组的动作按钮与更新对话框（[settings_app_update_section.dart:760–880](../../../apps/reader/lib/features/reader/presentation/settings_app_update_section.dart#L760-L880)、[app_update_progress_button.dart:1–191](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L1-L191)），以及六端系统通知（Dart [app_update_notifier.dart:1–133](../../../apps/reader/lib/services/app_update/app_update_notifier.dart#L1-L133) + 六端原生实现）。Web 原型（`prototype/`）不承载应用更新下载与系统通知，仅在独立设计稿 [app-update-progress/index.html](./app-update-progress/index.html) 演示；该稿自述仍为「提案 · 待用户确认」，本轮已按其取值落地按钮修复与通知服务，未确认参数见 U-38～U-40。

- **动作按钮（修复）**：取消下载与进度百分比按钮统一 **8px 圆角、最小高 44px**（最小宽 44px、内边距 20 / 10、图标 18、图文间距 8；`kAppUpdateActionRadius=8`、`kAppUpdateActionMinHeight=44`，[app_update_progress_button.dart:8–32](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L8-L32)）。进度填充按整个按钮的圆角裁剪（`clipBehavior: Clip.antiAlias` + `backgroundBuilder` 内的 `ClipRRect` + `FractionallySizedBox` 左向右填充），0% 无残留、100% 四角完整，修复此前 `ColoredBox` 直角填充盖住圆角的问题（[app_update_progress_button.dart:107–166](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L107-L166)）。
- **进度文字分色**：仅 `downloading` 阶段用 `ShaderMask`（`blendMode: BlendMode.srcIn`、`stops: [value, value]`）把文字分成两色：填充侧 `ShelfPalette.onAccent`、未填充侧 `ShelfPalette.text`；数字始终以按钮为中心；校验与完成阶段填充满格、不启用分色（[app_update_progress_button.dart:147–159](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L147-L159)）。
- **阶段与只读**：`AppUpdateProgressButtonPhase` = `ready / downloading / verifying / completed`，仅 `ready` 接受点击；下载 / 校验 / 完成阶段禁止重复提交（[app_update_progress_button.dart:5–6、93–111、168–171](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L5-L171)）；进度按钮宽度预留 `80 + 4 × textScale(15)` 并由 `FittedBox` 缩放（[app_update_progress_button.dart:69–80](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L69-L80)）。进度卡保留「已下载 24%」「字节容量」与「校验完成前不会开始安装」等文案：圆角 14、内边距 14、轨道高 8、轨道圆角 999（[settings_app_update_section.dart:1097–1180](../../../apps/reader/lib/features/reader/presentation/settings_app_update_section.dart#L1097-L1180)）。
- **通知服务**：Dart `AppUpdateNotifier` 只做通道封装与取消回调分发，通道 `legado/app_update_notification`，方法 `showProgress`（`title` / `body` / `progress` / `indeterminate` / `cancellable`）、`showComplete`、`showFailed`、`dismiss`，原生回 `cancelRequested`；`PlatformException` 与 `MissingPluginException` 静默忽略，通知不阻断下载与安装（[app_update_notifier.dart:1–17、82–123](../../../apps/reader/lib/services/app_update/app_update_notifier.dart#L1-L123)）。
- **通知接入与节流**：`AppUpdateManager` 构造时接入通知器并转发取消回调（[app_update_manager.dart:186–206](../../../apps/reader/lib/services/app_update/app_update_manager.dart#L186-L206)）；进度通知按 **500 ms 或进度变化 ≥1%** 节流（`appUpdateNotificationInterval` / `appUpdateNotificationProgressStep`，[app_update_manager.dart:33–37](../../../apps/reader/lib/services/app_update/app_update_manager.dart#L33-L37)），下载开始 / 进入校验 / 阶段变化强制刷新；完成、失败、取消分别通知或撤回（[app_update_manager.dart:1348–1418](../../../apps/reader/lib/services/app_update/app_update_manager.dart#L1348-L1418)）。**注意**：设计稿建议「每秒至多刷新一次」，实现取 500 ms（U-38）。
- **六端原生能力矩阵（实现现状）**：

| 端 | 当前实现 | 未实现 / 待确认 | 锚点 |
| --- | --- | --- | --- |
| Android | 通知渠道 `app_update`（`IMPORTANCE_LOW`）、固定通知 ID 1001 原位刷新、`setProgress` 进度条、展开后取消动作经应用内广播回 `cancelRequested`；Android 13+ 首次展示进度时请求一次通知权限，无权限静默降级 | 前台服务（`dataSync`）与系统时限未评估 | [AppUpdateNotificationChannel.kt:124–155、207–313](../../../apps/reader/android/app/src/main/kotlin/dev/example/legado_cross/AppUpdateNotificationChannel.kt#L124-L313) |
| Windows | WinRT Toast 进度条（含不确定进度）、固定 tag / group 原位刷新，取消动作（background activation） | 免安装注册与冷启动激活未验证 | [flutter_window.cpp:41–47、603–660、928–950](../../../apps/reader/windows/runner/flutter_window.cpp#L603-L660) |
| macOS | 文本通知（`UNUserNotificationCenter`）+ Dock 角标百分比（`NSDockTile.badgeLabel`），进度分类带取消动作；完成 / 失败清角标 | 仅文本，无系统进度条 | [AppDelegate.swift:50–160](../../../apps/reader/macos/Runner/AppDelegate.swift#L50-L160) |
| Linux | GNotification 文本（固定通知 ID 原位替换）+ 取消按钮（`g_notification_add_button`），取消回 `cancelRequested` | 无系统进度条；本轮唯一在本地编译验证的端 | [my_application.cc:115–185](../../../apps/reader/linux/runner/my_application.cc#L115-L185) |
| iOS | 文本通知（`UNUserNotificationCenter`）+ 进度分类取消动作；iOS 无应用内下载，仍为版本提醒 / 打开发布页 | Live Activity、锁屏与灵动岛进度未实现（U-40） | [AppDelegate.swift:120–200](../../../apps/reader/ios/Runner/AppDelegate.swift#L120-L200) |
| 鸿蒙（HarmonyOS） | ArkTS `notificationManager` 通知（固定 ID、`SERVICE_INFORMATION` 槽位、`BASIC_TEXT` + `additionalText` 百分比）、取消操作按钮（`actionButtons` + WantAgent）；进度模板 `downloadTemplate` 不可用时降级为文本 | 进度模板实际渲染、系统版本与授权、冷启动回调未在真机验证（U-40） | [AppUpdateNotificationPlugin.ets:100–300](../../../apps/reader/ohos/entry/src/main/ets/appupdate/AppUpdateNotificationPlugin.ets#L100-L300) |

- **待确认**：通知刷新频率与保留时长（U-38）、按钮尺寸与圆角（U-39）、iOS Live Activity 与鸿蒙版本要求（U-40）。
- **验证**：`app_update` 相关 Dart 测试 446 例通过、`flutter analyze` 零 issue；原生代码除 Linux 外均未在本地编译验证（由 CI 构建验证）；六端通知的真机展示与点击、系统主题与字号、读屏未验证（§17.8）。
- **受影响端 / 断点 / 输入方式**（§14 强制清单）：Flutter 客户端 `apps/reader/`（「设置 → 应用更新」分组与更新对话框）与六端原生代码；Web 原型 `prototype/` 无对应入口（仅独立设计稿）；断点沿用 §17.2 的三档与紧凑横屏，不新增断点；触控、鼠标、键盘与混合设备（按钮 Tab / Enter / 空格，语义见 §13.3–§13.4）。**未验证**：真机通知、iOS 与鸿蒙能力差异、读屏（§17.8）。

## 9. 封面与素材
- 书封比例 **300:430**（`aspect-ratio:300/430`，`img width=300 height=430`）；圆角 `2px 5px 5px 2px`；阴影 `2px 5px 7px #233c2426, 0 1px 2px #0002`；伪元素书脊高光与 1px 内描边保留；悬停阴影 `3px 11px 16px #233c2429`。
- 封面宽度。书架网格满列，列表 60px。宽版发现结果约占行宽 21%，搜索结果 84px。`C≤990` 时结果 69px，`C≤760` 时 84px，手机 70px（带排名的条目为 61px）。详情 112px（手机 96px），书架查找 39×56，退出预览 69px。
- 无插画封面回退 `.type-cover`：纯底色 `--cover-bg` + 字色 `--cover-ink`，顶部小字「墨读 · 小集」、100cqw 容器单位排版书名（`clamp(11px,17cqw,35px)`）与作者，内描边 `inset:6% 8%`，线稿纹样 `.cover-ornament`（内联 SVG，非外链）。
- 续读卡插画 `.hero-art` 占右 77% 宽、`object-fit:cover`、`object-position:72% 52%`（手机 100% 宽、73% 52%），左侧 `linear-gradient(90deg,var(--hero) 0%,var(--hero) 25%,transparent 60%)` 渐隐；暗色加 `brightness(.73) saturate(.85)`。

## 10. 图片与素材边界
- 原型用 `art/fog-harbor.svg` 作续读卡插画，`art/01.svg` 到 `art/11.svg` 作封面。id 12–15 使用 `.type-cover` 排版封面。图库漫画图文流复用本地 `art/03.svg` 到 `art/11.svg`，图标来自内联 `<symbol>`。
- 当前交接源码和素材位于 `prototype/`。历史浏览器实测使用当时的快照。交付引用相对路径以支持离线打开。[原型](./prototype/discovery.html) · [素材](./prototype/art/)
- 交接稿使用相对路径的本地素材和系统字体。插画、虚构书目、示例域名、正文与 `localStorage` 键 `modu-discovery-offline-v1` 供设计演示。正式实现取书源封面或使用排版封面回退。
- 导入确认存储整理后的源记录，包括名称、规范化地址、分组、开关、静态分类条目及用于回放的字段。完整原始输入仅供本次解析。`@js:`、图片提取来源与 `Referer` 作为夹具中的数据形态。图文流从现成的块数组读取本地素材。[样稿能力边界](./README.md#样稿能力边界)
- Agent 保存接入模式。服务的模拟连接结果和计时、助手会话状态随页面刷新重置。

## 11. 录屏对应的三条路线

以下为当前墨读走查路径。录屏记录的是对应操作的历史取证。[录屏实测](./verification.md#legado-真机录屏实测)

**路线数量的口径**：本章三条是**录屏取证路线**（发现到详情、搜索与书源管理、图片阅读）。[三端预览器](./index.html) 提供的是**四条用户任务路线**（`index.html:308-311`：`task-browse` 导入书源到阅读、`task-search` 搜书选来源、`task-read` 试读后决定是否加架、`task-sources` 管理和复用已有源），[历史实测](./verification.md) 中的「路线一至四」指后者。两者用途不同，不合并计数；交接索引的「从导入走到阅读」是预览器的默认路线。

### 发现到详情

导入图库漫画后从「看分类」进入，选「连载中」「日本」「恋爱」并翻到第 2 页。通过结果卡的「详情链接」进入详情，核对封面、书名及作者后的状态行。返回原书单核对分类选择、页码与滚动位置。

### 搜索与书源管理

核对导入摘要中的书源名称、地址、类型和启用状态。保存后从「在此搜书」进入单源范围，输入图库漫画夹具的完整书名查找。通过源行的「去搜书」也可进入对应范围。普通文本源可用「潮汐档案」检查合并、详情选源和退回搜书结果。

### 图片阅读

图库漫画的目标书在详情和阅读器目录均有 12 话。第一话按顺序显示旁白和六张图。核对键盘可选章、工具栏保留在滚动区外、手机横屏时可达末图，以及退出时保留原书单。空章和失败态验收按 §8 检查返回目录和单图重试。完整操作见交接首屏。[三端预览器](./index.html)

## 12. 动效规范（统一）

本章统一此前分散在 §6 与三份新设计稿中的时长与缓动。**原则**：不同语义的动效不共用一套时长；旧的 `.15s`–`.25s` 只约束既有微交互，不得套用到主题揭示、侧栏收展或搜索联想上。

### 12.1 动效 token 表

| 用途 | 时长 | 缓动 | 来源 | 状态 |
| --- | --- | --- | --- | --- |
| 主题圆形揭示（只裁剪 `::view-transition-new(root)` 的 `clip-path` 半径） | **550 ms** | `cubic-bezier(.38,0,.22,1)` | [circular-theme-reveal](./circular-theme-reveal/README.md):36 | 已落地 · 视觉细节待确认（U-01～U-04） |
| 主题揭示降级（减少动效、缺 `startViewTransition`、快照失败、伪元素动画不支持） | 0（即时切换） | — | [circular-theme-reveal](./circular-theme-reveal/README.md):55 | 已落地 · 视觉细节待确认（U-01～U-04） |
| 侧栏选中槽滑动（凹槽跟随） | 220 ms | `cubic-bezier(.22,.8,.28,1)`（与 260 ms 行同一曲线，稿中 `--motion-curve`） | [sidebar-navigation](./sidebar-navigation/README.md):48 | 已落地 · 参数待确认（U-07） |
| 侧栏页面退让（展开、收起同时变化） | 260 ms | `cubic-bezier(.22,.8,.28,1)` | [sidebar-navigation](./sidebar-navigation/README.md):49 | 已落地 · 参数待确认（U-07） |
| 侧栏悬浮子菜单 | 停留 140 ms 打开；斜穿相邻行保留 220 ms；离开两区 260 ms 后关闭 | 沿用侧栏缓动 | [sidebar-navigation](./sidebar-navigation/README.md):50 | 已落地 · 参数待确认（U-07） |
| 按钮换位（收展键与槽位换边，正文边距平移） | 260 ms | 沿用侧栏缓动 | [sidebar-navigation](./sidebar-navigation/README.md):52 | 已落地 · 参数待确认（U-07） |
| 搜索联想出现（淡入并向下移动 3px）；收起 | 150 ms；关闭立即生效 | 未指定（沿用稿中取值，待确认） | [search-suggest](./search-suggest/README.md):32 | 已落地 · 参数待确认（U-10） |
| 搜索联想匹配防抖 | 200 ms（可在 150–250 ms 调整） | — | [search-suggest](./search-suggest/README.md):58 | 已落地 · 参数待确认（U-10） |
| 悬浮抽屉开合（松手或点击） | 260 ms（拖动过程 0 ms 跟手） | `cubic-bezier(.22,.8,.28,1)`（沿用侧栏曲线） | [sidebar-overlay](./sidebar-overlay/README.md):57；[responsive.css:129–137](./prototype/css/responsive.css#L120-L127)、[sidebar_navigation.dart:55–57](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L55-L57)（另见 937–939） | 已落地（原型 + Flutter）；时长沿用侧栏 U-07，阈值与采样见 U-19 |
| 悬浮抽屉遮罩淡入淡出（`opacity`） | **200 ms** | `linear` | [sidebar-overlay](./sidebar-overlay/README.md):57；[responsive.css:124](./prototype/css/responsive.css#L115) | 已落地 · 参数待确认（U-20） |
| 漫画单图旋转 | **200 ms** | `easeOutCubic`（整章统一即时完成） | [comic-image-rotate](./comic-image-rotate/README.md):49；[image_rotation_controls.dart:46–47](../../../apps/reader/lib/features/reader/presentation/image_rotation_controls.dart#L46-L47) | 已落地（仅 Flutter 图片阅读模式）· 参数待确认（U-24）；减少动效时直切 |
| 漫画阅读 chrome 显隐（顶栏、底栏与图文流进度条） | `.25s` | 默认 `ease` | 本文件 §8「漫画阅读体验优化」；[reader.css:73、86、93–94](./prototype/css/reader.css#L93-L94) | 已实测（Web）；Flutter 复用既有顶 / 底栏动画 |
| 文字阅读菜单与小进度淡入淡出（reader-immersive，Flutter 已落地） | 200 ms（暂定；实现取 `ReaderMotion.fast` 180 ms） | `ReaderMotion.enter`（实现） | [reader-immersive/README.md](./reader-immersive/README.md)「菜单与小进度」；[reader-immersive/index.html](./reader-immersive/index.html)；实现 [reader_page.dart:3889–3933](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3889-L3933) | 已落地 · 参数待确认（U-41）；减少动效时即时切换 |
| 文字阅读翻页动画 cover（默认） | 跟手拖动 0 ms（拖动过程即时、停手即停）；收尾 240 ms `easeOutCubic`；点击自动播放 280 ms（`_CoverPageTurn.duration`） | cover 跟手与收尾用 `easeOutCubic`（[reader_page.dart:4099–4697](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L4099-L4697)）；滑淡 210 ms、`switchInCurve: easeOutCubic` 入 / `switchOutCurve: easeInCubic` 出，4.5% 滑入 `easeOutCubic`（[reader_page.dart:3572–3578](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3572-L3578)、[reader_page.dart:3597–3610](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3597-L3610)） | [reader-immersive/README.md](./reader-immersive/README.md)「翻页动画」 | 已落地（Flutter）· 参数待确认（U-43）；已确认默认 cover（用户决定，2027-01-02）；8 px 死区与 `(|dx| − 8) / 跨页宽` 进度、章首章末 0.22 阻力回弹、手柄直径 `max(44, 12% 跨页宽)`、自动播接缝与分界线仅隐手柄、收尾接缝随进度更新；滑淡沿用 210 ms / 4.5%，无动画、减少动效、换章与重排直切；交互稿与 Flutter 行为一致；Web 原型未改动 |
| 漫画自动下一章提示（「正在加载下一章…」） | 沿用既有 Toast `.2s` | 默认 `ease` | 本文件 §8；[reader.css:84–85](./prototype/css/reader.css#L84-L85) | 已落地 · 参数待确认（U-34） |
| 设置分组内容进入 / 设置对话框 / 任务进度变化 | 350 / 220 / 180 ms | 未指定 | [settings-module](./settings-module/README.md):81 | 设计稿定稿 · 待用户确认（本次落地未新增 350/220/180 常量：Web 复用既有 `settings-row` 微交互，Flutter 未见对应常量） |
| 应用更新进度按钮填充与文字分色 | 180 ms（`ReaderMotion.fast`） | `ReaderMotion.enter` | [app_update_progress_button.dart:73–80](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L73-L80) | 已落地 · 参数待确认（U-39）；减少动效时直切 |
| 应用更新通知刷新节流 | 500 ms 或进度变化 ≥1%；阶段变化立即刷新 | — | [app_update_manager.dart:33–37](../../../apps/reader/lib/services/app_update/app_update_manager.dart#L33-L37) | 已落地 · 参数待确认（U-38；设计稿建议每秒至多一次） |
| 视图入场 `arrive` | 350 ms | `ease`（8px 上移淡入） | 本文件 §6（[tokens-base.css](./prototype/css/tokens-base.css):84） | 已实测 |
| 对话框 `dialog-in` | 220 ms | `ease` | 本文件 §6（[tokens-base.css](./prototype/css/tokens-base.css):87） | 已实测 |
| 既有微交互过渡（`.icon-button` 背景与颜色、`.button` 与助手按钮背景与位移、折叠箭头、开关滑块、`.toast` 透明度与位移） | `.18s` / `.2s` | 默认 `ease` | 本文件 §6（[tokens-base.css](./prototype/css/tokens-base.css):35、37、102；[shelf-discover.css](./prototype/css/shelf-discover.css):80、191；[sources.css](./prototype/css/sources.css):17；[assistant-connect.css](./prototype/css/assistant-connect.css):42） | 已实测 |
| 阅读顶栏与底栏显隐（`.reader-topbar`、`.reader-dock`） | `.25s` | 默认 `ease` | 本文件 §6（[reader.css](./prototype/css/reader.css):6、26） | 已实测 |
| 按钮按下位移 | `translateY(1px)` | — | 本文件 §6 | 已实测 |
| 区域加载圆环 `region-spin` | 0.8 s / 圈 | `linear` | 本文件 §7（[tokens-base.css](./prototype/css/tokens-base.css):107） | 已实测 |
| Flutter `ReaderMotion` 现有动效 | 180 / 320 / 520 ms | 保留原值 | [circular-theme-reveal](./circular-theme-reveal/README.md):50（`reader_theme.dart:561–571`） | 已实测；主题揭示另加专用常量 |

### 12.2 旧的 `0.15s–0.25s` 的适用边界

- 适用于：`.icon-button` 悬停背景与颜色、`.button` 背景与按下位移、`.toast` 透明度与位移，以及 §6 已列的同类既有微交互。
- **不适用**于：主题圆形揭示（550 ms）、侧栏收展与选中槽（220 / 260 ms）、搜索联想（150 ms 出现、200 ms 防抖）。
- Flutter 主题揭示需要新增专用常量 `Duration(milliseconds: 550)` 与 `Cubic(0.38, 0, 0.22, 1)`，`ReaderMotion` 里现有的 180 / 320 / 520 ms 保留原值，不因本条改动（[circular-theme-reveal](./circular-theme-reveal/README.md):50）。

### 12.3 减少动态效果与降级（统一）

- Web：`prefers-reduced-motion: reduce` 同时覆盖普通元素与过渡伪元素；`matchMedia` 在启动前和偏好变更时检查，开启后立即结束过渡（[circular-theme-reveal](./circular-theme-reveal/README.md):29）。原型 [responsive.css:402–406](./prototype/css/responsive.css#L402-L406) 已同时关闭普通元素与 `::view-transition-*` 过渡伪元素动效；Web 原型已按本节接入圆形揭示与 `matchMedia` 偏好监听（[09-theme-connect.js:9–48](./prototype/js/09-theme-connect.js#L9-L48)）。
- 降级选择：墨读主题切换在「减少动效、缺少 `document.startViewTransition`、快照失败、伪元素动画不支持」任一条件下**直接切换**（即时），不同位 Atlas 的 360 ms `fadeTheme`，避免正文与纸色在过渡中出现低对比（[circular-theme-reveal](./circular-theme-reveal/README.md):55）。
- Flutter：`MediaQuery.disableAnimationsOf(context)` 为真、或抓图失败时直接切换；结束、取消、旋转、退出时释放图像与控制器（[circular-theme-reveal](./circular-theme-reveal/README.md):50）。
- 侧栏：开启系统「减少动态效果」后取消位移过渡，保留选中反馈与跨区容错时间（[sidebar-navigation](./sidebar-navigation/README.md):55）。
- 悬浮抽屉：开启减少动态效果后抽屉即时开合（[sidebar_navigation.dart:935–939](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L935-L939)）；图片旋转徽标直切、菜单不播动画（[image_rotation_controls.dart:161–163](../../../apps/reader/lib/features/reader/presentation/image_rotation_controls.dart#L161-L163)（另见 303））。
- 搜索联想：减少动效时取消位移、渐变与旋转，保留加载文字（[search-suggest](./search-suggest/README.md):32）。
- 文字阅读（reader-immersive）：开启减少动效后菜单与小进度即时切换，翻页 cover 直接显示目标页并保留原动画选项（[reader-immersive/README.md](./reader-immersive/README.md)「翻页动画」）。

### 12.4 主题揭示的六项对齐（Atlas 对齐条件）

1. `::view-transition-group(root)` 设 `animation:none`，新旧快照同时禁用默认动画与混合；只对上层 `::view-transition-new(root)` 的 `clip-path` 做圆形裁剪。
2. 半径取最远角距离向上取整后补 4px，余量覆盖子像素边沿，按当前视口尺寸计算：`Math.ceil(Math.hypot(Math.max(x, innerWidth - x), Math.max(y, innerHeight - y))) + 4`。
3. 圆心取按钮的 `getBoundingClientRect()` 视口中心；「我的」整行作为按钮时圆心在行中心，键盘与鼠标结果一致。
4. `::view-transition { pointer-events:none }`，过渡层不拦截后续点击。
5. `prefers-reduced-motion` 同时覆盖普通元素与过渡伪元素，并配合 JS `matchMedia` 即时结束。
6. 连点先 `skipTransition()`，由最近一次请求接管；序号拦截过期回调，两次点击回到初态则不再播动画；旧过渡结束时只释放自身引用。

三项主题入口的尺寸与可访问名称见 §13.3。

## 13. 无障碍统一要求

### 13.1 焦点环与焦点管理

- Web 全局 `:focus-visible` 为 2px `--accent`、偏移 4px（[tokens-base.css](./prototype/css/tokens-base.css):25）；详情目录入口用偏移 2px、阅读目录用偏移 4px（§5）。Flutter 用 2 逻辑像素焦点边框（[circular-theme-reveal](./circular-theme-reveal/README.md):21）。
- 复用同一按钮节点以保持焦点：主题切换、搜索框提交后焦点移至结果摘要，校验失败保留输入焦点；关闭详情、目录、导入、退出确认时归还触发点（§7、[search-suggest](./search-suggest/README.md):39）。
- 重建内容后优先保留当前控件焦点；控件消失时移到相邻控件或区域标题（§7）。

### 13.2 触控下限（统一口径）

- **通则：常规触控目标最小 44px**；图标按钮 44×44，`.button` 最小高 44px，`.text-button` 与单行输入最小高 44px，阅读目录行 49px，阅读顶栏返回与底栏按钮 48px，分页按钮 44px（§6）。
- 已知例外（保留，不扩散）：状态与地区按钮 40px；结果详情链接、图文流章节选择器 36px（§6）。Flutter 可在保持视觉尺寸的同时扩大有效触控区。
- 三项新设计稿一律满足 ≥44px，不新增例外：主题入口 44×44 / 设置行整行高 ≥82px（≤599px 时 80px）；侧栏入口高 48px、热区 ≥44px；联想整行可点、触控区 ≥44×44px（[circular-theme-reveal](./circular-theme-reveal/README.md):15–17、[sidebar-navigation](./sidebar-navigation/README.md):40、[search-suggest](./search-suggest/README.md):29）。

- **应用更新（已落地）**：取消下载与进度按钮统一圆角 8px、最小高 44px、最小宽 44px，内边距 20 / 10，不新增触控例外（[app_update_progress_button.dart:8–32](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L8-L32)）。

### 13.3 aria / role 口径

| 部件 | 语义要求 | 来源 |
| --- | --- | --- |
| 应用更新进度按钮与通知 | 进度按钮只读并报告禁用；`Semantics(label: '正在下载', value: 目标百分比)` 取目标进度而非补间中间值，图标与重复数字不朗读；通知正文与动作各自独立、阶段变化播报一次；通知权限关闭时降级为应用内操作 | [app_update_progress_button.dart:98–105、168–171](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L98-L171)；[app-update-progress/README.md](./app-update-progress/README.md)「自适应与无障碍验收」 |
| 搜书输入框 | `role="combobox"`、`aria-autocomplete="list"`、`aria-expanded`、`aria-controls`；只在存在活动项时才设 `aria-activedescendant` | [search-suggest](./search-suggest/README.md):36 |
| 联下列表 | `role="listbox"`；每行唯一 ID、`role="option"`、`aria-selected`；加载与空态文字独立于选项；`aria-live="polite"` 播报加载、建议条数与空态 | [search-suggest](./search-suggest/README.md):36、39 |
| 主题按钮 | 可访问名称随主题变化：Web「切换夜间模式 / 切换日间模式」，Flutter「切换阅读夜间主题 / 切换阅读日间主题」；Web 沿用 `data-action="theme"`；状态区播报当前主题；设置行用 `aria-describedby` 补充开关状态 | [circular-theme-reveal](./circular-theme-reveal/README.md):15–17、54 |
| 侧栏导航项 | 当前项保留 `aria-current="page"`；选中态 3px 左色条 + `--green-soft` 底 + `--green` 字；装饰图标对读屏隐藏 | [sidebar-navigation](./sidebar-navigation/README.md):40、48；§7 |
| 分类 chip | 选中项 `aria-pressed` | §5「状态、地区、题材」 |
| 区域加载 | 容器设 `aria-busy` 并降至 0.65 不透明度；圆环 `aria-hidden`，文字才是内容 | §7；[tokens-base.css](./prototype/css/tokens-base.css):105、115 |
| 加载失败 | `role="alert"` 播报「加载失败」 | §7 |
| 装饰图标 | 从无障碍树隐藏；朗读语义由按钮名称承担 | §6；[circular-theme-reveal](./circular-theme-reveal/README.md):54 |
| 悬浮抽屉 | 展开时 Web 抽屉 `role="dialog"` + `aria-modal="true"`，Flutter `Semantics(scopesRoute, namesRoute, label:'导航菜单')`；正文 `inert`（`IgnorePointer` + `ExcludeSemantics` + `BlockSemantics`）隔离点击与语义；菜单键带 `aria-expanded`、`aria-controls`（边缘把手已移除，U-18）；遮罩 `tabindex="-1"` 不聚焦 | [sidebar_navigation.dart:943–944](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L943-L944)（另见 1026–1027、1060–1065）；[02-nav.js:55–66](./prototype/js/02-nav.js#L55-L66)、[discovery.html:80–86](./prototype/discovery.html#L80-L84) |
| 图片旋转 | 主键 label「旋转图片」，当前角度作值或描述；变化后 `liveRegion` 播报「已旋转 90°」/「已重置为 0°」；图标与徽标不朗读；禁用时语义报告禁用 | [image_rotation_controls.dart:199–205](../../../apps/reader/lib/features/reader/presentation/image_rotation_controls.dart#L199-L205)（另见 267–271） |
| 漫画阅读顶栏与更多菜单 | 标题按钮即目录入口，`aria-haspopup="dialog"`，完整标题由 `Tooltip` / `Semantics` 保留；更多按钮 `aria-label="更多操作"`、`aria-haspopup="menu"`、`aria-expanded`、`aria-controls="image-flow-menu"`，菜单项 `role="menuitem"`；自动下一章提示与页码用 `role="status"` / `aria-live="polite"` 播报，不逐帧播报 | [discovery.html:262–282](./prototype/discovery.html#L262-L282)、[08-reader-image.js:363–386](./prototype/js/08-reader-image.js#L363-L386)；Flutter [reader_page.dart:2260–2328](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2260-L2328) |
| 文字阅读浮层与小进度 | 顶栏 / 底栏浮层隐藏后立即停止接收输入，焦点回正文；小进度不响应点击、不朗读；打开界面面板时其余区域不可操作，Esc 先关闭面板并归还焦点；翻页旧页不接受触摸与读屏焦点 | [reader-immersive/README.md](./reader-immersive/README.md)「菜单与小进度」「翻页动画」 |
| 设置目录与分组 | 目录行 `aria-current` 标记当前组、`aria-controls` 指向分组面板，分组面板以 `aria-labelledby` 关联标题；行高 82 / 80、触控 ≥44×44 | [discovery.html:198–245](./prototype/discovery.html#L198-L245)、[09b-settings.js:450–451](./prototype/js/09b-settings.js#L450-L451) |
| 后台保活 | 整行 `role="switch"` 用 `aria-checked` 表示手动偏好，`aria-describedby` 关联平台限制；服务状态与操作反馈用 `role="status"` 分别播报。确认框默认聚焦拒绝，Esc 只关当前弹窗，不改变权限。 | [共享演示组件](./prototype/js/09a-keep-alive.js) |

### 13.4 键盘

- 搜索联想：↓ 从首项开始、↑ 从末项开始，到边界停止；悬停与方向键共用一个活动项；Enter 选中或提交，搜索箭头始终提交输入框原词；Esc 保留输入并收起，**先于全局快捷键处理**；Tab 收起并按自然顺序移出；点击外部或失焦也关闭。输入法组合期间暂停联想，不拦截候选词的方向键与确认键（Web 检查 `compositionstart/end`、`isComposing`、`keyCode === 229`；Flutter 检查 `TextEditingValue.composing`）（[search-suggest](./search-suggest/README.md):37–38）。
- 侧栏：一级入口按朝向正文的方向键或 ↓ 打开，Tab 移动，Esc 关闭并返回入口；点浮层外关闭（[sidebar-navigation](./sidebar-navigation/README.md):55）。
- 悬浮抽屉：菜单键 / 中间横滑打开后焦点进入抽屉（边缘把手已移除，U-18），Tab 在抽屉内循环（Flutter `TraversalEdgeBehavior.closedLoop`）；Esc 关闭并归还触发点；Flutter 系统返回先收抽屉再切页（[sidebar_navigation.dart:931–934](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L931-L934)（另见 958–962）、[reader_shell.dart:647–655](../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L647-L655)）。
- 图片旋转：Tab 聚焦主键与箭头，Enter / 空格执行；Esc 优先关闭方向菜单；减少动效时徽标直切、菜单不播动画（[image_rotation_controls.dart:283–304](../../../apps/reader/lib/features/reader/presentation/image_rotation_controls.dart#L283-L304)）。
- 漫画阅读：标题按钮 Tab 可达，Enter / 空格打开目录；更多菜单 Esc 先关菜单；chrome 隐藏时 Esc 恢复顶 / 底栏（[reader_page.dart:1539–1544](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1539-L1544)）；自动下一章由滚动触发，不新增键盘组合键。
- 文字阅读（reader-immersive）：正文聚焦后 Enter 切换菜单，Esc 切换菜单（先关闭已打开的界面面板并归还焦点）；左右方向键翻页；纵向滚动、选字与双指缩放不触发翻页（[reader-immersive/README.md](./reader-immersive/README.md)）。
- 设置页：Tab 顺序可达目录与详情，Enter / 空格执行；Esc 或系统返回先关回退确认层，再返回分组 / 来源（[settings-module/README.md](./settings-module/README.md)「深链」）。
- 目录与菜单：原生章节 `<button>` 可 Tab 聚焦、Enter 或空格打开（§5）；书源行菜单支持右键、长按与 `Shift+F10`（§7）。
- 应用更新：Tab 聚焦取消下载、重试 / 打开发布页、安装等动作，Enter 或空格执行；进度按钮仅在 `ready` 阶段可聚焦与点击，下载 / 校验 / 完成阶段只读（[app_update_progress_button.dart:107–111](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L107-L111)）；通知不新增键盘快捷键。
- 主题切换：Tab 依次定位三个原生按钮，Enter 或空格执行（[circular-theme-reveal](./circular-theme-reveal/README.md):54）。

### 13.5 减少动态效果

统一按 §12.3 执行：Web `prefers-reduced-motion` 同时覆盖普通元素与过渡伪元素；Flutter 取 `MediaQuery.disableAnimationsOf(context)`；主题揭示即时切换；侧栏取消位移过渡；联想取消位移、渐变、旋转。Flutter 另用 `Semantics` 标记选中项、序号与总数，用 `liveRegion` 告知变化（[search-suggest](./search-suggest/README.md):39）。

### 13.6 读屏验收

沿用 §7：来源可读名称、开关状态、选中与忙碌语义；导入、查找、分页、追加、错误在对应区域播报一次。搜索联想的读屏实测留到真机（[search-suggest](./search-suggest/README.md):39）。主题切换可从按钮边缘与键盘分别触发，检查圆心相同（[circular-theme-reveal](./circular-theme-reveal/README.md):56）。悬浮抽屉、图片旋转与设置页的读屏实测同样留到真机，本次实现只约定语义口径（§13.3），未做读屏实测。

应用更新按钮与六端系统通知的读屏实测同样留到真机（§17.8）。文字阅读沉浸稿（reader-immersive）的读屏与隐藏状态栏平台行为留到真机验证（§17.8、U-42）。

## 14. 规范同步规则（强制）

**触发条件**：任何代码改动只要影响交互或 UI（`apps/reader/`、`prototype/` 均算），或 UI 交互有调整，都必须在**同一批改动**里同步更新对应设计稿与本规范，并在交付说明或 PR 中注明。未同步视为未完成。

**多端自适应评估（新增强制）**：任何 UI 或交互改动，动手前必须列出三张清单：①**受影响端**（Web 原型 `prototype/`、Flutter 客户端 `apps/reader/`、三份设计稿）；②**受影响断点**（§17.2 矩阵中的档位，含紧凑横屏与横竖屏）；③**受影响输入方式**（触控、鼠标、键盘、混合设备）。改动与 §17.8 验证必须在同一批提交内完成，**不得只改一端或只验证单一尺寸**。

**对应关系表**：

| 变动范围 | 必须同步更新的设计稿 | 必须回写的规范章节 |
| --- | --- | --- |
| **UI 交互变更流程（强制，先于实现）**：设计稿先行 → 用户确认 → 实现 → 规范回写（适用范围、禁止项与例外见本章「UI 交互变更流程（强制）」） | 新增 `docs/design/modu-ui-handoff/<feature>/index.html`（可交互稿）与 `README.md`（设计依据、多端自适应、亮/暗主题、无障碍、待确认项）；提交用户审阅并获「UI 稿没有问题」确认后方可进入实现 | 本章「UI 交互变更流程（强制）」、§15（新增待确认项）、§16（新增设计稿摘要） |
| 主题切换、圆形揭示（Web `data-action="theme"`、Flutter 阅读页夜间、`startViewTransition` / `RepaintBoundary` 实现、降级路径、`ReaderMotion` 常量） | [circular-theme-reveal/index.html](./circular-theme-reveal/index.html) 与 [README.md](./circular-theme-reveal/README.md) | §3 颜色 token、§12.1、§12.3、§12.4、§13.3 |
| 侧边栏、左右手、手机导航（取消底部标签栏、72/80/232 尺寸、悬浮子菜单、收展手势、`data-nav` 路由委托） | [sidebar-navigation/index.html](./sidebar-navigation/index.html) 与 [README.md](./sidebar-navigation/README.md) | §4「响应式与导航统一口径」、§6 触控、§12.1、§13.3–§13.4 |
| 搜书框下联想（框下浮层、combobox 与键盘、防抖、条数上限、键盘避让、历史持久化） | [search-suggest/index.html](./search-suggest/index.html) 与 [README.md](./search-suggest/README.md) | §12.1、§13.3–§13.5、§15 |
| 手机 / 平板悬浮导航抽屉（零占位、抽屉宽度与圆角、阈值与采样、遮罩、呼出与关闭方式、阅读页不启用横滑；**已落地，原型 + Flutter**；抽屉宽度与移除边缘把手已确认，U-17、U-18） | [sidebar-overlay/index.html](./sidebar-overlay/index.html) 与 [README.md](./sidebar-overlay/README.md) | §3 语义色、§4 统一表与手势口径、§6、§12.1、§13.3–§13.4、§15（U-17～U-21、U-33）、§16.2、§16.4、§17.2、§17.5、§17.7 |
| 漫画图片旋转（图片阅读工具组、角度作用域、旋转过渡与缩放复位；**已落地，仅 Flutter 图片阅读模式**） | [comic-image-rotate/index.html](./comic-image-rotate/index.html) 与 [README.md](./comic-image-rotate/README.md) | §8「图片旋转」、§12.1、§13.3–§13.4、§15（U-22～U-24）、§16.4、§17.2、§17.5 |
| 统一设置模块（六组设置页、下载与安装 Agent 状态机、应用更新与运行时更新分列、Web 第五项与 Flutter 设置入口、三档设置外壳；**已落地，原型 + Flutter**） | [settings-module/index.html](./settings-module/index.html) 与 [README.md](./settings-module/README.md) | §4（导航与手别镜像）、§6、§12.1、§13.3–§13.5、§15（U-25～U-32）、§16.4、§17.2、§17.5 |
| 视觉 token（色值、字体、圆角、阴影、图标、动效常量） | 三份设计稿 README 中的取色/参数表（如受影响） | §2、§3、§6、§9、§12.1 |
| 应用更新下载按钮修复与全平台通知栏下载进度（按钮 8px 圆角 / 44px 最小高、进度填充圆角裁剪与文字分色、Dart `AppUpdateNotifier` + Android / Windows / macOS / Linux / iOS / 鸿蒙原生通知；**已落地，Flutter + 六端原生**） | [app-update-progress/index.html](./app-update-progress/index.html) 与 [README.md](./app-update-progress/README.md) | §8「应用更新与通知栏下载进度」、§12.1、§13.2–§13.6、§15（U-38～U-40）、§16.5、§17.8 |
| 小说沉浸阅读（隐藏状态栏、沉浸浮层、底部小进度、翻页动画设置 `pageTurnAnimation`；**已落地 · 参数待确认**，Web 原型未改动） | [reader-immersive/index.html](./reader-immersive/index.html) 与 [README.md](./reader-immersive/README.md) | §8「小说沉浸阅读」、§12.1、§13.3–§13.4、§13.6、§15（U-41～U-43）、§16.6 |
| 发现页书源按需加载（目录只列轻量书源、展开才解析该源分类、刷新只刷新已展开源、「去逛逛 / 看分类」自动展开不自动选中分类；**已落地，原型 + Flutter**） | [discover-lazy/index.html](./discover-lazy/index.html) 与 [README.md](./discover-lazy/README.md)（稿中自述仍为「提案 · 待用户确认」，未确认参数按「已落地 · 参数待确认」登记） | §5「发现分类」、§7「发现加载 / 发现失败」、§13.3–§13.4、§15（U-47～U-49）、§16.8 |
| 任意 UI/交互改动的多端自适应（断点形态、安全区与键盘避让、文本缩放、输入方式、动态变化、浮层叠加） | 受影响设计稿的 `index.html` 与 `README.md`（须写明受影响断点与输入方式） | §4、§17（含 §17.2 矩阵与 §17.8 逐项验收） |
| 交互契约与静态锚点（`t-*`、`flow-*`、`anchors`、`sourceAnchors`） | 各设计稿 README 的实现落点与已同步契约清单（circular-theme-reveal「接入位置与平台差异」、sidebar-navigation「设置入口和实现落点」/「已同步的契约与验证」、search-suggest「设计依据与实现落点」） | 随改动更新 [flows.json](./flows.json)、[validate_flows.py](./validate_flows.py) 与 `docs/versions/modu-ui-handoff/flow-coverage.md` |

**检查清单（每次改 UI 逐条勾）**：

1. 本次改动是否影响 UI 或交互？（是则继续，否则不适用）
2. 对应设计稿的 `index.html`（视觉/交互稿，含 `previews/` 截图）已同步。
3. 对应设计稿的 `README.md` 参数、源码锚点行号、待确认项已更新。
4. 本规范对应章节已更新：§3（色）/§4（断点与导航）/§6（尺寸）/§12（动效）/§13（无障碍）/§15（待确认）/§17（多端自适应）。
5. 交互契约与锚点已同步，且 `python3 docs/design/modu-ui-handoff/validate_flows.py` 通过。
6. 交付说明或 PR 写明：改了哪些 UI 交互、同步了哪个设计稿文件、本规范哪几节更新、哪些口径仍待确认。
7. 仍未确认的口径已列入 §15，并说明实现是「先实现待确认」还是「等确认再实现」。
8. 已列出本次改动的受影响端、断点与输入方式，并按 §17.8 完成对应验收项；未验证的项写明「未验证」与原因。
9. 交付说明或 PR 已包含「自适应验证结果」：检查宽度/断点、对应端、是否通过（格式见 §17.8）。

**其他强制条款**：

- 未确认的提案不得写成「已实测」事实；若实现先行，设计稿与规范必须同时标注「已落地 · 参数待确认」（与 §15 六份已落地设计稿同口径），并保留 §15 条目直到用户确认。
- 本文件与设计稿不一致时以本文件为准，同时必须把差异回写本文件，禁止长期双口径。
- 三份新设计稿原「尚未改动原型、客户端或测试」「实现时同步验证」的自述已按实现落地回写为「已落地」与实现锚点（[sidebar-navigation](./sidebar-navigation/README.md):5 与「已同步的契约与验证」、[search-suggest](./search-suggest/README.md):5 与「设计依据与实现落点」、[circular-theme-reveal](./circular-theme-reveal/README.md):46–50）；后续新增设计稿若取自述未落地的方案，落地后须按同一规则回写。
- 任何 UI/交互改动不得只改一端或单一尺寸；只改一端、只验证单一尺寸、或交付说明缺少「自适应验证结果」的，按 §17.8 判为不得交付。

### UI 交互变更流程（强制）

**适用范围**：任何涉及 UI 交互（界面布局、组件、交互、动效、响应式、样式等）的变更，含 Web 原型 `prototype/` 与 Flutter 客户端 `apps/reader/`。纯非 UI 改动（仅业务逻辑、数据、构建、文档等）不适用。

固定顺序，不得跳步：

1. **设计稿先行**：先在 `docs/design/modu-ui-handoff/<feature>/` 产出 UI 设计稿——`index.html`（可交互稿）+ `README.md`（设计依据、多端自适应、亮/暗主题、无障碍、待确认项），提交用户审阅；此阶段只允许写设计稿目录。
2. **用户确认**：只有用户明确确认「UI 稿没有问题」后，才能进入实现。
3. **实现**：确认后改 Web 原型 / Flutter 客户端与测试。
4. **回写规范**：按本章「对应关系表」回写本规范对应章节、设计稿 README 与实现锚点，并同步 [flows.json](./flows.json) 与 [validate_flows.py](./validate_flows.py)。

**禁止与返工**：用户确认前不得修改业务代码或原型（`apps/reader/`、`prototype/` 均算），不得以「先实现、待确认」推进；未按本流程（跳过设计稿、未获确认即改代码或原型）的交付一律视为未完成，**违反即返工**，不进入验收。

## 15. 待用户确认项汇总

下表汇总六份已落地设计稿（§16.1–§16.4）、[app-update-progress](./app-update-progress/README.md)（§16.5）、[reader-immersive](./reader-immersive/README.md)（§16.6）、§16.7（整本下载与章节预加载，仅 Flutter 客户端）与 [discover-lazy](./discover-lazy/README.md)（§16.8，发现页书源按需加载）的待确认项。**每项确认后必须同时回写**：①本文件对应章节（§3 / §4 / §8 / §12 / §13）并把本条从本表移出或标记已确认；②对应设计稿的 `README.md`「待用户确认 / 待确认」条目与 `index.html`；③如涉及实现，按 §14 同步代码、`flows.json` 与锚点。

**与 §17 多端自适应的关系**：U-05（默认手别）、U-06（手机默认收起与跨断点初始形态）、U-07（手机覆盖范围、动效与悬停时长）本身属于多端自适应的待确认范围；在用户确认前一律按 §17.2 矩阵与 §17.6 动态变化条款的兜底口径执行，不得自行放宽。U-13～U-16 由 §17 直接产生。

**与三份新稿的关系**：U-17～U-21 与 U-33 由 [sidebar-overlay](./sidebar-overlay/README.md):52–57、92 产生（U-33 为已确认的呼出 / 关闭方式与中间横滑适用范围；U-17 抽屉宽度 `min(64vw, 240px)`、U-18 移除边缘把手亦已确认），U-22～U-24 由 [comic-image-rotate](./comic-image-rotate/README.md):65–67 产生，U-25～U-32 由 [settings-module](./settings-module/README.md):85–88 产生。三份新稿已按设计稿先行落地（Web 原型 + Flutter；漫画旋转只在 Flutter 图片阅读模式），未确认参数保留在本表并标为「已落地 · 参数待确认」——实现按稿中取值先行，确认后按 §14 回写对应章节、设计稿与锚点；U-25（Web 第五项仍显示「我的」并保留 `profile` 路由）与 U-26（Flutter 未新增第五项，设置入口在两套壳侧栏底部）按稿中建议先行落地，尚未定稿。真机、真实下载安装与读屏未验证（§17.8）。

**[app-update-progress](./app-update-progress/README.md)（已落地 · 参数待确认）** 的 U-38～U-40 由该稿「待确认项」产生：通知刷新频率与保留时长、按钮尺寸与圆角、iOS Live Activity 与鸿蒙版本要求；实现按稿中取值先行（六端能力差异以 §8 矩阵为准），确认后按 §14 回写。该稿自述仍为「提案 · 待用户确认」，Web 原型无对应入口。

| 编号 | 设计稿 | 待确认内容 | 稿中当前取值 | 确认后回写位置 |
| --- | --- | --- | --- | --- |
| U-01 | circular-theme-reveal | 「我的」主题按钮圆心是否沿用整行中心，还是改从左侧月亮图标展开 | 沿用整行中心（键盘与鼠标一致） | 本文件 §12.4 第 3 条 |
| U-02 | circular-theme-reveal | Flutter 是否采用随目标主题变化的语义提示，并维持仅影响当前阅读页的范围 | 建议暗色时改「切换阅读日间主题」，范围仍只到 `_brightnessOverride` | 本文件 §13.3 |
| U-03 | circular-theme-reveal | 是否保留演示稿的青绿按钮底色与暖色按下反馈，或沿用各端原有的透明常态与原生反馈 | 稿中为青绿常态 + `--accent-soft` 按下 | 本文件 §3、§16.1 |
| U-04 | circular-theme-reveal | 暗色时设置行可访问名称「切换日间模式」与固定可见文本「夜间模式」不同 | 建议保留可见标签「夜间模式」，加 `role="switch"` 与 `aria-pressed` | 本文件 §13.3 |
| U-05 | sidebar-navigation | 首次使用默认左手还是右手，是否增加自动模式及判断依据 | 默认左手，仅手动切换 | 本文件 §4 左右手镜像 |
| U-06 | sidebar-navigation | 手机是否默认收起，是否记住各断点上次展开状态 | 手机默认 72px，跨断点恢复对应初始形态 | 本文件 §4 统一表 |
| U-07 | sidebar-navigation | 是否同时保留按钮与滑动两种展开方式，以及手机覆盖范围、动效参数与悬停时长 | 按钮 + 滑动并存；220 / 260 ms、`cubic-bezier(.22,.8,.28,1)`、停留 140 ms、跨区 220 / 260 ms；需真机确认单手可达性与系统手势冲突 | 本文件 §4 展开方式、§12.1 |
| U-08 | sidebar-navigation | Flutter 是否同时保留侧栏与阅读样式面板两个设置入口，手别偏好是否跨设备同步 | 建议两处都可进，偏好由壳层与书架共享 | 本文件 §4、§16.2 |
| U-09 | search-suggest | 建议来源与排序是否按搜索范围过滤 | 仅来自本地书库书名、作者与最近提交词，范围只作用于提交 | 本文件 §16.3 |
| U-10 | search-suggest | 防抖时长与列表条数上限 | 防抖 200 ms（可调 150–250 ms）、列表至多 8 条 | 本文件 §12.1 |
| U-11 | search-suggest | 是否需要历史记录：空词聚焦显示历史、跨会话持久化、关闭记录与清空入口 | 历史为空框展开前提、跨会话存储均属新增提案；未启用或无历史时空框不展开 | 本文件 §16.3、§15 |
| U-12 | search-suggest | Web 与 Flutter 是否统一搜索词字数校验 | 暂各自沿用：Web 截取前 100 字，Flutter 60 字上限 | 本文件 §16.3 |
| U-13 | 本规范 §17（新增） | 超宽屏（Web ≥1600px、Flutter 更宽 expanded）的内容策略：沿用现有最大宽居中，还是放大 `max-width` 或增设右栏 | 确认前沿用 §5 的 `max-width:1416px` 居中，不新增布局与第二套可点击区域 | 本文件 §5、§17.2 |
| U-14 | 本规范 §17（新增） | 文本缩放的验收上限：Flutter `textScale` 是否以 2.0 为界，Web 是否接受 150% 浏览器缩放 | 按 Flutter textScale 1.0/1.3/2.0 与 Web 100%/125%/150% 验收 | 本文件 §17.4、§17.8 |
| U-15 | 本规范 §17（新增） | 折叠屏、分屏与自由窗口是否必须常驻双栏，或一律按当前实际宽度走三档断点 | 一律按当前实际宽度走三档断点，不做常驻双栏 | 本文件 §17.2、§17.6 |
| U-16 | 本规范 §17（新增） | Flutter 内部 1024 阈值（`ReaderFormFactor`、阅读边距、翻页模式）是否统一到 D6 的 600/1200 | 现状并存两套阈值（见 §17.2）；壳层与页面形态暂以 600/1200 为准 | 本文件 §4、§17.2 |
| U-17 | sidebar-overlay（已确认 · 已落地） | 移动档悬浮抽屉的宽度与内侧圆角 | **已确认**（2027-01-02）：`min(64vw, 240px)`（按模拟视口计算）、内侧圆角 18px；Web 原型已改为 `min(64vw, 240px)`（[responsive.css:100](./prototype/css/responsive.css#L100)），Flutter 侧已同步 `kSidebarDrawerWidthFactor=0.64` / `kSidebarDrawerMaxWidth=240`（[sidebar_navigation.dart:409–411](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L409-L411)） | 本文件 §4 统一表与手势口径、§16.4 |
| U-18 | sidebar-overlay（已确认 · 已移除，Flutter 已落地） | 边缘把手与顶栏菜单尺寸 | **已确认移除边缘把手（2027-01-02）**：不再有 `#handle` / `.sidebar-handle` 与边缘拖动；呼出入口只保留内容区横滑（非阅读页启用，左手向右 / 右手向左）与顶栏菜单按钮（44×44px，[discovery.html:84](./prototype/discovery.html#L84)）；关闭方式不变；Flutter 侧把手与展开隐藏逻辑已移除（[sidebar_navigation.dart:407–408](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L407-L408) 注释「收起后不显示边缘把手」，995–1014 为正文 `inert` 区域） | 本文件 §4 统一表、§6 触控尺寸、§16.4 |
| U-19 | sidebar-overlay（已落地 · 参数待确认） | 抽屉手势的速度阈值与采样方式 | 向内位移 ≥36px **或** 向内速度 ≥0.35px/ms（Flutter 350 逻辑像素/秒）；先过滤 5px 抖动，按最近约 80ms 样本估速 | 本文件 §4 统一表与手势口径、§12.1、§17.5 |
| U-20 | sidebar-overlay（已落地 · 参数待确认） | 遮罩浓度与淡入淡出时长 | 沿用现有 `#10251c55`（不模糊，保留背景清晰度）；遮罩 200 ms 线性，透明度随展开进度增加；点遮罩不再作为关闭方式（已确认，见 U-33） | 本文件 §3 语义色、§12.1、§4 统一表 |
| U-21 | sidebar-overlay（已落地 · 参数待确认） | 悬浮抽屉下的首次手别、跨设备同步与 Flutter 设置入口 | 默认左手、仅手动切换（沿用现状）；首次手别与跨设备同步、设置入口沿用 U-05、U-08 的待定范围 | 本文件 §4 左右手镜像（与 U-05、U-08 合并结论）、§16.4 |
| U-22 | comic-image-rotate（已落地 · 参数待确认） | 旋转作用域：当前图立即生效 + 整章需手动应用是否定稿；切章是否保留；是否加入全局默认 | 已按稿实现：默认只改当前图，本章内滚走返回保留方向；「应用到本章」赋当前绝对角度并覆盖此前单图调整；全局默认仅在用户明确选择时保存到 `ReaderSettings.imageQuarterTurns`（初始 0°）；切章、换源或退出时清除临时值 | 本文件 §8「图片旋转」、§16.4 |
| U-23 | comic-image-rotate（未实现 · 待确认） | 是否开放双指旋转，以及与捏合缩放的互斥阈值 | 双指旋转为备选、默认关闭；若启用，先有显著距离变化则锁定捏合缩放，先有明确转角则锁定旋转，松手仅提交一次 ±90°；阈值待真机决定 | 本文件 §6 触控、§8「图片旋转」、§17.5 输入方式 |
| U-24 | comic-image-rotate（已落地 · 参数待确认） | 单次旋转过渡是否采用 200 ms，或所有设备直接切换；共享缩放复位是否符合连续阅读习惯 | 已按稿实现单次旋转 200 ms、`easeOutCubic`，整章统一即时完成；旋转后共享缩放还原 `1.0` 并重新居中适配；减少动效时直接落到最终角度 | 本文件 §12.1、§8「图片旋转」、§16.4 |
| U-25 | settings-module（部分落地 · 待确认） | Web 主导航第五项显示「设置」还是保留「我的」再进入设置；`profile` 路由与 `#view-profile` 是否保留 | 已按建议落地六组设置并保留 `profile` 路由与 `#view-profile`（[discovery.html:198–245](./prototype/discovery.html#L198-L245)）；第五项当前仍显示「我的」，是否改名「设置」待确认；若保留「我的」，须给「设置」一行明确入口 | 本文件 §4、§16.4 |
| U-26 | settings-module（部分落地 · 待确认） | Flutter 设置入口：两套壳侧栏底部各接入同一个「设置」路由，还是新增第五项主导航 | 已落地：两套壳侧栏底部共用同一「设置」路由并保留四项索引（[shelf_components.dart:834–845](../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L834-L845)、[reader_shell.dart:902–911](../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L902-L911)）；是否改为第五项待确认 | 本文件 §4、§17.2、§16.4 |
| U-27 | settings-module（已落地 · 参数待确认） | 助手、书架的 Agent 与更新快捷入口保留范围及返回目的地 | 已按稿落地：快捷入口保留并统一指向同一设置分组（助手「设置」→ Agent 组、书架应用更新 → 应用更新组），桌面 AGENT 大块收敛为状态入口，点击跳 Agent 组（[shelf_components.dart:910–916](../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L910-L916)、[shelf_page.dart:498–521](../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L498-L521)、[reader_shell.dart:337–343](../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L337-L343)）；返回目的地按来源处理，是否保留全部入口仍待确认 | 本文件 §4、§16.4 |
| U-28 | settings-module（已落地 · 参数待确认） | Flutter 三档设置外壳取全屏、居中对话框、侧滑面板还是统一设置页；默认手别、跨设备同步与抽屉参数 | 已按稿实现：compact 全屏路由、medium 居中对话框（最大宽 640、高度 86%）、expanded 420 侧滑面板（默认右侧、换手镜像）（[settings_page.dart:145–175](../../../apps/reader/lib/features/reader/presentation/settings_page.dart#L145-L175)）；手别与抽屉参数并入 U-05～U-08、U-13～U-21 一并确认 | 本文件 §17.2、§4、§16.4 |
| U-29 | settings-module（部分落地 · 参数待确认） | 首装校验通过后自动继续安装还是再次确认；各平台支持范围与「仅服务支持时」的取消 | 已落地首装需用户确认后发起（`confirmEmbeddedInstall`，只读检查不触发下载，[agent_integration_controller.dart:593–609](../../../apps/reader/lib/features/reader/application/agent_integration_controller.dart#L593-L609)）；Web 状态机把「校验通过」后的「安装」保留为显式动作（`downloaded: ['install']`，[09a-settings-tasks.js:108](./prototype/js/09a-settings-tasks.js#L108)）。是否改为校验后自动继续、各平台支持范围与「仅服务支持时」的取消仍待确认 | 本文件 §16.4 |
| U-30 | settings-module（部分落地 · 参数待确认） | 运行时任务的断点续传、后台恢复与重开行为；与应用更新任务的并行规则、回退生效时机、失败后保留版本 | 已落地：关闭应用更新对话框不取消下载、安装请求与自动重试，重开时按实际任务状态渲染（[app_update_dialog.dart:7–26](../../../apps/reader/lib/features/reader/presentation/app_update_dialog.dart#L7-L26)）；运行时任务的后台与续传行为、与应用更新的并行规则、回退生效时机仍待确认 | 本文件 §16.4、§12.1 |
| U-31 | settings-module（已落地 · 参数待确认） | 是否将应用更新与运行时更新合并为同一个分组 | 已按建议保持独立：应用更新组与运行时卡分列，两组共用进度表达但不复用任务实例（[settings_route.dart:98–145](../../../apps/reader/lib/features/reader/presentation/settings_route.dart#L98-L145)、[09a-settings-tasks.js:102–126](./prototype/js/09a-settings-tasks.js#L102-L126)）；是否合并待确认 | 本文件 §16.4 |
| U-32 | settings-module（部分落地 · 参数待确认） | 模型配置的正式宿主入口、缓存管理入口（可选提案）与设置内搜索的范围 | 已落地：缓存入口仅在提供 `cacheLabel` 或 `onOpenCache` 时渲染（[settings_data_about_section.dart:13–16](../../../apps/reader/lib/features/reader/presentation/settings_data_about_section.dart#L13-L16)）；模型配置入口随宿主能力打开；设置内搜索未实现，范围仍待确认 | 本文件 §16.4 |
| U-33 | sidebar-overlay（已确认 · 已落地） | 呼出与关闭方式、中间横滑适用范围（**已确认**，留档） | 呼出：① 屏幕中间横向滑动（主入口、最常用，内容区任意位置起手，不限边缘 24px；左手模式向右滑 / 右手模式向左滑）；② 顶栏菜单按钮点击；原 ③ 边缘把手点击 / 拖动已确认移除（U-18）。关闭：① 抽屉内固定「收起」按钮（拇指可达、左右手镜像、≥44px）；② 抽屉上反向滑动（左手左滑 / 右手右滑）；③ 选中导航项自动收起；④ Esc；点遮罩不作为关闭方式；中间横滑适用范围**已确认**：阅读页不启用中间横滑（保留翻页手势），书架 / 发现 / 书源 / 助手等非阅读页面启用（[02-nav.js:277–278](./prototype/js/02-nav.js#L277-L278)）；其他可横滑组件（如横向滚动列表）的冲突优先级规则仍待确认 | 已回写本文件 §4 统一表、§14、§16.2、§16.4、§17.7；[sidebar-overlay/README.md](./sidebar-overlay/README.md) 与交互稿已同步 |
| U-34 | 漫画阅读（已落地 · 参数待确认） | 自动下一章是否保留为默认行为、阈值 `max(80px, 视口高 / 3)` 与防抖策略、是否提供独立开关、提示文案与末章行为 | 已落地：滚到底自动切下一章；阈值 `max(80, 视口高 / 3)`；同一内容高度只触发一次，滚离底部或内容高度变化后重新武装；末章、加载中与退出中不触发；切章先回顶并提示「正在加载下一章…」；无独立开关 | 本文件 §8「漫画阅读体验优化」、§12.1、§13.3、§17.5 |
| U-35 | 漫画阅读（已落地 · 参数待确认） | 图片磁盘缓存上限 512 MiB、sha256 文件名与按修改时间淘汰（LRU）是否定稿；是否在设置页提供缓存占用与清理入口 | 已落地 `ReaderImageCache`：`sha256(url).img`、默认 512 MiB、超限按文件修改时间升序淘汰、命中刷新修改时间、写操作串行、刚写入文件始终保留；尚未接入设置页缓存入口（入口仍按 U-32 的 `cacheLabel` / `onOpenCache` 条件渲染） | 本文件 §8、§15（U-32）、[settings-module/README.md](./settings-module/README.md)；缓存占用与清理入口已由 [U-46](./download-cache-management/README.md) 落地（实现完成，待终审） |
| U-36 | 漫画阅读（已落地 · 参数待确认） | 离线下载范围（单章 / 整本）、取消与重试、持久化与断点续传是否定稿；Web 原型是否保留 `localStorage` 模拟 | 已落地 `BookDownloadManager`：单章与整本（按目录串行）、取消、单图失败重试一次、已下载章节索引持久化 `book_downloads.json`、进度事件；入口为阅读页更多菜单「下载 / 下载整本」；无 UI 队列面板与断点续传；Web 用 `localStorage` 前缀 `modu.downloaded.` 模拟「下载本章 / 清除下载」；真实网络下载未验证 | 本文件 §8、§12.1、§17.8；整本下载的范围 / 取消 / 重试与失败口径已由 [U-46](./download-cache-management/README.md) 落地（实现完成，待终审） |
| U-37 | 漫画阅读（已落地 · 参数待确认） | 漫画底栏两行（工具行 + 进度行）、取消章节下拉、亮度 / 旋转 / 缩放收入「画面」面板、沉浸点画面中央（横向 27%–73%）切换 chrome、列宽封顶 720 逻辑像素是否定稿 | 已按上述取值落地：Web 原型为顶栏 + 单行进度 + 更多菜单（无旋转 / 缩放 / 亮度工具），Flutter 为顶栏 + 两行底栏 +「画面」面板；列宽 `clamp(0, 720)`、图块底色与背景一致；无章节下拉 | 本文件 §8、§12.1、§16.2、§17.2 |
| U-38 | app-update-progress（已落地 · 参数待确认） | 通知刷新频率与保留时长：进度通知节流、文字通知分段频率、完成 / 失败 / 取消通知保留时长，以及通知权限关闭时是否增加一次应用内提示 | 已按稿落地节流：500 ms 或进度变化 ≥1%（`appUpdateNotificationInterval` / `appUpdateNotificationProgressStep`），下载开始 / 进入校验 / 阶段变化强制刷新，完成 / 失败 / 取消分别通知或撤回；设计稿建议每秒至多一次；保留时长与权限提示未实现 | 本文件 §8、§12.1、§16.5 |
| U-44 | 本规范 §16.7（新增 · 仅 Flutter 客户端） | 整本下载与章节预加载的交互参数：预加载上限 24 与 `-`/`+` 步进（非滑块）、下载面板状态文案与进度条规格、下载入口（顶栏图标 / 图文菜单项 / 详情页按钮）的图标与摆放顺序 | 已按现有 token 落地：预加载 0–24 步进 1、默认 1，0 显示「关闭」；面板顶部圆角 22、最大宽 720、进度条 6px / 圆角 3；入口为阅读页顶栏 `download_rounded`、图文「更多」菜单「下载」、详情页「下载整本」；无设计稿与 Web 原型对应物 | 本文件 §16.7、§17.2、§17.8 |
| U-39 | app-update-progress（已落地 · 参数待确认） | 下载按钮尺寸与圆角：两个按钮 8px 圆角、44px 最小高、进度填充圆角裁剪与进度文字双侧分色是否定稿；按钮宽度、字号与图标 | 已按稿落地：`kAppUpdateActionRadius=8`、`kAppUpdateActionMinHeight=44`、`Clip.antiAlias` + `ClipRRect` 圆角裁剪、`ShaderMask` 双侧分色、`ReaderMotion.fast` 180 ms；宽度预留 80 + 4 × textScale(15)，图标 18、图文间距 8；减少动效时直切 | 本文件 §8、§12.1、§13.2 |
| U-40 | app-update-progress（部分实现 · 待确认） | iOS 是否有应用自跟踪下载任务、是否投入 Live Activity 与 iOS 17+ 锁屏交互；鸿蒙最低系统版本、目标 SDK、进度模板与操作按钮能否组合、完成后的分发渠道与冷启动回调 | 未实现：iOS 仅文本通知 + 取消动作（沿用发布页，无 Live Activity）；鸿蒙为 `BASIC_TEXT` + `additionalText` 百分比 + 取消操作按钮，`downloadTemplate` 不可用时降级为文本；均未在真机验证 | 本文件 §8、§16.5 |
| U-41 | reader-immersive（已落地 · 参数待确认；Web 原型未改动） | 浮层显隐动效（约 200 ms、顶栏距上 14px / 底栏距下 18px）、小进度样式（36px 高、12px 字）、点按切换区域 27%–73% | 设计稿取值；实现取 `ReaderMotion.fast` 180 ms（见 §12.1），切换菜单正文位移 0 px 为已确认口径 | 本文件 §8「小说沉浸阅读」、§12.1、§13.3、§16.6 |
| U-42 | reader-immersive（已落地 · 参数待确认；Web 原型未改动） | 隐藏状态栏的平台限制与系统授权行为（Android edge-to-edge、iOS 状态栏可见性、桌面端禁用） | 设计稿提案；默认关闭，仅阅读期间隐藏顶部系统状态栏，退出阅读恢复 | 本文件 §8、§12.1、§13.6、§16.6 |
| U-43 | reader-immersive（已落地 · 参数待确认；Web 原型未改动） | 翻页动画选项、默认值与 cover 跟手拖动的手感参数 | 用户已确认默认 **cover**；设置项：滑淡 / cover / 无动画；cover 当前页整页跟手平移、下层目标页静止，接缝阴影约 28 px，2 px 分界线与圆形手柄（直径 `max(44, 12% 跨页宽)`）跟手；8 px 死区（`dragDeadZone`）内不计进度、不建目标层，越过后进度 `= (|dx| − 8) / 跨页宽`，位移仍 1:1 等于 `|dx|`；本章首页 / 末页只做 0.22 阻力跟手（`boundaryResistance`）、无接缝与手柄、松手一律回弹；松手进度 ≥ 35% 或同向速度 ≥ 400 px/s 完成，否则回弹（均 240 ms `easeOutCubic`），收尾期间接缝随进度更新；点击自动播放 280 ms 用同一叠层视觉，接缝阴影与分界线可见、只隐藏手柄；滑淡沿用 210 ms（`easeOutCubic` 入 / `easeInCubic` 出）/ 4.5%（`easeOutCubic`）；无动画、减少动效、换章与重排直切；拖动不重新分页。实现：`ReaderSettings.pageTurnAnimation` 默认 `cover`（`reader_settings.dart:145–153、203、276–277、344、364、425–429`）、`ReaderStylePanel` 分段选择（`reader_style_panel.dart:275–283`）、`_buildPagedBody` 与 `_CoverPageTurn`（`reader_page.dart:3555–3595、4099–4697`）；`reader_page_turn_animation_test.dart` 已按用户要求从仓库删除，不再作为门禁 | 本文件 §8、§12.1、§13.4、§16.6；设计稿 README 与交互稿已同步为默认 cover（2027-01-02），交互稿与上述 Flutter 行为一致 |
| U-45 | [reader-refresh-button](./reader-refresh-button/README.md)（v3 · 已实现（终审中）；仅 Flutter 图文 + 文字阅读，Web 原型不改） | 无（已确认）；后续项：长按刷新二级菜单（刷新当前 / 之后 / 全部章节）、独立「更新目录」入口、长按正文图片「刷新图片」、视频接入时的刷新设计（本期不做） | 已实现（终审中）：图文与文字阅读（滚动 / 分页）统一顶栏独立「刷新」按钮（`_RefreshButton`，`Icons.refresh_rounded` 22px / 44×44 热区，`reader_page.dart:2329-2334、4024`），加载态防重入（`_refreshing` / `_refreshingInPlace`）、旧内容与位置保持可见；移除图文 + 文字滚动 + 文字分页三处下拉刷新（`RefreshIndicator` 与 `AlwaysScrollableScrollPhysics` 已删）；点按只清当前章正文缓存（`clearChapterContent`）后重载当前章并保持阅读位置（`reader_page.dart:744-748、1396-1476`），不再走 `clearBookCache`、不清图片缓存，目录仅异常保底；成功 pill「已刷新本章」、失败保留旧内容与位置 + 失败 pill（`keepContentOnError`）；更多菜单已移除「刷新」项（`_ImageMenu` 无 refresh）；视频模式未接入、无页面可改 | 本文件 §8「漫画阅读体验优化」与「纵向图文流」注记、§12.1、§13.2–§13.4、§15、§17.2；已实现（终审中），终审后按 §14 回写 |
| U-46 | [download-cache-management](./download-cache-management/README.md)（v2 · 已实现（终审中）；仅 Flutter，Web 原型不改） | 无（已确认）；后续项：固定保留层清理、按书清理（移到书籍详情页「清除缓存」）、仅 WiFi 下整本下载 / 移动网络二次确认、自动清理过期或超量缓存、缓存目录可选、漫画模式预加载页数、自动缓存新章节、单章重试与失败明细 | 已实现（终审中）：① 下载面板（`reader_download_sheet.dart`）失败口径改为「当前未完成」——不再展示 `errorCount`，章节行「已缓存 done/total 章 · 失败 a」、图片行「图片：已离线 done/total · 失败 b · 未固定 c」、失败汇总「失败项 N：章节 a · 图片 b」，未固定单列「固定保留图片配额已满（不计入失败项）」，`completedWithErrors` →「部分完成」+ 原因行（章节缺失 / 图片失败 / 未固定），主按钮「补齐未完成项 / 重试失败项」；下载范围 `SegmentedButton`（正文+图片 / 仅正文）写入 `downloadIncludeImages` 并记忆（运行 / 暂停禁用，`showReaderDownloadSheet` 注入 `settings` 与 `onDownloadIncludeImagesChanged`）；暂停 / 继续 / 取消保持；② 缓存管理页（`reader_cache_management_page.dart`，`ReaderCacheManagementPage`）三类占用（可淘汰图片缓存 / 固定保留图片 / 整本下载章节正文）+ 占用总览 + 一键「清理可淘汰缓存」带二次确认（默认焦点「取消」）、加载 / 失败重试 / 空态；`reader_shell.dart:301-346` 与 `shelf_page.dart:305-347` 两处已接 `cacheLabel` / `onOpenCache`；固定保留清理与按书清理仍为后续；③ 设置新增第七组「阅读下载与缓存」（`SettingsGroupId.readDownloadCache`，`settings_download_cache_section.dart`）三组：预加载章节数 `preloadChapterCount`（自「外观与阅读」迁入、原位置移除）、预加载图片数 `preloadImageCount`（`min(图片, 章节)` 联动封顶）、仅 WiFi 下预加载 `preloadWifiOnly`（默认开）、整本下载包含图片 `downloadIncludeImages`、图片下载并发 `downloadImageConcurrency`（1–8 默认 4，副文案「过高可能被源站限流」）、固定保留图片上限 `imagePinnedMaxBytes`（0–16 GiB 默认 1 GiB）、可淘汰图片缓存上限 `imageCacheMaxBytes`（128 MiB / 256 MiB / 512 MiB 默认 / 1 GiB / 2 GiB）、缓存管理入口；`ReaderSettings` 已含 `preloadWifiOnly` / `imageCacheMaxBytes` 字段与读写；仅 WiFi 下整本下载未暴露（后续）；不做 YAGNI：全局 threadCount、bitmapCacheSize、imageRetainNum 式按章节保留、autoClearExpired、loadCoverOnlyWifi、parallelExportBook、上限 9999 | 本文件 §8、§12.1、§13.3–§13.4、§15、§17.2；[download-cache-management/README.md](./download-cache-management/README.md)；[settings-module/README.md](./settings-module/README.md)；已实现（终审中），终审后按 §14 回写 |
| U-47 | [discover-lazy](./discover-lazy/README.md)（已落地 · 参数待确认；原型 + Flutter） | 展开后的分类在内存里复用多久：仅本次发现页会话，还是跨会话保存（稿中仅本次会话复用，全部收起时刷新也保留已有结果；真实目录有删除、禁用或规则变更时建议对应源失效、下次展开再加载） | 仅本次发现页会话内存复用，不写 `localStorage`；刷新失败时以内存旧分类兜底 | 本文件 §16.8；[discover-lazy/README.md](./discover-lazy/README.md)「待确认」 |
| U-48 | [discover-lazy](./discover-lazy/README.md)（已落地 · 参数待确认；原型 + Flutter） | 筛选如何影响展开状态：被筛掉的源是否自动收起、清除筛选或返回时是否还原原筛选与展开位置 | 稿中筛掉的源自动收起、清除筛选后不自动重开；定向进入清空筛选，只展开并加载目标源 | 本文件 §16.8；[discover-lazy/README.md](./discover-lazy/README.md)「待确认」 |
| U-49 | [discover-lazy](./discover-lazy/README.md)（已落地 · 参数待确认；原型 + Flutter） | 刷新期间是否保留旧入口：以面板内局部加载提示替换分类，失败后恢复旧入口并标注缓存，还是保留入口并在旁显示进度 | 稿中刷新时以局部加载提示替换分类，失败后恢复旧入口并提示「显示的是缓存，刷新失败」，可点「重试」 | 本文件 §16.8、§7「发现失败」；[discover-lazy/README.md](./discover-lazy/README.md)「待确认」 |

## 16. 新设计稿规格摘要

本章只做摘要，参数细节与源码锚点以各设计稿 README 为准；动效与无障碍的跨稿统一条款在 §12、§13。§16.1–§16.3 与 §16.4 的六份设计稿均为「已落地（原型 + Flutter）」，其中 §16.4 三份新稿未确认的参数标为「已落地 · 参数待确认」。§16.7 为本期新增的 **Flutter 客户端**功能（整本下载与章节预加载），无独立设计稿与 Web 原型对应物，参数与源码锚点直接写在该节，未确认取值同样标为「已落地 · 参数待确认」（见 U-44）。§16.8 为发现页书源按需加载（原型 + Flutter 已落地；稿中自述仍为「提案 · 待用户确认」，未确认参数见 U-47～U-49）。

§16.5 另登记 [app-update-progress](./app-update-progress/README.md)：按钮修复与全平台通知栏下载进度已落地到 Flutter 与六端原生通知（Web 原型无对应入口，稿中自述仍为「提案 · 待用户确认」），未确认参数为 U-38～U-40。

§16.8 另登记 [discover-lazy](./discover-lazy/README.md)：发现页书源按需加载已落地到 Web 原型与 Flutter（稿中自述仍为「提案 · 待用户确认」），未确认参数为 U-47～U-49。

### 16.1 昼夜主题圆形揭示（circular-theme-reveal）

- **入口与尺寸**：Web 侧栏底部 44×44px 圆形（21px 月亮 / 太阳）；Web「我的 · 夜间模式」整行高至少 82px、宽度 ≤599px 时为 80px，21px 月亮固定，尾部显示「未开启 / 已开启」；Flutter 阅读页顶栏最小 44×44 逻辑像素、圆角 8、20 的 `dark_mode_outlined` / `light_mode_outlined`。
- **可访问名称**：Web「切换夜间模式 / 切换日间模式」，Flutter「切换阅读夜间主题 / 切换阅读日间主题」；Web 保留 `data-action="theme"`。
- **入口常态与按下**：稿中主题按钮为青绿常态 + `--accent-soft` 按下反馈；是否保留该反馈或沿用各端原有的透明常态与原生反馈待确认（U-03）。
- **取色**：浅色与深色变量逐项取自 [tokens-base.css](./prototype/css/tokens-base.css) 第 1–17 行（`:root` 第 1–10 行、`[data-theme="dark"]` 第 11–17 行）。日间阅读样本用 `--read-paper` 与 `--read-ink`；暗色根变量未重设这两项，夜间样本改用 `--surface` 与 `--text`，Web 端夜间阅读走 `data-paper="night"`。
- **动效**：时长 **550 ms**、缓动 `cubic-bezier(.38,0,.22,1)`；只裁剪 `::view-transition-new(root)` 的 `clip-path`，六项对齐条件见 §12.4。分解图以 320×160 视口、圆心 (35, 135) 为例，终点半径 320；0 ms 半径 0、275 ms 半径 246.20（约 76.94%）、550 ms 半径 320（100%）。
- **降级**：减少动效、缺 `document.startViewTransition`、快照失败或伪元素动画不支持时即时切换；Flutter 另在 `MediaQuery.disableAnimationsOf(context)` 为真或抓图失败时直接切换（§12.3）。`ReaderMotion` 现有 180 / 320 / 520 ms 保留，主题揭示新增 550 ms 专用常量。
- **验收**：从按钮边缘与键盘分别触发时圆心相同；快速点击两次回到起始主题、三次到另一主题；滚动后切换四角完整覆盖。
- **细目**：[circular-theme-reveal/README.md](./circular-theme-reveal/README.md) · [单文件交互稿](./circular-theme-reveal/index.html)。待确认见 U-01～U-04。

### 16.2 侧边栏与左右手模式（sidebar-navigation）

- **断点与形态**：手机 ≤599px 与平板 600–1199px：**0 占位悬浮抽屉**（正文始终满宽，抽屉 `min(64vw, 240px)`、内侧圆角 18px）；桌面 ≥1200px：232px 常驻图文侧栏（无遮罩与边缘手势）。完整表见 §4「响应式与导航统一口径」与 §16.4 悬浮抽屉条目。
- **尺寸**：桌面展开 232px / 收起 80px；抽屉内展开内边距左 22px、右 16px；选中槽指示条 3×22px；导航入口高 48px、操作热区 ≥44px；抽屉底部固定「收起」≥84×44；边缘把手已确认移除（U-18）；顶栏菜单 44×44；侧栏尊重安全区，短屏可独立滚动。
- **左右手**：默认左手、仅手动切换；右手整套位置对调（分隔线移到左侧、指示条靠右、箭头反转），文字阅读方向、图标语义与条目顺序不变；菜单按钮与「收起」按钮随侧栏镜像（边缘把手已移除，U-18）。
- **设置入口与偏好共享**：Flutter 是否同时保留侧栏与阅读样式面板两个设置入口、手别偏好是否跨设备同步待确认（U-08，[设置入口](./sidebar-navigation/README.md#设置入口和实现落点桌面档与历史锚点)）。
- **六种交互**（已落地，原型 + Flutter；参数与视觉细节待确认，见 U-05～U-08）：凹槽跟随（选中槽共用）、页面退让（仅桌面常驻侧栏；移动档为悬浮覆盖、正文不平移）、悬浮子菜单（仅桌面 ≥1200，含 10px 视觉间隙与透明热区）、双层联动（一级入口、筛选条与正文同步，每个一级入口独立记录分组）、按钮换位（收展键与槽位即时换边）、选中态延续（只改布局，保留页面节点、分组与滚动容器）。动效参数见 §12.1。
- **手势与键盘（含 sidebar-overlay，已落地，U-33 确认）**：呼出以屏幕中间横向滑动为主入口（内容区任意位置起手，左手右滑 / 右手左滑；仅书架 / 发现 / 书源 / 助手等非阅读页面启用，阅读页保留翻页手势），顶栏菜单按钮点击为唯一辅助入口（边缘把手已确认移除，U-18）；关闭以抽屉内固定「收起」按钮为主，辅以反向滑动、选中导航项自动收起与 Esc，**点遮罩不关闭**；松手判定为沿开合方向位移 ≥36px 或速度 ≥0.35px/ms，先过滤 5px 抖动、横移须大于纵移 1.5 倍，按最近约 80ms 采样估速（U-19）。桌面收展键与栏内横滑沿用 36px / 1.5 倍判定。键盘：一级入口方向键 / ↓ 打开、Tab 在抽屉内循环、Esc 关闭并返回入口（§4、§13.4）。
- **取色**：sidebar `#efeee8 / #101b16`；surface `#fffefa / #1b2b23`；paper `#f8f7f3 / #13201b`；green-soft `#e4ece4 / #2c4335`；green `#2a5142 / #abc7ab`；line `#e4e5dc / #304034`，与 §3 一致。
- **细目**：[sidebar-navigation/README.md](./sidebar-navigation/README.md) · [交互稿](./sidebar-navigation/index.html)。待确认见 U-05～U-08。
- **抽屉宽度与把手状态**：Web 原型移动档悬浮抽屉宽度已改为 `min(64vw, 240px)`（[responsive.css:100](./prototype/css/responsive.css#L100)），边缘把手已移除（U-17、U-18 已确认，2027-01-02）；Flutter 侧已同步为 `kSidebarDrawerWidthFactor=0.64`、`kSidebarDrawerMaxWidth=240`、`kSidebarDrawerRadius=18`（[sidebar_navigation.dart:409–411](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L409-L411)，抽屉宽度函数见 425–426），边缘把手已移除（[sidebar_navigation.dart:407–408](../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L407-L408) 注释「收起后不显示边缘把手」）。

### 16.3 搜书框下联想（search-suggest）

- **定位**：以输入外壳为锚点，左右齐边，顶部距外壳底边 6px；宽度不含搜索范围；浮层不推挤下方内容；局部层级 10，低于对话框。
- **面板**：`--surface` 底、`--line` 1px 描边、圆角 12px、内边距 5px；主阴影 `0 12px 32px`，浅色 `#233a291a`、深色 `#0005`。
- **列表**：每行 52px；桌面可见 5 行共 272px，手机最多 4 行共 220px（含内边距与边框）；至多 8 条，溢出仅列表滚动，高亮项跟随滚动；整行可点，触控区至少 44×44px。
- **范围与胶囊**：宽屏范围控件在右侧，点它先收起建议；窄屏控件换行，展开时暂时隐藏被覆盖的范围控件，点空白或移出后恢复；两种下拉互斥。Web 只在起始页保留「搜索发现」胶囊，联想单独使用列表；Flutter 不新增胶囊。
- **键盘避让**：手机预览底部 76px 标示键盘上沿；实际高度取设计上限与可用空间的较小值。Web 按 `visualViewport` 可见底边计算，Flutter 取 `SafeArea` 内约束与 `MediaQuery.viewInsets.bottom`，避免重复扣除；键盘上方另留 12px。不足一行时先把输入框滚到可视区顶部，仍不足则收起并保留键盘搜索动作。真机避让待验证。
- **出现与收起**：淡入并向下移动 3px、150 ms；关闭立即生效；减少动效时取消位移、渐变与旋转，保留加载文字。
- **匹配与去重**：建议来自本地书库书名、作者与最近提交词，按同文案去重；示例优先两条书名前缀，再排作者、历史和其他书名；防抖 200 ms（可调 150–250 ms）；搜索范围只作用于提交。
- **历史与字数校验**：空词聚焦显示最近提交词、跨会话持久化、关闭记录与清空入口属新增提案，未启用或无历史时空框不展开；搜索词字数上限暂各自沿用（Web 截取前 100 字、Flutter 60 字），是否统一待确认（U-11、U-12）。
- **无障碍**：combobox / listbox / option 全套语义、键盘规则与读屏播报见 §13.3–§13.5。
- **细目**：[search-suggest/README.md](./search-suggest/README.md) · [交互稿](./search-suggest/index.html)。待确认见 U-09～U-12。

### 16.4 三份新落地稿摘要（已落地 · 参数待确认）

以下三份新稿均**已落地**到 Web 原型（`prototype/`）与 Flutter（`apps/reader/`）（漫画旋转只在 Flutter 图片阅读模式）：稿中取值已在两端实现，参数细节与源码锚点以各自 README 为准；未确认的取值标为「已落地 · 参数待确认」，确认前不改变 §17.8 的验收判定，也不得写成「已实测」。真机、真实下载安装与读屏未验证（§17.8）。

| 设计稿 | 落地要点 | 与现行口径的关系 | 细目 | 待确认 |
| --- | --- | --- | --- | --- |
| 悬浮导航抽屉（sidebar-overlay） | 手机 / 平板三态均为 0 占位悬浮抽屉：正文始终满宽；呼出以屏幕中间横向滑动为主入口（最常用，内容区任意位置起手，不限边缘 24px，左手右滑 / 右手左滑；仅非阅读页面启用，阅读页保留翻页手势），顶栏菜单按钮点击为唯一辅助入口（边缘把手已确认移除，U-18）；关闭以抽屉内固定「收起」按钮为主（拇指可达、左右手镜像、≥84×44），辅以抽屉上反向滑动、选中导航项自动收起与 Esc，点遮罩不关闭；抽屉 `min(64vw, 240px)`、内侧圆角 18px；判定阈值 ≥36px 或 ≥0.35px/ms（5px 抖动、1.5 倍方向比、约 80ms 估速）；遮罩 `#10251c55` + 200 ms 线性；开合 260 ms、凹槽 220 ms，均 `cubic-bezier(.22,.8,.28,1)`（呼出 / 关闭与中间横滑适用范围已确认，见 U-33；抽屉宽度与移除把手已确认，见 U-17、U-18） | 已取代 §4 统一表中手机 72px / 平板 80px 图标栏（去掉 32px 平移与 152px 退让），继续取消底栏及其占位；**桌面 ≥1200px 的 232px 常驻侧栏不变**；沿用 [sidebar-navigation](./sidebar-navigation/README.md) 的凹槽跟随、分组联动、换边与选中态延续，移动档不再叠加悬浮子菜单。实现锚点：`sidebar_navigation.dart`（`ModuSidebarFrame` 抽屉、`ModuSidebarController`、`inert`）、`shelf_components.dart`（`overlayDrawer` / `onCollapseDrawer` / `onOpenSettings`）、`discover_page.dart` 与 `book_sources_page.dart` 的 `onOpenMenu`、`shelf_page.dart` 与 `reader_shell.dart` 接线、`prototype/js/02-nav.js`、`prototype/css/responsive.css` | [sidebar-overlay/README.md](./sidebar-overlay/README.md) · [交互稿](./sidebar-overlay/index.html) | U-17～U-21（U-17、U-18、U-33 已确认） |
| 漫画图片旋转（comic-image-rotate） | 图片阅读工具组新增「旋转图片」分体按钮（主键 48px 高、最小宽 48px，箭头热区 44×48px）：单击顺时针 `0°→90°→180°→270°`，箭头菜单提供向左 / 向右 / 重置 / 应用到本章；只改显示方向，原图与章节文字不变；90°/270° 交换宽高后以 `BoxFit.contain` 完整显示；无可用图时禁用；单次旋转 200 ms `easeOutCubic`；双指旋转为备选、默认关闭 | **已落地到 Flutter 图片阅读模式**（`image_rotation_state.dart`、`image_rotation_controls.dart`、`image_reader_page.dart`、`reader_page.dart`、`reader_settings.dart` 的 `imageQuarterTurns`），不改 §8 既有图文流工具（返回 / 目录 / 章标题 / 章节选择）；Web 原型不新增旋转工具，业务原型只保留既有工具；断点沿用 §4 与 §17.2 的 600 / 1200 | [comic-image-rotate/README.md](./comic-image-rotate/README.md) · [交互稿](./comic-image-rotate/index.html) | U-22～U-24 |
| 统一设置模块（settings-module） | 「我的」扩为六组（外观与阅读 / 导航 / Agent 与运行时 / 应用更新 / 书源与数据 / 关于）：设置行整行 82px、手机 80px，触控 ≥44×44，焦点环 2px 偏移 4px；「设置 → Agent 与运行时」首屏放「下载与安装 Agent」，状态机含未安装 / 可安装 / 下载中 / 校验中 / 下载完成 / 需要权限 / 安装中 / 已就绪·可更新 / 回退确认 / 失败与重试，沿用 `ready → downloading → verifying → completed`（仅 `ready` 接受下载点击，`completed` 只表示校验通过）；「应用更新」只管客户端、运行时更新留在 Agent 组，两组共用进度表达但不复用任务实例；回退二次确认默认聚焦「取消」；外壳 Web 手机分组列表 → 单组详情（内边距 20，`W<360` 16）、平板单栏留 30、桌面 232 侧栏 + 目录 / 详情（详情 ≤850）；动效 350 / 220 / 180 ms | **已落地**到两端：Web 落在 `profile` 视图的六组目录与面板（`discovery.html:198–245`、`09b-settings.js` 渲染、`09a-settings-tasks.js` 状态机、`assistant-connect.css`、`09-theme-connect.js` 接线 `connect` / `runtime-update` / `update`）；Flutter 为 `settings_page.dart` 骨架 + `settings_route.dart` 组装与 `openSettingsRoute`、`settings_preferences_section.dart`、`settings_app_update_section.dart`、`settings_data_about_section.dart`、可嵌入的 `agent_integration_panel.dart` 与 `dsh_runtime_update_section.dart`、`agent_integration_controller.dart` 首装入口、`app_update_dialog.dart` 瘦身为壳、`ai_assistant_tab.dart` 设置入口。不改 §4 断点与三档导航形态；Web 第五项仍显示「我的」（U-25），Flutter 侧栏底部共用同一设置路由（U-26），应用更新与运行时更新保持独立分组（U-31），Agent 快捷入口与桌面 AGENT 块收敛为跳到同一分组（U-27）；350 / 220 / 180 ms 动效未新增常量，参数待确认 | [settings-module/README.md](./settings-module/README.md) · [交互稿](./settings-module/index.html) | U-25～U-32 |

**统一设置模块落地要点（基础分组与双端入口）**：

- **六组**：外观与阅读 / 导航 / Agent 与运行时 / 应用更新 / 书源与数据 / 关于（Flutter `SettingsGroupId`，[settings_page.dart:35–53](../../../apps/reader/lib/features/reader/presentation/settings_page.dart#L35-L53)；Web 六组目录 [discovery.html:200–205](./prototype/discovery.html#L198-L203) 与对应面板 208–247）；两份离线稿在「应用更新」后额外展示「后台保活」，便于比较平台差异。
- **Web 入口**：设置落在 `profile` 视图与 `#view-profile`，第五项仍显示「我的」（U-25）；「书架 · 应用更新」、助手页与侧栏的 `connect` / `runtime-update` / `update` 入口由 [09-theme-connect.js](./prototype/js/09-theme-connect.js) 接到对应设置分组。
- **Flutter 入口**：书架侧栏底部「设置」（[shelf_components.dart:834–845](../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L834-L845)）、壳层侧栏底部「设置」（[reader_shell.dart:902–911](../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L902-L911)）、AI 助手页设置入口（[ai_assistant_tab.dart:186–203](../../../apps/reader/lib/features/reader/presentation/ai_assistant/ai_assistant_tab.dart#L186-L203)）与书架应用更新入口（[shelf_page.dart:498–521](../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L498-L521)）统一走 `openSettingsRoute` 直达对应分组（[settings_route.dart:209–234](../../../apps/reader/lib/features/reader/presentation/settings_route.dart#L209-L234)）。
- **三档外壳与返回**：compact 全屏路由（安全区只扣一次）、medium 居中对话框 640×86%、expanded 420 侧滑面板按手别镜像；来源与返回由 `SettingsEntrySource` 与 `SettingsBackAction` 决定（[settings_page.dart:71–159](../../../apps/reader/lib/features/reader/presentation/settings_page.dart#L71-L159)）；参数待确认见 U-25～U-32。

**漫画阅读体验优化（本轮落地，2027-01-02）**：漫画（图片）阅读布局、自动下一章、图片磁盘缓存与离线下载已落地到 Web 原型与 Flutter，细则与实现锚点见 §8「漫画阅读体验优化」，新增待确认项见 §15（U-34～U-37）；本轮不改 §16.4 三份设计稿的口径，仅 `sidebar-overlay` 抽屉宽度同步为 `min(78vw, 288px)`（U-17，[sidebar-overlay/README.md](./sidebar-overlay/README.md) 已改）；2027-01-02 后续用户已确认改为 `min(64vw, 240px)` 并移除边缘把手（U-17、U-18，§16.4 已同步）。

#### 后台保活（移动端扩展，离线稿）

[主稿「我的」](./prototype/discovery.html#profile)与[独立设置稿](./settings-module/index.html)共用[样式](./prototype/css/keep-alive.css)和[面板](./prototype/js/09a-keep-alive.js)。沿用设置目录与详情，不增加路由。开关下先写平台限制和耗电影响，再用细分割线分列「保活服务状态」「通知权限」「电池优化」。目录摘要显示服务状态，不用开关值推断。按钮至少 44×44，窄屏或文字放大时换行；支持触控、鼠标、Tab 和 Enter / 空格。

- **Android**：默认关闭。说明「Android 通过前台服务长期保活，系统仍可能停止服务。开启后可能增加耗电。」有任务时关闭手动开关仍可显示「运行中（任务需要）」；启动受限则保留开关，显示「未运行」和回到前台后重试的提示。
- **通知与电池**：拒绝通知后显示「已拒绝」和「打开通知设置」，提示通知栏可能看不到保活提示，不视为服务停止。「忽略电池优化」须由用户主动选择，先提示可能增加耗电；拒绝后仍为「未忽略」，可以重试。返回应用后按系统实际状态刷新，不能把打开设置当作授权。另提供「应用设置」「自启动设置」，无法跳转时提示在系统设置中搜索「自启动」。
- **iOS**：仅提供系统允许的有限后台时间，不能长期保活。长期开关禁用，隐藏 Android 专属操作。**桌面端与 Web**：正式应用不支持，不显示入口；离线稿保留「桌面」场景供核对「不支持」和「不适用」。
- **演示边界**：底部「离线演示」只供评审，模拟平台与画布宽度无关；切换场景重置演示值，不访问系统或写入偏好。验收走 [CASE-SETTINGS-KEEP-ALIVE](./flows.json)，真实权限、服务启停与后台时长按[需求](../../versions/background-keep-alive/README.md)另做设备验证。

### 16.5 应用更新下载按钮修复与通知栏下载进度（app-update-progress）

- **按钮与进度卡**：取消下载与进度百分比按钮统一 8px 圆角、最小高 44px（最小宽 44px、内边距 20 / 10，图标 18、图文间距 8）；进度填充按按钮圆角裁剪（`Clip.antiAlias` + `ClipRRect`），0% 无残留、100% 四角完整；`downloading` 阶段用 `ShaderMask`（`stops: [value, value]`）把文字分成填充侧 `onAccent` 与未填充侧 `text` 两色，校验与完成阶段填充满格、直切；进度卡圆角 14、内边距 14、轨道高 8、圆角 999（[app_update_progress_button.dart:8–171](../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L8-L171)、[settings_app_update_section.dart:1097–1180](../../../apps/reader/lib/features/reader/presentation/settings_app_update_section.dart#L1097-L1180)）。
- **阶段与动作**：`AppUpdateProgressButtonPhase` = `ready / downloading / verifying / completed`，仅 `ready` 可点击，下载 / 校验 / 完成阶段禁止重复提交；取消下载与进度按钮共用同一动作布局（[settings_app_update_section.dart:760–880](../../../apps/reader/lib/features/reader/presentation/settings_app_update_section.dart#L760-L880)）。
- **通知服务**：`AppUpdateNotifier`（通道 `legado/app_update_notification`，方法 `showProgress` / `showComplete` / `showFailed` / `dismiss`，原生回 `cancelRequested`）由 `AppUpdateManager` 接入，进度通知按 500 ms 或 ≥1% 节流，完成 / 失败 / 取消分别通知或撤回；`PlatformException` / `MissingPluginException` 静默忽略（[app_update_notifier.dart:1–123](../../../apps/reader/lib/services/app_update/app_update_notifier.dart#L1-L123)、[app_update_manager.dart:1348–1418](../../../apps/reader/lib/services/app_update/app_update_manager.dart#L1348-L1418)）。
- **六端能力矩阵**：Android 进度条 + 取消动作；Windows WinRT Toast 进度 + 取消动作；macOS 文本 + Dock 角标 + 取消动作；Linux GNotification 文本 + 取消按钮；iOS 文本 + 取消动作（无 Live Activity）；鸿蒙 ArkTS 文本通知 + `additionalText` 百分比 + 取消操作按钮（`downloadTemplate` 降级）。完整矩阵见 §8。
- **细目**：[app-update-progress/README.md](./app-update-progress/README.md) · [交互稿](./app-update-progress/index.html)。待确认见 U-38～U-40。
- **验证**：`app_update` 相关 Dart 测试 446 例通过、`flutter analyze` 零 issue；原生代码除 Linux 外未在本地编译验证（由 CI 构建验证）；六端真机通知与读屏未验证（§17.8）。

### 16.6 小说沉浸阅读（reader-immersive，Flutter 侧已落地 · 参数待确认）

- **细目**：[reader-immersive/README.md](./reader-immersive/README.md) · [交互稿](./reader-immersive/index.html)。
- **口径**：文字阅读浮层不重排（同一 `Stack`，菜单显隐正文位移 0 px，隐藏时底部小进度 36px 高、12px 字）；隐藏状态栏开关（默认关闭，仅移动端，退出阅读恢复）；翻页动画设置项 滑淡 / cover / 无动画（已落地），**用户已确认默认 cover**（当前页整页跟手平移、下层目标页静止，接缝阴影约 28 px、2 px 分界线与圆形手柄（直径 `max(44, 12% 跨页宽)`）跟手；8 px 死区后按 `(|dx| − 8) / 跨页宽` 计进度、位移仍 1:1；本章首页 / 末页只做 0.22 阻力跟手并回弹、无接缝与手柄；松手进度 ≥ 35% 或同向速度 ≥ 400 px/s 完成，否则回弹，收尾 240 ms 且接缝随进度更新；点击自动播放 280 ms 用同一叠层视觉，接缝与分界线可见、只隐藏手柄；滑淡 210 ms / 4.5%，无动画、换章与重排直切）。减少动效时即时切换；[交互稿](./reader-immersive/index.html) 与上述 Flutter 行为一致（§8「小说沉浸阅读」、§12.1、§12.3、§13.3–§13.4、§15 U-41～U-43）。
- **实现状态**：设计稿 README 与交互稿已同步为默认 cover 与跟手拖动，三选项为滑淡 / cover / 无动画（U-43）；Flutter 侧「隐藏状态栏」（默认 `false`）已落地（[reader_settings.dart:202、271–274](../../../apps/reader/lib/features/reader/data/reader_settings.dart#L202-L274)、[reader_style_panel.dart:287–318](../../../apps/reader/lib/features/reader/presentation/reader_style_panel.dart#L287-L318)），沉浸浮层与底部小进度已落地（[reader_page.dart:2013–2037](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2013-L2037)、[reader_page.dart:3889–3933](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3889-L3933)）；翻页动画设置 `pageTurnAnimation`（默认 `cover`）与 cover 跟手拖动已落地（[reader_settings.dart:145–153、203、276–277、344、364、425–429](../../../apps/reader/lib/features/reader/data/reader_settings.dart#L145-L153)、[reader_style_panel.dart:275–283](../../../apps/reader/lib/features/reader/presentation/reader_style_panel.dart#L275-L283)、[reader_page.dart:3555–3595](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3555-L3595)、[reader_page.dart:4099–4697](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L4099-L4697)，原定向测试 `reader_page_turn_animation_test.dart` 已按用户要求从仓库删除）；Web 原型 `prototype/` 未改动。

### 16.7 整本下载与章节预加载（Flutter 客户端，已落地 · 参数待确认）

本节记录本期新增的下载入口、下载面板与「预加载章数」设置行的视觉与交互口径。**实现只在 Flutter 客户端**（`apps/reader/`），无独立设计稿，Web 原型与 `prototype/` 不新增下载入口与预加载设置项；参数沿用 §3 颜色 token、§6 触控下限（≥44px）、§12 动效与 §17 多端自适应口径，未确认取值标为「已落地 · 参数待确认」（U-44），不得写成「已实测」。需求文档见 [reader-unicode-preload-download/README.md](../../versions/reader-unicode-preload-download/README.md)。

**受影响范围（§14 清单）**：受影响端为 Flutter 客户端（`apps/reader/`），Web 原型与设计稿不适用；受影响断点为 §4 三档（`W` 手机 `<600` / 平板 `[600,1200)` / 桌面 `≥1200`）与紧凑横屏 `W≥600 && H≤560`，下载面板为底部弹层（最大宽 720），设置行随 §16.4 的设置页三档外壳；受影响输入方式为触控、鼠标、键盘（Tab / Enter / Space）与混合设备（§17.5）。

#### 下载入口（三处）

三处入口**仅在注入整本下载管理器时显示**；未注入时（离线组装、既有测试）全部隐藏，保持兼容（`reader_shell.dart:473-481` 的 `_downloadCallback`）。

| 入口 | 位置与形态 | 实现锚点 |
| --- | --- | --- |
| 阅读页顶栏（文本阅读） | 「下载整本」图标按钮，`Icons.download_rounded`，位于「换源」与夜间主题之间，tooltip「下载整本」 | [reader_page.dart:2207–2215](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2207-L2215)，key `reader-download-button` |
| 图文阅读「更多」菜单 | 新增「下载」菜单项，位于「刷新」与「夜读」之间；未注入下载管理器时禁用（§7 书源菜单同口径：菜单项最小高 44px） | [reader_page.dart:2433–2442](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2433-L2442) |
| 详情页底部操作区 | 「下载整本」描边按钮（`OutlinedButton.icon`，图标 18px），位于「放入书架」与「阅读」之间；`_busy` / `_pickingSource` 期间与详情页其它操作一致禁用 | [book_detail_page.dart:1213–1219](../../../apps/reader/lib/features/reader/presentation/book_detail_page.dart#L1213-L1219)，key `book-detail-download` |

- **顶栏按钮尺寸自适应**：顶栏动作按钮按可用宽收缩触控区（下限 32 逻辑像素），书名保底 48 逻辑像素：`actionSize = clamp((可用宽 − 48 返回 − 40 日志 − 48 书名保底) / 动作数, 32, 44)`，其中动作数含试读「加入书架」、「换源」、下载、夜间主题、本章书签与「详情」；窄屏新增下载入口后不挤掉标题、不整行溢出（[reader_page.dart:2147–2161](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2147-L2161)、§17.4 文本与缩放）。

#### 下载面板 `reader_download_sheet`

底部弹层 [`showReaderDownloadSheet`](../../../apps/reader/lib/features/reader/presentation/reader_download_sheet.dart#L18-L41)：`isScrollControlled`、`useSafeArea`（上安全区由拖拽柄处理，面板内 `SafeArea(top: false)`）、`showDragHandle`、`surface` 底、`dialogScrim` 遮罩、barrierLabel「关闭下载面板」、最大宽 720、顶部圆角 22、`clipBehavior: antiAlias`；`MediaQuery.disableAnimationsOf(context)` 为真时以 `AnimationStyle.noAnimation` 打开（§12.3）。关闭面板不取消下载，面板只通过 `ListenableBuilder` 监听 `ReaderDownloadManager` 刷新、不自存任务状态。

内容自上而下（`SingleChildScrollView`，内边距 `24, 0, 24, 24`，根 `ValueKey('reader-download-sheet')`）：

1. 标题「整本下载」20px/700 衬线；
2. 书名 15px/600，最多两行省略；
3. 状态与百分比同一行：状态 14px/600（`reader-download-status`），百分比 13px `muted`（`reader-download-percent`）；状态文案为 未开始 / 下载中 / 已暂停 / 下载完成 / 下载完成（有失败章节）/ 已取消 / 下载失败；
4. 仅 `running` 且当前章序号有效时显示「正在缓存第 N 章」12px `muted`（`reader-download-current`）；
5. 进度条 `LinearProgressIndicator`：高 6px、`accent` 填充、`line` 底、圆角 3（`reader-download-progress`）；
6. 「已缓存 X/Y 章」13px（`reader-download-cached`）；
7. 「失败章节：N」13px，有失败时用 `errorInk`，否则 `muted`（`reader-download-errors`）；
8. 动作区（`Wrap`，间距 12 / 行距 8）：开始 `FilledButton`、暂停与继续 `OutlinedButton`、取消 `TextButton`，key 依次为 `reader-download-start` / `-pause` / `-resume` / `-cancel`；按状态启用——开始用于 `idle` / `completed` / `completedWithErrors` / `cancelled`，暂停用于 `running`，继续用于 `paused` / `failed`，取消用于 `running` / `paused` / `failed`。

#### 设置页「预加载章数」行（0–24）

位于「设置 → 外观与阅读」的阅读样式行之后（[settings_preferences_section.dart:223–229](../../../apps/reader/lib/features/reader/presentation/settings_preferences_section.dart#L223-L229)）：

- 行结构：左侧 34×34 圆形图标底（`greenSoft` 底、`line` 描边、`Icons.download_for_offline` 18px `green`）→ 标题「预加载章数」16px/700 衬线 + 副标题「读完当前章后后台预取后续章节，0 为关闭」12px `muted` → `-` / `+` 圆形步进按钮（`Icons.remove_circle_outline` / `Icons.add_circle_outline`，19px；`IconButton` 最小触控 44×44，`paper` 底、`line` 描边，到 0 / 24 边界时对应按钮禁用）→ 当前值 52 逻辑像素宽居中（`关闭` 或 `N 章`，13px/600 `green`）。锚点：`_PreloadChaptersRow`（[settings_preferences_section.dart:483](../../../apps/reader/lib/features/reader/presentation/settings_preferences_section.dart#L483)），行内组装在 `:223-229`；key：`settings-appearance-preload`、`-decrease`、`-value`、`-increase`、`-hint`（[settings_preferences_section.dart:108-120](../../../apps/reader/lib/features/reader/presentation/settings_preferences_section.dart#L108-L120)）。
- 说明行：「后台预加载的章节写入本地缓存，可离线阅读；0 表示关闭，修改立即保存。」（12px、`muted`）。
- 取值范围：与 `ReaderSettings.preloadChapterCount` 一致——0–24、步进 1、默认 1（`reader_settings.dart:221-223`、`:262`）；0 显示「关闭」。修改立即通过 `onChanged` 写回设置并持久化，下次读完当前章后生效。
- 设置页路由需读取最新设置（[settings_route.dart](../../../apps/reader/lib/features/reader/presentation/settings_route.dart) 的 `settingsListenable` / `settingsReader`），否则改完仍显示打开路由时的设置快照。

#### 无障碍、减少动效与待确认

- 顶栏下载按钮与图文菜单项沿用既有图标按钮与菜单语义（可读名称由 tooltip / 菜单文案承担，装饰图标对读屏隐藏，§13.3）；下载面板按钮为原生 `FilledButton` / `OutlinedButton` / `TextButton`，键盘 Tab 可达、Enter / Space 触发；面板自身以 `barrierLabel` 关闭；设置行两个步进按钮带 tooltip「减少预加载章数」/「增加预加载章数」，到边界时语义报告禁用。读屏实测（TalkBack / VoiceOver）**未进行**。
- 减少动效：下载面板在 `MediaQuery.disableAnimationsOf(context)` 为真时不播放打开动画（§12.3）；进度条为静态值渲染，不新增常驻动画。
- 待确认（U-44）：预加载上限 24 与 `-`/`+` 步进（非滑块）的交互、下载面板状态文案与进度条规格（6px / 圆角 3）、下载入口图标与摆放顺序；真机触控与读屏未验证。
- **自适应验证结果（§17.8）**：本次改动**未**在 Web 端（不适用）、真机、textScale 1.0/1.3/2.0 与系统「减少动效」运行中切换下实测；已由 widget 测试覆盖入口渲染、面板状态与设置行步进（`reader_download_entry_test`、`reader_download_sheet_test`、`reader_download_wiring_test`、`settings_preferences_test`），A1–A10 其余项**未验证**（无设备/无真机环境），不得写成通过。

### 16.8 发现页书源按需加载（discover-lazy，原型 + Flutter 已落地 · 参数待确认）

- **口径**：目录行只显示书源名称与分组（不再显示「N 个入口」与读屏入口数）；首次进入全部收起、不预选书源或分类、不预解析 `exploreUrl`、不读写分类缓存。展开某源时才加载该源分类，面板内局部 `loading`（「正在加载分类…」/「正在刷新分类…」）→ `ready` 分类入口 / `empty`「没有可展示的发现分类」+「重试」 / `error`「分类加载失败」+「重试」 / `stale` 保留旧入口并提示「显示的是缓存，刷新失败」+「重试」；折叠不取消在途请求，再展开复用内存结果。刷新（顶部按钮 / 下拉）重读本地目录，仅刷新已展开源，全部收起时零解析。「去逛逛 / 看分类」清空筛选、只自动展开并加载目标源、不自动选中分类；点具体分类入口才进入书单。
- **实现**：Web 原型 [01-data.js:267–268](./prototype/js/01-data.js#L267-L268)（首次进入 `discovery` 为空展开、无选中源/分类）、[03-discover.js:82–126、141–175、289–320、424–431](./prototype/js/03-discover.js#L82-L126)（`discoverCategoryStates` / `loadDiscoverCategories` / `refreshDiscoverCatalog` / `openDiscoverSource`，以短延时模拟按需加载，不联网、不写缓存）、[06-sources.js:129–143](./prototype/js/06-sources.js#L129-L143)（`navigateSource` / `openSourceCategories` 改走 `openDiscoverSource`）；Flutter [discover_page.dart:294–297](../../../apps/reader/lib/features/reader/presentation/discover_page.dart#L294-L297)（`_refreshCatalog`）、[discover_page.dart:1007–1008](../../../apps/reader/lib/features/reader/presentation/discover_page.dart#L1007-L1008)（目录下拉刷新）、[discover_page.dart:1051–1054](../../../apps/reader/lib/features/reader/presentation/discover_page.dart#L1051-L1054)（顶部「刷新发现目录」）、[discover_page.dart:1259–1267](../../../apps/reader/lib/features/reader/presentation/discover_page.dart#L1259-L1267)（展开才触发加载、折叠不收在途请求）、[discover_page.dart:1281–1312](../../../apps/reader/lib/features/reader/presentation/discover_page.dart#L1281-L1312)（面板内局部 loading / 空 / 失败 / 缓存兜底 + 重试）、[discover_catalog_cache.dart:75](../../../apps/reader/lib/core/services/discover_catalog_cache.dart#L75)（`DiscoverCatalogCache` 逐源分类缓存与指纹失效）。交互契约见 [flows.json](./flows.json) `flow-catalog-browse` 的 `t-catalog-enter` / `t-catalog-expand` / `t-catalog-choose-entry` 与 `t-reuse-browse-source`；覆盖映射见 [flow-coverage.md](../../versions/modu-ui-handoff/flow-coverage.md) §3.1、§3.4。
- **多端与无障碍**：受影响端为 Web 原型与 Flutter；断点沿用 §17.2 三档与发现页 `C≤760 / C>760` 单双栏切换，不新增断点；输入方式为触控（展开标题、下拉刷新、点分类入口）、鼠标、键盘（展开标题与分类入口 Enter / 空格，「去逛逛」定位后聚焦目标源标题）与混合设备。局部状态在源面板内以 `role="status"` / `role="alert"` 播报，不占用结果区的 `.region-status`。**未验证**：真机触控与读屏（§17.8）。
- **待确认**：U-47～U-49（内存复用时长、筛选对展开状态的影响、刷新期间是否保留旧入口）。

## 17. 多端自适应规范（强制）

本章补齐「UI 调整必须考虑不同端自适应」的系统性要求。断点仍以 §4「断点定义（决议 D6）」为唯一来源，本章**不新增断点、不新增阈值**；本章规定各端形态矩阵、安全区、文本缩放、输入方式、动态变化、浮层叠加与验收方式。状态用词沿用文首「规范状态与唯一入口」的四档定义（已实测 / 已落地 / 设计稿定稿 · 待用户确认 / 提案 · 待用户确认）；凡本章写「强制」的条目是交付门槛，不是提案。

### 17.1 适用范围与原则（强制）

- **适用对象**：任何 UI/交互的设计、实现与调整，含 Web 离线原型（`prototype/`）、三份设计稿（`index.html` 与 `README.md`）、Flutter 客户端（`apps/reader/`），以及本规范自身与其验收测试。
- **双端同评**：同一改动必须同时评估 Web 原型与 Flutter 客户端；只在一端成立、或只为单一尺寸成立的方案不得交付（§14）。
- **断点全覆盖**：不得只按「桌面 1440」或「手机 390」单一尺寸设计；手机、平板、桌面三档必须逐档检查，紧凑横屏与窄手机 `<360` 单列（§17.2）。
- **输入方式全覆盖**：触控、鼠标、键盘与混合设备都必须可达（§17.5）。
- **静态正确不算通过**：窗口拉宽拉窄、横竖屏切换、左右手换边、浮层同时打开、虚拟键盘弹出后仍须符合 §17.6、§17.7。
- **口径不新造**：断点沿用 §4 的 `W` 三档（`<600`、`[600,1200)`、`≥1200`）与紧凑横屏覆盖 `W≥600 && H≤560`；内容层用 `C` 复刻容器查询阈值。不得为某一端或某一页面自设新断点。
- **状态标签**：未在原型或真机验证的取值必须写「已落地 · 参数待确认」（设计稿尚未落地时写「设计稿定稿 · 待用户确认」或「提案 · 待用户确认」），不得写成「已实测」（§14 其他强制条款）。

### 17.2 断点与端形态矩阵

| 端形态 | Web（`W`，CSS px） | Flutter（logical px） | 导航与布局形态 | 检查要点 |
| --- | --- | --- | --- | --- |
| 手机 | `≤599`（`W<600`） | compact（`<600`） | 0 占位悬浮抽屉、取消底部标签栏与 70px 占位（已落地；抽屉宽度 `min(64vw, 240px)` 与移除把手已确认（U-17、U-18），其余参数待确认见 U-19～U-21）；`page-wrap` 左右 20px，`<360` 为 16px | 顶栏 `72px + safe-top`；对话框与目录改底部抽屉；书架 3 列；正文始终满宽 |
| 平板 | `600–1199` | medium（`600–1199`，D6） | 0 占位悬浮抽屉；`page-wrap` 左右 30px；顶栏 112px（发现、搜书 96px） | 展至 `min(64vw, 240px)` 覆盖正文，正文不让位；无底部标签栏 |
| 桌面 | `≥1200` | expanded（`≥1200`，D6） | 232px 图文侧栏；收至 80px 时正文使用释放的宽度 | 顶栏 `min-height:121px`（发现、搜书 96px） |
| 超宽屏 | `≥1600` | 更宽的 expanded | **待确认（U-13）**：现状为 `.page-wrap` `max-width:1416px` 居中（§5 实测） | 确认前沿用现状；不得为超宽屏新增布局或第二套可点击区域，避免拉伸变形 |
| 紧凑横屏 | `W≥600 && H≤560`（已实测） | 同口径（`W≥600 && H≤560`） | 侧栏顶部 16px、导航项 44px、顶栏 64px、续读卡 136px、阅读顶栏 54px、底部工具栏 ≥58px、正文上内边距 82px | 叠加在三档之上，不另开一档 |
| 折叠屏 / 分屏 / 自由窗口 | 按当前实际宽度落入上述各档 | 同上 | **待确认（U-15）**：按当前实际宽度走三档，不做常驻双栏 | 跨断点按 §17.6 重算；任一时刻只出现一个侧栏 |
| 竖屏 / 横屏 | 由 `W`/`H` 与紧凑横屏覆盖判断 | `MediaQuery.orientationOf` + `W`/`H`，与 Web 同口径 | 旋转不改变章节、阅读位置与筛选 | 旋转后预加载范围与揭示圆心重算（§17.6、§17.7） |

- **悬浮抽屉已落地（手机 / 平板）**：[sidebar-overlay](./sidebar-overlay/README.md) 已取代原 72px / 80px 图标栏（正文满宽；呼出为屏幕中间横滑主入口 + 顶栏菜单，仅非阅读页面启用横滑，见 U-33；边缘把手已确认移除，U-18），本表手机 / 平板两行、§4 统一表与 A1 判定已同步为抽屉形态；抽屉宽度已确认 `min(64vw, 240px)`（U-17）、边缘把手已确认移除（U-18），圆角、阈值与采样、遮罩参数待确认（U-19～U-21）。
- **漫画图片旋转已落地（仅 Flutter 图片阅读模式）**：[comic-image-rotate](./comic-image-rotate/README.md) 为新增能力，不改本章三档断点与各档导航形态；旋转按钮在紧凑横屏（`W≥600 && H≤560`）优先同排、可用宽不足时换行且不缩小热区（双指旋转未实现，U-23 仍待确认）。
- **统一设置模块已落地**：[settings-module](./settings-module/README.md) 已按稿实现 Flutter 三档外壳（compact 全屏路由、medium 居中对话框最大宽 640 / 高 86%、expanded 420 侧滑面板，[settings_page.dart:145–175](../../../apps/reader/lib/features/reader/presentation/settings_page.dart#L145-L175)），Web 在桌面 232px 常驻侧栏内做目录 + 详情；不改本章三档断点与各档导航形态（U-25～U-28 待定稿）。
- **漫画阅读已落地（Web 原型 + Flutter）**：列宽封顶 720 逻辑像素、Flutter 底栏两行 / Web 单行进度条，不新增断点，窄屏仍满宽；阅读页横滑保留翻页（§8、§16.2）。自动下一章按视口高的 1/3 计算阈值，横竖屏、跨档或内容高度变化后按新滚动区高度重新武装（§8、§17.6）。
- **整本下载与章节预加载已落地（仅 Flutter 客户端，§16.7）**：阅读页顶栏新增「下载整本」按钮（按可用宽动态收缩动作按钮、书名保底 48 逻辑像素）；下载面板为底部弹层（最大宽 720、`useSafeArea`）；设置页新增「预加载章数」行（0–24 步进）。不改本章三档断点与各档导航形态，Web 原型与设计稿无对应改动（U-44 待定稿）。

- **Flutter 三档与 `ReaderFormFactor` 的对齐**：枚举为 `compact / medium / expanded` 三值（[reader_theme.dart:118](../../../apps/reader/lib/features/reader/presentation/reader_theme.dart#L118)），但 `formFactorFor` 的阈值是 600 / **1024**（[reader_theme.dart:120–124](../../../apps/reader/lib/features/reader/presentation/reader_theme.dart#L120-L124)），与 D6 的 600 / **1200** 不一致；阅读边距分档（[reader_settings.dart:252–262](../../../apps/reader/lib/features/reader/data/reader_settings.dart#L252-L262)）与阅读翻页模式（[reader_page.dart:829](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L829)）同样用 1024，而壳层与页面形态用 1200（[shelf_page.dart:467](../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L467)、[book_sources_page.dart:892](../../../apps/reader/lib/features/reader/presentation/book_sources_page.dart#L892)、[reader_page.dart:1613](../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1613)）。**统一口径：壳层与页面形态以 D6 的 600 / 1200 为准**（与 [sidebar-navigation](./sidebar-navigation/README.md):32–38 的断点表一致）；是否把 `ReaderFormFactor` 与阅读内部阈值一并统一见 U-16。
- **窄手机 `<360` 两端已一致**：Web 书架 3 列、间距 16px、左右 16px（§4）；Flutter 书架在 compact 且 `viewportWidth < 360` 时取 16px、否则 20px（[shelf_page.dart:585](../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L585)）。改脏边距时两端必须同步改。
- **一对一侧栏**：Web 与 Flutter 书架各自只出现一个侧栏（Flutter 壳层在书架页隐藏导航，见 [sidebar-navigation](./sidebar-navigation/README.md):71）；出现两个侧栏，或侧栏与底部标签栏并存，即不通过。

### 17.3 安全区与系统 UI（强制）

- **Web**：一律用 `env(safe-area-inset-*)`，不得写死像素补偿。已实测口径：手机文字阅读底栏贴底并计入安全区（§4）；图文流工具栏左右内边距取 `12px` 与安全区较大值、滚动区取 `8px` 与安全区较大值、底部留 `20px + 下安全区`（§8）。手机原 `103px + env(safe-area-inset-bottom)` 的底部留白在底栏取消后需按新稿重算（§4 已标注）。
- **刘海与圆角屏**：全屏阅读、底部抽屉、底部操作区必须让出顶部与底部安全区；底部入口不得压在系统手势条上。
- **Flutter**：安全区由 `MediaQuery` 统一读取一次再向下传递，子组件不重复读取（§4）；用 `SafeArea` / `MediaQuery.paddingOf` 取值，避免与 `viewInsets` 重复扣除（§16.3）。
- **虚拟键盘避让**：搜索联想沿用 §16.3 口径——手机预览底部 76px 标示键盘上沿，实际高度取设计上限与可用空间的较小值；Web 按 `visualViewport` 可见底边计算，Flutter 取 `SafeArea` 内约束与 `MediaQuery.viewInsets.bottom`，键盘上方另留 12px；不足一行先滚动输入框到可视区顶部，仍不足则收起并保留键盘搜索动作。**新增要求**：键盘弹出时阅读页顶栏与底栏、底部操作区（分页、加架、退出确认）、侧栏收展键均不得被遮挡，被遮挡即不通过。真机避让仍待验证。
- **无安全区等价**：`env()` / padding 为 0 时布局与有安全区时完全一致，不得用安全区做布局分支。

### 17.4 文本与缩放（强制）

- **两面都要过**：Web 浏览器缩放（100% / 125% / 150%）与 Flutter 系统字体放大（`MediaQuery.textScalerOf` / `textScaleFactor`）都必须保证换行、截断、不溢出。
- **验收档**：Flutter `textScale` 1.0 / 1.3 / 2.0；Web 缩放 100% / 125% / 150%（上限是否调整见 U-14）。凡在 2.0 / 150% 发生溢出、遮挡或热区被压缩，必须改为换行、省略或可滚动，**不得靠缩小热区消除溢出**。
- **触控下限不因缩放失效**：≥44px 通则与 §13.2 的已知例外（40px、36px）在放大后仍须保持有效热区。
- **截断必须保留语义**：单行省略仅用于视觉（如 §8 工具栏章标题单行省略并保留完整标题），完整文字须由 `aria-label` / `Semantics` / 提示保留；可读名称不得被截断丢失。
- **既有换行实现不得回退**：正文 `overflow-wrap:anywhere`（§8）、导入摘要长地址换行、结果详情链接长 URL 断行（§5）在放大后继续成立。
- **禁止**：针对某一字号删除功能项；放大后图标与徽章互相覆盖。

### 17.5 输入方式（强制）

| 输入方式 | 要求 | 来源 |
| --- | --- | --- |
| 触控 | 热区 ≥44px（已知例外不扩散）；悬浮抽屉以中间横滑为主入口（仅非阅读页面），松手判定 36px / 0.35px·ms，先过滤 5px 抖动、1.5 倍方向比；桌面侧栏横滑阈值横移 >36px 且 >纵移 1.5 倍；正文保留滚动与系统返回手势；图片旋转主键 44px 热区、48px 高 | §6、§13.2、§4、§8 |
| 鼠标 | hover 只预览不改状态（侧栏悬停不切页）；浮层离视口 ≥8px，悬停容错按 §12.1 | §7、[sidebar-navigation](./sidebar-navigation/README.md):48 |
| 键盘 | Tab 顺序、方向键、Enter / 空格、Esc；焦点环 2px `--accent` 偏移 4px（详情目录 2px）；关闭浮层归还焦点；Esc 先于全局快捷键 | §13.1、§13.4 |
| 混合设备 | hover 与焦点不得同时高亮两个活动项；以最近一次输入的模态为准；切到键盘后清除悬停高亮，切回鼠标后焦点环不消失 | **本章新增要求** |

- 漫画阅读：滚到底自动切章为滚动触发，不占用额外手势；沉浸切换只响应画面中央横向 27%–73% 的点按，不拦截正常滚动与翻页（§8、U-37）。
- 主流程必须可仅用键盘完成：侧栏打开与切换、搜索联想选择与提交、目录选择、主题切换（§13.4）。
- 同一动作经不同输入方式触发结果一致，例如主题揭示的圆心在键盘与鼠标下相同（§12.4 第 3 条）。

### 17.6 动态变化（强制）

- **跨断点 resize**：使用新宽度的初始形态；保持当前图标/入口、二级分组、选中态与正文滚动位置；不得重复加架、重复提交或重置筛选（§4 Flutter 自适应验收预期；U-06）。
- **滚动位置**：内容重排后若超过新滚动上限，以新上限为准（[sidebar-navigation](./sidebar-navigation/README.md):53）。
- **横竖屏切换**：保留章节、阅读位置、搜索范围与筛选；图文流按新滚动区高度更新预加载范围（§8「顺序与预加载」）。
- **左右手切换**：Web 与 Flutter 镜像后位置一致（§4「左右手镜像」）；先关闭旧浮层再换边，不改变当前视图（[sidebar-navigation](./sidebar-navigation/README.md):52）。
- **减少动效**：Web `prefers-reduced-motion:reduce` 同时覆盖普通元素与 `::view-transition-*`，`matchMedia` 在启动前与偏好变更时检查（§12.3）；Flutter 取 `MediaQuery.disableAnimationsOf(context)`；侧栏取消位移过渡、联想取消位移/渐变/旋转、主题揭示即时切换（§12.3、§13.5）。
- **强制**：上述任一项需要刷新页面或重进页面才生效，视为不通过。

### 17.7 叠加场景（强制）

- **层级**：对话框 > 侧栏与遮罩 > 搜索联想（局部层级 10，低于对话框，§16.3）；不得用更高 `z-index` 让联想压过对话框。
- **单焦点浮层**：同一时刻只保留一个「焦点浮层」；新打开浮层必须先关闭旧浮层（侧栏「先关闭旧浮层，不改变当前视图」，[sidebar-navigation](./sidebar-navigation/README.md):52；与 §16.3「两种下拉互斥」同向）。**新增要求**：联想与书源行菜单、侧栏子菜单与筛选浮层均不得同时展开；若业务需要连开，先关前者，状态可保留。
- **窄屏（`<600`）联想展开 + 侧栏展开**：以最近打开者为准；从侧栏打开时先收起联想并保留输入词，从输入框再聚焦时先收起侧栏；遮罩期间正文不可操作（§4）。
- **关闭优先级**：Esc 关闭最上层且后打开的浮层，焦点归还其触发入口；输入框内 Esc 先收起联想并保留输入，先于全局快捷键（§13.4）；**点遮罩不关闭侧栏**（已落地，U-33），遮罩只做背景隔离；抽屉展开时正文 `inert`，关闭只走「收起」按钮 / 反向滑动 / 选中导航项 / Esc 与系统返回（§4）。
- **揭示圆心随位置变化**：主题揭示圆心取按钮**当前**的 `getBoundingClientRect()` 视口中心（§12.4 第 3 条）；左右手换边、跨断点、旋转、键盘焦点移动后必须重新计算，不得缓存旧坐标。**新增要求**：Flutter 端在按钮布局完成后按当前 `RenderBox` 换算局部坐标，窗口变化后重算。
- **多个浮层同时打开**：对话框、目录、导入、退出确认与侧栏、联想互斥打开；同时出现两个对话框即不通过（§7 的关闭归还触发电同样适用）。

### 17.8 自适应验收清单（强制）

每项都必须实际执行，不得以「看起来没问题」代替。

| 编号 | 检查项 | Web 检查方式 | Flutter 检查方式 | 判定 |
| --- | --- | --- | --- | --- |
| A1 | 断点形态 | 360 / 599 / 600 / 1199 / 1200 / 1440 / 1600 宽度逐档检查 | compact（`<600`）/ medium（600–1199）/ expanded（≥1200）；已有用例覆盖 360/599/600/1199/1200（[sidebar-navigation](./sidebar-navigation/README.md):76；抽屉用例另见 [sidebar-overlay](./sidebar-overlay/README.md):7 的 12 例） | 导航形态、内边距、顶栏高、书架列数、对话框/抽屉形态一致；手机 / 平板为 0 占位悬浮抽屉、正文满宽；无双侧栏、无旧 72/80 图标栏与底部标签栏残留 |
| A2 | 紧凑横屏 | `W≥600 && H≤560`（如 800×400） | 同口径窗口 | 侧栏 16px / 导航项 44px、顶栏 64px、续读卡 136px、阅读顶栏 54px、底栏 ≥58px |
| A3 | 安全区 | 无安全区与设备模拟（`env()` 非 0）各一次 | 真机刘海机，或注入 `MediaQuery` padding | 底栏、抽屉、图文流工具栏、底部操作区不被遮挡 |
| A4 | 虚拟键盘 | 移动端模拟 + `visualViewport` 变化 | 真机或模拟器弹键盘 | 联想高度、阅读页与底部操作区避让、输入框可达且不被遮挡 |
| A5 | 缩放与字体 | 100% / 125% / 150% 缩放 | textScale 1.0 / 1.3 / 2.0 | 换行、截断、无溢出；≥44px 热区仍有效 |
| A6 | 输入方式 | 鼠标、触控模拟、键盘各走一遍主流程 | 触控与外接键盘各一遍 | 焦点环可见、焦点归还、Esc 优先级、无双高亮 |
| A7 | 动态变化 | 拖窗口跨 599↔600、1199↔1200，旋转、左右手切换 | 同上（含 `modu_responsive_test.dart`、`reader_shell_responsive_test.dart`） | 选中态与滚动位置保持、不重复加架、无需刷新 |
| A8 | 浮层叠加 | 窄屏展开联想后打开侧栏，再开对话框，连按 Esc | 对应场景 | 层级正确、单焦点浮层、关闭顺序与焦点归还正确 |
| A9 | 减少动效 | 系统开启「减少动态效果」并在运行中切换 | `MediaQuery.disableAnimations` 开启与切换 | 主题揭示即时、侧栏无位移、联想无位移，偏好变更即时生效 |
| A10 | 超宽屏 | 1600 与 1920 宽度 | 更宽的 expanded 窗口 | 沿用 `max-width:1416px` 居中，无拉伸、无第二套布局（U-13 确认后更新本项） |

**本次落地的未验证边界（2027-01-01，强制记录）**：三份新稿已落地到 Web 原型与 Flutter，但下列 A 项未实测，不得写成通过：

- **真机**：悬浮抽屉的手势阈值与采样（36px / 0.35px·ms / 约 80ms 估速）、系统返回与系统手势冲突、安全区与刘海（A3）、软键盘避让（A4）、A2 紧凑横屏真机、图片旋转的触摸与横向滚动；目前只有 widget 测试与离线原型验证。
- **真实下载安装**：Agent 运行时与应用更新的真实下载、校验、安装、回退与系统授权未做端到端验收；本次只验证状态机、组件渲染与既有管理器接线，Web 端为离线演示数据。
- **读屏**：VoiceOver / TalkBack 实测（抽屉焦点域与 `inert`、旋转 `liveRegion`、设置分组播报）未做，仅按 §13.3 约定语义口径。
- **缩放与输入**：A5（Flutter textScale 1.0/1.3/2.0、Web 100%/125%/150%）、A6 混合设备双高亮、A8 浮层叠加连按 Esc、A10 超宽屏未逐项实测；A9 系统「减少动效」在运行中切换的实测未做（Web 已按 `responsive.css:402–406` 关闭过渡，Flutter 抽屉与旋转已读 `disableAnimationsOf`）。
- **A1 判定**：手机 / 平板判定已改为「0 占位悬浮抽屉、正文满宽、无旧 72/80 图标栏与底部标签栏」；Web 抽屉形态见 `responsive.css:96–151`，真实移动浏览器的 `touch-action` 行为未在真机确认。
- **漫画阅读**：自动下一章的真机手感（80px / 视口 1/3 阈值与防抖）、沉浸点中央的误触率、图片磁盘缓存真实读写与 512 MiB 淘汰、真实网络下载（含 `Referer` 图片下载、`book_downloads.json` 跨进程恢复）及取消 / 重试路径未在真机验证；本轮只做静态与文档校验（§14）。
- **整本下载与章节预加载（§16.7）**：仅 widget / 单元测试覆盖下载入口渲染、下载面板状态与操作、设置行步进（`reader_download_entry_test`、`reader_download_sheet_test`、`reader_download_wiring_test`、`settings_preferences_test`）；A2 紧凑横屏、A5 缩放与字体（textScale 1.0/1.3/2.0）、A6 混合设备、A9 减少动效运行中切换均**未验证**；Android 前台服务（`legado/reader_download` 原生保活）原生已落地（`ReaderDownloadService` / `ReaderDownloadChannel`、manifest 三项权限与服务组件、通知图标）但**未编译、未实机**，读屏（TalkBack / VoiceOver）未做。

- **应用更新与通知**：六端原生通知的真机展示、点击与取消动作、Android 13+ 通知授权、Windows Toast 免安装注册与冷启动激活、macOS 与 iOS 通知授权、Linux 桌面通知差异、鸿蒙进度模板与操作按钮均未在真机验证；原生代码除 Linux 外未在本地编译验证（由 CI 构建验证）；应用更新按钮只经 Dart 测试（`app_update` 相关 446 例）与 `flutter analyze` 验证，未做真机触控与读屏。

**交付门槛（强制）**：

- 任一 A 项**未执行或未通过**，不得交付，也不得在交付说明中写「自适应已通过」（§14）。
- 交付说明必须写出实际检查值与结论，格式示例：`自适应验证：Web 360/599/600/1199/1200/1440/1600 通过；Flutter compact/medium/expanded + textScale 1.0/1.3/2.0 通过；安全区 / 键盘避让：未验证（无真机）`。
- 不具备条件验证的项（如无真机）必须明写「未验证」与原因，不得默认为通过，并按 §14 记入交付说明与 §15 待确认。
