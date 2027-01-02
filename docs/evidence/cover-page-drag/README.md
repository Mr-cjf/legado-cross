# cover-page-drag 证据：覆盖翻页跟手拖动的可复现验证

## 目的

复核整改：把上一轮「只跑过、不随仓保留」的临时 widget 测试落成可复跑的证据包——测试源、一键脚本、运行日志与截图全部放在本目录，**不常驻 `apps/reader/test`**，遵守 [AGENTS.md](../../../AGENTS.md) 第 92 行「Flutter 测试代码已按用户要求删除，`apps/reader/test` / `apps/reader/test_driver` 不再存在」的约定。

被验证对象：`apps/reader/lib/features/reader/presentation/reader_page.dart` 的 `_CoverPageTurn` / `_CoverPageTurnState`（`pageTurnAnimation: cover` 的跟手拖动叠层）。规格见 [cover-page-drag 需求文档](../../versions/cover-page-drag/README.md)。

## 环境

- Linux 容器（以 root 运行 flutter 会打印一行 root 提示，不影响结果）。
- Flutter：`/tmp/flutter-src/bin/flutter`；脚本优先用环境变量 `FLUTTER`，其次 PATH 里的 `flutter`，最后回退到该路径。
- 离线：`flutter test --no-pub`，不联网、不下载依赖。
- 测试夹具自带离线书源、内存存储与固定章节正文，不读写用户数据目录、不触网。
- 被验证版本：工作区 HEAD `9fbb3cd`，`apps/reader/pubspec.yaml` 版本 `1.0.38+40`。

## 一键复跑

```bash
bash docs/evidence/cover-page-drag/run_cover_drag_test.sh
```

脚本做的事（见 `run_cover_drag_test.sh`）：

1. 定位仓库根（脚本位于 `docs/evidence/cover-page-drag/`，根为 `../../..`）。
2. 若 `apps/reader/test` 不存在则 `mkdir -p` 创建并记下「目录由本脚本创建」，把 `cover_page_drag_test.dart.src` 拷成 `apps/reader/test/cover_page_drag_test.dart`。
3. `trap cleanup EXIT`：无论成功失败，退出时只删除本次拷入的 `apps/reader/test/cover_page_drag_test.dart`；只有目录由本脚本创建且删完为空时才 `rmdir "$APP/test"`。**不做整目录 `rm -rf`**——main 在 1.0.39+41 多角色阅读（PR #136）之后于 `apps/reader/test` 下新增了随仓测试文件，整目录删除会误删它们。
4. `cd apps/reader`，执行 `$FLUTTER test --no-pub test/cover_page_drag_test.dart --reporter expanded`，输出 `tee` 到本目录 `test-log.txt`。

## 本次实测（2027-01-02，HEAD `9fbb3cd`）

- 命令：`bash docs/evidence/cover-page-drag/run_cover_drag_test.sh`
- 结果：**14/14 通过，退出码 0**；日志 `test-log.txt`（1485 字节），末行 `00:02 +14: All tests passed!`（逐次运行的耗时数字会变，以 `+14: All tests passed!` 为准）。
- 脚本结束后 `apps/reader/test` 不存在（已 `ls` 核对）；`git status --short` 不含 `apps/reader/test`。
- 清理边界复验（2027-01-02，同一脚本）：先造 `apps/reader/test/other_test.dart` 模拟随仓测试，再跑脚本 → 退出码 0、14/14 通过、`other_test.dart` 保留、拷入的 `cover_page_drag_test.dart` 已删；再在 `apps/reader/test` 不存在的状态下跑 → 退出码 0、14/14 通过、目录跑完即删（`ls` 报不存在）。
- 另直接跑 `flutter test --no-pub test/cover_page_drag_test.dart --reporter expanded` 复核同为 14/14 通过（末行 `00:11 +14: All tests passed!`），与脚本结果一致。

## 测试覆盖（14 条，全部通过）

