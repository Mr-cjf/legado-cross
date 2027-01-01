# 墨读 · 悬浮导航抽屉

## 实现状态

2027-01-02 更新。手机和平板的抽屉宽度已确认为 `min(64vw, 240px)`，收起后不显示边缘把手（U-17、U-18）；Web 原型（`prototype/`）与 Flutter（`sidebar_navigation.dart:407–411`）均已同步：抽屉宽度 0.64 / 240、圆角 18、无边缘把手，呼出入口为内容区横滑与顶栏菜单。下列 Web 原型与 Flutter 状态为上一版记录，本轮未复验两端实现。

**Flutter 客户端已实现**：`sidebar_navigation.dart` 悬浮抽屉（阈值、左右手镜像、语义、`inert` 背景隔离与控制器）；`shelf_components.dart` 新参数；`discover_page.dart`、`book_sources_page.dart` 的 `onOpenMenu`；`shelf_page.dart` 接线；`reader_shell.dart` 接线（F5 进行中）；`settings_route.dart` 组装；`ai_assistant_tab.dart` 设置入口。测试：`apps/reader/test/features/reader/sidebar_overlay_test.dart` 12/12 通过。

**Web 原型已实现**：`prototype/discovery.html` 新 DOM；`prototype/css/tokens-base.css`、`prototype/css/responsive.css`（零占位、遮罩、`touch-action`）；`prototype/js/02-nav.js`（中间横滑为主入口、阈值判定、点遮罩不关闭、反向滑动关闭、选中自动收起、Esc、阅读页不启用）；`prototype/js/09b-settings.js` 设置面板接线。

**未完成**：测试迁移（N1/N2）；`reader_shell.dart` 接线收尾（F5 进行中）；真机验证；读屏实测。

