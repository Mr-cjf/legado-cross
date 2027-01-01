# platform-capability-p0：全平台统一适配层与桌面系统代理

| 字段 | 内容 |
| --- | --- |
| 需求标识 | platform-capability-p0 |
| 需求名称 | 全平台统一适配层与桌面系统代理 |
| 绑定功能分支 | `feat/platform-capability-p0` |
| 目标合并分支 | main |
| 需求状态 | 待验收 |
| 创建日期 | 2027-01-01 |
| 更新日期 | 2027-01-01 |

## 背景与目标

多端功能现状与缺口见[多端功能对比与缺口清单](../../platform-feature-gap.md)：Android 功能最全（含书源 `webJs` 渲染、系统代理读取、书源外部登录页）；Windows/macOS/Linux 本轮前缺少 `webJs`、系统代理读取与书源外部登录页，本轮已补三端系统代理读取（定向单测已通过（结果见 PR 验证记录）；运行待验证），`webJs` 与书源外部登录页仍缺；Linux 人机验证 WebView 为固定文案降级、AI 助手内嵌 WebView 为占位；macOS/Linux 无内嵌 dsh 运行时；HarmonyOS 在 2027-01-01 同步 main 前仅有 `scripts/build.sh` / `scripts/build.ps1` 的 harmony 目标占位、无 `apps/reader/ohos/` 工程与工具链，暂不可行；同步后 `apps/reader/ohos/`（34 文件，Flutter-OH 工程模板 + ArkTS `AppUpdateNotificationPlugin`）已随 main 合入，但本机无工具链与真机，仍不可构建/运行 HAP。

平台能力判定目前散落在各服务自述（`inappwebview_source_browser_await_host.dart` 的 `isInAppWebViewSupportedPlatform`、`ai_assistant_tab.dart`、`ai_assistant_web_view.dart`、`source_login_link.dart`、`android_source_web_view.dart`、`system_proxy_provider.dart`），仓库没有集中能力文件（见缺口清单第 8 节），每补一项平台能力都要逐处改门禁，容易产生平台间行为不一致。

用户要求先补齐《全平台统一适配层总设计》再按它执行。本轮 P0 聚焦两件事：桌面端（Windows/macOS/Linux）系统代理读取 + 集中式 `PlatformCapabilities` 平台能力矩阵；鸿蒙（手机与 2in1 电脑）先完成前置准备。鸿蒙前置准备锁定目标：Flutter-OH `3.50.0+ohos-1.4.3`（Dart 3.14.0）、最低运行 API 26、暂不上架、不内嵌 dsh；本轮不构建/不验证 HAP（`ohos/` 工程已随 main 合入，非本轮新增）。

本分支完成后：平台能力集中到一处、各端门禁统一改读且行为等价；Windows/macOS/Linux 能读取系统代理并沿用现有 PAC → 直连、30 秒 TTL、排除列表与优先级语义；鸿蒙文档事实、构建入口与工具链探测结论更新到位，后续接入可按清单推进。

## 交付范围

包含：

- 技术设计 `docs/design/platform-adaptation-layer.md`（v1.1（2027-01-01 事实校正）已写入工作区；本轮实现以其为约束）。
- 集中式平台能力矩阵（`apps/reader/lib/core/platform/platform_capabilities.dart`）及各平台门禁改读。
- Windows / macOS / Linux 系统代理读取（共享类型、命令执行器与三端读取器）。
- 鸿蒙前置准备：`docs/platform-matrix.md`、`docs/platform-feature-gap.md` 的鸿蒙事实更新（Flutter-OH 3.50.0+ohos-1.4.3、Dart 3.14.0、最低运行 API 26、Linux 宿主、插件适配清单、无内嵌 dsh、`updateManager`、手机 + 2in1 条件与 PC 适配要求、工具链要求）；`scripts/build.sh`、`scripts/build.ps1` 的鸿蒙产物路径与提示修正为 `build/ohos/hap/`；工具链可得性探测（`hvigorw`/`ohpm`/`hdc`、`docker`、磁盘与内存、gitcode/atomgit 可达性）；`apps/reader/ohos/` 工程事实核对（已随 main 入库 34 文件，见下文「鸿蒙前置准备」「鸿蒙接入清单」）。
- 测试：平台能力矩阵单测、三端系统代理读取器的 fixture 单测、Provider 级注入测试；受影响的 Python 契约测试同步（实测 `scripts/**/*.py` 无鸿蒙相关断言、无受影响项，本轮无 Python 契约测试改动）。
- 需求与平台文档同步：本文档与 `docs/versions/README.md` 索引、`docs/platform-matrix.md`、`docs/compat/legado-capability-matrix.md`、`docs/platform-feature-gap.md`。

