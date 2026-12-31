# 搜书 · 框下联想 — 渲染预览

本目录是 [index.html](../index.html) 在 headless Chromium 下的渲染截图，供审阅使用。生成过程**未修改** `index.html` 与上级 `README.md`。

## 环境与字体回退（重要）

- 渲染器：Playwright `chromium` + Chromium headless shell `160.0.8195.19`（可执行文件 `/root/.cache/ms-playwright/chromium_headless_shell-1259/chrome-headless-shell-linux-arm64/chrome-headless-shell`）。
- 桌面截图：视口 1440×900，DPR 1 → 输出 1440×900（`11-*` 为整页，1440×994）。
- 手机截图：视口 430×932，DPR 2，`isMobile/hasTouch` → 输出 860×1864；宽度 ≤ 800 px 时 `#platforms` 平台切换按钮出现。
- **字体回退**：本机缺少设计稿声明的中文字体。
  - `--serif` 声明的 `Noto Serif SC` / `Source Han Serif SC` / `Songti SC` / `STSong` / `SimSun` 均未安装；`--sans` 声明的 `PingFang SC` / `Microsoft YaHei UI` / `Microsoft YaHei` / `Noto Sans SC` 同样未安装。本机实际有 `Noto Sans CJK SC` 与 `Noto Serif CJK SC`，但族名与声明不一致，不会命中。
  - `fc-match 'serif:lang=zh-cn'` 与 `fc-match 'sans-serif:lang=zh-cn'` 都返回 `WenQuanYi Zen Hei`（文泉驿正黑）。
  - CDP `CSS.getPlatformFontsForNode` 实测：`h1`、`h2`、`.brand`、`.seal`、`.choice .label`、`.choice small`、`.micro` 全部以 **WenQuanYi Zen Hei（无衬线黑体）** 渲染；`kbd` 的拉丁字符为 `Liberation Sans`。
  - 后果：标题「框下联想」「搜书」等本应衬线的文字在截图中没有衬线特征；字号、字距、行高、色彩不受影响。装有 `PingFang SC` / `Noto Serif SC` 的真实设备上视觉会更接近设计意图。
  - `16-*`、`17-*` 是**对照图**：额外注入 `:root{--serif:"Noto Serif CJK SC",...}` 后再截，仅用于展示衬线版效果，**不代表原稿渲染结果**（CDP 已验证注入后 `h1` 为 `Noto Serif CJK SC`）。

## 截图清单

| 文件 | 像素 | 状态与触发方式 |
| --- | --- | --- |
| `01-light-default-load.png` | 1440×900 | 亮色，页面默认加载态。脚本末尾 `preset(states.children[1])` 默认即「输入中」，因此与 `05-*` 字节完全相同 |
| `02-light-initial.png` | 1440×900 | 亮色 + 「初始」：点 `#states button[data-state="initial"]`，空框起始页，Web 保留「搜索发现」胶囊 |
| `03-light-focus-history.png` | 1440×900 | 亮色 + 初始态后点击空输入框（`field.onfocus` → `render()`），展开最近搜索「山海 / 雾港来信 / 许青川」 |
| `04-light-typing-live.png` | 1440×900 | 亮色 + 真实输入「山」后等 700 ms（`inputChanged` 的 200 ms 防抖 + 余量）：8 条建议（书名/作者），匹配片段暖色 `mark`，**无预选高亮**（`aria-selected` 全 false） |
| `05-light-typing-preset.png` | 1440×900 | 亮色 + 「输入中」预设：点 `#states button[data-state="typing"]`，首行高亮 + 绿色左侧竖线 |
| `06-light-loading.png` | 1440×900 | 亮色 + 「加载中」预设：`render(true)`，转圈与「正在查找建议」，会停留供审阅 |
| `07-light-empty.png` | 1440×900 | 亮色 + 「无匹配」预设：`render(false, true)`，输入「白鲸」，提示「没有匹配的建议，仍可直接搜书」 |
| `08-light-results.png` | 1440×900 | 亮色 + 「已提交」预设：`submit('潮汐档案', true)`，两端显示结果摘要 / 横向书名 / 作者 / 来源数 |
| `09-dark-typing.png` | 1440×900 | 暗色 + 「输入中」：点 `#themes button[data-theme-choice="dark"]` 再点状态按钮，两端下拉均展开 |
| `10-dark-typing-live.png` | 1440×900 | 暗色 + 真实输入「许」后等 700 ms，无预选 |
| `11-light-typing-fullpage.png` | 1440×994 | 亮色 + 「输入中」整页长图（含 `.rules` 三栏说明与页脚） |
| `12-mobile430-default-load.png` | 860×1864 | 手机 430×932 @2x 默认加载态：平台切换按钮显示，默认 Web 视图 |
| `13-mobile430-flutter-typing.png` | 860×1864 | 手机宽度 + 点 `#platforms button[data-view="flutter"]` + 「输入中」：Flutter 视图，下拉 4 行（`--cap:220px`）+ 底部「虚拟键盘上沿 · 示意」 |
| `14-mobile430-flutter-typing-live.png` | 860×1864 | 手机 Flutter 视图真实输入「山」后等 700 ms，无预选 |
| `15-mobile430-dark-web-typing.png` | 860×1864 | 手机宽度 + 暗色 + Web 视图 + 「输入中」（8 条建议、`#platforms` 可见、`data-view=web` 已校验） |
| `16-alt-serif-injected-light-typing.png` | 1440×900 | **对照图**（字体注入）：亮色 + 输入中，`--serif` 换成本机 `Noto Serif CJK SC` |
| `17-alt-serif-injected-dark-typing.png` | 1440×900 | **对照图**（字体注入）：暗色 + 输入中，同上 |

## 关键交互触发点（来自 `index.html`）

- 主题：`#themes button[data-theme-choice="light"|"dark"]` → `document.documentElement.dataset.theme`（默认 `light`）。
- 五状态：`#states button[data-state="initial"|"typing"|"loading"|"empty"|"results"]` → `preset(button)`，同时重置 Web 与 Flutter 两端；页面加载默认选中「输入中」（`preset(states.children[1])`，index.html:468）。
- 平台切换：`#platforms button[data-view="web"|"flutter"]` → `.stage[data-view]`；`#platforms` 桌面宽屏 `display:none`，仅在 ≤ 800 px 显示（index.html:52、135、138）。
- 联想展开：`field.onfocus` / `field.onclick` 触发 `render()`；`field.oninput` → `inputChanged()` 先 `render(true)` 再 200 ms 防抖 `render()`；预设状态另有 `activate(0)` 首行高亮。

## 复现

```bash
NODE_PATH=/usr/local/lib/node_modules/@playwright/mcp/node_modules \
  /opt/node/bin/node docs/design/modu-ui-handoff/search-suggest/previews/render-previews.cjs
# 对照图（字体注入）：
NODE_PATH=/usr/local/lib/node_modules/@playwright/mcp/node_modules \
  /opt/node/bin/node docs/design/modu-ui-handoff/search-suggest/previews/render-previews.cjs --alt-serif
```

脚本按自身位置解析 `../index.html` 与本目录，可在任意检出路径下运行；控制台与页面错误会输出到 stderr/stdout。
