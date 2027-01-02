# 映想 · 小说沉浸阅读

**提案 · 待用户确认**（翻页动画默认值已确认：`cover`）　[打开离线交互稿](./index.html)。本轮交付文字阅读设计稿；Flutter 客户端已接入「隐藏状态栏」开关（默认关闭），翻页动画设置按本稿默认 `cover` 已落地（`pageTurnAnimation`：`slideFade` / `cover` / `none`，`ReaderSettings` 默认 `cover`），共用 Web 原型 `prototype/` 未改动。

先把正文向上滚几行，记住一行字，再轻点中央收起菜单。观察这行字的位置和「当前滚动位置」，菜单切换时正文位移应为 **0 px**。默认动画就是「覆盖（cover）」：按住正文横向拖动，当前页整页跟手平移，露出下层静止的目标页，接缝有阴影、分界线与圆形手柄；松手进度 ≥ 35% 或同向速度 ≥ 400 px/s 完成，否则回弹。点「下一页」或左右方向键自动播放 280 ms 的同一叠层视觉。点「上一页」可反向对照；切到「滑淡」或「无动画」可比较三种动画。右侧箭头在阅读框外，便于比较。

## 竞品参考与设计取舍

根据任务提供的两张竞品截图描述，提取下面两种阅读状态。交互稿沿用映想的纸色、图标与试读文字。

| 状态 | 截图中的信息 | 本稿的处理 |
| --- | --- | --- |
| 菜单展开 | 顶栏含返回、书名和操作图标，底部有多行工具与进度控件 | 顶栏放返回、书名、书签、更多。底部依次为夜读与字号、章节进度、目录与朗读及界面设置。两端浮层只遮住局部，收起即能看到原处文字。 |
| 菜单隐藏 | 正文铺满阅读区，底部仅留「第919章 四环中期 6/6 99.9%」一行 | 左侧为章节名，右侧为章内页码和全书百分比。长章名先省略，数字保持完整。滚动模式建议只显示章名和百分比。 |

截图能说明信息层级。菜单动画、状态栏偏好和翻页手感是本稿的设计选择。

## 正文为什么会抖动