明确排除：

- 不构建/不验证 HAP、不接入 HarmonyOS 工具链、不做鸿蒙真机验收（`apps/reader/ohos/` 工程已随 main 合入，非本轮新增）；鸿蒙实装（含 2in1 电脑适配）另开需求与分支。
- 不补齐 `webJs` 渲染、桌面端书源外部登录页、Linux 人机验证 WebView 与 AI 助手内嵌 WebView 占位（缺口清单 P0-1、P0-2、P0-4 保留）。
- 不实现窗口管理、托盘、全局快捷键等桌面体验项（缺口清单 P1）。
- 不改版本号、不发版、不合并 PR；合并会触发正式版自动发布，需用户确认后另行递增版本号。
- 授权边界：已授权「提交 + push + 开 PR」；未授权「合并、发版、递增版本号」。

边界：

- 既有语义不变：PAC → 直连、30 秒 TTL、排除列表与优先级；Android 系统代理读取现状不变。
- 各门禁改造保持逐平台返回值与现有测试等价；鸿蒙在能力矩阵中暂按不支持占位。

## 功能与行为

### 集中式平台能力矩阵（工作区已实现，待验收）

- 提供集中式 `PlatformCapabilities`，能力位以 `CapabilityStatus` 三态（`available` / `unavailable` / `planned`）表达，首批能力位：`sourceWebView`（书源 `webJs` 渲染）、`browserAwait`（人机验证宿主）、`aiAssistantWebView`（AI 内嵌 WebView）、`embeddedAgentRuntime`（内嵌 dsh 运行时）、`appUpdateInstall`（应用内更新安装）、`sourceLoginExternal`（书源外部登录页）、`systemProxyRead`（系统代理读取）；能力位原始定义见设计文档 §3.2。
- 判定源：`PlatformCapabilities.current` 经 `dart:io` `Platform` 构造（`kIsWeb` → `unknown`）；`forTarget(TargetPlatform)` 供原 `defaultTargetPlatform` 门禁（人机验证宿主、外部登录页、Android 书源 WebView）使用，保证现有测试等价；鸿蒙暂按不支持占位。
- 实现选择（Windows `webview_windows` vs 移动 `webview_flutter`）不进矩阵。

### 平台门禁改读（工作区已实现，待验收）

- 8 处门禁文件（与设计文档 §5.1、缺口文档第 8 节一致）：人机验证 WebView（`inappwebview_source_browser_await_host.dart`、`android_source_web_view.dart`）、AI 助手内嵌 WebView（`ai_assistant_tab.dart`、`ai_assistant_web_view.dart`）、书源外部登录页（`source_login_link.dart`）、系统代理（`system_proxy_provider.dart`）、书源 `webJs` 装配与内嵌 Agent 运行时（`app_runtime.dart`）、更新平台映射（`app_update_models.dart`，经 `platformIdForCurrent()` 桥接、保留领域枚举）统一改为读取平台能力矩阵对应能力位（`browserAwait` / `sourceWebView` / `aiAssistantWebView` / `sourceLoginExternal` / `systemProxyRead` / `embeddedAgentRuntime`），逐平台行为与现状等价。

