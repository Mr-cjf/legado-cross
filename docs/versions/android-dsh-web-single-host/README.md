# android-dsh-web-single-host：Android 内置官方 dsh Web UI 并以其为唯一常驻宿主

| 字段 | 内容 |
| --- | --- |
| 需求标识 | android-dsh-web-single-host |
| 需求名称 | Android 内置官方 dsh Web UI，以 Web 为唯一常驻宿主，保留原有 MCP、更新与回退 |
| 绑定功能分支 | feat/android-dsh-web-single-host |
| 目标合并分支 | main |
| 需求状态 | 草稿 |
| 创建日期 | 2026-12-28 |
| 更新日期 | 2026-12-28 |

## 背景与目标

内嵌 dsh 已改为由官方 Web UI 渲染，但当前只有 Windows 桌面端真的走 WebView。Android 侧在代码层阻止启动内置 Web 宿主，用户进入「AI 助手」时只能看到占位提示「当前平台暂不支持内嵌 dsh 界面」（`apps/reader/lib/features/reader/presentation/ai_assistant/ai_assistant_tab.dart:333`）。旧自研对话页、模型配置对话框与「会话上下文已丢失」提示已停用、无入口，属于历史界面。

本分支要解决的是：Android 与 Windows 一样内置官方 dsh Web UI，并且**以 Web 界面作为唯一常驻宿主**（不再并行维护第二套自研对话界面），同时原有的 dsh MCP 工具、运行时更新与回退能力保持不变、继续可用。

用户是只用阅读 APK 的 Android 用户：不需要另装 Termux/Ubuntu/伴侣，进入应用即可在 Web 界面里做会话、模型配置与工具调用。

## 交付范围

包含：

- Android 侧启用内置 dsh Web 宿主，用系统 WebView 载入官方 dsh Web UI，替换现有占位提示。
- 确立「Web 为唯一常驻宿主」：自研对话界面保持停用、不作为可进入的第二宿主；单一 Web 实例、单一运行时绑定。
- 保持既有能力不回归：dsh MCP 工具接入（`list_sources` 等）、运行时检查更新/更新/回退、对话保护、锁清单与 Node 移动运行时的既有行为。
- 与 Web 宿主相关的平台判定、错误提示与生命周期处理（前后台、返回键、进程回收）。
- 对应 Dart 测试、文档与验收记录。

明确排除：

- 不做 Android 内置 PRoot 路线，不用旧 Termux + 伴侣作为验收依据。
- 不自研第二套 Web UI，不改官方 dsh Web UI 的上游实现（仅做宿主侧适配）。
- 不涉及正式签名与商店发布（仍按既有 release 流程另议）。
- Windows 桌面端 WebView 已有行为不在本次改动范围内，仅做不回归核对。

## 功能与行为

用户流程（待实现，未验证）：打开 App → 主导航第 4 个 tab「AI 助手」→ 首次进入按既有流程准备内置运行时 → 系统 WebView 载入官方 dsh Web UI → 在 Web 界面内完成会话、模型配置与 MCP 工具调用。

关键规则：

- **唯一常驻宿主**：Web 界面是 dsh 的唯一常驻宿主，不存在可进入的自研对话页或第二套界面；宿主只启动一个 Web 实例，绑定一个运行时进程与端口。
- **能力不回归**：Web 宿主接入后，原有 MCP 工具集合、运行时更新/回退入口与其对话保护语义保持原样；更新或回退完成后 Web 端须能重新连上运行时，不留下僵尸端口或重复进程。
- **生命周期**：Web 宿主随「AI 助手」tab 的可见性起停，应用退到后台/退出时按既有规则释放；不因 Web 渲染阻塞主线程或影响阅读流程。

异常行为（按待验项对待，不以推测代替实测）：

- 系统 WebView 缺失或版本过低时给出明确可读提示，不崩溃、不空白页。
- 运行时准备失败、端口被占用、加载超时时有明确提示与可重试路径。
- 返回键在 Web 界面内的行为需明确（是回到应用、还是交给页面历史），避免误退出。

已有能力与待开发内容的区分：

- 已有：官方 Web UI 本身的渲染实现（Windows 已走 WebView）、dsh 运行时准备与安装、MCP 工具接入、更新/回退与对话保护逻辑。
- 待开发：Android 侧解除拦截并真正拉起 Web 宿主、Android WebView 的兼容与配置、唯一宿主约束的落实与自研界面入口的彻底停用、Android 真机实测取证。

## 阶段成果

