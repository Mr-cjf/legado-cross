# 墨读 · 统一设置与 Agent 安装

## 实现状态

更新日期：2027-01-01。**已实现**（Flutter 客户端）：`settings_page.dart`、`settings_preferences_section.dart`、`settings_app_update_section.dart`、`settings_data_about_section.dart`、`agent_integration_panel.dart` 与 `dsh_runtime_update_section.dart` 可嵌入、`settings_route.dart`、`agent_integration_controller.dart` 首装入口、`app_update_dialog.dart` 瘦身、`ai_assistant_tab.dart` 设置入口。

**已实现**（Web 原型）：`prototype/css/assistant-connect.css`、`prototype/js/09a-settings-tasks.js`、`prototype/js/09b-settings.js`，并在 `prototype/js/09-theme-connect.js` 接线。

**未完成**：测试迁移（N3）；真实下载与安装；真机验证。

**未验证（待确认）**：真实下载、安装、回退与系统返回需设备验收；Web 第五项入口、Flutter 外壳三档形态、首装后是否自动继续、两类更新是否合并等产品口径保留在[待确认与验收边界](#待确认与验收边界)。

用户希望集中找到下载和安装 Agent 的入口。已在「设置 → Agent 与运行时」首屏放「下载与安装 Agent」，就地显示进度、版本、失败原因和下一步。「设置 → 应用更新」只处理墨读客户端，两组共用设置目录和进度表达，各自保留版本、任务、重试和授权状态。

保留同级 `prototype/` 目录，直接打开[离线交互稿](index.html)。默认展示内嵌模式的可安装状态。点「下载并安装」，跟随下载、校验、安装到就绪，再点「检查运行时更新 → 下载并更新 → 回退版本」。从「书架 · 应用更新」可试 APK 的授权和安装。手机点左上「设置」返回分组列表，切换右手后入口移到右上。

**后台保活（离线演示）**：在目录点「后台保活」。使用详情底部的「离线演示」切换 Android、任务进行中、启动受限、iOS 或桌面，顶部的「演示状态」仍只控制安装与更新。两份稿共用[面板](../prototype/js/09a-keep-alive.js)和[样式](../prototype/css/keep-alive.css)。手机、平板、桌面及紧凑横屏沿用原断点，触控、鼠标与键盘都可操作；预览尺寸不代表系统平台。核对[视觉规范 §16.4](../visual-spec.md)与[流程 flow-settings-keep-alive](../flows.json)，不据此推定真机表现。

离线走查：Playwright / Chromium 160 在两稿的 359px 窄屏验证了开关、权限拒绝与允许、Esc 取消、五个场景、返回与目录摘要；在 359、360、599、600、800（横屏高 400）、1199、1200、1440、1600px 检查保活面板，无横向溢出，可见按钮与选择框热区均不小于 44×44。未验证真机、读屏或实际后台时长。

顶部「演示状态」可直接停在指定阶段，包括下载中（总量未知）、失败、回退确认和外接未连接。选中下载中、校验中或安装中后，点「继续演示」从当前阶段往下走。这个按钮只用于评审。切换手机、平板、桌面或昼夜不重启任务。演示中的版本、体积、进度和结果均为示例，不访问网络、系统或真实凭据。辅助设置行仅演示目的地与说明。在「关于」点「日志与诊断」可查看该入口与 `SettingsRouteConfig.onOpenLogs` 的交互说明（不在此稿展开诊断页）。

## 现有入口与落地落点

下表左栏为本轮改动前的代码锚点（行号按改动前版本，实现后已变化），右栏为已落地或待确认的落点。

| 现有入口与行为 | 落地落点 |
| --- | --- |
| Web [discovery.html:62–69](../prototype/discovery.html#L62-L69) 有书架、发现、书源、AI 助手、我的五项。[我的:191–207](../prototype/discovery.html#L191-L207) 已有个人页头、导航、阅读偏好、应用与连接 | 保留 `profile` 路由和 `#view-profile`，建议第五项显示「设置」。个人信息收进页头，导航、阅读偏好和应用与连接拆成下表六组。若保留「我的」，给「设置」一行明确入口 |
| Web [助手:142](../prototype/discovery.html#L142) 与 [我的:206](../prototype/discovery.html#L206) 共用 `connect`。[11-app.js:66–70](../prototype/js/11-app.js#L66-L70) 分发动作，[09-theme-connect.js:409–433](../prototype/js/09-theme-connect.js#L409-L433) 组装模式、连接面板和更新入口，[452](../prototype/js/09-theme-connect.js#L452) 复用更新提示弹窗 | `connect` 直达 Agent 组，`runtime-update` 定位运行时卡，`update` 打开应用组。复用 [主对话框:230](../prototype/discovery.html#L230) 与 [连接状态面板:233–238](../prototype/discovery.html#L233-L238)，常规任务在页内呈现，回退单独确认 |
| Flutter [reader_shell.dart:780–813](../../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L780-L813) 和 [shelf_components.dart:726–777](../../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L726-L777) 有四项主导航，[视觉规范 §4](../visual-spec.md#L79-L127) 记录了缺少第五项的情况 | 已在两套壳接入同一个「设置」路由（`settings_route.dart`），书架与外壳交替显示。保留四项索引及原页面，是否改为第五项待确认 |
| Agent 入口有 [书架按钮:587–590](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L587-L590)、[状态点:761–765](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L761-L765)、[桌面 AGENT 块:865–875](../../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L865-L875)、[助手按钮:49–62](../../../../apps/reader/lib/features/reader/presentation/ai_assistant/ai_assistant_tab.dart#L49-L62) | 书架与助手保留快捷入口，统一指向同一个设置分组。桌面常驻大块收敛为状态提示，点击跳到该组 |
| [agent_integration_panel.dart:1–7](../../../../apps/reader/lib/features/reader/presentation/agent_integration_panel.dart#L1-L7) 有三档外壳。[485–550](../../../../apps/reader/lib/features/reader/presentation/agent_integration_panel.dart#L485-L550) 依次含模式、条件式本机伴侣（实验性）、运行时更新、状态、令牌、草案和许可 | 复用接入控制器及 [运行时更新区:89–155](../../../../apps/reader/lib/features/reader/presentation/dsh_runtime_update_section.dart#L89-L155)。保留平台能力判断、动作锁与策略。仅 Android 本机运行时显示[本机伴侣（实验性）:18–29](../../../../apps/reader/lib/features/reader/presentation/mobile_companion_section.dart#L18-L29)。草案、许可分别跳到数据、关于 |
| 应用更新从 [书架回调:281–290](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L281-L290)、[按钮:750–760](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L750-L760)、[侧栏底部:796–805](../../../../apps/reader/lib/features/reader/presentation/shelf_components.dart#L796-L805) 进入 [app_update_dialog.dart:10–24](../../../../apps/reader/lib/features/reader/presentation/app_update_dialog.dart#L10-L24) | 指向应用更新组，复用 [AppUpdateManager 及下载服务](../../../../apps/reader/lib/services/app_update/) 和[原对话框重开规则:65–90](../../../../apps/reader/lib/features/reader/presentation/app_update_dialog.dart#L65-L90)。已有下载、重试倒计时、授权或失败时恢复原状态 |
| [模型对话框:23](../../../../apps/reader/lib/features/reader/presentation/agent_chat/model_config_dialog.dart#L23) 在[聊天页:257–277](../../../../apps/reader/lib/features/reader/presentation/agent_chat/agent_chat_page.dart#L257-L277)与[内嵌引导:155–166](../../../../apps/reader/lib/features/reader/presentation/embedded_agent_gate.dart#L155-L166) 有调用代码 | 依[当前宿主说明](../../../../AGENTS.md#L154)核对可达入口。旧聊天代码仅供参考，正式入口应按当前 Web 宿主能力打开模型设置 |
| [阅读样式:14–15](../../../../apps/reader/lib/features/reader/presentation/reader_style_panel.dart#L14-L15) 在阅读页内。[手别对话框:623–636](../../../../apps/reader/lib/features/reader/presentation/sidebar_navigation.dart#L623-L636) 从[书架:500–507](../../../../apps/reader/lib/features/reader/presentation/shelf_page.dart#L500-L507)及[壳层:609–615](../../../../apps/reader/lib/features/reader/presentation/reader_shell.dart#L609-L615)触发 | 保留阅读现场的快捷调整。设置组共享同一偏好，手别更改立即映射至书架与壳层 |

## 信息架构

每行保留文字标题、当前状态与整行点击。下表的图标均为线性图标，状态示例不代表真实设备数据。

| 分组 | 设置项与图标 | 状态示例与去向 |
| --- | --- | --- |
| 外观与阅读 | 夜间模式（月亮）、阅读样式（字形）、演示书库（书脊） | 已开启／未开启 → 原地切换。20 px → 阅读样式面板。查看 → 演示数据说明，仅 Web 原型显示 |
| 导航 | 侧边栏位置（分栏）、悬浮抽屉（信息） | 左手／右手 → 选择后镜像。操作说明 → 顶栏菜单与内容区横滑说明（边缘把手已移除，U-18） |
| Agent 与运行时 | 接入方式（星芒）、连接服务（链环）、下载与安装 Agent（下载箭头）、检查运行时更新（循环箭头） | 关闭 → 保留配置。外接 → 未连接／已连接，打开本地服务状态。内嵌 → 按平台能力显示安装卡。已就绪 → 检查新版本 |
| Agent 与运行时 | 运行时版本（方盒）、回退版本（回转箭头）、更新策略（滑杆） | 当前／基线 → 版本说明。有上一版才出现回退 → 二次确认。默认每日检查，仅提示 → 手动检查／自动下载并更新，沿用[策略说明:42–64](../../../../apps/reader/lib/features/reader/presentation/dsh_runtime_update_section.dart#L42-L64) |
| Agent 与运行时 | 访问令牌（钥匙）、模型配置（滑杆）、本机伴侣（实验性，链环，仅 Android 本机运行时） | 已隐藏 → MCP 和调试 WS 令牌管理，重置另确认。查看 → 当前宿主的模型设置。未配对／已保存配对 → 配对或解除绑定说明，配对记录不代表伴侣正在运行 |
| 应用更新 | 检查应用更新（循环箭头）、当前版本（信息）、下载更新（下载箭头）、安装更新（对勾） | 待检查 → 新版本或已是最新版。版本号 → 版本说明。下载进度 → 校验 → 授权或系统安装。运行时行仅作跨组链接 |
| 后台保活（移动端扩展） | 时钟；手动开关、服务状态、通知权限、电池优化、应用与自启动设置 | Android 前台服务，权限拒绝后可重试；iOS 仅有限后台时间；桌面与 Web 正式应用不显示入口 |
| 书源与数据 | 书源管理（书脊）、书源草案（笔）、缓存管理（收纳盒） | 12 个 → 书源页。2 份 → 草案预览。86 MB → 分类占用，清理另确认。缓存入口为可选提案；漫画图片磁盘缓存与离线下载（视觉规范 §8、U-35、U-36）尚未接入本入口 |
| 关于 | 关于墨读（信息）、开源许可（书脊）、日志与诊断（脉搏） | 当前应用版本 → 产品信息。查看 → 应用与运行时第三方许可。查看 → 调用 `SettingsRouteConfig.onOpenLogs` 进入[日志与诊断稿](../local-diagnostics/README.md)，不显示事件内容 |

「关于」组在「开源许可」之后增加「日志与诊断」入口行，不新增第八组；本稿分组结构与原稿保持一致（业务侧设置七组顺序不变，见[业务分组:35–46](../../../../apps/reader/lib/features/reader/presentation/settings_page.dart#L35-L46)）。入口整行调用 `SettingsRouteConfig.onOpenLogs`（[路由配置:41–60](../../../../apps/reader/lib/features/reader/presentation/settings_route.dart#L41-L60) 的**拟新增**可选回调）：正常态辅助文字为「管理本地记录与诊断包」，点击进入日志与诊断页；未注入回调时整行禁用，辅助文字改为「当前版本尚未接入本地诊断」。本稿只演示入口与回调关系，不展开诊断页；本地记录默认关闭、开关、级别筛选、导出确认与清空二次确认等口径以 [local-diagnostics 稿](../local-diagnostics/README.md#L7-L23) 为准。

## 下载、安装与回退

将接入方式、服务连接、运行时安装和模型配置分别记录。外接未连接时只提供连接操作。切到内嵌后读取本机能力和已有版本，运行时就绪只意味着宿主可用，仍须单独核对模型配置。平台不支持时说明原因并提供外接选项。进入设置或切换模式不触发下载。

| 状态 | 卡片、按钮和进度 | 转移与保护 |
| --- | --- | --- |
| 未安装／外接未连接 | 内嵌显示「检查安装条件」，外接显示「连接服务」 | 检查平台、空间、版本。外接无需本地安装 |
| 可安装 | 标明目标版本、已知体积，「下载并安装」 | 用户确认后开始。未知总量只显示已下载字节或阶段，不写死桌面包大小 |
| 下载中 | 百分比、已下载／总量、进度条。总量未知用不定进度 | 锁定重复下载与切换模式。仅服务支持时提供取消。下载 100% 后进入校验。「演示状态」的「下载中 · 总量未知」即总量未知场景，进度条为不定进度 |
| 校验中 | 「校验中」和不定进度，下载按钮不可点 | 通过后才显示「下载完成」。失败阻止安装 |
| 下载完成 | 运行时短暂显示「下载完成」，按已确认的「下载并安装」继续，期间保持操作锁。应用显示独立「安装更新」 | 若中断在此处，提供「继续安装」，重用已验证且仍有效的包。点选静态「Agent · 下载完成」可查看此恢复路径 |
| 需要权限 | Android APK 缺少安装权限时解释用途，显示「去系统设置」「继续安装」 | 用户返回后重新检查，拒绝则留在原处，可稍后继续。Android 单 APK 内嵌 Agent 在应用内下载并校验，无需安装第二个 APK，见[平台说明:148–150](../../../../apps/reader/lib/features/reader/presentation/dsh_runtime_update_section.dart#L148-L150) |
| 安装中 | 禁止重复操作，用真实进度或不定进度和阶段文字 | 运行时激活并检查成功后显示就绪。应用交给安装器后等待结果或重启核对版本，不能以打开安装器推断完成 |
| 已就绪／可更新 | 当前、基线、目标版本。「检查运行时更新」→「下载并更新」 | 无更新提示已是最新版。有更新复用下载流程，保留上一可用版本。客户端单独检查和安装 |
| 回退确认 | 仅可回退时显示，列出当前与目标版本，默认聚焦「取消」 | 取消或 Esc 不改版本。确认后等服务返回，刷新生效版本，失败保留当前版本。沿用[回退确认:66–87](../../../../apps/reader/lib/features/reader/presentation/dsh_runtime_update_section.dart#L66-L87) |
| 失败与重试 | 内联原因和「重试下载」「重新下载」「重试安装」 | 网络失败重试请求，校验失败弃用坏包，空间不足提示释放空间。仅有效包可重试安装。应用自动重试由原管理器控制 |

沿用 [AppUpdateProgressButton:5–28](../../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L5-L28) 与[按钮文案:64–76](../../../../apps/reader/lib/features/reader/presentation/app_update_progress_button.dart#L64-L76) 的 `ready → downloading → verifying → completed`。只有 `ready` 接受下载点击。授权、安装、回退由上层任务处理，`completed` 仅表示文件校验通过。两个分组共享表达方式，彼此不复用任务实例。关闭页面不取消应用更新，重开时读取实际任务，运行时任务的后台行为待确认。

## 外壳、入口与返回

| 实际窗口宽度 | Web 设置页 | Flutter 外壳（已落地） |
| --- | --- | --- |
| 手机 W < 600 | 分组列表 → 单组详情，返回列表。内边距 20，W < 360 时 16 | compact 全屏路由，保留安全区。旧 Agent 底部面板高 88%，整套设置改用全屏便于阅读长状态 |
| 平板 600 ≤ W < 1200 | 单栏逐级进入，内容左右留 30，详情限制最大宽度 | medium 居中对话框，最大宽 640、高度 86%，目录与详情共用同一焦点域 |
| 桌面 W ≥ 1200 | 壳层保留常驻 232 侧栏，设置内容分为目录与详情，详情不超过 850 | expanded 优先复用 420 宽的侧滑面板，默认从右侧进入，换手后镜像。面板内部单栏逐级切换 |

交互稿展示设置内容区，桌面预览宽 1208，平板 820，手机 390。手动选择较大画布时可横向查看。正式产品按窗口实际宽度分档，超宽屏居中，紧凑横屏 W ≥ 600 且 H ≤ 560 时顶栏收至 64。缩放后允许文字、按钮换行，安全区只扣一次，键盘弹起时保持当前控件可见。

- **深链**　[助手 → Agent](index.html#profile/agent)、[书架 → 应用更新](index.html#profile/app)、[侧栏 → 导航](index.html#profile/nav)。示意入口使用同一分组，不重复开面板。正式接入保存来源、滚动位置和触发控件。普通详情先退列表，快捷入口直接回来源，外部无来源回设置目录。跨档或换手保留选中组及任务。
- **抽屉**　依[左右手侧栏](../sidebar-navigation/README.md#L44-L55)保持文字方向和顺序，菜单、指示条、返回方向跟随手别。沿用已落地的[悬浮抽屉](../sidebar-overlay/README.md#L17-L34)移动端零占位、菜单与内容区横滑双入口（边缘把手已移除，U-18）、以屏幕中间横滑为主入口（点遮罩不关闭），及[两套外壳的导航回调](../sidebar-overlay/README.md#L61-L70)。选中设置先收抽屉，关闭设置后将焦点还给可见的菜单键，不叠加第二个导航或底栏。桌面 232px 常驻侧栏仍按[多端规范 §17.2](../visual-spec.md#L510-L529)验收，手机／平板旧 72／80 图标栏已由悬浮抽屉取代。
- **视觉与操作**　沿用[纸色、墨绿与宋体标题](../prototype/css/tokens-base.css#L1-L17)和[分组行:25–31](../prototype/css/assistant-connect.css#L25-L31)，辅助字加深以增强对比。整行 82px，手机 80px。触控至少 44×44，焦点环 2px、偏移 4px。Tab 顺序可达，Enter／空格执行，Esc 或系统返回先关确认层并归还焦点。读屏按阶段播报，错误带原因，进度不逐帧播报。
- **动效**　遵循[§12](../visual-spec.md#L271-L322)与[§13](../visual-spec.md#L323-L364)，内容进入 350ms、对话框 220ms、进度变化 180ms。演示昼夜即时切换。减少动态效果时禁用位移和循环，保留文字与静态进度。正式主题入口沿用原圆形揭示及降级策略。

## 待确认与验收边界

1. Web 第五项显示「设置」还是保留「我的」再进入设置。Flutter 侧栏底部入口还是新增第五项。助手、书架的快捷入口保留范围及返回目的地。
2. Flutter 三档采用全屏、居中、侧滑还是统一设置页。默认手别、跨设备同步及抽屉参数与[§15 的 U-05～U-08、U-13～U-21](../visual-spec.md#L404-L446)一并确认。
3. 首装校验后自动继续还是再次确认。各平台支持范围、断点续传、取消、后台恢复、回退生效时机、失败后保留版本以及两个任务并行规则按服务能力定稿。
4. 是否将两类更新合为同一个分组。建议保持独立，避免将 APK 安装权限、版本号和回退范围混淆。确认模型配置的正式宿主入口、缓存与设置内搜索的范围。漫画阅读新增的图片磁盘缓存（512 MiB，`ReaderImageCache`）与整本下载（`BookDownloadManager`）尚未接入「缓存管理」与设置页，占用统计与清理入口待确认（视觉规范 §15 U-35、U-36）。
5. **已统一（2027-01-02，P0.5-04 复核）**：未注入 `SettingsRouteConfig.onOpenLogs` 时「日志与诊断」行保留并整行禁用（不隐藏），辅助文字为「当前版本尚未接入本地诊断」（与本稿 :47–:49 及 [local-diagnostics 稿](../local-diagnostics/README.md#L7-L23) 一致）；入口位于「关于」组「开源许可」之后，不新增第八组。**仍待确认**：设置页目录中「关于」组的副标题是否同步加入「日志与诊断」。

本稿已接入业务（见「实现状态」）。后续按[§17.8](../visual-spec.md#L577-L598)在两端覆盖 359/360、599/600、1199/1200、1440/1600、800×400 横屏与旋转，检查亮暗、换手、缩放、触控、键盘、读屏、断网、校验失败、权限拒绝与重开恢复。真实下载、安装、回退和系统返回需另做设备验收。