### 桌面端系统代理读取（工作区已实现，待验收；运行待验证）

- Windows：读取 `Internet Settings` 注册表键，仅 `ProxyEnable=0x1` 视手动代理开启；分协议 `http=...;https=...` 优先 `https=`（无则 `http=`）；`ProxyOverride` 以分号分隔、`<local>` 视为本地直连；**手动代理有效时优先使用手动代理且不携带 `pacUrl`，仅在没有有效手动代理时才取 `AutoConfigURL` 作 PAC**。
- macOS：解析 `scutil --proxy`（HTTP/HTTPS/ProxyAutoConfig/ExceptionsList）；手动代理优先时不携带 `pacUrl`（与 Windows 一致）。
- Linux：环境变量优先（小写优先），并读取 GNOME `gsettings`（`mode` manual/auto、http/https、ignore-hosts、autoconfig-url）；**环境变量仅接受 `http://`（scheme 大小写不敏感）或无 scheme 的值，`socks5`/`socks5h`/`socks4`/`https`/`ftp` 等其它 scheme 被拒绝并继续回退**；KDE 不支持，在代码注释与文档中标出。
- 命令执行与退出码：runner 用 `Process.start` 执行外部命令并按总超时 kill 子进程；退出码 `-1`（启动失败/超时）→ `unsupported`，其它非零退出码（如注册表键不存在）→ `unconfigured`（Windows/macOS 口径一致）。
- 公共规则：PAC 非空沿用现有 DIRECT + 诊断；排除列表映射到现有排除列表语义；读取失败/超时/异常返回 `unconfigured` 并记诊断、不写入缓存，不抛到 UI；读取过程不发起网络请求。
- Provider：`readTimeout` 默认 8 秒限制单次读取总耗时；并发调用合并到同一个 in-flight Future；失败或超时降级为 `unconfigured` 且不缓存（下次调用重试）；30 秒 TTL、PAC → 直连与排除列表语义不变。
- 验证状态：Windows/macOS 运行结论在本机（Linux）不可验证，标「待验证」；Linux 环境变量路径可测；定向单测已通过（结果见 PR 验证记录）。

### 鸿蒙前置准备（文档与脚本，无构建产物）

- 文档事实更新：Flutter-OH 3.50.0+ohos-1.4.3、Dart 3.14.0、最低运行 API 26、Linux 宿主、插件适配清单、无内嵌 dsh、使用 `updateManager` 承担更新、手机 + 2in1 条件与 PC 适配要求、工具链要求。
- 构建入口：`scripts/build.sh`、`scripts/build.ps1` 的 harmony 产物路径与提示修正为 `build/ohos/hap/`（依据 Flutter-OH 3.50 构建指导）。
- 工具链探测：记录 `hvigorw`/`ohpm`/`hdc` 是否存在、容器/磁盘/内存条件与 gitcode/atomgit 可达性，结论按「可得（无需用户凭据）/ 不可得 / 需用户凭据」写入文档。
- 工程事实（2027-01-01 同步 main）：`apps/reader/ohos/` 已随 main（提交 `fff3497`）入库 34 文件——Flutter-OH 工程模板 + ArkTS `AppUpdateNotificationPlugin`（通道 `legado/app_update_notification`）；`entry/src/main/module.json5` 已声明 `deviceTypes: ["phone","tablet","2in1"]`；根 `build-profile.json5` 的 `compatibleSdkVersion=targetSdkVersion=5.0.5(17)`；`AppScope/app.json5` 为 bundleName=`dev.example.legado_cross`、versionCode=1000000、versionName=1.0.0；`GeneratedPluginRegistrant.ets` 未入库（需 Flutter-OH `flutter pub get` 生成）。待对齐（待验证）：`compatibleSdkVersion` 5.0.5(17) 与 3.50 线最低 API 26、versionName 1.0.0 与 `apps/reader/pubspec.yaml` 1.0.29+30。
- 本机仍无 Flutter-OH/CLT/DevEco 与真机，本轮不构建/不验证 HAP、不上架，不产生任何鸿蒙构建产物。

