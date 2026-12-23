# Wave 6 验收截图归档说明

**已归档截图**：

- `android/`（5 张，Android 16 模拟器运行取证，2026-12-23；对应 `../android.md` 第 3 节）：
  - `01-shelf.png`——首次启动空书架与操作按钮（加入演示书籍 / 添加书源 / Agent 接入）；
  - `01b-shelf-book.png`——加入 2 本演示书籍后的书架；
  - `02-reader.png`——阅读页《灯下拾页》第一章（第 1/5 章）；
  - `03-agent-panel.png`——「Agent 接入」面板未启用态（令牌遮蔽）；
  - `04-agent-enabled.png`——启用后 MCP / 调试 WS 运行中（令牌仍遮蔽）。
- `android-current/`（8 张，Android 16 模拟器 21:59 快照实测取证 + 补测记录，2026-12-23；对应 `../android-current.md` §1–§7）：
  - `01-shelf.png`——加入演示书籍后的书架（2 本、在读 0 本）；
  - `02-reader-first-page.png`——阅读页第一章第 1 页（全书 0%，第 1/5 章）；
  - `03-reader-page-2.png`——翻页后第一章第 2 页（全书 14%，第 2/2 页）；
  - `04-panel-off.png`——Agent 接入三态面板：关闭，MCP/WS 已停止，令牌遮蔽；
  - `05-panel-external-on.png`——外接 dsh：运行中，令牌遮蔽；
  - `06-panel-off-after.png`——切回关闭：已停止，令牌遮蔽；
  - `07-panel-external-persisted.png`——force-stop 重启后：外接 dsh 选中、运行中；
  - `08-panel-embedded.png`——内嵌 dsh：错误「当前平台暂无内嵌 Agent 运行时（仅提供 Windows x64）」+ 重试；MCP/WS 仍运行中。
  - 说明：`android-current.md` §7（2026-12-23 22:17–22:27，controller 修订后的三态面板与服务一致性补测）**未新增归档截图**（该节 7.3 表格的 9 个观察点由本地临时截图/日志核对后随临时目录删除），8 张图仍为 §1–§6 的 21:59 快照。
- `windows/`（12 张 PNG + 6 个机器证据文件，2026-12-23，**隔离沙箱自动化脚本证据，非人工签字、非 OS 窗口截图**；对应 `../windows.md` 第 6–8 节）：
  - `01-shelf-empty.png`——首次启动空书架与操作按钮（加入演示书籍 / 添加书源 / Agent 接入）；
  - `02-shelf.png`——点「加入演示书籍」后出现《灯下拾页》《纸页上的星图》；
  - `03-reader.png`——阅读页《灯下拾页》第一章（第 1/5 章，滚动模式）；
  - `04-reader-scrolled.png`——正文滚动到底（偏移 138.2 / maxScrollExtent 138.2）；
  - `05-reader-next-chapter.png`——点「下一章」进入第二章（第 2/5 章）；
  - `06-shelf-continue.png`——点「返回书架」后出现「继续阅读」卡片与阅读进度；
  - `07-agent-panel.png`——「Agent 接入」面板默认「关闭」态：MCP / 调试 WS 已停止、令牌为遮蔽圆点；
  - `08-agent-external.png`——第二轮补测（独立沙箱，服务端口注入为 `0` 自动分配，见 `../windows.md` 第 7 节）：实点「外接 dsh」后面板选中「外接 dsh」，MCP「运行中」`http://127.0.0.1:63559/mcp`、调试 WS「运行中」`ws://127.0.0.1:63560`，令牌仍为遮蔽圆点；
  - `09-agent-off.png`——第二轮补测：实点「关闭」后面板选中「关闭」，MCP / 调试 WS「已停止」，端点回到配置值 `127.0.0.1:0`（沙箱注入差异，原版为 1236/1235），令牌仍为遮蔽圆点；
  - `10-agent-drafts.png`——面板底部「书源草案」空态提示（未调用模型，无草案）；
  - `11-after-restart.png`——重启（新进程）后恢复会话并返回书架：两本书、进度与「继续阅读」卡片保留；
  - `12-resume-reader.png`——重启后点「继续阅读」回到第 2/5 章；
  - `gui-evidence-first.json` / `gui-evidence-restart.json`——第一轮两阶段逐步机器记录（步骤、断言、沙箱文件清单，已脱敏）；
  - `gui-evidence-ephemeral-first.json`——第二轮端口 0 补测逐步机器记录（含 `ports-before-external`、`step8-外接dsh运行中`、`step9-切回关闭` 与仅本测试进程 pid 的监听端口，已脱敏）；
  - `close-window-probe.log`——第一轮正常关窗探测：`CloseMainWindow()` → WM_CLOSE → 311 ms 退出、exitCode=0、无残留进程/子进程、1234/1235/1236 无监听；
  - `close-window-probe-r2.log` / `close-window-probe-r2.json` / `close-window-probe-r2.ps1`——第二轮关窗标记实测（独立沙箱 Release，`%TEMP%` 副本仅在 `main.dart` 现有 `onExitRequested`/`_closeRuntime` 路径插入本地时间戳标记）：off 与 external 两种启动状态下 `CloseMainWindow()` 均先触发 `onExitRequested:before-close-runtime` → `closeRuntime:future-returned`（服务已停止）→ `onExitRequested:after-close-runtime`，随后自然退出（231 ms / 222 ms，exitCode=0，无残留监听）；见 `../windows.md` 第 8 节。
  - `close-embedded.json`——第三种补测（内嵌 embedded 模式关窗）脱敏机器记录：只读离线 runtime、预置 embedded、`embeddedReady=true` 后 `CloseMainWindow()` → `onExitRequested` 等待 `AppRuntime.close()`（209 ms，含 dsh 子进程退出与 MCP/WS 停止）→ 自然退出 exitCode=0（656 ms）、dsh 子进程与两临时端口消失且重绑成功、占位模型端点 0 请求；无截图，见 `../windows.md` 第 9 节。

