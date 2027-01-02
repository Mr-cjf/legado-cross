# 墨读 · 昼夜主题切换

直接在浏览器打开[单文件交互稿](<./index.html>)。从日间开始，依次试用侧栏、我的、阅读页顶栏。三个入口共用一张演示画布，方便比较圆心位置。下方三帧和两套按钮样本保持固定，便于反复对照。样式、脚本、图标和山景均内嵌，无网络请求，不写入原型的本地偏好。

规范入口：[UI 规范](../visual-spec.md)（唯一入口；同步规则见 §14）。

预览截图与生成环境：[previews/README.md](./previews/README.md)（9 张 PNG，本机 Playwright/Chromium 渲染）。

## 设计依据

圆内直接显示新主题，圆外保留旧书页。两个方向都由小到大展开，书名、正文、滚动位置和焦点留在原处。圆周线、圆心点与虚线仅用于分解图。沿用墨读的衬线标题、无衬线控件、纸色底和青绿图标。浅色与深色变量逐项取自原型 [tokens-base.css:1–17](<../prototype/css/tokens-base.css#L1-L17>)（`:root` 第 1–10 行、`[data-theme="dark"]` 第 11–17 行）。日间阅读样本使用 `--read-paper` 与 `--read-ink`，暗色根变量未重设这两项，所以夜间样本使用 `--surface` 与 `--text`。夜间取值对应 Flutter 深色调色板的 `surface` 与 `text`（[reader_theme.dart:209/213](<../../../../apps/reader/lib/features/reader/presentation/reader_theme.dart#L209-L213>)）；Web 原型走 `data-paper="night"`（[reader.css:4](<../prototype/css/reader.css#L4>)），Web 侧无需新增 `[data-theme="dark"] .reader` 规则。山景只用同组颜色叠加透明度。

| 入口 | 触控范围与图标 | 日间可访问名称 | 夜间可访问名称 |
| --- | --- | --- | --- |
| Web 侧栏底部 | 44 × 44 px 圆形，21 px 月亮 / 太阳 | 切换夜间模式 | 切换日间模式 |
| Web 我的 · 夜间模式 | 整行高至少 82 px，宽度 ≤ 599 px 时为 80 px。21 px 月亮固定，尾部显示未开启 / 已开启 | 切换夜间模式 | 切换日间模式 |
| Flutter 阅读页顶栏 | 最小 44 × 44 逻辑像素，圆角 8，20 的 `dark_mode_outlined` / `light_mode_outlined` | 切换阅读夜间主题 | 切换阅读日间主题 |

Web 入口保留 `data-action="theme"`。侧栏和设置行分别对应 [discovery.html:73](<../prototype/discovery.html#L73>) 与 [discovery.html:205](<../prototype/discovery.html#L205>)。热区、图标与焦点见 [tokens-base.css:25–36](<../prototype/css/tokens-base.css#L25-L36>)、[assistant-connect.css:25–31](<../prototype/css/assistant-connect.css#L25-L31>) 和 [responsive.css:185–187](<../prototype/css/responsive.css#L185-L187>)。原型在手机上改用 72px 图标侧栏，设计稿为便于比较保留缩短的侧栏样本。

原型的 Web 焦点环用 `--accent`，宽 2 px、外移 4 px。Flutter 用 2 逻辑像素的焦点边框。设计稿以 `--green-soft` 标出可点图标，按下时使用 `--accent-soft`，不移动热区。Flutter 图标在 HTML 中用内嵌线图模拟，实际应用沿用 Material 图标与原生按压反馈。

## 动画与 Atlas 的六项对齐

1. `::view-transition-group(root)` 设置 `animation:none`，旧、新快照同时禁用默认动画和混合，旧层不移动、不淡出。仅对上层 `::view-transition-new(root)` 的 `clip-path` 做圆形裁剪。
2. 最远角距离向上取整后补 4 px。此余量覆盖子像素边沿，横竖屏均取当前视口尺寸。
3. 按钮经 `getBoundingClientRect()` 取视口内中心。两个图标按钮的中心与图标中心重合。「我的」将整行作为按钮，圆心在行中心，键盘与鼠标结果一致。
4. `::view-transition { pointer-events:none }` 使过渡层不拦截后续点击。
5. CSS 的 `prefers-reduced-motion` 同时覆盖普通元素与过渡伪元素。JS 用 `matchMedia` 在启动前和偏好变更时检查，开启减少动态效果会立即结束过渡。
6. 连点先调用 `skipTransition()`，再由最近一次请求接管。序号拦截过期回调，连续两次点击若回到初态则无须再播动画。旧过渡结束时只释放自身引用。

```js
const radius = Math.ceil(Math.hypot(Math.max(x, innerWidth - x), Math.max(y, innerHeight - y))) + 4;
```

时长 **550 ms**，缓动 `cubic-bezier(.38,0,.22,1)`。分解图以 320 × 160 的视口和圆心 (35, 135) 为例，终点半径为 320。令曲线横坐标 `x(t) = 0.5`，解得 `t ≈ 0.68851269`，纵坐标 `3t² − 2t³ ≈ 0.76937067`。百分比表示半径进度，画面覆盖面积与其不同。

| 时点 | 半径 | 画面 |
| --- | --- | --- |
| 0 ms | 0 | 原书页完整可见 |
| 275 ms | 246.20，约 76.94% | 右侧仍可看到旧主题 |
| 550 ms | 320，100% | 圆边越过右上角，释放旧快照 |

## 接入位置与平台差异

**Web 原型（已落地）。** [11-app.js:44–63](<../prototype/js/11-app.js#L44-L63>) 已按 `button.dataset.action` 分发，[11-app.js:63](<../prototype/js/11-app.js#L63>) 将实际按钮传给 `toggleTheme(button)`。[09-theme-connect.js:3–8](<../prototype/js/09-theme-connect.js#L3-L8>) 的 `applyTheme()` 继续同步根主题、浏览器主题色、图标、`aria-label`、标题与状态文字；[09-theme-connect.js:9–48](<../prototype/js/09-theme-connect.js#L9-L48>) 为揭示实现（[`toggleTheme()`:21–48](<../prototype/js/09-theme-connect.js#L21-L48>)），用 `document.startViewTransition` 包住单次状态变更，快照就绪后仅裁剪 `::view-transition-new(root)`，`save()` 只对生效的请求执行一次，并含减少动效、伪元素动画不支持与连点重入的降级。伪元素规则见 [tokens-base.css:184–188](<../prototype/css/tokens-base.css#L184-L188>)，减少动效兜底见 [responsive.css:355–357](<../prototype/css/responsive.css#L355-L357>)。

**Flutter 阅读页（已落地）。** [reader_page.dart:893–906](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L893-L906>) 的 `_toggleNight()` 以顶栏夜间按钮中心为圆心触发圆形揭示，仍只影响阅读页 `_brightnessOverride`。状态字段见 [reader_page.dart:106–118](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L106-L118>)、控制器见 [:119–123](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L119-L123>)、几何与抓图见 [:908–941](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L908-L941>)、播放与释放见 [:943–1017](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L943-L1017>)、`ClipPath` 见 [:1059–1066](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1059-L1066>)、`_ThemeRevealClipper` 见 [:4032](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L4032>)。[顶栏按钮:2216–2225](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L2216-L2225>) 固定提示「切换阅读夜间主题」；暗色时同步改成「切换阅读日间主题」仍属待确认项 U-02。按钮组件见 [reader_page.dart:3991](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L3991>) 的 `_ChromeButton`，调色板沿用 [reader_theme.dart:541/545](<../../../../apps/reader/lib/features/reader/presentation/reader_theme.dart#L541-L545>)。

Flutter 组件没有 DOM View Transitions，阅读页按本稿实现：`RenderBox` 将按钮中心换算到阅读区局部坐标（[reader_page.dart:908–916](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L908-L916>)），`RenderRepaintBoundary` 抓旧画面（[:918–941](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L918-L941>)），`Stack` 底层显示旧图、上层用 `ClipPath` 与 `CustomClipper<Path>` 裁剪新阅读页（[:1059–1066](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L1059-L1066>)、[:4032](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L4032>)），`AnimationController` 驱动半径（[:119–123](<../../../../apps/reader/lib/features/reader/presentation/reader_page.dart#L119-L123>)），旧图以 `IgnorePointer` 与 `ExcludeSemantics` 排除触摸和语义；结束、取消、旋转或退出时释放图像与控制器。抓图失败或 `MediaQuery.disableAnimationsOf(context)` 为真时直接切换。[ReaderMotion:562–572](<../../../../apps/reader/lib/features/reader/presentation/reader_theme.dart#L562-L572>) 已新增专用常量 [themeReveal / themeRevealCurve:571–572](<../../../../apps/reader/lib/features/reader/presentation/reader_theme.dart#L571-L572>)（550 ms、`Cubic(0.38, 0, 0.22, 1)`），原有 180、320、520 ms 保持不变。回归测试见 [circular_theme_reveal_test.dart](<../../../../apps/reader/test/features/reader/circular_theme_reveal_test.dart>)（常量三档保持与「夜间主题按钮：以按钮中心圆形揭示新主题，结束后释放旧画面」）。

## 无障碍与降级

- Tab 依次定位三个原生按钮，Enter 或空格执行。复用同一按钮节点保持焦点，装饰图标对读屏隐藏，状态区播报当前主题。设置行由 `aria-describedby` 补充开关状态。
- 开启减少动态效果、缺少 `document.startViewTransition` 或快照失败时立即更新，仍同步图标、文字与语义。视图过渡可用但伪元素动画不支持时也走即时切换。Atlas 在缺少 API 时使用 360 ms 的 `fadeTheme` 颜色过渡。墨读选择即时切换，避免正文和纸色在过渡中出现低对比。
- 验收时可从按钮边缘及键盘分别触发，检查圆心相同。快速点击两次应回到起始主题，三次到另一主题。滚动后再切换，四角均应完整覆盖。

## 待用户确认（实现已落地，以下为待确认项）

以下四项对应 [UI 规范](../visual-spec.md) §15 的 U-01～U-04。

- **U-01**：「我的」沿用整行中心，是否更希望从左侧月亮图标展开？
- **U-02**：Flutter 是否采用随目标主题变化的语义提示，并维持仅影响当前阅读页的范围？
- **U-03**：是否保留演示稿的青绿按钮底色与暖色按下反馈，或沿用各端原有的透明常态与原生反馈？
- **U-04**：暗色时设置行的可访问名称「切换日间模式」与固定可见文本「夜间模式」不同。建议保持可见标签「夜间模式」，并增加 `role="switch"` 与 `aria-pressed` 暴露开关状态；是否调整待确认。