### 鸿蒙接入清单（后续分支执行）

| 序号 | 接入项 | 已核实条件 / 要求 |
| --- | --- | --- |
| A | 目标版本与运行环境 | Flutter-OH 3.50.0+ohos-1.4.3（Dart 3.14.0）、最低运行 API 26、Linux 宿主；HarmonyOS ≤4 可装 APK、5+ 只跑 HAP；暂不上架 |
| B | 工具链 | Flutter-OH SDK（`FLUTTER_OHOS_SDK`）+ DevEco Studio 或 Command Line Tools（`hvigorw`/`ohpm`/`hdc`、`DEVECO_SDK_HOME`）；获取来源待确认 |
| C | 平台工程 | `apps/reader/ohos/` 已随 main 入库（34 文件）；`entry/src/main/module.json5` 已声明 `deviceTypes: ["phone","tablet","2in1"]`（才能在鸿蒙电脑 2in1 原生安装/分发）；待对齐（待验证）：根 `build-profile.json5` 的 `compatibleSdkVersion=targetSdkVersion=5.0.5(17)` 与 3.50 线最低 API 26、`AppScope/app.json5` versionName 1.0.0 / versionCode 1000000 / bundleName `dev.example.legado_cross`（占位 org）与 `pubspec.yaml` 1.0.29+30、`GeneratedPluginRegistrant.ets` 需 Flutter-OH `flutter pub get` 生成 |
| D | 依赖与插件 | 校核 `environment.sdk: ^3.14.0` 与插件适配清单；不内嵌 dsh |
| E | 平台能力与门禁 | 在 `PlatformCapabilities` 中打开鸿蒙各项能力；系统代理、WebView、webJs 等结论须以实测为准 |
| F | 构建与产物 | `scripts/build.sh` / `scripts/build.ps1` 的 harmony 目标产出 `build/ohos/hap/`；不发布、不上架 |
| G | 真机验收 | 鸿蒙手机 + 鸿蒙电脑 2in1 主流程；鸿蒙 PC 需窗口/键鼠/响应式适配（Flutter-OH PC 多窗口为实验能力） |

## 阶段成果

| 阶段 | 内容 | 依赖 | 状态 |
| --- | --- | --- | --- |
| 0. 分支与文档 | 自 `origin/main`（`c69341e`，含 `59f5090` 的 `docs/platform-feature-gap.md`）建立 `feat/platform-capability-p0`，2027-01-01 同步 `origin/main` 至 `f87fd26`（含 `apps/reader/ohos/` 34 文件、`pubspec.yaml` `1.0.29+30`、`AGENTS.md` 改动）；建立本文档并登记 `docs/versions/README.md` 索引；基线依赖与静态检查（`dart pub get --offline --enforce-lockfile` 退出码 0；`flutter analyze --no-pub` 退出码 0、`No issues found! (ran in 13.0s)`） | — | 工作区已完成（设计文档 v1.1（2027-01-01 事实校正）、本文档回填、`docs/platform-feature-gap.md` 回填已写入工作区；文档与索引尚未提交；待验收/提交） |
| 1. 设计定稿 | `docs/design/platform-adaptation-layer.md` 定稿 | 阶段 0 | 工作区已完成（v1.1（2027-01-01 事实校正）已写入 `docs/design/platform-adaptation-layer.md`，本轮实现以其为约束；待验收/提交） |
| 2. 能力矩阵与门禁 | 集中式平台能力矩阵、各平台门禁改读与单测 | 阶段 1 | 工作区已完成（`PlatformCapabilities`/`PlatformId`/`platform_diagnostic` 与单测、8 处平台门禁改读矩阵；全量验收进行中，结果以 PR 记录为准；待验收/提交） |
| 3. 桌面系统代理 | 共享类型与命令执行器、三端读取器、Provider 集成与 fixture/注入测试 | 阶段 1–2 | 工作区已完成（共享类型与命令执行器、三端读取器、`SystemProxyProvider.read()`/`createSystemProxyReader`、消费侧 `proxyStatus` 诊断与 fixture/注入测试；定向单测已通过（结果见 PR 验证记录）；运行待验证；待验收/提交） |
| 4. 鸿蒙前置 | 平台文档更新、构建脚本产物路径修正、工具链探测；同步 main 后的 `ohos/` 工程事实（34 文件，`deviceTypes` 已声明，`compatibleSdkVersion`/`versionName` 待对齐） | 阶段 0 | 工作区已完成（平台文档更新、构建脚本产物路径修正、工具链探测；`ohos/` 工程事实已记录；待验收/提交） |
| 5. 验证与 PR | 全量 `flutter analyze --no-pub`、`flutter test --no-pub`、Python 契约测试、范围核对；提交、push、开 PR（合并待用户确认） | 阶段 2–4 | 进行中（全量 `flutter analyze --no-pub`、`flutter test --no-pub`、Python 契约测试与范围核对正在执行，结果以 PR 记录为准；提交、push、开 PR 待验收通过） |

