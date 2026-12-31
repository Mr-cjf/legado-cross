# 墨读 · 昼夜主题圆形揭示 — PNG 预览说明

本目录是 [index.html](../index.html) 的本机 Playwright 渲染预览，供审阅点亮、暗色两种主题的视口、整页与固定样本区。本目录只有 PNG 与本说明文件，未修改 `index.html` / 上级 `README.md`。

## 渲染环境

- 页面：`file://` 直接打开 `../index.html`（未起 HTTP 服务，无外部请求）
- 浏览器：Playwright Chromium headless（与另两份设计稿的 `previews/` 同一台机器、同一 Chromium headless shell 环境；渲染器与版本明细见 [sidebar-navigation/previews/NOTES.md](../../sidebar-navigation/previews/NOTES.md) 的「渲染环境」段）
- 视口：**1440 × 900**（`deviceScaleFactor=1`、`locale=zh-CN`）；`*-fullpage.png` 为整页截图，内容高度 1465
- 固定样本区：`*-reveal-sequence.png` 与 `*-button-specs.png` 是页面固定画布区域的截图（宽 1120），不与视口同尺寸
- 本目录未随附生成脚本；复现方式参考 [sidebar-navigation/previews/render-previews.js](../../sidebar-navigation/previews/render-previews.js) 或 [search-suggest/previews/render-previews.cjs](../../search-suggest/previews/render-previews.cjs)（按 `__dirname` 解析 `../index.html`）

## 截图清单（共 9 张）

| 文件 | 像素 | 文件大小 | 画面 |
| --- | --- | --- | --- |
| `01-light-viewport-1440x900.png` | 1440×900 | 145850 B | 亮色首屏视口：侧栏、我的、阅读页三个主题入口同屏 |
| `02-light-fullpage.png` | 1440×1465 | 237114 B | 亮色整页长图，含下方三帧分解图与两套按钮样本 |
| `03-light-reveal-sequence.png` | 1120×309 | 64183 B | 亮色圆形揭示分解三帧（0 / 275 / 550 ms，320×160 视口、圆心 (35, 135)） |
| `04-light-button-specs.png` | 1120×443 | 76316 B | 亮色按钮样本：Web 侧栏、Web 设置行、Flutter 顶栏的常态与按下 |
| `05-reveal-mid-transition.png` | 1440×900 | 151108 B | 亮色揭示进行中的中间态（圆内外新旧主题并存） |
| `06-dark-viewport-1440x900.png` | 1440×900 | 146258 B | 暗色首屏视口 |
| `07-dark-fullpage.png` | 1440×1465 | 237828 B | 暗色整页长图 |
| `08-dark-reveal-sequence.png` | 1120×309 | 64474 B | 暗色圆形揭示分解三帧 |
| `09-dark-button-specs.png` | 1120×443 | 76562 B | 暗色按钮样本 |

## 字体回退（重要）

- 本机缺少设计稿声明的中文字体：`--serif` 声明的 `Noto Serif SC` / `Source Han Serif SC` / `Songti SC` / `STSong` / `SimSun` 与 `--sans` 声明的 `PingFang SC` / `Microsoft YaHei UI` / `Microsoft YaHei` / `Noto Sans SC` 均未安装；同机的实际匹配与 CDP 实测记录见 [sidebar-navigation/previews/NOTES.md](../../sidebar-navigation/previews/NOTES.md) 的「字体回退」段。
- 后果：设计稿的衬线中文标题（品牌字「墨读」、区块标题、书名）在截图中回退为无衬线的文泉驿正黑，笔画对比、字宽与断行观感会和装有 Noto Serif SC / 思源宋体的机器略有不同；字号、字距、行高与色值不受影响。
- 复核建议：在已安装 `Noto Serif CJK SC` / `Source Han Serif SC` 的环境重跑渲染，再核对衬线版观感。

## 局限与未覆盖项

- 仅覆盖 1440 宽的桌面视口与页面内固定样本区，未包含 ≤599px 手机断点、紧凑横屏的独立截图。
- 未单独截取减少动效、缺少 `document.startViewTransition`、快照失败或伪元素动画不支持时的降级即时切换态（规则见 [上级 README](../README.md)「无障碍与降级」段与 [UI 规范](../../visual-spec.md) §12.3）。
- 键盘（Tab / Enter）触发的圆心一致性与连点接管（skipTransition）未截图验证。
- 重复渲染可能因抗锯齿产生极小字节差异，画面内容一致。

## 相关文档

- 交互稿与参数表：[circular-theme-reveal/README.md](../README.md)
- 待确认项 U-01～U-04：[UI 规范 §15](../../visual-spec.md#15-待用户确认项汇总)
