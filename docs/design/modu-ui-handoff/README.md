# 墨读 · 书源交互与开发交接

双击 [三端预览器](./index.html)，选手机、平板或桌面，按旁边说明操作。只想体验界面，可直接打开 [交互原稿](./prototype/discovery.html)。从代码托管网站查看时，请先下载整个目录，保持 [插图](./prototype/art/) 的相对位置不变。

样稿用本地书目、原创短章和图库漫画离线夹具演示导入、发现、搜书、详情、目录、文字阅读与图文流。Flutter 已有入口与待接入项见开发映射，历史实测按各自记录的版本查阅。[Flutter 接入位置](./flutter-map.md) · [实测记录](./verification.md)

## UI 规范与新设计稿

UI 规范的唯一入口是 [视觉规范](./visual-spec.md)：§1–§11 为离线原型实测，§12 统一动效 token，§13 无障碍统一要求，§14 规范同步规则（强制），§15 待用户确认项汇总，§16 新设计稿规格摘要（§16.1–§16.3 已落地三稿、§16.4 三份新稿摘要），§17 多端自适应规范（强制，含 §17.8 验收清单）。下表六份设计稿全部为**已落地（原型 + Flutter；视觉与参数细节仍待用户确认）**：§16.4 的 sidebar-overlay、comic-image-rotate、settings-module 三份新稿已按稿实现到 Web 原型与 Flutter（漫画旋转只在 Flutter 图片阅读模式，Web 原型不新增旋转工具），未确认取值保留为「已落地 · 参数待确认」（U-17～U-32），实现与定向测试见下表状态列与 [Flutter 接入位置](./flutter-map.md) 第六节，本轮实测见 [实测记录](./verification.md) 第十节；未验证项为真机触控与系统手势、读屏、真实下载安装与四条人工走查（[视觉规范](./visual-spec.md) §17.8）。代码改动影响交互或 UI 时的同步要求见 [视觉规范](./visual-spec.md) §14，多端自适应评估与验收见 §14 与 §17。

| 设计稿 | 细目 | 交互稿 | 状态 |
| --- | --- | --- | --- |
| 昼夜主题切换（圆形揭示） | [circular-theme-reveal/README.md](./circular-theme-reveal/README.md) | [index.html](./circular-theme-reveal/index.html) | 已落地（原型 + Flutter；待用户确认视觉细节）（U-01～U-04） |
| 侧边栏与左右手模式 | [sidebar-navigation/README.md](./sidebar-navigation/README.md) | [index.html](./sidebar-navigation/index.html) | 已落地（原型 + Flutter；待用户确认视觉细节）（U-05～U-08）；手机取消底部标签栏 |
| 搜书框下联想 | [search-suggest/README.md](./search-suggest/README.md) | [index.html](./search-suggest/index.html) | 已落地（原型 + Flutter；待用户确认视觉细节）（U-09～U-12） |
| 悬浮导航抽屉（手机 / 平板零占位改版） | [sidebar-overlay/README.md](./sidebar-overlay/README.md) | [index.html](./sidebar-overlay/index.html) | 已落地（原型 + Flutter；U-17～U-21 的抽屉宽度与圆角、把手、阈值与采样、遮罩参数待确认）；呼出 / 关闭方式与中间横滑适用范围已确认（U-33）：屏幕中间横向滑动为主入口（最常用，仅书架 / 发现 / 书源 / 助手等非阅读页面启用，阅读页保留翻页手势），顶栏菜单与边缘把手为辅助入口；抽屉内固定「收起」按钮与反向滑动 / 选中项 / Esc 关闭，点遮罩不关闭；移动档为 0 占位悬浮抽屉，桌面 232px 常驻不变（与 [视觉规范](./visual-spec.md) §4 统一表、§17.2 矩阵同口径）；定向测试 `reader_shell_responsive_test.dart` 7 条、`sidebar_overlay_test.dart` 12 条；真机触控与读屏未验证（§17.8） |
| 漫画图片旋转 | [comic-image-rotate/README.md](./comic-image-rotate/README.md) | [index.html](./comic-image-rotate/index.html) | 已落地（仅 Flutter 图片阅读模式；U-22～U-24 的旋转作用域、切章保留与 200 ms 过渡参数待确认，其中双指旋转未实现）；Web 原型暂无对应控件；定向测试 `image_reader_page_test.dart` 23 条、`image_rotation_controls_test.dart` 12 条、`image_rotation_state_test.dart` 31 条；真机与读屏未验证（§17.8） |
| 统一设置模块（含下载与安装 Agent） | [settings-module/README.md](./settings-module/README.md) | [index.html](./settings-module/index.html) | 已落地（原型 + Flutter；U-25～U-32 的第五项命名、三档外壳、首装确认与任务并行规则等待确认，U-25、U-26、U-29、U-30、U-32 部分落地）；六组设置、下载与安装 Agent 状态机、应用更新与运行时更新分列、双端入口与多端设置外壳；定向测试 `settings_page_test.dart` 11 条、`settings_route_test.dart` 6 条、`settings_preferences_test.dart` 10 条、`settings_data_about_test.dart` 13 条；真实下载与安装未验证（§17.8） |

