# cover-page-drag：覆盖翻页跟手拖动

| 字段 | 内容 |
| --- | --- |
| 需求标识 | cover-page-drag |
| 需求名称 | 覆盖翻页（`cover`）改为跟手拖动：当前页整页跟手平移、下层目标页静止、接缝阴影与圆形手柄、松手阈值与 240 ms 收尾 |
| 绑定功能分支 | dsh-7df910de-671d |
| 目标合并分支 | main |
| 需求状态 | 已发布：v1.0.38（1.0.38+40，Release Latest；tag `v1.0.38` → `d191ce4`，自动构建 run `53251923404` 8/8 job 成功、自动发布 run `53252660104` 成功、12 个资产；docs-sync PR #135 已合并，发布时 main 为 `9fbb3cd`）。实现：文档、交互稿与 `reader_page.dart` 叠层跟手实现提交 `d7e3ee5` 并合并 origin/main（`a69ca83`）；`flutter analyze --no-pub` 零 issue、临时 widget 测试 9/9 通过（文件已删除）、松手连续性临时 widget 测试 6/6 通过（反向验证旧实现必失败，文件已删除）与静态校验（`validate_flows.py` 退出码 0）已运行验证；回归测试 `cover_page_drag_test.dart` 14/14 通过（证据 `docs/evidence/cover-page-drag/` 已落盘：测试源 `.src`、一键复跑脚本、日志 `test-log.txt` 与 2 张截图；测试不常驻仓内）；真机手感与读屏待确认 |
| 创建日期 | 2027-01-02 |
| 更新日期 | 2027-01-02 |

## 背景与目标

文字分页模式的默认翻页动画 `cover`（`pageTurnAnimation` 默认 `cover`，见 [reader-immersive](../reader-immersive/README.md)）原先是一次性自动播放：旧页不动、新页 280 ms 整页滑入，手指移动时页面不跟手。用户已确认的离线原型（`.plan-mode/cover-slider-prototype/index.html`，截图见同目录 `shot-initial.png` / `shot-half.png` / `shot-half-prev.png` / `shot-complete.png`）把 `cover` 改成「按住即跟手」的手感：像拨动一块木板，当前页整页跟手平移、下层目标页静止，松手按进度或速度决定完成还是回弹。

本需求把这份原型口径落到 Flutter 客户端与文档：`apps/reader/lib/features/reader/presentation/reader_page.dart` 的 `_CoverPageTurn`，以及设计稿 README、交互稿、视觉规范与版本索引。

## 交付范围

包含：

- `cover` 的跟手拖动与松手阈值（进度 ≥ 35% 或同向速度 ≥ 400 px/s）、240 ms 收尾、点击自动播放 280 ms 沿用同一叠层视觉。
- 接缝阴影约 28 px、分界线与圆形手柄贴当前页边缘同步移动。
- 文档同步：[reader-immersive 设计稿](../../design/modu-ui-handoff/reader-immersive/README.md)「翻页动画」与「待确认项」、交互稿 [index.html](../../design/modu-ui-handoff/reader-immersive/index.html)、[视觉规范](../../design/modu-ui-handoff/visual-spec.md) §8 / §12.1 / U-43 / §16.6、交接 [README](../../design/modu-ui-handoff/README.md)。

明确排除 / 边界：

- `slideFade`（210 ms 淡变 + 4.5% 滑入）与 `none` 行为不变；减少动效直切；换章与重排直切。
- 拖动与收尾不重新分页：不改变分页签名、不触发重新分页。
- 不新增随仓 Flutter 测试：`reader_page_turn_animation_test.dart`（13 条）已按用户要求从仓库删除，不再作为门禁，文档不再引用其条数；本轮用临时 widget 测试（9/9 通过，测试文件已删除、不随仓保留）验证拖动跟手、8 px 死区与边界页回弹，另以临时 widget 测试 6/6 通过（反向验证旧实现必失败，文件已删除）验证松手前后偏移连续（无 8 px 回跳）。配套回归测试 `apps/reader/test/cover_page_drag_test.dart`（14/14 通过）与证据目录 `docs/evidence/cover-page-drag/` 已落盘（HEAD `9fbb3cd`）：测试源以 `cover_page_drag_test.dart.src` 存放、由一键脚本临时拷入 `apps/reader/test` 跑完即删，测试不常驻仓内；见验收标准与「依赖与待确认事项」。
- 不改动共享 Web 原型 `docs/design/modu-ui-handoff/prototype/`；交互稿为 `reader-immersive/index.html`。

