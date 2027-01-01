# 侧边栏预览截图索引

用 Playwright 和 Chromium 160.0.8195.19 离线打开[交互稿](../index.html)，在 1440×1000 视口按像素比 2 截取整页。手机和平板的抽屉宽度为 `min(64vw, 240px)`。图中手机宽 390px，平板宽 820px，抽屉均为 240px。桌面保留 232px 常驻侧栏。

| 文件 | PNG 像素尺寸 | 字节数 | 状态说明 |
| --- | --- | --- | --- |
| [01-phone-light-collapsed.png](01-phone-light-collapsed.png) | 2880×2000 | 375033 | 亮色 · 手机左手收起，正文 390px，向右滑展开 |
| [02-phone-light-expanded.png](02-phone-light-expanded.png) | 2880×2000 | 334054 | 亮色 · 手机左手展开，左下「收起」，焦点在书架 |
| [03-phone-dark-expanded.png](03-phone-dark-expanded.png) | 2880×2000 | 338505 | 暗色 · 手机左手展开，左下「收起」 |
| [04-phone-light-right-collapsed.png](04-phone-light-right-collapsed.png) | 2880×2000 | 375291 | 亮色 · 手机右手收起，顶栏菜单在右侧，向左滑展开 |
| [05-phone-light-right-expanded.png](05-phone-light-right-expanded.png) | 2880×2000 | 350832 | 亮色 · 手机右手展开，右下「收起」，向右滑关闭 |
| [06-phone-light-dragging.png](06-phone-light-dragging.png) | 2880×2000 | 342564 | 亮色 · 手机向右拖动 120px，展开 50% |
| [07-tablet-light-collapsed.png](07-tablet-light-collapsed.png) | 2880×2000 | 388354 | 亮色 · 平板收起，正文 820px |
| [08-tablet-dark-expanded.png](08-tablet-dark-expanded.png) | 2880×2000 | 364387 | 暗色 · 平板展开，左下「收起」 |
| [09-desktop-light-sidebar.png](09-desktop-light-sidebar.png) | 2880×2326 | 311582 | 亮色 · 桌面侧栏常驻 232px，正文 978px |
| [10-desktop-dark-sidebar.png](10-desktop-dark-sidebar.png) | 2880×2326 | 310472 | 暗色 · 桌面侧栏常驻 232px |

收起时边缘留空。非阅读页可在内容区任意位置横滑，左手向右、右手向左。展开图通过点击顶栏菜单 ≡ 生成。拖动图从书架内坐标 (150, 430) 向右拖动 120px，保持按下，进度为 50%。

## 校验

10 张图均已核对形态、手别、主题、宽度、展开进度与遮罩透明度。渲染期间无外部请求或页面错误。中文字体在本机回退到文泉驿正黑，标题与封面字形可能与安装设计字体的设备有差异。详见[预览清单](previews-manifest.json)。

在离线 Chromium 中用 Playwright 和 CDP 模拟触摸，另测键盘与窄屏尺寸。共通过 24/24 项，逐项结果见[预览清单](previews-manifest.json)的 `touchTests`。该记录仅覆盖本交互稿，真机待验证。