## 漫画阅读体验优化（2027-01-02）

本轮把漫画（图片）阅读的布局与离线能力回写规范，细则见 [视觉规范](./visual-spec.md) §8「漫画阅读体验优化」与 §15 的 U-34～U-37。

- **阅读布局**：顶栏「返回 | 标题（点标题开目录）| 更多」，取消章节下拉；Flutter 底栏固定两行（工具行：旋转 / 缩小 / 放大 / 适合窗口 / 本卷书签 / 画面；进度行：上一章 / 进度条与页码 / 下一章），Web 原型保留单行进度条与「下载本章 / 清除下载」更多菜单；亮度、旋转、缩放收入「画面」面板；沉浸时点画面中央（横向 27%–73%）切换 chrome；图块底色与背景一致、列宽封顶 720 逻辑像素。
- **自动下一章**：滚到距底 ≤`max(80px, 视口高 / 3)` 自动切下一章，同一内容高度只触发一次，末章与加载中不触发，切章先回顶并提示「正在加载下一章…」（U-34）。
- **图片磁盘缓存与下载**：`ReaderImageCache`（sha256 文件名、512 MiB LRU、退出重进读盘）、`BookDownloadManager`（单章 / 整本队列、进度、取消、重试、`book_downloads.json` 持久化）与阅读页更多菜单「下载 / 下载整本」；Web 原型以 `localStorage` 模拟（U-35、U-36）。
- **悬浮抽屉**：宽度同步为 `min(78vw, 288px)`（U-17，已改 [sidebar-overlay/README.md](./sidebar-overlay/README.md) 与 [交互稿](./sidebar-overlay/index.html)）。
- **受影响端 / 断点 / 输入方式**（§14 强制清单）：Web 原型 `prototype/` 与 Flutter `apps/reader/`；断点沿用 §17.2 的 `<600 / 600–1199 / ≥1200` 与紧凑横屏，不新增断点；触控（滚动、点画面中央）、鼠标、键盘与混合设备均需走查（§17.5）。**未验证**：真机手势与误触、真实网络下载、读屏（§17.8）。

预览入口：[三端预览器](./index.html)（手机、平板、桌面三端走查外壳）· [交互原稿 prototype/discovery.html](./prototype/discovery.html)（浏览器离线原型）。

历史原型截图供比对发现布局和文字阅读样式。当前分类选择、导入摘要及图文流可在交互原稿中查看。[三端发现页](./reference/overview.png) · [手机搜书到加架](./reference/route.png)

[![手机搜书到加架四步截图，01 搜书《潮汐档案》，02 详情选来源与章节，03 阅读第二章，04 退出时选择暂不加入或加入并返回](./reference/route.png)](./reference/route.png)

## 开始前取得全新状态