**待确认与验证**　圆角、速度阈值与采样、遮罩浓度与淡入时长仍待确认。真机系统返回、读屏、软键盘、安全区与字体缩放待验证。详见[待确认与验证边界](#待确认与验证边界)。

**手机和平板在非阅读页从屏幕中间横滑即可打开抽屉，阅读页保留横滑翻页。** 打开[离线交互稿](index.html)，默认预览左手手机。在书架中央向右滑，再点左下角「收起」。顶部可切换设备、手别和亮暗主题。点「继续阅读」可试两页横滑。[预览图索引](previews/INDEX.md)覆盖三态与左右手布局。演示数据仅在本页生效，未接入业务。

## 设计依据与范围

手机和平板的抽屉在三态下均占 0px，正文保持满宽。桌面保留常驻 232px 图文侧栏。

本稿取代[旧稿的手机和平板方案](../sidebar-navigation/README.md#L30-L42)，去掉 72/80px 常驻图标栏、手机 32px 平移和平板 152px 退让。继续取消底栏及其占位。沿用[六种交互](../sidebar-navigation/README.md#L44-L55)中的凹槽跟随、换边和选中态延续；旧稿的分组联动由悬浮子菜单承载，本稿改由正文筛选承担。手机和平板通过正文筛选切换分组，抽屉内不叠加悬浮子菜单。桌面保留原有收展与子菜单规则，演示只展示常驻状态。

依据[视觉规范 §4](../visual-spec.md#L83-L124)、[§12 动效](../visual-spec.md#L271-L322)、[§13 无障碍](../visual-spec.md#L323-L364)及[§17 多端自适应](../visual-spec.md#L497-L599)。上一版实现记录见上文「实现状态」。规范 §4、§6、§12、§13、§15、§16.2、§17 与响应式用例、交互契约的同步仍需在收尾时核对。

## 呼出与关闭方式

| 操作 | 入口 | 规则 |
| --- | --- | --- |
| 呼出 · 主入口 | 非阅读页横滑 | 在书架、发现、书源、AI 助手、我的等页面，可从内容区任意位置起手，无需贴边。左手向右滑，右手向左滑，抽屉跟手移入 |
| 呼出 · 辅助入口 | 顶栏菜单 ≡ | 点击立即展开。阅读页仅通过此按钮打开抽屉，正文横滑只翻页 |
| 关闭 · 主入口 | 抽屉内固定「收起」 | 左手在左下角，右手在右下角。列表滚动时按钮留在原位 |
| 关闭 · 其他方式 | 抽屉内反向滑动、选项、Esc | 左手向左滑，右手向右滑。选中任意导航项（含当前项）自动收起。键盘按 Esc 收起 |
| 保持展开 | 遮罩 | 只隔离背景，点按或滑动均不关闭，不触发底下的控件 |

## 三态与手势

| 状态 | 操作与判定 | 画面与焦点 |
| --- | --- | --- |
| 收起（默认） | 非阅读页横滑，或点顶栏菜单 | 正文满宽可滚动，抽屉在屏外，遮罩不拦截输入 |
| 拖动中 | 横移绝对值大于纵移的 1.5 倍才接管。沿开合方向位移 ≥36px **或** 速度 ≥0.35px/ms 即完成动作，否则回弹 | 按位移与抽屉宽度之比更新进度，限制在 0–1。遮罩随进度变深或变浅，正文位置、列数和滚动值保持不变。接管后背景置 `inert`，回弹或取消时复位 |
| 展开 | 点固定「收起」、在抽屉上反向滑动、选中导航项或按 Esc 关闭。点遮罩保持展开 | 选中槽跟随当前项。背景 `inert`，导航列表独立滚动，关闭时焦点返回顶栏菜单 |

按**当前页面和起手位置**分配手势。阅读页横滑正文只翻页。独立全屏阅读路由没有壳层时，壳层不监听手势。纵向优先滚动。可从屏幕中间起手避开 Android 系统返回手势。指针取消或失去捕获时恢复原态，拖动后的合成点击不触发导航。

**touch-action 与真实触摸**　`.page`、`.drawer-scroll`、`.viewport` 与 `.screen`、`.veil`、`.drawer` 一样必须显式声明 `touch-action:pan-y pinch-zoom`。手势的 `touch-action` 交集在最近滚动容器处截断：`.page` 和 `.drawer-scroll` 是纵向滚动容器，`.viewport` 是横向滚动容器，只要其中任一保持 `auto`，真实触摸横滑就会被浏览器接管并向页面发 `pointercancel`，抽屉按当前状态复位回弹。鼠标拖动和 tap 不会触发这条路径，验证必须用 `hasTouch:true` 上下文加 CDP `Input.dispatchTouchEvent` 发真实触摸，仅鼠标或 tap 不足以覆盖。

## 尺寸、主题与动效

| 项目 | 交互稿取值 | 依据 |
| --- | --- | --- |
| 手机与平板抽屉 | `min(64vw, 240px)`，视口宽 360px 时为 230.4px，宽 390px 时为 240px。内侧圆角 18px | 宽度已确认，圆角待确认 |
| 桌面侧栏 | 视口宽 ≥1200px 时常驻 232px | 沿用桌面布局 |
| 菜单与收起 | 顶栏菜单 44×44px，抽屉底部「收起」84×44px，箭头指向收起方向 | 触控范围至少 44×44px |
| 导航项 | 高 48px、间距 6px、指示条 3×22px，外侧内边距 22px、内侧 16px、分隔线 1px | 沿用旧稿，操作热区至少 44×44px |
| 位移与速度 | 36px 或 0.35px/ms（Flutter 350 逻辑像素/秒）。演示先过滤 5px 抖动，按最近约 80ms 样本估速 | 速度、抖动与采样细节为提案 |
| 动效 | 拖动 0ms，松手或点击开合 260ms，凹槽 220ms，均用 `cubic-bezier(.22,.8,.28,1)`。遮罩 200ms 线性 | 继承侧栏曲线，遮罩时长为提案 |

昼夜直接切换。取色来自 [tokens-base.css:1–17](../prototype/css/tokens-base.css#L1-L17) 与[视觉规范 §3](../visual-spec.md#L43-L77)。纸底 `--paper`、抽屉 `--sidebar`、凹槽 `--green-soft`、选中项 `--green`、焦点 `--accent`、阴影 `--shadow`。遮罩使用现有 `#10251c55`，保留背景清晰度，便于观察位置。封面用 §3 三组排版封面色对，插图和图标内联。

## 响应式与无障碍

| 布局视口 W | 导航 | 正文可用宽度（未计安全区和滚动条） |
| --- | --- | --- |
| 手机 W < 600 | 默认收起，非阅读页可横滑，顶栏菜单可点按 | W，左右内边距 20px，W < 360 时 16px |
| 平板 600 ≤ W < 1200 | 同手机，抽屉宽 240px | W，左右内边距 30px |
| 桌面 W ≥ 1200 | 常驻 232px，无遮罩，不监听抽屉开合手势 | 默认 W − 232px，沿用桌面布局 |

- 预览器手动选档，窄窗口可横向查看完整大画布。产品按实际窗口宽度切档，正文容器独立计算列数。紧凑横屏 W ≥ 600 且 H ≤ 560 时导航项 44px，顶栏 64px。安全区只扣一次，键盘弹起后按可见高度滚动，放大文字不缩热区。
- 左手模式的菜单在左侧，手指向右滑，抽屉从左侧滑出。点左下角「收起」或在抽屉上向左滑关闭。右手模式镜像，菜单在右侧，向左滑打开右侧抽屉，点右下角「收起」或向右滑关闭。文字和导航顺序保持。换边先关闭旧浮层，跨档恢复默认形态，保留页面、筛选、阅读进度和滚动位置。
- 顶栏菜单标注「打开导航菜单」，同步 `aria-expanded` 和 `aria-controls="drawer"`。固定按钮可见文字为「收起」，`aria-label="收起导航"`。展开时 `role="dialog"`、`aria-modal="true"`，焦点落在 `aria-current="page"`。Tab / Shift+Tab 在抽屉内循环，方向键移动，Enter / 空格选中。Esc 优先关闭最上层。无论通过菜单还是横滑打开，关闭后焦点都返回顶栏菜单。焦点环 2px，偏移 4px，贴边处内收避免裁切。
- 对话框优先于抽屉，抽屉优先于联想，打开前关闭其他焦点浮层。减少动效时直接开合，拖动只判定手势，取消滑动、渐变和凹槽过渡。桌面不锁焦点。

## 实现参考（改动前锚点与目标行为）

| 改动前锚点 | 目标行为 |
| --- | --- |
| [discovery.html:55–85](../prototype/discovery.html#L55-L85)、[193–202](../prototype/discovery.html#L193-L202) | 复用一套主导航、`.nav-slot`、`#sidebar-veil`、手别设置。保留顶栏菜单，保留搜书、导入，桌面沿用 `#sidebar-toggle`、`#sidebar-flyout` |
| [tokens-base.css:48–73](../prototype/css/tokens-base.css#L48-L73)、[90–131](../prototype/css/tokens-base.css#L90-L131)、[responsive.css:96–115](../prototype/css/responsive.css#L96-L115) | 两个移动档清零左右网格占位和旧平移，安全区放入内容内边距。只对抽屉做 transform、遮罩做 opacity，隔离背景滚动且避免滚动条消失引起重排 |
| [02-nav.js:22–65](../prototype/js/02-nav.js#L22-L65)、[94–147](../prototype/js/02-nav.js#L94-L147)、[173–232](../prototype/js/02-nav.js#L173-L232) | 手机和平板共用手势分流、跟手、速度判定和取消恢复。阅读正文保留翻页。遮罩仅拦截背景，收起按钮固定，选中自动收起并归还焦点。桌面保留子菜单。开合不调用 `go()` |
| [sidebar_navigation.dart:19–64](../../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L19-L64)、[413–621](../../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L413-L621) | `ModuSidebarFrame` 及其 State 保留断点和同一正文子树，移动档 `reserved`、`shift` 都为 0。用 `Stack` 叠加遮罩和定宽抽屉，按进度平移，增加焦点域、背景语义隔离、返回键及减少动效处理 |
| [reader_shell.dart:565–618](../../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L565-L618) | 保留 `IndexedStack` 和 `sidebarVisible: !onShelf`。给非书架页顶栏提供打开回调，扩展仅手机的 `slot.collapse()` 逻辑，系统返回先收起。Flutter 当前四项，稿按 Web 五项演示 |
| [shelf_page.dart:448–523](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L448-L523)、[550–578](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L550-L578) | 书架继续独占一套导航。顶栏接同一抽屉控制器，导航与设置回调先收起，正文按满宽布局，保留滚动键和筛选 |
| [shelf_components.dart:638–694](../../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L638-L694)、[715–895](../../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L715-L895) | 移动抽屉始终按图文态排版，去除移动窄栏分支，复用 `SidebarNavGroup` 与镜像，短屏列表独立滚动，底部「收起」始终可见 |

### 实现注意

- 宽视口或窄预览窗口下 `.viewport` 会横向滚动以查看完整画布。声明 `touch-action:pan-y pinch-zoom` 后该区域不再响应触摸横滚，画布改由滚动条与触控板/Shift+滚轮横向移动，正文纵向触摸滚动不受影响。这是确保抽屉横滑优先的取舍；若后续要求画布支持触摸横滚，需要把预览控件移出手势区或另做手势隔离。

## 待确认与验证边界

- **U-18 已确认移除边缘把手（已落地 Web 原型 + Flutter）**。原把手尺寸和高度条目作废，收起时无贴边控件或独立热区；呼出入口只留内容区横滑（非阅读页）与顶栏菜单。抽屉宽度已确认为 `min(64vw, 240px)`（Flutter `kSidebarDrawerWidthFactor=0.64`、`kSidebarDrawerMaxWidth=240`，[sidebar_navigation.dart:409–411](../../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L409-L411)）。
- **U-33 已确认开合方式**。非阅读页以内容区任意位置横滑为主，顶栏菜单为辅助。阅读页仅可点菜单呼出。固定「收起」、抽屉内反向滑动、选中导航项与 Esc 均可关闭。点遮罩保持展开。
- **仍待确认**的项目包括圆角、速度阈值及采样、遮罩浓度与淡入时长、其他横滑组件与抽屉的手势优先级、预览画布禁用触摸横滚的取舍。默认左手沿用现状，首次手别、跨设备同步及 Flutter 设置入口沿用 U-05、U-08 的待定范围。

本轮离线交互稿的实测记录见[预览清单](previews/previews-manifest.json)。Web 原型与 Flutter 客户端仍需按 §17.8 对照测试 359/360、599/600、1199/1200、1440/1600、800×400 横屏与旋转，覆盖鼠标、触摸、键盘和混合输入。真机系统返回、读屏、软键盘、安全区与字体缩放尚未验证。