1. 红灯基线：默认动画设置是覆盖（cover）
2. 拖动：8px 死区内无进度/无目标页，越过后当前页位移与手指一致
3. 拖动：停手不变（持续 pump 数帧没有新事件，偏移与进度都不变）
4. 松手未过阈值（进度 <35%）：240ms 回弹到原位，页码不变
5. 松手过阈值（进度 ≥35%）：240ms 收尾完成才翻页，页码与内容前进
6. 快速甩动（同向速度 ≥400px/s，进度 <35%）→ 收尾后完成翻页
7. 边界页（单页章）：只有阻力跟手、无接缝与手柄、松手回弹不跳章
8. 章末页（有下一章）：进度与速度都过阈值，仍不跳章、回弹且无接缝
9. 轻点翻页：280ms 自动播，同一套叠层但隐藏手柄
10. 减少动效（disableAnimations）：直切，不建过渡层
11. slideFade：210ms 淡变 + 短距离滑入，不建覆盖层
12. 无动画（none）：直切，不建过渡层
13. 不重新分页：拖动、松手收尾与翻页都不改排版哈希
14. 不重新分页：切换翻页动画设置不改页码、内容与分页键

测试源依赖 `apps/reader` 的 `legado_cross` 公开 API（`ReaderPage`、`ReaderController`、`ReaderContentRepository`、`ReaderSettings`、`buildModuTheme` 等），自包含可编译；不需要其它测试文件或辅助文件。

## 截图清单

| 文件 | 尺寸 | 大小 | 内容 |
| --- | --- | --- | --- |
| `shot-drag-50.png` | 390×844 | 131676 字节 | 拖动进度约 50%：上层当前页左移、下层目标页静止，露出接缝阴影、2px 分界线与圆形手柄 |
| `shot-complete.png` | 390×844 | 113553 字节 | 过阈值松手 240ms 收尾完成后的新页（底栏页码已前进） |

生成方式（一次性临时动作，源已删除，只留 PNG）：以上方测试源的辅助函数为基础，写临时 golden 测试用 `matchesGoldenFile` + `flutter test --no-pub --update-goldens` 导出，正文（serif 默认字族 `Noto Serif SC`）用 `FontLoader` 注入 `/system/fonts/NotoSerifCJK-Regular.ttc` 让中文可读，随后删除临时测试与 `goldens/`。

- 截图仅作人工核对证据，不做像素级 golden 基线比对，也不是回归门禁。
- 标题、顶部按钮与底栏属 sans 字族，测试环境未注入对应字体，仍显示为 Ahem 方块字；正文与页码内容可读。

## 文件清单

| 文件 | 大小 | 说明 |
| --- | --- | --- |
| `cover_page_drag_test.dart.src` | 39633 字节 | 14 条 widget 测试源（自包含，`.src` 后缀避免被当作常驻测试） |
| `run_cover_drag_test.sh` | 1960 字节 | 一键复跑脚本（可执行，临时拷入 `apps/reader/test` 跑完只清理自己拷入的文件） |
| `test-log.txt` | 1485 字节 | 本次脚本运行的 `--reporter expanded` 日志（14/14 通过） |
| `shot-drag-50.png` | 131676 字节 | 拖动中 50% 截图 |
| `shot-complete.png` | 113553 字节 | 收尾完成截图 |
| `README.md` | 本文件 | 目的、环境、复跑方式、实测、覆盖、截图、限制 |

## 限制

- widget 测试验证的是布局与交互逻辑（当前页位移、进度、阈值、页码、排版哈希），不是真机；真机触控手感与读屏（TalkBack / VoiceOver）未验证。
- 测试只用最小夹具（测试自带离线书源、内存存储、固定三段章节），不代表真实书源、真实字体与真实书籍分页。
- 截图来自 Flutter 测试环境（注入 Noto Serif CJK 的 serif 字族 + Ahem 的 sans 文字），不是真机渲染。
- 结果不随环境保证字符级一致：Flutter 版本、平台字体与渲染差异会影响截图、耗时与日志文本；用例是否通过以断言为准。