## 1. 目录结构

按平台分子目录归档：

```text
docs/evidence/wave-6/screenshots/
├── README.md
├── windows/        # Windows 沙箱自动化 GUI 渲染截图（已归档 12 张 + 机器证据；人工验收截图待补）
├── android/        # Android 模拟器 / 真机运行截图（已归档 5 张）
├── android-current/  # Android 16 模拟器 21:59 快照实测（已归档 8 张；对应 ../android-current.md §1–§6，§7 补测无新增截图）
├── ios/            # （后续）iOS 运行截图，按需创建
```

## 2. 命名规范

按操作顺序两位编号 + 短描述，统一小写英文与连字符，PNG 格式：

| 文件名 | 对应验收步骤 |
| --- | --- |
| `01-shelf.png` | 启动后书架页（含已加入书架的书籍） |
| `02-agent-panel.png` | 「Agent 接入」面板：总开关、MCP 服务启用状态（令牌需脱敏） |
| `03-draft-confirm.png` | 面板中的草案列表与确认保存操作 |
| `04-reader.png` | 搜索 / 加入书架后的阅读页正文 |
| `05-after-restart.png` | 重启 App 后书源、草案与书籍持久化结果 |

> 如步骤更多或需拆分，可继续使用 `06-...`、`07-...` 递增编号；同一平台内保持序号连续。
> Android 实际归档采用了上述变体：`01b-shelf-book.png`（同一屏的后继状态）、`02-reader.png`（阅读页）、`03-agent-panel.png` / `04-agent-enabled.png`（面板未启用 / 已启用），以实际归档清单为准。
> Windows 自动化归档采用了更细粒度的步骤编号（见文首 `windows/` 清单）：第一轮 `08`、`09` 曾因 1236 被占留空，第二轮已在独立沙箱用端口 0 自动分配补测并归档 `08-agent-external.png`、`09-agent-off.png`（对应 `../windows.md` 第 7 节）。

## 3. 脱敏要求（提交前必须检查）

每张截图入库前必须确认**不包含**以下敏感信息，必要时裁切、遮挡或打码：

- 任何令牌（MCP Token、`X-Legado-Token`、dsh token、调试 WS token）；
- 任何 API Key、Cookie、Authorization 头；
- 私人书源 URL、书名、本地文件路径中的用户名；
- 其他可识别个人身份的信息。

## 4. 与证据文档的对应关系

- 每张截图应在对应证据文档中以 `screenshots/<平台>/<文件名>` 引用，并写明该图证明的验收项（Android 见 `../android.md` 第 3 节，Windows 见 `../windows.md`）。
- 现状：Android 模拟器运行截图已归档（见文首清单）；Windows 已归档隔离沙箱自动化渲染截图与关窗探测日志（见文首 `windows/` 清单与 `../windows.md` 第 6 节），但 **Windows 桌面 GUI 人工清单（见 `docs/evidence/wave-5/l2-dsh-web.md:91-99` 与 `../windows.md` 第 4 节）的人工签字与用户人工截图仍待补充**，补齐时同步更新 `../windows.md` 与 `docs/platform-matrix.md`。
- 截图仅作为 GUI 操作的补充证据，不能替代命令输出、退出码、产物路径等构建与启动证据。

## 5. 截图来源与"自动化 / 人工"区分（Windows 自动化归档说明）

- **Windows `windows/` 目录现有 PNG 的来源**：隔离沙箱工程副本中运行的 Flutter `integration_test`（真实 Windows 桌面进程、1280×720 窗口、调用 `app.main()`，仅将 `PathProviderPlatform` 重定向到临时目录），通过 `RenderView.debugLayer as OffsetLayer` → `toImage()` 取 **Flutter 渲染树离屏纹理** 输出 PNG。
  - 第二轮补测（`08-agent-external.png`、`09-agent-off.png`）额外仅在临时副本的测试装配中把 `ServiceHost` 的 MCP/WS 端口注入为 `0`（系统分配临时端口，不占用 1235/1236），域逻辑与 UI 未改；因此 `08` 中端点显示 `:63559` / `:63560`，`09` 退回配置值 `:0`（原版为 `:1236` / `:1235`），属测试装配差异（见 `../windows.md` 第 7 节）。
- 与 OS 窗口截图的区别：不含原生窗口边框/标题栏，不是 PrintWindow/BitBlt/桌面截屏；每张图已用像素统计校验非黑屏、非空白（尺寸 1264×681；第一轮 meanLuma 19.9–237.2、blackRatio 0、distinctColors 119–1314，第二轮 `08`/`09` meanLuma≈22.4，暗色主题下按采样 darkRatio≈0.5 属正常，Flutter 侧统计非黑屏）并人工目视核对内容与交互状态一致。
- 这些图是**脚本自动验证证据**，不能当作"原版真机窗口人工验收截图"，也不替代用户人工签字；用户人工验收完成后可在 `windows/` 下以 `manual-` 前缀另行补充，或在本文件注明替换关系。
- 沙箱与隔离细节（为何不直跑原 Release 产物、真实 AppData 未被写入的核对、端口未占用的核对、临时工程位置）见 `../windows.md` 第 6 节；第二轮端口 0 补测与关窗回调标记实测见 `../windows.md` 第 7、8 节。