- 阶段一：Android 解禁 Web 宿主，WebView 可加载官方 Web UI，替换占位提示。
- 阶段二：落实唯一常驻宿主约束（单实例、无第二入口），核对 MCP/更新/回退不回归。
- 阶段三：Android 真机与系统 WebView 实测取证，补齐验收记录。

### 当前状态（阶段验收，非 Android 全量通过）

主分支基线为 `5ffed1a`，生产入口已使用 `WebAgentHost` 单宿主。上文“待实现”“待开发”保留为建项时的需求描述，以本节和[阶段验收记录](../../evidence/dsh-web-ui/android-single-host.md)为当前事实口径；不再沿用“代码改动与验证均未开始”的旧结论。

- 已有实际宿主结果：Linux ARM64、dsh `0.3.0rc2`，启动 3384 ms、重启 4321 ms、停止 906 ms；采样 `maxConcurrent=1`，退出码 `0`，所检端口均可重新绑定。
- 已有兼容前端结果：`0.3.0-rc.3` 在 Linux Node `24.22.3` 的独立扁平包实验中，认证重定向 `303` 后页面 `200`，91 个插件共 96 个资源均 `200`，WebSocket 握手 `101`；不含业务帧和真实模型验证。
- 已有测试结果：启动器/迁移测试 26 项通过；单进程等 5 套、92 项通过。两组按各自范围记录，不外推为全部验收项通过。
- 仍待设备验收：Android 真机/AVD 与系统 WebView 渲染、生命周期、Web 端 MCP、更新/回退及重连。独立 adb 操作与固定日志判据见[验收记录的执行说明](../../evidence/dsh-web-ui/android-single-host.md#独立-adb-验证方法待执行)，专用入口为 [android_dsh_web_smoke.dart](../../../apps/reader/test_driver/android_dsh_web_smoke.dart)。
- 不作完成声明：独立扁平包结果不证明 Android 最终锁表、依赖闭包与哈希定版，也不证明新 APK 已构建、安装或正式签名。正式发布、Windows WebView2 实际渲染及真实模型仍不在已验范围内。

因此当前只确认单宿主实现与上述 Linux/测试范围的阶段结果；下列复合验收项保持未勾选，阶段三仍待 Android 独立取证。

## 验收标准

- [ ] Android 真机或 AVD 上「AI 助手」tab 用系统 WebView 加载官方 dsh Web UI，不再是「当前平台暂不支持内嵌 dsh 界面」占位。
- [ ] Web 界面是唯一常驻宿主：无自研对话页可进入，无双宿主并存，宿主仅启动一个运行时实例与端口。
- [ ] 原有 MCP 工具在 Web 端可用（至少 `list_sources` 与一个读写类工具）。
- [ ] 运行时更新与回退在 Web 宿主下仍可用；更新/回退后 Web 端可重新连接，无残留进程与端口。
- [ ] 系统 WebView 不可用或版本过低时给出明确提示，不崩溃、不空白。
- [ ] `flutter analyze --no-pub` 与相关离线测试通过；Windows 桌面端 WebView 行为不回归。
- [ ] 上述各项均需实际运行取证后才可勾选；未取证的一律记「未验证」，不以静态阅读代替实测结论。

## 依赖与待确认事项

- Android 真机与目标系统 WebView 版本待确认；官方 dsh Web UI 在 Android WebView（而非桌面 Chromium）上的版本语法与兼容性必须实测，不能沿用桌面端结论。
- Web 宿主与内置 Node 运行时的地址绑定方式（localhost 端口、并发占用、重启后端口变化）待实测确认。
- 旧自研对话相关代码是「仅停用保留」还是「整体删除」待确认；本次先按停用保留处理，不擅自清理。
- 正式签名、商店发布与远程 CI 实际运行结果不在本次范围。

## 关联文档

- [Android 内嵌 dsh](../../android-dsh.md)
- [dsh 更新](../../dsh-updates.md)
- [平台矩阵](../../platform-matrix.md)
- [Android 单 APK 内嵌 dsh 与两端独立升级/回退](../android-single-app-dsh/README.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-28 | 用户要求 Android 内置官方 dsh Web UI，并以 Web 为唯一常驻宿主 | 原状态：Android 在代码层阻止内置 Web 宿主、仅显示占位提示，Windows 单独走 WebView；新要求：Android 同样走官方 Web UI，Web 成为唯一常驻宿主，且保留原有 MCP/更新/回退 | Android 宿主判定与入口、Web 宿主生命周期、平台矩阵与验收项 | 建立本文档与索引；代码未改动，全部验收项待验 |