## 验收标准

- [ ] `flutter analyze --no-pub` 无问题（2027-01-01 基线：退出码 0，`No issues found! (ran in 13.0s)`；实现完成后复跑）。
- [ ] 全量 `flutter test --no-pub` 0 失败；通过数不低于改动前实测基线（基线以本次全量运行记录为准）、skipped 不增加（新增能力矩阵与代理读取用例后通过数应增加）。
- [ ] Python 契约测试通过：`python3 -m unittest discover -s scripts -p 'test_*.py' -v` 与 `python3 -m unittest discover -s scripts/dsh -p 'test_mobile*.py' -v`（本轮 `scripts/**/*.py` 无鸿蒙相关断言、无受影响项（实测）；测试待全量运行，结果见 PR 验证记录）。
- [ ] `git diff origin/main...HEAD --stat` 仅预期文件（能力/代理文件与测试、门禁文件、需求与平台文档、构建脚本）。
- [ ] 未验证的平台结论一律标「待验证」（Windows/macOS 运行、鸿蒙相关）。
- [ ] 需求文档、索引与平台/兼容文档已同步；实现与文档一致。

## 依赖与待确认事项

- **PR 合并（待确认）**：合并 `feat/platform-capability-p0` 到 `main` 会触发自动构建与正式版 Release，需递增 `apps/reader/pubspec.yaml` 版本号（当前 `apps/reader/pubspec.yaml:19` 为 `1.0.29+30`；若确认合并并发布，合并前递增为 `1.0.30+31`），须等用户确认后再合并与递增。授权边界：已授权「提交 + push + 开 PR」；未授权「合并、发版、递增版本号」。
- **鸿蒙工具链来源与真机（待确认）**：官方 Command Line Tools 从华为下载中心获取需登录华为账号，无法脚本化自动安装；需用户选择官方 CLT 或社区镜像，并提供鸿蒙手机与 2in1 电脑真机用于后续验收。工具链与设备就绪前，鸿蒙只做前置准备。
- **Linux 人机验证 WebView 方案（待确认）**：缺口清单 P0-1 的 Linux WebView 方案未定，本轮不实现，保留在待确认。
- **测试实现依赖设计**：测试实现采用平台能力矩阵上下文（详见 `docs/design/platform-adaptation-layer.md`）。
- **本机验证边界**：本机为 Linux 容器，无法构建或运行 Windows/macOS；桌面端代理解析/映射逻辑由 fixture 单测覆盖，运行结论标「待验证」。

## 关联文档

