# 墨读 · 侧边栏交互稿 — PNG 预览说明

本目录是 `docs/design/modu-ui-handoff/sidebar-navigation/index.html` 的本机 Playwright 渲染预览，供审阅视觉与交互状态使用。本目录内只新增文件，未修改 `index.html` / `README.md` 等既有文件。

## 渲染环境

- 页面：`file://` 直接打开 `../index.html`（未起 HTTP 服务）
- 视口：**1440 × 900**，`deviceScaleFactor=1`，`locale=zh-CN`；每张截图一个全新 BrowserContext（状态隔离）
- 浏览器：Playwright Chromium **160.0.8195.19**（缓存 `chromium_headless_shell-1259`）
- Node：v24.22.3（`/opt/node/bin/node`）；Playwright 来自 `/usr/local/lib/node_modules/@playwright/mcp/node_modules`
- 加载后等待 `document.fonts.ready` + 400ms 初始稳定，再执行按钮点击，最后等待 700ms（覆盖 260ms 过渡）后截图
- 全部截图通过 `page.screenshot()` 截取视口（页面 body 锁定 `100vh`、内容在 `main` 内部滚动，fullPage 无额外内容）
- 渲染时页面 console / pageerror / requestfailed 错误数：**0**

## 截图清单（全部 1440×900）

| 文件 | 页面状态 / 触发方式 | 文件大小 |
| --- | --- | --- |
| `01-default-light-left-expanded.png` | 默认加载：亮色、左手、桌面断点(`min-width:1200px`)自动展开侧栏 232px、书架「全部」 | 132715 B（129.6 KB） |
| `02-dark-right-hand.png` | 点击顶栏主题按钮 +「右手」：暗色、侧栏靠右展开 232px、页面与分组不变 | 130300 B（127.2 KB） |
| `03-demo04-dual-linkage-flyout.png` | 点击演示 04「双层联动」：一级「书架」高亮 + 悬浮子菜单（在读 ✓）+ 正文筛选在读 3 本；同图可见 01 凹槽指示条与 03 悬浮子菜单 | 107080 B（104.6 KB） |
| `04-demo02-collapsed-rail.png` | 点击演示 02「页面退让」：侧栏收起 80px 图标栏，正文左边界 232→80px | 119649 B（116.8 KB） |
| `05-demo05-hand-switch-right.png` | 亮色下点击演示 05「按钮换位」：切到右手模式，侧栏与收展按钮到右侧 | 131606 B（128.5 KB） |
| `06-demo06-selection-continuity.png` | 先切「发现 · 新书」，再点演示 06「选中态延续」收起侧栏：提示条保留「发现 · 新书」，选中态与滚动位置保留 | 83782 B（81.8 KB） |
| `07-profile-navigation-settings.png` | 点击「导航设置」进入「我的 · 导航设置」：左右手切换设置项 + 滑动手势说明 | 75620 B（73.8 KB） |
| `08-profile-appearance-settings.png` | 「我的」→ 分组「外观」：亮色/暗色主题切换设置项 | 67881 B（66.3 KB） |

交互入口（已在代码中核对）：顶栏 `header [data-demo="1..6"]` 对应六种交互；`header [data-hand]` 切左右手；`[data-theme-toggle]` 切亮/暗；侧栏底部 `#fold` 收展；`#preferences` 进入「我的」。演示按钮通过页面自身的点击事件处理（`demo(n)`），未绕过 UI 逻辑。

## 状态核对（渲染时 DOM 实测，详见 `render-report.json`）

| 图 | theme | side | shell.open | h1 / 分组 | 侧栏宽 | main.x | flyout |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 01 | light | left | true | 书架 / 全部 | 232 | 232 | 隐藏 |
| 02 | dark | right | true | 书架 / 全部 | 232 | 0 | 隐藏 |
| 03 | light | left | true | 书架 / 在读 | 232 | 232 | 可见（读书→在读 ✓） |
| 04 | light | left | false | 书架 / 全部 | 80 | 80 | 隐藏 |
| 05 | light | right | true | 书架 / 全部 | 232 | 0 | 隐藏 |
| 06 | light | left | false | 发现 / 新书 | 80 | 80 | 隐藏 |
| 07 | light | left | true | 我的 / 导航设置 | 232 | 232 | 隐藏 |
| 08 | light | left | true | 我的 / 外观 | 232 | 232 | 隐藏 |