## 功能与行为（交互规格）

| 项目 | 规格 |
| --- | --- |
| 跟手方式 | 当前页整页跟手平移（木板感），下层目标页静止；以按下处为原点做相对位移，不跳到指针位置、不跳变 |
| 停手 | 停手即停，拖动过程没有计时器或过渡动画 |
| 接缝阴影 | 约 28 px，从当前页边缘向下层渐隐 |
| 分界线与手柄 | 细线（约 1–2 px）+ 圆形手柄（≥44 px 触控尺寸）贴当前页边缘同步移动，靠近屏幕两端时随进度减淡 |
| 拖动死区 | `|dx| ≤ 8px`（`dragDeadZone`）不计进度、不显示目标页，也不切换方向；超过后进度 = (`|dx| − 8`) ÷ 跨页宽，平移量补回 8 px 保持 1:1 跟手 |
| 进度口径 | 进度按跨页宽归一：单栏 = 页宽，双栏 = 两页 + 栏间距（36 px），阔屏双栏时阈值同样按跨页宽计 |
| 边界页 | 本章首 / 末页没有可预览目标页时，拖动只按阻力比例（0.22）跟手、松手一律回弹，**不因拖拽触发换章**（换章仍由点击 / 方向键 / 普通翻页触发）；无目标页时不绘制接缝、分界线与手柄 |
| 完成条件 | 松手进度 ≥ 35%（按跨页宽归一），或与当前方向一致的速度 ≥ 400 px/s |
| 收尾动画 | 完成与回弹均为 240 ms `easeOutCubic` |
| 点击 / 方向键自动播 | 仍为 280 ms，且改用同一叠层视觉（当前页整页滑出、下层目标页静止） |
| 其它动画 | `slideFade` 210 ms（`easeOutCubic` 入 / `easeInCubic` 出）+ 4.5% 滑入、`none` 直切，均不变 |
| 减少动效 | 直切，保留所选动画选项 |
| 换章 / 重排 | 直切，不播放跟手或收尾动画 |
| 分页 | 不重新分页 |
| 点击分区 | 正文左、右各 27% 翻上一页 / 下一页；中央 27%–73% 切换菜单 |

## 实现要点

- `_CoverPageTurn`（`apps/reader/lib/features/reader/presentation/reader_page.dart:4099–4697`：`_CoverDragGestureRecognizer` 4099–4118、`_CoverPageTurn` 4129–4219、`_CoverPageTurnState` 4221–4697）由「单层旧页 + 目标页 `SlideTransition`」改为两层叠层：下层目标跨页静止，上层当前跨页整页跟手平移，由 `ClipRect` 裁切；接缝阴影（4612 起；`_buildSeam` 4599–4696）、2 px 分界线与手柄绘在当前页边缘，手柄受 `!_autoPlaying` 控制（4651）。
- 手势：横向拖动按「相对按下处的位移 ÷ 跨页宽（单栏 = 页宽；双栏 = 两页 + 栏间距）」实时更新当前页偏移，停手即停；进度按跨页宽归一，平移量补回死区宽度，保证阔屏双栏时 1:1 跟手，松手阈值同样按跨页宽计（`_handleDragUpdate` 4289–4320）。`|dx| ≤ 8px` 为拖动死区（`dragDeadZone` 4196–4198）：不计进度、不显示目标页；超过后 `progress = (|dx| − 8) ÷ 跨页宽`，平移量多补 8 px（`extraShift` 4533–4536）。松手按「进度 ≥ 35% 或同向速度 ≥ 400 px/s」决定 240 ms `easeOutCubic` 完成或回弹（`_handleDragEnd` 4322–4355）；本章首 / 末页没有目标页时只留阻力跟手、松手回弹，不因拖拽换章（4338–4343）；点击两侧与方向键走 280 ms 自动播放，复用同一叠层视觉。
- 保持不变的实现：`ReaderSettings.pageTurnAnimation` 默认 `cover` 与 `ReaderStylePanel` 分段选择（`reader_settings.dart:145–153、203、276–277、344、364、425–429`、`reader_style_panel.dart:275–283`）；`_buildPagedBody` 的 `slideFade` / `none` 分支（`reader_page.dart:3555–3595`）；换章（`layoutKey` 变化）与重排直切；`MediaQuery.disableAnimationsOf(context)` 直切。
- 交互稿：`reader-immersive/index.html` 增加 `#drag` 叠层（下层目标页 + 上层当前页克隆 + `.seam` 阴影 / 分界线 / 手柄），指针按下位置为起点、指针事件驱动相对位移与松手阈值，收尾用 `cubic-bezier(.33,1,.68,1)`（`easeOutCubic`）240 ms；点击两侧与方向键自动播放 280 ms 走同一叠层。交互稿跨章也跟手（本地内容即时可得），Flutter 侧换章直切；边界页在 Flutter 只做阻力跟手、松手回弹，不换章。
- 收尾与重绘：`_finishAutoPlay`（4432–4443）在自动翻页结束时一并清掉 `_autoPlaying` / `_settling` / `_settleTarget` 与进度，避免残留 settle 状态；前景页外层包 `RepaintBoundary`（4579），拖动只改平移、整页内容复用缓存图层；`_buildLayers` 的 `hasTarget`（4538）与 `showSeam`（4551）决定是否绘制接缝与手柄。
- 松手连续性：拖动时平移量比进度多补一个死区宽度（1:1 跟手），松手瞬间由 `_foldDragDeadZone`（4376–4382）把 8 px 死区折进进度，保证松手前后偏移连续（无 8 px 回跳）；拖动进度上限 `_maxDragValue`（4366–4370）预留这份宽度，折入后进度不会越过 1（`_handleDragUpdate` 4314–4315 截断）。

