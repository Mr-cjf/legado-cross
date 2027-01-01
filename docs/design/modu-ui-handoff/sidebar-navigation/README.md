# 墨读 · 侧边栏与左右手模式

## 实现状态

更新日期：2027-01-01。**手机与平板部分已被 [sidebar-overlay 悬浮抽屉提案](../sidebar-overlay/README.md) 取代**：移动端改为零占位悬浮抽屉（以屏幕中间横滑为主入口，遮罩只隔离背景、点按不关闭），Web 原型与 Flutter 客户端均已落地，见该稿「实现状态」。**桌面 232px 常驻侧栏保留**，继续按本稿实现与验收。本稿手机 72px / 平板 80px 图标栏内容保留作历史记录与桌面参考。

手机取消底部标签栏，保留一列始终可见的导航图标。在「我的 → 导航设置 → 侧边栏位置」选择左手或右手，侧栏就贴到对应屏幕边缘。收起、换边或调整窗口时，当前图标、二级分组和正文滚动位置应保持不变。

直接打开 [交互稿](index.html) 即可离线体验。顶部六个演示按钮、手别和主题快捷开关仅供评审。下方是 Web 五入口方案，书目和分组用作示例。设置只在本次打开期间生效。**部分已落地**：桌面档（≥1200px，232px 常驻侧栏）在 Web 原型与 Flutter 客户端沿用本稿，落点见下文「设置入口和实现落点」；手机 / 平板两档已由 [悬浮抽屉](../sidebar-overlay/README.md) 取代。

规范入口：[UI 规范](../visual-spec.md)（唯一入口；同步规则见 §14）。

预览截图与已知限制：[previews/NOTES.md](./previews/NOTES.md)（8 张 PNG，含渲染环境、状态核对与字体回退说明）。

## 设计依据

