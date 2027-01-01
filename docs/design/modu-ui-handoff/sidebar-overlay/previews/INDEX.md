# 侧边栏预览截图索引

使用本机 Playwright 和 Chromium 160.0.8195.19 打开[离线交互稿](../index.html)。视口 1440×1000，像素比 2，整页截图。预览栏按钮切换设备、手别与主题；展开态点击顶栏菜单按钮（`#menu`）触发，拖动态从书架封面（屏幕内 150,430）按住指针向右移动 130px，展开 45%（抽屉宽度 `min(78vw, 288px)`，手机/平板展开宽 288px）。

| 文件 | PNG 像素尺寸 | 字节数 | 状态说明 |
| --- | --- | --- | --- |
| [01-phone-light-collapsed.png](01-phone-light-collapsed.png) | 2880×2000 | 385292 | 亮色 · 手机左手收起，中央右滑打开，正文 390px |
| [02-phone-light-expanded.png](02-phone-light-expanded.png) | 2880×2000 | 330281 | 亮色 · 手机左手展开，左下「收起」，焦点在书架 |
| [03-phone-dark-expanded.png](03-phone-dark-expanded.png) | 2880×2000 | 337820 | 暗色 · 手机左手展开，左下「收起」 |
| [04-phone-light-right-collapsed.png](04-phone-light-right-collapsed.png) | 2880×2000 | 385573 | 亮色 · 手机右手收起，菜单和把手在右侧 |
| [05-phone-light-right-expanded.png](05-phone-light-right-expanded.png) | 2880×2000 | 345487 | 亮色 · 手机右手展开，右下「收起」，向右滑关闭 |
| [06-phone-light-dragging.png](06-phone-light-dragging.png) | 2880×2000 | 347212 | 亮色 · 手机中央向右拖动 130px，展开 45% |
| [07-tablet-light-collapsed.png](07-tablet-light-collapsed.png) | 2880×2000 | 396436 | 亮色 · 平板收起，正文 820px |
| [08-tablet-dark-expanded.png](08-tablet-dark-expanded.png) | 2880×2000 | 370393 | 暗色 · 平板展开，左下「收起」 |
| [09-desktop-light-sidebar.png](09-desktop-light-sidebar.png) | 2880×2326 | 314594 | 亮色 · 桌面侧栏常驻 232px，正文 978px |
| [10-desktop-dark-sidebar.png](10-desktop-dark-sidebar.png) | 2880×2326 | 313501 | 暗色 · 桌面侧栏常驻 232px |

[预览清单](previews-manifest.json)记录屏幕、抽屉和固定收起按钮的位置，另有手别、主题、遮罩透明度、平台字体与页面错误记录。

## 字体回退

通过 CDP 的 CSS.getPlatformFontsForNode 检查标题、品牌、书名、竖排封面及题字。此环境的中文回退到文泉驿正黑（WenQuanYi Zen Hei），截图中的衬线标题和封面字形与安装设计字体的设备有差异。

## 校验

10 张图的状态与展开进度均已核对。手机拖动图为 45%，展开图为 100%，桌面常驻 232px；手机与平板抽屉展开宽 288px（`min(78vw, 288px)`），已按新宽度重渲染。渲染期间无控制台错误或页面异常。

PNG 另经 Pillow 核对：尺寸、字节数与上表一致，缩略到 160×160 采样颜色数 1690–2467 种、最大单色占比 0.315–0.529，无白屏或空图。交互稿在 390×844 下的键盘、指针与遮罩行为已另行实测。

真实触摸另用 Playwright `hasTouch:true` 上下文加 CDP `Input.dispatchTouchEvent`（touchStart / 多步 touchMove / touchEnd）复测 15 项，全部通过：手机左手中间横滑展开、抽屉内反向滑动收起、右手镜像、平板 820×1100 展开与收起、阅读页横滑只翻页不呼出、纵向滚动、鼠标拖动，以及无控制台错误。所有用例的 `pointercancel` 计数为 0；作为对照，临时把 `.page` 的 `touch-action` 改回 `auto` 会复现 1 次 `pointercancel` 且抽屉不展开。逐项记录见 [previews-manifest.json](previews-manifest.json) 的 `touchTests`。