## 阶段成果

- **文档与交互稿**：已完成。设计稿 README「翻页动画」与「待确认项」、视觉规范 §8 / §12.1 / U-43 / §16.6、交接 README 与版本索引已按新规格更新；交互稿可演示拖动跟手与阈值完成 / 回弹。
- **源码实现**：`apps/reader/lib/features/reader/presentation/reader_page.dart` 已落地叠层跟手（`_CoverPageTurn` / `_CoverPageTurnState` 现为 4099–4697，`_buildPageSpread` 预览见 3513–3551），`_buildPagedLayout` 的 `onHorizontalDragEnd` 在 cover 模式下让位给跟手手势（3473–3488）；`flutter analyze --no-pub` 零 issue（已验证），临时 widget 测试 9/9 通过（不随仓保留，文件已删除），提交 d7e3ee5（`feat: 覆盖翻页改为跟手拖动（木板平移 + 接缝阴影 + 分界手柄）`）；合并 origin/main 为 a69ca83，最终随 1.0.38+40（提交 d191ce4）发布 v1.0.38。
- **静态校验**：`python3 docs/design/modu-ui-handoff/validate_flows.py` 退出码 0；`git diff --check -- docs/` 无输出。
- **可复现回归证据**：2027-01-02 复核整改落盘 `docs/evidence/cover-page-drag/`（测试源 `cover_page_drag_test.dart.src`、一键脚本 `run_cover_drag_test.sh`、日志 `test-log.txt` 14/14 通过、截图 `shot-drag-50.png` / `shot-complete.png`、`README.md`）；本分支不新增随仓测试，脚本只清理自己拷入的 `apps/reader/test/cover_page_drag_test.dart`（目录若由脚本创建且已空则一并移除），不会删除 main 后续在 `apps/reader/test` 下新增的随仓测试文件。

### 审查修复

- 边界页（本章首 / 末页）拖动只做阻力跟手，无目标页时松手一律回弹，不因拖拽跨章换章；无目标页时不绘制接缝、分界线与手柄（`_handleDragEnd` 4338–4343、`_buildLayers` 4538 / 4551、`_buildSeam` 4599–4696）。
- 8 px 拖动死区（`dragDeadZone`，4196–4198）：`|dx| ≤ 8px` 不计进度、不显示目标页；超过后 `progress = (|dx| − 8) ÷ 跨页宽`，平移量补回 8 px 保持 1:1 跟手（4297–4302、4533–4536）。
- 常量注释改为跨页宽口径：`commitThreshold` / `commitVelocity`（4183–4188）与 `spreadWidth` 字段说明写明「相对跨页宽（单栏=页宽；双栏=两页+栏间距）」，本文档同一口径。
- `_finishAutoPlay`（4432–4443）清理 settle 状态；前景页外层 `RepaintBoundary`（4579）。
- 松手瞬间 8 px 回跳修复：`_handleDragEnd`（4322–4355）与 `_handleDragCancel`（4357–4362）先调 `_foldDragDeadZone`（4376–4382）把 8 px 死区折入进度，松手后偏移与拖动时连续；拖动进度上限 `_maxDragValue`（4366–4370）预留死区宽度，折入后进度不会越过 1。