## 字体回退（重要）

**本机缺少设计中文字体，截图存在字体回退**：

- CSS `--serif` 声明序列：`"Noto Serif SC","Source Han Serif SC","Songti SC","STSong","SimSun",serif` —— 经 `fc-list` 核对，本机**均未安装**（系统只有 Noto Sans CJK/思源黑体系、WenQuanYi 等）。
- 通过 CDP `CSS.getPlatformFontsForNode` 实测实际渲染字体：
  - `h1`（书架）、`.hero h2`（雾港来信）、`.heading p`、`.brand strong`（墨读）、`.book h3`、`.nav-item .label` → **WenQuanYi Zen Hei**（文泉驿正黑，无衬线）
  - `.top b` 的拉丁字符 → **Liberation Serif**（3 glyphs），CJK 部分 → **WenQuanYi Zen Hei**（8 glyphs）
- 影响：设计稿的衬线中文标题（`h1`、`h2`、品牌字、封面竖排书名）在本预览中回退成了**黑体**，笔画对比与字宽、断行观感会和装有 Noto Serif SC / 思源宋体的机器上略不同；正文 `--sans`（PingFang SC / Microsoft YaHei）同样回退为 WenQuanYi Zen Hei，字形无差异感知但字面略不同。
- 复核建议：在已安装 `Noto Serif CJK SC` / `Source Han Serif SC` 的环境重跑 `render-previews.js`，再核对衬线版观感。

## 像素校验（PIL）

对 8 张 PNG 做非空/非白屏检查：

- 全部尺寸 **1440×900**，文件 66.3–129.6 KB
- 非白屏判定：240×150 采样下唯一色数 1088–3217，RGB 标准差最小值 21.2（裁切留白较多的设置页也 > 5），纯白像素占比 0–13.4%（背景为 `#f8f7f3` 纸色，不是纯白），暗色图 `02` 平均 RGB 约 (47.3, 60.6, 53.1)、暗色采样占比 74.6%，与亮色图 (213–244) 形成明确对比
- 结论：**8/8 通过（ALL_OK）**，视觉抽查与状态数据一致

## 复现

```bash
cd docs/design/modu-ui-handoff/sidebar-navigation/previews
NODE_PATH=/usr/local/lib/node_modules/@playwright/mcp/node_modules \
  /opt/node/bin/node render-previews.js
```

脚本会重新生成上述 8 张 PNG 和 `render-report.json`（含字体报告与每张图的状态/错误）。本目录中的 `render-previews.js` 为归档副本，路径基于 `__dirname` 推导，不依赖绝对 worktree 路径。

## 局限与未覆盖项

- 仅覆盖 **1440×900** 桌面断点（`min-width:1200px`，侧栏默认展开）。未覆盖 ≤599px 手机覆盖式侧栏 + `#veil` 遮罩、≤1100px 工具条换行，以及 `max-height:620px` 紧凑模式。
- 悬浮子菜单（03）由演示按钮 04 的点击逻辑调用 `showFly` 触发，**未模拟真实鼠标 `pointerenter` 悬停**及其 140/220ms 延时；悬停切换与 `pointerleave` 延时未单独截图。
- 手写滑动（`pointerdown/pointerup` 拖拽展开）与键盘方向键/Esc 交互未截图验证。
- 04 与 06 都处于收起态，区别在 06 先切换了「发现 · 新书」并保留页面/分组选中态（见状态表与提示条文案）。
- 重复渲染可能因抗锯齿有极小字节差异（如 04 首次 119651 B，复跑 119649 B），状态与视觉一致。