- [多端功能对比与缺口清单](../../platform-feature-gap.md)
- [六端平台矩阵](../../platform-matrix.md)
- [Legado 能力兼容矩阵](../../compat/legado-capability-matrix.md)
- [全平台统一适配层总设计](../../design/platform-adaptation-layer.md)（v1.1（2027-01-01 事实校正）已写入工作区）
- 实施计划 `.plan-mode/plan.md`（本地未跟踪、不入库；仅本地执行参考，不作为交付物）

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | 首次建立需求文档 | 初始版本，无差异 | 需求文档与索引 | 建立 `docs/versions/platform-capability-p0/README.md` 并在 `docs/versions/README.md` 登记索引 |
| 2027-01-01 | 规范审阅与设计文档初版（v1）落盘 | 阶段状态由「已完成/待开发」改为按工作区事实（进行中/未开始）；能力位改为 `CapabilityStatus` 三态命名并明确判定源；补授权边界、验收基线与版本号口径 | 交付范围、功能与行为、阶段成果、验收标准、依赖与待确认事项、关联文档 | 设计文档初版（v1）写入 `docs/design/platform-adaptation-layer.md`（现行版本为 v1.1（2027-01-01 事实校正））；能力位命名、判定源、系统代理三态口径定稿；对应调整「功能与行为」「阶段成果」 |
| 2027-01-01 | 同步 `origin/main` `f87fd26` 后事实更新 | 原记录「无 `apps/reader/ohos/` 工程」与旧的版本号口径已过期：main 已合入 `apps/reader/ohos/`（34 文件，提交 `fff3497`：Flutter-OH 工程模板 + ArkTS `AppUpdateNotificationPlugin`；`module.json5` 已声明 `deviceTypes: ["phone","tablet","2in1"]`；`compatibleSdkVersion=targetSdkVersion=5.0.5(17)`；`AppScope/app.json5` versionName 1.0.0 未随 `pubspec.yaml` 同步；`GeneratedPluginRegistrant.ets` 未入库）与 v1.0.27 发布 | 背景与目标、交付范围、功能与行为（鸿蒙前置准备）、接入清单 C、阶段成果、依赖与待确认事项 | 改为「`ohos/` 工程已随 main 合入，本机无工具链/真机仍无法构建/运行 HAP」；版本口径按当时 pubspec 同步（最新口径见下条「最终文档同步」）；保留「本轮不构建/不验证 HAP、不上架」口径 |
| 2027-01-01 | 本轮实现落盘（Phase 1a/1b）后回填 | 阶段成果由「进行中/未开始」改为「工作区已完成，待验收/提交」；功能与行为三个「（待开发）」小标题改为「（工作区已实现，待验收）」；需求状态由「开发中」改为「待验收」；需求范围、边界与「待验证」口径不变 | 元信息、功能与行为（小标题）、阶段成果、变更记录 | 已实现（工作区，未提交）：`PlatformCapabilities`/`PlatformId`/`platform_diagnostic` 与单测；8 处平台门禁改读矩阵；桌面三端系统代理读取器 + `SystemProxyProvider.read()`/`createSystemProxyReader` + 消费侧 `proxyStatus` 诊断与 fixture/注入测试（定向单测已通过（结果见 PR 验证记录）；运行待验证）；鸿蒙前置（文档/脚本/探测）。验收口径：全量 `flutter analyze --no-pub`、`flutter test --no-pub`、Python 契约测试与范围核对，结果以 PR 记录为准；Windows/macOS 运行与鸿蒙结论仍标「待验证」 |
| 2027-01-01 | R3 规范审阅修复（文档事实与口径） | 背景段仍写「Windows/macOS/Linux 缺少系统代理读取」；设计文档版本称 v1；门禁清单只列 6 个文件（缺 `app_runtime.dart`、`app_update_models.dart`）；阶段 0 状态为「进行中」；「Python 契约测试」与「定向单测通过」缺验证记录支撑；关联文档缺实施计划 | 背景与目标、交付范围、功能与行为（平台门禁改读）、阶段成果、验收标准、关联文档、变更记录 | 背景改为「本轮前缺少…；本轮已补三端系统代理读取（定向单测已通过，运行待验证）」；设计文档版本统一称 v1.1（2027-01-01 事实校正）；门禁清单补全为 8 处；阶段 0 状态改为「工作区已完成（…；待验收/提交）」；补 `scripts/**/*.py` 无鸿蒙相关断言、无受影响项（实测）；按「定向单测已通过（结果见 PR 验证记录）；运行待验证」表述；关联文档注明实施计划 `.plan-mode/plan.md`（本地未跟踪、不入库） |
| 2027-01-01 | 最终文档同步（版本号/行为口径/引用重核） | `apps/reader/pubspec.yaml` 已递增到 `1.0.28+29`（此前文档仍按上一版本号写「当前版本 + 合并前递增一个版本」）；行为描述未覆盖实现口径（Linux env 仅接受 http/无 scheme、Windows 手动优先不带 `pacUrl`、退出码 `-1` → `unsupported`、`Process.start` + 超时 kill、Provider `readTimeout` 8s + in-flight 合并 + 失败/超时不缓存、`app_runtime` 注入 `caps`、`app_services` 默认 Noop、`agent_integration` 能力门禁前置与文案由矩阵生成）；`ci.yml` 行号已随 main 变动 | 背景与目标、功能与行为（桌面端系统代理读取）、接入清单 C、阶段成果、依赖与待确认事项、变更记录；设计文档 §2 标题、§3.2 4)、§4.4、§5.4、§6、实施进展 | 版本口径统一改为「当前 `1.0.28+29`；若确认合并并发布，合并前递增为 `1.0.29+30`」；补全上述行为口径；`ci.yml` 行号按 `origin/main`（`9f27db3`）重核（`test-shards` 1180-1196、PR debug job 164/383/1105/1139/1161、`build-harmony` 注释 1347-1352）；设计 §2 标题标注「改造前快照；现行位置见 §实施进展与各实现文件」；「定向单测」统一表述为「定向单测已通过（结果见 PR 验证记录）；运行待验证」（**历史记录/已变更**：`test-shards`/`analyze-test`/PR debug 构建已从 `ci.yml` 删除，上述 `ci.yml` 行号与对应 job 已失效） |
| 2027-01-01 | main 已发布 `1.0.29+30`（`d6168dd` / PR #85，main 现为 `65d336f`）后再同步版本口径 | 文档仍把 `1.0.28+29` 记为当前版本、写「合并前递增为 `1.0.29+30`」，与 `apps/reader/pubspec.yaml:19` 的 `1.0.29+30` 不符；设计 §3.2 4) 装配句仍写 `createSystemProxyReader(PlatformCapabilities.current)`，与实现（`app_runtime.dart:318` 用按 `platformOverride` 解析出的 `capabilities`）不符；`AGENTS.md`/`ci.yml` 引用行号重核无变动（`AGENTS.md` 84/105-112/124-130/145/161/178-181/188-192，`ci.yml` 31/127-159/164/383/1105/1139/1161/1180-1196/1347-1352） | 依赖与待确认事项、接入清单 C、阶段成果、变更记录；`docs/design/platform-adaptation-layer.md` §2.4/§3.2 4)/§4.4/§5.4/§6；`docs/platform-feature-gap.md` 基线；`docs/platform-matrix.md` 鸿蒙待对齐项 | 版本口径统一改为「当前 `1.0.29+30`；若确认合并并发布，合并前递增为 `1.0.30+31`」；`docs/platform-feature-gap.md` 基线改为 main `65d336f`（`1.0.29+30`）；设计 §3.2 4) 装配句改为「`app_runtime.dart` 用按 `platformOverride` 解析出的 `capabilities` 调用 `createSystemProxyReader(capabilities)`；`app_services.dart` 默认兜底为 `SystemProxyProvider()`（Noop）」 |