参考 BeiYu-北煜的 [《侧边栏除了展开和收起，还能怎么玩？6 种交互演示，附 AI 提示词》](https://www.bilibili.com/video/BV1iy2rzjEzG/)。44 秒竖屏视频无字幕，依据已提供的简介、交互名称和时间点进行设计。未取得画面内 AI 提示词或原始动画参数。下文的动效、等待时间、触控阈值原为待确认提案，现按已落地实现记录，未验证项见文末待确认。

色值来自 [Web 主题变量](../prototype/css/tokens-base.css#L1-L17) 和 [Flutter ModuPalette](../../../../apps/reader/lib/features/reader/presentation/reader_theme.dart#L182-L225)。字号、衬线标题、墨绿色书签、书架与雾港示例沿用墨读风格，插画和图标内联绘制。

| 用途 | 亮色 | 暗色 |
| --- | --- | --- |
| 侧栏 `sidebar` | `#efeee8` | `#101b16` |
| 浮层、设置 `surface` | `#fffefa` | `#1b2b23` |
| 正文底色 `paper` | `#f8f7f3` | `#13201b` |
| 选中底色 `green-soft` | `#e4ece4` | `#2c4335` |
| 指示条、主按钮 `green` | `#2a5142` | `#abc7ab` |
| 分隔线 `line` | `#e4e5dc` | `#304034` |

## 断点和手别

手机与平板两档已被 [悬浮抽屉](../sidebar-overlay/README.md) 的零占位悬浮抽屉取代（无 72 / 80px 常驻图标栏、无正文让位，遮罩只隔离背景、点按不关闭）。下表仅桌面档继续有效：

| 视口宽度 | 首次进入 | 展开、收起时的正文 |
| --- | --- | --- |
| 手机 ≤599px（已取代） | 悬浮抽屉占 0px，无底部标签栏；从屏幕中间横滑、顶栏菜单或把手打开 | 正文满宽无让位，详见[悬浮抽屉稿](../sidebar-overlay/README.md) |
| 平板 600–1199px（已取代） | 同手机，抽屉宽度封顶 | 正文满宽无让位，详见[悬浮抽屉稿](../sidebar-overlay/README.md) |
| 桌面 ≥1200px | 232px 图文侧栏 | 收至 80px，正文使用释放的宽度 |

左手时侧栏固定在左，右侧有 1px 分隔线，展开内边距左 22px、右 16px。选中槽的 3×22px 指示条在左，图标在文字左侧，二级菜单向右打开。右手时整套位置对调，分隔线移到左侧，指示条靠右。文字阅读方向、图标语义和条目顺序保持原样。底部主题键与收展键随侧栏换边，方向箭头反转。侧栏尊重屏幕安全区，入口高 48px，操作热区至少 44px。短屏可以单独滚动侧栏。

桌面档点击侧栏下方的绿色按钮收展。展开与收起的手势以 [悬浮抽屉稿](../sidebar-overlay/README.md) 为准：非阅读页从屏幕中间横滑，左手右滑、右手左滑，横移超过 36px 且大于纵移的 1.5 倍时响应，正文保留滚动和系统返回手势。跨断点时使用新宽度的初始形态。

## 六种交互

| 视频时间与交互 | 在稿中复核 | 规则与动效（落地口径） |
| --- | --- | --- |
| 00:04 凹槽跟随 | 点书架、发现、书源 | 共用一个选中槽，220ms 滑到新入口，缓动 `cubic-bezier(.22,.8,.28,1)`（与 260ms 收展共用 `--motion-curve`）。悬停只预览，不切页。当前项保留 `aria-current="page"` |
| 00:08 页面退让 | 点绿色收展键两次 | 侧栏与正文同时变化，260ms，缓动 `cubic-bezier(.22,.8,.28,1)`。移动端由[悬浮抽屉](../sidebar-overlay/README.md)的零占位抽屉取代 |
| 00:13 悬浮子菜单 | 从「书架」慢慢移向「在读」 | 停留 140ms 打开。透明热区覆盖侧栏内边距、描边和 10px 视觉间隙。进入子菜单立即取消关闭，斜穿相邻行保留 220ms，离开两区 260ms 后关闭 |
| 00:18 双层联动 | 选择「书架 → 在读」，再点正文的「已读完」 | 选择二级项同步更新一级、筛选条和正文。再次打开浮层时，对勾跟随上次选择。每个一级入口独立记录分组 |
| 00:22 按钮换位 | 点顶部左右手开关或进入设置 | 收展键和槽位随栏即时换边，正文边距在 260ms 内平移。先关闭旧浮层，不改变当前视图 |
| 00:27 选中态延续 | 在「书架 → 全部」向下滚动，再收展侧栏 | 只改变布局，保留页面节点、分组和滚动容器。内容重排后若超过新滚动上限，以新上限为准 |

桌面档触屏可点一级图标切页，再点当前窄栏图标打开分组，也可直接点正文筛选。键盘在一级入口按朝向正文的方向键或 ↓ 打开，Tab 移动，Esc 关闭并返回入口。桌面子菜单点浮层外关闭；移动端遮罩点按不关闭，见[悬浮抽屉稿](../sidebar-overlay/README.md)。开启系统「减少动态效果」后取消位移过渡，保留选中反馈及跨区容错时间。

## 设置入口和实现落点（桌面档与历史锚点）

以下锚点为三档侧栏落地时的代码位置（行号按改动前版本，实现后已变化）；手机 / 平板 72 / 80px 图标栏部分已被 [悬浮抽屉](../sidebar-overlay/README.md) 取代，仅桌面 232px 常驻与手别镜像继续有效，现行移动端实现见该稿。

### Web 原型

- [discovery.html:2](../prototype/discovery.html#L2) 设置 `data-hand="left"`；[discovery.html:64–68](../prototype/discovery.html#L64-L68) 为唯一一套主导航，[L74](../prototype/discovery.html#L74) 是 `#sidebar-toggle`，[L77](../prototype/discovery.html#L77) 是 `#sidebar-flyout`，[L78](../prototype/discovery.html#L78) 是 `#sidebar-veil`；[discovery.html:193–201](../prototype/discovery.html#L193-L201) 的 `#navigation-settings` 提供「侧边栏位置」与两个互斥的 `button[data-hand]`「左手／右手」，沿用 [assistant-connect.css:19–32](../prototype/css/assistant-connect.css#L19-L32) 的设置行。手机底栏及其占位已删除。
- [tokens-base.css:58–129](../prototype/css/tokens-base.css#L58-L129) 统一网格留位、固定边、描边、内边距、槽位指示条、收展键与 flyout/veil；[responsive.css:96–114](../prototype/css/responsive.css#L96-L114) 分别调整平板 80px 与手机 72px 规则，展开时 `--sidebar-space` 让位并启用遮罩。
- [11-app.js:3–8](../prototype/js/11-app.js#L3-L8) 保留 `data-nav` 委托，[02-nav.js:23–38](../prototype/js/02-nav.js#L23-L38) 定义 DOM 契约（`data-hand` / `data-side` / `data-sidebar`）与手别、收展逻辑（`setSidebarHand` [L63](../prototype/js/02-nav.js#L63)），[L94–111](../prototype/js/02-nav.js#L94-L111) 打开并渲染 `#sidebar-flyout`（`innerHTML` 见 [L107](../prototype/js/02-nav.js#L107)），[L217–221](../prototype/js/02-nav.js#L217-L221) 处理手别按钮与 `#sidebar-veil` 遮罩（现行行为已按悬浮抽屉稿改写，点遮罩不关闭）。换边和收展只更新布局，不再调用 `go()` 重置滚动；助手焦点与手机搜书、导入入口保留。[01-data.js:264](../prototype/js/01-data.js#L264) 与 [L280–281](../prototype/js/01-data.js#L280-L281) 是 `settings.hand` 的缺省回退与读写（`getHand` / `setHand`，默认左手）。

### Flutter 客户端

- [sidebar_navigation.dart:19–63](../../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L19-L63) 定义 `SidebarTier`（599/1199 断点）、`kSidebarPhoneRailWidth=72`、`kSidebarRailWidth=80`、`kSidebarExpandedWidth=232`、220/260 ms 动效与 `defaultSidebarExpanded`；[L93](../../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L93) `SidebarSurface`、[L413](../../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L413) `ModuSidebarFrame`（含 `_setExpanded`、手势、遮罩与紧凑手机抽屉）、[L624](../../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L624) `showSidebarHandDialog` 提供左右手对话框。手别偏好为 [reader_settings.dart:168–237](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L168-L237) 的 `SidebarHand` 与 `sidebarHand` 字段，由壳层和书架共享。
- [reader_shell.dart:153](../../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L153) 的 `_setSidebarHand` 持久化手别，[L569–586](../../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L569-L586) 以 `ModuSidebarFrame` 统一侧栏方向、宽度和选中槽，[L749](../../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L749) 判定手机档；窄屏底部 `NavigationBar` 已移除。切手时保留当前标签实例与滚动控制器。
- 书架自带导航，壳层在该页隐藏导航：[shelf_page.dart:306–310](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L306-L310) 的 `_setSidebarHand` 与 [L434–462](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L434-L462) 的 `ModuSidebarFrame` + `ShelfSidebar`（`phoneRail` 透传），[shelf_components.dart:638–879](../../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L638-L879) 的 `ShelfSidebar` 与设置/收展键；每页只出现一个侧栏。Flutter 是否同时保留样式面板第二入口仍属 U-08 待确认。

## 已同步的契约与验证

- [flows.json:2466–2619](../flows.json#L2466-L2619) 的 `t-viewport-phone-nav`、`t-viewport-tablet-rail` 已按三档侧栏（72/80/232）、取消底部标签栏与左右手镜像同步（`t-viewport-hash-route` 一并改写）；[flow-coverage.md:203–210](../../../versions/modu-ui-handoff/flow-coverage.md#L203-L210) 同步为三档侧栏描述。悬浮二级导航、手势、Escape 遮罩等侧栏 transition 在 Flutter 侧仍按「无定向通过用例」计，见该文 §0。
- 已落地测试：[modu_responsive_test.dart:536–620](../../../../apps/reader/test/features/reader/modu_responsive_test.dart#L536-L620)（360 宽 72px 图标栏、无 `NavigationBar`，600 宽 80px；用例名沿用「底栏和 80/232 侧栏对应」）、[reader_shell_responsive_test.dart:270/L325](../../../../apps/reader/test/features/reader/reader_shell_responsive_test.dart#L270-L330)（599/600 与 1199/1200 单套导航、80/232 侧栏）、[L685](../../../../apps/reader/test/features/reader/reader_shell_responsive_test.dart#L685)「右手模式：侧栏贴右缘、正文让位镜像，切回左手后复位」、[reader_shell_navigation_test.dart:705](../../../../apps/reader/test/features/reader/reader_shell_navigation_test.dart#L705)「手机图标栏 AI 助手入口：进入显示未接入提示，可切回书架」。本轮未复跑全量，通过状态以验收记录为准。

## 待确认（桌面档已落地，以下为待确认项）

以下四项对应 [UI 规范](../visual-spec.md) §15 的 U-05～U-08。

1. **U-05**：首次使用默认左手还是右手，是否增加自动模式及判断依据。稿中默认左手，仅支持手动切换。
2. **U-06**：手机是否默认收起，是否记住各断点上次展开状态。稿中手机默认 72px，跨断点恢复对应初始形态。
3. **U-07**：是否同时保留按钮与滑动两种展开方式，以及手机覆盖范围、动效和悬停时长。需要在真机上确认单手可达性和系统手势冲突。
4. **U-08**：Flutter 是否同时保留侧栏和阅读样式面板两个设置入口，手别偏好是否跨设备同步。