原型状态只保存在本页 `localStorage` 的 `modu-discovery-offline-v1` 键中，页面内没有恢复默认的按钮。请开一个新的隐私或无痕窗口，或在浏览器开发者工具里只删除该页这一项存储，不要清空浏览器其他站点或应用的数据。

全新状态为书架 7 本书、书源 7 个，发现页默认可见 4 个发现源（琅灯书房已展开并选中「海港与悬疑」），搜书默认 5 个参与源。

## 从导入走到阅读

预览器默认显示本路线。右侧任务选择只更换说明，操作在画布内进行。以下步骤使用全新示例状态。

| 阶段 | 操作与预期 |
| --- | --- |
| 添加图库漫画 | 进「书源」→「导入书源」→「从文件导入 JSON / TXT」，选择本地夹具，也可粘贴其 JSON。点「识别并预览」，核对「图库漫画」、地址及「图片 · 已启用」，再点「保存所选书源」。[图库漫画离线夹具](./fixtures/04-tuku-comic.json) |
| 分类与翻页 | 保存后点「看分类」。若只显示书源目录，从已展开的「图库漫画」点「热血-港台」进书单。保持「连载中」，选「日本」再选「恋爱」，核对说明显示 130 个分类组合及当前 URL。点「下一页」，URL 模板代入第 2 页，页码为「第 2 / 2 页」。 |
| 详情与图文流 | 在第二页打开《和青梅竹马之间不会有恋爱喜剧》的「详情链接」。在「书籍信息」核对作者下方的独立状态行，展开「查看目录」，选择「第1话 一起长大的早晨」。向下滚动阅读旁白与六张示例图片。工具栏提供「目录」和章节选择，横屏也可以滚到末图。 |
| 退出并恢复书单 | 图文流点「返回」，试读确认选「暂不加入，返回」。恢复原详情，再点「返回原书单」，仍为「连载中 / 日本 / 恋爱」第 2 页。图库漫画回放的加架动作会提示暂不支持。 |
| 文字阅读 | 从「书源目录」或面包屑「发现」回到目录，在「琅灯书房」下打开「海港与悬疑」。若书源已收起，先展开。选择《潮汐档案》，点「查看目录」→「堤岸上的刻痕」。进入文字排版后点「返回来处」→「暂不加入，返回」→「返回原书单」，回到该文字书单。 |

## 其他任务路线

| 任务 | 操作与预期 |
| --- | --- |
| 搜书与选源 | 顶栏进搜书，选择「全部参与搜书的源」，查询「潮汐档案」。全新状态合并为 1 本，标「3 个来源」。打开详情可在「来源」一行改选「星舟档案」，点「返回搜书结果」可回到原查询。从图库漫画的「在此搜书」进入则只查该源，输入完整书名「和青梅竹马之间不会有恋爱喜剧」命中本地夹具。 |
| 文字试读与加架 | 在未入架的《潮汐档案》详情选星舟档案，从目录打开「堤岸上的刻痕」。退出选「暂不加入，返回」后书架仍为 7 本。再走一次，退出改选「加入并返回」，详情显示「已在书架」，书架增加至 8 本，续读保留第二章与星舟档案。 |
| 管理与复用 | 在书源只关琅灯书房的「开启发现」，保留「参与搜书」。通过主导航查看发现目录，通过顶栏全量搜书检查《潮汐档案》的来源，琅灯只从发现目录消失。验证完开关，再体验「去搜书」或「去逛逛」，两者会开启相应开关。源行菜单提供置顶、搜索、刷新和删除。 |
| 取消、内置示例与普通导入 | 「暂不添加」关闭导入输入，列表数量不变。书源页的「导入示例书源」可添加本地「南窗小集」并「在此搜书」。普通夹具分场景检查新增、同址更新与混合批次。[导入夹具说明](./fixtures/README.md) |

同址更新默认保留本地名称、分组及可用的搜索、发现开关。用 01 导入再用 02 更新时，默认保留「随笔」，取消保留项后采用「旧书」。03 中空白书源名称回退到地址的域名。[导入夹具说明](./fixtures/README.md)