## 发布与 CI 证据

- **Release**：`v1.0.38` 为 Latest；tag `v1.0.38` → `d191ce4`（`targetCommitish` `d191ce4`，包含实现提交 `d7e3ee5`）；版本 `1.0.38+40`（`apps/reader/pubspec.yaml`）。
- **自动构建**：run `53251923404`（event=push，head `d191ce4`）success，用时 7m6s，8/8 job 成功：Android / Linux / Windows / macOS / iOS 五端构建 + 签名校验 + 汇总。
- **自动发布**：run `53252660104` success，用时 6m36s；Release 共 12 个资产。
- **docs 同步**：PR #135 已合并，发布时 main 为 `9fbb3cd`（其后 main 前进到 1.0.39+41 多角色阅读 PR #136，本节只记录 v1.0.38 当时的发布事实）。
- **提交链**：`d7e3ee5` feat → `a69ca83` merge → `245ad1d` docs 回填 → `d7501ed` 升 1.0.38+39 → `24c0c92` merge → `d191ce4` 升 1.0.38+40 → `0ac779f` docs-sync → `9fbb3cd` merge PR #135。

## 验收标准

- [x] 拖动跟手：当前页整页跟随手指、下层目标页静止；以按下处起算不跳变，停手即停；8 px 死区外按跨页宽归一、平移量补回死区。依据：`_CoverPageTurn`（`reader_page.dart:4099–4697`）、`_handleDragUpdate`（4289–4320）、`extraShift`（4533–4536）与交互稿 `#drag` 叠层；临时 widget 测试 9/9 通过（测试文件已删除、不随仓保留）。
- [x] 松手判定：进度 ≥ 35%（按跨页宽归一）或同向速度 ≥ 400 px/s 完成（240 ms `easeOutCubic`），否则回弹（240 ms）；边界页无目标页时一律回弹、不换章。依据：`_handleDragEnd`（`reader_page.dart:4322–4355`）。
- [x] 接缝阴影约 28 px，分界线与圆形手柄贴当前页边缘同步移动；边界页不绘制接缝与手柄，自动播放隐藏手柄。依据：`_buildSeam`（`reader_page.dart:4599–4696`，手柄 4651–4694）。
- [x] 点击两侧 / 方向键自动播放 280 ms，视觉与跟手为同一叠层。依据：`_CoverPageTurn.duration`（4178）与 `didUpdateWidget` 自动播放分支（4480–4485）；`_finishAutoPlay`（4432–4443）清理 settle 状态。
- [x] `slideFade` / `none` 行为不变；减少动效、换章、重排直切；拖动不重新分页。依据：`reader_page.dart:3555–3595`。
- [x] `flutter analyze --no-pub` 零 issue（已验证）；临时 widget 测试 9/9 通过，测试文件已删除、不随仓保留；松手连续性临时 widget 测试 6/6 通过（反向验证旧实现必失败），文件已删除。
- [ ] 真机触控手感与读屏未验证（未做）。
- [x] `python3 docs/design/modu-ui-handoff/validate_flows.py` 退出码 0；`git diff --check -- docs/` 无输出。
- [x] 目标版本 1.0.38+40：先由 `d7501ed` 升 1.0.38+39，合并 origin/main（`24c0c92`）后由 `d191ce4` 升 1.0.38+40；tag `v1.0.38` → `d191ce4`。
- [x] 提交与版本：实现提交 `d7e3ee5`，合并 origin/main 为 `a69ca83`；docs 回填 `245ad1d`；升版 `d7501ed`（1.0.38+39）→ `24c0c92` merge → `d191ce4`（1.0.38+40）→ `0ac779f` docs-sync → `9fbb3cd` merge PR #135。
- [x] 发布：`v1.0.38` Release 为 Latest，自动构建 run `53251923404`（8/8 job 成功，7m6s）、自动发布 run `53252660104`（success，6m36s）与 12 个资产；证据见「发布与 CI 证据」。
- [x] 可复现回归验证：证据目录 `docs/evidence/cover-page-drag/`（见其 README）：测试源 `cover_page_drag_test.dart.src`、一键复跑 `run_cover_drag_test.sh`、日志 `test-log.txt` 14/14 通过、截图 `shot-drag-50.png` / `shot-complete.png`。复跑命令 `bash docs/evidence/cover-page-drag/run_cover_drag_test.sh` 退出码 0，脚本临时拷入 `apps/reader/test` 跑完即删（Flutter 测试代码已按用户要求自仓库移除，见 [AGENTS.md](../../../AGENTS.md) 第 92 行）；测试不常驻仓内。