- [reader_page.dart:204](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L204) 用 `_chromeVisible` 控制菜单。现有 `_bodyHostKey` 已用 `GlobalKey` 保留正文子树。[展开时的 `Column` 与收起时的 `Stack`](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1952-L2038) 给正文的起点和可用高度不同。即使子树保留，同一行在屏幕上的位置仍会变化。
- **分页模式**将可用高度换算为页高，再写入[分页签名](../../../../apps/reader/lib/features/reader/presentation/pagination.dart#L120-L158)。页高改变会触发 [`paginateChapter` 重新分页](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3396)，再按 `_pendingOffset` 找回字符所在页。字符锚点相同，页首和行位置也可能改变。
- **滚动模式**的 [`_scrollController`](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L274) 设为 `keepScrollOffset: false`，不会借助 `PageStorage` 在滚动位置重建后自动恢复偏移。保留控制器仍需稳定视口，尤其在章末，视口增高还可能让当前偏移超过新的滚动上限。

## 菜单与小进度

文字阅读始终使用同一个 `Stack`。底层 `Positioned.fill` 保留正文宿主、刷新手势和滚动控制器。顶栏与底栏分别贴顶、贴底，独立于排版。下方小进度固定在安全区上沿，正文在两种状态下都留出同样的页脚高度，末行不会被小进度盖住。切换菜单只改变浮层可见性，不改正文约束、分页键、字符锚点或滚动偏移。

- 轻点正文中间 **27%–73%** 切换菜单。顶栏从上方 14 px、底栏从下方 18 px 淡入，收起时向外滑出并淡去，暂定 200 ms。小进度与菜单交替淡入。加载、空章或出错时保留必要的返回与重试入口。
- 小进度高度 36 px、字号 12 px，内容不响应点击。翻页时读取实际章内页码，滚动时沿用阅读进度。稿中以 920 章、每章 6 页模拟，末页前百分比最多显示 99.9%。
- 沿用 [_ChromeRegion 的触控、焦点和语义隔离](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3889-L3933)。浮层隐藏后立即停止接收输入，焦点回正文。打开界面面板时其余区域不可操作，Esc 先关闭面板并归还焦点。交互稿支持 Esc 切换菜单、正文聚焦后按 Enter 切换。

## 隐藏状态栏

从底栏「界面」或「设置 → 界面设置」进入，「隐藏状态栏」默认关闭。开启后只在阅读期间隐藏顶部系统状态栏，展开阅读菜单仍沿用偏好，底部导航和返回手势保留。退出阅读恢复进入前的系统栏状态，再次进入时重新应用偏好。前后台切换只在阅读路由仍处于前台时重设。

| 平台 | 计划行为与限制 |
| --- | --- |
| Android | 在平台允许时仅隐藏顶部状态栏。按目标 SDK 核验 edge-to-edge 限制和系统临时唤回行为。系统拒绝隐藏时维持安全区并说明不可用。 |
| iOS / iPadOS | 核验宿主视图控制器对状态栏可见性的支持。隐藏后继续避让刘海、灵动岛与底部手势区。 |
| 桌面 | 开关禁用并说明仅适用于移动端。窗口标题栏与系统任务栏维持原状。 |

主动改变该偏好、旋转设备或改字号会真实改变排版空间，按新安全区重新计算并恢复阅读锚点。普通菜单显隐不调用系统栏 API。交互稿只模拟设备框内的系统栏，不能验证平台实际授权或恢复行为。

## 翻页动画

Flutter 现有[分页布局](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3361-L3509)每次构建一个当前跨页（spread，单栏一页、双栏两页），没有 `PageView` 或 `PageController`。默认的覆盖翻页由 `_CoverPageTurn` 实现（`reader_page.dart:4099–4697`）：当前页整页跟手平移（木板感），下层目标页静止；接缝阴影约 28 px 从当前页边缘向下层渐隐，分界线与圆形手柄贴当前页边缘同步移动。滑淡仍由 [AnimatedSwitcher](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3572-L3578) 在切换时短暂保留旧内容，整页淡变并沿翻页方向平移 4.5%，时长 210 ms（`easeOutCubic` 入 / `easeInCubic` 出，4.5% 滑入 `easeOutCubic`）。见下表。

「界面 → 翻页动画」和预览区的选择同步。**默认值为覆盖（`cover`）**（用户已确认，2027-01-02，与 [visual-spec.md](../visual-spec.md) §8、§12.1、U-43 对齐）；三选项为滑淡 / 覆盖（cover）/ 无动画。选中时保留当前文字和页码，下一次翻页才应用。客户端仅在实际使用文字分页时播放，滚动或图片阅读保留各自的手势。

| 选项 | 存储值 | 翻页表现 |
| --- | --- | --- |
| 滑淡 | `slideFade` | 沿用 210 ms 的整页淡变和 4.5% 短距离滑入；`switchInCurve: easeOutCubic` 入、`switchOutCurve: easeInCubic` 出，4.5% 滑入 `easeOutCubic`（`reader_page.dart:3572–3578、3597–3610`）。 |
| 覆盖（默认） | `cover` | 当前页整页跟手平移（木板感，以按下处为原点做相对位移，不跳变），下层目标页静止；接缝阴影约 28 px 从当前页边缘向下层渐隐，分界线与圆形手柄贴当前页边缘同步移动；停手即停。松手进度 ≥ 35% 或同向速度 ≥ 400 px/s 完成，否则回弹，收尾均为 240 ms `easeOutCubic`；点击两侧或方向键自动播放仍为 280 ms，且改用同一叠层视觉（`_CoverPageTurn`，`reader_page.dart:4099–4697`）。菜单与进度不跟着滑动。 |
| 无动画 | `none` | 直接替换内容和页码，不创建过渡层。 |

覆盖（`cover`）下，正文横向拖动实时跟手：以按下处为原点做相对位移，停手即停；松手进度 ≥ 35% 或同向速度 ≥ 400 px/s 完成，否则回弹（均 240 ms `easeOutCubic`）。拖动与收尾不重新分页。滑淡与无动画沿用[松手判定与点击分区](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3473-L3488)：单指横滑松手时 `abs(primaryVelocity) ≥ 180` 逻辑像素/秒才提交一次，左滑前进、右滑后退。正文左、右各 27% 分别翻到上一页、下一页（`cover` 下点击同样翻页，自动播放 280 ms）。交互稿用指针按下位置与时间近似速度（取松手前约 100 ms 的同向位移），另支持左右方向键和可见按钮。纵向滚动、选字、双指缩放不触发翻页。

开启「减少动效」或系统要求减少动效时，菜单和翻页立即切换，进行中的覆盖直接显示目标页，保留原选项。换章或重排直切，不播放跟手或收尾动画。Web 监听 `prefers-reduced-motion`，Flutter 使用 `MediaQuery.disableAnimationsOf(context)`。快速连翻先结束上一段过渡，始终最多保留一层旧纸，旧纸不接受触摸和读屏焦点。

## 自适应、主题与无障碍

按[视觉规范 §17](../visual-spec.md#L629-L712)检查实际可用宽高。手机小于 600 px 时底栏贴底，窄于 360 px 时缩减页边距、保留数字。平板 600–1199 px 和桌面 1200 px 起居中限宽，正文最多 690 px，底栏最多 620 px。超宽屏留白，紧凑横屏（宽至少 600 px、高至多 560 px）优先将进度与操作放在同一行。安全区只扣除一次。左右手切换镜像工具位置，翻页方向不变。

纸白与夜读沿用现有纸色和文字色。覆盖层与正文同色，字色不透叠。按钮热区至少 44 × 44 px，支持 Tab、空格与 Enter，焦点环可见。选项用 `aria-pressed` 表示选中，开关用 `aria-checked`，翻页后播报章节和页码。大字或紧凑高度时，选项可换行，设置面板可滚动。

## 实现落点与复验

| 位置 | 确认设计后要做的工作 |
| --- | --- |
| [reader_page.dart:1952–2038](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1952-L2038) | 在 `_buildReaderColumn` 里为文字阅读保留同一个全屏正文层，增加固定小进度和显隐浮层。共用的图片阅读分支维持原行为。验证章首、章中、章末反复开关菜单均不改变页码、分页次数和滚动位置。 |
| [reader_page.dart:1137–1159](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1137-L1159) | 复用 `_turnPage` 的方向、单双栏步进、跨章和进度保存逻辑。`cover` 用 `ClipRect` 裁切两层 `Stack`：当前页整页跟手平移、下层目标页静止，松手阈值（35% / 400 px/s）与 240 ms 收尾内聚在 `_CoverPageTurn`。换章需等新内容就绪，失败仍可返回或重试。 |
| [reader_settings.dart:145–153、203、276–277、344、364、425–429](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L145-L153) 和 [读写与相等性](../../../../apps/reader/lib/features/reader/data/reader_settings.dart#L350-L473) | 已落地 `ReaderSettings.pageTurnAnimation`，枚举值为 `slideFade`、`cover`、`none`，**默认 `cover`**；同步增加 `hideStatusBar`（默认 `false`）。构造默认值、`copyWith`、`toJson`、`fromJson`、`==` 和 `hashCode` 已补齐，旧配置缺字段或非法值分别回退 `cover`、`false`。 |
| [reader_style_panel.dart:264–283、287–318](../../../../apps/reader/lib/features/reader/presentation/reader_style_panel.dart#L264-L283) 与 [设置应用逻辑](../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L859-L880) | 已落地：在「翻页方式」下复用分段选择器，加入翻页动画（`reader_style_panel.dart:275–283`）与状态栏开关（`:287–318`）。只改动画偏好时不改变分页签名，也不触发滚动位置恢复；设置往返保存与旧配置兼容由 `reader_settings_test.dart` 覆盖，分段选择与写回由 `reader_style_panel_test.dart` 覆盖。原定向测试 `reader_page_turn_animation_test.dart`（13 条）已按用户要求从仓库删除，不再作为门禁；覆盖跟手拖动以手感验收与 `flutter analyze` 为准。 |
| [Web 文字阅读区](../prototype/discovery.html#L258-L262) | 复用现有正文、顶底栏和进度节点。复验鼠标、触摸、键盘、亮暗主题、窄屏与横屏。交互稿以共享试读片段演示翻页，长页仍可滚动，未运行真实分页引擎。 |

## 待确认项

1. 滚动模式的小进度是否采用「章节名 + 全书百分比」，分页模式双栏是否显示可见页码范围。
2. 覆盖跟手拖动的手感参数是否合适：整页跟手平移与木板感、接缝阴影约 28 px、圆形手柄尺寸、以按下处为起算点的相对位移、35% 进度 / 400 px/s 速度阈值、240 ms 收尾、点击自动播放 280 ms（默认 cover 已确认，这些参数仍待确认）。
3. 隐藏状态栏偏好是否跨书保存，Android 各目标版本与 iOS 真机能否只隐藏顶部并可靠恢复。状态栏实机行为与读屏体验仍待验证。