能力不足的开关（如纸间索引的「开启发现」、慢页茶屋的「参与搜书」）显示 disabled 并在旁标注「未配置搜索」/「未配置发现」；动态 `<js>` 发现源按静态提取结果回放 9 组标题、25 个分类与 1 个维护按钮，合成书单标注「离线演示 · 合成数据」，未收录分类与空结果分开显示。[动态发现离线夹具](./fixtures/05-dynamic-explore.json)

## 视图编号与实际位置

`VIEW-*` 是交接索引编号。下表的 hash 属于浏览器原型。

| 编号 | 实际 hash 或区域 |
|---|---|
| `VIEW-SHELF` | `#shelf`，`#view-shelf` |
| `VIEW-DISCOVER` | `#discover`，`#view-discover` |
| `VIEW-LIST` | 非路由，`#discover-results`，`discovery.mode='results'`，仍在 `#discover` 内 |
| `VIEW-SEARCH` | `#search`，`#view-search` |
| `VIEW-DETAIL` | 非路由，`#main-dialog` 中的「书籍详情」对话框 |
| `VIEW-READER` | `#reader`，按来源类型显示文字正文或 `#image-reader` 图文流 |
| `VIEW-SOURCES` | `#sources`，`#view-sources` |
| `VIEW-IMPORT` | 非路由，`#main-dialog` 中的「添加书源」「确认导入书源」「书源已保存」等对话框 |

导航中的 AI 助手和「我的」提供离线展示。助手使用本地预设回复，Agent 接入和更新入口展示模拟状态。

## 样稿能力边界

| 范围 | 当前行为 |
| --- | --- |
| 本地交互 | 读取 JSON / TXT 文件或粘贴文本，解析导入摘要，按规范化后的地址去重并确认保存。书源开关、查找、分类、翻页、详情、目录、试读和来源分流均在浏览器中运行。阅读器只看有效来源的 `bookSourceType`，`2` 走图文流，其余走文字排版。 |
| 声明式发现与回放 | 导入后从 `exploreUrl` 的静态条目推导状态、地区、题材及布局权重。随稿图库漫画夹具得到 130 个组合，数量随导入条目变化。夹具凭 `offlineSample`、`sampleMarker` 和 `replayPathPrefix` 启用回放，分页和单源查询读取本地预放的书目。普通导入源显示已识别的声明式入口和记录摘要。 |
| 规则数据形态 | 夹具记录 `@js:` 后处理、HTML 或图片属性提取、JSON API 路径、base64 图片与 `Referer` 等数据形态。页面读取预先构造的图文块，并加载本地素材。导入只标记动态发现表达式。 |
| 原型之外 | 真实网络请求、书源规则执行、JavaScript 沙箱、Cookie 管理、解密、线路轮换和限速均无运行时。书源维护范围为导入、列表、开关与行操作。图文素材、结果页和章节均为离线夹具数据。 |

## 定位实现与校验

1. 交互清单按页面、`flow-*`、`t-*` 和 `CASE-*` 记录入口、状态和预期。`anchors` 可在原型 HTML 和对应 JavaScript 中查找。[交互清单](./flows.json)
2. Flutter 接入位置列出已有实现、缺口和用例入口。组件尺寸、视觉状态和图文流布局见视觉规范。[Flutter 接入位置](./flutter-map.md) · [视觉规范](./visual-spec.md) · [书源调研](./source-research.md)
3. 在仓库根用 Python 3.10 或更高版本运行 `python docs/design/modu-ui-handoff/validate_flows.py`。可追加 `flows.json` 路径。脚本检查 JSON 结构、视图、流程与用例引用、夹具，以及原型锚点的静态一致性。浏览器与 Flutter 行为分别走查。[校验脚本](./validate_flows.py)

## 规则能力覆盖

Legado 规则能力覆盖矩阵（规范条目 → 实现状态 → 代码路径、诊断行为、用例与验证状态）：[legado-capability-matrix.md](../../compat/legado-capability-matrix.md)。