## 依赖与待确认事项

- U-43（[视觉规范](../../design/modu-ui-handoff/visual-spec.md) §15）：cover 跟手拖动的手感参数（接缝阴影约 28 px、手柄尺寸、35% / 400 px/s 阈值、240 ms 收尾、自动播放 280 ms）按「已落地 · 参数待确认」登记，待真机手感确认。
- Flutter 测试代码已按用户要求于 2027-01-02 自仓库移除（[AGENTS.md](../../../AGENTS.md) 第 92 行）：`reader_page_turn_animation_test.dart` 已不复存在，本分支不新增随仓自动化测试；回归测试源与一键复跑脚本已随证据目录 `docs/evidence/cover-page-drag/` 落盘（14/14 通过，日志 `test-log.txt`；脚本临时拷入 `apps/reader/test` 跑完只删自己拷入的文件，测试不常驻本分支；main 在 1.0.39+41 多角色阅读后重新含随仓测试文件，脚本不会删除它们），手感验收仍依赖真机与交互稿。

## 关联文档

- [reader-immersive 需求文档](../reader-immersive/README.md)
- [reader-immersive 设计稿](../../design/modu-ui-handoff/reader-immersive/README.md) · [交互稿](../../design/modu-ui-handoff/reader-immersive/index.html)
- [视觉规范](../../design/modu-ui-handoff/visual-spec.md) §8、§12.1、§13.4、§15（U-43）、§16.6
- [交接索引](../../design/modu-ui-handoff/README.md) · [版本需求索引](../README.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-02 | 用户确认覆盖翻页改为跟手拖动（原型 `.plan-mode/cover-slider-prototype/index.html`） | `cover` 由「280 ms 整页自动滑入、旧页不动」改为「当前页整页跟手平移 + 下层目标页静止 + 接缝阴影 / 分界线 / 手柄 + 松手阈值 35% / 400 px/s + 240 ms 收尾」；自动播放仍 280 ms 且用同一叠层视觉 | `apps/reader/lib`、设计稿 README 与交互稿、视觉规范、交接 README、版本索引 | 文档与交互稿已更新；源码已落地 |
| 2027-01-02 | 审查修复 | 补 8 px 拖动死区（`dragDeadZone`）、边界页拖动只阻力跟手且不因拖拽换章、无目标页不绘接缝与手柄；进度与阈值口径由「页宽」改为跨页宽；`_finishAutoPlay` 清理 settle 状态；前景页外层 `RepaintBoundary` | `reader_page.dart`、cover-page-drag / reader-immersive 文档、视觉规范 | 代码与文档已同步；`flutter analyze --no-pub` 零 issue，临时 widget 测试已运行验证 |
| 2027-01-02 | 松手瞬间 8 px 回跳修复 | 松手时把 8 px 死区折入进度（`_foldDragDeadZone`），并以 `_maxDragValue` 限制拖动进度上限，保证松手前后偏移连续 | `reader_page.dart`、本文档 | 代码与文档已同步；松手连续性临时 widget 测试 6/6 通过（反向验证旧实现必失败），测试文件已删除 |
| 2027-01-02 | v1.0.38 发布后的文档回填 | 需求状态由「实现完成，待发布 1.0.38（目标版本 1.0.38+39）」改为「已发布 v1.0.38（1.0.38+40）」；补发布与 CI 证据、版本与提交链 | 本文档、`docs/versions/README.md` 索引 | 已同步；`validate_flows.py` 退出码 0 |
| 2027-01-02 | 复核整改：证据落盘 | 原本标注未落盘的回归测试与证据条目改为已落盘的证据目录 `docs/evidence/cover-page-drag/` 已落盘（测试源 `.src`、一键脚本 `run_cover_drag_test.sh`、日志 `test-log.txt` 14/14 通过、截图 `shot-drag-50.png` / `shot-complete.png`），验收项「可复现回归验证」勾选 | `docs/evidence/cover-page-drag/`、本文档、`docs/versions/README.md` | 已落盘并实跑：14/14 通过（退出码 0）、`apps/reader/test` 不残留；`flutter analyze --no-pub` 零 issue、`validate_flows.py` 退出码 0 |
